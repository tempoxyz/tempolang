# E11 bounded memory: progress (wip/l1-e11)

Milestone E11: no unbounded growth on input paths (peer, RPC, block).
Branch rebased onto main f4c9e63f9. Measured with seed/tlc on this tip
(tlc mem0 v and check0 over the five node builds as scripts/mem-meter.sh
captures them; per-root budgets by putting @mem_budget(0) on every input
root, as below).

## Done

- mem_escapes 6 -> 2 (ratchet).
- consensus/epoch.tl ep_save/ep_load: fixed path buffers (4,104 arena bytes per epoch transition before).
- node/handler_par_tail.tl exec_par_oclear: first-use block (6 MiB per TL_PARX window before).
- net/conn.tl nc_room: the record buffer is NS_RMAX + 64 bytes, taken once (regrew per largest record before).
- node/rpc_workers.tl rwp_fresh: RWP_LIVE mapped once (per input line / per front-worker start before).
- worker child blocks end in exit (ys_fork, rcw_fork, np_nq_start, bs_wstart, spv_fork): mem_tree_causes 59 -> 45.
- node/val_harness.tl vh_go and node/fpx.tl fpx_start child blocks end in exit: mem_tree_causes 45 -> 42.
- halts_input (ratchet 4756): the child-block exits are halt sites, so vh_serve, propose.tl rcw_worker and fpx_worker return to their block's exit instead of exiting themselves (same raw exit, same codes): 4761 -> 4756 at the tip (main 4755; +1 is sv_ctake's halt before sv_init).
- node/state_store.tl (the follower's stub state): a block's codes in one SV_CODEB region emptied per block (sv_ctake), not the never-freeing arena: the follower build's input roots go from "every root unbounded per call" to none.

## How the audit was taken

1. Roots: every function main reaches whose name is an input handler's
   (peer: np_ nc_ dp_ rx_ p2p_ sx_on_ dk_on_ vd_on_ vt_on vt_apply cw_on
   sx_recv sx_msg vg_on; RPC: rpc_ rh_ rw_ rws_ rwp_ fw_ rfr_ rfw_ vr_
   pl_admit pl_put mp_add xin_; block: imp_ exec_ na_exec do_block
   vd_block yf_import pf_ sb_parse rv_), less _init/_start/_setup/_open/
   _once/_bufs/_map/_listen/_spawn/_fork.
2. @mem_budget(0) on every root, tlc mem0: 212/213 name the roots whose
   one call allocates. With this tip only five roots have a nonzero
   per-call form ("mem f"), all process or first-use starts:
   fw_child (DFLVX, the front worker's own buffers), imp_px_own (DVX,
   pr_fx_child's TL_PAR mapping), np_qmap (DVX, under np_sh == 0),
   xin_role_f and xin_achild (X, xe's front and admission workers).
   Before the stub-state change every RPC and block root of the follower
   build (L) was unbounded per call.
3. Every "mem s" site of a function those roots reach, classed by mem0's
   d (0 per call, 1 once: @once, first-use block or function, transient
   mapping; 2 a child block's own) and, for d 0, by whether any root's
   per-call form holds it.

Classes: startup (once) = d 1; startup (child process) = d 2 or a child
process's entry; startup (callers once) = d 0 in its function but no
input root's per-call form holds it (every path from a root reaches it
through a once region); primitive = an allocation wrapper with a
parameter size (classed at its callers). grows = in some input root's
per-call form: none left. Builds: L follower, F follower full state, V
validator, X validator xe, D validator disk3.

## Input-filled reservations (capped + refusing)

| buffer | where | cap | past the cap |
|---|---|---|---|
| peer record buffer | net/conn.tl nc_room | NS_RMAX + 64, once | nc_send (n > CP_NMAX) and nc_recv (n16 > NS_RMAX) refuse the record |
| epoch file paths | consensus/epoch.tl ep_save/ep_load | 4,096-byte fixed buffers | a longer path is refused |
| stub state codes | node/state_store.tl sv_ctake | SV_CODEB (16 GiB) a block, MAP_NORESERVE | refused: cap_hit(CapKind.Codes), the block ImpErr.UnavCap |
| stub state accounts, slots, journal | node/state_store.tl | SV_MAXA, SV_MAXS, SV_MAXJ | halt SV_HALT / cap_hit (block ImpErr.UnavCap) |
| full state accounts, slots, codes, code bytes | store/state.tl | @mem_input accounts, slots, codes, code_bytes | refused (state.tl:1518) |
| mempool records | node/mempool.tl mp_add | MP_MAXTX a record, size classes reserved at startup (#930) | not admitted (returns 0) |
| RPC pool | node/rpc_pool.tl pl_put | PL_N slots, PL_MAXIN bytes (pl_validate refuses more first) | refused before pl_put |
| RPC store ring | node/rpc_store.tl rs_alloc | rs_cap (@mem_input rpc_ring), @mem_fill on rs_mem | rs_alloc keeps every record below rs_cap (the @mem_fill claim mem0 checks) |
| disk3 entry slabs | store/v3_rt.tl v3t_anew/v3t_snew | v3t_amaxn / v3t_smaxn (@mem_input) | halt (95) |
| r3 node pool | store/r3.tl r3_pw | r3_top (@mem_input r3_units) | allocator refuses |
| voter / outcome keeps | node/val_glue.tl vg_bd_keep, consensus/outcome.tl oc_keep | startup reservations (#946) | as before |

## mem tree why: the 42 causes and what each needs

| cause | builds | what it needs |
|---|---|---|
| imp_px_start leaves (node/import.tl, its child block: imp_px_spawn, which runs imp_px_child) | L F V X D (5) | trivial: exit(0) after imp_px_spawn in the child block, as ys_fork's; node/import.tl is outside this branch's files |
| imp_px_spawn count (per-block TL_PAR worker tree, clone CLONE_PARENT) | L F V X D (5) | mem0 to count children live at once (each block's workers are reaped before the next fork: imp_px_stop / wait4), not forks over a run |
| vpx_start count (persistent verifier workers, restarted after vpx_stop / cool-down) | V X D (3) | the same reaping rule, or a restart count bound mem0 reads |
| fpx_start count (follower's persistent workers, restarted after fpx_stop) | L F (2) | same as vpx_start |
| st_par_hash count, st_compact_par count (store/state.tl: hashing and rebuild workers forked by st_compact, which state_root runs whenever the trie pool is three quarters full, each run's workers waited for) | F V X (6) | a fork-join rule: a function whose forks are all waited for before it returns holds them only during the call |
| pax_start x3, pax_tree, pax_spawn count (exec/par_ahead.tl TL_PARX workers per window) | L F (10) | the reaping rule |
| yf_import fork x2 (drivers/node_follow.tl pipe_fork: the verifier child continues the import loop by design) | L F (4) | the pipeline verifier as a child block of its own that ends in an exit (a restructure of the follower's pipe mode) |
| r3_respawn count (store/r3.tl: workers respawned after a flush failure) | V D (2) | the reaping rule; store/* is outside this branch's files |
| v2r_start, v2wd_syncer_start, v2m_fork, r3_fork_workers count (store/*) | D (4) | the reaping rule (respawned when the last one exited); store/* outside this branch's files |
| d3xw_after count (node/state_disk3_stx.tl, per-block workers) | D (1) | the reaping rule |

Closed so far: 59 -> 45 (14, earlier) and 45 -> 42 (vh_go: the validators'
node_start "fork", 3; fpx_start's two "leaves" became "count").

## Next

- imp_px_start's exit in node/import.tl (-5) when that file is free.
- A reaping (fork-join) rule in tl0c/mem.tl: the remaining 33 "count" causes.

## Audit: allocation sites reachable from input roots

281 functions with allocation sites; by class: startup (once) 188, startup (callers once) 67, primitive (at its callers) 17, startup (once / child) 3, startup (child process: front worker) 1, startup (child process: pr_fx_child) 1, startup (once: caller np_sh == 0) 1, startup (child process: xe front worker, fw_child) 1, startup (child process: xe admission) 1, startup (child process) 1.

| function | sites | kind | bytes a call (max) | builds | class | reached from (a root) |
|---|---|---|---|---|---|---|
| rt_mmap | rt.tl:191 | map | param | DFLVX | primitive (at its callers) | do_block |
| rt_alloc | rt.tl:196 | arena | 1G | DFLVX | startup (callers once) | yf_import |
| nd_alloc | node/hex.tl:153 | arena | 128M | DFLVX | startup (callers once) | rpc_fbuf |
| nd_mmap | node/hex.tl:157 | map | param | DFLVX | primitive (at its callers) | imp_env |
| nd_map | node/hex.tl:177 | map | param | DFLVX | primitive (at its callers) | fw_child |
| nd_mmap_shared | node/hex.tl:213 | map | param | DFLVX | startup (callers once) | fw_child |
| nd_mmap_sparse | node/hex.tl:191 | map | param | DFLVX | startup (callers once) | fw_child |
| nd_mmap_4k | node/hex.tl:202,205 | map | param | DFLVX | startup (callers once) | rpc_acct_known |
| nd_shm | node/hex.tl:393 | map | param | FL | startup (callers once) | yf_import |
| jm_env_read | crypto/jit_map.tl:78 | map | 1M | DFLVX | startup (once) | rwp_fresh |
| xj_begin | crypto/x86_jit.tl:280 | map | 68K | DFLVX | startup (callers once) | rwp_fresh |
| xj_copy_build | crypto/x86_jit.tl:308 | map | 68K | DFLVX | startup (callers once) | rwp_fresh |
| xj_blake2b_build | crypto/x86_jit.tl:392 | map | 68K | DFLVX | startup (callers once) | rwp_fresh |
| xj_sha256_build | crypto/x86_jit.tl:478 | map | 68K | DFLVX | startup (callers once) | rwp_fresh |
| xjn_probe_build | crypto/x86_jit.tl:693 | map | 68K | DFLVX | startup (callers once) | rwp_fresh |
| xjk_xgetbv_build | crypto/x86_jit.tl:1317 | map | 68K | DFLVX | startup (callers once) | rwp_fresh |
| xj_probe | crypto/x86_jit.tl:722,725,727 | arena/map | 68K | DFLVX | startup (callers once) | rwp_fresh |
| xjn_have | crypto/x86_jit.tl:736,745,748,749 | map | 68K | DFLVX | startup (once) | rwp_fresh |
| xjn_st_fill | crypto/x86_jit.tl:781 | arena | 519 | DFLVX | startup (callers once) | rwp_fresh |
| xjn_sha256_build | crypto/x86_jit.tl:804,805 | arena/map | 68K | DFLVX | startup (callers once) | rwp_fresh |
| xj_keccak_build | crypto/x86_jit.tl:872 | map | 68K | DFLVX | startup (callers once) | rwp_fresh |
| xjk_have | crypto/x86_jit.tl:1332,1338,1341,1345,1351 | map | 68K | DFLVX | startup (callers once) | rwp_fresh |
| xjk_build | crypto/x86_jit.tl:1591 | map | 68K | DFLVX | startup (callers once) | rwp_fresh |
| xjk8_build | crypto/x86_jit.tl:1683 | map | 68K | DFLVX | startup (callers once) | rwp_fresh |
| jb_new | crypto/jit_bound.tl:103 | map | 25.7K | DFLVX | startup (callers once) | rwp_fresh |
| jb_check | crypto/jit_bound.tl:686 | map | 25.7K | DFLVX | startup (callers once) | rwp_fresh |
| jb_build_plain | crypto/jit_bound.tl:804,805 | map | 68K | DFLVX | startup (callers once) | rwp_fresh |
| kj_build | crypto/keccak_jit.tl:93 | map | 93.7K | DFLVX | startup (callers once) | rwp_fresh |
| kj_have | crypto/keccak_jit.tl:98 | map | 272K | DFLVX | startup (callers once) | rwp_fresh |
| jb_build_avx | crypto/jit_bound.tl:810,811 | map | 68K | DFLVX | startup (callers once) | rwp_fresh |
| kj_build_avx | crypto/keccak_jit.tl:103 | map | 93.7K | DFLVX | startup (callers once) | rwp_fresh |
| jb_build8 | crypto/jit_bound.tl:816,817 | map | 68K | DFLVX | startup (callers once) | rwp_fresh |
| kj_build8 | crypto/keccak_jit.tl:108 | map | 93.7K | DFLVX | startup (callers once) | rwp_fresh |
| keccak_use_jit | crypto/keccak_jit.tl:120,123,127,129 | map | 272K | DFLVX | startup (callers once) | rwp_fresh |
| sha256_use_shani | crypto/sha256_shani.tl:27 | arena/map | 68K | DFLVX | startup (callers once) | rwp_fresh |
| sha256_use_x86 | crypto/sha256_shani.tl:38,41 | arena/map | 68K | DFLVX | startup (callers once) | rwp_fresh |
| sha256_use_jit | crypto/sha256_shani.tl:52,55 | arena/map | 68K | DFLVX | startup (callers once) | rwp_fresh |
| jb_build_cp | crypto/jit_bound.tl:824,825 | map | 68K | DFLVX | startup (callers once) | rwp_fresh |
| hj_check_s2 | crypto/hash_jit.tl:44 | map | 25.7K | DFLVX | startup (callers once) | rwp_fresh |
| hash_use_jit | crypto/hash_jit.tl:22,24,25,27 | arena/map | 366K | DFLVX | startup (callers once) | rwp_fresh |
| mem_alloc8 | lib/mem.tl:37 | arena | param | DFLVX | primitive (at its callers) | do_block |
| enc_init | node/rlp.tl:58 | arena | 32M | DFLVX | startup (once) | imp_genesis_state_root |
| sh_init | node/sighash.tl:28,29,30 | arena | 135 | DFLVX | startup (once) | imp_execute1 |
| if_bh_init | node/iface.tl:158 | arena | 8.01K | DFLVX | startup (once) | imp_execute1 |
| hd_init | node/handler.tl:75,76,77,78,80,81,82,83,84,85,86,87,88,89,90,91,92,93,94,95,96 | arena/map | 256M | DFLVX | startup (once) | np_fee_warm |
| sv_init | node/state_store.tl:99,100,101,102,103,104,105,106,107,108 | arena/map | 32G | L | startup (once) | rpc_acct_known |
| wt_init | node/witness.tl:79,80,81,83,84 | arena | 1G | L | startup (once) | pf_strie |
| ws_init | node/state_store.tl:879,880,881,882,883,884,885,886,887,888,889,891 | arena | 263 | L | startup (once) | yf_import |
| tp_cc_alloc | exec/tempo.tl:216 | arena | 2M | DFLVX | startup (once) | np_sv_delegate |
| ev_pac_init | exec/evm.tl:1083,1084,1085 | arena | 128M | DFLVX | startup (once) | np_credit_read |
| tp_chh_alloc | exec/tempo.tl:222 | arena | 2M | DFLVX | startup (once) | imp_exec_system_tx |
| tr_mmap | exec/trace.tl:144 | map | param | DFLVX | startup (callers once) | np_emit |
| lg_init | exec/logs.tl:55,56,57 | map | 1G | DFLVX | startup (once) | np_emit |
| tr_map | exec/trace.tl:162,163,164,165,166 | map | 256M | DFLVX | startup (once) | rpc_trace_dispatch |
| p384j_cpuid7_ebx | node/pc_p384_jit.tl:1082 | map | 68K | DFLVX | startup (callers once) | np_zv_host |
| p384_jit_init | node/pc_p384_jit.tl:1107,1112 | map | 68K | DFLVX | startup (once) | np_zv_host |
| hd_aa_init | node/handler.tl:1947,1948,1955,1956,1965,1966,1967 | arena/map | 16M | DFLVX | startup (once) | np_dispatch |
| ws_root | node/state_store.tl:1333 | arena | 8M | L | startup (once) | yf_import |
| sx_rs_init | exec/state.tl:293,294 | arena | 8M | DFLVX | startup (once) | imp_exec_system_tx |
| bnj_init | crypto/bn254_jit.tl:1845 | map | 260K | DFLVX | startup (once) | na_exec_tx |
| kj_have_adx | crypto/secp256k1_jit.tl:1644,1645 | arena/map | 68K | DFLVX | startup (callers once) | rwp_fresh |
| kv_have | crypto/secp256k1_jit.tl:2867,2870,2871 | arena/map | 272K | DFLVX | startup (callers once) | rwp_fresh |
| kv_env_off | crypto/secp256k1_jit.tl:2895 | map | 260K | DFLVX | startup (callers once) | rwp_fresh |
| kv_build | crypto/secp256k1_jit.tl:2999,3003,3007,3051 | arena/map | 272K | DFLVX | startup (callers once) | rwp_fresh |
| secp256k1_use_jit | crypto/secp256k1_jit.tl:3135,3136,3205 | arena/map | 328K | DFLVX | startup (callers once) | rwp_fresh |
| bj_init | crypto/bls12381_jit.tl:2172 | map | 260K | DFLVX | startup (once) | imp_execute1 |
| pcj_setup | exec/pc_jit.tl:66 | arena | 519 | DFLVX | startup (callers once) | rwp_fresh |
| pcj_build | exec/pc_jit.tl:77,78,80,82,84,86,87 | arena/map | 553K | DFLVX | startup (callers once) | rwp_fresh |
| pc_jit_init | exec/pc_jit.tl:22,28 | arena/map | 1.19M | DFLVX | startup (callers once) | rwp_fresh |
| ap_env_read | exec/aot_prof.tl:221 | map | 1M | DFLVX | startup (callers once) | na_exec_tx |
| ap_init | exec/aot_prof.tl:34 | map | 1M | DFLVX | startup (once) | na_exec_tx |
| tr_steps_map | exec/trace.tl:679,680 | map | 336M | DFLVX | startup (once) | rpc_trace_dispatch |
| al_init | exec/alist.tl:54,55,56,57,58,59,60 | arena | 2M | DFLVX | startup (once) | rpc_create_access_list |
| tr_init | exec/trace.tl:153 | map | 8K | FL | startup (once) | rpc_trace_dispatch |
| tz_map | exec/tx.tl:58,59,60,61,62,63,64 | arena | 16M | DFLVX | startup (once) | exec_par_run |
| hd_fp_init | node/handler.tl:1324,1325,1326 | arena | 647 | DFLVX | startup (once) | exec_tx |
| hd_kc_init | node/handler_key.tl:106 | arena | 39 | DFLVX | startup (once) | exec_tx |
| hd_rww | node/handler.tl:3409 | arena | 519 | DFLVX | startup (once) | exec_tx |
| tp_wbb_alloc | exec/tempo.tl:232 | arena | 2M | DFLVX | startup (once) | exec_par_run |
| tp_pw_alloc | exec/tempo.tl:1026 | arena | 256K | DFLVX | startup (once) | exec_tx |
| px_ef_alloc | exec/tempo.tl:1326 | arena | 4M | DFLVX | startup (once) | exec_par_run |
| px_dt_alloc | exec/tempo.tl:1333,1334,1335 | arena | 1.44K | DFLVX | startup (once) | exec_par_run |
| px_ws_alloc | exec/tempo.tl:2103,2104 | arena | 1M | DFLVX | startup (once) | exec_par_begin |
| tp_wb_alloc | exec/tempo.tl:2563,2564,2565 | arena | 4M | DFLVX | startup (once) | na_exec_tx |
| tp_bat_alloc | exec/tempo.tl:3138,3139,3140,3141,3142 | arena | 16M | DFLVX | startup (once) | imp_execute1 |
| fk_init | exec/forks.tl:30,31,32,33,34,35,36 | arena | 32K | DFLVX | startup (once) | exec_block_begin |
| fk_alloc8 | exec/forks.tl:76 | arena | param | DFLVX | primitive (at its callers) | exec_block_begin |
| fk_rt_alloc | exec/forks.tl:200,201 | arena | 213K | DFLVX | startup (once) | exec_block_begin |
| hd_blc | node/handler_ft.tl:1767 | map | 2.5M | DFLVX | startup (once) | exec_tx |
| hd_ka_init | node/handler.tl:3555,3556,3557,3558,3559 | arena | 1.26K | DFLVX | startup (once) | exec_tx |
| hd_rk_init | node/handler.tl:3161 | arena | 263 | DFLVX | startup (once) | exec_tx |
| hd_rpc_mw_once | node/handler.tl:1784 | arena | 39 | DFLVX | startup (once) | exec_tx |
| hd_ftfb | node/handler_ft.tl:800 | arena | 263 | DFLVX | startup (once) | exec_tx |
| hd_ftc_named | node/handler_ft.tl:792 | arena | 39 | DFLVX | startup (once) | exec_tx |
| hd_ftcb | node/handler_ft.tl:124 | arena | 135 | DFLVX | startup (once) | exec_tx |
| hd_ftkr | node/handler_ft.tl:391 | map | 8M | DFLVX | startup (once) | imp_execute1 |
| hd_ftb | node/handler_ft.tl:25 | arena | 263 | DFLVX | startup (once) | exec_tx |
| hd_ftka | node/handler_ft.tl:407 | arena | 8.01K | DFLVX | startup (once) | imp_execute1 |
| hd_ftkq | node/handler_ft.tl:415 | arena | 2.01K | DFLVX | startup (once) | exec_tx |
| hd_ftkp | node/handler_ft.tl:399 | map | 132K | DFLVX | startup (once) | imp_execute1 |
| hd_sw | node/handler.tl:3856 | arena | 391 | DFLVX | startup (once) | exec_tx |
| hd_au_init | node/handler.tl:2079 | arena | 199 | DFLVX | startup (once) | exec_tx |
| hd_fttb | node/handler_ft.tl:1153 | arena | 519 | DFLVX | startup (once) | exec_tx |
| hd_hx_init | node/handler.tl:2221 | arena | 39 | DFLVX | startup (once) | imp_execute1 |
| px_fd_alloc | node/handler_par_tail.tl:112 | arena | 1.51K | DFLVX | startup (once) | exec_par_begin |
| px_pn_alloc | node/handler_par_tail.tl:119 | arena | 1M | DFLVX | startup (once) | exec_par_begin |
| px_tf_alloc | node/handler_par_tail.tl:126 | arena | 128K | DFLVX | startup (once) | exec_par_begin |
| px_t_alloc | node/handler_par_tail.tl:133 | arena | 1.63K | DFLVX | startup (once) | exec_par_trust |
| px_bw_alloc | node/handler_par_tail.tl:273,274 | arena | 40M | DFLVX | startup (once) | exec_par_begin |
| exec_par_oclear | node/handler_par_tail.tl:1761,1762 | arena | 4M | FL | startup (once) | exec_par_oclear |
| cw_init | consensus/codec.tl:66 | arena | 71 | DFLVX | startup (once) | do_block |
| imp_env | node/import.tl:4613 | map | 1M | DFLVX | startup (once) | imp_env |
| imp_bm_once | node/import.tl:882 | map | 10M | DFLVX | startup (once) | imp_bloom_add |
| imp_nologs_once | node/import.tl:1008 | arena | 15 | DFLVX | startup (once) | imp_receipt_put |
| imp_rq_start | node/import.tl:1197 | map | 256M | FL | startup (once) | yf_import |
| imp_kept_map | node/import.tl:1272 | map | 2M | DFLVX | startup (once) | imp_kept_m |
| imp_kept_logs_map | node/import.tl:1278 | map | 64M | DFLVX | startup (once) | imp_kept_logs_m |
| trs_init | node/rpc_trace_state.tl:123,124,125,126,127,128,137,138,139,140 | arena/map | param | FL | startup (once) | imp_st_begin |
| pxs_wb_map | node/import.tl:4503 | map | 4.06K | DFLVX | startup (once) | imp_pxs_why |
| imp_pxs_oc | node/import.tl:3521 | map | 1M | FL | startup (once) | imp_pxs_oc |
| imp_px_sched | node/import.tl:4175,4176 | map | 128M | FL | startup (once) | imp_px_sched |
| imp_g_alloc | node/import.tl:7037,7038,7039,7040,7041,7042,7043 | arena | 120M | FL | startup (once) | imp_g_alloc |
| pax_init | exec/par_ahead.tl:623,624,625,688,689,690,701,709 | arena/map | 64.1G | FL | startup (once) | yf_import |
| fpx_init | node/fpx.tl:105,106,107,108,109 | arena/map | 512M | FL | startup (once) | do_block |
| rj_buf_once | node/rpc_json.tl:21 | map | 160M | DFLVX | startup (once) | rpc_handle |
| lzw_map | node/rpc_logz.tl:1265,1270 | map | param | FL | startup (callers once) | rpc_line |
| lzw_start | node/rpc_logz.tl:1278 | map | 8K | FL | startup (callers once) | rpc_line |
| rpc_err_init | node/rpc.tl:965,966 | arena/map | 16M | FL | startup (once) | rpc_line |
| rpc_init | node/rpc.tl:178,183,184,186,194,195,218,223,225,226,227,228,229,230,231,234 | arena/map | param | FL | startup (once) | rpc_line |
| rpc_fbuf | node/rpc.tl:1786,1787 | arena | 2.01K | DFLVX | startup (once) | rpc_fbuf |
| pl_envsave_buf | node/rpc_pool.tl:378 | arena | 207 | DFLVX | startup (once) | pl_admit |
| flt_init | node/rpc_filter.tl:89,90,91,92 | map | 16M | DFLVX | startup (once) | rpc_pending_add |
| pl_tmp_buf | node/rpc_pool.tl:2933 | map | 160M | DFLVX | startup (once) | rpc_pending_tx_json |
| pla_ring_once | node/rpc_pool.tl:3059,3060,3061 | map | 32M | DFLVX | startup (once) | pl_admit |
| rjc_init | node/rpc_cache.tl:63,65,66,67,68,69,70 | map | 256M | DFLVX | startup (once) | rwp_fresh |
| pf_buf_init | node/rpc_proof.tl:73 | arena | 263 | DFLVX | startup (once) | pf_answer |
| ro_init | node/rpc_override.tl:90,91,92 | map | 32M | DFLVX | startup (once) | rpc_one |
| rc_init | node/rpc_call.tl:145,146,147,148,149,150,151,152,153,154,155,156,157,158,159,160,161,162,163,164,165,166 | arena/map | 17M | DFLVX | startup (once) | rpc_tcall_dispatch |
| trp_init | node/rpc_trace.tl:128 | arena | 8.01K | FL | startup (once) | rpc_trace_dispatch |
| pl_maps | node/rpc_pool.tl:275,276,277,278,279,280,281,282,283,284,285,286 | arena/map | 128G | DFLVX | startup (once) | rfr_dispatch |
| pl_ix_map | node/rpc_pool.tl:1397,1398,1399 | map | 8M | DFLVX | startup (once) | rfr_dispatch |
| ra_bufs | node/rpc_access.tl:209,210 | map | 516K | DFLVX | startup (once) | rpc_create_access_list |
| pl_exec_bufs | node/rpc_pool.tl:820,821 | arena | 39 | DFLVX | startup (once) | pl_admit |
| rw_init | node/rpc_ws.tl:150,152,154,155,156,157 | arena/map | 160M | DFLVX | startup (once) | rws_try_upgrade |
| rg_cache_buf | node/rpc_gas.tl:57 | map | 3M | DFLVX | startup (once) | rpc_gas_dispatch |
| rpt_init | node/rpc_trace_parity.tl:134,135 | arena | 5.01K | FL | startup (once) | rpc_tcall_dispatch |
| rq_buf_map | node/rpc_leaf.tl:70 | map | 16M | DFLVX | startup (once) | rpc_params |
| rjm_map | node/rpc_memo.tl:94,95,96 | map | 2.05G | DFLVX | startup (once) | rwp_fresh |
| pl_pfb_map | node/rpc_pool.tl:2658 | map | 1M | DFLVX | startup (once) | rpc_handle |
| fw_child | node/rpc_fw.tl:1736,1738,1740,1742,1759,1763 | map | 15.1G | DFLVX | startup (child process: front worker) | fw_child |
| rwp_fresh | node/rpc_workers.tl:514,573,576 | arena/map | 17.3G | DFLVX | startup (once / child) | rwp_fresh |
| ys_fdmap | drivers/node_follow.tl:1442 | map | param | FL | primitive (at its callers) | yf_import |
| ys_ring_new | drivers/node_follow.tl:1458 | map | 1.03G | FL | startup (callers once) | yf_import |
| ys_ring_map | drivers/node_follow.tl:1981,1983 | map | 1.03G | FL | startup (once) | yf_import |
| ys_start | drivers/node_follow.tl:2036 | map | 12K | FL | startup (once) | yf_import |
| mm_os_init | store/mpt_mem.tl:157,160 | map | param | FVX | primitive (at its callers) | pf_goto |
| mpt_block | store/mpt.tl:204,206 | arena/map | param | DFVX | primitive (at its callers) | yf_import |
| mm_pf_build | store/mpt_mem.tl:1241,1243 | arena/map | 8K | FVX | startup (callers once) | pf_goto |
| mm_init | store/mpt_mem.tl:179,180 | arena/map | 4T | FVX | startup (once) | pf_goto |
| mm_flush_begin | store/mpt_mem.tl:873,874,875,876,877,878,879,880 | arena/map | 256M | FVX | startup (once) | pf_account |
| st_mapat | store/state.tl:224,231 | map | param | FVX | primitive (at its callers) | pf_goto |
| st_fmap | store/state.tl:237,239 | map | param | FVX | startup (callers once) | pf_goto |
| st_shmap | store/state.tl:272 | map | param | FVX | primitive (at its callers) | pf_ready |
| mpt_init | store/mpt.tl:229,230,231,232,233,234,235,240 | arena/map | 128M | DFVX | startup (once) | pf_goto |
| st_init | store/state.tl:339,340,342,343,351,352,353,354,355,356,357,358,362,365,366,367,370,371,372,373 | arena/map | param | FVX | startup (once) | pf_goto |
| st_x_on | store/state.tl:1373 | arena/map | 32M | F | startup (once) | yf_import |
| st_compact_par | store/state.tl:2890 | map | 544T | FVX | startup (once) | pf_ready |
| sf_init | node/state_full.tl:200,202,204,206 | map | 4G | FVX | startup (once) | pf_goto |
| sf_gxm | node/state_full.tl:299 | map | 92K | F | startup (once) | yf_import |
| sfh_init | node/state_full.tl:1517 | map | 1G | FVX | startup (once) | pf_goto |
| ovl_mirror_init | node/state_full.tl:2010 | map | 256M | F | startup (once) | do_block |
| sn_init | node/snap.tl:94,95,96,97,98,99,100,101,102,103 | arena/map | 64M | F | startup (once) | do_block |
| ta_apply | store/trie_async.tl:626 | map | 5.06K | F | startup (once) | yf_import |
| pv_setup | store/trie_async.tl:1337,1338,1342,1343,1344,1345,1346,1347,1348,1349,1352,1353 | map | param | F | primitive (at its callers) | yf_import |
| ta_verify | store/trie_async.tl:192 | map | param | F | startup (callers once) | yf_import |
| ta_start | store/trie_async.tl:277,281,288,330,354 | arena/map | param | F | startup (once / child) | yf_import |
| r3s_shm | store/r3_sys.tl:22 | map | param | DV | primitive (at its callers) | pf_ready |
| xpm_gen_map | xe/xe_r3p_mem.tl:154 | map | 8K | V | startup (once) | pf_goto |
| sr3_cfg | store/state_r3.tl:255,256 | arena/map | 32M | V | startup (once) | pf_goto |
| r3s_wof | store/r3_sys.tl:33 | map | 8K | DV | startup (callers once) | pf_ready |
| r3_prod_set | store/r3.tl:395 | map | 8K | DV | startup (once) | pf_ready |
| r3_bmj_build | store/r3.tl:2562 | map | 68K | V | startup (callers once) | pf_ready |
| r3_lmj_build | store/r3.tl:2437 | map | 68K | V | startup (callers once) | pf_ready |
| r3_bbj_build | store/r3.tl:2696 | map | 68K | V | startup (callers once) | pf_ready |
| r3_respawn | store/r3.tl:7231 | map | 1.69G | DV | startup (once) | pf_ready |
| r3_start | store/r3.tl:7149,7151,7154,7157,7162 | map | 472M | V | startup (callers once) | pf_ready |
| sr3_first | store/state_r3.tl:502 | map | 473M | V | startup (once) | pf_ready |
| imp_bufs | node/import.tl:300,301,302,303,304,305,306,307,308,309,310,311,312,313,314,315,316,317 | arena | 2.63M | DVX | startup (once) | imp_p_hash_buf |
| imp_px_own | node/import.tl:5651 | map | 4G | DVX | startup (child process: pr_fx_child) | imp_px_own |
| mp_rb_map | node/mempool.tl:311 | map | param | DVX | startup (callers once) | mp_add |
| mp_init | node/mempool.tl:283,284,285,286,289,300 | arena/map | 144G | DVX | startup (once) | mp_add |
| sc_tab_buf | node/mempool.tl:1599 | arena | 10M | DVX | startup (once) | pl_admit |
| vt_init | node/voter.tl:339,345,351 | map | 32.1G | DVX | startup (once) | sx_on_block |
| vg_gb_buf | node/val_glue.tl:2320 | arena | 256K | DVX | startup (once) | pl_admit |
| pr_fee_buf | node/propose.tl:3150 | arena | 39 | DVX | startup (once) | sx_on_block |
| pr_init | node/propose.tl:379,380,381,385,386,387,388,389,390,391,392,393,394,395,396,397 | arena | 32M | DVX | startup (once) | sx_on_block |
| np_qmap | net/peers.tl:1903 | map | 817M | DVX | startup (once: caller np_sh == 0) | np_qmap |
| rv_txbufs | net/resolver.tl:339 | arena | 8M | DVX | startup (once) | rv_txbufs |
| rv_sy_alloc | net/resolver.tl:2281,2282,2283,2284 | arena | 512M | DVX | startup (once) | rv_sy_alloc |
| rv_dv_alloc | net/resolver.tl:2943 | arena | 64K | DVX | startup (once) | rv_dv_alloc |
| sx_mem_init | consensus/simplex.tl:255,256,257,258,259,260,261,262,263,264,265 | arena | 4M | DVX | startup (once) | sx_on_cert |
| vg_bd_dig_once | node/val_glue.tl:6692,6693 | arena/map | 16M | DVX | startup (once) | sx_on_block |
| oc_init | consensus/outcome.tl:108,109,110,111,112 | arena/map | 64M | DVX | startup (once) | sx_on_block |
| dk_bufs | consensus/dkg.tl:315,316,317,318,319,320,321,322,323,324,325,326,327,328 | arena | 400K | DVX | startup (once) | dk_on_ack |
| dp_bufs | net/devp2p.tl:54,55,56 | arena | 4.67M | DVX | startup (once) | dp_tmpb |
| vcv_init | consensus/vcfg.tl:53 | arena | 263 | DVX | startup (once) | sx_on_block |
| fw_map | node/rpc_fw.tl:155 | map | 768M | DVX | startup (once) | vr_fr_go |
| xi_fixm | xe/xe_idx.tl:136 | arena | 519 | X | startup (once) | imp_execute1 |
| xi_okp | xe/xe_idx.tl:145 | map | 1M | X | startup (once) | xin_lref |
| xi_accm | xe/xe_idx.tl:119 | map | 256M | X | startup (once) | xin_lref |
| xi_tabm | xe/xe_idx.tl:111 | map | 16M | X | startup (once) | imp_execute1 |
| xe_sbm | xe/xe_nb.tl:217 | arena | 519 | X | startup (once) | imp_execute1 |
| xe_rtm | xe/xe_nb.tl:193 | arena | 591 | X | startup (once) | imp_execute1 |
| xe_rt2m | xe/xe_nb.tl:201 | arena | 781 | X | startup (once) | imp_execute1 |
| xe_mm | xe/xe_nb.tl:144 | map | 312M | X | startup (once) | imp_execute1 |
| x3_sbm | xe/xe_x3.tl:437 | arena | 519 | X | startup (once) | vt_apply |
| x3_dlm | xe/xe_x3.tl:429 | map | 772K | X | startup (once) | imp_execute1 |
| xi_tokm | xe/xe_idx.tl:128 | arena | 1.01K | X | startup (once) | imp_execute1 |
| x3_tsm | xe/xe_x3.tl:356 | map | 8M | X | startup (once) | imp_execute1 |
| x3_hdm | xe/xe_x3.tl:387 | map | 45.8M | X | startup (once) | imp_execute1 |
| x3_resm | xe/xe_x3.tl:445 | map | 260K | X | startup (once) | imp_execute1 |
| xe_bltm | xe/xe_nb.tl:209 | arena | 8.01K | X | startup (once) | imp_execute1 |
| xe_gm | xe/xe_nb.tl:169 | map | 516K | X | startup (once) | imp_execute1 |
| xe_tsm | xe/xe_nb.tl:161 | map | 1.25M | X | startup (once) | imp_execute1 |
| xe_recm | xe/xe_nb.tl:153 | map | 1.04M | X | startup (once) | imp_execute1 |
| xe_kam | xe/xe_nb.tl:177 | arena | 6.01K | X | startup (once) | vt_apply |
| xe_wsm | xe/xe_nb.tl:185 | arena | 48K | X | startup (once) | imp_execute1 |
| xe_shb | xe/xe_shadow.tl:23 | arena | 781 | X | startup (once) | imp_execute1 |
| x3_mkm | xe/xe_x3.tl:633 | map | 3.75M | X | startup (once) | vt_apply |
| x3_tmpm | xe/xe_x3.tl:453 | arena | 263 | X | startup (once) | vt_apply |
| x3_stpb | xe/xe_x3.tl:504 | map | 532K | X | startup (once) | vt_apply |
| x3_stsl | xe/xe_x3.tl:512 | map | 68K | X | startup (once) | vt_apply |
| x3_hlm | xe/xe_x3.tl:405 | map | 11.4M | X | startup (once) | vt_apply |
| x3_accm | xe/xe_x3.tl:347 | map | 128M | X | startup (once) | vt_apply |
| x3_rmm | xe/xe_x3.tl:364 | map | 32M | X | startup (once) | vt_apply |
| x3_rsm | xe/xe_x3.tl:372 | map | 22.9M | X | startup (once) | vt_apply |
| xo_map | xe/xe_sys.tl:92,100,108 | map | 1.64e+04T | X | startup (callers once) | xin_role_f |
| xo_wof | xe/xe_sys.tl:336 | map | 8K | X | startup (callers once) | xin_role_f |
| xq_roleinit | xe/xe_ring.tl:296 | map | 8K | X | startup (once) | xin_role_f |
| xe_fe_init | xe/xe_fe.tl:187,188,189 | map | 532K | X | startup (callers once) | xin_role_f |
| xsv_init | xe/xe_src.tl:379,380,382,383,388 | map | 1T | X | startup (once) | sx_on_block |
| xpp_init | xe/xe_pipe.tl:206 | map | 8M | X | startup (once) | sx_on_block |
| x4_zmain | xe/xe_x4.tl:1062,1065,1068 | map | 1.5T | X | startup (callers once) | sx_on_block |
| x4_start | xe/xe_x4.tl:235,236,246,257 | map | 1T | X | startup (once / child) | sx_on_block |
| xin_role_f | xe/xe_in.tl:705,711,712,713 | map | 9G | X | startup (child process: xe front worker, fw_child) | xin_role_f |
| xin_achild | xe/xe_in.tl:563 | arena/map | 1.19M | X | startup (child process: xe admission) | xin_achild |
| xin_afork | xe/xe_in.tl:519 | arena/map | 1.19M | X | startup (child process) | xin_afork |
| v3t_shm | store/v3_rt.tl:387 | map | param | D | primitive (at its callers) | imp_execute1 |
| v3t_wof | store/v3_rt.tl:309 | map | 8K | D | startup (callers once) | imp_execute1 |
| v3t_init | store/v3_rt.tl:517,518,519,520,521,522,523,524,525,526,527 | map | 20G | D | startup (once) | imp_execute1 |
| d3_init | node/state_disk3.tl:543,544,547,548,549 | arena/map | 4G | D | startup (once) | imp_execute1 |
| v2lu_init | store/v2_delta.tl:1620,1621,1622,1623 | arena/map | 64M | D | startup (once) | exec_par_commit1 |
| d3r_init | node/state_disk3_rd.tl:423,424,425,426,427,428,429,430,431,432 | arena/map | 256M | D | startup (once) | imp_execute1 |
| v2l_shm | store/v2_delta.tl:140 | map | param | D | primitive (at its callers) | exec_par_commit1 |
| v2l_init | store/v2_delta.tl:115,116,117,119,120 | arena/map | 16G | D | startup (once) | exec_par_commit1 |
| v2db_init | store/v2_file_batch.tl:27 | arena/map | 516K | D | startup (once) | rpc_admit_flush |
| v2wd_shm | store/v2_wal_file.tl:487 | map | param | D | primitive (at its callers) | imp_execute1 |
| v2e_init | store/v2_merge.tl:443 | map | 8K | D | startup (once) | imp_execute1 |
| ur_map_ring | store/uring.tl:143 | map | param | D | primitive (at its callers) | fw_child |
| ur_map_sqes | store/uring.tl:153 | map | 20K | D | startup (callers once) | fw_child |
| ur_layout | store/uring.tl:455,457 | map | 1M | D | startup (callers once) | fw_child |
| ur_on | store/uring.tl:409 | map | 1.02M | D | startup (callers once) | fw_child |
| v2d_batch_open | store/v2_file_batch.tl:36 | map | 1.02M | D | startup (callers once) | rpc_admit_flush |
| r3p_pf_open | store/v3_r3p.tl:660,661 | map | 4M | D | startup (once) | imp_execute1 |
| v2r_setup | store/v2_root.tl:390,391,392,393,394,395 | arena/map | 1.33G | D | startup (once) | imp_st_root |
| v2r_shm | store/v2_root.tl:197 | map | param | D | primitive (at its callers) | imp_st_root |
| v2r_xmap | store/v2_root.tl:1640,1641,1642,1643,1644 | map | 1.33G | D | startup (once) | imp_st_root |
| v2r_smap | store/v2_root.tl:1628,1629,1630,1631,1632 | map | 1.33G | D | startup (once) | imp_st_root |
| v2r_ah_map | store/v2_root.tl:2032,2033,2034,2035,2036 | map | 1.33G | D | startup (once) | imp_st_root |
| v2r_bsetup | store/v2_root.tl:421,422,423,424,425,426,427,428,429 | arena/map | 40M | D | startup (once) | imp_st_root |
| v3p_init | store/v3_pf.tl:126,127,128,129,130,131,132,133 | arena/map | 64M | D | startup (once) | rpc_admit_flush |
| v3k_init | node/state_disk3_pf.tl:60,61 | arena/map | 1M | D | startup (once) | rpc_admit_flush |
| d3pf_bufs | node/state_disk3_pfb.tl:151,152,153,154 | arena/map | 836K | D | startup (once) | imp_st_begin |
| d3pf_rinit | node/state_disk3_pfb.tl:869 | map | 1.02M | D | startup (once) | imp_st_begin |
| v2k_init | store/v2_wal.tl:1892 | map | 256M | D | startup (once) | sx_on_block |
| v2f_init | store/v2_root.tl:3416,3417,3418 | arena/map | 320M | D | startup (once) | sx_on_block |
| v2f_sr_init | store/v2_root.tl:3972,3973 | arena/map | 10M | D | startup (once) | sx_on_block |
| v2oc_init | store/v2_merge.tl:379 | map | 4.17K | D | startup (once) | sx_on_block |
| v2m_init | store/v2_merge.tl:338,339,340,341,342,343,345 | arena/map | 512M | D | startup (once) | sx_on_block |
| v2g_init | store/v2_wal.tl:614 | map | 1.16G | D | startup (once) | sx_on_block |
| d3pf_ainit | node/state_disk3_pfb.tl:663 | map | 1.02M | D | startup (once) | rpc_admit_flush |
