# SPF seams

Each lane appends: the functions it exports (signature, contract) and the ones it needs from others.

## privacy crypto lane (agent 6): zpc_ecies.tl, zpc_aes_gcm.tl, zpc_chaum_pedersen.tl, crypto/aes.tl, crypto/aes_gcm.tl

Build order (list these, in this order, after rt.tl, crypto/keccak.tl, crypto/keccak_f.tl):
crypto/sha256.tl crypto/hmac_sha256.tl crypto/secp256k1.tl crypto/aes.tl crypto/aes_gcm.tl
spf/zpc_aes_gcm.tl spf/zpc_chaum_pedersen.tl spf/zpc_ecies.tl
All pointers are arena/byte addresses (load8/store8), lengths in bytes, results 1 = true/Some, 0 = false/None.
These are pure and charge no gas themselves: the caller charges the gas constants below in the Rust order.

Exports (mirror zones crates/precompiles/src at d62366c5):
- const ZPC_CP_VERIFY_GAS = 6000                       chaum_pedersen::charge_gas
- zpc_aes_gcm_gas(ct_len, aad_len) -> u64              aes_gcm::charge_gas amount: 1000 + 3*(ct_len+aad_len)
- zpc_aes_gcm_gas_overflows(ct_len, aad_len) -> 0/1    1 when that checked_add overflows (Rust: under_overflow error)
- zpc_aes_gcm_decrypt(key32, nonce12, ct, ct_len, aad, aad_len, tag16, out) -> 1/0
      aes_gcm::decrypt (AES-256-GCM, detached tag). 1: out[0..ct_len] = plaintext. 0: tag invalid, out untouched-or-zeroed.
- zpc_recover_point(x32, parity, out64) -> 1/0        chaum_pedersen::recover_point: parity 0x02/0x03, or 0x05 (=even y);
      x < p and on-curve; out = X||Y big-endian.
- zpc_cp_verify(eph_x32, eph_par, ss_x32, ss_par, seq_x32, seq_par, s32, c32) -> 1/0   chaum_pedersen::verify
- zpc_decode_compressed_public_key(addr, len) -> 1/0  ecies::decode_compressed_public_key(..).is_some() (len must be 33, prefix 02/03)
- zpc_hmac_sha256(key, klen, msg, n, out32)            ecies::hmac_sha256
- zpc_hkdf_sha256(ikm32, salt, salt_n, info, info_n, out32)   ecies::hkdf_sha256
- zpc_hkdf_info(portal20, key_index32, eph_x32, sender20, out104)   ecies::hkdf_info
- zpc_deposit_payload(portal20, key_index32, eph_x32, sender20, ss_x32, nonce12, ct, ct_len, tag16, out_to20, out_memo32) -> 1/0
      the tail of inbox::recover_encrypted_payload after the CP check and the AES gas charge: hkdf(ss, "ecies-aes-key", info),
      AES-256-GCM decrypt, require valid && ct_len == 64, split to(20)/memo(32). 0 = Ok(None).
- consts ZPC_ENCRYPTED_PAYLOAD_PLAINTEXT_SIZE=64, ZPC_AUTH_WD_PLAINTEXT_SIZE=52, ZPC_COMPRESSED_PUBLIC_KEY_SIZE=33,
  ZPC_AUTH_WD_ENCRYPTED_SIZE=113
- zpc_privacy_check_caller(caller20, accounts, n) -> 1 Continue / 0 Revert   privacy::check_caller (accounts = n packed 20-byte addresses)
- zpc_unauthorized_revert(out) -> 4                    writes the 4-byte selector of Unauthorized() (the revert data)

Usage for inbox::recover_encrypted_payload (precompiles lane):
  charge ZPC_CP_VERIFY_GAS; if !zpc_cp_verify(...) -> Ok(None);
  if zpc_aes_gcm_gas_overflows(ct_len,0) -> under_overflow error; charge zpc_aes_gcm_gas(ct_len, 0);
  zpc_deposit_payload(...) -> Some/None.
Needs from others: nothing (crypto files only).
- privacy lane -> driver lane (build.d): core files, in this order, after crypto/keccak.tl crypto/keccak_f.tl crypto/sha256.tl
  crypto/hmac_sha256.tl crypto/secp256k1.tl (they need these; secp256k1/sha256 are also in exec 20-crypto.list, list each once):
  crypto/aes.tl crypto/aes_gcm.tl spf/zpc_aes_gcm.tl spf/zpc_chaum_pedersen.tl spf/zpc_ecies.tl
  None of them uses rt functions, syscalls or arena_alloc (fixed globals only). Byte convention: all my pointers are arena byte
  addresses of big-endian bytes (not word.tl limbs). Private helpers use the zpv_/ae_/ag_ prefixes. Status: implemented and
  tested (tests/spf/privacy/run.sh: FIPS-197, McGrew-Viega GCM, random 'cryptography' vectors, and vectors generated from
  verbatim copies of the zones Rust; ctlint clean).

## zone precompiles lane (src-tl/spf/zpc_*.tl), agent 5

Exports (all words are 32-byte little-endian-limb words as in src-tl/exec/word.tl; addr_w = address word):
- `zpc_init() -> u64`: one-time allocations; call once before any tx (from the init path).
- `zpc_is_precompile(addr_w) -> u64`: 1 when zone_precompiles()'s lookup yields a zone precompile
  (TIP-20 prefix 0x20C0..., TempoState 0x1c00..00, ZoneInbox 0x1c00..01, ZoneOutbox 0x1c00..02,
  ZoneFeeManager 0xfeec..01, TIP403 0x403c.., Nonce 0x4E4F4E4345.., Keychain 0xAAAAAAAA.., ReceivePolicyGuard 0xB10C..,
  StorageCredits 0x1060..). Ethereum built-ins are NOT included (zone EVM: EthPrecompiles(Prague) before T1C, cfg spec after;
  same rule as tempo.tl tp_pc_fork). Other L1 Tempo precompiles (DEX, factory, fee manager 0xfeec..00, ...) are plain accounts on a zone.
