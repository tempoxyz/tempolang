// Block import driver (built from rt.tl node/hex.tl node/keccak.tl
// node/rlp.tl node/codec.tl node/tempo.tl node/vectors.tl node/iface.tl,
// then either node/iface_trie.tl (stub tries) or tl-store's store/keccak.tl
// store/rlp.tl store/mpt.tl store/trie_iface.tl (real ordered-list roots),
// then node/import.tl drivers/node_import.tl). Reads the vectors of
// node/fetch.sh on stdin (B <number> <hash> <ntx> / T <tx hash> / R <raw block hex>, and
// optionally C <chain id> first; mainnet 4217 by default), runs each block
// through the import pipeline in order, and prints per-stage counts:
//
//   decoded      the block decodes with the typed codec
//   hash_ok      keccak(rlp(header)) equals the RPC's block hash
//   header_valid TempoConsensus::validate_header checks pass
//   linked       validate_header_against_parent passes against the previous
//                block (the first block has no parent and is not counted)
//   body_valid   ommers, transactions and withdrawals roots vs the header
//   tx_root      blocks whose transactions root was actually verified
//   senders, executed, matched   imp_execute stages (0 while stubs)
//
// then mutation canaries: copies of headers with one field broken that the
// checks must reject with the expected code.

var n_blocks: u64;
var n_decoded: u64;
var n_hash_ok: u64;
var n_hdr_ok: u64;
var n_with_parent: u64;
var n_linked: u64;
var n_body_ok: u64;
var n_txroot: u64;
var n_senders: u64;
var n_exec: u64;
var n_gas_ok: u64;
var n_rcpt_ok: u64;
var n_exec_tx: u64;
var pa: u64;
var pb: u64;
var pc: u64;
var n_matched: u64;
var n_txs: u64;
var n_genesis: u64;
var n_genesis_root: u64;
var n_unlinked: u64;
var g_extra: u64;
var g_bad: u64;     // block 0 failed its genesis checks: nothing links to it
var n_unavail: [u64; 8];
@capacity(CANARY_BLOCKS, drop) var n_canary_blocks: u64;
const CANARY_BLOCKS = 100;
const N_CANARY = 14;
var c_tried: [u64; N_CANARY];
var c_ok: [u64; N_CANARY];
var c_expect: [u64; N_CANARY];

// Result code k's name (import.tl E_* order; 0 = ok).
var clbl: [u8; 512] = "ok millis shared_gas general_gas extra gas_used gas_limit_max base_fee_missing difficulty nonce ommers_hash wd_root_missing blob_fields parent_hash number gas_limit_delta gas_limit_min base_fee excess_blob timestamp ommers_body tx_root wd_root tx_invalid gas_sum receipts_root bloom state_root sender system_tx subblock_tx genesis genesis_state incentive_gas dkg_outcome ";
var wl: [u8; 384] = "blocks decoded hash_ok header_valid linked body_valid tx_root senders executed matched txs reject decode_fail hash_mismatch unavailable sender state exec trie state_root canary tried rejected with_parent gas_ok receipts_ok exec_with_txs genesis genesis_root unlinked cap_full truncated ";

var ll: [u8; 192] = "lanes payment non_payment system np_gas_max incentive_blocks lane_canary hf np_gas at_budget below_budget classify txs payment_v1 payment_v2 payment_v3 dkg_checked ";

// Word k of clbl (which = 0), wl (which = 1) or ll (which = 2).
fn wch(which: u64, i: u64) -> u64 {
    if which == 0 {
        return clbl[i];
    }
    if which == 2 {
        return ll[i];
    }
    return wl[i];
}

// Lane canaries: on the first block before T4 and the first from T4 that
// hold both payment and non-payment txs, the block is executed again with
// the header's general gas limit (the non-payment budget) set to the
// block's non-payment gas (must still match) and to one less (a
// non-payment tx spills into the incentive section: valid before T4,
// E_INCENTIVE_GAS from T4), then once more for real.
var n_lc_pre: u64;
var n_lc_post: u64;

fn lkv(w: u64, v: u64) -> u64 {
    put(' ');
    put_word(2, w);
    put('=');
    put_num(v);
    return 0;
}

