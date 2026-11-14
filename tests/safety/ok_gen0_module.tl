// A copy of gen0 output as the node links it: node/pc_lg.tl, two stand-in hooks and
// gen0's module of examples/precompiles/nonce.tl (node/pc_lg_nonce.tl), all
// checked by default: the @pre on each op and the @range workspace pointer
// prove every w + k and a + k. reject_gen0_nopre.tl drops one @pre.
// Runs: exit 0.

const LR_FAULT = 4294967295;

@trusted("raw limb load of a 32-byte word; @pre and a halting check keep i inside the word") @pre(i < 4) fn lr_ld(a: u64, i: u64) -> u64 {
    if i >= 4 {
        exit(70);
    }
    return load64(a + i * 8);
}

@trusted("raw limb store of a 32-byte word; @pre and a halting check keep i inside the word") @pre(i < 4) fn lr_st(d: u64, i: u64, v: u64) -> u64 {
    if i >= 4 {
        exit(70);
    }
    store64(d + i * 8, v);
    return 0;
}

@trusted("arena allocation of a module's workspace at its first op") fn lr_alloc(n: u64) -> u64 {
    return arena_alloc(n);
}

fn lr_zero(d: u64) -> u64 {
    lr_st(d, 0, 0);
    lr_st(d, 1, 0);
    lr_st(d, 2, 0);
    lr_st(d, 3, 0);
    return 0;
}

fn lr_set(d: u64, l0: u64, l1: u64, l2: u64, l3: u64) -> u64 {
    lr_st(d, 0, l0);
    lr_st(d, 1, l1);
    lr_st(d, 2, l2);
    lr_st(d, 3, l3);
    return 0;
}

fn lr_copy(d: u64, a: u64) -> u64 {
    return lr_set(d, lr_ld(a, 0), lr_ld(a, 1), lr_ld(a, 2), lr_ld(a, 3));
}

fn lr_cmp(a: u64, b: u64) -> u64 {
    let k = 0;
    while k < 4 fuel 4 {
        let x = lr_ld(a, 3 - k);
        let y = lr_ld(b, 3 - k);
        if x < y {
            return 0;
        }
        if x > y {
            return 2;
        }
        k = k + 1;
    }
    return 1;
}

fn lr_iszero(a: u64) -> u64 {
    return (lr_ld(a, 0) | lr_ld(a, 1) | lr_ld(a, 2) | lr_ld(a, 3)) == 0;
}

fn lr_hi128(a: u64) -> u64 {
    return (lr_ld(a, 2) | lr_ld(a, 3)) != 0;
}

fn lr_add(d: u64, a: u64, b: u64) -> u64 {
    let a0 = lr_ld(a, 0);
    let a1 = lr_ld(a, 1);
    let a2 = lr_ld(a, 2);
    let a3 = lr_ld(a, 3);
    let b0 = lr_ld(b, 0);
    let b1 = lr_ld(b, 1);
    let b2 = lr_ld(b, 2);
    let b3 = lr_ld(b, 3);
    let r0 = adc(a0, b0, 0);
    let r1 = adc(a1, b1, carry());
    let r2 = adc(a2, b2, carry());
    let r3 = adc(a3, b3, carry());
    let c = carry();
    lr_set(d, r0, r1, r2, r3);
    return c;
}

fn lr_sub(d: u64, a: u64, b: u64) -> u64 {
    let a0 = lr_ld(a, 0);
    let a1 = lr_ld(a, 1);
    let a2 = lr_ld(a, 2);
    let a3 = lr_ld(a, 3);
    let b0 = lr_ld(b, 0);
    let b1 = lr_ld(b, 1);
    let b2 = lr_ld(b, 2);
    let b3 = lr_ld(b, 3);
    let r0 = sbb(a0, b0, 0);
    let r1 = sbb(a1, b1, carry());
    let r2 = sbb(a2, b2, carry());
    let r3 = sbb(a3, b3, carry());
    let c = carry();
    lr_set(d, r0, r1, r2, r3);
    return c;
}
@trusted("hook: test cells") fn tlg_nonce_get(d: u64, s: u64, k0: u64, k1: u64) -> u64 {
    return lr_zero(d);
}
@trusted("hook: test cells") fn tlg_nonce_put(s: u64, k0: u64, k1: u64, v: u64) -> u64 {
    return 0;
}

const tlg_nonce_E_InvalidNonceKey = 1;
const tlg_nonce_E_NonceOverflow = 2;
const tlg_nonce_E_InvalidExpiringNonceExpiry = 3;
const tlg_nonce_E_ExpiringNonceReplay = 4;
const tlg_nonce_E_WitnessMismatch = 5;
const tlg_nonce_E_ExpiringNonceSetFull = 6;
const tlg_nonce_S_nonces = 0;
const tlg_nonce_S_expiring_nonce_seen = 1;
const tlg_nonce_S_expiring_nonce_ring = 2;
const tlg_nonce_S_expiring_nonce_ring_ptr = 3;
const tlg_nonce_S_block_timestamp = 4;
const tlg_nonce_O_increment_nonce = 0;
const tlg_nonce_O_check_and_mark_expiring_nonce = 1;
const tlg_nonce_C_U64_MAX = 0;
const tlg_nonce_C_MAX_EXPIRY_SECS = 1;
const tlg_nonce_C_CAPACITY = 2;
const tlg_nonce_N_OPS = 2;

