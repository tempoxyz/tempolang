// SplitMix64 and FNV-1a, bit for bit those of tests/common/mod.rs (Rng and
// Trace), so a seed replays the same operation stream and outcome trace in
// the Rust DST and in this one. Needs u256.tl (limbs) and rt.tl (output).

const RNG_GAMMA = 0x9e3779b97f4a7c15;
const RNG_M1 = 0xbf58476d1ce4e5b9;
const RNG_M2 = 0x94d049bb133111eb;
const TR_BASIS = 0xcbf29ce484222325;
const TR_PRIME = 0x100000001b3;
const RNG_M32 = 4294967295;

var rng_s: u64;
var tr_h: u64;

fn rng_seed(s: u64) -> u64 {
    rng_s = s;
    return 0;
}

fn rng_next() -> u64 {
    rng_s = wadd(rng_s, RNG_GAMMA);
    let z = rng_s;
    z = wmul(z ^ (z >> 30), RNG_M1);
    z = wmul(z ^ (z >> 27), RNG_M2);
    return z ^ (z >> 31);
}

// The high 64 bits of the 128-bit product a * b.
fn mulhi(a: u64, b: u64) -> u64 {
    let a0 = a & RNG_M32;
    let a1 = a >> 32;
    let b0 = b & RNG_M32;
    let b1 = b >> 32;
    let p00 = a0 * b0;
    let p01 = a0 * b1;
    let p10 = a1 * b0;
    let p11 = a1 * b1;
    let mid = (p00 >> 32) + (p01 & RNG_M32) + (p10 & RNG_M32);
    return p11 + (p01 >> 32) + (p10 >> 32) + (mid >> 32);
}

// Uniform in 0..n: (next * n) >> 64, as Rng::below.
fn rng_below(n: u64) -> u64 {
    return mulhi(rng_next(), n);
}

fn rng_bool() -> u64 {
    return rng_next() >> 63;
}

// Limb slot d = four draws, least significant first (Rng::u256).
fn rng_u256(d: u64) -> u64 {
    let l0 = rng_next();
    let l1 = rng_next();
    let l2 = rng_next();
    let l3 = rng_next();
    u_set(d, l0, l1, l2, l3);
    return 0;
}

fn rng_u128(d: u64) -> u64 {
    let l0 = rng_next();
    let l1 = rng_next();
    u_set(d, l0, l1, 0, 0);
    return 0;
}

fn tr_byte(b: u64) -> u64 {
    tr_h = wmul(tr_h ^ b, TR_PRIME);
    return 0;
}

fn tr_u64(v: u64) -> u64 {
    let i = 0;
    while i < 8 fuel 8 {
        tr_byte((v >> (i * 8)) & 255);
        i = i + 1;
    }
    return 0;
}

// Trace::new(seed).
fn tr_init(seed: u64) -> u64 {
    tr_h = TR_BASIS;
    tr_u64(seed);
    return 0;
}

// The bytes src[s..e].
fn tr_src(s: u64, e: u64) -> u64 {
    let i = s;
    while i < e fuel 1048576 {
        tr_byte(src[i]);
        i = i + 1;
    }
    return 0;
}

fn put_hex(v: u64) -> u64 {
    put('0');
    put('x');
    let started = 0;
    let i = 16;
    while i > 0 fuel 16 {
        i = i - 1;
        let d = (v >> (i * 4)) & 15;
        if d != 0 || started || i == 0 {
            started = 1;
            if d < 10 {
                put('0' + d);
            } else {
                put('a' + d - 10);
            }
        }
    }
    return 0;
}

