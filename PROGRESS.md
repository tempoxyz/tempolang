# PROGRESS: retire the jit_cpu @trusted class

Branch wip/l1-jitcpu, from origin/main f4c9e63f9.

## Plan
1. Checked call2 into a verified page (chacha family first: ct_cc_jcall,
   ct_py_jcall, ct_cc16_jcall, ct_pz_jcall).
2. keccak, sha256_blocks, x86_jit helpers, secp256k1, bls12381_jit, pc_jit.
3. Rows that stay, with reasons.

## Done
- (nothing yet)

## Next
- read safety.tl call2 handling, jit_bound_cp.tl, chacha wrappers.

