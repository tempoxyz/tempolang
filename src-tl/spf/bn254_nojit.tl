// SPF core: src-tl/crypto/bn254_jit.tl's names without generated code
// (docs/ARCHITECTURE.md, Zone SPF: no mmap, no mprotect, no call2). Listed in
// src-tl/spf/build.d in place of bn254_jit.tl: bnj_ready answers 0, so
// crypto/bn254_precompile.tl runs crypto/bn254.tl, as bn254_jit.tl does on a
// CPU without BMI2 / ADX.

var bnj_off: u64;

fn bnj_init() -> u64 {
    return 0;
}

fn bnj_ready() -> u64 {
    return 0;
}

fn bnj_add_precompile(inp: u64, n: u64, out: u64) -> u64 {
    return 0;
}

fn bnj_mul_precompile(inp: u64, n: u64, out: u64) -> u64 {
    return 0;
}

fn bnj_pairing_precompile(inp: u64, n: u64, out: u64) -> u64 {
    return 0;
}
@legacy;
