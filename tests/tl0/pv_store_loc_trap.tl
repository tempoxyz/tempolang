// expect: trap
// store8 at a local address of a value nothing bounds keeps its check
// (tl0c/gen.tl t0_st_emit: cmp rax, 255; ja trap): 256 + argc() traps.
// pv_store_loc.tl has the stores without it.
var buf: [u8; 64];

@trusted("test: a byte store of a value nothing bounds") @span(p, 64) fn put(p: u64, v: u64) -> u64 {
    store8(p + 3, wadd(v, 256));
    return 0;
}

@trusted("test: an unchecked caller") fn main() -> u64 {
    put(bufaddr(buf), argc());
    return 0;
}
