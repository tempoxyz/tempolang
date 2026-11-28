// Validator JSON-RPC driver (node lane): node/voter.tl's hooks and
// node/propose.tl's builder with the follower's JSON-RPC (node/rpc*.tl)
// joined by node/val_rpc.tl, as drivers/sx_validator.tl links them
// (scripts/node-devnet/build-validator.sh), over a follower input: node/fetch.sh
// lines (genesis alloc as A/S, then B/R blocks) with "J <request>" lines
// between blocks (tests/node/rpc_pool's fixtures). Each answer is printed
// as "rpc <json>", as drivers/node_follow.tl prints it. The genesis block
// anchors the node; then for each later block of the input:
//   vt_node_propose builds on the tip from the mempool, which holds only what
//   eth_sendRawTransaction admitted and node/rpc_pool.tl found pending
//   (pl_sink_add), with the block's timestamp, beneficiary and extra data;
//   the proposal is compared with the input's block: its transactions (the
//   same hashes in the same order: what the Rust node's pool picked) and
//   the roots and gas its execution gave (receipts root, logs bloom, gas
//   used, transactions root, and the state root);
//   mode s (argument 1 absent or "s"): the input's block is then verified
//     and committed, so the chain and every later answer stay the Rust
//     node's;
//   mode o: our proposal is committed instead (the chain is the tl
//     builder's own), and printed as "O B <number> <hash> <txs>" and
//     "O R <block>" lines a follower can import.
// "P <ms>" (not a fetch.sh line) proposes on the tip at timestamp ms and
// commits the proposal in both modes (a chain that mined nothing: the
// block the tl validator builds from what its pool holds), printing its
// transactions as "ptx <hash>". "X <hex>" sets the extra data of the next
// "P" proposal (a DKG outcome at an epoch's last block, which tempo's
// CurrentCommittee call reads from T8); a proposal without one has none.
// Each commit moves the RPC's head (node/voter.tl vt_committed). Prints
// "prop <number> txs=<input's> sel=<ours> same=<0|1> rcpt=<0|1> sr=<0|1>"
// per proposal (rcpt: the same transactions root, receipts root, logs
// bloom and gas used; sr: the same state root, which on our own chain
// differs from the block after the first, the parent hash being in state
// by EIP-2935) and one summary line.

var wv: [u8; 512] = "valrpc blocks proposed propose_ok same_txs same_receipts same_state txs_input txs_built committed commit_fail rpc_sink rpc_del rpc_blocks mp_in mp_dup mp_inc mp_bad mp_seen mp_strike own_blocks extra_proposals rx_kept rx_again hx_keep hx_hit ";
var vargs: [u8; 32];
var mode: u64;
var pout: u64;
var xb: u64;
var bt: u64;                // the input block's tx hashes (BT_N * 32)
var rr: u64;                // 32 x 5: the input block's state, tx, receipts roots, bloom (256)
var pa: u64;
var pb: u64;
var pc: u64;
var anchored: u64;
var n_blocks: u64;
var n_prop: u64;
var n_pok: u64;
var n_same: u64;
var n_roots: u64;
var n_sroot: u64;
var n_txin: u64;
var n_txbuilt: u64;
var n_commit: u64;
var n_cfail: u64;
var n_own: u64;
var n_extra: u64;
var last_ms: u64;
const BT_N = 4096;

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

fn put0x(a: u64, n: u64) -> u64 {
    put('0');
    put('x');
    put_hex(a, n);
    return 0;
}

// The pool after block num finalized: "mp <num> live= seen= inc= lx="
// (lx: the xor of its live entries' hash keys), which tests/node/val_rpc
// compares with TL_FIN_HX on and off (node/pr_hx.tl).
fn mp_state(num: u64) -> u64 {
    let x = 0;
    let s = 0;
    while s < MP_N fuel MP_N {
        if mp_st[s] != MP_FREE {
            x = x ^ load64(mp_h + s * 32);
        }
        s = s + 1;
    }
    put('m'); put('p'); put(' ');
    put_num(num);
    put(' '); put('l'); put('i'); put('v'); put('e'); put('=');
    put_num(mp_live);
    put(' '); put('s'); put('e'); put('e'); put('n'); put('=');
    put_num(mp_n_seen);
    put(' '); put('i'); put('n'); put('c'); put('=');
    put_num(mp_inc_n);
    put(' '); put('l'); put('x'); put('=');
    put_num(x);
    put(10);
    return 0;
}

