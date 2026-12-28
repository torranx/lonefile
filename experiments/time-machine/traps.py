# Usage: traps.py make | change   See run.sh. "change" can only be used once per "make".
import json,os,random,subprocess,sys
T="/Users/Shared/Lonefile Test/"; HERE=os.path.dirname(os.path.abspath(__file__))+"/"; exp={}
X="com.apple.metadata:com_apple_backup_excludeItem";
def data(n=2000): return random.Random(len(exp)+99).randbytes(n)
def keepdate(p,f):
    st=os.stat(p); f(p); os.utime(p,ns=(st.st_atime_ns,st.st_mtime_ns))
def put(p,b):
    with open(p,"r+b" if os.path.exists(p) else "wb") as h: h.write(b)
def expect(p,a): exp[p]=a
def git(*a): subprocess.run(["git","-C",T+"repo","-c","user.name=t","-c","user.email=t@example.invalid","-c","commit.gpgsign=false",*a],check=True,capture_output=True)
if sys.argv[1]=="make":
    r=random.Random(1)
    def new(p,n=2000,date=None):
        os.makedirs(os.path.dirname(T+p),exist_ok=True); open(T+p,"xb").write(r.randbytes(n))
        if date: os.utime(T+p,(date,date))
    for d in range(30):
        for f in range(100): new(f"Same/{d}/photo {d*100+f}.jpg",r.randrange(500,9000),1763675700+d*100+f)
    for d in ("Edited","Same size","Older date","Moved away","Moved folder/Inner","Renamed","Permissions","Excluded files","Excluded folder","Deleted later"):
        for i in range(5): new(f"{d}/doc {i}.pdf",date=1784722000+i)
    for p in ("Index.zip","Data/a.jpg"): new("Report.pages/"+p)
    subprocess.run(["tmutil","addexclusion",T+"Excluded files/doc 0.pdf",T+"Excluded folder"],check=True)
    os.mkdir(T+"repo"); git("init","-q","-b","main"); open(T+"repo/a","w").write("a"); git("add","a"); git("commit","-qm","in the backup")
    print("made"); sys.exit()
# edits
open(T+"Edited/doc 0.pdf","ab").write(b"more"); expect("Edited/doc 0.pdf","onlyHere")
open(T+"Edited/new.tmp","wb").write(data(2100)); os.replace(T+"Edited/new.tmp",T+"Edited/doc 1.pdf"); expect("Edited/doc 1.pdf","onlyHere")
put(T+"Same size/doc 0.pdf",data()); expect("Same size/doc 0.pdf","onlyHere")
keepdate(T+"Same size/doc 1.pdf",lambda p:put(p,data())); expect("Same size/doc 1.pdf","not safe")
st=os.stat(T+"Same size/doc 2.pdf"); open(T+"Same size/x","wb").write(data()); os.utime(T+"Same size/x",ns=(st.st_atime_ns,st.st_mtime_ns)); os.replace(T+"Same size/x",T+"Same size/doc 2.pdf"); expect("Same size/doc 2.pdf","not safe")
# replaced by a file with an older date
for i,n in ((0,2000),(1,1500)):
    p=T+f"Older date/doc {i}.pdf"; open(T+"Older date/x","wb").write(data(n)); os.utime(T+"Older date/x",(10**9,10**9)); os.replace(T+"Older date/x",p); expect(f"Older date/doc {i}.pdf","onlyHere")
# moves and renames
os.mkdir(T+"Moved here"); os.rename(T+"Moved away/doc 0.pdf",T+"Moved here/doc 0.pdf"); expect("Moved here/doc 0.pdf","onlyHere")
os.rename(T+"Moved folder",T+"Moved folder 2"); [expect(f"Moved folder 2/Inner/doc {i}.pdf","onlyHere") for i in range(5)]
os.rename(T+"Renamed/doc 0.pdf",T+"Renamed/doc zero.pdf"); expect("Renamed/doc zero.pdf","onlyHere")
a,b=T+"Renamed/doc 1.pdf",T+"Renamed/doc 2.pdf"; os.rename(a,T+"Renamed/x"); os.rename(b,a); os.rename(T+"Renamed/x",b); expect("Renamed/doc 1.pdf","not safe"); expect("Renamed/doc 2.pdf","not safe")
subs=sorted(os.listdir(T+"Same")); a,b=T+"Same/"+subs[0],T+"Same/"+subs[1]; os.rename(a,T+"Same/x"); os.rename(b,a); os.rename(T+"Same/x",b)
for d in subs[:2]:
    for f in os.listdir(T+"Same/"+d): expect(f"Same/{d}/{f}","not safe")
# details only: contents are the same, so still safe
os.chmod(T+"Permissions/doc 0.pdf",0o600); subprocess.run(["xattr","-w","com.apple.lastuseddate#PS","x",T+"Permissions/doc 1.pdf"]); os.link(T+"Permissions/doc 2.pdf",T+"Permissions/link.pdf")
for i in range(3): expect(f"Permissions/doc {i}.pdf","safe")
expect("Permissions/link.pdf","onlyHere")
# new
open(T+"New.pdf","wb").write(data()); expect("New.pdf","onlyHere"); open(T+"New but old date.pdf","wb").write(data()); os.utime(T+"New but old date.pdf",(10**9,10**9)); expect("New but old date.pdf","onlyHere")
# left out then, not now; and left out now, not then
subprocess.run(["tmutil","removeexclusion",T+"Excluded files/doc 0.pdf"]); expect("Excluded files/doc 0.pdf","onlyHere")
subprocess.run(["tmutil","addexclusion",T+"Excluded files/doc 1.pdf"]); expect("Excluded files/doc 1.pdf","safe or not")
subprocess.run(["tmutil","removeexclusion",T+"Excluded folder"]); [expect(f"Excluded folder/doc {i}.pdf","onlyHere") for i in range(5)]
# one file inside a package
open(T+"Report.pages/Index.zip","ab").write(b"x"); expect("Report.pages","onlyHere")
os.remove(T+"Deleted later/doc 0.pdf"); expect("Deleted later/doc 0.pdf","not listed")
git("commit","-q","--allow-empty","-m","after the backup"); open(T+"repo/a","a").write("x"); git("stash")
json.dump(exp,open(HERE+"expect.json","w"),indent=0); print(len(exp),"answers expected")
