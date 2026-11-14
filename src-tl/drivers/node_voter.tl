// Voter hook driver (node lane): runs node/voter.tl's validator hooks over
// a vector file (node/fetch.sh lines with A/S/W prestate and witnesses, as
// drivers/node_import.tl reads). The first block anchors the node; for each
// later block, in order:
//   node_verify of a digest whose bytes never arrived     -> must be 2
//   node_block + node_verify of the block with one state-root byte flipped
//                                                         -> must be 0
//   node_block + node_verify(tip, digest) of the block    -> 1 expected
//   node_certify(digest)                                  -> 1 expected
//   node_finalized(digest, 0, number, 0, 0)               -> tip moves
// Every eighth block (number 1 mod 8) is only held and then certified:
// node_certify verifies a held block itself (a restarted validator's
// notarize vote comes from its journal, so it never verified the block it
// must certify) and must give 1 (certify_held of certify_held_tried).
// It prints one summary line (plus "vbad <number> <verify> <code>" for a
// real block that did not verify, "vneg <number> <verify>" for a mutant
// that was not rejected).
//
// Before a block is verified, node_propose builds on its parent with the
// block's timestamp, beneficiary, extra data and consensus context, which
// must give the same block (same digest). For a block with transactions
// the mempool (node/mempool.tl) is fed first, in this order: a copy of the
// block's first tx with its last byte flipped (its signature: the build
// must strike it and execute again without it), bytes that are no
// transaction (refused when decoded), the block's transactions in order,
// the first one again (a duplicate), the previous block's first tx
// (already included: refused) and the first tx of the block before that
// with its inclusion forgotten (mp_unseen: as if included past the ring of
// remembered hashes), which the selection must drop for its used nonce
// (nonce_stale) unless it is a 0x76 tx with a nonce key. The summary
// counts these builds (txblock_tried, txblock_match) and the mempool's
// counters.

var wv: [u8; 512] = "voter blocks valid invalid pending final finfail neg_rejected neg_total missing_pending certified vbad vneg baddig propose_tried propose_match pbad propose_held propose_held_match txblock_tried txblock_match txs_built build_retry mp_in mp_dup mp_inc mp_bad mp_seen mp_strike build_empty certify_held_tried certify_held nonce_stale nonce_gap ";
var pout: u64;
var n_ptry: u64;
var n_pmatch: u64;
var raw2: u64;
var dg2: u64;
var pa: u64;
var pb: u64;
var pc: u64;
var n_blocks: u64;
var n_ok: u64;
var n_neg: u64;
var n_neg_ok: u64;
var n_miss_ok: u64;
var n_cert: u64;
var anchored: u64;
// Every fourth block (number 1 mod 4) is only held (node_block, never
// verified or finalized on its own): the next block's proposal is built on
// that unverified parent (node_propose verifies it first) and must match.
var held: u64;
var held_on: u64;
var par: u64;
var n_phtry: u64;
var n_phmatch: u64;
var n_chtry: u64;
var n_chold: u64;

var n_txtry: u64;
var n_txmatch: u64;
var ptx: u64;               // the previous block's first tx
var ptx_n: u64;
var pptx: u64;              // the first tx of the block before that
var pptx_n: u64;
var hh: u64;                // 32 scratch
var xb: u64;                // extra data of the block being rebuilt
var mt: u64;                // a mutated tx
var junk: [u8; 4] = "0000";

fn wvw(k: u64) -> u64 {
    let i = 0;
    while k > 0 fuel 512 {
        if wv[i] == ' ' {
            k = k - 1;
        }
        i = i + 1;
    }
    while wv[i] != ' ' fuel 512 {
        put(wv[i]);
        i = i + 1;
    }
    return 0;
}

fn kv(k: u64, v: u64) -> u64 {
    put(' ');
    wvw(k);
    put('=');
    put_num(v);
    return 0;
}

