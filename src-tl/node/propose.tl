// node_propose: builds this validator's block on a parent (node lane).
//
//   node_propose(parent, view, ts_ms, out) -> 1 wrote the new block's
//   32-byte digest at out (its bytes are kept as a verified candidate, so
//   node_block / node_verify / node_finalized find them), 0 none.
//
// The block is empty (no mempool yet) and follows tempo's payload builder
// for an empty payload (crates/consensus/src/consensus/application/impl.rs
// build, crates/payload/builder): the header timestamp is ts_ms (at least
// the parent's + 1 ms), split into seconds and the millisecond part; gas
// limit the parent's; general / shared gas limits by the fork rules
// (imp_header_alone); base fee imp_next_base_fee; beneficiary
// vt_fee_recipient; extra data vt_extra (vt_extra_n bytes: the DKG
// dealer log or outcome the validator glue sets, empty when 0); zero mix
// hash, nonce and parent
// beacon root; empty withdrawals; requests hash of no requests
// (sha256 of the empty string); consensus context (vt_ctx_epoch, view,
// vt_ctx_pview, vt_ctx_leader = this validator's key). The state root is
// computed by executing the block over the parent's overlay (vt_rewind,
// then the unfinalized ancestors), then patched in and the block sealed.

var vt_fee_recipient: u64;  // 20 bytes (zero by default)
var vt_extra: u64;          // extra data of the next proposal (set by the glue)
var vt_extra_n: u64;
var pr_buf: u64;
var pr_p: u64;
var pr_stk: [u64; 16];
var pr_sp: u64;
var pr_ready: u64;
var pr_zero: u64;           // 256 zero bytes
var pr_rh: u64;             // 32: sha256("")
var pr_eroot: u64;          // 32: keccak(0x80)
var pr_eomm: u64;           // 32: keccak(0xc0)
var vt_n_propose: u64;
var vt_n_propose_fail: u64;
var vt_propose_code: u64;
const PR_CAP = 65536;
// vt_propose_code when no block was built (import codes otherwise):
// the parent is not held, held but its chain to the tip is incomplete
// (pending), invalid, or an ancestor is missing.
const PR_NOPARENT = 201;
const PR_UNVERIFIED = 202;
const PR_INVALID = 203;
const PR_NOPATH = 204;

var pr_rhx: [u8; 64] = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855";

fn pr_init() -> u64 {
    if pr_ready == 1 {
        return 0;
    }
    pr_buf = arena_alloc(PR_CAP);
    pr_zero = arena_alloc(256);
    pr_rh = arena_alloc(32);
    pr_eroot = arena_alloc(32);
    pr_eomm = arena_alloc(32);
    if vt_fee_recipient == 0 {
        vt_fee_recipient = arena_alloc(32);
    }
    let i = 0;
    while i < 32 fuel 32 {
        store8(pr_rh + i, hex_val(pr_rhx[2 * i]) * 16 + hex_val(pr_rhx[2 * i + 1]));
        i = i + 1;
    }
    store8(pr_zero, 0x80);
    keccak256(pr_zero, 1, pr_eroot);
    store8(pr_zero, 0xc0);
    keccak256(pr_zero, 1, pr_eomm);
    store8(pr_zero, 0);
    pr_ready = 1;
    return 0;
}

fn pr_b(x: u64) -> u64 {
    store8(pr_buf + pr_p, x);
    pr_p = pr_p + 1;
    return 0;
}

// RLP length header with base 0x80 (string) or 0xc0 (list).
fn pr_hdr(base: u64, n: u64) -> u64 {
    if n < 56 {
        return pr_b(base + n);
    }
    let k = 0;
    let t = n;
    while t > 0 fuel 8 {
        k = k + 1;
        t = t >> 8;
    }
    pr_b(base + 55 + k);
    while k > 0 fuel 8 {
        k = k - 1;
        pr_b((n >> (8 * k)) & 255);
    }
    return 0;
}

fn pr_str(p: u64, n: u64) -> u64 {
    if n == 1 && load8(p) < 0x80 {
        return pr_b(load8(p));
    }
    pr_hdr(0x80, n);
    let i = 0;
    while i < n fuel PR_CAP {
        pr_b(load8(p + i));
        i = i + 1;
    }
    return 0;
}

fn pr_u64(v: u64) -> u64 {
    if v == 0 {
        return pr_b(0x80);
    }
    if v < 0x80 {
        return pr_b(v);
    }
    let k = 0;
    let t = v;
    while t > 0 fuel 8 {
        k = k + 1;
        t = t >> 8;
    }
    pr_b(0x80 + k);
    while k > 0 fuel 8 {
        k = k - 1;
        pr_b((v >> (8 * k)) & 255);
    }
    return 0;
}

fn pr_open() -> u64 {
    pr_stk[pr_sp] = pr_p;
    pr_sp = pr_sp + 1;
    pr_p = pr_p + 9;
    return 0;
}

fn pr_close() -> u64 {
    pr_sp = pr_sp - 1;
    let s = pr_stk[pr_sp];
    let pay = pr_p - s - 9;
    pr_p = s;
    pr_hdr(0xc0, pay);
    let h = pr_p - s;
    let i = 0;
    while i < pay fuel PR_CAP {
        store8(pr_buf + s + h + i, load8(pr_buf + s + 9 + i));
        i = i + 1;
    }
    pr_p = s + h + pay;
    return 0;
}

