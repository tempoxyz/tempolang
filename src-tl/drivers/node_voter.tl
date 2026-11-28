// Voter hook driver (node lane): runs node/voter.tl's validator hooks over
// a vector file (node/fetch.sh lines with A/S/W prestate and witnesses, as
// drivers/node_import.tl reads). The first block anchors the node; for each
// later block, in order:
//   vt_node_verify of a digest whose bytes never arrived     -> must be 2
//   vt_node_block + vt_node_verify of the block with one state-root byte flipped
//                                                         -> must be 0
//   vt_node_block + vt_node_verify(tip, digest) of the block    -> 1 expected
//   vt_node_certify(digest)                                  -> 1 expected
//   vt_node_finalized(digest, 0, number, 0, 0)               -> tip moves
// Every eighth block (number 1 mod 8) is only held and then certified:
// vt_node_certify verifies a held block itself (a restarted validator's
// notarize vote comes from its journal, so it never verified the block it
// must certify) and must give 1 (certify_held of certify_held_tried).
// It prints one summary line (plus "vbad <number> <verify> <code>" for a
// real block that did not verify, "vneg <number> <verify>" for a mutant
// that was not rejected).
//
// Before a block is verified, vt_node_propose builds on its parent with the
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
// counters. A "P <hex>" line adds those bytes to the mempool right away (a
// transaction only sent to this validator, ahead of the next block's).

var wv: [u8; 704] = "voter blocks valid invalid pending final finfail neg_rejected neg_total missing_pending certified vbad vneg baddig propose_tried propose_match pbad propose_held propose_held_match txblock_tried txblock_match txs_built build_retry mp_in mp_dup mp_inc mp_bad mp_seen mp_strike build_empty certify_held_tried certify_held nonce_stale nonce_gap build_skip build_cut build_fee build_time build_expired build_fallback propose_ok fed_swapped fed_again nocontext_tried nocontext_same decoy_tried decoy_built decoy_match self_kept exec cached build_basefee journal_max rcw_taken ";
var pout: u64;
var pdec: u64;              // a decoy proposal's digest
var n_dtry: u64;
var n_dbuilt: u64;
var n_dmatch: u64;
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
// Every fourth block (number 1 mod 4) is only held (vt_node_block, never
// verified or finalized on its own): the next block's proposal is built on
// that unverified parent (vt_node_propose verifies it first) and must match.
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
// Adjacent txs of one sender on its account nonce are fed in swapped order
// (n_swap); the last fed block's 0x76 txs on a nonce key are fed again
// (n_refeed, at most 256, PRV_CAP bytes).
const PRV_CAP = 1048576;
var prv: u64;
var prv_len: [u64; 256];
var prv_n: u64;
var n_swap: u64;
var n_refeed: u64;
var n_pok: u64;
var n_nctry: u64;
var n_ncsame: u64;
const BT_N = 4096;
var bt: u64;                // the block's tx hashes (BT_N * 32)
var sa: u64;
var sb: u64;
var vargs: [u8; 32];
// Argument 2: finalize each block that many blocks late (lag), so every
// verification and proposal runs on a chain of unfinalized ancestors, as
// on a loaded validator. Each real verification and proposal is timed
// (the "bench" line: p50 / p99 / max in microseconds).
const VO_TN = 8192;
var lag: u64;
var vo_nw: u64;                   // argument 3: recovery workers
var first: u64;
var head: u64;              // the last block given (verified or held)
var parb: u64;              // 32: its copy, the parent
var ring: u64;              // 256 * 32: digests by number
var vo_clk: u64;            // 16
var vo_vt: u64;              // VO_TN samples
@capacity(VO_TN, drop) var vo_vn: u64;
var vo_bt: u64;
@capacity(VO_TN, drop) var vo_bn: u64;
var vo_nt: u64;             // the state-root mutants' verifications: a block
@capacity(VO_TN, drop) var vo_nn: u64;            // executed in full on its ancestors
var vo_t0: u64;

