"""Builds the offline trail maps in SkiFinder/ResortMaps from OpenSkiMap data.

Download these first (the server allows automated downloads once a day):
  https://tiles.openskimap.org/geojson/ski_areas.geojson
  https://tiles.openskimap.org/geojson/runs.geojson
  https://tiles.openskimap.org/geojson/lifts.geojson

  python3 tools/build_maps.py FOLDER_WITH_GEOJSON SkiFinder/resorts.json SkiFinder/ResortMaps

Data © OpenStreetMap contributors, via OpenSkiMap (ODbL). The output is ODbL too.
"""
import collections, json, math, os, re, sys, unicodedata
from urllib.parse import urlparse

# Resorts whose name in resorts.json differs from OpenSkiMap's.
ALIAS = {
    'Thredbo': ['Thredbo Resort'],
    'Kitzbühel': ['KitzSki'],
    'St. Anton am Arlberg': ['St. Anton/St. Christoph/Stuben'],
    'Ski Cape Smokey': ['Cape Smokey'],
    'Ski Martock': ['Martock'],
    'Tremblant': ['Mont Tremblant Resort, Station Mont Tremblant'],
    'Wanlong': ['Wanlong Paradise Resort, 万龙度假天堂'],
    'Chamonix': ['Brévent/Flégère (Chamonix)', 'Les Planards (Chamonix)'],
    "Val d'Isère": ["Tignes - Val d'Isère"],
    'Niseko United': ['ニセコユナイテッド, Niseko United'],
    'Hakuba Valley': ['白馬白馬岩岳, Hakuba Iwatake, 白馬岩岳', '白馬八方尾根, Hakuba Happo One', '白馬47, Hakuba 47'],
    'Mt Hutt': ['Mount Hutt Ski Area'],
    'Yongpyong': ['용평리조트, Yongpyong Resort'],
    'St. Moritz': ['Corviglia', 'Corvatsch-Furtschellas'],
    'Verbier': ['4 Vallées – Verbier/La Tzoumaz/Nendaz/Veysonnaz/Thyon'],
    'Zermatt': ['Zermatt - Breuil-Cervinia, Breuil-Cervinia Ski Paradise'],
    'Big Bear (Snow Summit)': ['Snow Summit', 'Bear Mountain'],
    'Snowriver Mountain Resort': ['Black River Basin', 'Jackson Creek Summit'],
    'The Highlands (Boyne)': ['Boyne Highlands Resort'],
    'Alpental (Summit at Snoqualmie)': ['Alpental'],
    'The Summit at Snoqualmie': ['Three Summits', 'Summit West'],
    'Loveland Basin Ski Area': ['Loveland Basin Ski Area', 'Loveland Valley Ski Area'],
}
SHARED_SITES = {'snowbird.com', 'facebook.com', 'instagram.com', 'fs.usda.gov', ''}
MAX_KM = 15        # how far a ski area's centre may be from the resort's coordinates
MERGE_KM = 3       # areas this close with the same website count as one resort
TOLERANCE_M = 2    # line simplification
DIFFICULTIES = {'novice', 'easy', 'intermediate', 'advanced', 'expert', 'freeride', 'extreme'}
USES = {'downhill', 'snow_park', 'connection'}


def norm(s):
    s = ''.join(c for c in unicodedata.normalize('NFKD', s) if not unicodedata.combining(c)).lower()
    return re.sub(r'[^\w]+', ' ', s).strip()

def km(a, b):
    x = math.radians(b[1] - a[1]) * math.cos(math.radians((a[0] + b[0]) / 2))
    return 6371 * math.hypot(x, math.radians(b[0] - a[0]))

def features(path):
    with open(path) as f:
        for line in f:
            if line.startswith('{"geometry"'):   # one feature per line
                yield line

def points(g):
    """Every [lon, lat, ...] in a GeoJSON geometry."""
    if g['type'] == 'GeometryCollection':
        for x in g['geometries']: yield from points(x)
        return
    def walk(c):
        if c and isinstance(c[0], (int, float)): yield c
        else:
            for x in c: yield from walk(x)
    yield from walk(g['coordinates'])

def simplify(pts):
    """Douglas-Peucker on [lon, lat] points."""
    if len(pts) < 3: return pts
    kx = 111320 * math.cos(math.radians(pts[0][1])); ky = 110574
    xy = [(p[0] * kx, p[1] * ky) for p in pts]
    keep = {0, len(pts) - 1}; stack = [(0, len(pts) - 1)]
    while stack:
        a, b = stack.pop()
        ax, ay = xy[a]; dx, dy = xy[b][0] - ax, xy[b][1] - ay; L = dx * dx + dy * dy
        best, at = TOLERANCE_M, None
        for i in range(a + 1, b):
            t = max(0, min(1, ((xy[i][0] - ax) * dx + (xy[i][1] - ay) * dy) / L)) if L else 0
            d = math.hypot(xy[i][0] - ax - t * dx, xy[i][1] - ay - t * dy)
            if d > best: best, at = d, i
        if at is not None:
            keep.add(at); stack += [(a, at), (at, b)]
    return [pts[i] for i in sorted(keep)]

def encode(pts):
    """Google's polyline format, 5 decimals (about 1 m)."""
    out = []; last = [0, 0]
    for lon, lat, *_ in pts:
        for k, v in enumerate((round(lat * 1e5), round(lon * 1e5))):
            d = v - last[k]; last[k] = v
            d = ~(d << 1) if d < 0 else d << 1
            while d >= 0x20:
                out.append(chr((0x20 | (d & 0x1f)) + 63)); d >>= 5
            out.append(chr(d + 63))
    return ''.join(out)

