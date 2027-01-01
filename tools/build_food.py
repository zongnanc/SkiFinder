"""Adds the restaurants, cafes and bars near the runs and lifts to the maps in SkiFinder/ResortMaps.

Run it after build_maps.py, which writes the maps without them. It asks the Overpass API (OpenStreetMap's search)
a few resorts at a time and keeps the answers in CACHE_FOLDER, so a second run doesn't ask again.

  python3 tools/build_food.py CACHE_FOLDER SkiFinder/ResortMaps

Data © OpenStreetMap contributors (ODbL).
"""
import json, math, os, ssl, sys, time, urllib.parse, urllib.request

# Some Python installs on the Mac don't know where macOS keeps its certificates.
TRUST = ssl.create_default_context(cafile='/etc/ssl/cert.pem' if os.path.exists('/etc/ssl/cert.pem') else None)
SERVER = 'https://overpass-api.de/api/interpreter'
KINDS = {'restaurant': 'restaurant', 'fast_food': 'restaurant', 'food_court': 'restaurant', 'alpine_hut': 'restaurant',
         'cafe': 'cafe', 'bar': 'bar', 'pub': 'bar', 'biergarten': 'bar'}
AT_ONCE = 15       # resorts in one question
NEAR_RUN_M = 100   # how far it may be from a run or lift
NEAR_BASE_M = 200  # or from the bottom or top of a lift
MARGIN = 0.003     # degrees around the runs and lifts


def ask(boxes):
    parts = []
    for b in boxes:
        box = ','.join(f'{v:.4f}' for v in (b[0] - MARGIN, b[1] - MARGIN * 1.5, b[2] + MARGIN, b[3] + MARGIN * 1.5))
        parts.append(f'nwr["amenity"~"^(restaurant|cafe|bar|pub|fast_food|food_court|biergarten)$"]({box});nwr["tourism"="alpine_hut"]({box});')
    query = f'[out:json][timeout:90];({"".join(parts)});out tags center;'
    for wait in (0, 15, 40, 80):
        time.sleep(wait)
        try:
            request = urllib.request.Request(SERVER, urllib.parse.urlencode({'data': query}).encode(), {'User-Agent': 'SkiMapBuilder/1.0'})
            with urllib.request.urlopen(request, timeout=100, context=TRUST) as answer: found = json.load(answer)
            if 'error' not in found.get('remark', ''): return found['elements']
            print('  again:', found['remark'][:100], flush=True)
        except Exception as problem: print('  again:', problem, flush=True)
    raise SystemExit('The server keeps refusing. Run it again later.')

def decode(text):
    """build_maps.py's polylines, as (lat, lon)."""
    out = []; i = 0; last = [0, 0]
    while i < len(text):
        for k in (0, 1):
            shift = value = 0
            while True:
                c = ord(text[i]) - 63; i += 1
                value |= (c & 0x1f) << shift; shift += 5
                if c < 0x20: break
            last[k] += ~(value >> 1) if value & 1 else value >> 1
        out.append((last[0] / 1e5, last[1] / 1e5))
    return out

def main(cache, maps):
    os.makedirs(cache, exist_ok=True)
    index = json.load(open(f'{maps}/index.json'))
    groups = [index[i:i + AT_ONCE] for i in range(0, len(index), AT_ONCE)]
    for n, group in enumerate(groups):
        path = f'{cache}/{n}.json'
        if os.path.exists(path): continue
        started = time.time()
        found = ask([e['box'] for e in group])
        json.dump(found, open(path, 'w'))
        print(f'{n + 1} of {len(groups)}: {len(found)} in {time.time() - started:.0f} s', flush=True)
        time.sleep(2)
    counts = []
    for n, group in enumerate(groups):
        found = json.load(open(f'{cache}/{n}.json'))
        for e in group:
            path = f'{maps}/{e["file"]}.json'
            body = json.load(open(path))
            ky = 110574; kx = 111320 * math.cos(math.radians((e['box'][0] + e['box'][2]) / 2))
            lines = [(k, [(lon * kx, lat * ky) for lat, lon in decode(x['p'])]) for k in ('runs', 'lifts') for x in body[k]]
            ends = [q for k, line in lines if k == 'lifts' for q in (line[0], line[-1])]
            def away(x, y):
                best = 1e9
                for _, line in lines:
                    for (ax, ay), (bx, by) in zip(line, line[1:]):
                        dx, dy = bx - ax, by - ay; size = dx * dx + dy * dy
                        t = max(0, min(1, ((x - ax) * dx + (y - ay) * dy) / size)) if size else 0
                        best = min(best, math.hypot(x - ax - t * dx, y - ay - t * dy))
                return best
            food = []
            for f in found:
                tags = f['tags']; at = f.get('center', f); lat, lon = at['lat'], at['lon']
                kind = KINDS.get(tags.get('amenity')) or KINDS.get(tags.get('tourism'))
                if not kind or tags.get('access') in ('private', 'no'): continue
                # In the Alps huts serve food. In America they're mostly empty cabins for hikers.
                if tags.get('amenity') not in KINDS and body['convention'] != 'europe': continue
                if not (e['box'][0] - MARGIN < lat < e['box'][2] + MARGIN and e['box'][1] - MARGIN * 2 < lon < e['box'][3] + MARGIN * 2): continue
                x, y = lon * kx, lat * ky
                near = min((math.hypot(x - a, y - b) for a, b in ends), default=1e9)
                if near > NEAR_BASE_M and away(x, y) > NEAR_RUN_M: continue
                name = (tags.get('name:en') or tags.get('name') or '').strip()
                # The same place is sometimes drawn twice, as a building and as a point.
                if any(name == g.get('n', '') and math.hypot(x - g['lon'] * kx, y - g['lat'] * ky) < 80 for g in food): continue
                food.append({**({'n': name} if name else {}), 't': kind, 'lat': round(lat, 5), 'lon': round(lon, 5)})
            body.pop('food', None)
            if food: body['food'] = sorted(food, key=lambda g: (g.get('n', '~'), g['lat']))
            json.dump(body, open(path, 'w'), ensure_ascii=False, separators=(',', ':'))
            counts.append((len(food), e['name']))
    counts.sort(reverse=True)
    print(sum(c for c, _ in counts), 'places;', sum(c > 0 for c, _ in counts), 'of', len(counts), 'resorts have some')
    print('most:', counts[:12])

if __name__ == '__main__': main(*sys.argv[1:3])