fn vo_us() -> u64 {
    syscall6(228, 1, vo_clk, 0, 0, 0, 0);
    return load64(vo_clk) * 1000000 + load64(vo_clk + 8) / 1000;
}

// Sorts a[0..n) and prints " <name>_n= <name>_p50_us= _p99_us= _max_us=".
fn vo_pct(a: u64, n: u64, c0: u64, c1: u64) -> u64 {
    let i = 1;
    while i < n fuel VO_TN {
        let v = load64(a + 8 * i);
        let j = i;
        while j > 0 && load64(a + 8 * (j - 1)) > v fuel VO_TN {
            store64(a + 8 * j, load64(a + 8 * (j - 1)));
            j = j - 1;
        }
        store64(a + 8 * j, v);
        i = i + 1;
    }
    let k = 0;
    while k < 4 fuel 4 {
        put(' '); put(c0); put(c1); put('_');
        let v = 0;
        if k == 0 {
            put('n'); v = n;
        } else if n > 0 {
            let q = n - 1;
            if k == 1 {
                put('p'); put('5'); put('0'); q = (n - 1) / 2;
            } else if k == 2 {
                put('p'); put('9'); put('9'); q = (n - 1) * 99 / 100;
            } else {
                put('m'); put('a'); put('x');
            }
            v = load64(a + 8 * q);
        }
        if k > 0 {
            put('_'); put('u'); put('s');
        }
        put('=');
        put_num(v);
        k = k + 1;
    }
    return 0;
}

// 1 when decoded tx t uses its sender's account nonce (not a 0x76 nonce key).
fn vo_acct(t: u64) -> u64 {
    if TxType(po[t]) != TxType.Tempo {
        return 1;
    }
    return pl[fld(pv[t], T_NONCE_KEY)] == 0;
}

