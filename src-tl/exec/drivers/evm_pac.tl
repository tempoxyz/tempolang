// evm_pac: evm.tl's analysis cache for code loaded by code hash
// (ev_pac_get, the copy tempo.tl's tp_miss_acct hands to an account):
// every cached copy and JUMPDEST map equals a fresh ev_an_build of the same
// bytes (random code with PUSH data holding 0x5b, PUSHes running off the
// end, lengths 1..3000), the same hash and length hit the same entry, the
// same hash with another length or another hash gets its own, ev_analyze
// takes a cached copy as it is and a wrong length through the frame heap,
// and a JUMP through cached code runs as from the state heap. Every
// JUMPDEST map (with its fused-pair marks) also equals a reference walk of
// the code one op at a time, on dense and on sparse code. The
// empty-code-hash test (tempo.tl tp_empty_hash_at) matches keccak256("")
// and nothing one byte off, and gas_set_fork keeps its tables when called
// again with the same schedule while evm.tl's dispatch table follows every
// change (CLZ undefined on Cancun, defined on Osaka, undefined again).
// Prints 'evm_pac ok checks=N' or exits 1.
var pc_bad: u64;
var pc_n: u64;
var pc_rng: u64;

@total fn pc_next() -> u64 {
    pc_rng = wadd(wmul(pc_rng, 6364136223846793005), 1442695040888963407);
    return pc_rng >> 33;
}

fn pc_check(c: u64) -> u64 {
    pc_n = pc_n + 1;
    if c == 0 {
        pc_bad = pc_bad + 1;
        put('F');
        put_num(pc_n);
        put('\n');
    }
    return 0;
}

// ev_an_build's JUMPDEST map at jd against a walk of code[0..n) one op
// at a time: 1 at a JUMPDEST; at a PUSH, DUP or SWAP whose next op o2
// starts inside the code, 255 - o2 (the fused pair ev_run runs in one
// step), except before JUMP or JUMPI, where only a PUSH0..PUSH4 whose
// value is a JUMPDEST gets it, and never for INVALID or SELFDESTRUCT; 0
// elsewhere.
fn pc_ref_same(code: u64, n: u64, jd: u64) -> u64 {
    let isd = arena_alloc(n + 8);
    let i = 0;
    while i < n fuel 1048576 {
        let op = load8(code + i);
        store8(isd + i, 0);
        if op == 0x5b {
            store8(isd + i, 1);
        }
        if op >= 0x60 && op <= 0x7f {
            let e = i + op - 0x5e;
            i = i + 1;
            while i < e && i < n fuel 33 {
                store8(isd + i, 0);
                i = i + 1;
            }
        } else {
            i = i + 1;
        }
    }
    let ok = 1;
    i = 0;
    let next = 0;
    while i < n fuel 1048576 {
        let want = 0;
        if i == next {
            let op = load8(code + i);
            let len = 1;
            if op >= 0x5f && op <= 0x7f {
                len = op - 0x5e;
            }
            next = i + len;
            if op == 0x5b {
                want = 1;
            } else if op >= 0x5f && op <= 0x9f && i + len < n {
                let o2 = load8(code + i + len);
                if o2 == 0x56 || o2 == 0x57 {
                    if op >= 0x80 {
                        want = 255 - o2;
                    } else if op <= 0x63 {
                        let d = 0;
                        let q = 1;
                        while q < len fuel 4 {
                            d = d * 256 + load8(code + i + q);
                            q = q + 1;
                        }
                        if d < n && load8(isd + d) == 1 {
                            want = 255 - o2;
                        }
                    }
                } else if o2 < 0xfe {
                    want = 255 - o2;
                }
            }
        }
        if load8(jd + i) != want {
            ok = 0;
        }
        i = i + 1;
    }
    return ok;
}

// The analysis at code copy p (cached) against a fresh build of code (n).
fn pc_same(p: u64, code: u64, n: u64) -> u64 {
    let sz = ev_an_size(n);
    let f = arena_alloc(sz + 64);
    ev_zero(f, sz);
    ev_an_build(f, code, n);
    let fc = ev_an_code;
    let fj = ev_an_jd;
    ev_analyze(p, n);
    pc_check(ev_an_code == p);
    let ok = 1;
    let i = 0;
    let tot = (n + 47) / 8 * 8 + (n + 8) / 8 * 8;
    while i < tot fuel 1048576 {
        if load8(p + i) != load8(fc + i) {
            ok = 0;
        }
        i = i + 1;
    }
    i = 0;
    while i < n fuel 1048576 {
        if load8(ev_an_jd + i) != load8(fj + i) {
            ok = 0;
        }
        i = i + 1;
    }
    pc_check(ok);
    pc_check(load64(p - 8) == 0);
    pc_check(pc_ref_same(code, n, fj));
    return 0;
}

