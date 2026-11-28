// Test driver for src-tl/crypto/bn254_precompile.tl over crypto/bn254.tl
// and crypto/bn254_jit.tl (build: tlc build0 rt.tl crypto/bn254.tl
// crypto/bn254_jit.tl crypto/bn254_precompile.tl crypto/drivers/bn254.tl
// -o bn). Self-checking: one vector per line on stdin, hex fields ("-"
// empty), its expected result last; '#' lines are comments:
//   a IN OUT     ecAdd (0x06), OUT 64 bytes or "fail"
//   m IN OUT     ecMul (0x07), OUT 64 bytes or "fail"
//   p IN OUT     ecPairing (0x08), OUT the 32-byte 0/1 word or "fail"
//   d N SEED     differential: N rounds of random and edge inputs (valid,
//                infinity, negated and doubled points, invalid and
//                non-canonical coordinates, odd lengths, scalars around 0,
//                r and 2^256, twist points off G2, multi-pair checks past
//                one Miller batch), each run on the generated code and on
//                crypto/bn254.tl; every case counts as a vector and passes
//                when both give the same status and bytes
// With the generated code available every a / m / p vector runs on both
// engines (two vectors each). Prints MISMATCH lines and "bn254: ok / total
// vectors"; exit 1 unless all pass. "bn bench N" runs every vector N times
// on the default engine (timing), "bn bench N tl" on crypto/bn254.tl.

var bnd_arg: [u8; 16];
var bnd_ts: [u64; 8];
var bnd_te: [u64; 8];
var bnd_nt: u64;
var bnd_ok: u64;
var bnd_total: u64;
var bnd_line: u64;
var bnd_mem: u64;
var bnd_top: u64;
var bnd_rep: u64;

fn bnd_hx(c: u64) -> u64 {
    if c >= '0' && c <= '9' {
        return c - '0';
    }
    if c >= 'a' && c <= 'f' {
        return c - 'a' + 10;
    }
    if c >= 'A' && c <= 'F' {
        return c - 'A' + 10;
    }
    exit(4);
    return 0;
}

fn bnd_nib(v: u64) -> u64 {
    if v < 10 {
        return '0' + v;
    }
    return 'a' + v - 10;
}

// Split src[s..e] on blanks into bnd_ts/bnd_te (at most 8 tokens).
fn bnd_split(s: u64, e: u64) -> u64 {
    bnd_nt = 0;
    let p = s;
    while p < e fuel MAX_SRC {
        while p < e && src[p] == ' ' fuel MAX_SRC {
            p = p + 1;
        }
        if p == e {
            break;
        }
        let q = p;
        while q < e && src[q] != ' ' fuel MAX_SRC {
            q = q + 1;
        }
        if bnd_nt < 8 {
            bnd_ts[bnd_nt] = p;
            bnd_te[bnd_nt] = q;
        }
        bnd_nt = bnd_nt + 1;
        p = q;
    }
    return bnd_nt;
}

// Byte length of token k's hex ("-" is empty).
fn bnd_blen(k: u64) -> u64 {
    if bnd_te[k] - bnd_ts[k] == 1 && src[bnd_ts[k]] == '-' {
        return 0;
    }
    return (bnd_te[k] - bnd_ts[k]) / 2;
}

// Token k's bytes into a fresh arena slice; returns its address.
fn bnd_bytes(k: u64) -> u64 {
    let n = bnd_blen(k);
    let a = bnd_top;
    let i = 0;
    while i < n fuel MAX_SRC {
        store8(a + i, bnd_hx(src[bnd_ts[k] + 2 * i]) * 16 + bnd_hx(src[bnd_ts[k] + 2 * i + 1]));
        i = i + 1;
    }
    bnd_top = bnd_top + n + 64;
    return a;
}

fn bnd_alloc(n: u64) -> u64 {
    let a = bnd_top;
    bnd_top = bnd_top + n + 64;
    return a;
}

fn bnd_num(k: u64) -> u64 {
    let v = 0;
    let p = bnd_ts[k];
    while p < bnd_te[k] fuel 20 {
        v = v * 10 + src[p] - '0';
        p = p + 1;
    }
    return v;
}

// 1 when token k is the word "fail".
fn bnd_isfail(k: u64) -> u64 {
    return bnd_te[k] - bnd_ts[k] == 4 && src[bnd_ts[k]] == 'f' && src[bnd_ts[k] + 1] == 'a';
}

