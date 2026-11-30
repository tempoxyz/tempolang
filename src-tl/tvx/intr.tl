// tvx intrinsics (prefix tvi_): the term rewrites for tl0c's constant
// division sequences (gen.tl t0_magic_divmod, t0_div_test), and the effect
// models of the system intrinsics, call2 and the wide memory forms that
// src.tl and x86s.tl share.
//
// Constant division. tl0c divides by a constant d (3 <= d < 2^63, not a
// power of two) with a multiply (Granlund and Montgomery 1994): either
// mulhi(x, m) >> s, or with a 65-bit magic 2^64 + m,
// (t + ((x - t) >> 1)) >> s with t = mulhi(x, m). Neither names d. When
// tvt_shr meets one of these shapes, tvi_magic_d finds the one d the
// constants can stand for and checks, exactly in 128 bits, their theorem
// 4.2's condition for it: 2^(64+L) <= M * d <= 2^(64+L) + 2^L, where M is
// the full magic (m, or 2^64 + m) and L the total shift past the high
// word (s, or s + 1 for the 65-bit form, whose (t + ((x - t) >> 1)) is
// (x + t) >> 1 = floor(x * (2^64 + m) / 2^65) without the 65th bit). The
// condition gives floor(x * M / 2^(64+L)) = floor(x / d) for every x <
// 2^64, so the shape is rewritten to UDIV(x, d), the term the source's
// x / d builds. A remainder by a nonzero constant is the linear form
// x - d * UDIV(x, d) on both sides (tvt_urem), which is what tl0c's
// imul and sub compute from the quotient.
//
// Divisibility (t0_div_test): ror(x * inv, k) <= (2^64 - 1) / d holds
// exactly when d = d0 * 2^k divides x, d0 odd and inv its inverse mod
// 2^64 (their section 9). tvt_ult meets lim < ror(u, k) with u linear:
// inv is u's leading coefficient (odd), d0 its inverse (Newton, checked
// by inv * d0 == 1), x = d0 * u (so x * inv == u exactly), and the
// rewrite needs lim == (2^64 - 1) / d with d = d0 << k not wrapping; it
// gives "not (x - d * UDIV(x, d) == 0)", the source's x % d != 0.

const TVI_NOM = 18446744073709551615;

// (hi, lo) of M * d where M is m (slow 0) or 2^64 + m (slow 1): hi in
// tvi_h, lo returned.
var tvi_h: u64;
fn tvi_mul128(m: u64, slow: u64, d: u64) -> u64 {
    let h = mulhi(m, d);
    if slow != 0 {
        h = wadd(h, d);
    }
    tvi_h = h;
    return wmul(m, d);
}

// The divisor d (1 <= d < 2^63) that magic M (m, or 2^64 + m when slow)
// with total shift L stands for: 2^(64+L) <= M * d <= 2^(64+L) + 2^L
// checked exactly; 0 when none.
fn tvi_magic_d(m: u64, slow: u64, l: u64) -> u64 {
    if l > 62 || l == 0 {
        return 0;
    }
    let p = 1 << l;
    // the least d with hi(M * d) >= 2^L (hi grows with d; d < 2^63 keeps
    // hi + d below 2^64)
    let lo = 1;
    let hi = 0x7fffffffffffffff;
    tvi_mul128(m, slow, hi);
    if tvi_h < p {
        return 0;
    }
    let q = 0;
    while lo < hi && q < 70 fuel 70 {
        let mid = wadd(lo, wsub(hi, lo) >> 1);
        tvi_mul128(m, slow, mid);
        if tvi_h >= p {
            hi = mid;
        } else {
            lo = wadd(mid, 1);
        }
        q = q + 1;
    }
    let d = lo;
    let w = tvi_mul128(m, slow, d);
    // M * d - 2^(64+L) in [0, 2^L]: the high word exactly 2^L, the low
    // at most 2^L
    if tvi_h != p || w > p {
        return 0;
    }
    return d;
}

