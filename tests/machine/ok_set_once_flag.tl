// Runs: exit 0. ok_set_once.tl with its machine written as the u64 flag it
// stands for (0 off, 1 on): the two ELFs are byte-identical.
var g: u64;
var g_n: u64;
fn so_init() -> u64 {
    if g == 1 {
        return 0;
    }
    g_n = g_n + 1;
    g = 1;
    return 1;
}
fn so_use() -> u64 {
    if g == 1 {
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
