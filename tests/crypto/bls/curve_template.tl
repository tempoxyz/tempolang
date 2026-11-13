
// ---- {G}: points over {F} in homogeneous projective (X:Y:Z), at slot s:
// X = s, Y = s+{E}, Z = s+2*{E}; infinity is (0:1:0). Complete addition and
// doubling for a = 0 (Renes-Costello-Batina 2016, algorithms 7 and 9), so
// the ladder has no exceptional cases.

// ct-public: d s
fn ct_{G}_copy(d: u64, s: u64) -> u64 {
    ct_{F}_copy(d, s);
    ct_{F}_copy(d + {E}, s + {E});
    ct_{F}_copy(d + 2 * {E}, s + 2 * {E});
    return 0;
}

// ct-public: d
fn ct_{G}_set_inf(d: u64) -> u64 {
    ct_{F}_copy(d, {ZERO});
    ct_{F}_copy(d + {E}, {ONE});
    ct_{F}_copy(d + 2 * {E}, {ZERO});
    return 0;
}

// ct-public: d a
fn ct_{G}_from_affine(d: u64, a: u64) -> u64 {
    ct_{F}_copy(d, a);
    ct_{F}_copy(d + {E}, a + {E});
    ct_{F}_copy(d + 2 * {E}, {ONE});
    return 0;
}

// ct-public: d a b
fn ct_{G}_select(d: u64, bit: u64, a: u64, b: u64) -> u64 {
    ct_{F}_select(d, bit, a, b);
    ct_{F}_select(d + {E}, bit, a + {E}, b + {E});
    ct_{F}_select(d + 2 * {E}, bit, a + 2 * {E}, b + 2 * {E});
    return 0;
}

// ct-public: d a
fn ct_{G}_neg(d: u64, a: u64) -> u64 {
    ct_{F}_copy(d, a);
    ct_{F}_neg(d + {E}, a + {E});
    ct_{F}_copy(d + 2 * {E}, a + 2 * {E});
    return 0;
}

// ct-public: d p q
fn ct_{G}_add(d: u64, p: u64, q: u64) -> u64 {
    let x1 = p;
    let y1 = p + {E};
    let z1 = p + 2 * {E};
    let x2 = q;
    let y2 = q + {E};
    let z2 = q + 2 * {E};
    let t0 = {T};
    let t1 = {T} + {E};
    let t2 = {T} + 2 * {E};
    let t3 = {T} + 3 * {E};
    let t4 = {T} + 4 * {E};
    let x3 = {T} + 5 * {E};
    let y3 = {T} + 6 * {E};
    let z3 = {T} + 7 * {E};
    ct_{F}_mul(t0, x1, x2);
    ct_{F}_mul(t1, y1, y2);
    ct_{F}_mul(t2, z1, z2);
    ct_{F}_add(t3, x1, y1);
    ct_{F}_add(t4, x2, y2);
    ct_{F}_mul(t3, t3, t4);
    ct_{F}_add(t4, t0, t1);
    ct_{F}_sub(t3, t3, t4);
    ct_{F}_add(t4, y1, z1);
    ct_{F}_add(x3, y2, z2);
    ct_{F}_mul(t4, t4, x3);
    ct_{F}_add(x3, t1, t2);
    ct_{F}_sub(t4, t4, x3);
    ct_{F}_add(x3, x1, z1);
    ct_{F}_add(y3, x2, z2);
    ct_{F}_mul(x3, x3, y3);
    ct_{F}_add(y3, t0, t2);
    ct_{F}_sub(y3, x3, y3);
    ct_{F}_add(x3, t0, t0);
    ct_{F}_add(t0, x3, t0);
    ct_{G}_mulb3(t2, t2);
    ct_{F}_add(z3, t1, t2);
    ct_{F}_sub(t1, t1, t2);
    ct_{G}_mulb3(y3, y3);
    ct_{F}_mul(x3, t4, y3);
    ct_{F}_mul(t2, t3, t1);
    ct_{F}_sub(x3, t2, x3);
    ct_{F}_mul(y3, y3, t0);
    ct_{F}_mul(t1, t1, z3);
    ct_{F}_add(y3, t1, y3);
    ct_{F}_mul(t0, t0, t3);
    ct_{F}_mul(z3, z3, t4);
    ct_{F}_add(z3, z3, t0);
    ct_{G}_copy(d, x3);
    return 0;
}

