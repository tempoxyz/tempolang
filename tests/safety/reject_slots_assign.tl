// Slot regions (src-tl/tl0c/own.tl): a local or slot parameter stands for
// every value its name is given in the body, so one value that is not a
// region of the array is enough: an assignment of a raw slot on one path
// (99), of an expression with no region on another (100), an assignment
// after the call that reaches it through the loop (100), a slot parameter
// given a raw slot (99: it was taken as checked by its callers), an inner
// binding of the same name whose value flows out through another local
// (99), and a value built from the local itself with no region below it
// (100).
// Expected: tl0c: error 100 line 36; check0 also lists 99 at lines 42,
// 57 and 68 and 100 at lines 46 and 75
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

fn paths(bit: u64) -> u64 {
    let r = EH_R0;
    if bit == 1 {
        r = 16 + 7 * bit;
    }
    k6_copy(r, EH_R1); // <- error
    let s = EH_R1;
    if bit == 2 {
        // KJ_PSL's slot, as a number
        s = 37;
    }
    k6_copy(s, EH_R0);
    let j = 0;
    let t = EH_R0;
    while j < 3 fuel 3 {
        k6_copy(t, EH_R1);
        t = 16 + 7 * j;
        j = j + 1;
    }
    return 0;
}

@slots(k6v, d) fn param(d: u64) -> u64 {
    if d == EH_R1 {
        d = 37;
    }
    k6_copy(d, EH_R0);
    return 0;
}

fn shadow(c: u64) -> u64 {
    let x = EH_R0;
    let y = x;
    if c > 0 {
        let x = 37;
        y = x;
    }
    k6_copy(y, EH_R1);
    let w = 5 * c;
    let k = 0;
    while k < 2 fuel 2 {
        w = w + 1;
        k = k + 1;
    }
    k6_copy(w, EH_R1);
    return 0;
}

fn main() -> u64 {
    k6v[KJ_PSL * 4] = 7;
    paths(1);
    param(EH_R1);
    shadow(1);
    return k6v[KJ_PSL * 4] - 7;
}
@legacy;
