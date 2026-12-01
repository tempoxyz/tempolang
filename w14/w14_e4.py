
p='src-tl/xe/xe_x3r.tl'
s=open(p).read()
old1="""        } else if rn > 0 {
            if x3_ring_sync(rs, rn) == 0 {
                return 0;
            }"""
new1="""        } else if rn > 0 {
            if rs >= XE_RN || rn > XE_RN || x3_ring_sync(rs, rn) == 0 {
                return 0;
            }"""
old2="""    if rn > 0 {
        if x3_ring_sync(rs, rn) == 0 {
            return 0;
        }"""
new2="""    if rn > 0 {
        if rs >= XE_RN || rn > XE_RN || x3_ring_sync(rs, rn) == 0 {
            return 0;
        }"""
assert old1 in s and old2 in s
s=s.replace(old1,new1).replace(old2,new2)
open(p,'w').write(s)
