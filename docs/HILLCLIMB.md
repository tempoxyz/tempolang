
## Perf: commit

Lane: the parallel replay's committer (PERF.md backlog #3, #6, #7, #8),
on main 6977d0c (56fd043), not hillclimb/all (no generated footprints
needed). Box pyramid-prd-hccommit-9479 (m4-metal-large, EPYC 9254, 48
CPUs, cpufreq governor schedutil, not performance: main runs ~13,100
Mgas/s here against ~20,000 on the performance-governor boxes of PERF.md's
Nov 27-28 rows, so compare same-box arms only). ab.sh MODES=replay, synth
200 x 16,000 (3,216,000 transactions, 170.7 Ggas), 16 cores, TL_PARX=15;
200/200 blocks matched state root, receipts root, bloom and gas in every
run below.

Where a replay goes on main (TL_CRIT=1, one run, 13,094 Mgas/s, wall
13,033 ms): the critical path is worker.wexec 10,938 ms + worker.wapply
1,071 + committer.exec 482 + receipts 208. The 12 workers work 12.6-12.8 s
each (wexec ~11.5 s, wapply ~1.27 s, sleep 0.2-0.4 s); the committer works
12.8 s (exec 10.5 s, ship 0.77, dispatch 0.86) and spins only 450 ms;
parx_late 0, parx_inv 2,778 (0.09%), parx_oskip 43.4M, parx_ochk 13.6M.
So on main the serial committer is no longer the wall alone: the workers
bound the replay and the committer is within 2% of it. The three root CPUs
carry the verifier (11.4 s), two helpers (8.5 s each, each also spinning
2.2 s) and the receipts verifier (11.6 s). The committer's samples (perf
-C 0, prof.sh): exec_par_commit1 18.0% self (73% incl), st_hint_slot 7.5,
ta_ship 6.1, imp_px_exec 5.3, px_oother 4.6, exec_par_onote 4.0, st_ps
3.5, px_oread 3.3, px_whk 3.0. A persistent sharded committer (#6) or
version-stamped checks (#7) would cut committer.exec, which is 482 ms of
the 13 s path: by itself under 4%, until worker execution shrinks.

Measured (N=4 interleaved, scratch commit 50e7509, flags default off;
not landed):

| Change | A/B | Result | Verdict |
|---|---|---|---|
| Root processes on the cores right after the committer's (its L3, beside the rings it writes) instead of the last cores (TL_PARX_RNEAR=1, pax_place) | 50e7509 twice, ENV_B | 12,988 +-52 -> 12,992 +-11 Mgas/s (+0.03%, CI [-70, 78]) | noise |
| The committer's record wait spins without sched_yield on its own core (TL_PARX_SPIN=1, imp_px_exec) | 50e7509 twice, ENV_B | 13,022 +-37 -> 13,050 +-18 (+0.21%, CI [-25, 80]) | noise |
| Both flags against main | 6977d0c vs 50e7509 + both | 13,135 +-30 -> 13,001 +-28 (-1.02%, CI [-225, -42]) | loss: the binary with the flags off runs ~1% under main's (12,988-13,022 against 13,135-13,142 in the same hour), code placement; not landed |
| Transparent huge pages box-wide (enabled=always against madvise; main's binary, 3 pairs) | sysfs | madvise 13,148 / 13,124 / 13,154, always 13,161 / 13,163 / 13,100 | noise: the node madvises its big maps already |
| Two root processes, 13 workers (TL_PARX_D=2; main's binary twice, ENV_B, after the pipe lane's run at 17:03) | 6977d0c twice | 13,165 +-33 -> 10,008 +-70 Mgas/s (-23.98%, CI [-3,317, -2,996]) | loss: the root work does not fit on two CPUs; the three root CPUs are as tight as the workers |

Next: give the workers less to do, not the committer: worker wexec is
the path (sender recovery in phase 1, first slot reads in hd_ent, the
log apply's ~1.27 s each, 12 copies of the same log); the helpers' 2.2 s
spins on the oversubscribed root CPUs; then re-measure #6/#7 once the
committer is the wall again. Rerun on a performance-governor box before
trusting absolute numbers.
