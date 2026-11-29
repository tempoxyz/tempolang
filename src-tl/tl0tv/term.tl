// tl0tv/term.tl: the terms of tl0tv, tl0c's translation validator
// (docs/CERTIFIED.md). A term is a 64-bit bitvector expression over the
// inputs of one function (its parameters, the machine's entry registers,
// the bytes of memory before it runs), hash-consed: two terms built from
// the same operator and operands are the same index, so a value the source
// and the machine code compute the same way is one term on both sides and
// needs no solver. Every constructor folds constants and applies a small
// set of rewrites, each an identity of 64-bit arithmetic (listed at
// tvt_mk2); what they leave goes to the bit-blaster (tl0tv/blast.tl).
//
// Booleans are terms whose value is 0 or 1 (tvt_ub <= 1): EQ, ULT, SLT
// and the and, or, xor and ite of booleans. Every term records an upper
// bound of its value (ub) and a mask of the bits that may be 1 (mb), both
// computed from its operands alone, so they hold for every input; the
// rewrites that use them (a sum that cannot carry, a product whose high
// half is 0, a mask that keeps every bit that may be set) are sound for
// the same reason.
//
// Terms are created after their operands, so a forward pass over the
// indexes evaluates every term (tvt_eval_all) once the inputs have values.

const TVT_CAP = 1048576;
const TVT_HCAP = 2097152;
const TVT_HMASK = 2097151;
const TVT_ALL = 18446744073709551615;
const TVT_M32 = 4294967295;

// Operators (tm_op). Term 0 is no term: a constructor given term 0 (a
// table that filled) returns 0, and the check in progress gives up.
const TO_K = 1;      // the constant v
const TO_VAR = 2;    // input v
const TO_LD64 = 3;   // the 8 bytes at a in memory version v (v stores so far)
const TO_LD8 = 4;    // the byte at a in memory version v
const TO_ADD = 5;
const TO_SUB = 6;
const TO_MUL = 7;    // the low 64 bits of a * b
const TO_MULH = 8;   // the high 64 bits of a * b (unsigned)
const TO_UDIV = 9;   // a / b (a / 0 is 0: never reached, both sides trap first)
const TO_UREM = 10;  // a % b (a % 0 is a)
const TO_AND = 11;
const TO_OR = 12;
const TO_XOR = 13;
const TO_SHL = 14;   // a << (b & 63)
const TO_SHR = 15;   // a >> (b & 63)
const TO_SAR = 16;   // a >> (b & 63), arithmetic
const TO_ROTL = 17;  // a rotated left by b & 63
const TO_BSWAP = 18;
const TO_EQ = 19;    // a == b: 0 or 1
const TO_ULT = 20;   // a < b unsigned: 0 or 1
const TO_SLT = 21;   // a < b signed: 0 or 1
const TO_ITE = 22;   // a != 0 ? b : c

var tm_op: [u8; TVT_CAP];
var tm_a: [u64; TVT_CAP];
var tm_b: [u64; TVT_CAP];
var tm_c: [u64; TVT_CAP];
var tm_v: [u64; TVT_CAP];
var tm_ub: [u64; TVT_CAP];
var tm_mb: [u64; TVT_CAP];
var tm_hash: [u64; TVT_HCAP];
var tvt_n: u64;
var tvt_full: u64;

@total fn tvt_reset() -> u64 {
    let i = 0;
    while i < TVT_HCAP fuel TVT_HCAP {
        tm_hash[i] = 0;
        i = i + 1;
    }
    tvt_n = 1;
    tvt_full = 0;
    return 0;
}

@total fn tvt_op(t: u64) -> u64 {
    if t >= TVT_CAP {
        return 0;
    }
    return tm_op[t];
}
@total fn tvt_a(t: u64) -> u64 {
    if t >= TVT_CAP {
        return 0;
    }
    return tm_a[t];
}
@total fn tvt_b(t: u64) -> u64 {
    if t >= TVT_CAP {
        return 0;
    }
    return tm_b[t];
}
@total fn tvt_c(t: u64) -> u64 {
    if t >= TVT_CAP {
        return 0;
    }
    return tm_c[t];
}
@total fn tvt_v(t: u64) -> u64 {
    if t >= TVT_CAP {
        return 0;
    }
    return tm_v[t];
}
@total fn tvt_ub(t: u64) -> u64 {
    if t >= TVT_CAP {
        return TVT_ALL;
    }
    return tm_ub[t];
}
@total fn tvt_mb(t: u64) -> u64 {
    if t >= TVT_CAP {
        return TVT_ALL;
    }
    return tm_mb[t];
}
@total fn tvt_isk(t: u64) -> u64 {
    return tvt_op(t) == TO_K;
}
@total fn tvt_isbool(t: u64) -> u64 {
    return t != 0 && tvt_ub(t) <= 1;
}

