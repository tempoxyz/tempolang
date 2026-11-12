// U256 as four u64 limbs (little-endian) in tl0: the base of the checker and
// prover ports. A value is a slot of the limb pool; every function takes
// slot numbers. tl0's + and * trap on u64 overflow, so limb arithmetic works
// on 32-bit halves. Tested against tempolang::num by tests/selfhost_parse.rs.

// Slots 65600..65615 hold parse.tl's constants (CN_SLOT); 65616..65663 the
// DST's (dst/store.tl's SL_*).
const U_POOL = 65664;
const U_LIMBS = 262656;
const M32 = 4294967295;
const U64_MAX = 18446744073709551615;

var limb: [u64; U_LIMBS];
var u_carry: u64;

fn u_zero(d: u64) -> u64 {
    limb[d * 4] = 0;
    limb[d * 4 + 1] = 0;
    limb[d * 4 + 2] = 0;
    limb[d * 4 + 3] = 0;
    return 0;
}

fn u_set(d: u64, l0: u64, l1: u64, l2: u64, l3: u64) -> u64 {
    limb[d * 4] = l0;
    limb[d * 4 + 1] = l1;
    limb[d * 4 + 2] = l2;
    limb[d * 4 + 3] = l3;
    return 0;
}

fn u_copy(d: u64, a: u64) -> u64 {
    let i = 0;
    while i < 4 fuel 4 {
        limb[d * 4 + i] = limb[a * 4 + i];
        i = i + 1;
    }
    return 0;
}

// a + b + c (c <= 1) mod 2^64; the carry out goes to u_carry.
fn add64(a: u64, b: u64, c: u64) -> u64 {
    let lo = (a & M32) + (b & M32) + c;
    let hi = (a >> 32) + (b >> 32) + (lo >> 32);
    u_carry = hi >> 32;
    return ((hi & M32) << 32) | (lo & M32);
}

// d = a + b mod 2^256; returns the carry (1 on overflow).
fn u_add(d: u64, a: u64, b: u64) -> u64 {
    let c = 0;
    let i = 0;
    while i < 4 fuel 4 {
        limb[d * 4 + i] = add64(limb[a * 4 + i], limb[b * 4 + i], c);
        c = u_carry;
        i = i + 1;
    }
    return c;
}

// a - b - w (w <= 1) mod 2^64; the borrow out goes to u_carry.
fn sub64(a: u64, b: u64, w: u64) -> u64 {
    if w == 0 {
        if a >= b {
            u_carry = 0;
            return a - b;
        }
        u_carry = 1;
        return U64_MAX - b + a + 1;
    }
    if a > b {
        u_carry = 0;
        return a - b - 1;
    }
    u_carry = 1;
    return U64_MAX - b + a;
}

// d = a - b mod 2^256; returns the borrow (1 on underflow).
fn u_sub(d: u64, a: u64, b: u64) -> u64 {
    let w = 0;
    let i = 0;
    while i < 4 fuel 4 {
        limb[d * 4 + i] = sub64(limb[a * 4 + i], limb[b * 4 + i], w);
        w = u_carry;
        i = i + 1;
    }
    return w;
}

// 0 if a < b, 1 if a == b, 2 if a > b.
fn u_cmp(a: u64, b: u64) -> u64 {
    let i = 4;
    while i > 0 fuel 4 {
        i = i - 1;
        let x = limb[a * 4 + i];
        let y = limb[b * 4 + i];
        if x < y {
            return 0;
        }
        if x > y {
            return 2;
        }
    }
    return 1;
}

// d = d * m + c mod 2^256 for m, c < 2^31; returns 1 on overflow.
fn u_mul_small_add(d: u64, m: u64, c: u64) -> u64 {
    let carry = c;
    let i = 0;
    while i < 4 fuel 4 {
        let x = limb[d * 4 + i];
        let t = (x & M32) * m + carry;
        let t2 = (x >> 32) * m + (t >> 32);
        limb[d * 4 + i] = ((t2 & M32) << 32) | (t & M32);
        carry = t2 >> 32;
        i = i + 1;
    }
    return carry != 0;
}

// "l3 l2 l1 l0", most significant limb first.
fn u_put(a: u64) -> u64 {
    put_num(limb[a * 4 + 3]);
    put(' ');
    put_num(limb[a * 4 + 2]);
    put(' ');
    put_num(limb[a * 4 + 1]);
    put(' ');
    put_num(limb[a * 4]);
    return 0;
}
