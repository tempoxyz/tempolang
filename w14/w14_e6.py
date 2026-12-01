
p='src-tl/xe/xe_x3r.tl'
s=open(p).read()
s=s.replace("var x3r_info: [u64; 2];","var x3r_info: [u8; 16];          // xn_ring_dump_get's answer: tuples written, P")
s=s.replace("""    let n = x3r_info[0];
    let p = x3r_info[1];
""","""    let n = pf_r64(bufaddr(x3r_info), 16, 0);
    let p = pf_r64(bufaddr(x3r_info), 16, 8);
""")
open(p,'w').write(s)
p='src-tl/xe/xe_nst_d3.tl'
s=open(p).read()
s=s.replace("""        store64(info, d3hd_cnt());
        store64(info + 8, d3hd_ptr());""","""        pf_w64(info, 16, 0, d3hd_cnt());
        pf_w64(info, 16, 8, d3hd_ptr());""")
open(p,'w').write(s)