// All bits at and below x's highest set bit.
@total fn tvt_smear(x: u64) -> u64 {
    let y = x | (x >> 1);
    y = y | (y >> 2);
    y = y | (y >> 4);
    y = y | (y >> 8);
    y = y | (y >> 16);
    y = y | (y >> 32);
    return y;
}

@total fn tvt_max(a: u64, b: u64) -> u64 {
    if a > b {
        return a;
    }
    return b;
}
@total fn tvt_min(a: u64, b: u64) -> u64 {
    if a < b {
        return a;
    }
    return b;
}

// 1 when x is a power of two, with tvt_lg its exponent.
var tvt_lg: u64;
@total fn tvt_pow2(x: u64) -> u64 {
    if x == 0 || (x & wsub(x, 1)) != 0 {
        return 0;
    }
    let k = 0;
    while k < 63 && (x >> k) != 1 fuel 64 {
        k = k + 1;
    }
    tvt_lg = k;
    return 1;
}

// ---- the semantics of each operator over values ----

@total fn tvt_fold(op: u64, a: u64, b: u64, c: u64) -> u64 {
    let k = b & 63;
    if op == TO_ADD {
        return wadd(a, b);
    }
    if op == TO_SUB {
        return wsub(a, b);
    }
    if op == TO_MUL {
        return wmul(a, b);
    }
    if op == TO_MULH {
        return mulhi(a, b);
    }
    if op == TO_UDIV {
        if b == 0 {
            return 0;
        }
        return a / b;
    }
    if op == TO_UREM {
        if b == 0 {
            return a;
        }
        return a % b;
    }
    if op == TO_AND {
        return a & b;
    }
    if op == TO_OR {
        return a | b;
    }
    if op == TO_XOR {
        return a ^ b;
    }
    if op == TO_SHL {
        return a << k;
    }
    if op == TO_SHR {
        return a >> k;
    }
    if op == TO_SAR {
        return sar(a, k);
    }
    if op == TO_ROTL {
        return rotl(a, k);
    }
    if op == TO_BSWAP {
        return bswap(a);
    }
    if op == TO_EQ {
        return a == b;
    }
    if op == TO_ULT {
        return a < b;
    }
    if op == TO_SLT {
        return slt(a, b);
    }
    if op == TO_ITE {
        if a != 0 {
            return b;
        }
        return c;
    }
    return 0;
}

// ---- bounds ----

// a + b, or TVT_ALL when it carries.
@total fn tvt_sat_add(a: u64, b: u64) -> u64 {
    if a > TVT_ALL - b {
        return TVT_ALL;
    }
    return a + b;
}

// a * b, or TVT_ALL when it overflows.
@total fn tvt_sat_mul(a: u64, b: u64) -> u64 {
    if mulhi(a, b) != 0 {
        return TVT_ALL;
    }
    return wmul(a, b);
}

