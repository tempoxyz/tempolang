// spf pc_nojit.tl: src-tl/exec/pc_jit.tl's entry points without generated code, for the
// SPF core (DESIGN.md: no JIT, no mprotect, no call2). Owner: driver+assembly lane.
// Listed in src-tl/spf/build.d in place of pc_jit.tl; same contracts, same results:
//   pc_b2_rounds_fast(rounds)   blake2f rounds on pc_v / pc_m: all through pc_b2_rounds (pc_fast.tl)
//   pc_sha_blocks(src, n)       pc_h += the n 64-byte blocks at src: pc_sha_fast per block
//   pcj_build(), pjs_build()    nothing to build;  pjn_have() -> 2 (no SHA-NI path)
// pc_jit_mode is pc_jit.tl's switch (2 = no JIT); kept so code that sets it still builds.

var pc_jit_mode: u64;

fn pcj_build() -> u64 {
    pc_jit_mode = 2;
    return 0;
}

fn pjs_build() -> u64 {
    pc_jit_mode = 2;
    return 0;
}

fn pjn_have() -> u64 {
    return 2;
}

fn pc_b2_rounds_fast(rounds: u64) -> u64 {
    pc_b2_rounds(rounds);
    return 0;
}

fn pc_sha_blocks(src: u64, n: u64) -> u64 {
    let b = 0;
    while b < n fuel 1099511627776 {
        pc_sha_fast(src + 64 * b);
        b = b + 1;
    }
    return 0;
}
