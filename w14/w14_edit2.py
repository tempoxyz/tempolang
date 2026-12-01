
p='src-tl/xe/xe_nst_d3.tl'
s=open(p).read()
anchor="@total fn xn_hpf(h: u64) -> u64 {"
add='''// The ring's dump for x3's arenas (xe/xe_x3r.tl), served by disk3's
// feeder off L (node/state_disk3_hot.tl d3hd_*): request n tuples from ring
// index i0 on (1 asked, 0 not: tables not adopted, a request still out);
// the answer (0 not yet, 1 still, 2 ask again), with info's words the
// tuples written and P, the committed ring pointer they hold; tuple j
// (i + 1 | h | seen[h], 96 bytes). Never waits.
fn xn_ring_dump_req(i0: u64, n: u64) -> u64 {
    return d3hd_req(i0, n);
}

@span(info, 16) fn xn_ring_dump_get(info: u64) -> u64 {
    let r = d3hd_get();
    if r == 1 {
        store64(info, d3hd_cnt());
        store64(info + 8, d3hd_ptr());
    }
    return r;
}

@span(return, 96) fn xn_ring_dump_at(j: u64) -> u64 {
    return d3hd_t(j);
}

'''
assert anchor in s
s=s.replace(anchor, add+anchor,1)
open(p,'w').write(s)
p='src-tl/xe/xe_nst.tl'
s=open(p).read()
anchor="@total fn xn_hpf(h: u64) -> u64 {"
add='''// The ring's dump (xe_nst_d3.tl over disk3): none in memory.
var xn_dz: [u8; 96];
@total fn xn_ring_dump_req(i0: u64, n: u64) -> u64 {
    return 0;
}

@total @span(info, 16) fn xn_ring_dump_get(info: u64) -> u64 {
    return 0;
}

@total @span(return, 96) fn xn_ring_dump_at(j: u64) -> u64 {
    return bufaddr(xn_dz);
}

'''
assert anchor in s
s=s.replace(anchor, add+anchor,1)
open(p,'w').write(s)