// The bound (ub) and may-be-one mask (mb) of a new term, into tvt_nub and
// tvt_nmb, from its operands' alone.
var tvt_nub: u64;
var tvt_nmb: u64;
@total fn tvt_bounds(op: u64, a: u64, b: u64, c: u64, v: u64) -> u64 {
    let ub = TVT_ALL;
    let mb = TVT_ALL;
    let ua = tvt_ub(a);
    let ubb = tvt_ub(b);
    let ma = tvt_mb(a);
    let mbb = tvt_mb(b);
    if op == TO_K {
        ub = v;
        mb = v;
    } else if op == TO_LD8 {
        ub = 255;
        mb = 255;
    } else if op == TO_EQ || op == TO_ULT || op == TO_SLT {
        ub = 1;
        mb = 1;
    } else if op == TO_ADD {
        ub = tvt_sat_add(ua, ubb);
    } else if op == TO_MUL {
        ub = tvt_sat_mul(ua, ubb);
    } else if op == TO_MULH {
        ub = mulhi(ua, ubb);
    } else if op == TO_UDIV {
        ub = ua;
    } else if op == TO_UREM {
        ub = ua;
        if ubb != 0 {
            ub = tvt_min(ua, ubb - 1);
        }
    } else if op == TO_AND {
        mb = ma & mbb;
        ub = tvt_min(tvt_min(ua, ubb), mb);
    } else if op == TO_OR || op == TO_XOR {
        mb = ma | mbb;
        ub = mb;
    } else if op == TO_SHL {
        if tvt_isk(b) {
            let k = tvt_v(b) & 63;
            if k == 0 {
                mb = ma;
            } else if (ma >> (64 - k)) == 0 {
                mb = ma << k;
            }
            if mb != TVT_ALL {
                ub = mb;
            }
        }
    } else if op == TO_SHR {
        if tvt_isk(b) {
            let k = tvt_v(b) & 63;
            mb = ma >> k;
            ub = ua >> k;
        } else {
            mb = ma;
            ub = ua;
        }
    } else if op == TO_ITE {
        ub = tvt_max(ubb, tvt_ub(c));
        mb = mbb | tvt_mb(c);
    }
    // The mask and the bound each bound the other.
    if mb != TVT_ALL {
        ub = tvt_min(ub, mb);
    }
    if ub != TVT_ALL {
        mb = mb & tvt_smear(ub);
    }
    tvt_nub = ub;
    tvt_nmb = mb;
    return 0;
}

// ---- hash-consing ----

@total fn tvt_h(op: u64, a: u64, b: u64, c: u64, v: u64) -> u64 {
    let h = wmul(op, 0x9e3779b97f4a7c15);
    h = wmul(h ^ a, 0xbf58476d1ce4e5b9);
    h = wmul(h ^ b, 0x94d049bb133111eb);
    h = wmul(h ^ c, 0x9e3779b97f4a7c15);
    h = wmul(h ^ v, 0xbf58476d1ce4e5b9);
    return (h ^ (h >> 31)) & TVT_HMASK;
}

// The term (op, a, b, c, v), made once.
@total fn tvt_mk(op: u64, a: u64, b: u64, c: u64, v: u64) -> u64 {
    if tvt_full {
        return 0;
    }
    let h = tvt_h(op, a, b, c, v);
    let n = 0;
    while n < TVT_HCAP fuel TVT_HCAP {
        let t = tm_hash[h];
        if t == 0 {
            break;
        }
        if t < TVT_CAP && tm_op[t] == op && tm_a[t] == a && tm_b[t] == b && tm_c[t] == c && tm_v[t] == v {
            return t;
        }
        h = (h + 1) & TVT_HMASK;
        n = n + 1;
    }
    let t = tvt_n;
    if t >= TVT_CAP - 1 || t == 0 {
        tvt_full = 1;
        return 0;
    }
    tvt_bounds(op, a, b, c, v);
    tm_op[t] = op & 255;
    tm_a[t] = a;
    tm_b[t] = b;
    tm_c[t] = c;
    tm_v[t] = v;
    tm_ub[t] = tvt_nub;
    tm_mb[t] = tvt_nmb;
    tm_hash[h] = t;
    tvt_n = t + 1;
    return t;
}

@total fn tvt_k(v: u64) -> u64 {
    return tvt_mk(TO_K, 0, 0, 0, v);
}
// In concrete mode (tvt_cmode 1, tl0tv's confirmation of a counterexample)
// inputs below 96 (parameters, the machine's entry registers) are the
// constants tvt_cval holds.
var tvt_cmode: u64;
var tvt_cval: [u64; 96];
@total fn tvt_var(id: u64) -> u64 {
    if tvt_cmode != 0 && id < 96 {
        return tvt_k(tvt_cval[id]);
    }
    return tvt_mk(TO_VAR, 0, 0, 0, id);
}
// A load of n bytes (8 or 1) at a in memory version ver.
@total fn tvt_ld(n: u64, ver: u64, a: u64) -> u64 {
    if a == 0 {
        return 0;
    }
    if n == 1 {
        return tvt_mk(TO_LD8, a, 0, 0, ver);
    }
    return tvt_mk(TO_LD64, a, 0, 0, ver);
}

@total fn tvt_comm(op: u64) -> u64 {
    return op == TO_ADD || op == TO_MUL || op == TO_MULH || op == TO_AND || op == TO_OR || op == TO_XOR || op == TO_EQ;
}

