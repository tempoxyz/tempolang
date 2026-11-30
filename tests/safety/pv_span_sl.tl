// A span length a caller bounds only by region facts it may not hold
// (tl0c/safety.tl sf_pvsl): bad is unchecked (@trusted) and its caller tcall
// passes it a pointer with no span, so bad checks no region end and its
// region facts are marked. bad's window w = win(p, 64, len) has len bytes by
// win's @span(return, n) alone, len a call's result no interval bounds; so
// dec_t's @span(b, n) rests on that window and dec_t checks it on entry (n
// below 2^47, then b + n below 2^47, or trap). good proves dec_u's span the
// same way (its own window win_u) from sound facts, and dec_u checks
// nothing. The insns lines show dec_t's entry check (11 instructions more
// than dec_u).
// Runs: exit 42.
var buf: [u8; 64];

@total fn pick(x: u64) -> u64 {
    return wadd(wmul(x, 7), 1);
}

@halts("stops the process") fn halt() -> ! {
    exit(3);
    return 0;
}

@halts("a window past 64 bytes") @span(p, 64, return, n) fn win(p: u64, n: u64) -> u64 {
    if n > 64 {
        return halt();
    }
    return p;
}

@halts("a window past 64 bytes") @span(p, 64, return, n) fn win_u(p: u64, n: u64) -> u64 {
    if n > 64 {
        return halt();
    }
    return p;
}

@total @span(b, n) fn dec_t(b: u64, n: u64) -> u64 {
    if n == 0 {
        return 0;
    }
    return load8(b);
}

@total @span(b, n) fn dec_u(b: u64, n: u64) -> u64 {
    if n == 0 {
        return 0;
    }
    return load8(b);
}

@trusted("test: an unchecked caller, its region facts marked") @span(p, 64) fn bad(p: u64, x: u64) -> u64 {
    let len = pick(x);
    let w = win(p, len);
    return dec_t(w, len);
}

@total fn good(x: u64) -> u64 {
    let len = pick(x);
    let w = win_u(bufaddr(buf), len);
    return dec_u(w, len);
}

@trusted("test: a pointer with no span") fn tcall(a: u64) -> u64 {
    return bad(a, 3);
}

fn main() -> u64 {
    return (tcall(bufaddr(buf)) | good(5)) ^ 42;
}
