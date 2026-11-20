// spf rt_core.tl: the pure stand-in for src-tl/rt.tl in the SPF core (docs/ARCHITECTURE.md, Zone SPF).
// Owner: driver+assembly lane. The core never does I/O or syscalls, so the runtime hooks
// that shared tl-exec files reach are pure here:
//   rt_fatal(code)   a capacity or invariant abort: records the code, then traps (ud2),
//                    exactly like an overflow trap (rt.tl: exit(code))
//   rt_mmap(n)       n fresh zeroed bytes from the bump arena, which the driver mapped
//                    before entering seccomp (rt.tl: its own mmap)
//   rt_call2(f,a,b)  a call into generated code: the core has none (pc_nojit.tl keeps
//                    crypto/blake2f.tl's b2f_jit 0), so it traps like rt_fatal(98)
//   put(c), put_num(v), flush()   debug output sinks: discarded (tracing code in evm.tl)
// Test drivers that want real I/O build with tests/spf/files.sh --rt, which lists
// src-tl/rt.tl in place of this file.

var rt_fatal_code: u64;

@trusted("traps with code: it never returns") fn rt_fatal(code: u64) -> u64 {
    rt_fatal_code = code;
    let z = 0;
    return code / z;
}

@trusted("n fresh zeroed bytes from the bump arena; arena_alloc halts when the arena is full") fn rt_mmap(n: u64) -> u64 {
    return arena_alloc(n);
}

// n fresh bytes from the bump arena, as a span; arena_alloc halts when the arena is full.
@trusted("arena_alloc halts when the arena is full") @span(return, n) fn rt_alloc(n: u64) -> u64 {
    return arena_alloc(n);
}

fn rt_call2(f: u64, a: u64, b: u64) -> u64 {
    return rt_fatal(98);
}

// put and put_num: hook stubs ("return K;"), no output in the SPF core.
fn put(c: u64) -> u64 {
    return 0;
}

fn put_num(v: u64) -> u64 {
    return 0;
}

fn flush() -> u64 {
    return 0;
}
@legacy;