@total fn tvt_is1(t: u64) -> u64 {
    return tvt_isk(t) && tvt_v(t) == 1;
}

// ---- the rewrites ----
// Each is an identity over 64-bit values (k, k1, k2 constants, b a
// boolean, x, y, p, q any terms):
//   commutative operators: the constant second, else the lower index first
//   x + 0 = x;  (x + k1) + k2 = x + (k1 + k2);  x - k = x + (0 - k);  x - x = 0
//   x * 0 = 0;  x * 1 = x;  x * 2^k = x << k
//   mulh(x, k) = 0 for k <= 1;  mulh(x, 2^k) = x >> (64 - k);
//     mulh(x, y) = 0 when ub(x) * ub(y) < 2^64
//   x / 1 = x;  x / 2^k = x >> k;  x % 1 = 0;  x % 2^k = x & (2^k - 1);
//     x % k = x when ub(x) < k
//   x & x = x;  x & m = x when mb(x) has no bit outside m;  x & m = 0 when
//     mb(x) has no bit of m;  (x & k1) & k2 = x & (k1 & k2);
//     (p | q) & m = q & m when mb(p) has no bit of m;  b & (b ^ 1) = 0
//   x | 0 = x;  x | x = x;  x | all ones = all ones;  (x | k1) | k2 = x | (k1 | k2)
//   x ^ 0 = x;  x ^ x = 0;  (x ^ k1) ^ k2 = x ^ (k1 ^ k2)
//   shifts and rotations: a constant count k is k & 63; by 0 = x;
//     x >> k = 0 when mb(x) >> k = 0; a count (n & 63) is n (the operator
//     masks it)
//   x == x = 1;  b == 0 = b ^ 1;  b == 1 = b;  x == k = 0 when k > ub(x)
//     or k has a bit outside mb(x)
//   x < x = 0;  x < 0 = 0;  x < 1 = (x == 0);  x < k = 1 when ub(x) < k;
//     k < x = 0 when ub(x) <= k;  (p + q) < q = (p + q) < p (the carry);
//     (p + q) < p = 0 when ub(p) + ub(q) < 2^64
//   ite(k, x, y) = x or y;  ite(c, x, x) = x;  ite(b, 1, 0) = b;
//     ite(b, 0, 1) = b ^ 1
//   bswap(bswap(x)) = x
@total fn tvt_mk2(op: u64, a0: u64, b0: u64) -> u64 {
    return tvt_mk2_d(8, op, a0, b0);
}

