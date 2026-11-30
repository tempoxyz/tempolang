// JIT entries (src-tl/tl0c/jitent.tl): an entry holds only what its
// builder returned (or 0 before it is built), so its model describes the
// code it points to: a declaration whose model is @trusted (its body is not
// checked, so it describes nothing), a store of anything else, a reset to 0
// of a guarded entry (on would still say it is built) and a parameter or
// local named as an entry (a call2 would read it, not the entry) are 140. (bufaddr
// of a u64 global, which raw stores could go through, is already error 42;
// jitent.tl refuses it for an entry too.)
// Expected: tl0c: error 140 line 13 (check0 also lists lines 32, 33, 43, 44)
var on: u64;
@entry(build, m, on) var e_on: u64;
@entry(build, m) var e_any: u64;
@entry(build, tm) var e_tm: u64;

@trusted("mmap(2) of a page holding ret")
fn build() -> u64 {
    let p = syscall6(9, 0, 4096, 7, 34, 18446744073709551615, 0);
    store8(p, 0xc3);
    return p;
}

@pre(d < 8)
fn m(d: u64, a: u64) -> u64 {
    return 0;
}

@trusted("not checked")
fn tm(d: u64, a: u64) -> u64 {
    return 0;
}

fn shadow(e_on: u64) -> u64 {
    let e_any = e_on;
    if e_any != 0 {
        call2(e_any, 1, 2);
    }
    return 0;
}

fn main() -> u64 {
    e_on = build();
    on = 1;
    e_any = argc();
    e_on = 0;
    shadow(1);
    return 0;
}
