// Negative controls for tl0tv's effects (src-tl/tl0tv/src.tl tvq_write,
// tl0tv/path.tl tvp_event): scripts/tl0tv.sh plants bugs in the writes of
// these functions (tl0tv/main.tl tl0tv_eff_mutants), each of which must
// come out a counterexample. They are not counted as validated functions.
var tvfx_out: [u8; 16];

fn tvfx_write2(a: u64) -> u64 {
    tvfx_out[0] = a & 255;
    write(1, tvfx_out, 0, 1);
    tvfx_out[1] = (a >> 8) & 255;
    write(2, tvfx_out, 1, 2);
    return 0;
}

fn main() -> u64 {
    return tvfx_write2(argc());
}