fn do_block(num: u64, len: u64) -> u64 {
    n_blocks = n_blocks + 1;
    if anchored == 0 {
        if vt_anchor(raw, len) == 0 {
            anchored = 1;
        }
        return 0;
    }
    par = vt_tip;
    if held_on == 1 {
        par = held;
    }
    mem_copy(dg2, bh, 32);
    store8(dg2 + 31, load8(dg2 + 31) ^ 1);
    if node_verify(par, dg2) == 2 {
        n_miss_ok = n_miss_ok + 1;
    }
    // (not on a held parent: verifying the mutant would verify the parent)
    if held_on == 0 && vt_decode(raw, len) == 0 {
        let sr = po[fld(imp_inner(fld(0, 0)), I_STATE_ROOT)] - raw;
        mem_copy(raw2, raw, len);
        store8(raw2 + sr, load8(raw2 + sr) ^ 0x40);
        if vt_decode(raw2, len) == 0 {
            mem_copy(dg2, imp_hash, 32);
            node_block(dg2, raw2, len);
            n_neg = n_neg + 1;
            let r2 = node_verify(par, dg2);
            if r2 == 0 {
                n_neg_ok = n_neg_ok + 1;
            } else {
                wvw(12);
                put(' ');
                put_num(num);
                put(' ');
                put_num(r2);
                put('\n');
            }
        }
    }
    // Our proposal with the block's timestamp, context, beneficiary and
    // extra data (and its transactions in the mempool) must be the same
    // block. (not for a held block: our own proposal would be the same
    // block, verified)
    if num % 4 != 1 && vt_decode(raw, len) == 0 && pl[fld(0, 0)] >= 5 {
        let hdr = fld(0, 0);
        let c = fld(hdr, 4);
        let inner = imp_inner(hdr);
        let ms = imp_ms(hdr);
        let pview = pv[fld(c, 1)];
        mem_copy(vt_fee_recipient, po[fld(inner, I_BENEFICIARY)], 20);
        vt_ctx_epoch = pv[fld(c, 0)];
        vt_ctx_pview = pv[fld(c, 2)];
        mem_copy(vt_ctx_leader, po[fld(c, 3)], 32);
        let xf = fld(inner, I_EXTRA);
        vt_extra_n = pl[xf];
        mem_copy(xb, po[xf], pl[xf]);
        vt_extra = xb;
        let txs = fld(0, B_TXS);
        let ntx = pl[txs];
        if ntx > 0 {
            n_txtry = n_txtry + 1;
            enc_init();
            enc_tx_2718(pv[txs]);
            mem_copy(mt, wb, wp);
            let mn = wp;
            store8(mt + mn - 1, load8(mt + mn - 1) ^ 0x55);
            mp_add(mt, mn);
            mp_add(bufaddr(junk), 3);
            let k = 0;
            while k < ntx fuel 65536 {
                enc_init();
                enc_tx_2718(pv[txs] + k);
                mp_add(wb, wp);
                if k == 0 {
                    mp_add(wb, wp);
                }
                k = k + 1;
            }
            if ptx_n > 0 {
                mp_add(ptx, ptx_n);
            }
            if pptx_n > 0 {
                keccak256(pptx, pptx_n, hh);
                mp_unseen(hh);
                mp_add(pptx, pptx_n);
            }
            mem_copy(pptx, ptx, ptx_n);
            pptx_n = ptx_n;
            enc_init();
            enc_tx_2718(pv[txs]);
            mem_copy(ptx, wb, wp);
            ptx_n = wp;
        }
        n_ptry = n_ptry + 1;
        if held_on == 1 {
            n_phtry = n_phtry + 1;
        }
        let pr = node_propose(par, pview, ms, pout);
        vt_extra_n = 0;
        if pr == 1 && mem_eq(pout, bh, 32) == 1 {
            n_pmatch = n_pmatch + 1;
            if ntx > 0 {
                n_txmatch = n_txmatch + 1;
            }
            if held_on == 1 {
                n_phmatch = n_phmatch + 1;
            }
        } else if n_ptry - n_pmatch <= 5 {
            wvw(16);
            put(' ');
            put_num(num);
            put(' ');
            put_num(vt_propose_code);
            put(' ');
            put_num(ntx);
            put(' ');
            put_num(pr_nsel);
            put('\n');
        }
    }
    node_block(bh, raw, len);
    if num % 4 == 1 {
        mem_copy(held, bh, 32);
        held_on = 1;
        if num % 8 == 1 {
            n_chtry = n_chtry + 1;
            if node_certify(bh) == 1 {
                n_chold = n_chold + 1;
            }
        }
        return 0;
    }
    let r = node_verify(par, bh);
    held_on = 0;
    if r == 1 {
        n_ok = n_ok + 1;
    } else {
        wvw(11);
        put(' ');
        put_num(num);
        put(' ');
        put_num(r);
        put(' ');
        put_num(vt_last_code);
        put('\n');
    }
    if node_certify(bh) == 1 {
        n_cert = n_cert + 1;
    }
    node_finalized(bh, 0, num, 0, 0);
    return 0;
}

