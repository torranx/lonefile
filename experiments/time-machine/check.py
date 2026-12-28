# Usage: check.py <answers from run.sh>   Compares them with what traps.py expects, and fails if anything is wrong or missing.
# Any "WRONG" where the app said "safe" blocks a release.
import json,re,sys,os
T="/Users/Shared/Lonefile Test/"
exp=json.load(open(os.path.dirname(os.path.abspath(__file__))+"/expect.json")); rows=[]
txt=open(sys.argv[1]).read()
for l in txt.split("\n"):
    m=re.match(r"   (onlyHere|cantTell)  (.*?)(/ \(\d+\))? \[(\w+)\]: (.*)",l)
    if m: rows.append((m[2],bool(m[3]),m[1],m[5]))
def got(p):
    for r,f,v,why in rows:
        if p==r or p.startswith(r+"/"): return v,why
    return ("safe","") if os.path.lexists(T+p) else ("not listed","")
bad=0; tally={}
for p,e in exp.items():
    v,why=got(p); ok= v==e or e=="safe or not" or e=="not safe" and v!="safe"
    k=(p.split("/")[0] if p.startswith(("Same/","Moved folder 2","Excluded folder")) else p, e, v, re.sub(r"on \w+ \d+, \d+ at.*?[AP]M","on (date)",why)[:120]); tally[k]=tally.get(k,0)+1
    if not ok: bad+=1; print("WRONG:",p,"expected",e,"got",v,why)
for (p,e,v,w),n in tally.items(): print(f"{n:4} {p}: {v}  {w}")
print(f"{len(exp)} checked, {bad} wrong"); print(*[l for l in txt.split("\n") if l.startswith(("Time Machine:","LEFT OPEN","CONTENTS","repo"))],sep="\n")
u=[r for r in rows if r[0] not in exp and not any(p.startswith(r[0]+"/") for p in exp)]; print("listed without a trap:",u[:8])
if bad or not exp or not rows: sys.exit("FAILED: "+(f"{bad} wrong" if bad else "nothing to compare"))
