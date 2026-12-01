// Link-time deps of node/pc_abi.tl for the abi fuzz target (fuzz/abi.tl),
// so it builds without node/handler.tl and node/pc.tl (which pull in the
// whole node). hd_iszero / hd_iszero_n are verbatim copies of
// node/handler.tl's; np_arg a stand-in for node/pc.tl's (pc_abi.tl only
// references it from np_abi_bool, which the harness never calls).
@span(a, n) @pre(n <= 1048576) fn hd_iszero(a: u64, n: u64) -> u64 {
    if n == 32 {
        return viszero(a, 32);
    }
    if n == 28 {
        return viszero(a, 28);
    }
    if n == 24 {
        return viszero(a, 24);
    }
    if n == 20 {
        return viszero(a, 20);
    }
    if n == 64 {
        return viszero(a, 64);
    }
    if n == 16 {
        return (load64(a) | load64(a + 8)) == 0;
    }
    return hd_iszero_n(a, n);
}

@span(a, n) @pre(n <= 1048576) fn hd_iszero_n(a: u64, n: u64) -> u64 {
    let i = 0;
    while i < n && n - i >= 32 fuel 32768 {
        if !viszero(a + i, 32) {
            return 0;
        }
        i = i + 32;
    }
    while i < n && n - i >= 8 fuel 131072 {
        if load64(a + i) != 0 {
            return 0;
        }
        i = i + 8;
    }
    while i < n fuel 1048576 {
        if load8(a + i) != 0 {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

// np_arg stands in for node/pc.tl's, whose 32 bytes at inp + 4 + 32 * i
// rest on its callers' np_need checks, which nothing here states. The
// harness never calls np_abi_bool, its one caller: if it ever did, np_arg
// hands it a zero word and marks np_arg_hit, which fz_one turns into
// fz_fail 31 (np_abi_bool is @total, so np_arg itself may not halt).
var np_arg_z: [u8; 32];
var np_arg_hit: u64;

@span(return, 32) fn np_arg(inp: u64, i: u64) -> u64 {
    np_arg_hit = 1;
    return bufaddr(np_arg_z);
}
