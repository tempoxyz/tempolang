
import sys,re
P='src-tl/store/'
def sub(path, pairs):
    s=open(path).read()
    for a,b,n in pairs:
        c=s.count(a)
        if c!=n: sys.exit(f"{path}: {a!r} count {c} != {n}")
        s=s.replace(a,b)
    open(path,'w').write(s)
sub(P+'v2.tl',[
("var v2_pending: u64;              // 1: the staged writes' root is computed\n","""// The staged writes: their root not computed yet, or computed (v2_pend_root,
// at v2_root_ver). A root recomputes over whatever was rooted before, and a
// stage, commit, finalization or reset drops it from any state.
machine V2Pend {
    Staged, Rooted;
    * -> Staged;
    * -> Rooted;
}
var v2_pending: V2Pend;
""",1)])
for f in ['v2.tl','v2_merge.tl','v2_wal.tl']:
    s=open(P+f).read()
    s=s.replace('v2_pending = 0;','v2_pending = V2Pend.Staged;').replace('v2_pending = 1;','v2_pending = V2Pend.Rooted;')
    s=s.replace('v2_pending == 0','v2_pending == V2Pend.Staged').replace('v2_pending == 1','v2_pending == V2Pend.Rooted')
    open(P+f,'w').write(s)