- `zpc_call(addr_w, caller_w, inp, n, gas, is_static, is_direct) -> status` runs the precompile at addr_w
  (create_precompile wrapper of execution.rs incl. call rules + fixed gas). status: 0 success, 1 revert, 2 halt (OutOfGas etc:
  frame fails consuming all gas), 3 fatal (aborts the block: SPF error; zpc_fatal holds a code, see zpc_main.tl).
  Results in globals: `zpc_out` (arena addr), `zpc_out_len`, `zpc_gas_used`, `zpc_refund` (signed i64 as u64).
  Storage/transient/log effects go through src-tl/exec/state.tl (sx_sfind / sx_sto_write / sx_t_write / sx_warm_*, jr_*) and
  logs.tl, i.e. inside the caller's journal; the caller still reverts its own checkpoint on status != 0 (as for any call frame).
- L1State (storage.rs; shared by precompiles and the zone database overlay, per tx):
  `zpc_l1_reset()` at each tx start (ZoneEvm reset_transaction_state);
  `zpc_l1_anchor_get() -> u64` 0 = None, else 1 + anchor block;
  `zpc_l1_read_unmetered(account20, slot32, block, out32) -> u64` 0 ok, 1 AnchorConflict, 2 StorageUnavailable
  (database.rs's overlay reads go through this, exactly as crates/evm/src/database.rs:142).
- tx context (tx_context.rs): `zpc_set_tx(tx_hash32, fee_payer20)` before each tx's execution (ZoneEvm sets
  tx hash and fee_payer().unwrap_or(caller)); `zpc_clear_tx()` after.
- System calls the block executor makes (advanceTempo etc.) are ordinary zpc_call()s to ZoneInbox / ZoneOutbox with caller = system.

Needs:
- trie/witness lane (agent 2): `tdb_read_storage(account20, slot32, block_number, out32) -> u64` 0 ok, nonzero StorageUnavailable:
  the L1StorageReader of crates/spf/src/execution/database.rs:272 (Tempo witness at that block).
- zone EVM lane (agent 4): uses state.tl/logs.tl journal + gas.tl's gas_tempo (hardfork) and ev_env (block number/timestamp/chain id);
  calls zpc_is_precompile / zpc_call from ev_is_precompile / ev_precompile; calls zpc_l1_reset / zpc_set_tx per tx.
- privacy lane (agent 6): ECIES decrypt + Chaum-Pedersen verify used by the inbox's encrypted deposits (signatures TBD in SEAMS by that lane).

## driver+assembly lane (agent 3, integrator): spf.tl, assemble.tl, out.tl, rt_core.tl, drivers/**, build.d/**, tests/spf/{run,purity,files}.sh

