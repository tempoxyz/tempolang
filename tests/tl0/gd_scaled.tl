// expect: exit 42
// Scaled bounds (tl0c/ensures.tl es_sc_*): a fact (m + C) * K <= N, from
// a @pre conjunct or a condition the code evaluated (its + and * are
// checked, so it held without wrapping), with "c = A & m;" (c <= m, kept
// at a loop's head while every assignment of c in the body masks by m)
// gives "o = c * K0;" (K0 <= K) the relation o + K <= N that folds an
// inlined accessor's guard "if i > n || n - i < 8" at o + C2 (C2 + 8 <=
// K). tlc build0 sums: "guards proven P kept K"
// (tests/safety/gd_scaled.sums). Proven here: find32's three loads per
// cell (the first by the scaled relation alone, the others by it or the
// first one's guard relation), ins16's load and both stores, mirror's load
// at o + 24 ("tb > (mask + 1) * 32"), halted's load (the fact from a
// halting check) and row's two loads ("n * 16 <= nb" with i < n from the
// loop condition; row's one call proves its span, so a relation that
// rests on a condition holds there). Kept: unmasked's load (c = w & 4095
// is not bounded by mask), narrow's load (a 16-byte fact under 32-byte
// cells), stepped's load (c = c + 1 in the loop: no bound at its head),
// past's load at o + 32 (32 + 8 > K) and main's calls.
// tests/safety/gd_scaled.tl is this program without this header line.

var buf: [u8; 512];

@halts("stops the process") fn halt() -> ! {
    exit(7);
    return 0;
}

@halts("stops the process") @span(p, n) fn r64(p: u64, n: u64, i: u64) -> u64 {
    if i > n || n - i < 8 {
        return halt();
    }
    return load64(p + i);
}

@halts("stops the process") @span(p, n) fn w64(p: u64, n: u64, i: u64, v: u64) -> u64 {
    if i > n || n - i < 8 {
        return halt();
    }
    store64(p + i, v);
    return 0;
}

// 32-byte cells: key at o, value at o + 8, tag at o + 16.
@span(t, tb) @pre(mask < 4294967296 && (mask + 1) * 32 <= tb) fn find32(t: u64, tb: u64, mask: u64, w: u64) -> u64 {
    let c = w & mask;
    let it = 0;
    while it <= mask && it < 4294967296 fuel 4294967296 {
        let o = c * 32;
        let tag = r64(t, tb, o + 16);
        if tag == 0 {
            return 0;
        }
        if r64(t, tb, o) == w {
            return r64(t, tb, o + 8);
        }
        c = (c + 1) & mask;
        it = it + 1;
    }
    return 0;
}

// 16-byte cells: K0 16 under the fact's 16.
@span(t, tb) @pre(mask < 4294967296 && (mask + 1) * 16 <= tb) fn ins16(t: u64, tb: u64, mask: u64, w: u64, v: u64) -> u64 {
    let c = w & mask;
    let it = 0;
    while it <= mask && it < 4294967296 fuel 4294967296 {
        let o = 16 * c;
        if r64(t, tb, o) == 0 {
            w64(t, tb, o, w);
            w64(t, tb, o + 8, v);
            return 1;
        }
        c = (c + 1) & mask;
        it = it + 1;
    }
    return 0;
}

@span(t, tb) @pre(mask < 4294967296 && tb > (mask + 1) * 32) fn mirror(t: u64, tb: u64, mask: u64, w: u64) -> u64 {
    let c = w & mask;
    let o = c * 32;
    return r64(t, tb, o + 24);
}

@span(t, tb) @pre(mask < 4294967296) fn halted(t: u64, tb: u64, mask: u64, w: u64) -> u64 {
    if (mask + 1) * 32 > tb {
        return halt();
    }
    let c = (w ^ 1) & mask;
    let o = c * 32;
    return r64(t, tb, o + 8);
}

@span(x, nb) @pre(n < 4294967296 && n * 16 <= nb) fn row(x: u64, nb: u64, n: u64) -> u64 {
    let i = 0;
    let s = 0;
    while i < n && i < 4294967296 fuel 4294967296 {
        let o = i * 16;
        s = wadd(s, wadd(r64(x, nb, o), r64(x, nb, o + 8)));
        i = i + 1;
    }
    return s;
}

@span(t, tb) @pre(mask < 4294967296 && (mask + 1) * 32 <= tb) fn unmasked(t: u64, tb: u64, mask: u64, w: u64) -> u64 {
    let c = w & 4095;
    let o = c * 32;
    return r64(t, tb, o);
}

@span(t, tb) @pre(mask < 4294967296 && (mask + 1) * 16 <= tb) fn narrow(t: u64, tb: u64, mask: u64, w: u64) -> u64 {
    let c = w & mask;
    let o = c * 32;
    return r64(t, tb, o);
}

@span(t, tb) @pre(mask < 4294967296 && (mask + 1) * 32 <= tb) fn stepped(t: u64, tb: u64, mask: u64, w: u64) -> u64 {
    let c = w & mask;
    let it = 0;
    let s = 0;
    while it < 2 fuel 2 {
        let o = c * 32;
        s = wadd(s, r64(t, tb, o));
        c = c + 1;
        it = it + 1;
    }
    return s;
}

@span(t, tb) @pre(mask < 4294967296 && (mask + 1) * 32 <= tb) fn past(t: u64, tb: u64, mask: u64, w: u64) -> u64 {
    let c = w & mask;
    let o = c * 32;
    return r64(t, tb, o + 32);
}

// argc() is 1: tb 512 and mask 7 (16 cells of 32 bytes), values the checker
// cannot bound, so the @pre are checked on entry.
@trusted("test: lengths the checker cannot bound") fn main() -> u64 {
    let t = bufaddr(buf);
    let tb = argc() * 512;
    let mask = argc() * 7;
    w64(t, tb, 3 * 32, 3);
    w64(t, tb, 3 * 32 + 8, 20);
    w64(t, tb, 3 * 32 + 16, 1);
    let a = find32(t, tb, mask, 3);
    // ins16 over the 256 bytes past the table's first: mask 15, w 9 lands in cell 9
    let b = ins16(t + 256, argc() * 256, argc() * 15, 9, 6);
    let v = r64(t + 256, argc() * 256, 9 * 16 + 8);
    let s = wadd(mirror(t, tb + 8, mask, 3), halted(t, tb, mask, 2));
    let r = row(t, 512, argc() * 32);
    let z = wadd(wadd(unmasked(t, tb, mask, 9), narrow(t, tb, mask, 0)), wadd(stepped(t, tb, 6, 0), past(t, tb, 6, 0)));
    // a 20, b 1, v 6, s 0 + 20, r 3 + 20 + 1 + 9 + 6, z 0
    return wsub(wadd(wadd(wadd(a, b), wadd(v, s)), wadd(r, z)), 44);
}
