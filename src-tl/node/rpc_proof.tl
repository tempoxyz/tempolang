// eth_getProof (EIP-1186) for the follower's RPC (node/rpc.tl dispatches
// it): the account's fields and its Merkle proof in the state trie, and per
// requested storage key its value and proof in the account's storage trie,
// as reth's EthState::get_proof answers them (rpc-eth-api helpers/state.rs).
// The proofs come from the build's state through the pf_* seam:
// node/rpc_proof_full.tl walks the full state's tries (store/state.tl,
// mpt_mem.tl), node/rpc_proof_sparse.tl the witness build's post-state trie
// (node/witness.tl), which holds only the paths the head block's witness
// revealed.
//
// Rules, as reth (default config) has them:
//   - params: address, keys (required array of JsonStorageKey), block
//     (optional, latest). A key is "0x" + 64 hex digits (or 64 digits
//     without the prefix), echoed in that full form, or else a U256 (hex
//     with 0x, decimal without), echoed as a minimal quantity.
//   - more than 1024 keys (DEFAULT_MAX_PROOF_SLOTS): -32602 "storage key
//     count N exceeds limit 1024", before the block is looked at.
//   - the block may be up to PF_WINDOW below the head (rpc.tempo.xyz runs
//     --rpc.eth-proof-window 5000; reth's default is 0). An older one is
//     4444 "distance to target block exceeds maximum proof window"; a
//     number past the head, an unknown hash and "pending" are -32001
//     "block not found: <id>". The seam positions the state at an older
//     block (pf_goto) and back (pf_home); one it cannot reach is "state
//     unavailable".
//   - every node on the key's path is in the proof, root first, the last
//     one where the path ends or leaves the trie (alloy-trie's proof
//     retainer keeps embedded nodes too). An absent account reads nonce 0,
//     balance 0, code hash and storage hash zero, and its slots have empty
//     proofs.
// The seam answers 2 (unavailable) for a path that leaves what the build
// holds; the request is then -32000 "state unavailable".

const PF_MAXK = 1024;
const PF_WINDOW = 5000;

var rn_getProof: [u8; 16] = "eth_getProof";
var rk_pf_address: [u8; 8] = "address";
var rk_pf_balance: [u8; 8] = "balance";
var rk_pf_codeHash: [u8; 16] = "codeHash";
var rk_pf_nonce: [u8; 8] = "nonce";
var rk_pf_storageHash: [u8; 16] = "storageHash";
var rk_pf_accountProof: [u8; 16] = "accountProof";
var rk_pf_storageProof: [u8; 16] = "storageProof";
var rk_pf_key: [u8; 4] = "key";
var rk_pf_value: [u8; 8] = "value";
var rk_pf_proof: [u8; 8] = "proof";
var rm_pf_window: [u8; 56] = "distance to target block exceeds maximum proof window";
var rm_pf_count: [u8; 24] = "storage key count ";
var rm_pf_limit: [u8; 24] = " exceeds limit 1024";
var rm_pf_nf: [u8; 24] = "block not found: ";
var rm_pf_hash: [u8; 8] = "hash ";
var rm_pf_pending: [u8; 8] = "pending";

var pf_keys: u64;            // PF_MAXK x 32: the keys as words
var pf_kfull: [u8; PF_MAXK]; // 1: echoed as 32 bytes, else as a quantity
var pf_nk: u64;
var pf_msg: u64;             // 256: error messages built here
var pf_dd: [u8; 24];
var pf_at: u64;              // the block asked for (pf_block)
var pf_n_old: u64;           // answers at an older block (stats)
var pf_addr: [u8; 32];
var pf_val: [u8; 32];
// filled by the seam's pf_account
var pf_nonce: u64;
var pf_bal: [u8; 32];
var pf_ch: [u8; 32];
var pf_sroot: [u8; 32];

@total fn pf_buf_init() -> u64 {
    if pf_keys == 0 {
        pf_keys = nd_mmap(32 * PF_MAXK);
        pf_msg = nd_alloc(256);
    }
    return 0;
}

// Appends the zero-terminated literal s at pf_msg + n; returns the new length.
fn pf_cat(n: u64, s: u64) -> u64 {
    let i = 0;
    while load8(s + i) != 0 && n < 250 fuel 256 {
        store8(pf_msg + n, load8(s + i));
        n = n + 1;
        i = i + 1;
    }
    return n;
}

fn pf_cat_dec(n: u64, v: u64) -> u64 {
    let k = 0;
    if v == 0 {
        store8(pf_msg + n, '0');
        return n + 1;
    }
    while v > 0 fuel 24 {
        pf_dd[k] = '0' + v % 10;
        v = v / 10;
        k = k + 1;
    }
    while k > 0 fuel 24 {
        k = k - 1;
        store8(pf_msg + n, pf_dd[k]);
        n = n + 1;
    }
    return n;
}

@total @pre(d <= 15) fn pf_nibc(d: u64) -> u64 {
    if d < 10 {
        return '0' + d;
    }
    return 'a' + d - 10;
}

