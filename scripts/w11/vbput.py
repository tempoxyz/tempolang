
p='src-tl/store/drivers/v3_rt_bench.tl'; s=open(p).read()
s=s.replace("""    if m == 12 || m == 13 {
        return vb_destroy(m, n, q);
    }""","""    if m == 12 || m == 13 {
        return vb_destroy(m, n, q);
    }
    if m == 14 || m == 15 {
        return vb_put(m, n, q);
    }""")
s=s.replace("""// Mode 10: q more slot keys""","""// Modes 14 and 15: the write path bk_state_sstore runs on L. Blocks of
// VB_PB puts of random resident keys, each a first write in its block
// (v3t_sfind, v3t_sget, then v3t_sput with a fresh value), the block
// sealed and committed as the node's are; mode 15 runs the same without
// the put (the difference is v3t_sput: v3t_sown's version and journal).
// Prints "put <ns per put> blocks <b>" over q puts, the commits outside
// the timer.
const VB_PB = 16384;
fn vb_put(m: u64, n: u64, q: u64) -> u64 {
    let k = bufaddr(vb_key);
    let kp = mpt_sl(k, 52, 0, 20);
    let ks = mpt_sl(k, 52, 20, 32);
    let g = bufaddr(vb_out);
    let v = bufaddr(vb_val);
    let done = 0;
    let tt = 0;
    let b = 0;
    while done < q && b < 1000000 fuel 1000000 {
        let x = v3t_begin();
        if x == V3T_NONE {
            return 1;
        }
        let t0 = vb_now();
        let j = 0;
        while j < VB_PB && done < q fuel VB_PB {
            vb_mk(st_seed_mix(wadd(wmul(b, VB_PB), j)) % n, k);
            let e = v3t_sfind(kp, ks);
            if e != 0 {
                v3t_sget(e, g);
                if m == 14 {
                    pf_w64(v, 32, 8, wadd(done, 1));
                    v3t_sput(v3t_own(3), e, v);
                }
            }
            j = j + 1;
            done = done + 1;
        }
        tt = wadd(tt, wsub(vb_now(), t0));
        v3t_seal();
        if v3t_commit1(v3t_own(4), x) != 0 {
            return 1;
        }
        v3t_ahead();
        b = b + 1;
    }
    put('p');
    put('u');
    put('t');
    put(' ');
    put_num(tt / q);
    put('.');
    put_num((tt * 10 / q) % 10);
    put(' ');
    put('b');
    put(' ');
    put_num(b);
    put(10);
    flush();
    return 0;
}

// Mode 10: q more slot keys""")
open(p,'w').write(s)