// tvt_mk2 with a depth budget dep for the rewrites that rewrite again (each
// makes its term smaller or its constant canonical; at 0, no rewrite).
@rec(8) fn tvt_mk2_d(dep: u64, op: u64, a0: u64, b0: u64) -> u64 {
    if a0 == 0 || b0 == 0 {
        return 0;
    }
    if dep == 0 {
        return tvt_mk(op, a0, b0, 0, 0);
    }
    let a = a0;
    let b = b0;
    if tvt_isk(a) && tvt_isk(b) {
        return tvt_k(tvt_fold(op, tvt_v(a), tvt_v(b), 0));
    }
    if tvt_comm(op) {
        if tvt_isk(a) || (!tvt_isk(b) && b < a) {
            a = b0;
            b = a0;
        }
    }
    let kb = tvt_isk(b);
    let vb = tvt_v(b);
    let ka = tvt_isk(a);
    let va = tvt_v(a);
    if op == TO_ADD {
        if kb && vb == 0 {
            return a;
        }
        if kb && tvt_op(a) == TO_ADD && tvt_isk(tvt_b(a)) {
            return tvt_mk2_d(dep - 1, TO_ADD, tvt_a(a), tvt_k(wadd(tvt_v(tvt_b(a)), vb)));
        }
    } else if op == TO_SUB {
        if a == b {
            return tvt_k(0);
        }
        if kb {
            return tvt_mk2_d(dep - 1, TO_ADD, a, tvt_k(wsub(0, vb)));
        }
    } else if op == TO_MUL {
        if kb && vb == 0 {
            return b;
        }
        if kb && vb == 1 {
            return a;
        }
        if kb && tvt_pow2(vb) {
            return tvt_mk2_d(dep - 1, TO_SHL, a, tvt_k(tvt_lg));
        }
    } else if op == TO_MULH {
        if kb && vb <= 1 {
            return tvt_k(0);
        }
        if mulhi(tvt_ub(a), tvt_ub(b)) == 0 {
            return tvt_k(0);
        }
        if kb && tvt_pow2(vb) {
            return tvt_mk2_d(dep - 1, TO_SHR, a, tvt_k(64 - tvt_lg));
        }
    } else if op == TO_UDIV {
        if kb && vb == 1 {
            return a;
        }
        if kb && tvt_pow2(vb) {
            return tvt_mk2_d(dep - 1, TO_SHR, a, tvt_k(tvt_lg));
        }
    } else if op == TO_UREM {
        if kb && vb == 1 {
            return tvt_k(0);
        }
        if kb && vb != 0 && tvt_ub(a) < vb {
            return a;
        }
        if kb && tvt_pow2(vb) {
            return tvt_mk2_d(dep - 1, TO_AND, a, tvt_k(wsub(vb, 1)));
        }
    } else if op == TO_AND {
        if a == b {
            return a;
        }
        if kb {
            let m = tvt_mb(a);
            if (m & (vb ^ TVT_ALL)) == 0 {
                return a;
            }
            if (m & vb) == 0 {
                return tvt_k(0);
            }
            let oa = tvt_op(a);
            if oa == TO_AND && tvt_isk(tvt_b(a)) {
                return tvt_mk2_d(dep - 1, TO_AND, tvt_a(a), tvt_k(tvt_v(tvt_b(a)) & vb));
            }
            if oa == TO_OR {
                let p = tvt_a(a);
                let q = tvt_b(a);
                if (tvt_mb(p) & vb) == 0 {
                    return tvt_mk2_d(dep - 1, TO_AND, q, b);
                }
                if (tvt_mb(q) & vb) == 0 {
                    return tvt_mk2_d(dep - 1, TO_AND, p, b);
                }
            }
        }
        if tvt_isbool(a) && tvt_op(b) == TO_XOR && tvt_a(b) == a && tvt_is1(tvt_b(b)) {
            return tvt_k(0);
        }
        if tvt_isbool(b) && tvt_op(a) == TO_XOR && tvt_a(a) == b && tvt_is1(tvt_b(a)) {
            return tvt_k(0);
        }
    } else if op == TO_OR {
        if a == b {
            return a;
        }
        if kb && vb == 0 {
            return a;
        }
        if kb && vb == TVT_ALL {
            return b;
        }
        if kb && tvt_op(a) == TO_OR && tvt_isk(tvt_b(a)) {
            return tvt_mk2_d(dep - 1, TO_OR, tvt_a(a), tvt_k(tvt_v(tvt_b(a)) | vb));
        }
    } else if op == TO_XOR {
        if a == b {
            return tvt_k(0);
        }
        if kb && vb == 0 {
            return a;
        }
        if kb && tvt_op(a) == TO_XOR && tvt_isk(tvt_b(a)) {
            return tvt_mk2_d(dep - 1, TO_XOR, tvt_a(a), tvt_k(tvt_v(tvt_b(a)) ^ vb));
        }
    } else if op == TO_SHL || op == TO_SHR || op == TO_SAR || op == TO_ROTL {
        if kb {
            let k = vb & 63;
            if k == 0 {
                return a;
            }
            if op == TO_SHR && (tvt_mb(a) >> k) == 0 {
                return tvt_k(0);
            }
            if k != vb {
                return tvt_mk2_d(dep - 1, op, a, tvt_k(k));
            }
        } else if tvt_op(b) == TO_AND && tvt_isk(tvt_b(b)) && tvt_v(tvt_b(b)) == 63 {
            return tvt_mk2_d(dep - 1, op, a, tvt_a(b));
        }
    } else if op == TO_EQ {
        if a == b {
            return tvt_k(1);
        }
        if kb && tvt_isbool(a) && vb == 0 {
            return tvt_mk2_d(dep - 1, TO_XOR, a, tvt_k(1));
        }
        if kb && tvt_isbool(a) && vb == 1 {
            return a;
        }
        if kb && (vb > tvt_ub(a) || (vb & (tvt_mb(a) ^ TVT_ALL)) != 0) {
            return tvt_k(0);
        }
    } else if op == TO_ULT {
        if a == b {
            return tvt_k(0);
        }
        if kb && vb == 0 {
            return tvt_k(0);
        }
        if kb && vb == 1 {
            return tvt_mk2_d(dep - 1, TO_EQ, a, tvt_k(0));
        }
        if kb && tvt_ub(a) < vb {
            return tvt_k(1);
        }
        if ka && tvt_ub(b) <= va {
            return tvt_k(0);
        }
        // the carry of p + q: (p + q) < q is (p + q) < p
        if tvt_op(a) == TO_ADD && tvt_b(a) == b && tvt_a(a) != b {
            return tvt_mk2_d(dep - 1, TO_ULT, a, tvt_a(a));
        }
        // p + q cannot carry
        if tvt_op(a) == TO_ADD && tvt_a(a) == b && tvt_sat_add(tvt_ub(tvt_a(a)), tvt_ub(tvt_b(a))) != TVT_ALL {
            return tvt_k(0);
        }
    }
    return tvt_mk(op, a, b, 0, 0);
}

