// spf pc_nojit.tl: src-tl/exec/pc_jit.tl's entry points without generated code, for the
// SPF core (docs/ARCHITECTURE.md, Zone SPF: no JIT, no mprotect, no call2). Owner: driver+assembly lane.
// Listed in src-tl/spf/build.d in place of pc_jit.tl (and crypto/x86_jit.tl is left out);
// same contracts, same results:
//   pc_jit_mode = 2             pc_jit.tl's "no generated code" switch: precompile.tl's 0x02
//                               then hashes through crypto/sha256.tl (sha256_to)
//   pc_jit_init()               exec_init's one-time setup: crypto/blake2f.tl's tables and
//                               crypto/bn254_precompile.tl's scratch, b2f_jit = 0 (blake2f
//                               runs every round in tl0)
//   pc_sha_blocks(src, n)       pc_h += the n 64-byte blocks at src, on crypto/sha256.tl's
//                               block function (unused while pc_jit_mode is 2)

var pc_jit_mode: u64;
var pcn_ready: u64;

@total fn pc_jit_init() -> u64 {
    if pcn_ready != 0 {
        return 0;
    }
    pcn_ready = 1;
    pc_jit_mode = 2;
    b2f_init();
    bnp_setup();
    b2f_jit = 0;
    return 0;
}

fn pc_sha_blocks(src: u64, n: u64) -> u64 {
    if s2_ready == 0 {
        sha256_consts();
    }
    let b = 0;
    while b < n fuel 1099511627776 {
        let k = 0;
        while k < 8 fuel 8 {
            s2h[k] = pc_h[k];
            k = k + 1;
        }
        k = 0;
        while k < 64 fuel 64 {
            s2blk[k] = load8(src + 64 * b + k);
            k = k + 1;
        }
        ct_sha256_block();
        k = 0;
        while k < 8 fuel 8 {
            pc_h[k] = s2h[k];
            k = k + 1;
        }
        b = b + 1;
    }
    return 0;
}
@legacy;
