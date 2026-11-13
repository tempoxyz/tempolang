// Dumps pc_jit.tl's generated code as hex, one line per function
// ("n <hex>" sha256 with the SHA extensions, "c <hex>" the cpuid probe;
// "h 1" when the CPU has them), for tests/evm/pc_jit_check.py. The blake2f
// and scalar sha256 code is crypto/x86_jit.tl's (tests/crypto/x86).
fn pjd_hex(c: u64) -> u64 {
    if c < 10 {
        return put('0' + c);
    }
    return put('a' + c - 10);
}

fn pjd_dump(code: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 65536 {
        pjd_hex(load8(code + i) >> 4);
        pjd_hex(load8(code + i) & 15);
        i = i + 1;
    }
    put('\n');
    return 0;
}

fn main() -> u64 {
    pc_init();
    pjn_build();
    put('n');
    put(' ');
    pjd_dump(pjn_code, pjn_len);
    put('c');
    put(' ');
    pjd_dump(pjc_code, pjc_len);
    put('h');
    put(' ');
    put('0' + pjn_have());
    put('\n');
    flush();
    return 0;
}