// "0x" + minimal hex of v.
fn pf_cat_qty(n: u64, v: u64) -> u64 {
    store8(pf_msg + n, '0');
    store8(pf_msg + n + 1, 'x');
    n = n + 2;
    let s = 60;
    while s > 0 && ((v >> s) & 15) == 0 fuel 16 {
        s = s - 4;
    }
    while 1 fuel 17 {
        store8(pf_msg + n, pf_nibc((v >> s) & 15));
        n = n + 1;
        if s == 0 {
            break;
        }
        s = s - 4;
    }
    return n;
}

fn pf_cat_hex(n: u64, a: u64, len: u64) -> u64 {
    store8(pf_msg + n, '0');
    store8(pf_msg + n + 1, 'x');
    n = n + 2;
    let i = 0;
    while i < len fuel 64 {
        let b = load8(a + i);
        store8(pf_msg + n, pf_nibc(b >> 4));
        store8(pf_msg + n + 1, pf_nibc(b & 15));
        n = n + 2;
        i = i + 1;
    }
    return n;
}

// One JsonStorageKey (the raw JSON value a..a+n) into key i; 1 when
// malformed. Untagged as alloy has it: B256 first (64 hex digits, the 0x
// optional), then U256 (0x hex up to 2^256-1, leading zeros allowed, or
// decimal).
fn pf_key(a: u64, n: u64, i: u64) -> u64 {
    if n < 2 || load8(a) != '"' || load8(a + n - 1) != '"' {
        return 1;
    }
    let s = a + 1;
    let sl = n - 2;
    let dst = pf_keys + 32 * i;
    let j = 0;
    while j < 32 fuel 32 {
        store8(dst + j, 0);
        j = j + 1;
    }
    let hex = 0;
    let p = s;
    let pl = sl;
    if sl >= 2 && load8(s) == '0' && (load8(s + 1) == 'x' || load8(s + 1) == 'X') {
        hex = 1;
        p = s + 2;
        pl = sl - 2;
    }
    let allhex = 1;
    j = 0;
    while j < pl fuel 268435456 {
        if hex_val(load8(p + j)) > 15 {
            allhex = 0;
            break;
        }
        j = j + 1;
    }
    if pl == 64 && allhex == 1 {
        pf_kfull[i] = 1;
        j = 0;
        while j < 32 fuel 32 {
            store8(dst + j, hex_val(load8(p + 2 * j)) * 16 + hex_val(load8(p + 2 * j + 1)));
            j = j + 1;
        }
        return 0;
    }
    pf_kfull[i] = 0;
    if hex == 1 {
        if allhex == 0 {
            return 1;
        }
        // leading zeros skipped, then at most 64 digits, right-aligned
        let z = 0;
        while z < pl && load8(p + z) == '0' fuel 268435456 {
            z = z + 1;
        }
        let d = pl - z;
        if d > 64 {
            return 1;
        }
        j = 0;
        while j < d fuel 64 {
            let v = hex_val(load8(p + z + j));
            let pos = 64 - d + j;
            let b = dst + pos / 2;
            if pos % 2 == 0 {
                store8(b, load8(b) | (v << 4));
            } else {
                store8(b, load8(b) | v);
            }
            j = j + 1;
        }
        return 0;
    }
    // decimal: w = w * 10 + digit, refusing overflow
    if pl == 0 {
        return 1;
    }
    j = 0;
    while j < pl fuel 268435456 {
        let c = load8(p + j);
        if c < '0' || c > '9' {
            return 1;
        }
        let carry = c - '0';
        let k = 31;
        while 1 fuel 33 {
            let v = load8(dst + k) * 10 + carry;
            store8(dst + k, v & 255);
            carry = v >> 8;
            if k == 0 {
                break;
            }
            k = k - 1;
        }
        if carry != 0 {
            return 1;
        }
        j = j + 1;
    }
    return 0;
}

// The block argument (param 2, default latest) must be within PF_WINDOW of
// the head: 0 when it is (its number in pf_at), else the error is set and 1
// returned.
fn pf_block() -> u64 {
    pf_at = rs_head;
    if rpc_np < 3 {
        if rs_have == 0 {
            return rpc_fail(1, 32000, rm_nostate);
        }
        return 0;
    }
    let a = rpc_pa[2];
    let n = rpc_pl[2];
    if rq_is_str(a, n, rt_pending) == 1 {
        let m = pf_cat(0, rm_pf_nf);
        m = pf_cat(m, rm_pf_pending);
        return rpc_fail_buf(1, 32001, pf_msg, m);
    }
    let s = RS_NONE;
    let byhash = 0;
    if n == 68 && load8(a) == '"' && load8(a + 1) == '0' {
        s = rpc_sel_hashv(a, n);
        byhash = 1;
    } else {
        s = rpc_sel_tag(a, n);
        byhash = rpc_sel_hash;
    }
    if rpc_bad == 1 {
        return rpc_inv();
    }
    if rs_have == 0 {
        return rpc_fail(1, 32000, rm_nostate);
    }
    if s == RS_NONE {
        let m = pf_cat(0, rm_pf_nf);
        if byhash == 1 {
            m = pf_cat(m, rm_pf_hash);
            m = pf_cat_hex(m, rs_tmp, 32);
        } else {
            if rpc_sel_num <= rs_head {
                // older than the store holds: the Rust node has the header
                if rs_head - rpc_sel_num > PF_WINDOW {
                    return rpc_fail(0, 4444, rm_pf_window);
                }
                return rpc_fail(1, 32000, rm_nostate);
            }
            m = pf_cat_qty(m, rpc_sel_num);
        }
        return rpc_fail_buf(1, 32001, pf_msg, m);
    }
    pf_at = load64(rs_rec(s));
    if rs_head - pf_at > PF_WINDOW {
        return rpc_fail(0, 4444, rm_pf_window);
    }
    return 0;
}