fn wvw(k: u64) -> u64 {
    let i = 0;
    while k > 0 fuel 704 {
        if wv[i] == ' ' {
            k = k - 1;
        }
        i = i + 1;
    }
    while wv[i] != ' ' fuel 704 {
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

@grant(decode) fn do_block(num: u64, len: u64) -> u64 {
    n_blocks = n_blocks + 1;
    if anchored == 0 {
        if vt_anchor(raw, len) == 0 {
            anchored = 1;
            first = num;
        }
        return 0;
    }
    par = bufaddr(vt_tip);
    if held_on == 1 {
        par = held;
    }
    if lag > 0 && num > first + 1 {
        mem_copy(parb, head, 32);
        par = parb;
    }
    mem_copy(dg2, bh, 32);
    store8(dg2 + 31, load8(dg2 + 31) ^ 1);
    if vt_node_verify(par, dg2) == 2 {
        n_miss_ok = n_miss_ok + 1;
    }
    // (not on a held parent: verifying the mutant would verify the parent)
    if held_on == 0 && vt_decode(raw, len) == 0 {
        let sr = po[fld(imp_inner(fld(0, 0)), I_STATE_ROOT)] - raw;
        mem_copy(raw2, raw, len);
        store8(raw2 + sr, load8(raw2 + sr) ^ 0x40);
        if vt_decode(raw2, len) == 0 {
            mem_copy(dg2, bufaddr(imp_hash), 32);
            vt_node_block(dg2, raw2, len);
            n_neg = n_neg + 1;
            let tn = vo_us();
            let r2 = vt_node_verify(par, dg2);
            if vo_nn < VO_TN {
                store64(vo_nt + 8 * vo_nn, vo_us() - tn);
                vo_nn = vo_nn + 1;
            }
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
    // A block without a consensus context (a --dev chain's) cannot come
    // out the same: there the proposal must carry the block's transactions,
    // in its order (nocontext_same of nocontext_tried).
    if num % 4 != 1 && vt_decode(raw, len) == 0 && pl[fld(0, 0)] >= 4 {
        let hdr = fld(0, 0);
        let hasc = pl[hdr] >= 5;
        let inner = imp_inner(hdr);
        let ms = imp_ms(hdr);
        let pview = num;
        vt_ctx_epoch = 0;
        vt_ctx_pview = 0;
        hd_zero(bufaddr(vt_ctx_leader), 32);
        if hasc {
            let c = fld(hdr, 4);
            pview = pv[fld(c, 1)];
            vt_ctx_epoch = pv[fld(c, 0)];
            vt_ctx_pview = pv[fld(c, 2)];
            mem_copy(bufaddr(vt_ctx_leader), po[fld(c, 3)], 32);
        }
        mem_copy(vt_fee_recipient, po[fld(inner, I_BENEFICIARY)], 20);
        let xf = fld(inner, I_EXTRA);
        vt_extra_n = pl[xf];
        mem_copy(xb, po[xf], pl[xf]);
        vt_extra = xb;
        let txs = fld(0, B_TXS);
        let ntx = pl[txs];
        let bk = 0;
        while bk < ntx && bk < BT_N fuel BT_N {
            enc_init();
            enc_tx_2718(pv[txs] + bk);
            keccak256(wb, wp, bt + bk * 32);
            bk = bk + 1;
        }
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
                let t = pv[txs] + k;
                if k + 1 < ntx && vo_acct(t) == 1 && vo_acct(t + 1) == 1 && recover_sender(t, sa) == IF_OK && recover_sender(t + 1, sb) == IF_OK && mem_eq(sa, sb, 20) == 1 {
                    // the next nonce first: parked until this one is taken
                    enc_init();
                    enc_tx_2718(t + 1);
                    mp_add(wb, wp);
                    n_swap = n_swap + 1;
                }
                enc_init();
                enc_tx_2718(t);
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
            // the last fed block's 0x76 txs on a nonce key, their
            // inclusion forgotten: a used 2D nonce, an expiring nonce
            // seen or expired
            let r = 0;
            let ro = 0;
            while r < prv_n fuel 256 {
                keccak256(prv + ro, prv_len[r], hh);
                mp_unseen(hh);
                mp_add(prv + ro, prv_len[r]);
                n_refeed = n_refeed + 1;
                ro = ro + prv_len[r];
                r = r + 1;
            }
            prv_n = 0;
            ro = 0;
            k = 0;
            while k < ntx && prv_n < 256 fuel 65536 {
                let t = pv[txs] + k;
                if vo_acct(t) == 0 {
                    enc_init();
                    enc_tx_2718(t);
                    if ro + wp <= PRV_CAP {
                        mem_copy(prv + ro, wb, wp);
                        prv_len[prv_n] = wp;
                        prv_n = prv_n + 1;
                        ro = ro + wp;
                    }
                }
                k = k + 1;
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
        // Every block with transactions numbered 3 mod 8: first a decoy
        // proposal of ours in another view, verified like any proposal and
        // never finalized (as one nullified); its transactions must stay
        // in the mempool, so the real proposal still comes out as the block.
        // the workers fork once the chain is loaded (as the validator's
        // node_start, after imp_init)
        if vo_nw > 0 && rcw_n == 0 {
            rcw_start(vo_nw);
        }
        rcw_dispatch();
        rcw_drain();
        let decoy = 0;
        if ntx > 0 && num % 8 == 3 {
            n_dtry = n_dtry + 1;
            if vt_node_propose(par, pview + 1000000, ms, pdec) == 1 && pr_nsel == ntx && mem_eq(pdec, bh, 32) == 0 {
                n_dbuilt = n_dbuilt + 1;
                decoy = 1;
            }
        }
        let t0 = vo_us();
        let pr = vt_node_propose(par, pview, ms, pout);
        if vo_bn < VO_TN {
            store64(vo_bt + 8 * vo_bn, vo_us() - t0);
            vo_bn = vo_bn + 1;
        }
        vt_extra_n = 0;
        if pr == 1 {
            n_pok = n_pok + 1;
            if decoy == 1 && mem_eq(pout, bh, 32) == 1 {
                n_dmatch = n_dmatch + 1;
            }
        }
        if hasc == 0 {
            n_nctry = n_nctry + 1;
            let same = pr == 1 && pr_nsel == ntx && ntx <= BT_N;
            let i = 0;
            while same && i < ntx fuel BT_N {
                if mem_eq(mp_h + pr_sel[i] * 32, bt + i * 32, 32) == 0 {
                    same = 0;
                }
                i = i + 1;
            }
            if same {
                n_ncsame = n_ncsame + 1;
            } else if n_nctry - n_ncsame <= 5 {
                put('n'); put('c'); put('b'); put('a'); put('d'); put(' ');
                put_num(num); put(' '); put_num(pr); put(' '); put_num(vt_propose_code); put(' ');
                put_num(ntx); put(' '); put_num(pr_nsel); put('\n');
            }
        }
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
    vt_node_block(bh, raw, len);
    mem_copy(head, bh, 32);
    mem_copy(ring + (num % 256) * 32, bh, 32);
    if num % 4 == 1 {
        mem_copy(held, bh, 32);
        held_on = 1;
        if num % 8 == 1 {
            n_chtry = n_chtry + 1;
            if vt_node_certify(bh) == 1 {
                n_chold = n_chold + 1;
            }
        }
        return 0;
    }
    // with the consensus context the voter sets (the block's own), as a
    // validator verifies a proposal, its own included
    if vt_decode(raw, len) == 0 && pl[fld(0, 0)] >= 5 {
        let c = fld(fld(0, 0), 4);
        vt_ctx_epoch = pv[fld(c, 0)];
        vt_ctx_view = pv[fld(c, 1)];
        vt_ctx_pview = pv[fld(c, 2)];
        mem_copy(bufaddr(vt_ctx_leader), po[fld(c, 3)], 32);
        vt_ctx_on = 1;
    }
    let tv = vo_us();
    let r = vt_node_verify(par, bh);
    vt_ctx_on = 0;
    if vo_vn < VO_TN {
        store64(vo_vt + 8 * vo_vn, vo_us() - tv);
        vo_vn = vo_vn + 1;
    }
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
    if vt_node_certify(bh) == 1 {
        n_cert = n_cert + 1;
    }
    if lag == 0 {
        vt_node_finalized(bh, 0, num, 0, 0);
    } else if num > first + lag {
        vt_node_finalized(ring + ((num - lag) % 256) * 32, 0, num - lag, 0, 0);
    }
    return 0;
}

fn main() -> u64 {
    tempo_schemas();
    raw = arena_alloc(RAW_CAP);
    raw2 = arena_alloc(RAW_CAP);
    bh = arena_alloc(64);
    dg2 = arena_alloc(64);
    pout = arena_alloc(64);
    pdec = arena_alloc(64);
    held = arena_alloc(64);
    ptx = arena_alloc(MP_MAXTX);
    pptx = arena_alloc(MP_MAXTX);
    hh = arena_alloc(32);
    xb = arena_alloc(65536);
    mt = arena_alloc(MP_MAXTX);
    prv = arena_alloc(PRV_CAP);
    bt = arena_alloc(BT_N * 32);
    sa = arena_alloc(32);
    sb = arena_alloc(32);
    // argument 1: seal each build after that many executed txs (the build
    // deadline's cut, made deterministic)
    let an = 0;
    if argc() > 1 {
        an = argv(1, vargs, 0, 31);
    }
    let ai = 0;
    while ai < an fuel 32 {
        vt_build_maxtx = vt_build_maxtx * 10 + vargs[ai] - '0';
        ai = ai + 1;
    }
    an = 0;
    if argc() > 2 {
        an = argv(2, vargs, 0, 31);
    }
    ai = 0;
    while ai < an fuel 32 {
        lag = lag * 10 + vargs[ai] - '0';
        ai = ai + 1;
    }
    // argument 3: that many sender recovery workers (propose.tl
    // rcw_start); each proposal waits for them to finish what was posted,
    // so it must come out as without them
    let nw = 0;
    an = 0;
    if argc() > 3 {
        an = argv(3, vargs, 0, 31);
    }
    ai = 0;
    while ai < an fuel 32 {
        nw = nw * 10 + vargs[ai] - '0';
        ai = ai + 1;
    }
    head = arena_alloc(32);
    parb = arena_alloc(32);
    ring = arena_alloc(256 * 32);
    vo_clk = arena_alloc(16);
    vo_vt = arena_alloc(8 * VO_TN);
    vo_bt = arena_alloc(8 * VO_TN);
    vo_nt = arena_alloc(8 * VO_TN);
    vo_t0 = vo_us();
    junk[0] = 0x02;
    junk[1] = 0xc1;
    junk[2] = 0xff;
    if_txquiet = 1;
    pr_init();
    mp_enable();
    vo_nw = nw;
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
                px_exit(41);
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
            get_hex(bh, 64);
            get_dec();
            prestate_reset();
        } else if tag == 'T' {
            get_hex(tmp, 64);
        } else if tag == 'A' {
            get_hex(pa, 64);
            get_hex(pb, 64);
            let pnonce = get_dec();
            let cl = get_hex(pc, 1048576);
            prestate_account(pa, pb, pnonce, pc, cl);
        } else if tag == 'S' {
            get_hex(pa, 64);
            get_hex(pb, 64);
            get_hex(pc, 1048576);
            prestate_slot(pa, pb, pc);
        } else if tag == 'W' {
            let wl = get_hex(pc, 1048576);
            witness_node(pc, wl);
        } else if tag == 'H' || tag == 'X' || tag == 'Y' || tag == 'Z' || tag == 'G' {
            skip_line();
        } else if tag == 'P' {
            let pn = get_hex(pc, 1048576);
            mp_add(pc, pn);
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
    kv(34, vt_n_build_skip);
    kv(35, vt_n_build_cut);
    kv(36, vt_n_build_fee);
    kv(37, vt_n_build_time);
    kv(38, vt_n_build_expired);
    kv(39, vt_n_build_fallback);
    kv(40, n_pok);
    kv(41, n_swap);
    kv(42, n_refeed);
    kv(43, n_nctry);
    kv(44, n_ncsame);
    kv(45, n_dtry);
    kv(46, n_dbuilt);
    kv(47, n_dmatch);
    kv(48, vt_n_self);
    kv(49, vt_n_exec);
    kv(50, vt_n_cached);
    kv(51, vt_n_build_basefee);
    kv(52, st_jmax);
    kv(53, vt_n_rcw_hit);
    imp_px_summary();            // with TL_PAR only
    put('\n');
    put('b'); put('e'); put('n'); put('c'); put('h'); put(' '); put('l'); put('a'); put('g'); put('=');
    put_num(lag);
    vo_pct(vo_vt, vo_vn, 'v', 'f');
    vo_pct(vo_bt, vo_bn, 'b', 'd');
    vo_pct(vo_nt, vo_nn, 'n', 'v');
    put(' '); put('m'); put('s'); put('=');
    put_num((vo_us() - vo_t0) / 1000);
    put('\n');
    // node/pr_held.tl: "held <blocks marked> <entries marked> <selection
    // skips without a state read> <replay/expiry drops that read state>"
    put('h'); put('e'); put('l'); put('d'); put(' ');
    put_num(vt_n_mh_blk); put(' ');
    put_num(vt_n_mh_mark); put(' ');
    put_num(vt_n_mh_skip); put(' ');
    put_num(wsub(vt_n_build_expired, vt_n_mh_skip));
    put('\n');
    flush();
    return 0;
}

@legacy;
