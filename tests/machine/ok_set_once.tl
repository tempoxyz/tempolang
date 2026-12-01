// Runs: exit 0. A set-once flag as a machine (docs/TYPESTATE.md, "Set-once
// flags"): a 0/1 global set once at init. Byte-identical to
// ok_set_once_flag.tl, the same program with a u64 flag.
machine Mode {
    Off, On;
    Off -> On;
}
var g: Mode;
var g_n: u64;
fn so_init() -> u64 {
    if g == Mode.On {
        return 0;
    }
    g_n = g_n + 1;
    g = Mode.On;
    return 1;
}
fn so_use() -> u64 {
    if g == Mode.On {
        return 2;
    }
    return 3;
}
fn main() -> u64 {
    if so_use() != 3 {
        return 1;
    }
    if so_init() != 1 {
        return 2;
    }
    if so_init() != 0 {
        return 3;
    }
    if so_use() != 2 || g_n != 1 {
        return 4;
    }
    return 0;
}
@legacy;
