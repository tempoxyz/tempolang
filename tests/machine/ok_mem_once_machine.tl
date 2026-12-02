// Runs: exit 0. tl0c/mem.tl's first-use inference (tlc mem0) with
// set-once machine guards (docs/TYPESTATE.md, "Set-once flags"): an init
// function guarded by a machine place whose zero state's only edge leads
// to a terminal state (safety.tl sf_once_setval, the @once guard's rule)
// counts its allocation once in the program, as the same function with a
// 0/1 flag does (mm_infer_once's "G == 1" form, mm_gnum): the guard
// "G == S" (tab_init) or "G != Z" (wide_init: a machine holds only Z or S),
// also as one || term of the guard (mode_init), with "G = S;" at the
// body's top level before the calls or after them (shm halts rather than
// re-enter). main calls each 1000 times, and the bound is finite:
// @mem_budget(64 MiB) holds (reject_mem_once_machine.tl: the shapes that
// still allocate per call).
const PG = 1048576;
machine Once {
    Cold, Ready;
    Cold -> Ready;
    Ready -> Ready;
}
machine Flag {
    Off, On;
    Off -> On;
}
var tab: u64;
var tab_ok: Once;
var wide: u64;
var wide_ok: Once;
var md: u64;
var md_on: Flag;
var md_skip: u64;
@trusted("raw mmap: 0 when it fails") fn rawmap(n: u64) -> u64 {
    let m = syscall6(9, 0, n, 3, 34, 18446744073709551615, 0);
    if m > 18446744073709547520 {
        return 0;
    }
    return m;
}
fn shm(n: u64) -> u64 {
    let m = rawmap(n);
    if m == 0 {
        exit(97);
    }
    return m;
}
fn tab_init() -> u64 {
    if tab_ok == Once.Ready {
        return 0;
    }
    tab = shm(4 * PG);
    tab_ok = Once.Ready;
    return 1;
}
fn wide_init() -> u64 {
    if wide_ok != Once.Cold {
        return 0;
    }
    wide_ok = Once.Ready;
    wide = shm(8 * PG);
    return 1;
}
fn mode_init() -> u64 {
    if md_on == Flag.On || md_skip == 1 {
        return 0;
    }
    md_on = Flag.On;
    md = shm(2 * PG);
    return 1;
}
@mem_budget(67108864) fn main() -> u64 {
    let n = 0;
    let i = 0;
    while i < 1000 fuel 1000 {
        n = n + tab_init() + wide_init() + mode_init();
        i = i + 1;
    }
    if n != 3 {
        return 1;
    }
    store8(tab, 1);
    store8(wide, 1);
    store8(md, 1);
    return 0;
}
@legacy;
