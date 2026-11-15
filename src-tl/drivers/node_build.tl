// Offline block builder bench (scripts/node-build/bench.sh): the full-state
// validator's mempool, selection, execution, roots and seal (node/mempool.tl,
// node/propose.tl over node/voter.tl and node/import.tl) with no consensus
// and no network. stdin:
//   C, V, A and S lines and the E line of src-tl/node/genesis.sh <genesis> -
//     (block 0 is built from the alloc's state root, as val_glue does)
//   F <address, 40 hex>        an alloc account at nonce 1 holding 2^100
//                              units of pathUSD (0x20c0..00) and of
//                              AlphaUSD (0x20c0..01)
//   X <sender> <kind> 0x<signed EIP-2718 bytes>   drivers/node_load.tl's
//                              lines (H lines are skipped)
// usage: node_build <block ms> <feed> <recovery workers> <max blocks> [chain]
//   block ms: each block's timestamp step (default 500)
//   feed: transactions added to the mempool before each block (0: as many
//     as the mempool holds before the first, the rest as room frees)
//   recovery workers: propose.tl rcw_start (0: senders recovered in the
//     selection's classification)
//   max blocks: stop after this many (0: when the mempool is empty)
//   chain: 1 prints the chain for a check by another node: the funding as
//     S lines, then "B <n> <hash> 0" and "R <block hex>" per block from 0
// The first block's feed is added and its senders recovered before the
// clock starts. Then each block: the next block's feed through mp_add
// (admit) and posted to the recovery workers (post), which recover those
// senders while this block is built, as a validator's workers do while it
// builds or votes; node_propose on the tip (prop: the selection's
// classification, which takes the workers' senders or recovers the rest
// itself, lane nonce reads and merge, the execution, its state root, the
// seal, from propose.tl's per-stage timers) and node_finalized (fin:
// commit, the mempool drops what the block included). Prints one
//   nb blk=<n> txs= gas= admit_us= post_us= prop_us= cls_us= lres_us=
//      merge_us= exec_us= root_us= seal_us= fin_us=
// line per block and a summary
//   RESULT blocks= txs= gas= built= all_built= total_us= tx_per_s=
//      mgas_per_s= admit_tx_s= select_tx_s= exec_tx_s= root_tx_s=
//      seal_tx_s= fin_tx_s= p50_txs= max_txs=
// (a stage's tx_s: the transactions over that stage's time alone; tx_per_s
// over all of them; all_built: 1 when every block was built and became the
// tip), with TL_PAR set followed by node/import.tl's par_* fields.

var nb_args: [u8; 32];
const NB_WN = 512;
var nb_w: [u8; NB_WN] = "admit_us post_us prop_us cls_us lres_us merge_us exec_us root_us seal_us fin_us live blocks txs gas built all_built total_us tx_per_s mgas_per_s admit_tx_s select_tx_s exec_tx_s root_tx_s seal_tx_s fin_tx_s prop_other_us p50_txs max_txs rcw_hit skip cut left ";
var nb_clk: u64;
var nb_e_nonce: u64;        // 8
var nb_e_ts: u64;
var nb_e_gl: u64;
var nb_e_bf: u64;
var nb_e_fl: u64;
var nb_e_bu: u64;
var nb_e_xb: u64;
var nb_e_diff: u64;         // 32
var nb_e_mix: u64;          // 32
var nb_e_cb: u64;           // 32 (20 used)
var nb_e_extra: u64;        // 65536
var nb_e_xn: u64;
var nb_e_zero: u64;         // 256 zero bytes
var nb_e_root: u64;         // 32
var nb_e_req: [u8; 64] = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855";
const NB_TXN = 4194304;     // transactions held
const NB_TXB = 1073741824;  // their bytes
var nb_txb: u64;
var nb_off: u64;            // NB_TXN x 8
var nb_len: u64;            // NB_TXN x 8
var nb_n: u64;
var nb_used: u64;
var nb_chain: u64;
var nb_gas: Gas;
var nb_tok0: u64;
var nb_tok1: u64;
var nb_big: u64;
var nb_zero: u64;           // 64 zero bytes
var nb_k: u64;
const NB_BN = 65536;
var nb_bt: u64;             // per block: transactions (NB_BN x 8)

