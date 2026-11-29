// tests/suggest: what tlc check0 --suggest offers (tl0c/suggest.tl), one
// function per kind; scripts/suggest.sh --apply inserts them and the
// program still checks and compiles to the same bytes (tests/suggest/run.sh).
gen Tg ends by t_reset grows by t_put protects t_key, t_n;
unit TEnt@Tg;
var t_key: [u64; 16];
@capacity(16, fatal) var t_n: u64;
@stage(block) var basefee: u64;
var tb: [u64; 4];

fn t_reset() -> u64 {
    t_n = 0;
    return 0;
}

fn t_put(k: u64) -> u64 {
    let n = t_n;
    if n >= 16 {
        exit(9);
    }
    t_key[n] = k;
    t_n = n + 1;
    return n;
}

// pure in Tg as it is: reads only the generation's data
fn t_find(k: u64) -> u64 {
    let i = 0;
    while i < t_n && i < 16 fuel 16 {
        if t_key[i] == k {
            return i + 1;
        }
        i = i + 1;
    }
    return 0;
}

// p needs 16 bytes mapped: every caller passes tb (32)
fn second(p: u64) -> u64 {
    return load64(p + 8);
}

// a + 1 must not carry: its callers prove a < 2^64 - 1
@total fn inc(a: u64) -> u64 {
    return a + 1;
}

// taken on trust: the certificates of main list it under rests_on
@trusted("reads the first word of tb") fn peek(p: u64) -> u64 {
    return load64(p);
}

// x is always block-stage, y always a constant
fn charge(x: u64, y: u64) -> u64 {
    return wadd(x, y);
}

fn main() -> u64 {
    t_put(7);
    if t_find(7) != 1 {
        return 1;
    }
    tb[1] = 5;
    basefee = 3;
    let c = wadd(charge(basefee, 2), charge(basefee, 4));
    let s = wadd(wadd(second(tb), inc(basefee)), c);
    if s != 21 || peek(tb) != 0 {
        return 2;
    }
    return 0;
}
