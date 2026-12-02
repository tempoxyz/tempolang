# W3 lane notes: W vs L per-tx cost (2026-12-02)
Commit 218e5ab83 (bin with TL_SYMS=1), hosted dev box (EPYC 9255, 5 vCPU, one L3), pipe_devnet lone, PER=150 (151k transfers), TL_PIPE=1 TL_D3_R3=1; pwe adds TL_D3_PW=1 TL_D3_PWE=1.
- CPU inside imp_execute (perf -g, 1999 Hz, N=2 each): L (pipe, pp_exec>pr_build) 6.86/6.59 Gcyc; W (pwe, d3b_build) 6.49/6.62 Gcyc; same 150,994 txs -> L 43.6-45.4, W 43.0-43.8 kcyc/tx.
- Flat profile N=3 (cycles, instr, cache-misses, dTLB): IPC exec fns L 1.92 W 1.99; cache-misses/tx 166 vs 162; dTLB 14.2 vs 12.4.
- W forked reader ~5.0 kcyc/tx (d3r_sfind 1.5k, d3r_afind 1.0k, v3t_rd_* 1.0k, d3r_sstore 0.4k); L direct table v3t_* (incl admission) 8.1k.
- Off-CPU inside execution (perf context-switches -c 1 -g --switch-events): W preempted 7,097x, 0.231 s (1.5 us/tx), 129 nanosleeps in d3r_cslot 0.018 s; L preempted 6,185x, 0.259 s (1.7 us/tx).
- Box (pwebox2, 437560b98): W reads/tx 16.5, store/tx 1.03, cache/tx 1.05, minflt/tx 0.032; Hand: 4.2 / 0.05 / 0.03.
- Harness: CHUNK=24000 PER=300/600 does not drain at 218e5ab83 (intake stops ~150-190k txs, pipe arm too); PER=150 drains. 2 of 9 pwe runs: 1 finalized block re-executed for receipts (PP rx=).
Optimizer record: PWE take fix (claude, reflective edits from PQX why traces) took why=7 from 85% to 0; pwe still -36%/-14% vs pipe on box; parked.

