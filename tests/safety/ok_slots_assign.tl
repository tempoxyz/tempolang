// Slot arguments the check follows through a local or slot parameter
// assigned more than once (src-tl/tl0c/own.tl): every value it is given in
// the body is a region, R + an offset or the function's own slot
// parameter: a point that is the parameter or its normalized copy
// (bls12381_curve.tl's subgroup checks), a table entry or its negation
// (the EIP-2537 Straus loop), a cursor stepped by R + 1 each pass, and a
// slot parameter set to a region.
// Runs: exit 0
var k6v: [u64; 256];

// secp256k1.tl: the point temporaries, scratch inside each caller's calls.
@slots(k6v, 21) const K6_T = 16;
// secp256k1_jit.tl: p, n and the argument words, kept across calls.
@slots(k6v, 1) const KJ_PSL = 37;
// secp256k1_ecdh.tl: the ladder's points, parts of the temporaries.
@slots(k6v, 4, K6_T) const EH_R0 = 16;
@slots(k6v, 4, K6_T) const EH_R1 = 20;
// d = a, slots of k6v (four limbs each).
@slots(k6v, d, a) fn k6_copy(d: u64, a: u64) -> u64 {
    let i = 0;
    while i < 4 fuel 4 {
        k6v[d * 4 + i] = k6v[a * 4 + i];
        i = i + 1;
    }
    return 0;
}

@slots(k6v, p) fn subgroup(p: u64, z: u64) -> u64 {
    let a = p;
    if z != 1 {
        a = EH_R0;
        k6_copy(a, p);
    }
    k6_copy(EH_R1, a);
    return 0;
}

fn straus(e: u64) -> u64 {
    let q = K6_T + 4 * (e >> 2);
    if (e & 1) == 1 {
        k6_copy(EH_R1, q);
        q = EH_R1;
    }
    k6_copy(EH_R0, q);
    return 0;
}

fn cursor() -> u64 {
    let r = EH_R0;
    let j = 0;
    while j < 3 fuel 3 {
        k6_copy(r, EH_R1);
        r = r + 1;
        j = j + 1;
    }
    return 0;
}

@slots(k6v, d) fn reset(d: u64, c: u64) -> u64 {
    if c > 0 {
        d = EH_R0;
    }
    k6_copy(d, EH_R1);
    return 0;
}

fn main() -> u64 {
    k6v[KJ_PSL * 4] = 7;
    subgroup(EH_R1, 2);
    straus(3);
    cursor();
    reset(EH_R1, 1);
    return k6v[KJ_PSL * 4] - 7;
}
@legacy;
