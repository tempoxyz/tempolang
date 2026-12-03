// Divergence D5 (lean/README.md): md_cse_call (src-tl/tl0c/modes.tl) only
// invalidated kept loads of @mode(...: unique) spans on store64, store8 and
// calls with symbol ID > S_NW_LAST, omitting store32, store64_nt, vcopy and
// vzero (all <= S_NW_LAST). Under default TL_OPT=2 (and TL_OPT_OFF=isel /
// TL_OPT_OFF=facts on smaller spans), all four functions silently returned
// stale pre-store values (sum 80 instead of 203). Fixed in src-tl/tl0c/modes.tl:
// Lean and every tl0c opt level now exit 203.
@total fn main() -> u64 {
    let p = arena_alloc(0x80000000);
    let q = arena_alloc(0x80000000);
    store64(p + 0x7fff0000, 32);
    store64(q + 0x7fff0000, 10);
    let r1 = f_s32(p, q);
    store64(q + 0x7fff0000, 10);
    let r2 = f_vz(p, q);
    store64(q + 0x7fff0000, 10);
    let r3 = f_vc(p, q);
    store64(q + 0x7fff0000, 10);
    let r4 = f_nt(p, q);
    return wadd(wadd(r1, r2), wadd(r3, r4));
}
@total @insns(1000) @span(d, 0x80000000, a, 0x80000000) @mode(a: unique) fn f_s32(d: u64, a: u64) -> u64 {
    let x = load64(a + 0x7fff0000);
    store32(a + 0x7fff0000, 99);
    let y = load64(a + 0x7fff0000);
    return wadd(x, y);
}
@total @insns(1000) @span(d, 0x80000000, a, 0x80000000) @mode(a: unique) fn f_vz(d: u64, a: u64) -> u64 {
    let x = load64(a + 0x7fff0000);
    vzero(a + 0x7fff0000, 32);
    let y = load64(a + 0x7fff0000);
    return wadd(x, y);
}
@total @insns(1000) @span(d, 0x80000000, a, 0x80000000) @mode(a: unique) fn f_vc(d: u64, a: u64) -> u64 {
    let x = load64(a + 0x7fff0000);
    vcopy(a + 0x7fff0000, d + 0x7fff0000, 32);
    let y = load64(a + 0x7fff0000);
    return wadd(x, y);
}
@total @insns(1000) @span(d, 0x80000000, a, 0x80000000) @mode(a: unique) fn f_nt(d: u64, a: u64) -> u64 {
    let x = load64(a + 0x7fff0000);
    store64_nt(a + 0x7fff0000, 32);
    mfence();
    let y = load64(a + 0x7fff0000);
    return wadd(x, y);
}