// Positions the seam at pf_at when it is older than the head: 0 done, 1
// unavailable.
fn pf_seek() -> u64 {
    if pf_at == rs_head {
        return 0;
    }
    let s = rs_slot(pf_at);
    if s == RS_NONE || rpc_open(s) == 0 {
        return 1;
    }
    let sr = fld(imp_inner(fld(rpc_root, 0)), 3);
    if pl[sr] != 32 {
        return 1;
    }
    if pf_goto(pf_at, po[sr]) != 0 {
        return 1;
    }
    pf_n_old = pf_n_old + 1;
    return 0;
}

fn m_get_proof() -> u64 {
    let r = pf_answer();
    pf_home();
    return r;
}

fn pf_answer() -> u64 {
    pf_buf_init();
    if rpc_np < 2 {
        return rpc_inv();
    }
    if rq_hex(rpc_pa[0], rpc_pl[0], bufaddr(pf_addr), 20) != 20 || rq_hex_digits != 40 {
        return rpc_inv();
    }
    // the keys array, walked value by value (rq_elems holds 64)
    let a = rpc_pa[1];
    let ae = a + rpc_pl[1];
    if load8(a) != '[' {
        return rpc_inv();
    }
    let q = rq_ws(a + 1, ae - (a + 1));
    let k = 0;
    while q < ae && load8(q) != ']' fuel 1048576 {
        let ve = rq_skip(q, ae - q);
        if ve <= q {
            return rpc_inv();
        }
        if k < PF_MAXK {
            if pf_key(q, ve - q, k) != 0 {
                return rpc_inv();
            }
        }
        k = k + 1;
        q = rq_ws(ve, ae - ve);
        if q < ae && load8(q) == ',' {
            q = rq_ws(q + 1, ae - (q + 1));
        }
    }
    if k > PF_MAXK {
        let m = pf_cat(0, rm_pf_count);
        m = pf_cat_dec(m, k);
        m = pf_cat(m, rm_pf_limit);
        return rpc_fail_buf(1, 32602, pf_msg, m);
    }
    pf_nk = k;
    if pf_block() != 0 {
        return 1;
    }
    if pf_ready() != 0 || pf_seek() != 0 {
        return rpc_fail(1, 32000, rm_nostate);
    }
    let ex = pf_account(bufaddr(pf_addr));
    if ex == 2 {
        return rpc_fail(1, 32000, rm_nostate);
    }
    rj_obj();
    rj_key(rk_pf_address); rj_hex(bufaddr(pf_addr), 20);
    rj_key(rk_pf_balance); rj_qty_be(bufaddr(pf_bal), 32);
    rj_key(rk_pf_codeHash); rj_hex(bufaddr(pf_ch), 32);
    rj_key(rk_pf_nonce); rj_qty(pf_nonce);
    rj_key(rk_pf_storageHash); rj_hex(bufaddr(pf_sroot), 32);
    rj_key(rk_pf_accountProof);
    rj_arr();
    if pf_acct_nodes(bufaddr(pf_addr)) != 0 {
        return rpc_fail(1, 32000, rm_nostate);
    }
    rj_end_arr();
    rj_key(rk_pf_storageProof);
    rj_arr();
    let i = 0;
    while i < pf_nk fuel PF_MAXK {
        let key = pf_keys + 32 * i;
        rj_obj();
        rj_key(rk_pf_key);
        if pf_kfull[i] == 1 {
            rj_hex(key, 32);
        } else {
            rj_qty_be(key, 32);
        }
        rj_key(rk_pf_value);
        if ex == 1 {
            if pf_slot(bufaddr(pf_addr), key, bufaddr(pf_val)) != 0 {
                return rpc_fail(1, 32000, rm_nostate);
            }
            rj_qty_be(bufaddr(pf_val), 32);
        } else {
            rj_qty(0);
        }
        rj_key(rk_pf_proof);
        rj_arr();
        if ex == 1 {
            if pf_slot_nodes(bufaddr(pf_addr), key) != 0 {
                return rpc_fail(1, 32000, rm_nostate);
            }
        }
        rj_end_arr();
        rj_end_obj();
        i = i + 1;
    }
    rj_end_arr();
    rj_end_obj();
    return 0;
}
@legacy;
