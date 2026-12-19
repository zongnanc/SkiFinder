"""Marks Epic Pass resorts (2026/27) in resorts.json.

North America list: Epic Pass 2026/27 roster as listed by zrankings.com/epic-pass (updated 2026-10-10,
checked against epicpass.com), read 2026-12-19. Perisher is Vail-owned. Small Midwest Epic areas that
the size filter dropped are added back from tools/resorts_full_860.json so pass holders see them.
"""
import json, sys

EPIC = {
 ("Telluride Ski Area","Colorado"),("Vail","Colorado"),("Beaver Creek Resort (Arrowhead Mountain)","Colorado"),
 ("Breckenridge Ski Resort","Colorado"),("Keystone","Colorado"),("Crested Butte Mountain Resort","Colorado"),
 ("Park City Mountain Resort","Utah"),("Kirkwood Mountain Resort","California"),("Northstar at Tahoe Resort","California"),
 ("Heavenly Mountain Resort","California/Nevada"),("Stevens Pass","Washington"),("Stowe Mountain Resort","Vermont"),
 ("Okemo Mountain","Vermont"),("Mount Snow","Vermont"),("Wildcat Mountain","New Hampshire"),
 ("Attitash Mountain Resort","New Hampshire"),("Mount Sunapee","New Hampshire"),
 ("Crotched Mountain Ski & Ride","New Hampshire"),("Hunter Mountain","New York"),
 ("Seven Springs Mountain Resort","Pennsylvania"),("Hidden Valley Resort","Pennsylvania"),
 ("Laurel Mountain Ski Resort","Pennsylvania"),("Liberty Mountain Resort","Pennsylvania"),
 ("Roundtop Mountain Resort","Pennsylvania"),("Whitetail Resort","Pennsylvania"),
 ("Jack Frost Mountain Resort","Pennsylvania"),("Big Boulder Ski Resort Area","Pennsylvania"),
 ("Afton Alps","Minnesota"),("Paoli Peaks","Indiana"),("Mt Brighton","Michigan"),("Hidden Valley","Missouri"),
 ("Snow Creek","Missouri"),("Alpine Valley","Ohio"),("Boston Mills Ski Resort","Ohio"),
 ("Brandywine Ski Resort","Ohio"),("Mad River Mountain","Ohio"),("Wilmot Mountain","Wisconsin"),
 ("Whistler Blackcomb","British Columbia"),("Fernie Alpine Resort","British Columbia"),
 ("Kicking Horse Resort","British Columbia"),("Kimberley Alpine Resort","British Columbia"),
 ("Nakiska","Alberta"),("Station touristique Stoneham","Quebec"),("Mont-Sainte-Anne","Quebec"),
 ("Perisher","Australia"),
}

path, full = sys.argv[1], sys.argv[2]
data = json.load(open(path))
have = {(r["name"], r["region"]) for r in data} | {(r["name"], r["country"]) for r in data}
for r in json.load(open(full)):
    if (r["name"], r["region"]) in EPIC and (r["name"], r["region"]) not in have:
        data.append(r)
        print("added", r["name"], r["region"])
seen = set()
for r in data:
    key = (r["name"], r["region"]) if (r["name"], r["region"]) in EPIC else (r["name"], r["country"])
    if key in EPIC:
        r["epic"] = True
        seen.add(key)
    else:
        r.pop("epic", None)
print("tagged", len(seen), "missing", sorted(EPIC - seen))
json.dump(data, open(path, "w"), indent=1, ensure_ascii=False)