@total fn tvt_add(a: u64, b: u64) -> u64 {
    return tvt_mk2(TO_ADD, a, b);
}
@total fn tvt_sub(a: u64, b: u64) -> u64 {
    return tvt_mk2(TO_SUB, a, b);
}
@total fn tvt_mul(a: u64, b: u64) -> u64 {
    return tvt_mk2(TO_MUL, a, b);
}
@total fn tvt_mulh(a: u64, b: u64) -> u64 {
    return tvt_mk2(TO_MULH, a, b);
}
@total fn tvt_udiv(a: u64, b: u64) -> u64 {
    return tvt_mk2(TO_UDIV, a, b);
}
@total fn tvt_urem(a: u64, b: u64) -> u64 {
    return tvt_mk2(TO_UREM, a, b);
}
@total fn tvt_and(a: u64, b: u64) -> u64 {
    return tvt_mk2(TO_AND, a, b);
}
@total fn tvt_or(a: u64, b: u64) -> u64 {
    return tvt_mk2(TO_OR, a, b);
}
@total fn tvt_xor(a: u64, b: u64) -> u64 {
    return tvt_mk2(TO_XOR, a, b);
}
@total fn tvt_not(a: u64) -> u64 {
    return tvt_mk2(TO_XOR, a, tvt_k(TVT_ALL));
}
@total fn tvt_shl(a: u64, n: u64) -> u64 {
    return tvt_mk2(TO_SHL, a, n);
}
@total fn tvt_shr(a: u64, n: u64) -> u64 {
    return tvt_mk2(TO_SHR, a, n);
}
@total fn tvt_sar(a: u64, n: u64) -> u64 {
    return tvt_mk2(TO_SAR, a, n);
}
@total fn tvt_rotl(a: u64, n: u64) -> u64 {
    return tvt_mk2(TO_ROTL, a, n);
}
// rotr(a, n) = rotl(a, (0 - n) & 63)
@total fn tvt_rotr(a: u64, n: u64) -> u64 {
    return tvt_mk2(TO_ROTL, a, tvt_and(tvt_sub(tvt_k(0), n), tvt_k(63)));
}
@total fn tvt_eq(a: u64, b: u64) -> u64 {
    return tvt_mk2(TO_EQ, a, b);
}
@total fn tvt_ult(a: u64, b: u64) -> u64 {
    return tvt_mk2(TO_ULT, a, b);
}
@total fn tvt_slt(a: u64, b: u64) -> u64 {
    return tvt_mk2(TO_SLT, a, b);
}
@total fn tvt_bswap(a: u64) -> u64 {
    if a == 0 {
        return 0;
    }
    if tvt_isk(a) {
        return tvt_k(bswap(tvt_v(a)));
    }
    if tvt_op(a) == TO_BSWAP {
        return tvt_a(a);
    }
    return tvt_mk(TO_BSWAP, a, 0, 0, 0);
}
@total fn tvt_ite(c: u64, x: u64, y: u64) -> u64 {
    if c == 0 || x == 0 || y == 0 {
        return 0;
    }
    if tvt_isk(c) {
        if tvt_v(c) != 0 {
            return x;
        }
        return y;
    }
    if x == y {
        return x;
    }
    if tvt_isbool(c) && tvt_isk(x) && tvt_isk(y) {
        if tvt_v(x) == 1 && tvt_v(y) == 0 {
            return c;
        }
        if tvt_v(x) == 0 && tvt_v(y) == 1 {
            return tvt_xor(c, tvt_k(1));
        }
    }
    return tvt_mk(TO_ITE, c, x, y, 0);
}

