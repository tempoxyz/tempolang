// gen0 unit test stub node (tests/gen0/run.sh): a storage of 8 words of
// account t_acct, its metered calls counted, for drive.tl and drive_abi.tl.

const NP_OK = 0;
var t_acct: [u8; 20];
var t_keys: [u8; 256];
var t_vals: [u8; 256];
var t_n: u64;
var t_sl: u64;
var t_ss: u64;
var t_gl: u64;
var t_hs: u64;
// the low byte of the account the last read named
var t_la: u64;
var t_fail: u64;

fn nd_alloc(n: u64) -> u64 {
    return arena_alloc(n);
}

fn hd_zero(a: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 1024 {
        store8(a + i, 0);
        i = i + 1;
    }
    return 0;
}

fn hd_copy(d: u64, s: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 1024 {
        store8(d + i, load8(s + i));
        i = i + 1;
    }
    return 0;
}

fn hd_eq(a: u64, b: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 1024 {
        if load8(a + i) != load8(b + i) {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

fn hd_u64_32(out32: u64, v: u64) -> u64 {
    hd_zero(out32, 32);
    let i = 0;
    while i < 8 fuel 8 {
        store8(out32 + 31 - i, (v >> (8 * i)) & 255);
        i = i + 1;
    }
    return 0;
}

// not keccak: the key's bytes, the slot's in the first byte
fn hd_map(out32: u64, key: u64, klen: u64, slot: u64) -> u64 {
    hd_zero(out32, 32);
    hd_copy(out32 + 32 - klen, key, klen);
    store8(out32, 128 + slot);
    return 0;
}

fn hd_map2(out32: u64, key: u64, klen: u64, base32: u64) -> u64 {
    return hd_map(out32, key, klen, load8(base32 + 31));
}

fn t_ent(k32: u64) -> u64 {
    let i = 0;
    while i < t_n fuel 8 {
        if hd_eq(bufaddr(t_keys) + 32 * i, k32, 32) == 1 {
            return i;
        }
        i = i + 1;
    }
    hd_copy(bufaddr(t_keys) + 32 * t_n, k32, 32);
    hd_zero(bufaddr(t_vals) + 32 * t_n, 32);
    t_n = t_n + 1;
    return t_n - 1;
}

fn hd_sload(a20: u64, k32: u64, out32: u64) -> u64 {
    t_la = load8(a20 + 19);
    hd_copy(out32, bufaddr(t_vals) + 32 * t_ent(k32), 32);
    return 0;
}

// the handler's unwarmed read (a packed word a write reads first)
fn hd_peek(a20: u64, k32: u64, out32: u64) -> u64 {
    hd_copy(out32, bufaddr(t_vals) + 32 * t_ent(k32), 32);
    return 0;
}

fn hd_sstore(a20: u64, k32: u64, v32: u64) -> u64 {
    t_hs = t_hs + 1;
    hd_copy(bufaddr(t_vals) + 32 * t_ent(k32), v32, 32);
    return 0;
}

fn np_sload(a20: u64, k32: u64, out32: u64) -> u64 {
    t_sl = t_sl + 1;
    return hd_sload(a20, k32, out32);
}

fn np_sstore(a20: u64, k32: u64, v32: u64) -> u64 {
    t_ss = t_ss + 1;
    hd_copy(bufaddr(t_vals) + 32 * t_ent(k32), v32, 32);
    return 0;
}

fn np_group_load(a20: u64, k32: u64) -> u64 {
    t_gl = t_gl + 1;
    return 0;
}

fn t_want(what: u64, got: u64, want: u64) -> u64 {
    if got != want {
        // the failing check, what it got, what it wanted
        put_num(what);
        put(32);
        put_num(got);
        put(32);
        put_num(want);
        put(10);
        flush();
        t_fail = 1;
    }
    return 0;
}

fn t_count(what: u64, sl: u64, gl: u64, ss: u64) -> u64 {
    t_want(what, t_sl, sl);
    t_want(what + 1, t_gl, gl);
    t_want(what + 2, t_ss, ss);
    t_sl = 0;
    t_gl = 0;
    t_ss = 0;
    return 0;
}