fn nb_us() -> u64 {
    syscall6(228, 1, nb_clk, 0, 0, 0, 0);
    return load64(nb_clk) * 1000000 + load64(nb_clk + 8) / 1000;
}

fn nb_arg(i: u64, d: u64) -> u64 {
    if argc() <= i {
        return d;
    }
    let n = argv(i, nb_args, 0, 31);
    let v = 0;
    let k = 0;
    while k < n fuel 32 {
        v = v * 10 + nb_args[k] - '0';
        k = k + 1;
    }
    return v;
}

fn nb_kv(c0: u64, c1: u64, c2: u64, v: u64) -> u64 {
    put(' ');
    put(c0);
    if c1 != 0 {
        put(c1);
    }
    if c2 != 0 {
        put(c2);
    }
    put('=');
    put_num(v);
    return 0;
}

// " <word k of nb_w>=<v>".
fn nb_kw(k: u64, v: u64) -> u64 {
    put(' ');
    let i = 0;
    while k > 0 fuel NB_WN {
        if nb_w[i] == ' ' {
            k = k - 1;
        }
        i = i + 1;
    }
    while nb_w[i] != ' ' fuel NB_WN {
        put(nb_w[i]);
        i = i + 1;
    }
    put('=');
    put_num(v);
    return 0;
}

fn nb_hex(a: u64, n: u64) -> u64 {
    put('0');
    put('x');
    put_hex(a, n);
    return 0;
}

// The E line (genesis.sh with no RPC): block 0's header fields.
fn nb_gen_line() -> u64 {
    nb_e_nonce = arena_alloc(64);
    nb_e_diff = arena_alloc(64);
    nb_e_mix = arena_alloc(64);
    nb_e_cb = arena_alloc(64);
    nb_e_extra = arena_alloc(65536);
    nb_e_zero = arena_alloc(256);
    nb_e_root = arena_alloc(64);
    if get_hex(nb_e_nonce) != 8 {
        exit(61);
    }
    nb_e_ts = get_dec();
    nb_e_gl = get_dec();
    nb_e_bf = get_dec();
    nb_e_fl = get_dec();
    nb_e_bu = get_dec();
    nb_e_xb = get_dec();
    if get_hex(nb_e_diff) != 32 || get_hex(nb_e_mix) != 32 || get_hex(nb_e_cb) != 20 {
        exit(61);
    }
    nb_e_xn = get_hex(nb_e_extra);
    return 0;
}

// Block 0 from the E line over the loaded alloc, into raw; its length
// (node/val_glue.tl vg_gen_synth).
fn nb_gen_synth() -> u64 {
    if state_root(nb_e_root) != IF_OK {
        exit(62);
    }
    let req = arena_alloc(32);
    let i = 0;
    while i < 32 fuel 32 {
        store8(req + i, hex_val(nb_e_req[2 * i]) * 16 + hex_val(nb_e_req[2 * i + 1]));
        i = i + 1;
    }
    let z = imp_trim32(nb_e_diff);
    enc_init();
    let b = enc_list_begin();
    let h = enc_list_begin();
    enc_u64(0);
    enc_u64(0);
    enc_u64(nb_e_ts % 1000);
    let e = enc_list_begin();
    enc_str(nb_e_zero, 32);
    enc_str(imp_empty_ommers, 32);
    enc_str(nb_e_cb, 20);
    enc_str(nb_e_root, 32);
    enc_str(imp_empty_root, 32);
    enc_str(imp_empty_root, 32);
    enc_str(nb_e_zero, 256);
    enc_str(nb_e_diff + z, 32 - z);
    enc_u64(0);
    enc_u64(nb_e_gl);
    enc_u64(0);
    enc_u64(nb_e_ts);
    enc_str(nb_e_extra, nb_e_xn);
    enc_str(nb_e_mix, 32);
    enc_str(nb_e_nonce, 8);
    if (nb_e_fl & 1) != 0 {
        enc_u64(nb_e_bf);
    }
    if (nb_e_fl & 2) != 0 {
        enc_str(imp_empty_root, 32);
    }
    if (nb_e_fl & 4) != 0 {
        enc_u64(nb_e_bu);
        enc_u64(nb_e_xb);
        enc_str(nb_e_zero, 32);
    }
    if (nb_e_fl & 8) != 0 {
        enc_str(req, 32);
    }
    enc_list_end(e);
    enc_list_end(h);
    let t = enc_list_begin();
    enc_list_end(t);
    let o = enc_list_begin();
    enc_list_end(o);
    if (nb_e_fl & 2) != 0 {
        let w = enc_list_begin();
        enc_list_end(w);
    }
    enc_list_end(b);
    if cap_full != 0 || wp > RAW_CAP {
        exit(62);
    }
    let n = wp;
    mem_copy(raw, wb, n);
    return n;
}

