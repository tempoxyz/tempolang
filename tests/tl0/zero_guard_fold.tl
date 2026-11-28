// expect: exit 42
// A zero test a guard on the same name decides compiles only the branch
// that runs (tl0c/units.tl un_kd, gen.tl t0_kfold): x, bound once and
// never assigned, is non-zero past "if x == 0 { return ...; }", so the
// later "if x == 0" and the else of "if x != 0" are dead; j, a session
// start that cannot fail, is non-zero, so "if j == 0" is dead too. Without
// the fold each dead branch's straight-line code would pass @insns.
session Zg {
    -> ZgOpen by zg_open;
    ZgOpen -> by zg_close;
}
fn zg_open() -> ZgOpen {
    return 1;
}
fn zg_close(j: ZgOpen) -> u64 {
    return 0;
}
@total fn big(v: u64) -> u64 {
    return wmul(wadd(wmul(v, 3), 5), wadd(wmul(v, 7), 11)) ^ wmul(wadd(v, 13), wadd(v, 17)) ^ wmul(wadd(v, 19), wadd(v, 23));
}
@insns(60)
fn f(x: u64) -> u64 {
    if x == 0 {
        return 0;
    }
    let s = x;
    if x == 0 {
        s = big(s) ^ big(wadd(s, 1)) ^ big(wadd(s, 2));
    }
    if x != 0 {
        s = wadd(s, 1);
    } else {
        s = big(s) ^ big(wadd(s, 3)) ^ big(wadd(s, 4));
    }
    let j = zg_open();
    if j == 0 {
        return big(s) ^ big(wadd(s, 5)) ^ big(wadd(s, 6));
    }
    zg_close(j);
    return s;
}
fn main() -> u64 {
    return f(wadd(40, argc()));
}
