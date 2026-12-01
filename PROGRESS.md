# PROGRESS (wip/l1-k4; drop this file before landing)

Lane 1 static_alloc sites: bnj_init, p384_jit_init, sf_init, nd_map, x4_start.

Done
- bnj_init, p384_jit_init, sf_init, x4_start warmed at startup: gone from the meter.
- nd_map: TL_PX_KRING=1 (default off) hands build children a mapping made at startup;
  the default path still maps per child, so the meter (default build) still counts nd_map.
- static_alloc: main 13, this branch 9 (ratchet line 9); the other 8 are the store lane's.
- TL_PX_KRING commit: the flag is imp_px_r0 != 0 (no new two-valued var: implicit_state
  stays at main's count) and imp_px_punch takes no arguments (no duplicate body of d3_punch).
- Precompile pages: BN254 writes 53,506 bytes (14 pages of a 256 KiB mapping), P-384
  14,297 bytes (4 pages of 64 KiB), once before any fork: kept unconditional.
- Gates on the f4c9e63f9 base: meter --check, scorecard --check (with TMPDIR outside
  the tree), val_build (6 configs), node/check0, drivers tests/safety all pass.

Next
- Rebased onto eb8187d52: core, val_full, pipe_devnet TL_XE=4 with the restart step
  (STEPS="1 2 4"), and val_build/meter/scorecard again on the rebased tip.
