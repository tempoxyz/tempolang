// fz smoke target: crashes on input starting "FUZZ!".
var sm_s: [u8; 8] = "FUZZ!";
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn fz_one(p: u64, n: u64) -> u64 {
    if n >= 5 {
        if load8(p) == sm_s[0] {
            if load8(p + 1) == sm_s[1] {
                if load8(p + 2) == sm_s[2] {
                    if load8(p + 3) == sm_s[3] {
                        if load8(p + 4) == sm_s[4] {
                            fz_fail(7);
                        }
                    }
                }
            }
        }
    }
    return 0;
}