// ct-public: d p
fn ct_{G}_dbl(d: u64, p: u64) -> u64 {
    let x = p;
    let y = p + {E};
    let z = p + 2 * {E};
    let t0 = {T};
    let t1 = {T} + {E};
    let t2 = {T} + 2 * {E};
    let x3 = {T} + 5 * {E};
    let y3 = {T} + 6 * {E};
    let z3 = {T} + 7 * {E};
    ct_{F}_sqr(t0, y);
    ct_{F}_add(z3, t0, t0);
    ct_{F}_add(z3, z3, z3);
    ct_{F}_add(z3, z3, z3);
    ct_{F}_mul(t1, y, z);
    ct_{F}_sqr(t2, z);
    ct_{G}_mulb3(t2, t2);
    ct_{F}_mul(x3, t2, z3);
    ct_{F}_add(y3, t0, t2);
    ct_{F}_mul(z3, t1, z3);
    ct_{F}_add(t1, t2, t2);
    ct_{F}_add(t2, t1, t2);
    ct_{F}_sub(t0, t0, t2);
    ct_{F}_mul(y3, t0, y3);
    ct_{F}_add(y3, x3, y3);
    ct_{F}_mul(t1, x, y);
    ct_{F}_mul(x3, t0, t1);
    ct_{F}_add(x3, x3, x3);
    ct_{G}_copy(d, x3);
    return 0;
}

// d = k * p, k a raw scalar slot (low 280 bits scanned), double and add
// always with a mask select: the same operations for every k.
// ct-public: d p k
fn ct_{G}_mul(d: u64, p: u64, k: u64) -> u64 {
    let acc = {TM};
    let tmp = {TM} + 3 * {E};
    ct_{G}_set_inf(acc);
    let i = 0;
    while i < 10 fuel 10 {
        let w = fe[k * NL + 9 - i];
        let j = 0;
        while j < BFP_LW fuel 28 {
            ct_{G}_dbl(acc, acc);
            ct_{G}_add(tmp, acc, p);
            ct_{G}_select(acc, (w >> (27 - j)) & 1, tmp, acc);
            j = j + 1;
        }
        i = i + 1;
    }
    ct_{G}_copy(d, acc);
    return 0;
}

// Affine (x, y) of p into d, d+{E}; returns 1 if p is infinity (then d = 0).
// ct-public: d p
fn ct_{G}_to_affine(d: u64, p: u64) -> u64 {
    let zi = {TM} + 6 * {E};
    let inf = ct_{F}_eq(p + 2 * {E}, {ZERO});
    ct_{F}_inv(zi, p + 2 * {E});
    ct_{F}_mul(d, p, zi);
    ct_{F}_mul(d + {E}, p + {E}, zi);
    return inf;
}

fn {G}_is_inf(p: u64) -> u64 {
    return ct_{F}_eq(p + 2 * {E}, {ZERO});
}

// 1 if affine (x, y) at a satisfies y^2 = x^3 + b.
fn {G}_on_curve(a: u64) -> u64 {
    let t = {TM} + 7 * {E};
    let u = {TM} + 8 * {E};
    ct_{F}_sqr(t, a);
    ct_{F}_mul(t, t, a);
    ct_{F}_add(t, t, {B});
    ct_{F}_sqr(u, a + {E});
    return ct_{F}_eq(t, u);
}

// d = |x| p, |x| = 0xd201000000010000 (public; branches on its bits).
// d must not alias p.
fn {G}_mul_absx(d: u64, p: u64) -> u64 {
    ct_{G}_copy(d, p);
    let k = 63;
    while k > 0 fuel 63 {
        k = k - 1;
        ct_{G}_dbl(d, d);
        if ((BLS_ABSX >> k) & 1) == 1 {
            ct_{G}_add(d, d, p);
        }
    }
    return 0;
}

// 1 if the projective point p is in the order-r subgroup, by the
// endomorphism test ({ENDO}) instead of r * p = O.
fn {G}_in_subgroup(p: u64) -> u64 {
    let t = T_SG + {SG};
    let u = t + 3 * {E};
    let w = u + 3 * {E};
{ENDOBODY}
    ct_{G}_add(w, w, u);
    return {G}_is_inf(w);
}

