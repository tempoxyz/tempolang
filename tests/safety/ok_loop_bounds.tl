// Loop invariants with no fuel step to cap them: a counter that wraps
// (if nv == 8 { nv = 0; }) is kept below 8 by the == threshold on nv; a
// local set from the counter in a branch (last = i + 1 under i < n) is
// kept at hi(n) by the condition's own bound; an accumulator that adds an
// element at most 1 (ok_[i], every store 0 or 1) or 1 in a branch stays
// below its fuel times that; and l != 0 counts down like l > 0.
// Runs: exit 0.
var tab: [u64; 8];
var hits: [u64; 256];
var ok_: [u64; 256];
@total fn wrap(n: u64) -> u64 {
    let nv = 0;
    let i = 0;
    while i < n && i < 100 fuel 100 {
        tab[nv] = i;
        nv = nv + 1;
        if nv == 8 {
            nv = 0;
        }
        i = i + 1;
    }
    return nv;
}
@total fn lastof(n0: u64) -> u64 {
    let n = n0;
    if n > 256 {
        n = 256;
    }
    let last = 0;
    let i = 0;
    while i < n fuel 256 {
        if hits[i] == 1 {
            last = i + 1;
        }
        i = i + 1;
    }
    if last == 0 {
        return 0;
    }
    return hits[last - 1];
}
@total fn mark(i: u64) -> u64 {
    if i < 256 {
        ok_[i] = 1;
    }
    return 0;
}
@total fn count() -> u64 {
    let cv = 0;
    let got = 0;
    let i = 0;
    while i < 256 fuel 256 {
        cv = cv + ok_[i];
        if hits[i] == 1 {
            got = got + 1;
        }
        i = i + 1;
    }
    return (cv + 1) + (got + 1);
}
@total fn down() -> u64 {
    let l = 8;
    let s = 0;
    while l != 0 fuel 8 {
        l = l - 1;
        s = s + tab[l];
    }
    return s;
}
fn main() -> u64 {
    hits[3] = 1;
    mark(3);
    return wrap(10) + lastof(10) + count() + down() - 51;
}
@legacy;
