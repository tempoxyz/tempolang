# agent 10 notes (rpc checker A). restarts happen; keep current
worktree ~/wt/rpcA (detached at origin/main when created)
files: node/state_api.tl store/trie_iface.tl node/rpc_proof_full.tl node/rpc_proof.tl node/rpc_access.tl node/rpc_cache.tl node/rpc_trace_struct.tl
helper ref: ~/a7/land_fast.sh (docs table + scorecard + ratchet sync, push to main)
- baseline check0 outs in ~/a10/base (follow, follow_full, validator; validator.tl has comments stripped)
- ~/a10/ck.py BUILD files... : swaps worktree versions into base/BUILD.tl, runs check0, prints file:line violations (r1.txt = first run, 529 viol w/ 6 files unlegacied)
- state_api.tl: forwarders to @legacy bk_state_*; checking = 66s -> likely skip (no new trusted)
- agent 11 owns rpc_http/filter/ws/override; told them my files
- trie_iface: use mpt_kl/mpt_vl/mpt_kp/mpt_vp (checked) instead of raw loads
- trie_iface DONE in worktree (0 viol follow_full): memo bufs -> global arrays, sti_mk/sti_mv via mpt_sl, mpt_kl/kp. @pre terms must be simple (no a - b, no a + b)
- trie_iface tests: abi_boundary rc0, utf8_step rc0, check0 follow 0 viol; builder_writeback/tip403 are opt-in (usage err, not failures). memo driver test: GROUP=drivers ONLY=store_trie_memo bash scripts/test.sh
- BLOCKED: rpc_proof_full/rpc_proof need state.tl, mpt_mem.tl, state_full.tl, rpc_proof_sparse.tl checked (asked agent 12). state_api same.
- rpc_access needs rpc_call.tl rc_* (agent 11 marking @total) + rc_exec/rc_prepare unbounded.
- rpc_cache: 4x66 on rpc.tl rpc_logs_of/rpc_receipt_json/rpc_log_json (legacy in rpc.tl)
- rpc_trace_struct: 0x66, 183x65; needs tr_heap span getter (exec/trace.tl) + mmap'd trl_sm_* tables getters -> trusted cost
- trie_iface committed 96a50d63 (local, in ~/wt/rpcA), gates running -> ~/a10/log/g_ti.txt. Not pushed yet.
- rpc_cache WIP in ~/wt/rpcA2 (WT=~/wt/rpcA2 python3 ck.py follow_full node/rpc_cache.tl)
- site kinds: 1+ 2- 3* 14fuel 15raw 16 builtin span arg 17 callee @pre 18 callee ovf 19 callee @span arg
- rpc_trace_struct WIP in ~/wt/rpcA2 (with exec/trace.tl tr_hm @trusted getter + fold trcl_trl_parse forwarder in rpc_trace_call.tl): check runs ts*.txt
- gates for trie_iface: meter rc0, scorecard rc0, check0/core running
- rpcA2: trie_iface + rpc_trace_struct commits; rpc group PASS on rpcA2. next: check0 on rpcA2, then land.sh
- landing via: nohup bash ~/a10/land.sh ~/wt/rpcA2 ~/a10/msg_ts.txt /home/hand/a10/log/land1 > /dev/null; log /home/hand/a10/log/land1
- land1 try1 push rejected (main moved); land.sh continues tries (each ~45min under load)
- watch1.sh running beside land.sh (docs-only shortcut on rejected push)
- PUSHED cfbdb467 (trie_iface + rpc_trace_struct) 17:53; post-push verify running ~/a10/log/post.txt
- vpx fold commit in rpcA2, landing via land.sh -> ~/a10/log/land2
