// expect: trap
// A scaled @pre no call proves is checked on entry (tl0c/safety.tl
// sf_pv_ck, gen.tl t0_pre_entry), with checked + and *, so the relation
// the walk drew from it (tl0c/ensures.tl es_sc_*) holds wherever a folded
// guard rests on it: find32's three guards fold (gd_scaled.tl), and a
// table of 256 bytes under a mask of 15 (16 cells of 32 bytes need 512)
// traps on entry (SIGILL) before any load, where unchecked the probe of
// cell 12 would read past the table (exit 7 if the guard had stayed).
var buf: [u8; 1024];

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

@trusted("test: a table shorter than its mask says") fn main() -> u64 {
    let t = bufaddr(buf);
    store64(t + 12 * 32 + 16, 1);
    return find32(t, argc() * 256, argc() * 15, 12);
}
