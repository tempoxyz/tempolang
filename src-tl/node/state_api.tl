// The node/iface.tl state calls where nothing traces them: each forwards to
// the linked state backend's bk_state_* (node/state_store.tl over
// node/witness.tl, node/state_vec.tl, or node/state_full.tl over
// store/state.tl's table). Every backend defines the bk_state_* names and
// none defines state_*: a build links exactly one front, this file or
// node/rpc_trace_state.tl (the follower's tracing overlay,
// scripts/node-follow/build.sh). node/sources.sh links it ahead of the
// precompiles and exec so each call inlines (tl0c inlines a small body
// compiled before its caller): the hot path pays no extra call. @legacy
// like the backends it calls (a checked forwarder into them is error 66).

fn state_begin_block(number: u64, parent_root32: u64) -> u64 { return bk_state_begin_block(number, parent_root32); }
fn state_commit() -> u64 { return bk_state_commit(); }
fn state_abort() -> u64 { return bk_state_abort(); }
fn state_account(addr20: u64, bal32: u64, codehash32: u64) -> u64 { return bk_state_account(addr20, bal32, codehash32); }
fn state_set_account(addr20: u64, nonce: Nonce, bal32: u64, codehash32: u64) -> u64 { return bk_state_set_account(addr20, nonce, bal32, codehash32); }
fn state_sload(addr20: u64, slot32: u64, out32: u64) -> u64 { return bk_state_sload(addr20, slot32, out32); }
fn state_sstore(addr20: u64, slot32: u64, val32: u64) -> u64 { return bk_state_sstore(addr20, slot32, val32); }

// The write-back's trie-key offer (exec/tempo.tl tp_hk), to the backend.
@total @span(k32, 32, h32, 32) fn state_hslot_offer(k32: u64, h32: u64) -> u64 { return bk_state_hslot_offer(k32, h32); }
// A coming slot write's prefetch (node/handler_pm.tl pm_apply), to the backend.
@total @span(k32, 32) fn state_sprefetch(a: u64, k32: u64, stage: u64) -> u64 { return bk_state_sprefetch(a, k32, stage); }
fn state_code(codehash32: u64) -> u64 { return bk_state_code(codehash32); }
fn state_set_code(addr20: u64, code: u64, code_len: u64) -> u64 { return bk_state_set_code(addr20, code, code_len); }
fn state_config_commitment(addr20: u64, out32: u64) -> u64 { return bk_state_config_commitment(addr20, out32); }
fn state_set_config_commitment(addr20: u64, h32: u64) -> u64 { return bk_state_set_config_commitment(addr20, h32); }
fn state_exists(addr20: u64) -> u64 { return bk_state_exists(addr20); }
fn state_has_storage(addr20: u64) -> u64 { return bk_state_has_storage(addr20); }
fn state_destroy(addr20: u64) -> u64 { return bk_state_destroy(addr20); }
@legacy;
