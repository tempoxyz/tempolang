// Prestate-backed state for the replay follower (node lane): implements the
// state_* hooks of node/iface.tl over the accounts and slots a block reads,
// as Tempo's own node reports them (debug_traceBlockByNumber with the
// prestateTracer, fetched by node/fetch.sh with PRE=1 as A and S lines
// before each block's R line). The table is the state before the block;
// writes go on top with a journal for checkpoints. There is no trie here,
// so state_root answers IF_UNAVAILABLE: this checks execution (gas, receipts,
// logs) block by block without the full state, until tl-store's state
// adapter replaces this file.

const SV_MAXA = 1048576;
const SV_MAXS = 4194304;
const SV_MAXJ = 4194304;
const SV_NONE = 18446744073709551615;
const SVJ_ACCT = 1;   // account fields changed: old values saved
const SVJ_NEWA = 2;   // account appended
const SVJ_SLOT = 3;   // slot changed: old value saved
const SVJ_NEWS = 4;   // slot appended
const SVJ_FLAG = 5;   // existence flags changed: old sv_st | sv_wiped << 8 saved
const SVJ_CC = 6;     // config commitment changed: old sv_cc in sj_w1, old sv_ccw in sj_nonce
const SVS_PARENT = 0; // sv_st: as in the prestate
const SVS_LIVE = 1;   // sv_st: written or created this block
const SVS_GONE = 2;   // sv_st: destroyed this block and not recreated

var sv_ready: u64;
@capacity(SV_MAXA, drop) var sv_n: u64;
var sv_addr: u64;      // 20 per account
var sv_bal: u64;       // 32 per account
var sv_ch: u64;        // 32 per account
var sv_cc: u64;        // 32 per account: config commitment written this block (sv_ccw)
var sv_ccw: [u8; SV_MAXA];
var sv_zero32: u64;
var sv_nonce: [Nonce; SV_MAXA];
var sv_code: [u64; SV_MAXA];
var sv_codelen: [u64; SV_MAXA];
@capacity(SV_MAXS, drop) var ss_n: u64;
var ss_acct: [u64; SV_MAXS];
var ss_key: u64;       // 32 per slot
var ss_val: u64;       // 32 per slot
@capacity(SV_MAXJ, drop) var sj_n: u64;
var sj_kind: [u64; SV_MAXJ];
var sj_idx: [u64; SV_MAXJ];
var sj_nonce: [Nonce; SV_MAXJ];
var sj_code: [u64; SV_MAXJ];
var sj_codelen: [u64; SV_MAXJ];
var sj_w1: u64;        // 32 per entry: old balance or old slot value
var sj_w2: u64;        // 32 per entry: old code hash
var sv_empty_ch: u64;  // keccak("")
var sv_loading: u64;
var sv_st: [u8; SV_MAXA];     // SVS_*
var sv_wiped: [u8; SV_MAXA];  // destroyed this block: prestate storage discarded

fn sv_init() -> u64 {
    if sv_ready == 1 {
        return 0;
    }
    sv_addr = arena_alloc(SV_MAXA * 20);
    sv_bal = arena_alloc(SV_MAXA * 32);
    sv_ch = arena_alloc(SV_MAXA * 32);
    sv_cc = arena_alloc(SV_MAXA * 32);
    sv_zero32 = arena_alloc(32);
    sv_zero(sv_zero32, 32);
    ss_key = arena_alloc(SV_MAXS * 32);
    ss_val = arena_alloc(SV_MAXS * 32);
    sj_w1 = arena_alloc(SV_MAXJ * 32);
    sj_w2 = arena_alloc(SV_MAXJ * 32);
    sv_empty_ch = arena_alloc(32);
    keccak256(sv_empty_ch, 0, sv_empty_ch);
    sv_ready = 1;
    return 0;
}

fn sv_zero(a: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 4096 {
        store8(a + i, 0);
        i = i + 1;
    }
    return 0;
}

fn sv_find(addr20: u64) -> u64 {
    let i = 0;
    while i < sv_n fuel SV_MAXA {
        if mem_eq(sv_addr + i * 20, addr20, 20) == 1 {
            return i;
        }
        i = i + 1;
    }
    return SV_NONE;
}

fn sj_push(kind: u64, idx: u64) -> u64 {
    if sv_loading == 1 {
        return 0;
    }
    if sj_n >= SV_MAXJ {
        // Journal full: the last entry is the sink (the block is U_CAP).
        cap_hit(CAP_JOURNAL);
        sj_n = SV_MAXJ - 1;
    }
    sj_kind[sj_n] = kind;
    sj_idx[sj_n] = idx;
    sj_n = sj_n + 1;
    return sj_n - 1;
}

