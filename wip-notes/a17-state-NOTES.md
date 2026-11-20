# agent 17 notes (store/state.tl checker). restarts happen; keep current
worktree ~/wt/st17 (detached, created at origin/main 3aa8205b)
baseline check0 (origin/main 3aa8205b): follow/follow_full/validator 0 violations (~/a17/base/*.out)
trial1: state.tl with @legacy dropped -> ~/a17/log/trial1.txt (ck.py follow_full store/state.tl); worktree state.tl modified (last line removed) TRIAL ONLY
FAST LOOP: python3 ~/a17/ck.py canary store/state.tl (store_canaries.files list, 6s). base ~/a17/base/canary.tl from HEAD
trial1 (no @legacy): ~950 violations in state.tl, mostly 65 (unproven). Need accessor/span design.
## findings (session 2)
- site kinds: 1 '+' ovf, 15 raw, 17 callee span requirement, 18 overflow need, 19 span arg. 65=unproven site in checked code
- tlc inlines bodies <=24 tokens (64 in loops) compiled earlier in source; depth guard stays
- state.tl already has: st_mapat @trusted @span(return,n), st_fmap @total @span(return,n), table accessors st_acell/aent/sent/cent/aput/cput/scell @total (span-global tabs st_atab/st_stab/st_ctab with st_acap.. from #639)
- slabs st_aslab = st_fmap(ST_A_SIZE*st_cfg_acc+8): NOT span-global form (+8, st_cfg_acc assigned many times)
- payback candidates once state.tl checks: exec/par_ahead.tl pax_x_on, pax_xcount, pax_fresh, pax_hint_hits (@trusted 3-4 lines wrapping st_x_on/st_x_count/st_x_fresh/state_hint_hits); forwarders vgl_state_sload (val_glue), vtx_state_abort/vtx_state_commit (voter), vpl_state_begin_block (vpx) need state_api.tl/state_full checked
- ~/a17/trcall.py lists trusted fns outside state.tl calling state fns
- EXPERIMENT OK (~/a17/exp/t3.tl): @range(CFG_MAX) var g_amax assigned in @once, g_slab = t_mmap(A_SZ * g_amax); checked @span(return, A_SZ) fn rec(a) with exit-guards proves (index form and offset form). no trusted needed.
## design findings (session 3)
- checked span return works ONLY in index form: `return g + K*i` with i < c where g = alloc(K * c), c @range var assigned once at top level of @once before g. offset form `return a` / `g + off` FAILS (t5.tl). index form needs division by 304/152/48 (cost!)
- alloc size must be c, K*c or c*K (no +8). madvise syscall6(28,..) ok with literal advice <=23 except 9,10. slab remap syscalls (mmap 9 at 1919/1933 on st_sslab, 2252/2285 on mm_pool) kill span-globals unless in @trusted wrapper? (rg_gsys_bad: any syscall6 9/10/11/25 in program?) CHECK
- state.tl has only 1 @trusted (st_mapat). scorecard max trusted_fns 975, forwarders 94
- mm_at (mpt_mem) is @trusted offset-form accessor precedent
- par_ahead pax_x_on/pax_xcount/pax_fresh/pax_hint_hits: @trusted wrappers of st_x_on/st_x_count/st_x_fresh/state_hint_hits -> payback candidates
- session3: reverted trial edit; working on commit 1 = leaf helpers @total (annotation only)
- e1 (leaf helpers) applied in worktree; copy ~/a17/state_e1.tl; st_akey/st_mem_set left (st_tmp arena_alloc not span-global; would need mpt_block + guard)
- t7: offset-form return (return a with a-p <= K*n-K guard) ONLY proves via inferred requirement; unknown pointer fails. => checker lacks offset subspan. Options: (a) @trusted offset accessors (mm_at style, +3 trusted need payback), (b) division index form (div r64 on hot path), (c) extend region.tl
- st_eq callers pass n=256 (trie_async ta_rq_check): use @pre(n <= 512) fuel 512
- e1 now also: st_eq @pre(n<=512) fuel 512; val_glue vgl_sf_bl_entries/slots/seal_ms @trusted dropped (payback -3 trusted -3 fwd). diff ~/a17/valglue.diff. rebased onto 2bca8a93
- PERF BENCH: h200 replay blocks 1-30 one pinned core, perf stat -e instructions:u; build scripts/node-follow/build.sh STATE_FILES=full on ~/lanes/r-bench-out/h200 (docs/ARCHITECTURE perf table rows 86-88)
- st_eq loop change touches bk_state_sstore (st_eq(s+VAL,val32,32)) hot path -> measure instructions
- e1 FINAL: st_pow2, st_zero32, st_cp32, st_is_zero32, st_mem_hit @total (hot-path code identical; st_eq/st_zero/st_hidx reverted to keep code identical, no perf tool/h200 here) + valglue 3 fwd
- DESIGN: trusted identity accessor st_arec with @span(return, K) works (exp/t9.tl); span return means 0 or span, caller tests != 0. ST_FULL = 0.
- canary t2 (no @legacy, e1): all violations kind 65, none 66.
- session4: autototal.sh --apply LIST REGEX exists (marks @total what checks, drops @legacy if all). c0e1 follow=0 violations.
- 19:30 autototal --apply (at1) running since 19:04, edits worktree state.tl; log ~/a17/log/at1.txt; first pass marked ~17 fns
- at1 autototal finished: marked 0 (useless with dir input). worktree = e1. NEXT: land e1 (scorecard, meter, tests)