def shapes(g):
    """(is_area, [points]) for each part of a run or lift. Holes in areas are dropped."""
    t = g['type']
    if t == 'LineString': yield False, g['coordinates']
    elif t == 'MultiLineString':
        for c in g['coordinates']: yield False, c
    elif t == 'Polygon': yield True, g['coordinates'][0]
    elif t == 'MultiPolygon':
        for c in g['coordinates']: yield True, c[0]
    elif t == 'GeometryCollection':
        for x in g['geometries']: yield from shapes(x)


def main(src, resorts_path, out):
    areas = []
    for line in features(f'{src}/ski_areas.geojson'):
        f = json.loads(line); p = f['properties']
        if not p.get('name') or 'downhill' not in p['activities'] or p['status'] != 'operating': continue
        P = list(points(f['geometry']))
        lats = [q[1] for q in P]; lons = [q[0] for q in P]
        sites = {urlparse(w).netloc.lower().removeprefix('www.') for w in p.get('websites') or []} - SHARED_SITES
        areas.append(dict(id=p['id'], name=norm(p['name']), at=((min(lats) + max(lats)) / 2, (min(lons) + max(lons)) / 2),
                          sites=sites, bearing=(p.get('viewportHint') or {}).get('bearing'), convention=p.get('runConvention')))

    resorts = json.load(open(resorts_path))
    names = {norm(r['name']) for r in resorts} | {norm(n) for v in ALIAS.values() for n in v}
    wanted = collections.defaultdict(list)   # ski area id -> resort indexes
    main_area = {}
    for i, r in enumerate(resorts):
        here = (r['latitude'], r['longitude'])
        near = sorted((a for a in areas if km(here, a['at']) < MAX_KM), key=lambda a: km(here, a['at']))
        mine = []
        for n in ALIAS.get(r['name'], [r['name']]):
            mine += [a for a in near if a['name'] == norm(n)][:1]
        if not mine:
            print('no ski area for', r['name']); continue
        main_area[i] = mine[0]
        # Small neighbours that filter_resorts.py merged into this resort.
        mine += [a for a in near if a not in mine and a['name'] not in names
                 and km(mine[0]['at'], a['at']) < MERGE_KM and a['sites'] & mine[0]['sites']]
        for a in mine: wanted[a['id']].append(i)

    maps = {i: dict(runs=[], lifts=[]) for i in main_area}
    ids = re.compile(r'"id":"([0-9a-f]{40})"')
    def collect(path, kind, make):
        for line in features(path):
            if not any(x in wanted for x in ids.findall(line)): continue   # skip parsing the rest of the world
            f = json.loads(line); p = f['properties']
            hits = {i for a in p['skiAreas'] for i in wanted.get(a['properties']['id'], [])}
            if not hits or p['status'] != 'operating': continue
            item = make(p)
            if item is None: continue
            for area, pts in shapes(f['geometry']):
                one = dict(item, p=encode(simplify([q[:2] for q in pts])))
                if area: one['a'] = 1
                for i in hits: maps[i][kind].append((one, pts))

    def run(p):
        if not USES & set(p['uses']): return None
        d = p.get('difficulty')
        o = dict(n=p.get('name') or p.get('ref'), d=d if d in DIFFICULTIES else None)
        if 'downhill' not in p['uses']: o['u'] = 'park' if 'snow_park' in p['uses'] else 'connection'
        if p.get('gladed'): o['g'] = 1
        return {k: v for k, v in o.items() if v is not None}
    def lift(p):
        if p['liftType'] in ('railway',): return None
        o = dict(n=p.get('name') or p.get('ref'), t=p['liftType'])
        return {k: v for k, v in o.items() if v is not None}
    collect(f'{src}/runs.geojson', 'runs', run)
    collect(f'{src}/lifts.geojson', 'lifts', lift)

    os.makedirs(out, exist_ok=True)
    for old in os.listdir(out):
        if old.endswith('.json'): os.remove(f'{out}/{old}')
    index = []; used = set(); thin = []
    for i, r in enumerate(resorts):
        m = maps.get(i)
        if not m or not (m['runs'] or m['lifts']): print('no map for', r['name']); continue
        P = [q for k in ('runs', 'lifts') for _, pts in m[k] for q in pts]
        lats = [q[1] for q in P]; lons = [q[0] for q in P]
        slug = re.sub(r'[^a-z0-9]+', '-', norm(r['name'])).strip('-') or 'resort'
        if slug in used: slug += f'-{i}'
        used.add(slug)
        a = main_area[i]
        body = dict(convention=a['convention'], bearing=round(a['bearing']) if a['bearing'] is not None else 0,
                    runs=[x for x, _ in m['runs']], lifts=[x for x, _ in m['lifts']])
        json.dump(body, open(f'{out}/{slug}.json', 'w'), ensure_ascii=False, separators=(',', ':'))
        index.append(dict(name=r['name'], file=slug, latitude=r['latitude'], longitude=r['longitude'],
                          box=[round(v, 5) for v in (min(lats), min(lons), max(lats), max(lons))]))
        if len(m['runs']) < 5 or not m['lifts']: thin.append((r['name'], len(m['runs']), len(m['lifts'])))
    json.dump(index, open(f'{out}/index.json', 'w'), ensure_ascii=False, separators=(',', ':'))
    print(len(index), 'maps of', len(resorts), 'resorts;', sum(len(m['runs']) for m in maps.values()), 'runs,',
          sum(len(m['lifts']) for m in maps.values()), 'lifts')
    print('thin:', thin)
    big = sorted(index, key=lambda e: -(e['box'][2] - e['box'][0]))[:6]
    print('largest:', [(e['name'], [round(e['box'][2] - e['box'][0], 3), round(e['box'][3] - e['box'][1], 3)]) for e in big])

main(*sys.argv[1:4])