fn sv_add(addr20: u64) -> u64 {
    if sv_n >= SV_MAXA {
        // Account table full: the last entry is the sink (the block is U_CAP).
        cap_hit(CAP_ACCOUNTS);
        sv_n = SV_MAXA - 1;
    }
    let i = sv_n;
    mem_copy(sv_addr + i * 20, addr20, 20);
    sv_zero(sv_bal + i * 32, 32);
    mem_copy(sv_ch + i * 32, sv_empty_ch, 32);
    sv_nonce[i] = 0;
    sv_code[i] = 0;
    sv_codelen[i] = 0;
    sv_st[i] = SVS_PARENT;
    sv_wiped[i] = 0;
    sv_ccw[i] = 0;
    sv_n = sv_n + 1;
    sj_push(SVJ_NEWA, i);
    return i;
}

fn sv_get(addr20: u64) -> u64 {
    let i = sv_find(addr20);
    if i == SV_NONE {
        return sv_add(addr20);
    }
    return i;
}

// Saves account i's fields in the journal before a change.
fn sv_save(i: u64) -> u64 {
    if sv_loading == 1 {
        return 0;
    }
    let j = sj_push(SVJ_ACCT, i);
    sj_nonce[j] = sv_nonce[i];
    sj_code[j] = sv_code[i];
    sj_codelen[j] = sv_codelen[i];
    mem_copy(sj_w1 + j * 32, sv_bal + i * 32, 32);
    mem_copy(sj_w2 + j * 32, sv_ch + i * 32, 32);
    return 0;
}

fn sv_flag(i: u64, st: u64, wiped: u64) -> u64 {
    if sv_st[i] == st && sv_wiped[i] == wiped {
        return 0;
    }
    if sv_loading == 0 {
        let j = sj_push(SVJ_FLAG, i);
        sj_nonce[j] = sv_st[i] | (sv_wiped[i] << 8);
    }
    sv_st[i] = st;
    sv_wiped[i] = wiped;
    return 0;
}

fn sv_live(i: u64) -> u64 {
    if sv_st[i] != SVS_LIVE {
        sv_flag(i, SVS_LIVE, sv_wiped[i]);
    }
    return 0;
}

fn sv_nz(p: u64) -> u64 {
    let k = 0;
    while k < 32 fuel 32 {
        if load8(p + k) != 0 {
            return 1;
        }
        k = k + 1;
    }
    return 0;
}

fn ss_find(acct: u64, key32: u64) -> u64 {
    let i = 0;
    while i < ss_n fuel SV_MAXS {
        if ss_acct[i] == acct && mem_eq(ss_key + i * 32, key32, 32) == 1 {
            return i;
        }
        i = i + 1;
    }
    return SV_NONE;
}

// ---- loading the prestate (the import driver calls these) ----

fn prestate_reset() -> u64 {
    sv_init();
    sv_n = 0;
    ss_n = 0;
    sj_n = 0;
    return 0;
}

// The first appearance of an account in a block's trace is its state before
// the block; later ones (after earlier txs) are ignored.
fn prestate_account(addr20: u64, bal32: u64, nonce: Nonce, code: u64, code_len: u64) -> u64 {
    sv_init();
    if sv_find(addr20) != SV_NONE {
        return 0;
    }
    sv_loading = 1;
    let i = sv_add(addr20);
    mem_copy(sv_bal + i * 32, bal32, 32);
    sv_nonce[i] = nonce;
    if code_len > 0 {
        let c = arena_alloc(code_len);
        mem_copy(c, code, code_len);
        sv_code[i] = c;
        sv_codelen[i] = code_len;
        keccak256(c, code_len, sv_ch + i * 32);
    }
    sv_loading = 0;
    return 0;
}

fn prestate_slot(addr20: u64, key32: u64, val32: u64) -> u64 {
    sv_init();
    sv_loading = 1;
    let a = sv_get(addr20);
    if ss_find(a, key32) == SV_NONE {
        if ss_n >= SV_MAXS {
            // Slot table full: the last entry is the sink (the block is U_CAP).
            cap_hit(CAP_SLOTS);
            ss_n = SV_MAXS - 1;
        }
        ss_acct[ss_n] = a;
        mem_copy(ss_key + ss_n * 32, key32, 32);
        mem_copy(ss_val + ss_n * 32, val32, 32);
        ss_n = ss_n + 1;
    }
    sv_loading = 0;
    return 0;
}

// ---- iface.tl state hooks ----

fn bk_state_begin_block(number: u64, parent_root32: u64) -> u64 {
    sv_init();
    sj_n = 0;
    return IF_OK;
}

fn bk_state_account(addr20: u64, bal32: u64, codehash32: u64) -> u64 {
    sv_init();
    let i = sv_find(addr20);
    if i == SV_NONE {
        if_nonce = 0;
        sv_zero(bal32, 32);
        mem_copy(codehash32, sv_empty_ch, 32);
        return IF_OK;
    }
    if_nonce = sv_nonce[i];
    mem_copy(bal32, sv_bal + i * 32, 32);
    mem_copy(codehash32, sv_ch + i * 32, 32);
    return IF_OK;
}

