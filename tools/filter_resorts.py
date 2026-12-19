import json,sys,math
from urllib.parse import urlparse
geo,cur,out=sys.argv[1],sys.argv[2],sys.argv[3]
AERIAL={'chair_lift','gondola','mixed_lift','cable_car','funitel','funicular'}
PUBLIC_CLUB_OK={'Boler Mountain (London Ski Club)','Windham Mountain Club','Mansfield Ski Club'}
RENAME={'Three Summits':'The Summit at Snoqualmie','Alpental':'Alpental (Summit at Snoqualmie)'}
ALWAYS_MERGE={'Summit West','Loveland Valley Ski Area'}
SHARED_OK_EXCLUDE={'snowbird.com','facebook.com','instagram.com','fs.usda.gov',''}
MIN_VERT=100; MERGE_KM=3.0
def km(a,b):
  la1,lo1,la2,lo2=map(math.radians,(a[0],a[1],b[0],b[1]))
  h=math.sin((la2-la1)/2)**2+math.cos(la1)*math.cos(la2)*math.sin((lo2-lo1)/2)**2
  return 12742*math.asin(math.sqrt(h))
stats={}
for f in json.load(open(geo))['features']:
  p=f['properties']
  if not p.get('name'): continue
  st=p.get('statistics') or {}
  lifts=(st.get('lifts') or {}).get('byType') or {}
  aerial=sum(v.get('count',0) for k,v in lifts.items() if k in AERIAL)
  vert=(st.get('maxElevation') or 0)-(st.get('minElevation') or 0)
  reg=((p.get('places') or [{}])[0].get('localized',{}).get('en',{}) or {}).get('region')
  dom={urlparse(w).netloc.lower().removeprefix('www.') for w in (p.get('websites') or [])}-SHARED_OK_EXCLUDE
  stats.setdefault(p['name'],[]).append((reg,aerial,vert,dom))
DOM={}
resorts=json.load(open(cur))
kept=[];dropped=[]
for r in resorts:
  s=stats.get(r['name'])
  if r['country'] not in ('USA','Canada') or not s:
    kept.append((r,99,9999)); continue   # hand-entered resorts elsewhere
  cand=[x for x in s if x[0]==r['region']] or s
  _,aerial,vert,dom=max(cand,key=lambda x:(x[1],x[2]))
  DOM[r['name']]=dom
  name=r['name']
  private=('club' in name.lower()) and name not in PUBLIC_CLUB_OK
  if private or aerial<1 or vert<MIN_VERT:
    dropped.append((name,r['region'],'private club' if private else f'{aerial} chairs, {round(vert)} m')); continue
  kept.append((r,aerial,vert))
# merge neighbours within MERGE_KM, keep the bigger one
kept.sort(key=lambda t:(-t[1],-t[2]))
final=[];merged=[]
for r,a,v in kept:
  pt=(r['latitude'],r['longitude'])
  near=[f for f in final if km(pt,(f['latitude'],f['longitude']))<MERGE_KM and (f['_orig']==r['name'] or DOM.get(f['_orig'],set())&DOM.get(r['name'],set()) or r['name'] in ALWAYS_MERGE)]
  if near: merged.append((r['name'],near[0]['name'])); continue
  r=dict(r); r['_orig']=r['name']; r['name']=RENAME.get(r['name'],r['name']); final.append(r)
for f in final: f.pop('_orig')
final.sort(key=lambda r:(r['country'],r['region'],r['name']))
json.dump(final,open(out,'w'),indent=1,ensure_ascii=False)
print('before',len(resorts),'after',len(final),'dropped',len(dropped),'merged',len(merged))
print('MERGED:',merged)
print('DROPPED sample:',[d for d in dropped if d[1] in ('Washington','Vermont','Colorado')])
