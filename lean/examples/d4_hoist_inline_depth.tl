// Divergence D4 (lean/README.md): t0_ilh unconditionally hoists inlined
// callees' depth guards (t0_ilx) into the caller's prologue even when the
// inlined call sits inside an untaken branch. Here rec(9998, 0) reaches depth
// 10000 without calling small(), so Lean and TL_OPT=0 / TL_OPT_OFF=depth /
// TL_OPT_OFF=inline exit 42, while default TL_OPT=2 (and TL_OPT=1) traps
// with SIGILL at rec's prologue (an intentional code-size/instruction trade-off
// documented at src-tl/tl0c/gen.tl:642-649).
@legacy;
fn small() -> u64 { return 7; }
fn rec(n: u64, take: u64) -> u64 {
    if n == 0 {
        if take != 0 { return small() + 1; }
        return 42;
    }
    return rec(n - 1, take);
}
fn main() -> u64 { return rec(9998, 0); }
