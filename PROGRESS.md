# PROGRESS: retire the jit_cpu @trusted class

Branch wip/l1-jitcpu, from origin/main f4c9e63f9. 54 jit_cpu rows in
docs/trusted_classes.tsv at the start.

## Done (batch 1: JIT emitters, no call2)
- crypto/x86_jit.tl xj_b, xj_patch32: `@span(XJ_PAGE) var xj_code` (and
  xj_saved_code), so every store into the page proves XJ_PAGE bytes; both
  halt (exit 94) on no page or a position past it. The x86 encoding driver
  (crypto/drivers/x86_crypto.tl) points xj_code at an XJ_PAGE-byte buffer.
- crypto/bls12381_jit.tl bj_b: `@span(BJ_PAGE) var bj_code`, the same halt.
  bj_prot (still @trusted) takes a local copy of bj_code for mprotect, as
  xj_end does, so the declared span global is never named by mprotect.
- Code changes outside attributes (all on the page-building path, which
  runs at setup): the two-compare halt at the top of xj_b, xj_patch32 and
  bj_b, and bj_prot's local.

## Design for the call2 rows (not done yet)
A checked call2 into a verified page:
1. Page contract, one source of truth: the verified builder's call of the
   setup verifier, e.g. `jb_spans(f, SA, SB, O1, K1, O2, K2)`: the page reads
   and writes only [rdi, rdi+SA), [rsi, rsi+SB) (0: not dereferenced; rsi
   is then the trip count T), its own stack, and the K*T bytes at the
   pointer held in the word at rdi+O (slot pointers, loaded before any
   store). tl0c reads the contract from that call.
2. Registry: the call2 target is a global whose every assignment in the
   program is 0 or a call of such a builder (or the builder call itself).
3. The site: rdi/rsi arguments meet SA/SB by the region facts (rg_raw);
   each slot's word holds a pointer with the K*T span: needs word facts
   that remember the stored local (es_m* today keep intervals only), a
   precondition attribute carrying them into the wrapper (the wrapper has
   no stores), and ghost span parameters (@ghost(src, dst) erases them).
4. Setup verifier: x86dec decode of the emitted page, register forms
   (arg+const, slot+const+stride*trip, count), one loop whose counter is
   rsi - c decremented once per trip, width per operand (EVEX disp8 scaled
   at most by 64), refuse index/VSIB/rip/absolute/string forms.
5. tests/jit_stores/check.py: the same check on the emitted bytes, loads
   included.

Blocker found for chacha (and keccak, sha256, xj_copy): the callers'
obligations need the prover to relate a quotient to its dividend
(`let h = n / 1024` then a span of h * 1024 bytes inside n); today
tl0c proves neither `g16(src, n / 1024)` against @span(p, h * 1024) nor
the cp_jrest form (see ~/a23/src/t1.tl in the work notes). So the chacha
family needs, in the checker: quotient relations, symbolic word facts, a
slot precondition, plus the verifier. bls12381 and secp256k1 kernels index
slot arenas by packed indices in rsi (a second contract form).

## Next
- gates for batch 1; docs/trusted_classes.tsv and ratchets.