// F: balances[addr] of both tokens as alloc slots (printed as S lines for
// the chain's check).
fn nb_fund(a20: u64) -> u64 {
    // nonce 1: an account that sent before (a first transaction pays for
    // the new account, 250k gas, which a devnet's warm senders do not)
    prestate_account(a20, nb_zero, 1, nb_zero, 0);
    if nb_chain == 1 {
        put('A'); put(' '); nb_hex(a20, 20); put(' '); nb_hex(nb_zero, 32); put(' '); put('1'); put(' '); put('0'); put('x'); put('\n');
    }
    np_bal_slot(nb_k, a20);
    prestate_slot(nb_tok0, nb_k, nb_big);
    prestate_slot(nb_tok1, nb_k, nb_big);
    if nb_chain == 1 {
        put('S'); put(' '); nb_hex(nb_tok0, 20); put(' '); nb_hex(nb_k, 32); put(' '); nb_hex(nb_big, 32); put('\n');
        put('S'); put(' '); nb_hex(nb_tok1, 20); put(' '); nb_hex(nb_k, 32); put(' '); nb_hex(nb_big, 32); put('\n');
    }
    return 0;
}

// Adds up to k held transactions to the mempool; the number added.
fn nb_feed(k: u64) -> u64 {
    let a = 0;
    while a < k && nb_used < nb_n fuel NB_TXN {
        if mp_live >= MP_N - 1 {
            break;
        }
        mp_add(nb_txb + load64(nb_off + 8 * nb_used), load64(nb_len + 8 * nb_used));
        nb_used = nb_used + 1;
        a = a + 1;
    }
    return a;
}

