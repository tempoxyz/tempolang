
p='docs/REAL_STATE.md'
s=open(p).read()
i=s.index('\n## ', s.index('# ')+1)
row='''
## xe over disk3: x3's ring loaded whole off L's reads (TL_X3_COV=1), a diagnostic A/B (2026-11-30)

*Scope: one f4-metal-small (not the scoreboard's m4-metal-large: none in stock), lone validator, bloat1gf, 150k offered, 60 s cold. A diagnostic, not a row of record; the default stays off until an m4-metal-large N=3 A/B.*

**With TL_X3_COV=1 x3's ring and seen fill on L falls from 1.17-1.32 to 0.22-0.24 us a hot transaction (-82%), its node reads from 2.88 to 0.30 a hot transaction, and block p50 from 342 to 293-300 ms; included tx/s is unchanged (52.5-52.8k: the box's intake bounds it).**
scripts/engine/xe_box.sh d3run, one bundle (pack.sh STATE_FILES=xe XE_COLD=disk3 FULL_R3=1, wip/x3-ring-cov bf0e18c1), run arguments TL_XE=3 TL_XE_SRC=1 TL_FULL_R3=1 TL_PAR=0 TL_WARM_BUILD=0 TL_XE_ACCTS=262144 TL_RPCW=8 TL_RPC_HOLD=110000 TL_POOL_PENDING=120000, arms interleaved b1 c1 b2 c2 (gate 4,642-4,648 MHz). Every chain replayed block by block by Rust 1.19.0: all_ok (265-294 blocks, ~3.2M transactions each). Fill figures are the XP lines' sums over the run's hot transactions; x3r_us is L's time installing the feeder's windows (a one-time cost per epoch).

| arm | included tx/s | hot tx | fill us (us / hot tx) | fill reads (/ hot tx) | slots installed | L's install us | block p50 / p99 |
|---|---|---|---|---|---|---|---|
| TL_X3_COV=0 b1 / b2 | 52,714 / 52,536 | 3.20M / 3.20M | 4.22 s (1.318) / 3.76 s (1.174) | 9.21M (2.88) / 9.21M (2.88) | 0 | 0 | 342 / 428-436 ms |
| **TL_X3_COV=1 c1 / c2** | 52,767 / 52,528 | 3.20M / 3.20M | **0.75 s (0.235) / 0.71 s (0.222)** | **0.99M (0.31) / 0.95M (0.30)** | 2,995,904 / 2,998,289 | 0.25 s / 0.24 s | **293-300** / 423-427 ms |

The remaining fill is the blocks before coverage holds (the feeder's 46 windows, one a block; coverage from about block 50 on, x3r_cov=1 in 239-240 XP lines) and the slots between the tables' pointer and the tip each window reads on L. A correctness run (w14chk, 30 s, TL_X3_STRICT=1 TL_X3R_CHECK=1 TL_D3H_CHECK=1) read every one of 2,289,664 installed slots back from the node at the tip: all equal (x3r_bad=0), Rust all_ok over 125 blocks. The full validator's replay of these disk3 chains stops at block 1, the known block-0 header gap above.
'''
s=s[:i]+row+s[i:]
open(p,'w').write(s)