// Booleans: x != 0, not, and, or; and the other comparisons over ULT.
@total fn tvt_truthy(x: u64) -> u64 {
    if x == 0 || tvt_isbool(x) {
        return x;
    }
    return tvt_xor(tvt_eq(x, tvt_k(0)), tvt_k(1));
}
@total fn tvt_bnot(b: u64) -> u64 {
    return tvt_xor(tvt_truthy(b), tvt_k(1));
}
@total fn tvt_band(a: u64, b: u64) -> u64 {
    return tvt_and(tvt_truthy(a), tvt_truthy(b));
}
@total fn tvt_bor(a: u64, b: u64) -> u64 {
    return tvt_or(tvt_truthy(a), tvt_truthy(b));
}
@total fn tvt_ne(a: u64, b: u64) -> u64 {
    return tvt_xor(tvt_eq(a, b), tvt_k(1));
}
@total fn tvt_ule(a: u64, b: u64) -> u64 {
    return tvt_xor(tvt_ult(b, a), tvt_k(1));
}
@total fn tvt_uge(a: u64, b: u64) -> u64 {
    return tvt_xor(tvt_ult(a, b), tvt_k(1));
}

// ---- evaluation ----
// tvt_val[t] for every term t below tvt_n, once the caller has set the
// value of every VAR and load term in tvt_val.
var tvt_val: [u64; TVT_CAP];

@total fn tvt_eval_all() -> u64 {
    let t = 1;
    let n = tvt_n;
    while t < n && t < TVT_CAP fuel TVT_CAP {
        let op = tm_op[t];
        if op == TO_K {
            tvt_val[t] = tm_v[t];
        } else if op != TO_VAR && op != TO_LD64 && op != TO_LD8 {
            tvt_val[t] = tvt_fold(op, tvt_get(tm_a[t]), tvt_get(tm_b[t]), tvt_get(tm_c[t]));
        }
        t = t + 1;
    }
    return 0;
}

@total fn tvt_get(t: u64) -> u64 {
    if t >= TVT_CAP {
        return 0;
    }
    return tvt_val[t];
}
@total fn tvt_set(t: u64, v: u64) -> u64 {
    if t >= TVT_CAP {
        return 0;
    }
    tvt_val[t] = v;
    return 0;
}

// ---- printing (diagnostics) ----

var tvt_opn: [u8; 128] = "? k v ld64 ld8 + - * mulh / % & | ^ << >> sar rotl bswap == < slt ite ";

@total fn tvt_put_op(op: u64) -> u64 {
    let i = 0;
    let w = 0;
    while i < 127 && w < op fuel 128 {
        if tvt_opn[i] == ' ' {
            w = w + 1;
        }
        i = i + 1;
    }
    while i < 127 && tvt_opn[i] != ' ' fuel 128 {
        put(tvt_opn[i]);
        i = i + 1;
    }
    return 0;
}

@total fn tvt_put_hex(v: u64) -> u64 {
    put('0');
    put('x');
    let k = 0;
    let started = 0;
    while k < 16 fuel 16 {
        let d = (v >> (60 - 4 * k)) & 15;
        if d != 0 || started || k == 15 {
            started = 1;
            if d < 10 {
                put('0' + d);
            } else {
                put('a' + d - 10);
            }
        }
        k = k + 1;
    }
    return 0;
}

// Term t as a prefix expression, dep levels deep (deeper: #index).
@rec(8) fn tvt_print_d(dep: u64, t: u64) -> u64 {
    let op = tvt_op(t);
    if op == TO_K {
        tvt_put_hex(tvt_v(t));
        return 0;
    }
    if op == TO_VAR {
        put('v');
        put_num(tvt_v(t));
        return 0;
    }
    if dep == 0 {
        put('#');
        put_num(t);
        return 0;
    }
    put('(');
    tvt_put_op(op);
    if op == TO_LD64 || op == TO_LD8 {
        put('@');
        put_num(tvt_v(t));
    }
    put(' ');
    tvt_print_d(dep - 1, tvt_a(t));
    if op != TO_LD64 && op != TO_LD8 && op != TO_BSWAP {
        put(' ');
        tvt_print_d(dep - 1, tvt_b(t));
    }
    if op == TO_ITE {
        put(' ');
        tvt_print_d(dep - 1, tvt_c(t));
    }
    put(')');
    return 0;
}

@total fn tvt_print(t: u64) -> u64 {
    return tvt_print_d(4, t);
}
