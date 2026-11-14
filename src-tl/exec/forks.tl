// tl-exec forks.tl: Tempo's state changes at fork boundaries, run before
// a block's txs (tempo crates/evm/src/block.rs apply_pre_execution_changes,
// f8b31d6): each active fork's precompile gets marker code 0xef
// (deploy_precompile_at_boundary), T10 installs the zone factory
// (deploy_zone_factory_at_boundary: 0xef + slot 0 config at 0x5AF2.., and
// the portal implementation / verifier / messenger runtimes), and from T13
// the newest live Zone runtime set is installed (upgrade_zone_runtimes)
// unless the chain's genesis fork already runs that set.
// Works only through the node/iface.tl state calls (state_account,
// state_set_code, state_set_account, state_sstore), so exec builds test it
// on tempo_iface_stub.tl's table (drivers/tempotest.tl) and node builds run
// it from node_adapter.tl. The caller decides whether absence is
// authoritative (node_adapter's na_full_state). Prefix fk_.

@range(140737488355328) var fk_a: u64;        // addr20 (32 bytes)
@range(140737488355328) var fk_bal: u64;      // 32
@range(140737488355328) var fk_ch: u64;       // code hash, 32
@range(140737488355328) var fk_h: u64;        // 32
@range(140737488355328) var fk_k: u64;        // slot key, 32
@range(140737488355328) var fk_v: u64;        // slot value, 32
@range(140737488355328) var fk_code: u64;     // ZR_MAX bytes

fn fk_init() -> u64 {
    fk_a = arena_alloc(32);
    fk_bal = arena_alloc(32);
    fk_ch = arena_alloc(32);
    fk_h = arena_alloc(32);
    fk_k = arena_alloc(32);
    fk_v = arena_alloc(32);
    fk_code = arena_alloc(ZR_MAX);
    return 0;
}

fn fk_zero(d: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 64 {
        store8(d + i, 0);
        i = i + 1;
    }
    return 0;
}

// fk_a := the address whose first nb bytes are the big-endian hex digits of
// pre, left-aligned (0x51653 with nb 3 is 51 65 30), last byte lastb.
fn fk_addr(pre: u64, nb: u64, lastb: u64) -> u64 {
    fk_zero(fk_a, 32);
    let digits = 0;
    let t = pre;
    while t != 0 fuel 16 {
        digits = digits + 1;
        t = t >> 4;
    }
    let v = pre << (4 * (2 * nb - digits));
    let i = 0;
    while i < nb fuel 8 {
        store8(fk_a + i, (v >> (8 * (nb - 1 - i))) & 255);
        i = i + 1;
    }
    store8(fk_a + 19, lastb);
    return fk_a;
}

// 1 when the 32 bytes at ch are keccak256("").
fn fk_empty(ch: u64) -> u64 {
    return tp_empty_hash_at(ch);
}