// The magic division shapes as tvt_shr(a, s) meets them: UDIV(x, d), or
// TVI_NOM when a >> s is not one.
fn tvi_shr_magic(a: u64, s: u64) -> u64 {
    if s == 0 || s > 63 {
        return TVI_NOM;
    }
    let ka = tvt_kind(a);
    if ka == TVK_MULHI {
        // mulhi(x, m) >> s
        let x = tvt_ta(a);
        let mk = tvt_tb(a);
        if tvt_isk(x) {
            x = tvt_tb(a);
            mk = tvt_ta(a);
        }
        if tvt_isk(mk) == 0 || tvt_isk(x) {
            return TVI_NOM;
        }
        let d = tvi_magic_d(tvt_kval(mk), 0, s);
        if d < 3 || (d & (d - 1)) == 0 {
            return TVI_NOM;
        }
        return tvt_node(TVK_UDIV, x, tvt_k(d), 0);
    }
    if ka != TVK_LIN || s > 61 {
        return TVI_NOM;
    }
    // u + t with u = (x - t) >> 1, t = mulhi(x, m): two atoms, both of
    // coefficient 1, no constant
    let r = tvt_tc(a);
    if tvt_ta(a) != 1 || tvt_kind(r) != TVK_LIN || tvt_ta(r) != 1 || tvt_kind(tvt_tc(r)) != TVK_CONST || tvt_kval(tvt_tc(r)) != 0 {
        return TVI_NOM;
    }
    let u = tvt_tb(a);
    let t = tvt_tb(r);
    if tvt_kind(u) == TVK_MULHI {
        let w = u;
        u = t;
        t = w;
    }
    if tvt_kind(t) != TVK_MULHI || tvt_kind(u) != TVK_SHR || tvt_tb(u) != tvt_k(1) {
        return TVI_NOM;
    }
    let x = tvt_ta(t);
    let mk = tvt_tb(t);
    if tvt_isk(x) {
        x = tvt_tb(t);
        mk = tvt_ta(t);
    }
    if tvt_isk(mk) == 0 || tvt_isk(x) {
        return TVI_NOM;
    }
    if tvt_ta(u) != tvt_sub(x, t) {
        return TVI_NOM;
    }
    let d = tvi_magic_d(tvt_kval(mk), 1, s + 1);
    if d < 3 || (d & (d - 1)) == 0 {
        return TVI_NOM;
    }
    return tvt_node(TVK_UDIV, x, tvt_k(d), 0);
}

// lim < b with b = ror(u, k) (ROTL(u, 64 - k)) or u (k = 0), u linear:
// the predicate "d does not divide x" (see above), else TVI_NOM.
fn tvi_divtest(b: u64, lim: u64) -> u64 {
    let u = b;
    let k = 0;
    if tvt_kind(b) == TVK_ROTL {
        let r = tvt_tb(b);
        if tvt_isk(r) == 0 {
            return TVI_NOM;
        }
        k = (64 - (tvt_kval(r) & 63)) & 63;
        u = tvt_ta(b);
    }
    if tvt_kind(u) != TVK_LIN {
        return TVI_NOM;
    }
    let inv = tvt_ta(u);
    if (inv & 1) == 0 || inv == 1 {
        return TVI_NOM;
    }
    // d0 = inv^-1 mod 2^64 (each Newton step doubles the correct bits)
    let d0 = inv;
    let i = 0;
    while i < 6 fuel 6 {
        d0 = wmul(d0, wsub(2, wmul(inv, d0)));
        i = i + 1;
    }
    if wmul(inv, d0) != 1 || k > 62 {
        return TVI_NOM;
    }
    let d = d0 << k;
    if (d >> k) != d0 || d < 3 || d >= 0x8000000000000000 || (d & (d - 1)) == 0 {
        return TVI_NOM;
    }
    if lim != TVT_MAXK / d {
        return TVI_NOM;
    }
    let x = tvt_scale(u, d0);
    return tvt_ne(tvt_urem(x, tvt_k(d)), tvt_k(0));
}