fn main() -> u64 {
    exec_init();
    pc_rng = 7;
    let code = arena_alloc(4096);
    let h = arena_alloc(64);
    let k = 0;
    while k < 300 fuel 300 {
        let n = 1 + pc_next() % 3000;
        if k % 7 == 0 {
            n = 1 + k % 40;
        }
        let i = 0;
        while i < n fuel 4096 {
            let r = pc_next() % 8;
            let b = pc_next() & 255;
            if k % 3 == 1 {
                // sparse: long runs of plain ops between JUMPDESTs and PUSHes
                r = pc_next() % 48;
                if b >= 0x5b && b <= 0x7f {
                    b = 0x01;
                }
            }
            if r == 0 {
                b = 0x5b;
            } else if r == 1 {
                b = 0x60 + pc_next() % 32;
            }
            store8(code + i, b);
            i = i + 1;
        }
        i = 0;
        while i < 32 fuel 32 {
            store8(h + i, pc_next() & 255);
            i = i + 1;
        }
        let p = ev_pac_get(h, code, n);
        pc_check(p != 0);
        pc_same(p, code, n);
        // the same hash and length: the same entry
        pc_check(ev_pac_get(h, code, n) == p);
        // the same hash, another length: its own entry
        if n > 1 {
            let q = ev_pac_get(h, code, n - 1);
            pc_check(q != 0 && q != p);
            pc_same(q, code, n - 1);
        }
        // another hash: its own entry
        store8(h + 31, load8(h + 31) ^ 1);
        let q2 = ev_pac_get(h, code, n);
        pc_check(q2 != 0 && q2 != p);
        // a cached copy with a wrong length is analysed on the frame heap
        if n > 2 {
            ev_analyze(p, n - 2);
            pc_check(ev_an_code != p);
        }
        k = k + 1;
    }
    // JUMP through a cached copy: 6005 56 00 00 5b 6009 6000 55 -> slot0 = 9
    let jc = arena_alloc(64);
    let bytes = arena_alloc(16);
    store8(jc, 0x60); store8(jc + 1, 5); store8(jc + 2, 0x56); store8(jc + 3, 0); store8(jc + 4, 0);
    store8(jc + 5, 0x5b); store8(jc + 6, 0x60); store8(jc + 7, 9); store8(jc + 8, 0x60); store8(jc + 9, 0); store8(jc + 10, 0x55);
    let jh = arena_alloc(32);
    ev_zero(jh, 32);
    store8(jh, 0x42);
    let jp = ev_pac_get(jh, jc, 11);
    sx_reset();
    let w = w_new();
    let a = w_new();
    w_zero(a);
    store64(a, 0xcccccccccccccccc);
    let c = acct_get(a);
    sx_code[c] = jp;
    sx_clen[c] = 11;
    w_zero(a);
    store64(a, 0xaaaaaaaaaaaaaaaa);
    let s = acct_get(a);
    w_set64(w, 1000000000000);
    w_copy(acct_balance(s), w);
    w_set64(w, 1);
    env_set(ENV_NUMBER, w);
    w_set64(w, 30000000);
    env_set(ENV_GASLIMIT, w);
    w_set64(w, 10);
    env_set(ENV_BASEFEE, w);
    tx_reset();
    tx_set_fork(FORK_CANCUN);
    tx_set(TX_SENDER, a);
    w_zero(a);
    store64(a, 0xcccccccccccccccc);
    tx_set(TX_TO, a);
    w_set64(w, 100000);
    tx_set(TX_GASLIMIT, w);
    w_set64(w, 10);
    tx_set(TX_GASPRICE, w);
    let r = tx_run();
    w_set64(w, 0);
    let o = w_new();
    sto_get(c, w, o);
    pc_check(r == 0 && w_low64(o) == 9);
    pc_check(ev_tab[0x1e] == EV_TBAD);
    // the same schedule again keeps the tables; another rebuilds them, and
    // the next top-level frame's dispatch table follows
    let gv = gas_ver;
    gas_set_fork(FORK_CANCUN, gas_tempo);
    pc_check(gas_ver == gv);
    let og = arena_alloc(8 * 256);
    let q = 0;
    while q < 256 fuel 256 {
        store64(og + 8 * q, op_gas[q] + 1000000 * op_valid[q] + 100000000 * op_dyn[q]);
        q = q + 1;
    }
    let stop = arena_alloc(8);
    store64(stop, 0);
    w_zero(w);
    gas_set_fork(FORK_OSAKA, gas_tempo);
    pc_check(gas_ver != gv);
    ev_exec_frame(stop, 1, c, s, w, 0, 0, 0, 1000, 0);
    pc_check(ev_tab[0x1e] != EV_TBAD);
    gas_set_fork(FORK_CANCUN, gas_tempo);
    ev_exec_frame(stop, 1, c, s, w, 0, 0, 0, 1000, 0);
    pc_check(ev_tab[0x1e] == EV_TBAD);
    q = 0;
    let same = 1;
    while q < 256 fuel 256 {
        if load64(og + 8 * q) != op_gas[q] + 1000000 * op_valid[q] + 100000000 * op_dyn[q] {
            same = 0;
        }
        q = q + 1;
    }
    pc_check(same);
    // keccak256("") is the empty code hash; one byte off is not
    let eh = arena_alloc(32);
    keccak256(eh, 0, eh);
    pc_check(tp_empty_hash_at(eh) == 1);
    q = 0;
    while q < 32 fuel 32 {
        store8(eh + q, load8(eh + q) ^ 0x80);
        pc_check(tp_empty_hash_at(eh) == 0);
        store8(eh + q, load8(eh + q) ^ 0x80);
        q = q + 1;
    }
    if pc_bad != 0 {
        put('F');
        put('A');
        put('I');
        put('L');
        put('\n');
        flush();
        return 1;
    }
    put('e'); put('v'); put('m'); put('_'); put('p'); put('a'); put('c'); put(' '); put('o'); put('k'); put(' ');
    put('c'); put('h'); put('e'); put('c'); put('k'); put('s'); put('=');
    put_num(pc_n);
    put('\n');
    flush();
    return 0;
}
@legacy;