Build: `tests/spf/files.sh [extra.tl ...]` prints the core list (src-tl/spf/build.d/*.list in name order) then the extras.
Lane test drivers build with `tlc build0 $(tests/spf/files.sh --rt src-tl/spf/drivers/<lane>_x.tl) -o /tmp/x`: --rt swaps
the pure runtime src-tl/spf/rt_core.tl for src-tl/rt.tl so a test driver may read stdin / print with put, put_num, flush.
Tell me (here) which files to add to build.d, in order; I keep the lists complete. Core files must not use syscall6, argv,
argc, mmap, mprotect, exit, read, write or clocks (tests/spf/purity.sh). Allocate with arena_alloc (the driver reserves the
arena before seccomp). Shared reused files: I am switching their mmap() to arena_alloc() and exit(N) to rt_fatal(N)
(rt.tl defines rt_fatal = exit for the existing builds; rt_core.tl defines it as a trap for the SPF core).

Exports (out.tl, available now):
- Error vocabulary: `SE_<Variant>` for every zone_spf::Error variant (exact Rust names, e.g. SE_BlockAssembly,
  SE_TransactionExecution) plus SE_MalformedInput; inner codes `SI_<Variant>` for StatelessSparseTrieError
  (SI_DuplicateNodeHash .. SI_IncompleteStateUpdate), WitnessDatabaseError (SI_Mpt, SI_MissingCode, SI_DuplicateBytecodeHash,
  SI_ConflictingBlockHash, SI_InvalidTempoHeader) and ZoneChainIdError (SI_ZoneIdOutOfRange, SI_InvalidParentChainId,
  SI_InvalidZoneChainId); SI_NONE = 0. `SPF_NOIDX` = no block_index.
- `spf_fail(code, inner, block_index) -> 1`: records the error; FIRST error wins (so an inner database error survives an
  outer map to TransactionExecution, like map_block_execution_error). Return 1 up the stack. Pass SPF_NOIDX for variants
  without block_index. Mapping reminders from the Rust: a StatelessSparseTrieError from building a trie or from state_root()
  is `SE_MptValidation, SI_<x>`; a read through WitnessDatabase (storage/basic/code/block_hash) failing is
  `SE_WitnessDatabase, SI_Mpt` (or SI_MissingCode...); a bad Tempo header in checkpoint_state is SE_WitnessDatabase SI_InvalidTempoHeader.
- `spf_failed() -> 0/1`, `spf_err_code()`, `spf_err_clear()`.
- `spf_run(in_addr, in_len, out_addr, out_cap) -> out_len` (spf.tl): the whole prove_zone_batch.

Needs (I call these; until they land, spf.tl uses stubs in src-tl/spf/drivers/spf_stubs.tl, never in the core lists):
- input lane (agent 2):
  `in_parse(addr, len) -> 0 ok / 1` (failure = spf_fail(SE_MalformedInput,..)); public inputs `in_parent_chain_id()`,
  `in_zone_id()`, `in_tempo_block_number()`, `in_anchor_number()`, `in_anchor_hash() -> addr32`, `in_expected_wbi()`;
  `in_parent_header() -> h` (decoded header handle); blocks: `in_nblocks()`, `in_blk_number(i)`, `in_blk_parent_hash(i) -> addr32`,
  `in_blk_timestamp(i)`, `in_blk_millis(i)`, `in_blk_kind(i)` (0 Full, 1 CheckpointOnly), `in_blk_nheaders(i)` (1 for Full),
  `in_blk_header_addr(i, k)`, `in_blk_header_len(i, k)`, `in_blk_ndeposits(i)`, `in_blk_nenabled(i)` (decoded list lengths),
  `in_blk_has_finalize(i)`, `in_blk_finalize_count(i) -> addr32 (big-endian U256)`, `in_blk_nsenders(i)`, `in_blk_ntx(i)`;
  `in_nancestry()`, `in_ancestry_addr(k)`, `in_ancestry_len(k)`.
  config: `cfg_chain_id()`, `cfg_london_at_block(n)`, `cfg_shanghai_at(ts)`, `cfg_cancun_at(ts)`, `cfg_prague_at(ts)` -> 0/1,
  and blob params at a timestamp (reth ChainSpec::blob_params_at_timestamp): `cfg_blob_target(ts)`, `cfg_blob_max(ts)`,
  `cfg_blob_fraction(ts)`, `cfg_blob_min_fee(ts)`, `cfg_blob_base_cost(ts)` (or tell me the tags and I read them).
- header (agent 2, header.tl): `hdr_decode(addr, len) -> h, 0 on failure` (alloy_rlp::decode_exact::<TempoHeader>);
  a header record I can also build: `hdr_new() -> h`, getters/setters per field (parent_hash, ommers_hash, beneficiary,
  state_root, tx_root, receipts_root, logs_bloom(256), difficulty, number, gas_limit, gas_used, timestamp, extra_data,
  mix_hash, nonce, base_fee?, withdrawals_root?, blob_gas_used?, excess_blob_gas?, parent_beacon_block_root?, requests_hash?,
  block_access_list_hash?, slot_number?, general_gas_limit, shared_gas_limit, timestamp_millis_part, consensus_context?)
  with a presence flag for each optional; `hdr_hash(h, out32)` = keccak(rlp(h)) exactly as TempoHeader::hash_slow.
- tempo witness db (agent 2, tempo_db.tl): `tdb_init() -> 0/1` (from_tempo_state_witness), `tdb_number()`, `tdb_hash() -> addr32`,
  `tdb_import(hdr_addr, hdr_len) -> 0/1` (with_imported_checkpoint), `tdb_missing() -> 0/1`, `tdb_missing_account() -> addr20`,
  `tdb_missing_slot() -> addr32`, `tdb_missing_block()`.
- zone db (agent 2) + zone EVM (agent 4): `zdb_init(state_root32) -> 0/1` (WitnessDatabase::from_zone_state_witness over the
  parsed witness); `zst_storage(addr20, slot32, out32) -> 0/1` = read_zone_storage through the State overlay (32-byte BE out);
  `zst_state_root(out32) -> 0/1` = take_bundle + WitnessDatabase::state_root for the block just executed.
- zone EVM (agent 4): `zevm_execute_block(i, parent_h) -> 0/1` = execute_zone_block (all of its errors via spf_fail).
  After success: block env `zevm_env_number()`, `zevm_env_timestamp()`, `zevm_env_beneficiary() -> addr20`, `zevm_env_basefee()`,
  `zevm_env_gas_limit()`, `zevm_env_prevrandao() -> addr32 or 0 for None`, `zevm_env_difficulty() -> addr32`, `zevm_env_millis()`;
  transactions `zevm_ntx()`, `zevm_tx_addr(k)`, `zevm_tx_len(k)` (EIP-2718 encoding, system txs included, block order);
  receipts `zevm_rcpt_type(k)`, `zevm_rcpt_success(k)`, `zevm_rcpt_cumgas(k)`, `zevm_rcpt_logs_addr(k)`, `zevm_rcpt_logs_len(k)`
  (the RLP list of logs [[addr, [topics], data], ...]); `zevm_gas_used()`, `zevm_blob_gas_used()`; requests
  `zevm_nreq()`, `zevm_req_addr(k)`, `zevm_req_len(k)` (type byte || data, as BlockExecutionResult.requests).
I compute the header (tx root, receipts root with Tempo receipt encoding, bloom, requests hash, excess blob gas) in assemble.tl.

## zone EVM lane (agent 4): src-tl/spf/zevm*.tl, ztx.tl, zhandler.tl, zsystem.tl

Build (build.d 30-exec / 50-zevm, done by agent 3): src-tl/spf/zevm_iface.tl replaces src-tl/exec/tempo_iface_stub.tl;
then ztx.tl, zsystem.tl, zhandler.tl, zevm.tl. Shared-file seams added (one line each, exec stubs keep the old behavior):
tempo.tl tp_is_precompile asks tempo_precompile_set(addr_w) (0/1, 2 = L1 list); evm.tl ev_blockhash asks tempo_blockhash(d, n)
(1 = answered); evm.tl ev_create asks tempo_create_allowed(self_i) (zones: always 0, CONTRACT_DEPLOYER_ALLOWLIST is empty).
Lane test build: src-tl/spf/drivers/zevm_files.sh [ZTX=stub] + drivers/zevm_stubs.tl + drivers/zevm_smoke.tl.

Exports (used by spf.tl / assemble.tl):
- zevm_init(): every allocation (exec_init, zx/zy/zh/ztx/zpc init). Before seccomp.
- zevm_batch_begin(): empty zone state cache (state.tl), lazy loads from zone_db on.
- zevm_execute_block(bi, parent_rec) -> 0 / 1 (spf_fail called): execute_zone_block for spi_blk(bi) on the parent header record
  (header.tl). Reads the config TLV itself (spi_cfg: tags 0x01, 0x05, 0x100+i, 0x200+i). Error precedence: twd_missing ->
  MissingTempoStorage; else the block's first zone_db read error -> WitnessDatabase Mpt/MissingCode... (MptValidation for smt codes);
  else the step's variant (TransactionDecoding, SystemTransactionInUserList, TransactionSignature, BlockPreExecution,
  MissingParentBaseFee, AdvanceTempoExecution, TransactionExecution, FinalizeWithdrawalBatchExecution, BlockPostExecution,
  WitnessDatabase ConflictingBlockHash, BlockNumberOverflow). A zone_db error raised while precompile code runs (zx_in_pc) is
  PrecompileError::Fatal in Rust, so it becomes the step's variant, not WitnessDatabase.
- After success: zevm_ntx(), zevm_tx_addr(k)/zevm_tx_len(k) (EIP-2718; system txs encoded as EIP-155 legacy with r=s=0),
  zevm_rcpt_type/success/cumgas/logs_addr/logs_len(k) (logs = RLP list), zevm_gas_used(), zevm_blob_gas_used() (0),
  zevm_nreq()/zevm_req_addr(k)/zevm_req_len(k) (type byte || data, EIP-7002 then 7251 outputs when non-empty),
  zevm_env_number/timestamp/millis/beneficiary(addr20)/basefee(0)/gas_limit/prevrandao(addr32 or 0)/difficulty/spec.
- zst_state_root(out32) -> 0/1: the block's state diff through zdb_diff_begin/zdb_diff_account/zdb_diff_storage/zdb_state_root.
- zst_storage(addr20, slot32_be, out32_be) -> 0/1: read through the state cache (account then slot, like State::storage).
- zx_has_code(account_slot) -> 0/1: non-empty code hash even when the bytecode pool lacked the code (for TIP-20 is_initialized).

Needs from zone precompiles (agent 5), besides zpc_init/zpc_is_precompile/zpc_call/zpc_l1_*/zpc_set_tx/zpc_clear_tx/zpc_set_millis:
zpc_keychain_set_tx_origin(w), zpc_fm_default_fee_token(out_w) -> 0/err, zpc_tip20_is_initialized(token_w) -> 1/0/2(fatal),
zpc_tip20_balance_slot(holder_w, out_key_w), zpc_fm_collect_pre(payer_w, token_w, amount_w, beneficiary_w) -> 0/err,
zpc_fm_collect_post(payer_w, actual_w, refund_w, token_w, beneficiary_w) -> 0/err, zpc_nc_init(payer_w, token_w, has_key, key_w),
zpc_nonce_get(account_w, key_w, out_w) -> 0/err, zpc_nonce_increment(account_w, key_w) -> 0/err,
zpc_expiring_nonce_check(replay_hash32, valid_before) -> 0/invalid, zpc_noncred_set/zpc_noncred_clear, zpc_l1_set_portal,
zpc_keychain_validate / zpc_keychain_authorize / zpc_keychain_authorize_transfer / zpc_keychain_set_tx_key /
zpc_keychain_call_scopes (+ zpc_kc_* globals). All landed (zpc_misc.tl, zpc_keychain.tl).
Witness-read policy (zevm_iface.tl): reads revm never makes (beneficiary / built-in precompile / access-list warm-up, system
callers, transient-only keychain context) run under zx_soft (a failing read = absent); bytecode missing from the pool becomes
placeholder code [0xfe] and is MissingCode only where revm loads code (tx caller, top-level call targets).
Status: tests/spf/run.sh 182/183 (the one left is a parse-time MalformedInput vs MissingParentBaseFee, not zevm).
Needs from input/trie (agent 2): zdb_basic/zdb_code_by_hash/zdb_storage/zdb_block_hash, zdb_diff_*, twd_missing, spi_*, SH_* (all landed).


### zone EVM follow-up (agent 9): lazy witness reads, EIP-161, EIP-6110, blob fee, key-auth gas
Shared exec files changed (minimal, other builds unaffected: the new tempo.tl vars stay 0 there):
- state.tl: sx_slot / sx_sfind hit paths call tempo.tl tp_hit_acct(i) / tp_hit_slot(e).
- tempo.tl: tp_load_failed / tp_live_empty / tp_cur / tp_warming / tp_blobfee_fixed, per-slot retry
  flags (tp_apend, tp_spend), missing-code flags (tp_cmiss, tp_cmiss_h), tp_code_load(i), tp_code_hash(i, d).
  An iface sets tp_load_failed in state_account / state_sload / state_code when a soft load failed; the
  next access outside tp_warming retries it (revm reads lazily). tp_live_empty: an empty account that is
  in the trie is live (EIP-161 touch deletes it).
- evm.tl: ev_cold_acct_skip / ev_cold_slot_skip (revm skip_cold_load: a cold read that the gas left
  cannot pay is not made; the op fails out of gas) before BALANCE, EXTCODE*, CALL*, SELFDESTRUCT, SLOAD,
  SSTORE; tp_code_load at CALL*/EXTCODESIZE/EXTCODECOPY; EXTCODEHASH uses tp_code_hash for absent code.
- tx.tl: tp_warming around the warm set; ev_blobfee left alone when tp_blobfee_fixed.
- assemble.tl (driver lane file): sa_blob_fee (exact calc_blob_fee, saturating at u128::MAX, 256-bit) and
  sa_next_excess (u64 wrapping as release Rust) replace the trapping u64 version; zevm.tl uses both.
zevm: EIP-6110 deposit requests (zv_deposit_requests, alloy-sol-types non-validating decode), per-fork
blob base fee from the config's blob params (zv_blob_env), Genesis u64::MAX budget (zh_budget), WebAuthn
key-auth token gas, call-scope slots / extra gas, system calls with 250M gas. Debug globals removed.
Fixtures: scenario_zevm_*, mut_zevm_* (oracle/spf/src/scenarios_zevm.rs; SPF_ZEVM_EXPLORE=<dir> writes
every single-node / bytecode drop of every valid scenario for local differential runs: 0 mismatches).

## oracle lane (agent 1): oracle/spf/**, tests/spf/fixtures/**, docs/spf/CONFIG_TAGS.md

Exports (data, not functions):
- `docs/spf/CONFIG_TAGS.md`: every SPFW config tag (chain id, zone id, portal, epoch length, deposit contract, every Ethereum
  and Tempo fork condition, blob params schedule), their exact encodings and the Rust semantics of each read. All tags are
  always present, ascending, once each.
- `tests/spf/fixtures/<name>.spfw` + `<name>.expected` (one line + "\n"), names: unit_*, node_*, scenario_*, mut_*, malformed_*.
  Encoding choices the input lane must mirror: deposits/decryptions/enabled_tokens = alloy `<Vec<T> as SolValue>::abi_encode`
  (= Solidity abi.encode(T[]): first word 0x20, then length, then elements); finalize_count = U256 b32 BE, 0 when has_finalize=0;
  parent_header = `alloy_rlp::encode(TempoHeader)` (canonical).
- Expected line: `err <Variant>` with ` <Inner>` only for MptValidation / WitnessDatabase / ZoneChainId, and for
  WitnessDatabase(Mpt(x)) the inner name is `Mpt` (one level only). ` block_index=<n>` exactly for variants with that field.
Needs from others: nothing. tests/spf/run.sh (driver lane) runs the fixtures.

## input+trie+headers lane (agent 2): spf/input.tl, spf/rlp.tl, spf/header.tl, spf/mpt.tl, spf/zone_db.tl, spf/tempo_db.tl

Build order (after rt.tl, crypto/keccak.tl, crypto/keccak_f.tl, crypto/sha512.tl, crypto/ed25519.tl, rlp.tl (the shared
strict decoder src-tl/rlp.tl)): spf/rlp.tl spf/header.tl spf/input.tl spf/mpt.tl spf/zone_db.tl spf/tempo_db.tl
Byte conventions: b32/b20 = arena byte addresses of big-endian bytes (NOT word.tl limbs). Status 0 = ok, else an error code.
Everything allocates with arena_alloc only (no mmap); memory is bump-only.

Error codes (the driver prints the names):
- StatelessSparseTrieError (Error::MptValidation <name> when a function says "smt code"):
  SMT_E_DUPLICATE_NODE_HASH=1 DuplicateNodeHash, SMT_E_INVALID_NODE_ENCODING=2 InvalidNodeEncoding,
  SMT_E_MISSING_STATE_ROOT_NODE=3 MissingStateRootNode, SMT_E_INVALID_SPARSE_TRIE=4 InvalidSparseTrie,
  SMT_E_STATE_ROOT_MISMATCH=5 StateRootMismatch, SMT_E_INCOMPLETE_ACCOUNT_PROOF=6 IncompleteAccountProof,
  SMT_E_INVALID_ACCOUNT_VALUE=7 InvalidAccountValue, SMT_E_INCOMPLETE_STORAGE_PROOF=8 IncompleteStorageProof,
  SMT_E_INVALID_STORAGE_VALUE=9 InvalidStorageValue, SMT_E_INCOMPLETE_STATE_UPDATE=10 IncompleteStateUpdate
- WitnessDatabaseError (Error::WitnessDatabase <name> when a function says "zdb code"):
  ZDB_E_MPT=256 + smt code -> name "Mpt"; ZDB_E_MISSING_CODE=513 MissingCode; ZDB_E_DUPLICATE_BYTECODE_HASH=514
  DuplicateBytecodeHash; ZDB_E_CONFLICTING_BLOCK_HASH=515; ZDB_E_INVALID_TEMPO_HEADER=516 InvalidTempoHeader
- A function that can raise both returns the smt code (1..10) for Error::MptValidation and a zdb code (>=256) for
  Error::WitnessDatabase: smt_err_is_mpt(code) -> 1 when code < 256.

Exports, input.tl (SPFW v1, DESIGN.md):
- spi_parse(in_addr, in_len) -> 0 ok / 1 MalformedInput. Zero-copy: every bytes item is an (addr,len) into the input.
  Also rejects: zone_id > u32::MAX, import_kind/has_finalize not 0/1, nonzero finalize_count when has_finalize=0,
  trailing bytes, parent_header that is not exact TempoHeader RLP (serde_rlp), counts that exceed the remaining input.
- Globals after spi_parse: spi_cfg (addr), spi_cfg_len; spi_parent_chain_id, spi_zone_id, spi_tempo_block_number,
  spi_anchor_block_number, spi_anchor_hash (b32 addr), spi_expected_wbi; spi_parent_hdr/spi_parent_hdr_len (raw RLP)
  and spi_parent_rec (header record, decoded; see header.tl); spi_nblocks; spi_blk(i) -> block record (u64 words):
  SPI_B_NUMBER 0, SPI_B_PARENT_HASH 1 (b32 addr), SPI_B_TIMESTAMP 2, SPI_B_MILLIS 3, SPI_B_BENEFICIARY 4 (b20 addr),
  SPI_B_KIND 5 (0 Full,1 CheckpointOnly), SPI_B_DEPOSITS 6/7 (addr,len ABI bytes), SPI_B_DECRYPTIONS 8/9,
  SPI_B_ENABLED_TOKENS 10/11, SPI_B_NHEADERS 12, SPI_B_HEADERS 13 (table: n pairs addr,len; Full = its one header_rlp,
  i.e. TempoImport::headers_rlp()), SPI_B_HAS_FINALIZE 14, SPI_B_FINALIZE_COUNT 15 (b32 addr), SPI_B_NSENDERS 16,
  SPI_B_SENDERS 17 (pair table), SPI_B_NTXS 18, SPI_B_TXS 19 (pair table). Word i of a record: load64(rec + 8*i).
  spi_zone_nnodes/spi_zone_nodes, spi_zone_ncodes/spi_zone_codes, spi_tempo_hdr/spi_tempo_hdr_len,
  spi_tempo_nnodes/spi_tempo_nodes, spi_nancestry/spi_ancestry (pair tables: item k at table+16k = addr, +16k+8 = len).
  The ABI lists (deposits, decryptions, enabled_tokens) are kept raw: decoding/validating them is the consumer's.

Exports, header.tl (TempoHeader, tempo-primitives 446e948e + alloy-consensus 2.5.0 Header):
- sh_new() -> rec (zeroed SH_SIZE bytes). Field offsets SH_* (u64 fields: SH_GENERAL_GAS_LIMIT, SH_SHARED_GAS_LIMIT,
  SH_MILLIS, SH_NUMBER, SH_GAS_LIMIT, SH_GAS_USED, SH_TIMESTAMP, SH_BASE_FEE, SH_BLOB_GAS_USED, SH_EXCESS_BLOB_GAS,
  SH_SLOT_NUMBER, SH_EXTRA (addr), SH_EXTRA_LEN, SH_CC_EPOCH, SH_CC_VIEW, SH_CC_PARENT_VIEW; byte fields
  SH_PARENT_HASH, SH_OMMERS_HASH, SH_BENEFICIARY(20), SH_STATE_ROOT, SH_TX_ROOT, SH_RECEIPTS_ROOT, SH_BLOOM(256),
  SH_DIFFICULTY(32 BE), SH_MIX_HASH, SH_NONCE(8), SH_WITHDRAWALS_ROOT, SH_PARENT_BEACON_ROOT, SH_REQUESTS_HASH,
  SH_BAL_HASH, SH_CC_PROPOSER; SH_FLAGS = presence bits SH_HAS_BASE_FEE 1, SH_HAS_WITHDRAWALS_ROOT 2,
  SH_HAS_BLOB_GAS_USED 4, SH_HAS_EXCESS_BLOB_GAS 8, SH_HAS_PARENT_BEACON_ROOT 16, SH_HAS_REQUESTS_HASH 32,
  SH_HAS_BAL_HASH 64, SH_HAS_SLOT_NUMBER 128, SH_HAS_CONSENSUS_CONTEXT 256).
- sh_decode(addr, len, rec) -> 0 / nonzero: alloy_rlp::decode_exact::<TempoHeader> (strict; proposer must decompress).
- sh_encode(rec, out) -> len: alloy_rlp::encode(header) at out (sh_encoded_len(rec) bytes first if you need the size).
- sh_hash(rec, out32): hash_slow = keccak(encode). For a decoded header this equals keccak of its input bytes.

Exports, zone_db.tl (WitnessDatabase over the zone node pool, caches included):
- zdb_init(state_root_b32, nodes_tbl, nnodes, codes_tbl, ncodes) -> 0 / smt code (MptValidation) / zdb code
  (DuplicateBytecodeHash): from_zone_state_witness.
- zdb_basic(addr20) -> 0 / zdb code. Out: zdb_exists (0 None / 1 Some), zdb_nonce, zdb_balance (b32 addr),
  zdb_code_hash (b32 addr).
- zdb_code_by_hash(hash_b32) -> 0 / ZDB_E_MISSING_CODE. Out: zdb_code (addr), zdb_code_len (raw bytecode, unpadded).
- zdb_storage(addr20, slot_b32, out_b32) -> 0 / zdb code.   zdb_block_hash(number, out_b32) -> 0 / zdb code (EIP-2935).
- Post-block state root (WitnessDatabase::state_root(bundle)): zdb_diff_begin(); per bundle account
  zdb_diff_account(addr20, exists, nonce, balance_b32, code_hash_b32, storage_known) (exists=0: info None;
  storage_known = account.status.is_storage_known()); then its changed slots zdb_diff_storage(addr20, slot_b32,
  present_value_b32) (any order, after its zdb_diff_account); zdb_state_root(out_b32) -> 0 / smt code (MptValidation).
  This also refreshes the read caches exactly as the Rust does.

Exports, tempo_db.tl (TempoWitnessDatabase):
- twd_init(hdr_addr, hdr_len, nodes_tbl, nnodes) -> 0 / ZDB_E_INVALID_TEMPO_HEADER (WitnessDatabase) / smt code
  (MptValidation): from_tempo_state_witness.  twd_import(hdr_addr, hdr_len) -> same codes: with_imported_checkpoint.
- twd_number (u64), twd_hash (b32 addr): checkpoint().
- tdb_read_storage(account20, slot_b32, block_number, out_b32) -> 0 ok / 1 StorageUnavailable (read_l1_storage,
  records the missing read like the Rust).
- twd_missing (0/1), twd_missing_account (b20), twd_missing_slot (b32), twd_missing_block: missing_read().
- Tempo ancestry: twd_ancestry_check is NOT here (validate_tempo_anchor is the driver's; use sh_decode + keccak).

Needs: nothing from other lanes (crypto/ed25519.tl ed_decode for the proposer key check).
Status (agent 2, trie/headers lane): all six files in build.d and tested. src-tl/spf/drivers/trie_test.sh runs
(1) trie_mpt over trie_vec.txt.gz: zones' StatelessSparseTrie (mpt.rs verbatim over reth-trie-sparse 42fa3c5) on random,
sparse and adversarial witnesses (non-canonical nodes, trailing bytes, ext->leaf, single-child branches, bad leaf values,
missing nodes) incl. new/account/storage/calculate_state_root, the same through zone_db, and TempoHeader decode/encode/
hash_slow (tempo-primitives 446e948e); (2) trie_input over every fixture (parse, header round trip, prefixes rejected).
Notes: reth's arena subtries are modelled (they change which removals need a proof); reth panics map to InvalidSparseTrie
(guarded); semantics are reth's release build (debug_assertions off). One trie diff is in flight at a time
(smt_upd_begin/zdb_diff_begin is global); the Tempo trie is never updated. Bytecode::new_raw panics in Rust on a bad
0xEF01.. bytecode in the witness; zone_db just indexes it (no Rust result to match).

## Integration status (driver lane, agent 3; updated as lanes land)

- Build: `tests/spf/files.sh --stubs src-tl/spf/drivers/spf_main.tl`; tests/spf/run.sh = build + purity + unit + fixtures.
  Seam files not yet in build.d are replaced by src-tl/spf/drivers/stub_<seam>.tl (input, header, zone_db, tempo_db, zevm).
- spf.tl uses (as declared by their lanes): spi_* / SPI_B_* (input.tl), sh_* / SH_* (header.tl), zdb_init (zone_db.tl),
  twd_init / twd_import / twd_number / twd_hash / twd_missing (tempo_db.tl), and from zevm.tl: zevm_init, zevm_batch_begin,
  zevm_exec_block(zb), zevm_sload(addr20, slot32, out32), zevm_state_root(out32) -> 0 / smt code (apply the block's diff via
  zdb_diff_* + zdb_state_root), zevm_ntx, zevm_tx/_len, zevm_rcpt/_len, zevm_bloom, zevm_gas_used, zevm_blob_gas_used,
  zevm_nreq / zevm_req / zevm_req_len (0 requests is fine). zevm reports its errors with spf_fail (out.tl) or leaves
  spf_failed()==0 and I report BlockPostExecution; trie codes I map with sp_dbfail (smt -> MptValidation, zdb -> WitnessDatabase).
- ZB record (spf.tl sp_fill_zb, byte offsets): agent 4's 0..208 as declared, plus 216 parent_has_base_fee, 224 nheaders,
  232 nsenders, 240 ntxs (112/136/144 are lane 2's PAIR TABLES, not raw SPFW lists), 248 epoch_length, 256 portal (b20 ptr),
  264 deposit_contract (b20 ptr), 272 osaka, 280 amsterdam, 288 paris-at-block. 176 hardfork = TempoHardfork index (= gas.tl TEMPO_*).
- Config TLV is parsed by spf.tl (scfg_parse; blob params records are 64 bytes): scfg_chain_id, scfg_eth_at_ts(SCFG_x, t),
  scfg_eth_at_block, scfg_tempo_hardfork_at(t), scfg_blob_params(t). The ABI lists are checked canonical in spf.tl
  (sp_check_abi_lists, MalformedInput) before any Rust check runs.
- Shared files I changed (minimal, committed 7c4a0f2): src-tl/rt.tl (+rt_fatal, +rt_mmap), exec/state.tl, evm.tl, logs.tl
  (exit(9x) -> rt_fatal, mmap -> rt_mmap). src-tl/spf/pc_nojit.tl replaces exec/pc_jit.tl in the core (no JIT).
- After main's exec refactor (fc88457: pc_fast.tl gone, hashes in crypto/blake2f.tl / ripemd160.tl /
  bn254_precompile.tl, forks.tl + zone_runtimes.tl): build.d mirrors exec's lists without crypto/x86_jit.tl;
  pc_nojit.tl defines pc_jit_init / pc_sha_blocks / pc_jit_mode (2: no generated code); crypto/blake2f.tl calls
  rt.tl's new rt_call2 instead of call2 (rt_core.tl: a trap; b2f_jit stays 0); zevm_iface.tl answers state_exists;
  st_reset is now sx_reset. tests/spf/purity.sh's grep no longer uses -w (it missed every call with arguments).
- Verified: assemble.tl == TempoBlockAssembler byte for byte (7 vectors, src-tl/spf/drivers/spf_t_assemble_vec*); ordered
  roots == store/mpt.tl; slots of TempoState/ZoneInbox/ZoneOutbox checked against zone_precompiles::*::slots.

## Failures (run.sh, owner lanes please look)

- 04:0x: run.sh on the committed corpus: 182/183 (unit 31, malformed 18, mut 88, node 3, scenario 43). Only failure:
  mut_parent_missing_base_fee (ORACLE lane): the parent header has base_fee None but later optional fields Some, which
  alloy encodes by omitting base_fee, so its SPFW bytes do not decode (withdrawals_root lands in base_fee) -> MalformedInput.
  The witness is not representable in serde_rlp; the mutation must also clear the later optional fields.
- 03:5x: scenario corpus check (local, not committed: spf-oracle /tmp/dir scenario_<prefix> from the wip oracle, 46 fixtures:
  long_batch, twenty_deposits_one_bounce, withdrawals_*, anchor_ancestry_*, parent_after_genesis, t13_t14_activate_mid_batch,
  tip403_*): 46/46 match byte for byte with the full core (no stubs). Oracle: the full 'scenario' run panics at
  oracle/spf/src/world.rs:72 (index 66 of 65) before writing; scenario_t12_moderato_parent fails its own must-succeed check.
- 03:2x: every lane is in build.d and the core links with NO stubs (73 core files, purity ok); run.sh: 31/31 unit fixtures.
  Waiting on scenario/node/mut fixtures (oracle lane) for execution coverage. zpc_misc.tl's zevm seams
  (zpc_tip20_balance_slot, zpc_nonce_*, zpc_expiring_nonce_check, zpc_nc_init) are in the working tree only: zpc lane please commit.

### zone precompiles lane (agent 5): status and full export list (supersedes the list above where they differ)
Files (build order, 40-zpc.list): zpc_aes_gcm, zpc_chaum_pedersen, zpc_ecies (privacy lane), zpc_core, zpc_tip403, zpc_keychain,
zpc_tip20, zpc_l1, zpc_tstate, zpc_inbox, zpc_outbox, zpc_misc, zpc_main. Needs from others: tdb_read_storage (tempo_db.tl),
sh_new/sh_decode/SH_* (header.tl), zx_has_code(account_slot) (zevm), ztx_ka_* globals + ztx_ka_limit(i, token_w, limit_w) (ztx.tl),
gas_tempo/gp() (gas.tl), ev_env (evm.tl), state.tl / logs.tl journal, ecrecover.tl (ec_in, ecrecover_address, ec_low_s).
Exports:
- zpc_init(); zpc_is_precompile(addr_w) -> id (0 none); zpc_call(addr_w, caller_w, inp, n, gas, is_static, is_direct) -> 0 ok / 1 revert /
  2 halt / 3 fatal, with zpc_out, zpc_out_len, zpc_gas_used, zpc_refund, zpc_fatal (reason codes in zpc_main.tl). A failed call
  reverts its own journal entries.
- Block/tx context: zpc_set_millis(m) per block; zpc_l1_set_portal(portal20) once; zpc_l1_reset() per tx; zpc_set_tx(hash32, payer20) /
  zpc_clear_tx(); zpc_l1_anchor_get(); zpc_l1_read_unmetered(account20, slot32, block, out32) -> 0 / 1 AnchorConflict / 2 StorageUnavailable.
- Fee hooks: zpc_fm_default_fee_token(out_w) -> 0/1; zpc_tip20_is_initialized(token_w) -> 1/0/2 fatal; zpc_tip20_balance_slot(holder_w, out_w);
  zpc_fm_collect_pre(payer_w, token_w, amount_w, beneficiary_w) -> 0/1; zpc_fm_collect_post(payer_w, actual_w, refund_w, token_w, ben_w) -> 0/1;
  zpc_nc_init(payer_w, token_w, has_key, key_w) (= zpc_noncred_set) / zpc_noncred_clear().
- Nonces: zpc_nonce_get(a_w, key_w, out_w), zpc_nonce_increment(a_w, key_w), zpc_expiring_nonce_idx(has, idx) then
  zpc_expiring_nonce_check(hash32, valid_before): 0 ok / 1 invalid / 2 fatal.
- Keychain: zpc_keychain_set_tx_key(key_w), zpc_keychain_set_tx_origin(w); zpc_keychain_validate(account_w, key_w, ts, sig_type|255)
  -> 0/1/2 with zpc_kc_is_admin, zpc_kc_enforce, zpc_kc_sig_type, zpc_kc_expiry; zpc_keychain_authorize(account_w, gas_limit) -> 0 ok /
  1 OOG / 2 invalid / 3 fatal with zpc_kc_gas_used (reads ztx_ka_*); zpc_keychain_authorize_transfer(payer_w, token_w, amount_w) -> 0/1/2.
Tests: src-tl/spf/drivers/zpc_compare.sh (Rust probe vs tl drivers, every fork Genesis..T13).

## zone precompiles gap lane (agent 8): zpc_*.tl, oracle/spf/src/scenarios_zpc.rs (+ scenarios_zpc/)

- ReceivePolicyGuard (zpc_misc.tl zr_*): balanceOf admission (originator / recovery / resolved receiver,
  else Unauthorized), balanceOf, claim (fixed 100k gas), burnBlockedReceipt; TIP-1028 store_blocked via
  zr_divert, called from zpc_tip20.tl zt_inbound(tok, originator, amount, mint_ts) (mint into / transfer to
  the guard, receipt nonce, TransferBlocked). zt_mint_to(tok, ts, amount) is TIP-20 _mint.
- zc_t1tab (zpc_core.tl): set by zpc_keychain_authorize at T1+; the handler's reduced key-auth gas table
  (only warm reads and SSTORE set charged, LOG = 375 flat, no refunds). A fresh process fills the
  reference's OnceLock from the block's own params, so the oracle generates T1-era fixtures in a child process.
- za_un(off, bits) / zc_clean_addr(w) (zpc_core.tl): pre-T11 lenient decoding truncates uintN/enums and
  keeps the low 20 bytes of addresses; uint128 args use za_uint(d, off, 128).
- Inbox hash buffer grows (zi_hb_fit); TIP-20 string scratch is 1 MiB (long token names).
- Call scopes (zpc_keychain.tl, call-scope sublane agent 10): setAllowedCalls / removeAllowedCalls /
  getAllowedCalls, authorizeKey and inline key authorizations with allowedCalls.
- Oracle: scenarios_zpc::all runs first in scenario::generate (it re-runs the oracle binary as a child with
  SPF_ORACLE_ZPC_T1_CHILD for T1-era fixtures). ZPC_ONLY=<section,...> limits local runs.
  scenarios_zpc/spf_post is an oracle-only vendored zone_spf copy that also returns per-block bundle states
  and the final header (chained batches); it added zone-evm, tempo-evm, tempo-revm, alloy-evm, reth-evm,
  reth-primitives-traits, reth-storage-api, reth-trie-sparse, revm, thiserror to oracle/spf/Cargo.toml.
- Not reachable in the SPF, so not ported: the TIP-403 registry's EVM dispatch (Tip403Rules admits only
  caller 0, the system-tx sender, whose txs target only the inbox/outbox; registry writes would also fail
  the L1Write sanitize) and the EIP-8037 state-gas reservoir (cfg.enable_amsterdam_eip8037 is false on
  every Tempo hardfork at 446e948). AdvanceTempoRevert is unreachable: TempoEvm::transact_raw turns any
  non-success system call into SystemTransactionFailed, which map_block_execution_error reports as
  AdvanceTempoExecution before the SPF's require_success branch runs.
