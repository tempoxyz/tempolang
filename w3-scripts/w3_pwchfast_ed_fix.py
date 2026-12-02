
p='src-tl/node/state_disk3_fx.tl'
s=open(p).read()
def rep(a,b,cnt=1):
    global s
    assert s.count(a)==cnt, (a, s.count(a))
    s=s.replace(a,b)
rep("""fn d3b_wset(h: u64, cap: u64) -> u64 {
    if d3b_x[4] == 1 {
        d3b_chunk(h);
    }""","""fn d3b_wset(h: u64, cap: u64) -> u64 {
    if d3b_x[4] == 1 {
        d3b_x[2] = d3b_x[2] | 2;                   // the last chunk (ovl_cx_dump's hk bit 2)
        d3b_chunk(h);
        d3b_x[2] = d3b_x[2] & 1;
    }""")
rep("""// d3b_x (TL_D3_PWCH): 0 the knob (0 unread, 1 on, 2 off), 1 records a
// chunk waits for, 2 hk, 4""","""// d3b_x (TL_D3_PWCH): 0 the knob (0 unread, 1 on, 2 off), 1 records a
// chunk waits for, 2 hk (with 2 added for the job's last chunk, d3b_wset:
// a chunk before it leaves the keys an earlier one published for it,
// node/state_disk3_rd.tl's chunks), 4""")
open(p,'w').write(s)
p='src-tl/node/state_disk3_rd.tl'
s=open(p).read()
rep("@span(o, cap) fn d3r_cx_ahk(r: u64, o: u64, cap: u64, off: u64) -> u64 {","@span(o, cap) fn d3r_cx_ahk(r: u64, o: u64, cap: u64, off: Off) -> u64 {")
open(p,'w').write(s)