fn bk_state_set_account(addr20: u64, nonce: Nonce, bal32: u64, codehash32: u64) -> u64 {
    sv_init();
    let i = sv_get(addr20);
    sv_save(i);
    sv_live(i);
    sv_nonce[i] = nonce;
    mem_copy(sv_bal + i * 32, bal32, 32);
    mem_copy(sv_ch + i * 32, codehash32, 32);
    return IF_OK;
}

fn bk_state_sload(addr20: u64, slot32: u64, out32: u64) -> u64 {
    sv_init();
    let a = sv_find(addr20);
    if a != SV_NONE {
        let s = ss_find(a, slot32);
        if s != SV_NONE {
            mem_copy(out32, ss_val + s * 32, 32);
            return IF_OK;
        }
    }
    sv_zero(out32, 32);
    return IF_OK;
}

fn bk_state_sstore(addr20: u64, slot32: u64, val32: u64) -> u64 {
    sv_init();
    let a = sv_get(addr20);
    sv_live(a);
    let s = ss_find(a, slot32);
    if s == SV_NONE {
        if ss_n >= SV_MAXS {
            // Slot table full: the last entry is the sink (the block is U_CAP).
            cap_hit(CAP_SLOTS);
            ss_n = SV_MAXS - 1;
        }
        s = ss_n;
        ss_acct[s] = a;
        mem_copy(ss_key + s * 32, slot32, 32);
        sv_zero(ss_val + s * 32, 32);
        ss_n = ss_n + 1;
        sj_push(SVJ_NEWS, s);
    } else {
        let j = sj_push(SVJ_SLOT, s);
        mem_copy(sj_w1 + j * 32, ss_val + s * 32, 32);
    }
    mem_copy(ss_val + s * 32, val32, 32);
    return IF_OK;
}

// The write-back's trie-key offer (exec/tempo.tl tp_hk): not taken here
// (0, so the write-back stops hashing ahead).
@total @span(k32, 32, h32, 32) fn bk_state_hslot_offer(k32: u64, h32: u64) -> u64 {
    return 0;
}

// A coming write's prefetch (node/handler_pm.tl pm_apply): none here.
@total @span(k32, 32) fn bk_state_sprefetch(a: u64, k32: u64, stage: u64) -> u64 {
    return 0;
}

fn bk_state_code(codehash32: u64) -> u64 {
    sv_init();
    if_code = 0;
    if_code_len = 0;
    if mem_eq(codehash32, sv_empty_ch, 32) == 1 {
        return IF_OK;
    }
    let i = 0;
    while i < sv_n fuel SV_MAXA {
        if sv_codelen[i] > 0 && mem_eq(sv_ch + i * 32, codehash32, 32) == 1 {
            if_code = sv_code[i];
            if_code_len = sv_codelen[i];
            return IF_OK;
        }
        i = i + 1;
    }
    return IF_UNAVAILABLE;
}

fn bk_state_set_code(addr20: u64, code: u64, code_len: u64) -> u64 {
    sv_init();
    let i = sv_get(addr20);
    sv_save(i);
    sv_live(i);
    let c = 0;
    if code_len > 0 {
        c = arena_alloc(code_len);
        mem_copy(c, code, code_len);
        keccak256(c, code_len, sv_ch + i * 32);
    } else {
        mem_copy(sv_ch + i * 32, sv_empty_ch, 32);
    }
    sv_code[i] = c;
    sv_codelen[i] = code_len;
    return IF_OK;
}

fn state_checkpoint() -> u64 {
    return sj_n;
}

fn state_revert(cp: u64) -> u64 {
    while sj_n > cp fuel SV_MAXJ {
        sj_n = sj_n - 1;
        let j = sj_n;
        let k = sj_kind[j];
        let i = sj_idx[j];
        if k == SVJ_ACCT {
            sv_nonce[i] = sj_nonce[j];
            sv_code[i] = sj_code[j];
            sv_codelen[i] = sj_codelen[j];
            mem_copy(sv_bal + i * 32, sj_w1 + j * 32, 32);
            mem_copy(sv_ch + i * 32, sj_w2 + j * 32, 32);
        } else if k == SVJ_NEWA {
            if i <= SV_MAXA {
                sv_n = i;
            }
        } else if k == SVJ_SLOT {
            mem_copy(ss_val + i * 32, sj_w1 + j * 32, 32);
        } else if k == SVJ_FLAG {
            sv_st[i] = sj_nonce[j] & 255;
            sv_wiped[i] = (sj_nonce[j] >> 8) & 255;
        } else if k == SVJ_CC {
            mem_copy(sv_cc + i * 32, sj_w1 + j * 32, 32);
            sv_ccw[i] = sj_nonce[j];
        } else {
            if i <= SV_MAXS {
                ss_n = i;
            }
        }
    }
    return IF_OK;
}

