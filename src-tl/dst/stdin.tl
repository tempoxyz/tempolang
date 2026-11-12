// main for the DST: the program, tlc gen's listing and the code on stdin,
// 0-separated; seeds from argv (see dst/main.tl's dst_main).

fn main() -> u64 {
    init_words();
    read_all();
    let total = len;
    let z1 = 0;
    while z1 < total && src[z1] != 0 fuel MAX_SRC {
        z1 = z1 + 1;
    }
    let z2 = z1 + 1;
    while z2 < total && src[z2] != 0 fuel MAX_SRC {
        z2 = z2 + 1;
    }
    if z2 >= total {
        exit(2);
    }
    return dst_main(z1, z2, total, 0);
}
