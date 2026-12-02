// tlc mem0: violation 212 line 45 (rawmap's mapping, reached on every
// call: main's @mem_budget(64 MiB) is over). The set-once machine rule of
// tl0c/mem.tl's first-use inference (mm_gnum; ok_mem_once_machine.tl)
// holds only for a machine whose zero state's only edge leads to a
// terminal state: each init below has ok_mem_once_machine.tl's shape but
// allocates per call (1000 calls): a terminal state with an edge back
// (rst_init: Ready -> Cold), a zero state with two edges out (two_init),
// a zero state whose only edge leads to a state that moves on (warm_init:
// Warm is not terminal), and a guard that returns on the zero state
// (inv_init: "G == Z" is not set).
const PG = 1048576;
machine Rst {
    Cold, Ready;
    Cold -> Ready;
    Ready -> Cold;
}
machine Two {
    Cold, Ready, Gone;
    Cold -> Ready;
    Cold -> Gone;
    Gone -> Ready;
    Ready -> Ready;
}
machine Three {
    Cold, Warm, Ready;
    Cold -> Warm;
    Warm -> Warm;
    Warm -> Ready;
    Ready -> Ready;
}
machine Once {
    Cold, Ready;
    Cold -> Ready;
    Ready -> Ready;
}
var a: u64;
var a_ok: Rst;
var b: u64;
var b_ok: Two;
var c: u64;
var c_ok: Three;
var d: u64;
var d_ok: Once;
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
fn rst_init() -> u64 {
    if a_ok == Rst.Ready {
        return 0;
    }
    a = shm(PG);
    a_ok = Rst.Ready;
    return 1;
}
fn rst_drop() -> u64 {
    if a_ok == Rst.Ready {
        a_ok = Rst.Cold;
    }
    return 0;
}
fn two_init() -> u64 {
    if b_ok == Two.Ready {
        return 0;
    }
    b = shm(PG);
    b_ok = Two.Ready;
    return 1;
}
fn warm_init() -> u64 {
    if c_ok == Three.Ready {
        return 0;
    }
    c = shm(PG);
    c_ok = Three.Warm;
    c_ok = Three.Ready;
    return 1;
}
fn inv_init() -> u64 {
    if d_ok == Once.Cold {
        return 0;
    }
    d = shm(PG);
    return 1;
}
fn inv_set() -> u64 {
    if d_ok == Once.Cold {
        d_ok = Once.Ready;
    }
    return 0;
}
@mem_budget(67108864) fn main() -> u64 {
    inv_set();
    let i = 0;
    while i < 1000 fuel 1000 {
        rst_init();
        two_init();
        warm_init();
        inv_init();
        i = i + 1;
    }
    rst_drop();
    store8(a, 1);
    store8(b, 1);
    store8(c, 1);
    store8(d, 1);
    return 0;
}
@legacy;