// Deletes addr20 and all its storage (journaled); a later write recreates
// it empty. Storage outside the prestate table reads zero anyway here.
fn bk_state_destroy(addr20: u64) -> u64 {
    sv_init();
    let i = sv_get(addr20);
    sv_save(i);
    sv_nonce[i] = 0;
    sv_zero(sv_bal + i * 32, 32);
    mem_copy(sv_ch + i * 32, sv_empty_ch, 32);
    sv_code[i] = 0;
    sv_codelen[i] = 0;
    let s = 0;
    while s < ss_n fuel SV_MAXS {
        if ss_acct[s] == i && sv_nz(ss_val + s * 32) == 1 {
            let j = sj_push(SVJ_SLOT, s);
            mem_copy(sj_w1 + j * 32, ss_val + s * 32, 32);
            sv_zero(ss_val + s * 32, 32);
        }
        s = s + 1;
    }
    sv_flag(i, SVS_GONE, 1);
    sv_set_cc(i, sv_zero32);
    return IF_OK;
}

// Sets account i's config commitment (journaled).
fn sv_set_cc(i: u64, h32: u64) -> u64 {
    if sv_loading == 0 {
        let j = sj_push(SVJ_CC, i);
        mem_copy(sj_w1 + j * 32, sv_cc + i * 32, 32);
        sj_nonce[j] = sv_ccw[i];
    }
    mem_copy(sv_cc + i * 32, h32, 32);
    sv_ccw[i] = 1;
    return 0;
}

// node/iface.tl: the commitment written this block. The prestateTracer's
// A lines carry no account extension, so before T14 (none can exist) it
// is zero and from T14 on a commitment this block did not write is
// unknown (IF_UNAVAILABLE).
fn bk_state_config_commitment(addr20: u64, out32: u64) -> u64 {
    sv_init();
    sv_zero(out32, 32);
    let i = sv_find(addr20);
    if i != SV_NONE && sv_ccw[i] == 1 {
        mem_copy(out32, sv_cc + i * 32, 32);
        return IF_OK;
    }
    if i != SV_NONE && sv_st[i] == SVS_GONE {
        return IF_OK;
    }
    if if_state_hf < IF_HF_T14 {
        return IF_OK;
    }
    return IF_UNAVAILABLE;
}

fn bk_state_set_config_commitment(addr20: u64, h32: u64) -> u64 {
    sv_init();
    let i = sv_get(addr20);
    sv_live(i);
    sv_set_cc(i, h32);
    return IF_OK;
}

// 1 when addr20 exists: written this block, or a non-empty prestate entry
// not destroyed since (the prestate table cannot tell an existing empty
// account from an absent one: those answer 0).
fn bk_state_exists(addr20: u64) -> u64 {
    sv_init();
    let i = sv_find(addr20);
    if i == SV_NONE || sv_st[i] == SVS_GONE {
        return 0;
    }
    if sv_st[i] == SVS_LIVE {
        return 1;
    }
    if sv_nonce[i] != 0 || sv_nz(sv_bal + i * 32) == 1 || mem_eq(sv_ch + i * 32, sv_empty_ch, 32) == 0 {
        return 1;
    }
    return 0;
}

// 1 when a table slot of addr20 is non-zero (the table holds only the
// slots the block touched).
fn bk_state_has_storage(addr20: u64) -> u64 {
    sv_init();
    let i = sv_find(addr20);
    if i == SV_NONE || sv_st[i] == SVS_GONE {
        return 0;
    }
    let s = 0;
    while s < ss_n fuel SV_MAXS {
        if ss_acct[s] == i && sv_nz(ss_val + s * 32) == 1 {
            return 1;
        }
        s = s + 1;
    }
    return 0;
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

fn bk_state_commit() -> u64 {
    sj_n = 0;
    return IF_OK;
}

fn bk_state_abort() -> u64 {
    return state_revert(0);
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
fn ovl_home() -> u64 { return IF_OK; }
fn ovl_head(d32: u64) -> u64 { return IF_OK; }
fn ovl_open(d32: u64) -> u64 { return IF_INVALID; }
fn ovl_seal(d32: u64) -> u64 { return IF_INVALID; }
fn ovl_drop(d32: u64) -> u64 { return IF_INVALID; }
fn ovl_commit(d32: u64) -> u64 { return IF_INVALID; }
@total fn state_nojr(v: u64) -> u64 { return 0; }
fn state_par_settle() -> u64 { return 1; }
fn state_dirty_drop() -> u64 { return 1; }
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
