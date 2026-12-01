
p='src-tl/xe/xe_x3r.tl'
s=open(p).read()
s=s.replace('var x3r_wait: u64;                 // TL_X3R_WAIT: 1 (tests) L waits on the feeder for every window',
'''var x3r_wait: u64;                 // TL_X3R_WAIT: 1 (tests) L waits on the feeder for every window
var x3r_k4: [u8; 16] = "TL_X3R_CHECK=";
var x3r_check: u64;                // TL_X3R_CHECK: 1 (tests) every slot installed read back from the node; a difference halts (75)
var x3r_n_chk: u64;
var x3r_ci: [u8; 32];
var x3r_ck: [u8; 32];
var x3r_cv: [u8; 32];''')
s=s.replace("""    x3r_wait = 0;
    if xe_getenv(bufaddr(x3r_k3), 12) == 1 {
        x3r_wait = 1;
    }""","""    x3r_wait = 0;
    if xe_getenv(bufaddr(x3r_k3), 12) == 1 {
        x3r_wait = 1;
    }
    x3r_check = 0;
    if xe_getenv(bufaddr(x3r_k4), 13) == 1 {
        x3r_check = 1;
    }""")
anchor="// (w) and (i): the answered window installed."
chk='''// TL_X3R_CHECK=1: slot i just installed with hash rs and seen value e
// read back from the node at the tip: ring[i] must be the hash, and
// seen[hash] e or 0 (I2's second case). A difference halts (75).
@span(rs, 32) fn x3r_chk(i: u64, rs: u64, e: u64) -> u64 {
    let ci = bufaddr(x3r_ci);
    let ck = bufaddr(x3r_ck);
    let cv = bufaddr(x3r_cv);
    let nm = xe_fixa_nm();
    hd_u64_32(ci, i);
    hd_map(ck, ci, 32, HD_RING);
    if xn_rd(nm, ck, 0, cv) == 0 || mem_eq(cv, rs, 32) == 0 {
        exit(75);
    }
    if xe_w32z(rs) == 0 {
        hd_map(ck, rs, 32, HD_SEEN);
        if xn_rd(nm, ck, 0, cv) == 0 || hd_iszero(cv, 24) == 0 {
            exit(75);
        }
        let nv = bswap(load64(cv + 24));
        if nv != e && nv != 0 {
            exit(75);
        }
    }
    x3r_n_chk = wadd(x3r_n_chk, 1);
    return 0;
}

'''
s=s.replace(anchor, chk+anchor,1)
old="""            let e = bswap(load64(tu + 88));
            if e != 0 && xe_w32z(rs) == 0 && xe_seen_find(mm, rs) == 0 {
                xe_seen_put(mm, rs, i, e);
            }"""
new="""            let e = bswap(load64(tu + 88));
            if e != 0 && xe_w32z(rs) == 0 && xe_seen_find(mm, rs) == 0 {
                xe_seen_put(mm, rs, i, e);
            }
            if x3r_check == 1 {
                x3r_chk(i, rs, e);
            }"""
assert old in s; s=s.replace(old,new)
s=s.replace("""    put(' '); put('x'); put('3'); put('r'); put('_'); put('n'); put('s'); put('=');
    put_num(x3r_n_ns);""","""    put(' '); put('x'); put('3'); put('r'); put('_'); put('n'); put('s'); put('=');
    put_num(x3r_n_ns);
    if x3r_check == 1 {
        put(' '); put('x'); put('3'); put('r'); put('_'); put('c'); put('h'); put('k'); put('=');
        put_num(x3r_n_chk);
    }""")
s=s.replace("// TL_X3_STRICT=1 (tests): once covered","// TL_X3R_CHECK=1 (tests): every slot a window installs is read back from\n// the node at the tip (its hash, and its hash's seen value: equal, or 0);\n// a difference halts (75). x3r_chk counts them.\n// TL_X3_STRICT=1 (tests): once covered",1)
open(p,'w').write(s)
