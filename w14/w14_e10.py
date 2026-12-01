
p='src-tl/xe/xe_x3r.tl'
s=open(p).read()
anchor="// Before x3_ring_need, on L (x3_hot): a step of the load. It never waits."
add="""// In memory: the whole ring read once an epoch (x4_ring_load's read), its
// reads apart from x3_rfill_n.
fn x3r_mem() -> u64 {
    let p0 = load64(xe_misc() + XM_PTR);
    if p0 >= XE_RN {
        x3r_st = 3;
        return 0;
    }
    let rn = x3_l_rfn;
    let ok = x3_ring_sync(p0, XE_RN);
    x3_l_rfn = rn;
    if ok == 0 {
        x3r_st = 3;
        return 0;
    }
    return x3r_finish();
}

"""
assert anchor in s; s=s.replace(anchor, add+anchor,1)
old="""        x3r_finish();                // in memory: the whole ring read here"""
assert old in s
s=s.replace(old,"""        x3r_mem();                   // in memory: the whole ring read here""")
open(p,'w').write(s)
