# PROGRESS: retire the jit_cpu @trusted class

Branch wip/l1-jitcpu, from origin/main f4c9e63f9. 54 jit_cpu rows in
docs/trusted_classes.tsv at the start, 51 now.

## Done (batch 1: the JIT emitters, no call2)
- crypto/x86_jit.tl xj_b, xj_patch32: `@span(XJ_PAGE) var xj_code` (and
  xj_saved_code), so every assignment proves the page's XJ_PAGE bytes and
  each store is proven inside it. A byte past the page (or with no page)
  is dropped, never stored outside it; xj_patch32 skips a patch outside
  the page. No new halt site (halts_input must not rise).
- crypto/bls12381_jit.tl bj_b: `@span(BJ_PAGE) var bj_code`, the same
  guard. bj_prot (still @trusted) takes a local copy of bj_code for
  mprotect, as xj_end does: a declared span global may not be named by
  mprotect.
- crypto/drivers/x86_crypto.tl (a test driver) points xj_code at an
  XJ_PAGE-byte buffer, as the declared span asks.
- Code changes beyond attributes, all on the page-building path that runs
  at setup: the two-compare guard in xj_b, xj_patch32 and bj_b, and
  bj_prot's local.
- Ratchets lowered: trusted 571 -> 550, trusted_lines 4998 -> 4930,
  crypto_trusted 72 -> 69, crypto_trusted_lines 1334 -> 1316
  (docs/ARCHITECTURE.md); scorecard trusted_fns 430 -> 410,
  trusted_lines 4308 -> 4241 (docs/scorecard.txt).

## Design for the call2 rows (not built)
A checked call2 into a verified page:
1. Page contract, one source of truth: the verified builder's call of the
   setup check (jit_bound.tl), such as jb_spans(f, SA, SB, O1, K1, O2,
   K2): the page reads and writes only [rdi, rdi + SA), [rsi, rsi + SB)
   (0: not dereferenced; rsi is then the trip count T), its own stack, and
   the K * T bytes at the pointer held in the word at rdi + O (slot
   pointers, loaded before the page's first store). tl0c reads the
   contract from that call, so the checker and the setup check cannot
   disagree.
2. Registry: the call2 target is a global whose every assignment in the
   program is 0 or a call of such a builder.
3. The site: the rdi and rsi arguments meet SA and SB by the region facts
   (rg_raw); each slot's word holds a pointer with the K * T span. That
   needs word facts that remember the stored local (ensures.tl's es_m*
   keep intervals only), a precondition carrying them into the wrapper
   (the wrappers make no stores), and ghost span parameters (@ghost
   erases them, so the code stays byte-identical).
4. Setup check: x86dec decode of the emitted page with register forms
   (argument + constant, slot + constant + stride * trip, the count), one
   loop whose counter is rsi - c taken down by one per trip, an operand
   width per instruction (an EVEX disp8 scaled by at most 64), no index,
   VSIB, rip-relative, absolute or string forms; a failure is a JB_E*
   code from jb_bound, so the existing halt reports it (no new halt site).
5. tests/jit_stores/check.py: the same check on the emitted bytes, loads
   included.

Blockers found:
- The callers' obligations need the prover to relate a quotient to its
  dividend: with `let h = n / 1024`, an argument of span h * 1024 inside
  n's span is not proven today (violation 95), nor cp_jrest's
  (src + (n - r), (r / 256) * 256). The chacha, keccak, sha256 and xj_copy
  callers all have this shape.
- The probe pages (xj_probe, kj_cpuid) are built in x86_jit.tl, which
  programs link without x86dec.tl and jit_bound.tl, and kj_cpuid's target
  is a parameter (a page-typed value would be needed).
- bls12381 and secp256k1 kernels address slot arenas through packed
  indices in rsi: a second contract form (index * slot size within the
  arena), plus their rsp-based scratch.
- pcj_run's target is a parameter; rt_call2 is the generic runtime entry
  (any address), so it stays @trusted by design.

## Next
- the quotient relation in tl0c (region.tl / safety.tl), then items 1-5
  for the chacha family.
