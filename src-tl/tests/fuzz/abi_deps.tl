// Link-time deps of node/pc_abi.tl for the abi fuzz target (fuzz/abi.tl),
// so it builds without node/handler.tl and node/pc.tl (which pull in the
// whole node). hd_iszero / hd_iszero_n are verbatim copies of
// node/handler.tl's; np_arg of node/pc.tl's (pc_abi.tl only references it
// from np_abi_bool, which the harness never calls).
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") @span(a, n) @pre(n <= 1048576) fn hd_iszero(a: u64, n: u64) -> u64 {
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

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") @span(a, n) @pre(n <= 1048576) fn hd_iszero_n(a: u64, n: u64) -> u64 {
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

@trusted("address of ABI word i of the call input (copy of node/pc.tl's)") @span(return, 32) fn np_arg(inp: u64, i: u64) -> u64 {
    return inp + 4 + 32 * i;
}
