"""Builds the offline terrain heights in SkiFinder/ResortMaps/*.elev, for the maps listed in index.json.

  python3 tools/build_elevation.py SkiFinder/ResortMaps FOLDER_FOR_DOWNLOADED_TILES

Run it after build_maps.py. The heights come from Mapzen's Terrain Tiles on AWS Open Data
(https://registry.opendata.aws/terrain-tiles/), about 1,200 tiles. See README.md for the credits.

File format, little endian: x, y (web mercator, 0 to 1) of the first height; the step between heights;
columns, rows (uint16); then raw deflate of every height in whole meters. Each height is stored as its
difference from left + above - above left, zigzag coded, all low bytes first and then all high bytes.
"""
import json, math, os, struct, subprocess, sys, zlib
from concurrent.futures import ProcessPoolExecutor

ZOOM = 12             # 20 to 38 m between heights, depending on latitude
MARGIN_M = 1400       # terrain around the runs and lifts
MOST = 700_000        # heights per resort; the largest resorts get a coarser grid
SIZE = 256 << ZOOM
URL = 'https://s3.amazonaws.com/elevation-tiles-prod/terrarium/%d/%d/%d.png'


def pixel(lat, lon):
    return (lon + 180) / 360 * SIZE, (1 - math.asinh(math.tan(math.radians(lat))) / math.pi) / 2 * SIZE

def frame(box):
    south, west, north, east = box
    dlat = MARGIN_M / 110574; dlon = dlat / math.cos(math.radians(max(abs(south), abs(north))))
    x0, y0 = pixel(north + dlat, west - dlon); x1, y1 = pixel(south - dlat, east + dlon)
    return int(x0), int(y0), int(x1) + 1, int(y1) + 1

def tiles(f):
    return [(x, y) for y in range(f[1] // 256, (f[3] - 1) // 256 + 1) for x in range(f[0] // 256, (f[2] - 1) // 256 + 1)]

def download(cache, need):
    """Uses curl, which trusts the system's certificates. python.org's Python on a Mac may have none."""
    path = lambda t: f'{cache}/{t[0]}-{t[1]}.png'
    missing = [t for t in need if not os.path.exists(path(t))]
    if not missing: return
    config = ''.join(f'url = "{URL % (ZOOM, *t)}"\noutput = "{path(t)}"\n' for t in missing)
    subprocess.run(['curl', '--fail', '--silent', '--show-error', '--retry', '4', '--remove-on-error',
                    '--parallel', '--parallel-max', '8', '--config', '-'], input=config.encode(), check=True)

def heights(path):
    """256 rows of 256 heights in meters from a terrarium PNG (8-bit RGB, not interlaced)."""
    data = open(path, 'rb').read()
    at = 8; body = b''
    while at < len(data):
        n, kind = struct.unpack('>I4s', data[at:at + 8]); chunk = data[at + 8:at + 8 + n]; at += 12 + n
        if kind == b'IHDR': assert struct.unpack('>IIBBBBB', chunk) == (256, 256, 8, 2, 0, 0, 0), path
        elif kind == b'IDAT': body += chunk
    raw = zlib.decompress(body); above = bytearray(768); rows = []
    for r in range(256):
        kind = raw[r * 769]; line = bytearray(raw[r * 769 + 1:(r + 1) * 769])
        if kind == 1:
            for i in range(3, 768): line[i] = (line[i] + line[i - 3]) & 255
        elif kind == 2:
            for i in range(768): line[i] = (line[i] + above[i]) & 255
        elif kind == 3:
            for i in range(768): line[i] = (line[i] + ((line[i - 3] if i > 2 else 0) + above[i]) // 2) & 255
        elif kind == 4:
            for i in range(768):
                a, c = (line[i - 3], above[i - 3]) if i > 2 else (0, 0); b = above[i]
                pa, pb, pc = abs(b - c), abs(a - c), abs(a + b - 2 * c)
                line[i] = (line[i] + (a if pa <= pb and pa <= pc else b if pb <= pc else c)) & 255
        rows.append([line[i] * 256 + line[i + 1] + line[i + 2] / 256 - 32768 for i in range(0, 768, 3)])
        above = line
    return rows

def build(job):
    folder, cache, entry = job
    x0, y0, x1, y1 = f = frame(entry['box'])
    k = 1
    while ((x1 - x0) // k) * ((y1 - y0) // k) > MOST: k += 1
    parts = {t: heights(f'{cache}/{t[0]}-{t[1]}.png') for t in tiles(f)}
    full = []
    for y in range(y0, y1):
        line = []
        for tx in range(x0 // 256, (x1 - 1) // 256 + 1):
            line += parts[tx, y // 256][y % 256][max(x0 - tx * 256, 0):min(x1 - tx * 256, 256)]
        for i, v in enumerate(line):
            if v < -60: line[i] = max(line[i - 1], 0) if i else 0     # a hole in the source, by the sea
        full.append(line)
    cols, rows = (x1 - x0) // k, (y1 - y0) // k
    if k == 1:      # a light blur takes the pixel steps out of the lines
        def blur(v): return [(v[max(i - 1, 0)] + 2 * v[i] + v[min(i + 1, len(v) - 1)]) / 4 for i in range(len(v))]
        grid = [list(c) for c in zip(*[blur(c) for c in zip(*[blur(r) for r in full])])]
    else:
        grid = [[sum(full[r * k + j][c * k + i] for j in range(k) for i in range(k)) / k / k for c in range(cols)] for r in range(rows)]
    grid = [[round(v) for v in r] for r in grid]
    low = bytearray(); high = bytearray(); above = [0] * cols
    for r in grid:
        left = corner = 0
        for v, b in zip(r, above):
            d = v - (left + b - corner); d = d * 2 if d >= 0 else -d * 2 - 1
            low.append(d & 255); high.append(d >> 8)
            left, corner = v, b
        above = r
    z = zlib.compressobj(9, zlib.DEFLATED, -15)
    data = struct.pack('<dddHH', (x0 + k / 2) / SIZE, (y0 + k / 2) / SIZE, k / SIZE, cols, rows) + z.compress(bytes(low + high)) + z.flush()
    with open(f'{folder}/{entry["file"]}.elev', 'wb') as out: out.write(data)
    return entry['name'], k, len(data), min(map(min, grid)), max(map(max, grid))

def main(folder, cache):
    index = json.load(open(f'{folder}/index.json'))
    os.makedirs(cache, exist_ok=True)
    need = sorted({t for e in index for t in tiles(frame(e['box']))})
    print(len(need), 'tiles', flush=True)
    download(cache, need)
    print('downloaded', flush=True)
    known = {e['file'] + '.elev' for e in index}
    for old in os.listdir(folder):
        if old.endswith('.elev') and old not in known: os.remove(f'{folder}/{old}')
    with ProcessPoolExecutor(max(1, (os.cpu_count() or 2) - 2)) as pool:
        done = list(pool.map(build, [(folder, cache, e) for e in index], chunksize=4))
    print(len(done), 'resorts,', round(sum(d[2] for d in done) / 1e6, 1), 'MB; coarser:', [d[0] for d in done if d[1] > 1])
    print('odd:', [d for d in done if d[3] < -5 or d[4] > 6000 or d[4] - d[3] < 30])

if __name__ == '__main__': main(*sys.argv[1:3])
