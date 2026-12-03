// Divergence D3 (lean/README.md): a leaf caller (t0_leaf == 1) skips inc r10,
// so r10 = depth - 1 on entry. When an inlined callee at level x = t0_ilx >= 1
// had its depth guard folded into the leaf's prologue (t0_ilh == 1), gen.tl's
// t0_depth_guard emitted cmp r10, ASM_MAX_DEPTH - x + 1 (or ASM_MAX_DEPTH for
// x == 1) instead of ASM_MAX_DEPTH - x, off by +1: wrapper() at depth 10000
// calling inlined small() at depth 10001 exited 8 instead of trapping under
// TL_OPT=2/1 while Lean and TL_OPT=0 / TL_OPT_OFF=depth / TL_OPT_OFF=inline
// trapped. Fixed in src-tl/tl0c/gen.tl: both sides now trap (depth).
@legacy;
fn small() -> u64 { return 7; }
fn wrapper() -> u64 {
    let a = 1; let b = 2; let c = 3; let d = 4; let e = 5; let f = 6; let g = 7; let h = 8;
    let i = 9; let j = 10; let k = 11; let l = 12; let m = 13; let n = 14; let o = 15; let p = 16;
    let q = a + b + c + d + e + f + g + h + i + j + k + l + m + n + o + p;
    let r = q + a + b + c + d + e + f + g + h + i + j + k + l + m + n + o + p;
    return small() + 1 + 0 * r;
}
fn rec(n: u64) -> u64 {
    if n == 0 { return wrapper(); }
    return rec(n - 1);
}
fn main() -> u64 { return rec(9998); }