// Commits the kept block with digest d (verified first). 1 when it is the tip.
fn commit(d: u64, num: u64) -> u64 {
    if vt_node_verify(bufaddr(vt_tip), d) != 1 {
        n_cfail = n_cfail + 1;
        return 0;
    }
    vt_node_finalized(d, 0, num, 0, 0);
    mp_state(num);
    if mem_eq(bufaddr(vt_tip), d, 32) == 0 {
        n_cfail = n_cfail + 1;
        return 0;
    }
    n_commit = n_commit + 1;
    return 1;
}

// Our proposal on the tip at ms with the beneficiary and extra data set.
// Writes its digest to pout; 1 built.
fn propose(num: u64, ms: u64) -> u64 {
    n_prop = n_prop + 1;
    vt_ctx_epoch = 0;
    vt_ctx_pview = 0;
    hd_zero(bufaddr(vt_ctx_leader), 32);
    let r = vt_node_propose(bufaddr(vt_tip), num, ms, pout);
    vt_extra_n = 0;
    if r == 1 {
        n_pok = n_pok + 1;
        n_txbuilt = n_txbuilt + pr_nsel;
    }
    return r;
}

// The tip (just committed) as follower input lines.
fn emit_own(d: u64, num: u64) -> u64 {
    put('O'); put(' '); put('B'); put(' ');
    put_num(num);
    put(' ');
    put0x(d, 32);
    put(' ');
    put_num(pr_nsel);
    put(10);
    put('O'); put(' '); put('R'); put(' ');
    put0x(vt_tip_raw, vt_tip_len);
    put(10);
    n_own = n_own + 1;
    return 0;
}

@grant(decode) fn do_block(num: u64, len: u64) -> u64 {
    n_blocks = n_blocks + 1;
    if anchored == 0 {
        if vt_anchor(raw, len) == 0 {
            anchored = 1;
            vr_anchor(raw, len);
            if vt_decode(raw, len) == 0 {
                last_ms = imp_ms(fld(0, 0));
            }
        }
        return 0;
    }
    if vt_decode(raw, len) != 0 {
        n_cfail = n_cfail + 1;
        return 0;
    }
    // the input block: its transactions, roots, gas, timestamp, beneficiary, extra
    let hdr = fld(0, 0);
    let inner = imp_inner(hdr);
    let ms = imp_ms(hdr);
    last_ms = ms;
    mem_copy(vt_fee_recipient, po[fld(inner, I_BENEFICIARY)], 20);
    let xf = fld(inner, I_EXTRA);
    vt_extra_n = pl[xf];
    mem_copy(xb, po[xf], pl[xf]);
    vt_extra = xb;
    mem_copy(rr, po[fld(inner, I_STATE_ROOT)], 32);
    mem_copy(rr + 32, po[fld(inner, I_TX_ROOT)], 32);
    mem_copy(rr + 64, po[fld(inner, I_RECEIPTS_ROOT)], 32);
    mem_copy(rr + 96, po[fld(inner, I_BLOOM)], 256);
    let gas = imp_u(hdr, I_GAS_USED);
    let txs = fld(0, B_TXS);
    let ntx = pl[txs];
    n_txin = n_txin + ntx;
    let k = 0;
    while k < ntx && k < BT_N fuel BT_N {
        enc_init();
        enc_tx_2718(pv[txs] + k);
        keccak256(wb, wp, bt + k * 32);
        k = k + 1;
    }
    let pr = propose(num, ms);
    let same = 0;
    let roots = 0;
    let sroot = 0;
    if pr == 1 {
        same = pr_nsel == ntx && ntx <= BT_N;
        let i = 0;
        while same && i < ntx fuel BT_N {
            if mem_eq(mp_h + pr_sel[i] * 32, bt + i * 32, 32) == 0 {
                same = 0;
            }
            i = i + 1;
        }
        let s = vt_find(pout);
        if s != VT_NONE && vt_decode(vt_raw[s], vt_len[s]) == 0 {
            let h2 = fld(0, 0);
            let in2 = imp_inner(h2);
            roots = mem_eq(rr + 32, po[fld(in2, I_TX_ROOT)], 32) == 1 && mem_eq(rr + 64, po[fld(in2, I_RECEIPTS_ROOT)], 32) == 1 && mem_eq(rr + 96, po[fld(in2, I_BLOOM)], 256) == 1 && imp_u(h2, I_GAS_USED) == gas;
            sroot = mem_eq(rr, po[fld(in2, I_STATE_ROOT)], 32);
        }
    }
    if same {
        n_same = n_same + 1;
    }
    if roots {
        n_roots = n_roots + 1;
    }
    if sroot == 1 {
        n_sroot = n_sroot + 1;
    }
    put('p'); put('r'); put('o'); put('p'); put(' ');
    put_num(num);
    put(' '); put('t'); put('x'); put('s'); put('=');
    put_num(ntx);
    put(' '); put('s'); put('e'); put('l'); put('=');
    put_num(pr_nsel * pr);
    put(' '); put('s'); put('a'); put('m'); put('e'); put('=');
    put_num(same);
    put(' '); put('r'); put('c'); put('p'); put('t'); put('=');
    put_num(roots);
    put(' '); put('s'); put('r'); put('=');
    put_num(sroot);
    if pr != 1 {
        put(' '); put('c'); put('o'); put('d'); put('e'); put('=');
        put_num(vt_propose_code);
    }
    put(10);
    if mode == 1 && pr == 1 {
        if commit(pout, num) == 1 {
            emit_own(pout, num);
        }
        return 0;
    }
    vt_node_block(bh, raw, len);
    commit(bh, num);
    return 0;
}