fn main() -> u64 {
    tempo_schemas();
    raw = arena_alloc(RAW_CAP);
    nb_clk = arena_alloc(16);
    let bh = arena_alloc(64);
    let out = arena_alloc(64);
    let tmp = arena_alloc(64);
    let pa = arena_alloc(64);
    let pb = arena_alloc(64);
    let pc = arena_alloc(1048576);
    nb_k = arena_alloc(64);
    nb_big = arena_alloc(32);
    nb_zero = arena_alloc(64);
    hd_zero(nb_zero, 64);
    nb_tok0 = arena_alloc(32);
    nb_tok1 = arena_alloc(32);
    let i = 0;
    while i < 32 fuel 32 {
        store8(nb_big + i, 0);
        if i < 20 {
            store8(nb_tok0 + i, 0);
            store8(nb_tok1 + i, 0);
        }
        i = i + 1;
    }
    store8(nb_big + 19, 16);           // 2^100
    store8(nb_tok0, 0x20);
    store8(nb_tok0 + 1, 0xc0);
    store8(nb_tok1, 0x20);
    store8(nb_tok1 + 1, 0xc0);
    store8(nb_tok1 + 19, 1);
    let bms = nb_arg(1, 500);
    let feed = nb_arg(2, 0);
    let nw = nb_arg(3, 0);
    let maxb = nb_arg(4, 0);
    nb_chain = nb_arg(5, 0);
    nb_txb = arena_alloc(NB_TXB);
    nb_off = arena_alloc(8 * NB_TXN);
    nb_len = arena_alloc(8 * NB_TXN);
    nb_bt = arena_alloc(8 * NB_BN);
    if_txquiet = 1;
    pr_init();
    mp_enable();
    read_in();
    let chain = 1337;
    let inited = 0;
    let anchored = 0;
    let txo = 0;
    let cnt = 0;
    while 1 fuel 100000000 {
        let tag = get_tag();
        if tag == 0 {
            break;
        }
        if tag == 'V' {
            if imp_v_line() != 0 {
                exit(41);
            }
        } else if tag == 'C' {
            chain = get_dec();
        } else if tag == 'E' {
            if inited == 0 {
                imp_init(chain);
                vt_init();
                inited = 1;
            }
            prestate_reset();
            nb_gen_line();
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
        } else if tag == 'F' {
            get_hex(pa);
            nb_fund(pa);
        } else if tag == 'X' {
            if anchored == 0 {
                if inited == 0 {
                    exit(60);
                }
                prestate_reset();
                let n0 = nb_gen_synth();
                if vt_anchor(raw, n0) != 0 {
                    exit(60);
                }
                anchored = 1;
                if nb_chain == 1 {
                    put('B'); put(' '); put('0'); put(' '); nb_hex(vt_tip, 32); put(' '); put('0'); put('\n');
                    put('R'); put(' '); nb_hex(raw, n0); put('\n');
                }
            }
            get_dec();
            get_dec();
            if cnt >= NB_TXN || txo + MP_MAXTX > NB_TXB {
                exit(63);
            }
            let n = get_hex(nb_txb + txo);
            store64(nb_off + 8 * cnt, txo);
            store64(nb_len + 8 * cnt, n);
            txo = txo + n;
            cnt = cnt + 1;
            nb_n = cnt;
        } else {
            skip_line();
        }
    }
    if anchored == 0 {
        exit(60);
    }
    flush();
    if nw > 0 {
        rcw_start(nw);
    }
    // the first block's arrivals, recovered before it is built
    mp_now = imp_now_ms();
    if feed == 0 {
        nb_feed(NB_TXN);
    } else {
        nb_feed(feed);
    }
    rcw_dispatch();
    rcw_drain();
    let num = 0;
    let ts = nb_e_ts * 1000;
    let t_admit = 0;
    let t_rec = 0;
    let t_prop = 0;
    let t_cls = 0;
    let t_lres = 0;
    let t_merge = 0;
    let t_exec = 0;
    let t_root = 0;
    let t_seal = 0;
    let t_fin = 0;
    let ntx = 0;
    let built = 0;
    let bad = 0;
    let maxtx = 0;
    while 1 fuel 1000000 {
        if maxb > 0 && num >= maxb {
            break;
        }
        // the next block's arrivals: posted to the recovery workers, which
        // recover them while this block is built
        let ta = nb_us();
        mp_now = imp_now_ms();
        if feed == 0 {
            nb_feed(NB_TXN);
        } else {
            nb_feed(feed);
        }
        let tb = nb_us();
        rcw_dispatch();
        let tc = nb_us();
        if mp_live == 0 {
            break;
        }
        num = num + 1;
        ts = ts + bms;
        mem_copy(bh, vt_tip, 32);
        let pr = node_propose(bh, num, ts, out);
        let td = nb_us();
        let k = pr_nsel;
        let len = pr_p;
        if pr != 1 {
            bad = bad + 1;
            put('n'); put('b'); put(' '); put('f'); put('a'); put('i'); put('l');
            nb_kv('b', 'l', 'k', num);
            nb_kv('c', 'o', 'd', vt_propose_code);
            put('\n');
            flush();
            break;
        }
        if nb_chain == 1 {
            put('B'); put(' '); put_num(num); put(' '); nb_hex(out, 32); put(' '); put('0'); put('\n');
            put('R'); put(' '); nb_hex(pr_buf, len); put('\n');
        }
        let te = nb_us();
        node_finalized(out, 0, num, 0, 0);
        let tf = nb_us();
        if mem_eq(vt_tip, out, 32) == 0 {
            bad = bad + 1;
        } else {
            built = built + 1;
        }
        let root = pr_stg[PR_G_ROOT];
        let ex = pr_ms_exec * 1000;
        if ex > root {
            ex = ex - root;
        } else {
            ex = 0;
        }
        t_admit = t_admit + tb - ta;
        t_rec = t_rec + tc - tb;
        t_prop = t_prop + td - tc;
        t_cls = t_cls + pr_stg[PR_G_CLS];
        t_lres = t_lres + pr_stg[PR_G_LRES];
        t_merge = t_merge + pr_stg[PR_G_MERGE];
        t_exec = t_exec + ex;
        t_root = t_root + root;
        t_seal = t_seal + pr_stg[PR_G_SEAL];
        t_fin = t_fin + tf - te;
        ntx = ntx + k;
        nb_gas = nb_gas + pr_gas;
        if k > maxtx {
            maxtx = k;
        }
        if num <= NB_BN {
            store64(nb_bt + 8 * (num - 1), k);
        }
        if nb_chain == 0 {
            put('n'); put('b'); put(' ');
            nb_kv('b', 'l', 'k', num);
            nb_kv('t', 'x', 's', k);
            nb_kv('g', 'a', 's', pr_gas);
            nb_kw(0, tb - ta);
            nb_kw(1, tc - tb);
            nb_kw(2, td - tc);
            nb_kw(3, pr_stg[PR_G_CLS]);
            nb_kw(4, pr_stg[PR_G_LRES]);
            nb_kw(5, pr_stg[PR_G_MERGE]);
            nb_kw(6, ex);
            nb_kw(7, root);
            nb_kw(8, pr_stg[PR_G_SEAL]);
            nb_kw(9, tf - te);
            nb_kw(10, mp_live);
            put('\n');
            flush();
        }
    }
    // median transactions a block
    let nbk = num;
    if nbk > NB_BN {
        nbk = NB_BN;
    }
    let a = 1;
    while a < nbk fuel NB_BN {
        let v = load64(nb_bt + 8 * a);
        let j = a;
        while j > 0 && load64(nb_bt + 8 * (j - 1)) > v fuel NB_BN {
            store64(nb_bt + 8 * j, load64(nb_bt + 8 * (j - 1)));
            j = j - 1;
        }
        store64(nb_bt + 8 * j, v);
        a = a + 1;
    }
    let p50 = 0;
    if nbk > 0 {
        p50 = load64(nb_bt + 8 * ((nbk - 1) / 2));
    }
    let total = t_admit + t_rec + t_prop + t_fin;
    let sel = t_cls + t_lres + t_merge;
    put('R'); put('E'); put('S'); put('U'); put('L'); put('T');
    nb_kw(11, num);
    nb_kw(12, ntx);
    nb_kw(13, nb_gas);
    nb_kw(14, built);
    let ok = 0;
    if bad == 0 && built == num && num > 0 {
        ok = 1;
    }
    nb_kw(15, ok);
    nb_kw(16, total);
    nb_kw(17, ntx * 1000000 / (total + 1));
    nb_kw(18, nb_gas / (total + 1));
    nb_kw(19, ntx * 1000000 / (t_admit + t_rec + 1));
    nb_kw(20, ntx * 1000000 / (sel + 1));
    nb_kw(21, ntx * 1000000 / (t_exec + 1));
    nb_kw(22, ntx * 1000000 / (t_root + 1));
    nb_kw(23, ntx * 1000000 / (t_seal + 1));
    nb_kw(24, ntx * 1000000 / (t_fin + 1));
    nb_kw(25, t_prop - sel - t_exec - t_root - t_seal);
    nb_kw(26, p50);
    nb_kw(27, maxtx);
    nb_kw(28, vt_n_rcw_hit);
    nb_kw(29, vt_n_build_skip);
    nb_kw(30, vt_n_build_cut);
    nb_kw(31, nb_n - nb_used + mp_live);
    imp_px_summary();
    put('\n');
    flush();
    return 0;
}
@legacy;
