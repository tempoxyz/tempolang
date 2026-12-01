
p='src-tl/xe/xe_x3r.tl'
s=open(p).read()
old_start = s.index("    let t0 = imp_now_us();\n    if x4_covered() == 1 {")
old_end = s.index("    let t1 = imp_now_us();", old_start)
body = s[old_start:old_end]
new_body = """    let t0 = imp_now_us();
    if x4_covered() == 1 {
        x3r_finish();
    } else if dump == 0 {
        x3r_mem();                   // in memory: the whole ring read here
    } else {
        x3r_poll();
        // TL_X3R_WAIT=1 (tests): L waits on the feeder for every window,
        // so a short run loads the whole ring through the same install
        let it = 0;
        while x3r_wait == 1 && x3r_st == 0 && it < 4096 fuel 4096 {
            if x3r_out == 1 && xn_ring_dump_wait() == 0 {
                x3r_st = 3;
            } else {
                x3r_poll();
            }
            it = it + 1;
        }
    }
"""
s = s[:old_start] + new_body + s[old_end:]
anchor = "// Before x3_ring_need, on L (x3_hot): a step of the load. It never waits."
poll = """// Over disk3: the last window's answer installed (when it is the one
// asked for), then the next window asked for.
fn x3r_poll() -> u64 {
    if x3r_out == 1 {
        let r = xn_ring_dump_get(bufaddr(x3r_info));
        if r == 1 {
            x3r_out = 0;
            if x3r_ri == x3r_next {
                let k = x3r_take();
                if k == 2 {
                    x3r_st = 3;
                } else if k == 1 {
                    x3r_next = wadd(x3r_next, x3r_rn);
                }
            }
        } else if r == 2 {
            x3r_out = 0;
            x3r_n_ns = wadd(x3r_n_ns, 1);
        }
    }
    if x3r_st == 0 && x3r_next >= XE_RN {
        x3r_finish();
    }
    if x3r_st == 0 && x3r_out == 0 && x3r_next < XE_RN {
        let n = XE_RN - x3r_next;
        if n > X3R_N {
            n = X3R_N;
        }
        if xn_ring_dump_req(x3r_next, n) == 1 {
            x3r_out = 1;
            x3r_ri = x3r_next;
            x3r_rn = n;
        }
    }
    return 0;
}

"""
s = s.replace(anchor, poll + anchor.replace("It never waits.", "It never waits\n// (but with TL_X3R_WAIT=1)."), 1)
s = s.replace('var x3r_k2: [u8; 16] = "TL_X3_STRICT=";', 'var x3r_k2: [u8; 16] = "TL_X3_STRICT=";\nvar x3r_k3: [u8; 16] = "TL_X3R_WAIT=";\nvar x3r_wait: u64;                 // TL_X3R_WAIT: 1 (tests) L waits on the feeder for every window')
s = s.replace("""        x3r_strict = 1;
    }
    return 0;""","""        x3r_strict = 1;
    }
    x3r_wait = 0;
    if xe_getenv(bufaddr(x3r_k3), 12) == 1 {
        x3r_wait = 1;
    }
    return 0;""",1)
s = s.replace("// TL_X3_STRICT=1 (tests): once covered", "// TL_X3R_WAIT=1 (tests): L waits on the feeder for every window in its\n// first step, so a short run covers through the same install.\n// TL_X3_STRICT=1 (tests): once covered",1)
open(p,'w').write(s)
for p, body in [('src-tl/xe/xe_nst_d3.tl', '''// Tests (TL_X3R_WAIT=1): wait for the dump's answer, up to 60 s. 1 once
// answered, 0 not.
fn xn_ring_dump_wait() -> u64 {
    let n = 0;
    while n < 60000 fuel 60000 {
        if d3hd_get() != 0 {
            return 1;
        }
        v2wd_nap(1000);
        n = n + 1;
    }
    return 0;
}

'''), ('src-tl/xe/xe_nst.tl', '''@total fn xn_ring_dump_wait() -> u64 {
    return 0;
}

''')]:
    s=open(p).read()
    a = "@span(return, 96) fn xn_ring_dump_at(j: u64) -> u64 {" if 'd3' in p else "@total @span(return, 96) fn xn_ring_dump_at(j: u64) -> u64 {"
    assert a in s
    s=s.replace(a, body + a,1)
    open(p,'w').write(s)
