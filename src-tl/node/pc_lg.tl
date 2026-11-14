// node pc_lg.tl: the arithmetic of the tl-ledger modules gen0 emits
// (src-tl/gen0.tl; the modules are node/pc_lg_<program>.tl). A word is
// four little-endian u64 limbs at an address, as exec/word.tl's; each
// function reads its sources before it writes its destination. Checked
// operations return 1 on the overflow, underflow or division by zero the
// tl-ledger checker proved impossible, which the module turns into
// LR_FAULT. Products and quotients are node/pc_lgw.tl's (exec/word.tl).
//
// This file is checked (tl0c/checked.tl): every limb goes through lr_ld
// and lr_st, the two audited accessors (lib/mem.tl's mem_ld64 / mem_st64
// for a span of 4), and everything else is proven.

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

// A module's workspace, at its first op: the one allocation a module makes.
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

// 0 if a < b, 1 if a == b, 2 if a > b (interp.tl's u_cmp).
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

// 1 when a is past 2^128 - 1 (a u128 cell's bound).
fn lr_hi128(a: u64) -> u64 {
    return (lr_ld(a, 2) | lr_ld(a, 3)) != 0;
}

// d = a + b; 1 on a carry out of 2^256.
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

// d = a - b; 1 when b > a.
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