fn fk_eq32(a: u64, b: u64) -> u64 {
    let i = 0;
    while i < 32 fuel 32 {
        if load8(a + i) != load8(b + i) {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

// deploy_precompile_at_boundary: an account at fk_a whose code is empty gets
// code 0xef, nonce and balance kept; with slot = 1 also slot fk_k := fk_v.
// Returns 1 when it deployed.
fn fk_deploy(slot: u64) -> u64 {
    if state_account(fk_a, fk_bal, fk_ch) != IF_OK {
        return 0;
    }
    if fk_empty(fk_ch) == 0 {
        return 0;
    }
    let nonce = if_nonce;
    store8(fk_code, 0xef);
    state_set_code(fk_a, fk_code, 1);
    keccak256(fk_code, 1, fk_ch);
    state_set_account(fk_a, nonce, fk_bal, fk_ch);
    if slot == 1 {
        state_sstore(fk_a, fk_k, fk_v);
    }
    return 1;
}

fn fk_marker(fork: u64, at: u64, pre: u64, nb: u64, lastb: u64) -> u64 {
    if fork < at {
        return 0;
    }
    fk_addr(pre, nb, lastb);
    return fk_deploy(0);
}

fn fk_hexval(c: u64) -> u64 {
    if c >= 97 {
        return c - 87;
    }
    if c >= 65 {
        return c - 55;
    }
    return c - 48;
}

// Runtime id's bytes and code hash, decoded and hashed once (every block
// from T13 checks the live set: about 26 KB of hex and its keccak).
const FK_NRT = 8;
var fk_rt_code: [u64; FK_NRT];
var fk_rt_hash: [u64; FK_NRT];

fn fk_runtime(id: u64) -> u64 {
    if fk_rt_code[id] == 0 {
        let n = zr_len(id);
        let c = arena_alloc(n + 8);
        let i = 0;
        while i < n fuel ZR_MAX {
            store8(c + i, fk_hexval(zr_hex(id, 2 * i)) * 16 + fk_hexval(zr_hex(id, 2 * i + 1)));
            i = i + 1;
        }
        let h = arena_alloc(32);
        keccak256(c, n, h);
        fk_rt_hash[id] = h;
        fk_rt_code[id] = c;
    }
    return fk_rt_code[id];
}

// install_zone_runtimes for one account: fk_a gets runtime id unless its
// code hash already matches (storage, nonce and balance kept).
fn fk_install(pre: u64, id: u64) -> u64 {
    fk_addr(pre, 2, 0);
    let n = zr_len(id);
    let code = fk_runtime(id);
    let h = fk_rt_hash[id];
    if state_account(fk_a, fk_bal, fk_ch) != IF_OK {
        return 0;
    }
    if fk_eq32(fk_ch, h) == 1 {
        return 0;
    }
    let nonce = if_nonce;
    state_set_code(fk_a, code, n);
    state_set_account(fk_a, nonce, fk_bal, h);
    return 1;
}

// Portal implementation 0x5AD1.., verifier 0x5A56.., messenger 0x5A4D...
fn fk_install_set(portal: u64, verifier: u64, messenger: u64) -> u64 {
    fk_install(0x5ad1, portal);
    fk_install(0x5a56, verifier);
    fk_install(0x5a4d, messenger);
    return 0;
}

// zone_runtime_fork: the fork whose Zone runtimes are live, 0 before T13.
@total fn fk_runtime_fork(fork: u64) -> u64 {
    if fork >= TEMPO_T15 {
        return TEMPO_T15;
    }
    if fork >= TEMPO_T14 {
        return TEMPO_T14;
    }
    if fork >= TEMPO_T13 {
        return TEMPO_T13;
    }
    return 0;
}

// INITIAL_FACTORY_OWNER
var fk_owner_hex: [u8; 40] = "af571fd4b3ad43a5807a5e58bfb25ea1ab327a14";

// deploy_zone_factory_at_boundary: once, when ZONE_FACTORY 0x5AF2.. has no
// code: 0xef with slot 0 := initial_zone_factory_config (1 | owner << 32),
// then the T10 runtime set.
fn fk_zone_factory() -> u64 {
    fk_zero(fk_k, 32);
    fk_zero(fk_v, 32);
    let i = 0;
    while i < 20 fuel 20 {
        store8(fk_v + 8 + i, fk_hexval(fk_owner_hex[2 * i]) * 16 + fk_hexval(fk_owner_hex[2 * i + 1]));
        i = i + 1;
    }
    store8(fk_v + 31, 1);
    fk_addr(0x5af2, 2, 0);
    if fk_deploy(1) == 0 {
        return 0;
    }
    fk_install_set(ZR_PORTAL_T10, ZR_VERIFIER_T10, ZR_MESSENGER_T10);
    return 1;
}

// Every fork-boundary write for a block running Tempo fork 'fork' (TEMPO_x)
// on a chain whose genesis runs 'genesis' (TEMPO_x; 0 when unknown, which
// treats the genesis as pre-T13).
fn tempo_fork_markers(fork: u64, genesis: u64) -> u64 {
    fk_marker(fork, TEMPO_T2, 0xcccccccc, 4, 1);  // VALIDATOR_CONFIG_V2 0xCCCCCCCC..01
    fk_marker(fork, TEMPO_T3, 0x51653, 3, 0);     // SIGNATURE_VERIFIER 0x51653000..
    fk_marker(fork, TEMPO_T3, 0xfdc0, 2, 0);      // ADDRESS_REGISTRY 0xFDC0..
    fk_marker(fork, TEMPO_T5, 0x4d505, 3, 0);     // TIP20_CHANNEL_RESERVE 0x4D505000..
    fk_marker(fork, TEMPO_T6, 0xb10c, 2, 0);      // RECEIVE_POLICY_GUARD 0xB10C..
    fk_marker(fork, TEMPO_T7, 0x1060, 2, 0);      // STORAGE_CREDITS 0x1060..
    fk_marker(fork, TEMPO_T8, 0xc077e, 3, 0);     // CURRENT_COMMITTEE 0xC077E000..
    if fork >= TEMPO_T10 {
        fk_zone_factory();
    }
    fk_marker(fork, TEMPO_T14, 0xaacc, 2, 0);     // CONFIGURABLE_ACCOUNT 0xAACC..
    let rf = fk_runtime_fork(fork);
    if rf != 0 && rf != fk_runtime_fork(genesis) {
        if rf == TEMPO_T15 {
            fk_install_set(ZR_PORTAL_T15, ZR_VERIFIER_T13, ZR_MESSENGER_T13);
        } else {
            if rf == TEMPO_T14 {
                fk_install_set(ZR_PORTAL_T14, ZR_VERIFIER_T13, ZR_MESSENGER_T13);
            } else {
                fk_install_set(ZR_PORTAL_T13, ZR_VERIFIER_T13, ZR_MESSENGER_T13);
            }
        }
    }
    return 0;
}
@legacy;
