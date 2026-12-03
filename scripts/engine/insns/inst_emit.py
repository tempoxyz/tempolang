#!/usr/bin/env python3
# inst_emit.py FILE: measurement-only instrumentation of xe_x3.tl's hot emit
# (not committed): per-part ns totals printed as bwm<i>= on the RESULT line.
# TL_BWM_FINE=1 also times the seen insert and ring write per transaction.
import sys
p = sys.argv[1]
s = open(p).read()


def sub(old, new, cnt=1):
    global s
    if s.count(old) != cnt:
        sys.stderr.write("inst: anchor count %d != %d: %r\n" % (s.count(old), cnt, old[:90]))
        sys.exit(1)
    s = s.replace(old, new)


sub('''fn x3_r3_tick(n: u64) -> u64 {
    if x3_r3e == 0 {
        return 0;
    }
    x3_r3c = wadd(x3_r3c, n);
    if x3_r3c < x3_r3n {
        return 0;
    }
    x3_r3c = 0;
    xn_root_early();
    return 0;
}''', '''var bwm: [u64; 24];
var bwm_k: [u8; 16] = "TL_BWM_FINE=";
var bwm_fine: u64;
var bwm_ik: [u8; 16] = "TL_BWM_INS=";
var bwm_ins: u64;
fn bwm_now() -> u64 {
    if bwm_ins == 1 {
        return imp_ins_now();
    }
    return imp_fast_ns();
}
fn bwm_add(i: u64, t: u64) -> u64 {
    if i < 24 {
        bwm[i] = wadd(bwm[i], t);
    }
    return 0;
}
fn bwm_print() -> u64 {
    let i = 0;
    while i < 16 fuel 16 {
        put(' ');
        put('b');
        put('w');
        put('m');
        put_num(i);
        put('=');
        put_num(bwm[i]);
        i = i + 1;
    }
    return 0;
}
fn x3_r3_tick(n: u64) -> u64 {
    if x3_r3e == 0 {
        return 0;
    }
    x3_r3c = wadd(x3_r3c, n);
    if x3_r3c < x3_r3n {
        return 0;
    }
    x3_r3c = 0;
    let q0 = bwm_now();
    xn_root_early();
    bwm_add(0, wsub(bwm_now(), q0));
    bwm_add(1, 1);
    return 0;
}''')

sub('''        q = q + 1;
    }
    let fm = xi_fm;
    let fma = xi_fixa(XFA_FM) + 12;''', '''        q = q + 1;
    }
    let bq1 = bwm_now();
    bwm_add(2, wsub(bq1, bq0));
    bwm_add(15, n);
    let fm = xi_fm;
    let fma = xi_fixa(XFA_FM) + 12;''')
sub('''    let v = x3_s(X3_SV);
    let n = x3_dn;
    if n > X3_DLN {''', '''    let bq0 = bwm_now();
    let v = x3_s(X3_SV);
    let n = x3_dn;
    if n > X3_DLN {''')
sub('''            store64(tr + XT_HCOLL, h3);
        }
        t2 = t2 + 1;
    }
    return 0;
}''', '''            store64(tr + XT_HCOLL, h3);
        }
        t2 = t2 + 1;
    }
    bwm_add(3, wsub(bwm_now(), bq1));
    return 0;
}''')

sub('''    let z = x3_s(X3_SK);
    hd_zero(z, 32);
    let i = h0;''', '''    let z = x3_s(X3_SK);
    hd_zero(z, 32);
    let bn0 = bwm_now();
    let i = h0;''')
sub('''        i = i + 1;
    }
    let i2 = h0;
    while i2 < h fuel PR_MAXTX {''', '''        i = i + 1;
    }
    let bn1 = bwm_now();
    bwm_add(4, wsub(bn1, bn0));
    let i2 = h0;
    while i2 < h fuel PR_MAXTX {''')
sub('''        hd_u64_32(v, load64(r + XR_VB));
        let ws = 0;
        if load64(x2 + X3_TCF) == 1 {''', '''        hd_u64_32(v, load64(r + XR_VB));
        let ws = 0;
        let bf0 = 0;
        if bwm_fine == 1 {
            bf0 = bwm_now();
        }
        if load64(x2 + X3_TCF) == 1 {''')
sub('''        store64(hd + 8, ws);
        let wr = 0;''', '''        store64(hd + 8, ws);
        let bf1 = 0;
        if bwm_fine == 1 {
            bf1 = bwm_now();
            bwm_add(6, wsub(bf1, bf0));
        }
        let wr = 0;''')
sub('''        store64(hd, wr);
        x3_r3_tick(2);
        i2 = i2 + 1;
    }
    if h > h0 {''', '''        store64(hd, wr);
        if bwm_fine == 1 {
            bwm_add(7, wsub(bwm_now(), bf1));
        }
        x3_r3_tick(2);
        i2 = i2 + 1;
    }
    let bn2 = bwm_now();
    bwm_add(5, wsub(bn2, bn1));
    if h > h0 {''')
sub('''        xe_hptr = hp;
    }
    return 0;
}''', '''        xe_hptr = hp;
    }
    bwm_add(8, wsub(bwm_now(), bn2));
    return 0;
}''')

sub('''    if h > 0 {
        x3_put_bal();
        x3_put_nonce_at(0, h);
        // exec's per-block cache reads the node state again (tempo.tl
        // tp_cache_bound's reset; it is empty here)
        let tm = tp_miss;
        tp_miss = 0;
        sx_reset();
        tp_miss = tm;''', '''    let be0 = bwm_now();
    let be1 = be0;
    if h > 0 {
        x3_put_bal();
        x3_put_nonce_at(0, h);
        // exec's per-block cache reads the node state again (tempo.tl
        // tp_cache_bound's reset; it is empty here)
        let tm = tp_miss;
        tp_miss = 0;
        let bs0 = bwm_now();
        sx_reset();
        be1 = bwm_now();
        bwm_add(9, wsub(be1, bs0));
        tp_miss = tm;''')
sub('''        if x3_r3e == 1 {
            xn_root_early();
        }
    }
    // the journal from here on''', '''        if x3_r3e == 1 {
            xn_root_early();
        }
        let be2 = bwm_now();
        bwm_add(10, wsub(be2, be1));
        be1 = be2;
    }
    // the journal from here on''')
sub('''    x3_jm = xn_jmark();
    // (once an arm: every arm clears it)''', '''    x3_jm = xn_jmark();
    bwm_add(11, wsub(bwm_now(), be1));
    bwm_add(12, h);
    bwm_add(13, wsub(bwm_now(), be0));
    // (once an arm: every arm clears it)''')
sub('''    x3_r3n = xe_getenv(bufaddr(x3_k4), 13);
    if x3_r3n == 0 {''', '''    x3_r3n = xe_getenv(bufaddr(x3_k4), 13);
    bwm_fine = xe_getenv(bufaddr(bwm_k), 12);
    bwm_ins = xe_getenv(bufaddr(bwm_ik), 11);
    if x3_r3n == 0 {''')
sub('''    x3_wprint(0);
    x4_print(0);''', '''    x3_wprint(0);
    bwm_print();
    x4_print(0);''')
sub('''    x3_wprint(1);
    x4_print(1);''', '''    x3_wprint(1);
    bwm_print();
    x4_print(1);''')
open(p, 'w').write(s)