// Every non-system tx classified under each rule, whatever fork its block
// is in: is_payment_v1 (pre-T5), v2 (T5+) and v3 (T15+).
var n_cls: u64;
var n_cls_v1: u64;
var n_cls_v2: u64;
var n_cls_v3: u64;

fn classify_by_fork() -> u64 {
    let txs = fld(0, B_TXS);
    let k = 0;
    while k < pl[txs] fuel IMP_MAX_TX {
        let t = pv[txs] + k;
        if imp_is_system(t) == 0 {
            n_cls = n_cls + 1;
            n_cls_v1 = n_cls_v1 + imp_is_payment(t, HF_T4);
            n_cls_v2 = n_cls_v2 + imp_is_payment(t, HF_T5);
            n_cls_v3 = n_cls_v3 + imp_is_payment(t, HF_T15);
        }
        k = k + 1;
    }
    return 0;
}

// e0: the block's own result, returned unchanged when no canary runs.
fn lane_canary(num: u64, e0: u64) -> u64 {
    let hdr = fld(0, 0);
    let hf = imp_hf_at(imp_u(hdr, I_TIMESTAMP));
    if imp_blk_pay == 0 || imp_blk_nonpay == 0 {
        return e0;
    }
    if hf < HF_T4 {
        if n_lc_pre != 0 {
            return e0;
        }
        n_lc_pre = 1;
    } else {
        if n_lc_post != 0 {
            return e0;
        }
        n_lc_post = 1;
    }
    let np = imp_blk_np_gas;
    let s_pay = imp_lane_pay;
    let s_np = imp_lane_nonpay;
    let s_sys = imp_lane_sys;
    let s_max = imp_lane_np_gas_max;
    let s_inc = imp_lane_incentive;
    state_abort();
    // LCB ... LCE frame the reruns' own output (debug lines of the
    // precompiles and handler), so tests that read it can skip them.
    put('L'); put('C'); put('B'); put('\n');
    let gs = fld(hdr, H_GENERAL_GAS);
    let old = pv[gs];
    pv[gs] = np;
    let e1 = imp_execute(0);
    state_abort();
    pv[gs] = np - 1;
    let e2 = imp_execute(0);
    state_abort();
    pv[gs] = old;
    put_word(2, 6);
    put(' ');
    put_num(num);
    lkv(7, hf);
    lkv(8, np);
    put(' ');
    put_word(2, 9);
    put('=');
    put_code(e1);
    put(' ');
    put_word(2, 10);
    put('=');
    put_code(e2);
    put('
');
    let e = imp_execute(0);
    put('L'); put('C'); put('E'); put('\n');
    imp_lane_pay = s_pay;
    imp_lane_nonpay = s_np;
    imp_lane_sys = s_sys;
    imp_lane_np_gas_max = s_max;
    imp_lane_incentive = s_inc;
    return e;
}

fn put_word(which: u64, k: u64) -> u64 {
    let i = 0;
    while k > 0 fuel 512 {
        if wch(which, i) == ' ' {
            k = k - 1;
        }
        i = i + 1;
    }
    while wch(which, i) != ' ' fuel 512 {
        put(wch(which, i));
        i = i + 1;
    }
    return 0;
}

fn put_code(e: u64) -> u64 {
    if e >= E_COUNT {
        return put_num(e);
    }
    return put_word(0, e);
}

fn kv(w: u64, v: u64) -> u64 {
    put(' ');
    put_word(1, w);
    put('=');
    put_num(v);
    return 0;
}

fn reject(num: u64, what: u64, e: u64) -> u64 {
    put_word(1, 11);
    put(' ');
    put_num(num);
    put(' ');
    put_word(1, what);
    put(' ');
    put_code(e);
    put('\n');
    return 0;
}

// Applies mutation m to block slot 0, runs imp_check, restores. Returns the
// code, or 255 when m does not apply to this block.
fn canary(m: u64) -> u64 {
    let hdr = fld(0, 0);
    let inner = imp_inner(hdr);
    let e = 0;
    if m == 0 || m == 9 || m == 11 || m == 12 {
        let k = I_PARENT;
        if m == 9 {
            k = I_OMMERS;
        } else if m == 11 {
            k = I_TX_ROOT;
            if imp_tx_root_checked == 0 {
                return 255;
            }
        } else if m == 12 {
            k = I_WD_ROOT;
        }
        let a = po[fld(inner, k)];
        store8(a, load8(a) ^ 1);
        e = imp_check(0);
        store8(a, load8(a) ^ 1);
        return e;
    }
    if m == 10 {
        let a = po[fld(inner, I_NONCE)] + 7;
        store8(a, load8(a) ^ 1);
        e = imp_check(0);
        store8(a, load8(a) ^ 1);
        return e;
    }
    if m == 13 {
        let s = fld(inner, I_EXTRA);
        let v = pl[s];
        pl[s] = MAX_EXTRA + 1;
        e = imp_check(0);
        pl[s] = v;
        return e;
    }
    if m == 4 {
        let st = fld(inner, I_TIMESTAMP);
        let sm = fld(hdr, H_MILLIS);
        let vt = pv[st];
        let vm = pv[sm];
        pv[st] = imp_p_ms / 1000;
        pv[sm] = imp_p_ms % 1000;
        e = imp_check(0);
        pv[st] = vt;
        pv[sm] = vm;
        return e;
    }
    // single u64 fields
    let s = 0;
    let nv = 0;
    if m == 1 {
        s = fld(inner, I_NUMBER);
        nv = pv[s] + 1;
    } else if m == 2 {
        s = fld(inner, I_GAS_USED);
        nv = pv[fld(inner, I_GAS_LIMIT)] + 1;
    } else if m == 3 {
        s = fld(hdr, H_MILLIS);
        nv = 1000;
    } else if m == 5 {
        s = fld(inner, I_BASE_FEE);
        nv = pv[s] + 1;
    } else if m == 6 {
        s = fld(hdr, H_GENERAL_GAS);
        nv = pv[s] + 1;
    } else if m == 7 {
        s = fld(hdr, H_SHARED_GAS);
        nv = pv[s] + 1;
    } else if m == 8 {
        s = fld(inner, I_GAS_LIMIT);
        nv = imp_p_gas_limit + imp_p_gas_limit / GAS_LIMIT_DIV;
    } else {
        return 255;
    }
    let old = pv[s];
    pv[s] = nv;
    e = imp_check(0);
    pv[s] = old;
    return e;
}

fn run_canaries(num: u64) -> u64 {
    let m = 0;
    while m < N_CANARY fuel N_CANARY {
        let e = canary(m);
        if e != 255 {
            c_tried[m] = c_tried[m] + 1;
            if e == c_expect[m] {
                c_ok[m] = c_ok[m] + 1;
            } else {
                put_word(1, 20);
                put(' ');
                put_num(num);
                put(' ');
                put_code(c_expect[m]);
                put(' ');
                put_code(e);
                put('\n');
            }
        }
        m = m + 1;
    }
    return 0;
}

fn do_block(num: u64, rawlen: u64) -> u64 {
    n_blocks = n_blocks + 1;
    pn = 1;
    codec_err = 0;
    cap_full = 0;
    let e = dec_field(DEC_DEP, K_STRUCT, S_BLOCK, 0, raw, rawlen);
    if e != 0 && cap_full != 0 {
        n_unavail[6] = n_unavail[6] + 1;
        imp_have_parent = 0;
        return 0;
    }
    if e != 0 || rd_end != raw + rawlen {
        reject(num, 12, 0);
        imp_have_parent = 0;
        return 0;
    }
    n_decoded = n_decoded + 1;
    let hdr = fld(0, 0);
    n_txs = n_txs + pl[fld(0, B_TXS)];
    imp_seal(0);
    if mem_eq(bufaddr(imp_hash), bh, 32) == 1 {
        n_hash_ok = n_hash_ok + 1;
    } else {
        reject(num, 13, 0);
    }
    if imp_u(hdr, I_NUMBER) == 0 {
        // Block 0: checked against the chainspec genesis, not the header rules.
        e = imp_genesis(0);
        if e == 0 {
            n_genesis = n_genesis + 1;
            n_genesis_root = n_genesis_root + imp_genesis_root_ok;
            imp_advance(0);
        } else {
            reject(num, 27, e);
            g_bad = 1;
        }
        return 0;
    }
    if g_bad == 1 {
        reject(num, 4, E_PARENT_HASH);
        n_unlinked = n_unlinked + 1;
        return 0;
    }
    e = imp_header_alone(hdr);
    if e == 0 {
        n_hdr_ok = n_hdr_ok + 1;
    } else {
        reject(num, 3, e);
    }
    if imp_have_parent == 1 {
        n_with_parent = n_with_parent + 1;
        e = imp_header_parent(hdr);
        if e == 0 {
            n_linked = n_linked + 1;
        } else {
            // Not a child of the current head (a gap, a reordered or a
            // foreign block): rejected without executing, and the head stays.
            reject(num, 4, e);
            n_unlinked = n_unlinked + 1;
            return 0;
        }
    }
    e = imp_body(0);
    if e == 0 {
        n_body_ok = n_body_ok + 1;
    } else {
        reject(num, 5, e);
    }
    n_txroot = n_txroot + imp_tx_root_checked;
    if imp_have_parent == 1 && n_canary_blocks < CANARY_BLOCKS {
        n_canary_blocks = n_canary_blocks + 1;
        run_canaries(num);
    }
    classify_by_fork();
    e = imp_execute(0);
    if (e == 0 || e == U_STATE_ROOT) && imp_blk_pay > 0 && imp_blk_nonpay > 0 {
        e = lane_canary(num, e);
    }
    if imp_exec_reached >= 1 {
        n_senders = n_senders + 1;
    }
    if imp_exec_reached >= 2 {
        n_exec = n_exec + 1;
    }
    if imp_exec_reached >= 2 && e != E_GAS_SUM {
        n_gas_ok = n_gas_ok + 1;
        if pl[fld(0, B_TXS)] > 0 {
            n_exec_tx = n_exec_tx + 1;
        }
    }
    if e == 0 || e == U_STATE_ROOT || e == E_STATE_ROOT {
        n_rcpt_ok = n_rcpt_ok + 1;
    }
    if e == 0 {
        n_matched = n_matched + 1;
        state_commit();
    } else if e == U_STATE_ROOT {
        n_unavail[e - 100] = n_unavail[e - 100] + 1;
        state_commit();
    } else if e > 100 && e < 107 {
        n_unavail[e - 100] = n_unavail[e - 100] + 1;
    } else {
        reject(num, 8, e);
        if e == E_GAS_SUM {
            put_word(1, 24);
            put(' ');
            put_num(num);
            put(' ');
            put_num(imp_gas_sum);
            put(' ');
            put_num(imp_u(hdr, I_GAS_USED));
            put('\n');
        }
        state_abort();
    }
    imp_advance(0);
    return 0;
}

fn main() -> u64 {
    hash_use_jit();                  // crypto/hash_jit.tl: generated keccak and sha256
    tempo_schemas();
    raw = arena_alloc(RAW_CAP);
    bh = arena_alloc(64);
    tmp = arena_alloc(64);
    pa = arena_alloc(64);
    pb = arena_alloc(64);
    pc = arena_alloc(1048576);
    txh = arena_alloc(MAX_TX * 32);
    g_extra = arena_alloc(65536);
    c_expect[0] = E_PARENT_HASH;
    c_expect[1] = E_NUMBER;
    c_expect[2] = E_GAS_USED;
    c_expect[3] = E_MILLIS;
    c_expect[4] = E_TIMESTAMP;
    c_expect[5] = E_BASE_FEE;
    c_expect[6] = E_GENERAL_GAS;
    c_expect[7] = E_SHARED_GAS;
    c_expect[8] = E_GAS_LIMIT_DELTA;
    c_expect[9] = E_OMMERS_HASH;
    c_expect[10] = E_NONCE;
    c_expect[11] = E_TX_ROOT;
    c_expect[12] = E_WD_ROOT;
    c_expect[13] = E_EXTRA;
    read_in();
    let chain = 4217;
    let inited = 0;
    let num = 0;
    let nt = 0;
    while 1 fuel 100000000 {
        let tag = get_tag();
        if tag == 0 {
            break;
        }
        if tag == 'V' {
            // V <fork ordinal> <activation timestamp | n>: the chain spec
            if imp_v_line() != 0 {
                px_exit(41);
            }
        } else if tag == 'C' {
            chain = get_dec();
        } else if tag == 'B' {
            if inited == 0 {
                imp_init(chain);
                inited = 1;
            }
            num = get_dec();
            get_hex(bh, 64);
            get_dec();
            nt = 0;
            prestate_reset();
            if num == 0 {
                imp_genesis_reset();
            }
        } else if tag == 'T' {
            if nt >= MAX_TX {
                px_exit(6);
            }
            get_hex(txh + nt * 32, 32);
            nt = nt + 1;
        } else if tag == 'A' {
            get_hex(pa, 64);
            get_hex(pb, 64);
            let pnonce = get_dec();
            let cl = get_hex(pc, 1048576);
            prestate_account(pa, pb, pnonce, pc, cl);
            if num == 0 {
                imp_genesis_account(pa, pb, pnonce, pc, cl);
            }
        } else if tag == 'S' {
            get_hex(pa, 64);
            get_hex(pb, 64);
            get_hex(pc, 1048576);
            prestate_slot(pa, pb, pc);
            if num == 0 {
                imp_genesis_slot(pa, pb, pc);
            }
        } else if tag == 'G' {
            // G <nonce> <timestamp> <gas limit> <base fee> <extra> <mix> <coinbase>
            if inited == 0 {
                imp_init(chain);
                inited = 1;
            }
            get_hex(pa, 64);
            let gts = get_dec();
            let ggl = get_dec();
            let gbf = get_dec();
            let gxl = get_hex(g_extra, 65536);
            get_hex(pb, 64);
            get_hex(tmp, 64);
            imp_genesis_header(pa, gts, ggl, gbf, g_extra, gxl, pb, tmp);
        } else if tag == 'E' {
            if_epoch_len = get_dec();
        } else if tag == 'K' {
            // K <fork ordinal> <timestamp>: schedule a fork (tests only)
            if inited == 0 {
                imp_init(chain);
                inited = 1;
            }
            let kf = get_dec();
            imp_set_fork(kf, get_dec());
        } else if tag == 'W' {
            let wl = get_hex(pc, 1048576);
            witness_node(pc, wl);
        } else if tag == 'H' || tag == 'X' || tag == 'Y' || tag == 'Z' {
            skip_line();
        } else if tag == 'F' {
            get_hex(tmp, 64);
        } else if tag == 'R' {
            let n = get_hex(raw, RAW_CAP);
            do_block(num, n);
            flush();
        } else {
            px_exit(4);
        }
    }
    put_word(1, 0);
    put('=');
    put_num(n_blocks);
    kv(1, n_decoded);
    kv(2, n_hash_ok);
    kv(3, n_hdr_ok);
    kv(23, n_with_parent);
    kv(4, n_linked);
    kv(5, n_body_ok);
    kv(6, n_txroot);
    kv(7, n_senders);
    kv(8, n_exec);
    kv(9, n_matched);
    kv(24, n_gas_ok);
    kv(25, n_rcpt_ok);
    kv(26, n_exec_tx);
    kv(10, n_txs);
    kv(27, n_genesis);
    kv(28, n_genesis_root);
    kv(29, n_unlinked);
    put('\n');
    put_word(1, 14);
    kv(15, n_unavail[1]);
    kv(16, n_unavail[2]);
    kv(17, n_unavail[3]);
    kv(18, n_unavail[4]);
    kv(19, n_unavail[5]);
    if n_unavail[6] != 0 {
        kv(30, n_unavail[6]);
    }
    if in_trunc != 0 {
        kv(31, 1);
    }
    put('\n');
    put_word(2, 0);
    lkv(1, imp_lane_pay);
    lkv(2, imp_lane_nonpay);
    lkv(3, imp_lane_sys);
    lkv(4, imp_lane_np_gas_max);
    lkv(5, imp_lane_incentive);
    if imp_dkg_checked != 0 {
        lkv(16, imp_dkg_checked);
    }
    put('\n');
    put_word(2, 11);
    lkv(12, n_cls);
    lkv(13, n_cls_v1);
    lkv(14, n_cls_v2);
    lkv(15, n_cls_v3);
    put('\n');
    let m = 0;
    while m < N_CANARY fuel N_CANARY {
        put_word(1, 20);
        put(' ');
        put_code(c_expect[m]);
        kv(21, c_tried[m]);
        kv(22, c_ok[m]);
        put('\n');
        m = m + 1;
    }
    flush();
    return 0;
}
@legacy;