@pre(a < 140737488355328) fn tlg_nonce_increment_nonce(a: u64) -> u64 {
    tlg_nonce_ws();
    let w = tlg_nonce_w;
    let c = 0;
    c = 0;
    if lr_cmp(a + 32, w) != 1 {
        c = 1;
    }
    if c == 0 {
        return 1;
    }
    c = 0;
    tlg_nonce_get(w + 1056, 0, a, a + 32);
    lr_set(w + 1088, 18446744073709551615, 0, 0, 0);
    if lr_cmp(w + 1056, w + 1088) == 0 {
        c = 1;
    }
    if c == 0 {
        return 2;
    }
    lr_set(w + 1056, 1, 0, 0, 0);
    tlg_nonce_get(w + 1088, 0, a, a + 32);
    if lr_add(w + 1120, w + 1088, w + 1056) != 0 {
        return LR_FAULT;
    }
    tlg_nonce_put(0, a, a + 32, w + 1120);
    return 0;
}

@pre(a < 140737488355328) fn tlg_nonce_check_and_mark_expiring_nonce(a: u64) -> u64 {
    tlg_nonce_ws();
    let w = tlg_nonce_w;
    let c = 0;
    c = 0;
    tlg_nonce_get(w + 1056, 4, w, w);
    if lr_cmp(a + 32, w + 1056) == 2 {
        c = 1;
    }
    if c == 0 {
        return 3;
    }
    c = 0;
    tlg_nonce_get(w + 1056, 4, w, w);
    if lr_sub(w + 1088, a + 32, w + 1056) != 0 {
        return LR_FAULT;
    }
    lr_set(w + 1120, 300, 0, 0, 0);
    if lr_cmp(w + 1088, w + 1120) != 2 {
        c = 1;
    }
    if c == 0 {
        return 3;
    }
    c = 0;
    tlg_nonce_get(w + 1056, 1, a, w);
    tlg_nonce_get(w + 1088, 4, w, w);
    if lr_cmp(w + 1056, w + 1088) != 2 {
        c = 1;
    }
    if c == 0 {
        return 4;
    }
    c = 0;
    tlg_nonce_get(w + 1056, 3, w, w);
    if lr_cmp(a + 64, w + 1056) == 1 {
        c = 1;
    }
    if c == 0 {
        return 5;
    }
    c = 0;
    tlg_nonce_get(w + 1056, 3, w, w);
    tlg_nonce_get(w + 1088, 2, w + 1056, w);
    if lr_cmp(w + 1088, w) != 1 {
        c = 1;
    }
    if c == 1 {
        c = 0;
        tlg_nonce_get(w + 1056, 2, a + 64, w);
        tlg_nonce_get(w + 1088, 1, w + 1056, w);
        tlg_nonce_get(w + 1120, 4, w, w);
        if lr_cmp(w + 1088, w + 1120) != 2 {
            c = 1;
        }
        if c == 0 {
            return 6;
        }
        tlg_nonce_get(w + 1056, 2, a + 64, w);
        tlg_nonce_put(1, w + 1056, w, w);
    }
    tlg_nonce_get(w + 1056, 3, w, w);
    tlg_nonce_put(2, w + 1056, w, a);
    tlg_nonce_put(1, a, w, a + 32);
    c = 0;
    tlg_nonce_get(w + 1056, 3, w, w);
    lr_set(w + 1088, 1, 0, 0, 0);
    if lr_add(w + 1120, w + 1056, w + 1088) != 0 {
        return LR_FAULT;
    }
    lr_set(w + 1152, 3000000, 0, 0, 0);
    if lr_cmp(w + 1120, w + 1152) == 0 {
        c = 1;
    }
    if c == 1 {
        lr_set(w + 1056, 1, 0, 0, 0);
        tlg_nonce_get(w + 1088, 3, w, w);
        if lr_add(w + 1120, w + 1088, w + 1056) != 0 {
            return LR_FAULT;
        }
        tlg_nonce_put(3, w, w, w + 1120);
    } else {
        tlg_nonce_put(3, w, w, w);
    }
    return 0;
}

@range(140737488355328) var tlg_nonce_w: u64;

fn tlg_nonce_ws() -> u64 {
    if tlg_nonce_w == 0 {
        let p = lr_alloc(1184);
        if p < 140737488355328 {
            tlg_nonce_w = p;
            lr_zero(p);
            lr_set(p + 544, 18446744073709551615, 0, 0, 0);
            lr_set(p + 576, 300, 0, 0, 0);
            lr_set(p + 608, 3000000, 0, 0, 0);
        }
    }
    return tlg_nonce_w;
}

@pre(c < 3) fn tlg_nonce_const(c: u64) -> u64 {
    tlg_nonce_ws();
    return tlg_nonce_w + 544 + 32 * c;
}

@pre(a < 140737488355328) fn tlg_nonce_call(op: u64, a: u64) -> u64 {
    if op == 0 {
        return tlg_nonce_increment_nonce(a);
    }
    if op == 1 {
        return tlg_nonce_check_and_mark_expiring_nonce(a);
    }
    return LR_FAULT;
}
fn main() -> u64 {
    let a = lr_alloc(96);
    if a < 140737488355328 {
        lr_set(a + 32, 1, 0, 0, 0);
        return tlg_nonce_call(0, a);
    }
    return 1;
}
