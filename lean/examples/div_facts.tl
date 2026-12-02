@total fn dvf_room(k: u64, bk: u64, d1: u64) -> u64 {
    if k < bk || k > 65536 || d1 < 2 || d1 > 140737488355329 {
        return 0;
    }
    return k * (d1 - 1);
}
@total fn dvf_trips(k: u64, st: u64) -> u64 {
    if k == 0 || st == 0 {
        return 0;
    }
    let b = (k - 1) / st;
    if (k - 1) % st != 0 {
        b = b + 1;
    }
    return b;
}
