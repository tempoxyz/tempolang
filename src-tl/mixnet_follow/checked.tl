// Policy byte kernels: every byte access is against the actual owned span.
const MF_CAP = FL_STR;
@total fn mf_sep(c: u64) -> u64 {
    return c == ',' || c == ' ' || c == 9 || c == 10;
}
@total @span(p, n) @pre(n < MF_CAP)
fn mf_token_start(p: u64, n: u64, i: u64) -> u64 {
    while i < n fuel MF_CAP {
        if mf_sep(load8(p + i)) == 0 { break; }
        i = i + 1;
    }
    return i;
}
@total @span(p, n) @pre(n < MF_CAP)
fn mf_token_end(p: u64, n: u64, i: u64) -> u64 {
    while i < n fuel MF_CAP {
        if mf_sep(load8(p + i)) != 0 { break; }
        i = i + 1;
    }
    return i;
}
// POSIX command substitution removes trailing LF, not other whitespace.
@total @span(p, n) @pre(n <= 65536)
fn mf_trim(p: u64, n: u64) -> u64 {
    let end = n;
    while end > 0 && end <= n && end <= 65536 fuel 65536 {
        let i = end - 1;
        if i >= n { return end; }
        if load8(p + i) != 10 { break; }
        end = end - 1;
    }
    return end;
}
// A nonempty snapshot needs the full first 24 bytes. Resume only in the
// positive signed-shell arithmetic domain; reject overflow, never wrap.
@total @span(p, n) @pre(n <= 24)
fn mf_snapshot_next(p: u64, n: u64) -> u64 {
    if n != 24 { return U64_ALL; }
    let v = 0; let i = 0;
    while i < 8 fuel 8 {
        let k = 23 - i;
        if k >= n { return U64_ALL; }
        v = (v << 8) | load8(p + k); i = i + 1;
    }
    if v >= 9223372036854775807 { return U64_ALL; }
    return v + 1;
}
// Chunk-safe grep -v '^G ' transducer. State: 0=BOL, 1=pending G,
// 2=copy, 3=drop. Output is <= n+1 (one G retained across a boundary).
var mf_filter_state: u64;
@total @span(p, n, dst, cap) @pre(n <= 65536 && cap >= 65537)
fn mf_genesis_chunk(p: u64, n: u64, dst: u64, cap: u64) -> u64 {
    let state = mf_filter_state; let i = 0; let used = 0;
    while i < n fuel 65536 {
        let c = load8(p + i); i = i + 1;
        if state == 1 {
            if c == ' ' { state = 3; }
            else {
                if used >= cap { return U64_ALL; }
                store8(dst + used, 'G'); used = used + 1; state = 2;
            }
        }
        if state == 0 {
            if c == 'G' { state = 1; continue; }
            state = 2;
        }
        if state == 2 {
            if used >= cap { return U64_ALL; }
            store8(dst + used, c); used = used + 1;
        }
        if c == 10 { state = 0; }
    }
    mf_filter_state = state; return used;
}
@total fn mf_after(status: u64, finite: u64) -> u64 {
    if status == 9 { return 1; }
    if status != 0 { return 2; }
    if finite != 0 { return 3; }
    return 4;
}
