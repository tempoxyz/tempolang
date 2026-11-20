# Bugs and the rules that prevent them

Every node bug fixed on main, its root-cause class, and how the compiler now
keeps it out by default: by construction (syntax, types, units, sealed
tokens, typestate make it unwritable) or as a stated property check0 or the
prover proves at compile time. A class without a rule yet names the worker
that owns it (TODO: owner). tests/bugrev reintroduces fixed bugs into the
real tree; each case must fail to compile with its error number on the line
the bug is on (see "bugrev" below).

Sources: every `fix*` commit on main up to #681 (92; 67 node or
compiler bugs, 25 infra fixes), the earlier swarm's bugs found in
non-`fix` PRs (#214, #226, #230, #269, #432, #641, #651, #665, #669, keychain
gas), tests/oracle/mutants.txt, tests/bugc, and ARCHITECTURE.md's "tl0 safety",
"Units and sealed types" and "Checks on by default" tables.

## Classes, by count

| class | bugs | way in | rule today | owner |
|---|---|---|---|---|
| out-of-order / wrong state | 13 | construction: typestate (session types for the mempool, consensus and catch-up state machines); `@effect` capabilities today | 90 (`@effect`: mempool removal only on finality, DKG ack only after the check); rest TODO: typestate | typestate |
| checker unsound (tl0c accepted or trapped) | 10 | property: each fix pins a reject_/ok_ pair; mutation and soundness fuzzing (tests/dst, fuzz_tlc) | the compiler fix itself (36, 64, 65, 69, 73 …), pinned in tests/safety, tests/tl0 | closed per fix |
| wrong fork gate (incl. fork-gated ABI decoding) | 8 | construction: forks as typed values (`Fork` enum, exhaustive match), decoding mode chosen by the fork type | 80/82 (enum forks, exhaustive matches); strict ABI decoding is one gate, np_abi_ok (pc_abi.tl), run on the whole call from the reference's signatures at T11+, and entries read argument words laxly at every fork with no word checks of their own to mis-gate | records |
| capacity (full table dropped, halted or overran) | 8 | construction: every fixed table's fill counter carries `@capacity(N, policy)`; a probe table's store after its probe needs the full-table halt | 73/74/76 for counters, 128 for probe tables; slot tables evicted by hand TODO: G2-A; tlc's own tables report error[limit] | G2-A (bugs) |
| reference parity (wrong value or error) | 8 | property: result equals the reference model (gen0 from examples/, oracle, pcvec) | oracle + tests/node/pcvec; stated equivalence TODO: props | props |
| unchecked index / bounds | 7 | construction: checked by default; raw access only through `@span`/`[u8; N]` parameters the checker proves | 65 (every trap and raw site proven in checked code), `@span`; residual in `@trusted` code TODO: G2-A | G2-A (bugs) |
| resource lifecycle (workers, children, waits) | 5 | construction: a spawn returns a handle that must be reaped (linear `@must`) | TODO: G2-A | G2-A (bugs) |
| unbounded cost | 4 | construction: `@bound(N)` on roots, `@rec` depth, `@roots` dispatchers | 62/67/78; per-turn drains and per-tx loops not under a `@bound` root TODO: G2-A | G2-A (bugs) |
| stale read (cached value reused after a change) | 3 | construction: gen0 error[stale_read], a read of a cached record word at a key other than the op's first read of it needs `node fresh OP CELL` (which reloads it, as the reference's own getter) | gen0 bad_stale_read, bugrev/stale_read_677 (#677); 127 (session FrontReq, #644) | records |
| uncleared padding (stale bytes in record words) | 2 | construction: whole-record writes always clear the unused bytes | gen0: every byte of a record word is a cell or a `node pad` (whole: its writes clear it from T4; kept: never touched), else gen0 stops | bugrev/policy_pad_672 (#672); #57's string tails: one store, np_store_str (bugrev/str_tail_57) | records |
| missing validation | 2 | construction: sealed tokens (ChainOk, BodyOk, TxValid …) only their validator makes | 115/116 | closed |
| missing gas charge | 2 | construction: gas charged as part of the storage access (no uncharged SLOAD/SSTORE); property: the spec states the reads the reference charges (`ensures read(cell) when ...`, docs/PROPERTIES.md) | spec reads: `error[ensures]` (bugrev/counter_read_670, recipient_read_674); node side: 112 for struct stores (`Packed` keys, #49: bugrev/kc_group_load); 90 for an uncharged storage access (`@effect(rawstate)` on the raw accessors, granted only to charged and audited code: safety/reject_cap_rawstate) | gas, props |
| overflow / width | 1 | construction: widths and overflow checked by default (u64 decode of a u256 word must check the high bytes) | 65 for arithmetic traps in checked code; gen0 reads a narrow persistent value checked (Panic(0x11) above its width, #701) and error[width_view] stops a uint64 view or read of a wider cell (bugrev/credits_width_673) | records |
| validate before access | 1 | construction: TIP-20 storage is reached only through a sealed `Tip20Addr` that np_is_tip20 (the reference's from_address check) rules valid (#717) | 115/116 on `Tip20Addr` (node/pc.tl); other checked inputs TODO: G2-A | G2-A (bugs) |
| codegen | 1 | property: translation validation of gen.tl's code against the tl0 interpreter | scripts/tv.sh + native mutants | closed |
| gas order | 1 | construction: the order is the API (a unit the total cannot add, a sealed token from the check) | 111/116 (#676: `NonceGas`, `IntrOk`) | gas |
| dropped result | 1 | construction: a pure result can't be dropped | 95 | closed |
| duplicate unchecked path | 1 | construction: one checked implementation; the scorecard's duplicates ratchet | scorecard duplicates | closed |

Owners: gas charge and order: gas; width, padding, fork gates, stale reads:
records; out-of-order and wrong state: typestate; the property language
(pre/post/invariant/path properties, reference equality): props; unchecked
index, capacity, unbounded cost, resource lifecycle, validate-before-access
and the rest: G2-A (the bugs worker).

## Bug table

One row per bug (a commit that fixed several gets one row per class where
they differ). way in: construction or property. rule: the tl0c error number
or annotation that rejects the bug today, else TODO with its owner. test:
the regression that shows it (bugrev/NAME is tests/bugrev/NAME.rev; others
are under tests/).

| bug (PR, commit) | root cause | class | way in | rule | test |
|---|---|---|---|---|---|
| #49 `a4f1aad4` | np_kc_spend (pc_sys.tl) skipped the pre-T4 packed group load (max, period, period_end) before np_sstore, so that access went uncharged; also state/MPT pool caps raised | missing-gas-charge | construction | 112 (`Packed` struct keys: np_sstore takes a `Slot`, so a struct store goes through np_group_store) | bugrev/kc_group_load, units/reject_packed_sstore, node/vectors/presto_kc_group_load |
| #50 `58e6fc2f` | sx_validator main loop drained rv_local() until empty under fuel 16; feeding a block re-queues its parent, so a long catch-up walk exhausted fuel and trapped. Now capped at RV_LOCAL_TICK per turn | unbounded-cost | construction | TODO: G2-A (drain bounded by hand) | none |
| #57 `4008ca31` | tf_store_str (pc_sys.tl) did not zero a long string's stale tail slots on T5+ stores; np_sstore also minted T7 storage credit for non-creditable fee slots (payer balance/key limit) | uncleared-padding | construction | one string store, np_store_str (pc.tl): the T5 tail clear lives only there and tf_store_str, the validator configs and zones call it (their four copies deleted) | bugrev/str_tail_57 (node/pcvec/str_tail), node/vectors/presto_kc_scope_warm, node/vectors/presto_sigver_webauthn, node/vectors/presto_t20_logo_tail |
| #59 `8b58bd18` | Voter's fixed block slot table (VT_N) filled with tip-height blocks on a lagging node, so node_block silently dropped the next-to-commit blocks; added vt_evict of the highest-height slot | capacity | construction | TODO: G2-A (slot table has no `@capacity` counter) | none |
| #62 `d4b30c68` | src-tl/gen.tl g_mul_imm/g_div_imm used g_ptr(l, RDX), but avoid only steers loads; a cell pointer already cached in rdx was clobbered by div/mul, causing SIGSEGV. Fixed via g_ptr9 | codegen | property | tv + native mutants | dst/imm_rdx_ptr |
| #70 `6391a182` | Zone factory, zone verifier and committee precompiles diverged from the Rust reference. They had small modelled caps (64 and 1024) and returned unsupported-op errors. They lacked UTF-8 checks and strict calldata decoding | parity-semantics | property | oracle + tests/node/pcvec | node/pcvec/zones |
| #71 `baea4757` | Keychain T14 is_admin clear/write-back missing in kc_active; code the lazy witness omitted (tp_cmiss) was treated as empty/not code in ca_empty, np_acct_code, kc_code_ok; setMode decoding lacked T11 check | parity-semantics | property | oracle + tests/node/pcvec | node/pcvec/accounts |
| #73 `f5d3f77c` | Node diverged from Tempo reference: fee-swap liquidity reservation missing (T1C+), fee payer policy ignored, SSTORE OOG ordering pre-T4, channel decode/mutate checks, DEX credit deltas | parity-semantics | property | oracle + tests/node/pcvec | node/pcvec/money |
| #74 `cad55ab4` | sx_validator stayed passive awaiting a certificate and only dialed when not a player, so tempolang-only genesis networks never voted or connected; adds epoch-0 gen0 vote, key-ordered dial with backoff | out-of-order-state | construction | 90 (`@effect`: mempool removal only on finality, DKG ack only after the check) | none |
| #77 `53b20bf5` | gen_while in src-tl/tl0c/gen.tl called t0_block_end on j+2 without checking it was a '{'; a non-block while body made the scan run past the function end and trap instead of a clean reject | checker-unsound | property | the compiler fix itself (36, 64, 65, 69, 73 …), pinned in tests/safety, tests/tl0 | tl0/reject_while_body_not_block, tl0/reject_while_body_not_block_nested |
| #78 `86a3391d` | Several precompiles diverged from Tempo Rust: unmodelled NP_UNS paths, wrong error/panic for bad policy types, USD currency check reading only slot 4, guard receipt decoding strict, nonce short-input result | parity-semantics | property | oracle + tests/node/pcvec | node/pcvec/registry, node/pcvec/tip20 |
| #84 `aa7cbfc1` | Validator Config precompiles (pc_vc/pc_vc2) lacked Rust std IPv6/SocketAddr parse+Display and UTF-8 handling, and capped strings/lists; new pc_ip.tl mirrors Rust semantics | parity-semantics | property | oracle + tests/node/pcvec | node/pcvec/validators |
| #88 `a47c0112` | pc_kc.tl/pc_credits.tl applied strict word checks (dirty high bytes, bool 0/1, enum range) at all forks; pre-T11 Tempo decodes lax (low bytes, any nonzero bool). Strictness now gated on T11 | wrong-fork-gate | construction | strict decoding has one fork gate, np_abi_ok on the whole call (pc_abi.tl); entries and gen0 modules no longer check words themselves (np_arg_*_ok, vc_*_ok, kc_val_ok, ch_u96_ok, dx_arg_* checks deleted) | bugrev/lax_gate_t11 |
| #99 `c1048e1d` | Validator config precompiles (pc_vc.tl, pc_vc2.tl) strictly rejected non-canonical uint64/bool words at all forks; before T11 alloy decodes laxly (low 8 bytes; bool = word != 0). Added vc_u64_ok/vc_bool_ok/vc_bool | wrong-fork-gate | construction | strict decoding has one fork gate, np_abi_ok on the whole call (pc_abi.tl); entries and gen0 modules no longer check words themselves (np_arg_*_ok, vc_*_ok, kc_val_ok, ch_u96_ok, dx_arg_* checks deleted) | bugrev/lax_gate_t11 |
| #100 `25cfdf1f` | Strict ABI decoding (zero high bytes, bool 0/1, address/uint64 words, UTF-8 strings) applied before T11 in pc_sys/pc_reg/pc_tip20; pre-T11 must be lax (lossy UTF-8, word!=0 bool) | wrong-fork-gate | construction | strict decoding has one fork gate, np_abi_ok on the whole call (pc_abi.tl); entries and gen0 modules no longer check words themselves (np_arg_*_ok, vc_*_ok, kc_val_ok, ch_u96_ok, dx_arg_* checks deleted) | bugrev/lax_gate_t11 |
| #101 `406213fc` | DEX (dx_arg_u128/i16/bool/u32) and channel (ch_u96_ok, address words) decoders were strict at all forks; before T11 alloy decodes laxly (low bytes kept, nonzero bool true). Added fork gating and ch_canon | wrong-fork-gate | construction | strict decoding has one fork gate, np_abi_ok on the whole call (pc_abi.tl); entries and gen0 modules no longer check words themselves (np_arg_*_ok, vc_*_ok, kc_val_ok, ch_u96_ok, dx_arg_* checks deleted) | bugrev/lax_gate_t11, node/pcvec/money_lax |
| #102 `c7f8c1a9` | createZone, zones(uint32) and setCommitteeMembers decoded argument words strictly (stray high bytes rejected) before T11; pre-T11 alloy is lax, so the checks are now gated on gas_tempo >= TEMPO_T11 | wrong-fork-gate | construction | strict decoding has one fork gate, np_abi_ok on the whole call (pc_abi.tl); entries and gen0 modules no longer check words themselves (np_arg_*_ok, vc_*_ok, kc_val_ok, ch_u96_ok, dx_arg_* checks deleted) | bugrev/lax_gate_t11 |
| #104 `23db3e08` | Keychain ExpiryInPast check used gas_tempo>=TEMPO_T0, applied under Genesis where Rust is_t0() fails; added gas_genesis flag, checked in hd_ka_apply (handler.tl) and kc_authorize (pc_kc.tl) | wrong-fork-gate | construction | 80/82 (enum forks, exhaustive matches) | node/vectors/moderato_kc_genesis_expiry |
| #119 `da8bc711` | node_certify (val_glue.tl/voter.tl) did not verify a held block; a restarted validator's journal-based notarize vote meant it certified a block it never verified. Now certify verifies held blocks | out-of-order-state | construction | 90 (`@effect`: mempool removal only on finality, DKG ack only after the check) | none |
| #123 `6e4819e5` | handler.tl hd_resolve_token rejected dirty address words (hd_iszero on bytes 4..16) for setUserToken/DEX swap calls; Rust uses lax abi_decode on every fork. Statedump driver also skipped these calls | wrong-fork-gate | construction | 80/82 (enum forks, exhaustive matches) | bugrev/fee_user_lax_123, node/pcvec/money_gaps |
| #133 `00a70648` | Deeply nested input made tlc trap on its own call depth: recursive tl0c parse/gen/safety, ledger checker on long +/* chains (no depth limit), and lex() overran the token table (MAX_TOKS) instead of erroring | unbounded-cost | construction | 67 (`@rec`) | safety/reject_default_rec |
| #141 `ba58870f` | Fee-token resolution used cold hd_sload (no warm journal replay) and a naive 'USD' check ignoring bytes_like long form/UTF-8/Fatal, so gas and validity differed from Tempo | parity-semantics | construction + property | 90 (resolution functions hold no rawstate grant; hd_fsload is their only read, and thin raw wrappers such as hd_balance carry the effect) + oracle | bugrev/fee_token_cold, bugrev/fee_balance_cold, node/pcvec/fee_context |
| #145 `f5095bc7` | tx_run and hd_aa never validated tx chain id (nor 0x76 keychain version, gas cap, initcode size, T3 access-key CREATE), so wrong-chain txs were accepted; legacy v<35 underflowed | missing-validation | construction | 115/116 | bugrev/chain_unchecked, bugrev/chain_ignored, units/reject_chain_unchecked |
| #159 `299e7c13` | val_glue.tl: restart ignored the validator's own JOURNAL.blocks and refetched from peers if input was stale; vg_commit ran after the F line print, so its output could land inside it | out-of-order-state | construction | 90 (`@effect`: mempool removal only on finality, DKG ack only after the check) | none |
| #175 `5c2ac373` | check.tl hit fixed-size limits (term stack, 8192 records, key_rep, MAX_ROWS, branch stack, unknown kinds) and called exit(7/8/9) instead of rejecting the op with error[limit] | capacity | construction | error[limit] | none |
| #177 `2a61756e` | vt_apply called mp_seen on verify/propose, evicting txs of blocks that could still be nullified; now mp_seen runs in node_finalized and the builder skips (not drops) used txs when unfinalized ancestors exist | out-of-order-state | construction | 90 (#269) | bugrev/mempool_on_verify |
| #182 `58aabfaa` | Tracer output differed from Tempo/revm: refused CALL/CREATE had no frame, create step cost included forwarded gas, failed frames' logs weren't taken back from the index, halt op was misnamed | parity-semantics | property | oracle + tests/node/pcvec | none |
| #192 `86ef9dde` | Catch-up stalled at heights with no finalization (ancestor-only blocks); the window never fetched by digest. Also vg_commit stored finalized block without its certificate | out-of-order-state | construction | TODO: typestate | bugrev/sync_stall |
| #194 `42063c2b` | prover.tl trapped/overran when a call or loaded row exceeded MAX_ROWS; now sets p_over, answers 'not proved', and check.tl reports error[limit]. Rest is tests for parser limits | capacity | construction | error[limit] | tlc parse-limit tests |
| #217 `a4dc32f5` | sx_validator.tl vd_deal_tick built the dealer log only at the epoch midpoint, often before dealing started under bursty finalization; now builds once acks allow (all acked, or acks quiet) | out-of-order-state | construction | 90 (`@effect`: mempool removal only on finality, DKG ack only after the check) | none |
| #225 `44edff0b` | Block digest covers only the header, so resolver (src-tl/net/resolver.tl) accepted peer blocks with altered txs; no body-vs-header check (txs root, ommers hash, withdrawals root). Added rv_body_ok | missing-validation | construction | 115 | bugrev/body_unchecked, units/reject_body_unchecked |
| #229 `8a1a70c9` | DKG dealer started dealing late and built its log only after the epoch's first views, so a dealer leading only early views never put its log on chain; now deals at once and holds led views (vg_log_hold) | out-of-order-state | construction | 90 (`@effect`: mempool removal only on finality, DKG ack only after the check) | none |
| #297 `d7ca07b1` | tl0c trapped instead of reporting errors: priv enum without a name, stray } at top level with an enum, data past 1 TiB (error 25); table limits now error 45 naming the table | checker-unsound | property | the compiler fix itself (36, 64, 65, 69, 73 …), pinned in tests/safety, tests/tl0 | tl0/tl0c_array_huge, tl0/tl0c_enum_stray_brace, tl0/tl0c_priv_enum_eof |
| #348 `514c1994` | safety.tl sf_const_at treated a const syscall number as shadowed by any let/param anywhere in the function, not scope-aware at use token; fixed to track open-block lets and params | checker-unsound | property | the compiler fix itself (36, 64, 65, 69, 73 …), pinned in tests/safety, tests/tl0 | safety/ok_run_const_scope, safety/reject_run_const_param, safety/reject_run_const_shadow |
| #403 `6762d281` | tl0c safety.tl pending @must results were tracked per block (sf_pmb/sf_bcur), not per path, so overwrite in an if branch or a one-branch read was wrongly accepted; sf_if now saves/restores/joins | checker-unsound | property | the compiler fix itself (36, 64, 65, 69, 73 …), pinned in tests/safety, tests/tl0 | safety/ok_full_paths, safety/reject_full_branch, safety/reject_full_onepath |
| #405 `f955a12d` | Validator RPC served one POST per connection with Connection: close and handled batches serially, so keep-alive/pipelined blasts were dropped; adds kept-connection table, pipelining and prefetch | capacity | construction | 74 (kept-connection table `@capacity`) | none |
| #409 `295e2aa3` | sf_while in tl0c/safety.tl didn't havoc vars assigned in the loop body before its last break, so the head invariant didn't cover break-state; arr[x] after x=1000; break was wrongly proven | checker-unsound | property | the compiler fix itself (36, 64, 65, 69, 73 …), pinned in tests/safety, tests/tl0 | safety/ok_loop_break_after, safety/reject_loop_break |
| #421 `b83fb582` | tl0c safety.tl: loop-bound proof trusted a global counter a callee could store; locals/params named like a @capacity counter wrongly got its [0,N] facts, store checks, and call resets | checker-unsound | property | the compiler fix itself (36, 64, 65, 69, 73 …), pinned in tests/safety, tests/tl0 | safety/ok_cap_shadow, safety/ok_loop_down, safety/reject_cap_shadow |
| #428 `bf756fdf` | At EOF root_settle recomputed the root from the executor's tries, which are stale after ta_ship clears dirty marks, so it printed 'deferred_root <last> bad'. Now it uses the verifier's verdict (root_eof) | stale-read | construction | gen0 bad_fresh_cell (#677) | none |
| #430 `b0951bc9` | tl0c safety checker accepted @rec bodies that shadow (let) or assign their depth param, breaking the depth-1 termination argument; added sf_rec_p0_fixed in safety.tl sf_walk, rule 69 | checker-unsound | property | the compiler fix itself (36, 64, 65, 69, 73 …), pinned in tests/safety, tests/tl0 | safety/reject_rec_rebind |
| #458 `b6942608` | tl0c gen_stmt accepted parenthesized assignment targets like (x) = E or (g)[k] = E; the checker finds assignments by tokens, so proofs kept stale facts. Now rejects non-ident-start targets | checker-unsound | property | the compiler fix itself (36, 64, 65, 69, 73 …), pinned in tests/safety, tests/tl0 | safety/reject_paren_assign, safety/reject_paren_place |
| #460 `f7e06ea4` | Full mp_ix/mp_incx probe tables, fol_ring_drop_above walks past FOL_RING, and zc_region doubling overflow for nb>2^63 fell through silently (dropped insert/absent) instead of rt_fatal(97) | capacity | construction | 128 (probe table store needs the full-table halt) for mp_ix/mp_incx; the ring walk and region doubling TODO: G2-A | bugrev/mempool_index_full, safety/reject_probe_full |
| #490 `1e108618` | tl0c safety.tl sf_call let a @range(K) array's address escape (as @span arg or bufaddr) so raw stores could break the range fact; now rejected with error 71 | checker-unsound | property | the compiler fix itself (36, 64, 65, 69, 73 …), pinned in tests/safety, tests/tl0 | safety/reject_range_addr |
| #511 `7131cdaf` | rw_nb was 16 MiB but rj, pointed at it by rw_begin, is bounded by RJ_CAP (64 MiB), so a notification over 16 MiB overflowed into the adjacent mapping; RW_NB is now RJ_CAP | unchecked-index-bounds | construction | TODO: G2-A (buffer sized by hand) | none |
| #518 `fba6fc25` | Forked workers (TL_PAR trees, vpx, rcw, fpx, build child) could outlive a killed validator holding ports; PDEATHSIG was set late or missing, and node.sh stop didn't kill the session | resource-lifecycle | construction | TODO: G2-A | none |
| #529 `814f13b5` | rpc_json span wrappers (rq_get/rq_ws/rq_skip/rq_elems/rq_str_end) took end pointers, not lengths, so bounds were unproven; callers now pass lengths; rj_mem halts on 0, rq_eq bounded | unchecked-index-bounds | construction | 65 + `@span` | none |
| #535 `09b345e5` | bls12381_h2c.tl: xmd3/expand_message_xmd/fp_raw_from_* took raw addresses under @trusted with no proven bounds; the last xmd block overran out; minsig pkey needed < BFP_NS2 | unchecked-index-bounds | construction | 65 + `@span` | none |
| #549 `8a2ee17e` | rpc_pool.tl: a refused or evicted tx left a nonce gap for its sender. Later txs of that sender then filled the queued subpool and starved pending. Fix: remember the lowest dropped nonce per lane and shed the lane whole | out-of-order-state | construction | 90 (`@effect`: mempool removal only on finality, DKG ack only after the check) | none |
| #556 `882a61b9` | Raw span accessors (mem_at, global-pointer getters) returned pointers with no length; accesses were unproven. Now @span annotations, cw_win bounds checks and halting getters make the checker prove bounds | unchecked-index-bounds | construction | 65 + `@span` | safety/reject_span_addr_short, safety/reject_span_base, safety/reject_span_block_past |
| #558 `0302bfca` | Raw copies/word accessors (rlp_copy, rlp_src8, px_end record read, st_st64 span in words, bt_rw) had no proven bounds; now span-checked and halting out of range | unchecked-index-bounds | construction | 65 + `@span` | safety/reject_span_px_ent, safety/reject_span_rlp_copy, safety/reject_span_st64 |
| #561 `fad7c9ce` | Word load/store functions took raw u64 pointers with no proven 32-byte span, so forged or short word pointers passed the checker; now typed [u8;32]/@span(…,32), with reject tests | unchecked-index-bounds | construction | 65 + `@span(a, 32)` | safety/reject_word_ev_slot, safety/reject_word_ld_short, safety/reject_word_st_forged |
| #563 `cbd79fad` | vg_sb_write omitted tx bytes for txs older than VG_ST_FRESH_MS, so a leader lacking the tx dropped it and all later nonces of that sender from the union; now bytes are always sent | out-of-order-state | construction | 90 (`@effect`: mempool removal only on finality, DKG ack only after the check) | none |
| #568 `d1571071` | vg_sb_seal in val_glue.tl only had the leader select partitions with no sub-block. It skipped partitions whose sub-block was under the builder cap, so held transactions in them were never included | out-of-order-state | construction | 90 (`@effect`: mempool removal only on finality, DKG ack only after the check) | none |
| #573 `69a51cd1` | propose.tl pr_root struck every skipped tx incl. later nonces whose predecessor was cut; new pr_strike keeps them. Cold selection (no build measured) was uncapped, so PR_COLD=4096 now caps it | out-of-order-state | construction | 90 (`@effect`: mempool removal only on finality, DKG ack only after the check) | none |
| #574 `bac42182` | get_hex(dst) wrote decoded hex into a buffer with no destination capacity, so long input lines overflowed it; it now takes a cap and every caller passes its buffer size (node/vectors.tl) | unchecked-index-bounds | construction | TODO: G2-A (get_hex is still `@trusted`) | none |
| #629 `51f69a8f` | vpx_worker read the mailbox build generation itself after fork; it could run after the builder's first post, take that build as seen, orphan its txs, and hang the other workers. Now read in vpx_start before forking | out-of-order-state | construction | 90 (`@effect`: mempool removal only on finality, DKG ack only after the check) | none |
| #644 `6b293337` | rpc_workers.tl rfr_stage/rfr_answer: with no admissions the replay ran after rfr_shed cleared and read a previous request's ring entry; fixed by returning early in rfr_answer when rfr_ns==0 | stale-read | construction | 127 (session FrontReq: rfr_answer takes a Staged that rfr_handle checked non-zero) | bugrev/rfr_unstaged |
| #651 `7b743db6` | node_follow.tl do_block exit(7) on first bad block skipped ys_stop/pax_stop/ta_finish, leaving Y workers alive; also pc_sys.tl duplicated v normalization, now shared sig_normalize_v | resource-lifecycle | construction | TODO: G2-A | none |
| #654 `84af7b17` | import.tl parallel exec: workers waiting at cross-block phase-1 barrier never recovered when a sibling died, and fallback push to imp_po happened too early; also ip_fmt_hex lacked bound proof | resource-lifecycle | construction | TODO: G2-A | none |
| #659 `76628c9e` | check.tl eval_divv gave no q <= floor(max_u256/C) bound when the constant divisor C didn't fit quotient()'s u64 coefficient; added div_const_bound. Tests cover it | checker-unsound | property | the compiler fix itself (36, 64, 65, 69, 73 …), pinned in tests/safety, tests/tl0 and tests/quotient_bounds | bugrev/quotient_bound_659 (drops div_const_bound: tlc check rejects good_2p128.tl again) |
| #670 `679b84cc` | setPolicyAdmin and modifyPolicy{White,Black}list guarded the policy_id_counter SLOAD with policy_id >= FIRST_POLICY_ID, skipping it for builtin ids 0/1 and undercharging 2100 gas at T2+ | missing-gas-charge | construction + property | spec states the read: `ensures read(policy_id_counter) when ...` (docs/PROPERTIES.md); node-side construction TODO: gas | bugrev/counter_read_670, node/pcvec/registry_builtin |
| #672 `4c2c9da9` | From T4 the reference's packed struct write zero-fills the word, but createPolicy/WithAccounts/setPolicyAdmin/createCompoundPolicy kept stale high bytes of policy and compound record words | uncleared-padding | construction | gen0 `node pad ... whole|kept`: every record-word byte declared | bugrev/policy_pad_672, node/pcvec/registry_padding |
| #673 `09fe4ec6` | StorageCredits balanceOf kept only low 8 bytes of a stored word above u64::MAX; the reference reverts Panic(0x11) (u64::from_word under_overflow). Added np_cred_abi check in pc.tl | overflow-width | construction | gen0 checked narrow reads (np_cred_abi gone) and error[width_view] | bugrev/credits_width_673, node/pcvec/credits_overflow |
| #674 `82fee1fb` | Pre-T2 callers passed Sender/Recipient roles to is_authorized_as instead of Transfer (no np_auth_role fork mapping); compound recipient base word wasn't read after a failed sender, so its gas was missed | wrong-fork-gate | construction + property | the role's fork gate lives once in the generated registry (tip403_registry.tl asks a role other than Transfer as itself only from T2), so callers pass the role they mean and no caller-side mapping (np_auth_role, deleted) exists to forget; the missed read: `ensures read(policy_type[compound_recipient[policy_id]]) when pre_t2 ...` on is_authorized_as | bugrev/recipient_read_674, node/pcvec/registry_compound_pre_t2 |
| #675 `431ae287` | dx_transfer and dx_transfer_from in pc_dex.tl did not check np_is_tip20(token) first, so withdraw touched token storage before returning InvalidToken like Rust from_address | validate-before-access | construction | 116: np_t20_transfer and every TIP-20 storage entry point take a sealed `Tip20Addr` (#717) | bugrev/dex_withdraw_token, bugrev/fee_burn_token, units/reject_t20_unchecked, node/pcvec/dex_withdraw_token |
| #676 `eb6470f9` | hd_aa added 2D nonce gas (ng) to intrinsic before the gl<intr check under Genesis; Rust adds it after, and runs calls with unbounded budget if it then exceeds the limit | gas-order | construction | 111/116 (`NonceGas`, a unit `Gas` cannot add; hd_intr_total takes hd_intr_ok's sealed `IntrOk`) | bugrev/intr_nonce_early, units/reject_intr_nonce_early, units/reject_intr_total_unchecked, node/vectors/moderato_genesis_nonce_gas |
| #677 `9893f29f` | Compound policy with same sender/recipient sub-policy reused the cached PolicyData word, so the recipient policy_type read charged 100 gas less than reference; fixed via gen0 'node fresh OP CELL' forget | stale-read | construction | gen0 error[stale_read]: a second read of a record word at another key must reload it (`node fresh`) or gen0 stops | bugrev/stale_read_677, gen0/bad_stale_read, gen0/drive_stale_ok |
| #269 `9ea38154` | DKG: a held dealer's message got our ack again without the match check (consensus/dkg.tl dk_reack) | out-of-order-state | construction | 90 (`@effect`) | bugrev/reack_unchecked |
| #214 `650e64f2` | state store write journal overflowed under devnet load and exited validators | capacity | construction | 73/74 (journal `@capacity`) | 1M-record block test |
| #214 `650e64f2` | state store wrote back every cached account after each transaction (cost 15% of a block) | unbounded-cost | construction | TODO: G2-A | none (profile) |
| #226 `4d82076b` | trace capture block-store ring wrapped over blocks still referenced | capacity | construction | 73 (ring overwriting a live entry) | safety/reject_ring_overwrite |
| #230 `b00009f4` | trace replay "zero" tested a buffer for zero instead of zeroing it (result dropped) | dropped-result | construction | 95 | safety/reject_pure_drop |
| #432 `871e5afb` | parallel block builder crashed above 32,768 writes per block; worker buffer overflow reran on the main process | capacity | construction | TODO: G2-A | builder root-parity runs |
| #641 `a7f631b9`, #651 `7b743db6` | duplicate hand-written signing, hash and signature-parity paths bypassed the checked recovery | duplicate-path | construction | scorecard duplicates | P-256/WebAuthn/keychain vectors |
| #665 `f19ffd3a` | witness termination waited only for the leader; descendants kept holding pipes | resource-lifecycle | construction | TODO: G2-A | held-pipe regressions |
| #669 `44b85dde` | base-fetch cancellation left a curl child running after its proof parent exited | resource-lifecycle | construction | TODO: G2-A | cancellation retests |
| earlier swarm | keychain spending-limit scopes with 700-1,500 tokens ran out of steps (loop cost not gas-bounded) | unbounded-cost | construction | TODO: G2-A | keychain large-limit vectors |
| earlier swarm | keychain witness without the account's code gave other results and gas than with code | parity-semantics | property | oracle/pcvec | paired missing/present-code tests |

Not a node bug (CI, test scripts, mixnet, loadgen, build scripts, tlc limits
raised for the build, regenerated files): #52, #61, #129, #137, #153, #155, #184, #207, #208, #212, #246, #315, #448, #471, #530, #541, #550, #551, #580, #590, #624, #649, #671, #678, #680.

## Planted bugs (tests/oracle/mutants.txt)

The oracle's mutants are bugs on purpose: each must make the tl precompile
diverge from the reference. 124 source mutants, 40 live ones (the same kinds,
caught by a live session) and 44 native ones:

| kind | mutants | class it stands for | prevented by |
|---|---|---|---|
| a `require`/`if` check dropped | 54 | missing validation | oracle divergence; validate-before-access property (TODO: G2-A) for checks that guard storage |
| a comparison bound moved (`<` for `<=`, a constant off by one) | 46 | boundary | oracle divergence; reference-equality property (TODO: props) |
| a state write dropped or changed | 36 | wrong state write | oracle divergence; write-set property (TODO: props) |
| a value or arithmetic changed | 8 | parity | oracle divergence |
| a storage key or target changed | 7 | wrong slot | typed storage cells (gen0 `node slot`) |
| an error kind changed | 6 | wrong error | oracle divergence; error enums (80/82) |
| native: one conditional jump flipped | 44 | codegen | native-vs-interpreter divergence, scripts/tv.sh |

tests/bugc holds the tl-ledger language's planted bugs (unchecked products,
unguarded divisions, missing caps in fees, zone and ledger programs): each
.patch must make lang2's checker report its .out (the overflow/width class
closed in that language by default).

## bugrev

`sh tests/bugrev/run.sh` (in `scripts/test.sh`'s core group as bugrev/*)
runs every tests/bugrev/NAME.rev: it copies src-tl, applies the case's edit
(a perl substitution that puts the fixed bug back into the real file) and
builds the validator or a src-tl/tests/NAME.files list. The case passes only
when tl0c stops with the expected error number on a line matching the case's
pattern; a case for a class with no compile rule yet runs a test that must
catch it instead. bugrev/table checks this table and tests/bugrev agree:
every case has a row here, every bugrev/NAME here has a case.

To add one: write tests/bugrev/NAME.rev (class=, fix=, file=, edit=,
build=, expect=, at=; or, for a tl-ledger spec's property, spec= and diag=
in place of file=, build=, expect= and at=; see run.sh), run `sh tests/bugrev/run.sh NAME`, and
name bugrev/NAME in the bug's row above. Classes already closed with a small
program keep their tests/safety or tests/units reject_ case; bugrev is for
showing the rule catches the bug where it was, in the real file.
