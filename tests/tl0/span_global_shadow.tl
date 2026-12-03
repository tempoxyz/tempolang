// expect: exit 0
// A local, parameter or struct field with the same name as an @span global
// shadows it in its own scope and does not count as touching the global.
@span(64) var wb: u64;

struct Box {
    wb: u64,
}
var bx: Box;

@total @once @ensures(wb != 0) fn wb_init() -> u64 {
    if wb == 0 {
        wb = arena_alloc(64);
    }
    return 0;
}

@total fn shadow_param(wb: u64) -> u64 {
    if wb > 1000 { return 0; }
    wb = wb + 7;
    return wb;
}

@total @span(p, wb) @pre(wb <= 64) fn shadow_span_len(p: u64, wb: u64) -> u64 {
    let s = 0;
    let i = 0;
    while i < wb fuel 64 {
        let b = load8(p + i);
        if s > 1000000 - b { return 0; }
        s = s + b;
        i = i + 1;
    }
    return s;
}

@total fn shadow_local(x: u64) -> u64 {
    if x > 1000 { return 0; }
    let wb = x;
    wb = wb + 11;
    return wb;
}

@total fn shadow_inner_then_global(c: u64) -> u64 {
    if c == 0 {
        let wb = 99;
        wb = wb + 1;
        bx.wb = wb;
    }
    if wb == 0 { return 1; }
    store8(wb + 0, 5);
    store8(wb + 1, 8);
    return load8(wb + 0) + load8(wb + 1);
}

@total fn main() -> u64 {
    wb_init();
    let a = shadow_param(3);
    let b = shadow_local(4);
    let c = shadow_inner_then_global(0);
    if wb == 0 { return 2; }
    let d = shadow_span_len(wb, 2);
    if a != 10 || b != 15 || c != 13 || d != 13 || bx.wb != 100 {
        return 1;
    }
    return 0;
}
