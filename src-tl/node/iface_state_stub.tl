// Stub state hooks (node/iface.tl documents them). Replaced by tl-store's
// state adapter when it is in the tree.

fn state_begin_block(number: u64, parent_root32: u64) -> u64 {
    return IF_UNAVAILABLE;
}

fn state_account(addr20: u64, bal32: u64, codehash32: u64) -> u64 {
    return IF_UNAVAILABLE;
}

fn state_set_account(addr20: u64, nonce: u64, bal32: u64, codehash32: u64) -> u64 {
    return IF_UNAVAILABLE;
}

fn state_sload(addr20: u64, slot32: u64, out32: u64) -> u64 {
    return IF_UNAVAILABLE;
}

fn state_sstore(addr20: u64, slot32: u64, val32: u64) -> u64 {
    return IF_UNAVAILABLE;
}

// The write-back's trie-key offer (exec/tempo.tl tp_hk): not taken here.
@total @span(k32, 32, h32, 32) fn state_hslot_offer(k32: u64, h32: u64) -> u64 {
    return 0;
}

// A coming write's prefetch (node/handler_pm.tl pm_apply): none here.
@total @span(k32, 32) fn state_sprefetch(a: u64, k32: u64, stage: u64) -> u64 {
    return 0;
}

fn state_code(codehash32: u64) -> u64 {
    return IF_UNAVAILABLE;
}

fn state_set_code(addr20: u64, code: u64, code_len: u64) -> u64 {
    return IF_UNAVAILABLE;
}

fn state_config_commitment(addr20: u64, out32: u64) -> u64 {
    return IF_UNAVAILABLE;
}

fn state_set_config_commitment(addr20: u64, h32: u64) -> u64 {
    return IF_UNAVAILABLE;
}

fn state_destroy(addr20: u64) -> u64 {
    return IF_UNAVAILABLE;
}

// Answers 0/1, not a status (state_account is unavailable here first).
fn state_exists(addr20: u64) -> u64 {
    return 0;
}

fn state_has_storage(addr20: u64) -> u64 {
    return 0;
}

fn state_checkpoint() -> u64 {
    return IF_UNAVAILABLE;
}

fn state_revert(cp: u64) -> u64 {
    return IF_UNAVAILABLE;
}

// No trie pool to keep out of worker forks (store/state.tl state_fork_skip).
fn state_fork_skip(on: u64) -> u64 {
    return 0;
}
fn state_cow_own() -> u64 { return 0; }

// Record hints (store/state.tl state_hint_*): none here, so every read
// probes as before.
fn state_hint_find(addr20: u64, slot32: u64) -> u64 {
    return 0;
}

fn state_hint_set(h: u64) -> u64 {
    return 0;
}

fn state_hint_info(i: u64) -> u64 {
    return 0;
}

fn state_root(out32: u64) -> u64 {
    return IF_UNAVAILABLE;
}

fn state_commit() -> u64 {
    return IF_UNAVAILABLE;
}

fn state_abort() -> u64 {
    return IF_UNAVAILABLE;
}

// Prestate loading (node/state_vec.tl implements it; ignored here).
fn prestate_reset() -> u64 {
    return 0;
}

fn prestate_account(addr20: u64, bal32: u64, nonce: u64, code: u64, code_len: u64) -> u64 {
    return 0;
}

fn prestate_slot(addr20: u64, key32: u64, val32: u64) -> u64 {
    return 0;
}

// Witness trie node line (W): only node/witness.tl + state_store.tl use it.
fn witness_node(p: u64, n: u64) -> u64 {
    return 0;
}

// No candidate overlays on this state (node/state_full.tl keeps them):
// node/voter.tl applies a candidate's ancestors again instead.
@total fn ovl_on() -> u64 { return 0; }
fn ovl_has(d32: u64) -> u64 { return 0; }
@total fn ovl_max() -> u64 { return 0; }
@total fn ovl_nth(i: u64) -> u64 { return 0; }
fn ovl_dump(d32: u64, out: u64, cap: u64) -> u64 { return 18446744073709551615; }
fn ovl_load(p: u64, n: u64) -> u64 { return IF_INVALID; }
fn ovl_mirror(base: u64, cap: u64, w: u64, a: u64, nw: u64) -> u64 { return 0; }
@total fn ovl_mirror_bad() -> u64 { return 1; }
fn ovl_mirror_init() -> u64 { return 0; }
fn state_pool_prefault() -> u64 { return 0; }
fn st_pop_arm() -> u64 { return 0; }
fn st_pop_step() -> u64 { return 0; }
fn ovl_mirror_commits(on: u64) -> u64 { return 0; }
fn ovl_mirror_op(op: u64, d32: u64, par32: u64, num: u64, src: u64, wn: u64) -> u64 { return 0; }
fn ovl_mirror2(base: u64, cap: u64, w: u64, a: u64) -> u64 { return 0; }
@total fn ovl_mirror2_bad() -> u64 { return 1; }
@total fn ovl_mirror2_n() -> u64 { return 0; }
fn ovl_mirror2_op(op: u64, d32: u64, par32: u64, num: u64, src: u64, wn: u64) -> u64 { return 0; }
fn ovl_ws_apply(p: u64, n: u64) -> u64 { return IF_INVALID; }
fn state_dirty_drop() -> u64 { return 1; }
fn ovl_home() -> u64 { return IF_OK; }
fn ovl_head(d32: u64) -> u64 { return IF_OK; }
fn ovl_open(d32: u64) -> u64 { return IF_INVALID; }
fn ovl_seal(d32: u64) -> u64 { return IF_INVALID; }
fn ovl_drop(d32: u64) -> u64 { return IF_INVALID; }
fn ovl_commit(d32: u64) -> u64 { return IF_INVALID; }
@legacy;

// No slots overlay table here (store/state.tl st_q_turn, st_q_step).
fn st_q_turn() -> u64 {
    return 0;
}

// No slots overlay for long-lived forks either (store/state.tl st_x_on).
fn st_x_on() -> u64 {
    return 0;
}

fn st_x_fresh() -> u64 {
    return 0;
}

@total fn st_x_count() -> u64 {
    return 0;
}

@total fn st_nocow_set(on: u64) -> u64 {
    return 0;
}

fn st_q_step(n: u64) -> u64 {
    return 0;
}