// 1 when the n bytes at a equal token k's first n bytes of hex and token k
// holds exactly n bytes.
fn bnd_eq(a: u64, n: u64, k: u64) -> u64 {
    if bnd_blen(k) != n {
        return 0;
    }
    let i = 0;
    while i < n fuel MAX_SRC {
        let b = bnd_hx(src[bnd_ts[k] + 2 * i]) * 16 + bnd_hx(src[bnd_ts[k] + 2 * i + 1]);
        if load8(a + i) != b {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

fn bnd_puthex(a: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel MAX_SRC {
        put(bnd_nib(load8(a + i) >> 4));
        put(bnd_nib(load8(a + i) & 15));
        i = i + 1;
    }
    return 0;
}

var bnd_m_bad: [u8; 16] = "MISMATCH line ";
var bnd_m_got: [u8; 8] = " got ";

// Count one vector; print the line number and what we got on a mismatch.
fn bnd_check(good: u64, a: u64, n: u64) -> u64 {
    bnd_total = bnd_total + 1;
    if good == 1 {
        bnd_ok = bnd_ok + 1;
        return 0;
    }
    let i = 0;
    while bnd_m_bad[i] != 0 fuel 16 {
        put(bnd_m_bad[i]);
        i = i + 1;
    }
    put_num(bnd_line);
    i = 0;
    while bnd_m_got[i] != 0 fuel 8 {
        put(bnd_m_got[i]);
        i = i + 1;
    }
    bnd_puthex(a, n);
    put('\n');
    return 0;
}

fn bnd_argnum() -> u64 {
    argv(2, bnd_arg, 0, 16);
    let n = 0;
    let j = 0;
    while bnd_arg[j] >= '0' && bnd_arg[j] <= '9' fuel 16 {
        n = n * 10 + bnd_arg[j] - '0';
        j = j + 1;
    }
    return n;
}

var bnd_m_sum: [u8; 32] = "bn254: ";
var bnd_m_vec: [u8; 16] = " vectors";

// Runs bnd_vec on every non-empty line; prints "NAME: ok / total vectors".
fn bnd_run() -> u64 {
    read_all();
    bnd_mem = arena_alloc(MAX_SRC * 2 + 1048576);
    let pos = 0;
    while pos < len fuel MAX_SRC {
        let e = pos;
        while e < len && src[e] != '\n' fuel MAX_SRC {
            e = e + 1;
        }
        bnd_line = bnd_line + 1;
        bnd_top = bnd_mem;
        if e > pos && src[pos] != '#' {
            bnd_split(pos, e);
            bnd_vec();
        }
        pos = e + 1;
    }
    let i = 0;
    while bnd_m_sum[i] != 0 fuel 32 {
        put(bnd_m_sum[i]);
        i = i + 1;
    }
    put_num(bnd_ok);
    put(' ');
    put('/');
    put(' ');
    put_num(bnd_total);
    i = 0;
    while bnd_m_vec[i] != 0 fuel 16 {
        put(bnd_m_vec[i]);
        i = i + 1;
    }
    put('\n');
    flush();
    if bnd_ok != bnd_total || bnd_total == 0 {
        return 1;
    }
    return 0;
}

// Runs the precompile named by token 0 on token 1's bytes (bnd_rep
// times) and compares with token 2 (the output hex, or "fail" for an
// invalid input).
fn bnd_vec1() -> u64 {
    let c = src[bnd_ts[0]];
    let inp = bnd_bytes(1);
    let n = bnd_blen(1);
    let o = bnd_alloc(64);
    let r = 0;
    let rep = 0;
    while rep < bnd_rep fuel 1000000 {
        r = bnd_call(c, inp, n, o);
        rep = rep + 1;
    }
    if bnd_isfail(2) == 1 {
        return bnd_check(r == 0, o, r);
    }
    return bnd_check(r != 0 && bnd_eq(o, r, 2), o, r);
}

fn bnd_call(c: u64, inp: u64, n: u64, o: u64) -> u64 {
    if c == 'a' {
        return bn254_add_precompile(inp, n, o);
    }
    if c == 'm' {
        return bn254_mul_precompile(inp, n, o);
    }
    if c == 'p' {
        return bn254_pairing_precompile(inp, n, o);
    }
    exit(5);
    return 0;
}

fn bnd_vec() -> u64 {
    if src[bnd_ts[0]] == 'd' {
        return bnd_diff(bnd_num(1), bnd_num(2));
    }
    if bnd_rep > 1 || bnj_init() == 0 {
        return bnd_vec1();
    }
    bnj_off = 0;
    bnd_vec1();
    bnj_off = 1;
    bnd_vec1();
    bnj_off = 0;
    return 0;
}

// ---- differential (d N SEED) ----

var bnd_rs: u64;
var bnd_ci: u64;      // case input (arena, 24 * 192 bytes)
var bnd_oj: u64;
var bnd_ot: u64;
var bnd_sc: u64;      // ecMul input scratch of bnd_g1mul
var bnd_g1: u64;      // pool: 8 valid G1 encodings (64 bytes each)
var bnd_g2: u64;      // pool: 8 G2 encodings (128 bytes each)
var bnd_pk: u64;      // the 32 bytes of p
var bnd_g2gen: [u8; 256] = "198e9393920d483a7260bfb731fb5d25f1aa493335a9e71297e485b7aef312c21800deef121f1e76426a00665e5c4479674322d4f75edadd46debd5cd992f6ed090689d0585ff075ec9e99ad690c3395bc4b313370b38ef355acdadcd122975b12c85ea5db8c6deb4aab71808dcb408fe3d1e7690c43d37b4ce6cc0166fa7daa";
// a twist point outside G2 (order a multiple of r and of cofactor primes)
var bnd_t0: [u8; 256] = "23445bb31738f7d93d9c172411e20b8f6b0d549b6f03675a1600a35a099950d80dbd9d7381e74ef5e8e25d940ed904759531985d5d9dc9f81818e811892f902b2b1b84bfc21e1beb24c243d78e7708c13fe099648e4d401260947b0f23311ae8089640eb115c71746298ca6700be9c43b81165b9020638372942fd8b929a1fbf";
// slots of crypto/bn254.tl (callers' range) for the G2 pool
@slots(bnf, 6) const BND_Q = 500;
@slots(bnf, 6) const BND_J = 506;
@slots(bnf, 6) const BND_K = 512;
@slots(bnf, 4) const BND_A = 518;

fn bnd_rand() -> u64 {
    let x = bnd_rs;
    x = x ^ (x >> 12);
    x = x ^ (x << 25);
    x = x ^ (x >> 27);
    bnd_rs = x;
    return wmul(x, 2685821657736338717);
}

fn bnd_rbytes(a: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 4096 {
        store8(a + i, bnd_rand() & 255);
        i = i + 1;
    }
    return 0;
}

fn bnd_cpy(d: u64, a: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 4096 {
        store8(d + i, load8(a + i));
        i = i + 1;
    }
    return 0;
}

fn bnd_zero(d: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 4096 {
        store8(d + i, 0);
        i = i + 1;
    }
    return 0;
}

// The 32 bytes at d = p - (the 32 bytes at a) (a < p), or p + a when add
// is 1 (a < 2^256 - p), big endian.
fn bnd_pm(d: u64, a: u64, add: u64) -> u64 {
    let c = 0;
    let i = 0;
    while i < 32 fuel 32 {
        let k = 31 - i;
        let v = 0;
        if add == 1 {
            v = load8(bnd_pk + k) + load8(a + k) + c;
            c = v >> 8;
        } else {
            v = load8(bnd_pk + k) + 256 - load8(a + k) - c;
            c = 1 - (v >> 8);
        }
        store8(d + k, v & 255);
        i = i + 1;
    }
    return 0;
}

// Runs case kind c on bnd_ci[0..n) on both engines and counts it.
fn bnd_case(c: u64, n: u64) -> u64 {
    bnd_zero(bnd_oj, 64);
    bnd_zero(bnd_ot, 64);
    bnj_off = 0;
    let rj = bnd_call(c, bnd_ci, n, bnd_oj);
    bnj_off = 1;
    let rt = bnd_call(c, bnd_ci, n, bnd_ot);
    bnj_off = 0;
    let good = rj == rt;
    let i = 0;
    while i < 64 fuel 64 {
        if load8(bnd_oj + i) != load8(bnd_ot + i) {
            good = 0;
        }
        i = i + 1;
    }
    return bnd_check(good, bnd_oj, 64);
}

// Encoding of crypto/bn254.tl's affine twist point (slots s .. s+3) at d.
@slots(bnf, s)
fn bnd_put_g2(d: u64, s: u64) -> u64 {
    bn_fp_to_be(d, s + 1);
    bn_fp_to_be(d + 32, s);
    bn_fp_to_be(d + 64, s + 3);
    bn_fp_to_be(d + 96, s + 2);
    return 0;
}

// Slots s .. s+5 = the Jacobian twist point encoded at a (valid hex).
@slots(bnf, s)
fn bnd_get_g2(s: u64, a: u64) -> u64 {
    bn_fp_from_be(s + 1, a);
    bn_fp_from_be(s, a + 32);
    bn_fp_from_be(s + 3, a + 64);
    bn_fp_from_be(s + 2, a + 96);
    bn2_copy(s + 4, BM_ONE2);
    return 0;
}

// d = the 128 bytes of hex h (bnd_g2gen / bnd_t0).
fn bnd_hexbytes(d: u64, h: u64) -> u64 {
    let i = 0;
    while i < 128 fuel 128 {
        store8(d + i, bnd_hx(load8(h + 2 * i)) * 16 + bnd_hx(load8(h + 2 * i + 1)));
        i = i + 1;
    }
    return 0;
}

// G2 pool entry k = [m] g (g: Jacobian slots, m < 2^64) encoded, through
// crypto/bn254.tl; m = 0 gives the encoding of infinity (zeros).
@slots(bnf, g)
fn bnd_g2mul(d: u64, g: u64, m: u64) -> u64 {
    let kb = bnd_alloc(8);
    let i = 0;
    while i < 8 fuel 8 {
        store8(kb + i, (m >> (56 - 8 * i)) & 255);
        i = i + 1;
    }
    bn_pt_mul(BND_K, g, kb, 8);
    if bn_pt_is_inf(BND_K) == 1 {
        return bnd_zero(d, 128);
    }
    bn_pt_affine(BND_A, BND_K);
    return bnd_put_g2(d, BND_A);
}

// G1 encoding [k] (1, 2) at d through the default engine (k < 2^64).
fn bnd_g1mul(d: u64, k: u64) -> u64 {
    bnd_zero(bnd_sc, 96);
    store8(bnd_sc + 31, 1);
    store8(bnd_sc + 63, 2);
    let i = 0;
    while i < 8 fuel 8 {
        store8(bnd_sc + 88 + i, (k >> (56 - 8 * i)) & 255);
        i = i + 1;
    }
    bnj_off = 0;
    bn254_mul_precompile(bnd_sc, 96, d);
    return 0;
}

// One G1 coordinate pair at d: a pool point, infinity, a negated pool
// point, an invalid or non-canonical encoding (kind from r).
fn bnd_some_g1(d: u64, r: u64) -> u64 {
    let k = r % 16;
    let src0 = bnd_g1 + 64 * ((r >> 8) % 8);
    if k < 8 {
        return bnd_cpy(d, src0, 64);
    }
    if k == 8 {
        return bnd_zero(d, 64);
    }
    if k == 9 || k == 10 {
        bnd_cpy(d, src0, 32);
        return bnd_pm(d + 32, src0 + 32, 0);
    }
    if k == 11 {
        bnd_cpy(d, src0, 64);
        return bnd_pm(d + 32, src0 + 32, 1);
    }
    if k == 12 {
        bnd_pm(d, src0, 1);
        return bnd_cpy(d + 32, src0 + 32, 32);
    }
    if k == 13 {
        bnd_cpy(d, src0, 64);
        store8(d + 63, load8(d + 63) ^ 1);
        return 0;
    }
    if k == 14 {
        return bnd_rbytes(d, 64);
    }
    bnd_zero(d, 64);
    store8(d + 31, (r >> 16) & 3);
    store8(d + 63, (r >> 20) & 3);
    return 0;
}

// One G2 encoding at d: pool points (in G2), infinity, off the curve,
// non-canonical, or on the twist outside G2.
fn bnd_some_g2(d: u64, r: u64) -> u64 {
    let k = r % 16;
    let src0 = bnd_g2 + 128 * ((r >> 8) % 8);
    if k < 9 {
        return bnd_cpy(d, src0, 128);
    }
    if k == 9 {
        return bnd_zero(d, 128);
    }
    if k == 10 {
        bnd_cpy(d, src0, 128);
        store8(d + 127, load8(d + 127) ^ 1);
        return 0;
    }
    if k == 11 {
        bnd_cpy(d, src0, 128);
        return bnd_pm(d + 32 * ((r >> 12) & 3), src0 + 32 * ((r >> 12) & 3), 1);
    }
    if k == 12 {
        return bnd_rbytes(d, 128);
    }
    // 13..15: the caller puts a twist point outside G2 here (bnd_g2_off)
    return bnd_cpy(d, src0, 128);
}

fn bnd_diff(rounds: u64, seed: u64) -> u64 {
    if bnj_init() == 0 {
        return 0;
    }
    bnd_rs = seed * 2654435761 + 88172645463325252;
    bnp_setup();
    bnd_ci = arena_alloc(24 * 192 + 64);
    bnd_oj = arena_alloc(64);
    bnd_ot = arena_alloc(64);
    bnd_sc = arena_alloc(96);
    bnd_g1 = arena_alloc(8 * 64);
    bnd_g2 = arena_alloc(8 * 128);
    bnd_pk = arena_alloc(32);
    let h = bnd_alloc(512);
    let i = 0;
    while i < 32 fuel 32 {
        store8(bnd_pk + i, bn_hexval(bn_khex[BK_P * 64 + 2 * i]) * 16 + bn_hexval(bn_khex[BK_P * 64 + 2 * i + 1]));
        i = i + 1;
    }
    // pools: G1 [k] G for random k (and k = 1); G2 the generator and
    // random multiples
    i = 0;
    while i < 8 fuel 8 {
        let k = bnd_rand();
        if i == 0 {
            k = 1;
        }
        bnd_g1mul(bnd_g1 + 64 * i, k);
        i = i + 1;
    }
    bnd_hexbytes(h, bufaddr(bnd_g2gen));
    bnd_get_g2(BND_Q, h);
    bnd_cpy(bnd_g2, h, 128);
    i = 1;
    while i < 8 fuel 8 {
        bnd_g2mul(bnd_g2 + 128 * i, BND_Q, bnd_rand());
        i = i + 1;
    }
    bnd_hexbytes(h + 128, bufaddr(bnd_t0));
    let rd = 0;
    while rd < rounds fuel 100000 {
        bnd_diff_round(h);
        rd = rd + 1;
    }
    return 0;
}

fn bnd_diff_round(h: u64) -> u64 {
    let ci = bnd_ci;
    // ecAdd: two G1 encodings, edge pairs, odd lengths
    let j = 0;
    while j < 4 fuel 4 {
        let r = bnd_rand();
        bnd_some_g1(ci, r);
        if j == 1 {
            bnd_cpy(ci + 64, ci, 64);
        } else if j == 2 {
            bnd_cpy(ci + 64, ci, 32);
            bnd_pm(ci + 96, ci + 32, 0);
        } else {
            bnd_some_g1(ci + 64, bnd_rand());
        }
        let n = 128;
        if (r >> 32) % 8 == 0 {
            n = (r >> 40) % 160;
        }
        bnd_case('a', n);
        j = j + 1;
    }
    // ecMul: scalars random, small, around r, p, 2^256
    j = 0;
    while j < 3 fuel 3 {
        let r = bnd_rand();
        bnd_some_g1(ci, r);
        let k = (r >> 24) % 10;
        if k < 3 {
            bnd_rbytes(ci + 64, 32);
        } else if k == 3 {
            bnd_zero(ci + 64, 32);
            store8(ci + 95, (r >> 32) & 3);
        } else if k <= 6 {
            let c = 0;
            while c < 32 fuel 32 {
                store8(ci + 64 + c, load8(bn_rbytes + c));
                c = c + 1;
            }
            if k == 4 {
                store8(ci + 95, load8(ci + 95) - 1);
            }
            if k == 6 {
                store8(ci + 95, load8(ci + 95) + 1);
            }
        } else if k == 7 {
            bnd_cpy(ci + 64, bnd_pk, 32);
        } else if k == 8 {
            let c = 0;
            while c < 32 fuel 32 {
                store8(ci + 64 + c, 255);
                c = c + 1;
            }
        } else {
            bnd_zero(ci + 64, 32);
            bnd_rbytes(ci + 88, 8);
        }
        let n = 96;
        if (r >> 40) % 8 == 0 {
            n = (r >> 48) % 128;
        }
        bnd_case('m', n);
        j = j + 1;
    }
    // ecPairing: a relation e(aG, bH) e(-bG, aH) = 1 with extra pairs
    let r = bnd_rand();
    let a = (r % 1000) + 2;
    let b = ((r >> 16) % 1000) + 2;
    bnd_g1mul(ci, a);
    bnd_g2mul(ci + 64, BND_Q, b);
    bnd_g1mul(ci + 192, b);
    bnd_pm(ci + 224, ci + 224, 0);
    bnd_g2mul(ci + 256, BND_Q, a);
    bnd_case('p', 384);
    // one pool pair and one edge pair (a twist point off G2 half the time)
    let x0 = bnd_rand();
    bnd_cpy(ci, bnd_g1 + 64 * (x0 % 8), 64);
    bnd_cpy(ci + 64, bnd_g2 + 128 * ((x0 >> 4) % 8), 128);
    bnd_some_g1(ci + 192, x0 >> 8);
    if (x0 >> 30) % 2 == 0 {
        bnd_g2_off(ci + 256, x0 >> 32, h);
    } else {
        bnd_some_g2(ci + 256, x0 >> 32);
    }
    bnd_case('p', 384);
    // the relation again with random pool pairs and edge encodings appended (some valid,
    // some not), up to 20 pairs (more than one Miller batch)
    let np = 2 + (r >> 32) % 19;
    let k = 2;
    while k < np fuel 24 {
        let x = bnd_rand();
        if x % 4 == 0 {
            bnd_some_g1(ci + 192 * k, x >> 8);
            bnd_some_g2(ci + 192 * k + 64, x >> 24);
            if (x >> 24) % 16 >= 13 {
                bnd_g2_off(ci + 192 * k + 64, x >> 40, h);
            }
        } else {
            bnd_cpy(ci + 192 * k, bnd_g1 + 64 * ((x >> 8) % 8), 64);
            bnd_cpy(ci + 192 * k + 64, bnd_g2 + 128 * ((x >> 16) % 8), 128);
            if x % 4 == 1 {
                // cancel it: the same G2 point against the negated G1 point
                if k + 1 < np {
                    bnd_cpy(ci + 192 * (k + 1), ci + 192 * k, 32);
                    bnd_pm(ci + 192 * (k + 1) + 32, ci + 192 * k + 32, 0);
                    bnd_cpy(ci + 192 * (k + 1) + 64, ci + 192 * k + 64, 128);
                    k = k + 1;
                }
            }
        }
        k = k + 1;
    }
    let n = 192 * np;
    if (r >> 56) % 8 == 0 {
        n = n - 1 - (r >> 59);
    }
    bnd_case('p', n);
    return 0;
}

// A twist point outside G2 at d (kind from r): [m] T0, [r] T0 (no
// order-r part), [m] T0 + [b] H, T0 itself.
fn bnd_g2_off(d: u64, r: u64, h: u64) -> u64 {
    bnd_get_g2(BND_J, h + 128);
    let k = r % 4;
    if k == 0 {
        return bnd_cpy(d, h + 128, 128);
    }
    if k == 1 {
        bn_pt_mul(BND_K, BND_J, bn_rbytes, 32);
        bn_pt_affine(BND_A, BND_K);
        return bnd_put_g2(d, BND_A);
    }
    let kb = bnd_alloc(8);
    let i = 0;
    while i < 8 fuel 8 {
        store8(kb + i, (r >> (8 * i)) & 255);
        i = i + 1;
    }
    bn_pt_mul(BND_K, BND_J, kb, 4);
    if k == 3 {
        bn_pt_add(BND_K, BND_K, BND_Q);
    }
    if bn_pt_is_inf(BND_K) == 1 {
        return bnd_cpy(d, h + 128, 128);
    }
    bn_pt_affine(BND_A, BND_K);
    return bnd_put_g2(d, BND_A);
}

fn bn254_drv_main() -> u64 {
    bnd_rep = 1;
    if argc() >= 3 {
        bnd_rep = bnd_argnum();
    }
    if argc() >= 4 {
        bnj_off = 1;
    }
    return bnd_run();
}
@legacy;