// "P <ms>": a block on the tip from what the pool holds, committed.
fn do_extra(ms: u64) -> u64 {
    n_extra = n_extra + 1;
    // ends the genesis load when no block followed it (st_load_done)
    prestate_reset();
    let num = vt_tip_num + 1;
    hd_zero(vt_fee_recipient, 20);
    if ms <= last_ms {
        ms = last_ms + 1000;
    }
    last_ms = ms;
    if propose(num, ms) != 1 {
        put('p'); put('r'); put('o'); put('p'); put(' ');
        put_num(num);
        put(' '); put('f'); put('a'); put('i'); put('l'); put(' ');
        put_num(vt_propose_code);
        put(10);
        return 0;
    }
    let i = 0;
    while i < pr_nsel fuel PR_MAXTX {
        put('p'); put('t'); put('x'); put(' ');
        put0x(mp_h + pr_sel[i] * 32, 32);
        put(10);
        i = i + 1;
    }
    let n = pr_nsel;
    if commit(pout, num) == 1 {
        emit_own(pout, num);
    }
    put('p'); put('r'); put('o'); put('p'); put(' ');
    put_num(num);
    put(' '); put('s'); put('e'); put('l'); put('=');
    put_num(n);
    put(10);
    return 0;
}

// No peers to gossip to (node/val_rpc.tl).
fn node_gossip_tx(p: u64, n: u64) -> u64 {
    return 0;
}

fn dw_announce(p: u64, n: u64, h32: u64) -> u64 {
    return 0;
}

fn main() -> u64 {
    tempo_schemas();
    raw = arena_alloc(RAW_CAP);
    bh = arena_alloc(64);
    pout = arena_alloc(64);
    xb = arena_alloc(65536);
    bt = arena_alloc(BT_N * 32);
    rr = arena_alloc(512);
    tmp = arena_alloc(64);
    pa = arena_alloc(64);
    pb = arena_alloc(64);
    pc = arena_alloc(1048576);
    if argc() > 1 {
        argv(1, vargs, 0, 31);
        if vargs[0] == 'o' {
            mode = 1;
        }
    }
    if_txquiet = 1;
    pr_init();
    // the RPC store and pool (no listener: J lines only), the pool's sink on
    if vr_listen(0) != 0 {
        px_exit(42);
    }
    vr_on = 1;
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
            if imp_v_line() != 0 {
                px_exit(41);
            }
        } else if tag == 'C' {
            chain = get_dec();
        } else if tag == 'E' {
            let el = get_dec();
            imp_epoch_len = el;
            if_epoch_len = el;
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
        } else if tag == 'R' {
            let n = get_hex(raw, RAW_CAP);
            do_block(num, n);
            flush();
        } else if tag == 'J' {
            rpc_line();
        } else if tag == 'X' {
            vt_extra_n = get_hex(xb, 65536);
            vt_extra = xb;
        } else if tag == 'P' {
            do_extra(get_dec());
            flush();
        } else {
            skip_line();
        }
    }
    wvw(0);
    kv(1, n_blocks);
    kv(2, n_prop);
    kv(3, n_pok);
    kv(4, n_same);
    kv(5, n_roots);
    kv(6, n_sroot);
    kv(7, n_txin);
    kv(8, n_txbuilt);
    kv(9, n_commit);
    kv(10, n_cfail);
    kv(11, vr_n_sink);
    kv(12, vr_n_del);
    kv(13, vr_n_blk);
    kv(14, mp_n_in);
    kv(15, mp_n_dup);
    kv(16, mp_n_inc);
    kv(17, mp_n_bad);
    kv(18, mp_n_seen);
    kv(19, mp_n_strike);
    kv(20, n_own);
    kv(21, n_extra);
    kv(22, vt_n_rxhit);
    kv(23, vt_n_rx);
    kv(24, vt_n_hxkeep);
    kv(25, mp_n_hxhit);
    put(10);
    flush();
    return 0;
}
@legacy;