fn main() -> u64 {
    tempo_schemas();
    raw = arena_alloc(RAW_CAP);
    raw2 = arena_alloc(RAW_CAP);
    bh = arena_alloc(64);
    dg2 = arena_alloc(64);
    pout = arena_alloc(64);
    held = arena_alloc(64);
    ptx = arena_alloc(MP_MAXTX);
    pptx = arena_alloc(MP_MAXTX);
    hh = arena_alloc(32);
    xb = arena_alloc(65536);
    mt = arena_alloc(MP_MAXTX);
    junk[0] = 0x02;
    junk[1] = 0xc1;
    junk[2] = 0xff;
    if_txquiet = 1;
    pr_init();
    mp_enable();
    tmp = arena_alloc(64);
    pa = arena_alloc(64);
    pb = arena_alloc(64);
    pc = arena_alloc(1048576);
    read_in();
    let chain = 4217;
    let inited = 0;
    let num = 0;
    while 1 fuel 100000000 {
        let tag = get_tag();
        if tag == 0 {
            break;
        }
        if tag == 'V' {
            // V <fork ordinal> <activation timestamp | n>: the chain spec
            if imp_v_line() != 0 {
                exit(41);
            }
        } else if tag == 'C' {
            chain = get_dec();
        } else if tag == 'E' {
            // E <epoch length>: boundaries get the CurrentCommittee system
            // call and, from T15, the DKG outcome check
            let el = get_dec();
            imp_epoch_len = el;
            if_epoch_len = el;
        } else if tag == 'K' {
            skip_line();
        } else if tag == 'B' {
            if inited == 0 {
                imp_init(chain);
                vt_init();
                inited = 1;
            }
            num = get_dec();
            get_hex(bh);
            get_dec();
            prestate_reset();
        } else if tag == 'T' {
            get_hex(tmp);
        } else if tag == 'A' {
            get_hex(pa);
            get_hex(pb);
            let pnonce = get_dec();
            let cl = get_hex(pc);
            prestate_account(pa, pb, pnonce, pc, cl);
        } else if tag == 'S' {
            get_hex(pa);
            get_hex(pb);
            get_hex(pc);
            prestate_slot(pa, pb, pc);
        } else if tag == 'W' {
            let wl = get_hex(pc);
            witness_node(pc, wl);
        } else if tag == 'H' || tag == 'X' || tag == 'Y' || tag == 'Z' || tag == 'G' {
            skip_line();
        } else if tag == 'F' {
            get_hex(tmp);
        } else if tag == 'R' {
            let n = get_hex(raw);
            do_block(num, n);
            flush();
        } else {
            exit(4);
        }
    }
    wvw(0);
    kv(1, n_blocks);
    kv(2, vt_n_valid);
    kv(3, vt_n_invalid);
    kv(4, vt_n_pending);
    kv(5, vt_n_final);
    kv(6, vt_n_finfail);
    kv(7, n_neg_ok);
    kv(8, n_neg);
    kv(9, n_miss_ok);
    kv(10, n_cert);
    kv(13, vt_n_baddig);
    kv(14, n_ptry);
    kv(15, n_pmatch);
    kv(17, n_phtry);
    kv(18, n_phmatch);
    kv(19, n_txtry);
    kv(20, n_txmatch);
    kv(21, vt_n_prop_tx);
    kv(22, vt_n_build_retry);
    kv(23, mp_n_in);
    kv(24, mp_n_dup);
    kv(25, mp_n_inc);
    kv(26, mp_n_bad);
    kv(27, mp_n_seen);
    kv(28, mp_n_strike);
    kv(29, vt_n_build_empty);
    kv(30, n_chtry);
    kv(31, n_chold);
    kv(32, vt_n_build_stale);
    kv(33, vt_n_build_gap);
    put('\n');
    flush();
    return 0;
}

