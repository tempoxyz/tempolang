# lane r1_aot (Bet R1: AOT/JIT hot contracts) — DROPPED by lead (bet moved to master-thread lane)
branch: perf/r1-aot (wt ~/pyramid-workspace/wt/r1_aot), wip commit on origin/main eb3857d
works: TL_PROF=1 per-code-hash / per-precompile profiler (evm.tl ev_pf_*: exclusive rdtsc cycles, exclusive gas, calls;
  rdtsc via a 10-byte mmap'd stub; import.tl imp_pf_dump prints top 40 + totals at imp_px_summary).
  Builds (follower + import-rpc); import-rpc on ~/lanes/si/rec/recent.txt (2000 blocks): all matched, gas_ok, receipts_ok 2000 with TL_PROF=1.
gap: import-rpc never calls imp_px_summary so no dump printed there; follower (node_follow summary) does call it -> run on box.
key finding: TIP-20 is a native precompile (node/pc_tip20.tl), not bytecode -> contract JIT covers ~0 gas on TIP-20-heavy ranges.
  Prior rp_aot: interpretation+frame overhead <=17% of execution (~5-13% of wall) -> AOT ceiling ~1.1-1.2k Mgas/s; 5,000 not reachable via R1.
next: box run follower with TL_PROF=1 on 100k range (si-1.md fixture) to get gas/cycle share per code hash; only then JIT top codes.
