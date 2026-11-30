// The same as pv_taint_callee.tl with sum8 unchecked (@trusted): a checked
// function checks a @span some call leaves unproven at its entry and is not
// marked (gen.tl t0_span_entry), but an unchecked one checks nothing, so it
// is marked (rule 1) and fill, which it calls, is too (rule 3).
// Taint (tl0c/safety.tl sf_pv_taint), rules 1 and 3: tcall (@trusted)
// passes sum8 a pointer with no span, so sum8's @span(p, n) is unproven
// there and sum8's region facts rest on nothing (rule 1): its p + i keeps
// its jb trap. sum8 proves fill's @span(q, m) by those facts, so fill's
// facts rest on nothing too (rule 3): its q + k keeps its trap.
// pv_taint_ret.tl: a callee with only a @span(return, ...) is not marked.
// Runs: exit 42.
const SPAN_MAX = 140737488355328;
var buf: [u8; 64];

@total @span(q, m) fn fill(q: u64, m: u64) -> u64 {
    let k = 0;
    while k < m fuel SPAN_MAX {
        store8(q + k, 1);
        k = k + 1;
    }
    return m;
}

@trusted("test: an unchecked root") @span(p, n) fn sum8(p: u64, n: u64) -> u64 {
    fill(p, n);
    let s = 0;
    let i = 0;
    while i < n fuel SPAN_MAX {
        s = s | load8(p + i);
        i = i + 1;
    }
    return s;
}

@trusted("test: a pointer with no span") fn tcall(a: u64) -> u64 {
    return sum8(a, 64);
}

fn main() -> u64 {
    return tcall(bufaddr(buf)) ^ 43;
}
