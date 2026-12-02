// First proposal after a process start: nothing has imported a block or
// initialized xe. Give the hot segment one selected candidate and force its
// parallel-import fallback, so it accounts for the candidate without reading
// chain state. A silent return instead of X3_W_OFF is the regression.
var x3fh_parent: [u8; 32];

fn main() -> u64 {
    if xe_mode != 0 {
        return 2;
    }
    xpp_n = 1;
    imp_px_w = 1;
    x3_hot(bufaddr(x3fh_parent), 0);
    if x3_lwhy[X3_W_OFF] != 1 {
        return 1;
    }
    return 0;
}