// The block on the current parent record with state root sr32.
fn pr_block(ts_ms: u64, view: u64, sr32: u64) -> u64 {
    let ts = ts_ms / 1000;
    let gl = imp_p_gas_limit;
    let f = imp_hf_at(ts);
    let shared = gl / 10;
    if f >= HF_T4 {
        shared = 0;
    }
    let general = T1_GENERAL_GAS;
    if f < HF_T1 {
        general = (gl - shared) / 2;
    }
    pr_p = 0;
    pr_sp = 0;
    pr_open();                      // block
    pr_open();                      // TempoHeader
    pr_u64(general);
    pr_u64(shared);
    pr_u64(ts_ms % 1000);
    pr_open();                      // inner
    pr_str(imp_p_hash, 32);
    pr_str(pr_eomm, 32);
    pr_str(vt_fee_recipient, 20);
    pr_str(sr32, 32);
    pr_str(pr_eroot, 32);           // transactions root
    pr_str(pr_eroot, 32);           // receipts root
    pr_str(pr_zero, 256);           // logs bloom
    pr_u64(0);                      // difficulty
    pr_u64(imp_p_number + 1);
    pr_u64(gl);
    pr_u64(0);                      // gas used
    pr_u64(ts);
    if vt_extra_n > 0 {
        pr_str(vt_extra, vt_extra_n);   // extra data
    } else {
        pr_str(pr_zero, 0);
    }
    pr_str(pr_zero, 32);            // mix hash
    pr_str(pr_zero, 8);             // nonce
    pr_u64(imp_next_base_fee(ts));
    pr_str(pr_eroot, 32);           // withdrawals root
    pr_u64(0);                      // blob gas used
    pr_u64(0);                      // excess blob gas
    pr_str(pr_zero, 32);            // parent beacon block root
    pr_str(pr_rh, 32);              // requests hash
    pr_close();
    pr_open();                      // consensus context
    pr_u64(vt_ctx_epoch);
    pr_u64(view);
    pr_u64(vt_ctx_pview);
    pr_str(vt_ctx_leader, 32);
    pr_close();
    pr_close();
    pr_open();                      // transactions
    pr_close();
    pr_open();                      // ommers
    pr_close();
    pr_open();                      // withdrawals
    pr_close();
    pr_close();
    return pr_p;
}

fn node_propose(parent: u64, view: u64, ts_ms: u64, out: u64) -> u64 {
    vt_init();
    pr_init();
    vt_n_propose = vt_n_propose + 1;
    // State and parent record at parent: the tip, or a verified candidate
    // with its unfinalized ancestors applied.
    let n = 0;
    if vt_have_tip == 0 || mem_eq(parent, vt_tip, 32) == 0 {
        let s = vt_find(parent);
        if s == VT_NONE {
            vt_propose_code = PR_NOPARENT;
            vt_n_propose_fail = vt_n_propose_fail + 1;
            return 0;
        }
        if vt_st[s] != VT_VALID {
            // a parent that arrived after its view (fetched, or a block
            // the voter never asked about): verify it and its ancestors
            let save = vt_ctx_on;
            vt_ctx_on = 0;
            let pv = node_verify(vt_par + s * 32, parent);
            vt_ctx_on = save;
            s = vt_find(parent);
            if pv != 1 || s == VT_NONE || vt_st[s] != VT_VALID {
                vt_propose_code = PR_UNVERIFIED;
                if pv == 0 {
                    vt_propose_code = PR_INVALID;
                }
                vt_n_propose_fail = vt_n_propose_fail + 1;
                return 0;
            }
        }
        n = vt_path(s);
        if n == VT_NONE || n == VT_DEPTH + VT_INVALID {
            vt_propose_code = PR_NOPATH;
            vt_n_propose_fail = vt_n_propose_fail + 1;
            return 0;
        }
    }
    vt_rewind();
    let i = 0;
    while i < n fuel VT_DEPTH {
        let ae = vt_apply(vt_chain[i], 0);
        if ae != 0 {
            vt_rewind();
            vt_propose_code = ae;
            vt_n_propose_fail = vt_n_propose_fail + 1;
            return 0;
        }
        i = i + 1;
    }
    let ts = ts_ms;
    if ts <= imp_p_ms {
        ts = imp_p_ms + 1;
    }
    // Execute with a zero state root to learn the root, then patch it in.
    let len = pr_block(ts, view, pr_zero);
    let e = vt_decode(pr_buf, len);
    if e == 0 {
        e = imp_execute(0);
    }
    vt_propose_code = e;
    if e != 0 && e != E_STATE_ROOT {
        vt_rewind();
        vt_n_propose_fail = vt_n_propose_fail + 1;
        return 0;
    }
    let sr = po[fld(imp_inner(fld(0, 0)), I_STATE_ROOT)];
    mem_copy(sr, imp_root, 32);
    vt_rewind();
    let de = vt_decode(pr_buf, len);
    if de != 0 {
        vt_propose_code = de;
        vt_n_propose_fail = vt_n_propose_fail + 1;
        return 0;
    }
    mem_copy(out, imp_hash, 32);
    node_block(out, pr_buf, len);
    // Our own block goes through the same verification as a peer's.
    let save = vt_ctx_on;
    vt_ctx_on = 0;
    let v = node_verify(parent, out);
    vt_ctx_on = save;
    if v != 1 {
        vt_propose_code = vt_last_code;
        vt_n_propose_fail = vt_n_propose_fail + 1;
        return 0;
    }
    return 1;
}

