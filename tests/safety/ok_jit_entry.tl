// JIT entries (src-tl/tl0c/jitent.tl): a call2 into an entry global is
// checked as a call of its model, the tl0 function the generated code
// computes, so the dispatchers two and three need no @trusted. two's entry
// is guarded by on (on == 1 there proves e_two != 0), three tests its entry
// itself; three passes a and b as 16-bit fields of rsi. init sets on only
// after setup (a top-level call) set e_two, and off_and_back turns on back
// to a value it held. What stays trusted is build's contract: its page
// computes the models (here: xor eax, eax; ret, which returns 0 and writes
// nothing, as m_two and m_three do).
// Runs: exit 3
var on: u64;
var arr: [u64; 8];
@entry(build, m_two, on) var e_two: u64;
@entry(build, m_three) var e_three: u64;

@trusted("mmap(2) of a page holding xor eax, eax; ret")
fn build() -> u64 {
    let p = syscall6(9, 0, 4096, 7, 34, 18446744073709551615, 0);
    store8(p, 0x31);
    store8(p + 1, 0xc0);
    store8(p + 2, 0xc3);
    return p;
}

@pre(d < 8 && a < 8)
fn m_two(d: u64, a: u64) -> u64 {
    if arr[d] == arr[a] {
        return 0;
    }
    return 0;
}

@pre(d < 8 && a < 4 && b < 4)
fn m_three(d: u64, a: u64, b: u64) -> u64 {
    if arr[d] == arr[a + b] {
        return 0;
    }
    return 0;
}

@pre(d < 8 && a < 8)
fn two(d: u64, a: u64) -> u64 {
    if on == 1 {
        return call2(e_two, d, a);
    }
    return m_two(d, a);
}

@pre(d < 8 && a < 4 && b < 4)
fn three(d: u64, a: u64, b: u64) -> u64 {
    if e_three != 0 {
        return call2(e_three, d, a | (b << 16));
    }
    return m_three(d, a, b);
}

fn setup() -> u64 {
    e_two = build();
    return 0;
}

fn init() -> u64 {
    setup();
    on = 1;
    e_three = build();
    return 0;
}

fn off_and_back() -> u64 {
    let was = on;
    on = 0;
    two(1, 2);
    on = was;
    return 0;
}

fn main() -> u64 {
    init();
    off_and_back();
    return wadd(wadd(two(3, 4), three(7, 3, 2)), 3);
}
