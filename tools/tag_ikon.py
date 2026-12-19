"""Marks Ikon Pass resorts (2026/27, from ikonpass.com/en/destinations, read 2026-12-18) in resorts.json."""
import json, sys
IKON = {
 ("Revelstoke Mountain Resort","British Columbia"),("June Mountain","California"),
 ("Blue Mountain Ski Resort","Ontario"),("The Summit at Snoqualmie","Washington"),
 ("Alpental (Summit at Snoqualmie)","Washington"),("Winter Park Resort","Colorado"),
 ("Lutsen Mountains","Minnesota"),("Sunday River","Maine"),("Black River Basin","Michigan"),
 ("Taos Ski Valley","New Mexico"),("Steamboat Ski Resort","Colorado"),("Sun Peaks Resort","British Columbia"),
 ("Snowshoe Mountain","West Virginia"),("Boyne Highlands Resort","Michigan"),("Killington Resort","Vermont"),
 ("Pico Mountain Resort","Vermont"),("Deer Valley Resort","Utah"),("Aspen Snowmass","Colorado"),
 ("Aspen Highlands","Colorado"),("Aspen Mountain","Colorado"),("Buttermilk","Colorado"),
 ("Stratton Mountain Resort","Vermont"),("Schweitzer Mountain Resort","Idaho"),("Copper Mountain","Colorado"),
 ("Sierra-at-Tahoe Ski Resort","California"),("Crystal Mountain","Washington"),
 ("Banff Sunshine Village","Alberta/British Columbia"),("Lake Louise Ski Area","Alberta"),("Mt Norquay","Alberta"),
 ("Jackson Hole Mountain Resort","Wyoming"),("Eldora","Colorado"),("Alyeska Resort","Alaska"),
 ("Cypress Mountain","British Columbia"),("Blue Mountain Resort","Pennsylvania"),
 ("Sun Valley - Bald Mountain","Idaho"),("Sun Valley - Dollar Mountain","Idaho"),
 ("Loon Mountain Resort","New Hampshire"),("Le Massif","Quebec"),("Alta Ski Area","Utah"),
 ("Solitude Mountain Resort","Utah"),("Red Mountain Resort","British Columbia"),("Snowbasin Resort","Utah"),
 ("Snow Summit","California"),("Boyne Mountain","Michigan"),("Big Sky Resort","Montana"),
 ("Silver Star Mountain Resort","British Columbia"),("Palisades Tahoe Alpine Meadows","California"),
 ("Palisades Tahoe Olympic Valley","California"),("Sugarloaf","Maine"),("Camelback Mountain Resort","Pennsylvania"),
 ("Sugarbush Resort","Vermont"),("Snow Valley Mountain Resort","California"),
 ("Mont Tremblant Resort, Station Mont Tremblant","Quebec"),("Panorama Mountain Resort","British Columbia"),
 ("Brighton Resort","Utah"),("Granite Peak Ski Area","Wisconsin"),("Arapahoe Basin","Colorado"),
 ("Mammoth Mountain","California"),("Snowbird","Utah"),("Mt. Bachelor","Oregon"),
}
RENAME = {"Black River Basin": "Snowriver Mountain Resort", "Snow Summit": "Big Bear (Snow Summit)",
          "Mont Tremblant Resort, Station Mont Tremblant": "Tremblant", "Boyne Highlands Resort": "The Highlands (Boyne)"}
path = sys.argv[1]
data = json.load(open(path))
seen = set()
for r in data:
    key = (r["name"], r["region"])
    if key in IKON:
        seen.add(key); r["ikon"] = True; r["name"] = RENAME.get(r["name"], r["name"])
    else:
        r.pop("ikon", None)
missing = IKON - seen
print("tagged", len(seen), "missing", missing)
json.dump(data, open(path, "w"), indent=1, ensure_ascii=False)
