// d3pf_front.tl: tests/node/state_disk/build.sh's front for the disk3 state
// driver (in place of node/state_api.tl): every node/iface.tl state call
// forwards to the backend's bk_state_* as there; with TL_V3_PF=1 or 2 (or
// 8, the canary) each block also starts with a prefetch
// (node/state_disk3_pfb.tl's d3_prefetch) of keys drawn from the ones
// drivers/node_state_disk.tl's workload reads and writes: accounts of its
// address pool, slots 0-63 of them and its genesis slots, drawn by a
// generator of this file's own (the workload's draws stay as they are).
// tests/node/state_disk3/run.sh: alike with STATE_FILES=full with the
// prefetch on (a prefetch changes no result), fewer misses than without
// (TL_V3_PF=3 counts them with no prefetch), and the canary caught.
// Never linked into a node. @legacy like the backends it calls.

var dpf_rng: u64;
var dpf_sl: [u8; 32];

fn dpf_rand() -> u64 {
    let x = dpf_rng;
    if x == 0 {
        x = 0x2545F4914F6CDD1D;
    }
    x = x ^ (x << 13);
    x = x ^ (x >> 7);
    x = x ^ (x << 17);
    dpf_rng = x;
    return x;
}

fn dpf_keys() -> u64 {
    v3k_reset();
    let s = bufaddr(dpf_sl);
    let i = 0;
    while i < 48 fuel 48 {
        let a = d_addrs + 20 * (dpf_rand() % D_NADDR);
        v3k_acct(a);
        let j = 0;
        while j < 32 fuel 32 { store8(s + j, 0); j = j + 1; }
        store8(s + 31, dpf_rand() % 64);
        v3k_add(2, a, s);
        if d_gsn > 0 {
            let g = d_gs + 52 * (dpf_rand() % d_gsn);
            v3k_add(2, g, g + 20);
        }
        i = i + 1;
    }
    return d3_prefetch();
}

fn state_begin_block(number: u64, parent_root32: u64) -> u64 {
    let r = bk_state_begin_block(number, parent_root32);
    d3pf_init();
    if r == IF_OK && d3pf_on != 0 && d3pf_on != 3 && d_addrs != 0 {
        dpf_keys();
    }
    if r == IF_OK && d3pf_on != 0 && d3pf_may() == 1 {
        d3pf_tick();
    }
    return r;
}
fn state_commit() -> u64 { return bk_state_commit(); }
fn state_abort() -> u64 { return bk_state_abort(); }
fn state_account(addr20: u64, bal32: u64, codehash32: u64) -> u64 { return bk_state_account(addr20, bal32, codehash32); }
fn state_set_account(addr20: u64, nonce: Nonce, bal32: u64, codehash32: u64) -> u64 { return bk_state_set_account(addr20, nonce, bal32, codehash32); }
fn state_sload(addr20: u64, slot32: u64, out32: u64) -> u64 { return bk_state_sload(addr20, slot32, out32); }
fn state_sstore(addr20: u64, slot32: u64, val32: u64) -> u64 { return bk_state_sstore(addr20, slot32, val32); }

// The write-back's trie-key offer (exec/tempo.tl tp_hk), to the backend.
@total @span(k32, 32, h32, 32) fn state_hslot_offer(k32: u64, h32: u64) -> u64 { return bk_state_hslot_offer(k32, h32); }
fn state_code(codehash32: u64) -> u64 { return bk_state_code(codehash32); }
fn state_set_code(addr20: u64, code: u64, code_len: u64) -> u64 { return bk_state_set_code(addr20, code, code_len); }
fn state_config_commitment(addr20: u64, out32: u64) -> u64 { return bk_state_config_commitment(addr20, out32); }
fn state_set_config_commitment(addr20: u64, h32: u64) -> u64 { return bk_state_set_config_commitment(addr20, h32); }
fn state_exists(addr20: u64) -> u64 { return bk_state_exists(addr20); }
fn state_has_storage(addr20: u64) -> u64 { return bk_state_has_storage(addr20); }
fn state_destroy(addr20: u64) -> u64 { return bk_state_destroy(addr20); }
@legacy;
