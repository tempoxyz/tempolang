// Offline block builder bench (scripts/node-build/bench.sh): the full-state
// validator's mempool, selection, execution, roots and seal (node/mempool.tl,
// node/propose.tl over node/voter.tl and node/import.tl) with no consensus
// and no network. stdin:
//   C, V, A and S lines and the E line of src-tl/node/genesis.sh <genesis> -
//     (block 0 is built from the alloc's state root, as val_glue does)
//   F <address, 40 hex>        an alloc account at nonce 1 holding 2^100
//                              units of pathUSD (0x20c0..00) and of
//                              AlphaUSD (0x20c0..01)
//   I <address, 40 hex>        ISSUER_ROLE on pathUSD for the address, an
//                              alloc slot (drivers/node_load.tl's mint and
//                              burn calls; scripts/node-replay/synth.sh)
//   X <sender> <kind> 0x<signed EIP-2718 bytes>   drivers/node_load.tl's
//                              lines (H lines are skipped), after every
//                              other line
// The X lines are read as the feed needs them, a window of NB_TXN
// transactions (hold, or NB_TXB bytes) at a time, so the input may be larger
// than the input buffer (synth.sh's chains); the first window is read
// before the clock starts, which for an input of at most NB_TXN
// transactions is all of it.
// usage: node_build <block ms> <feed> <recovery workers> <max blocks> [chain] [pipe] [hold] [seal]
//   block ms: each block's timestamp step (default 500)
//   feed: transactions added to the mempool before each block (0: as many
//     as the mempool holds before the first, the rest as room frees)
//   recovery workers: propose.tl rcw_start (0: senders recovered in the
//     selection's classification)
//   max blocks: stop after this many (0: when the mempool is empty)
//   chain: 1 prints the chain for a check by another node: the funding as
//     S lines, then "B <n> <hash> 0" and "R <block hex>" per block from 0
//   hold: the transactions a window of X lines holds (default and at most
//     NB_TXN; tests/node/synth reads its input in small ones)
//   seal: 1 with pipe, deferred sealing (the sealer process below)
// The first block's feed is added and its senders recovered before the
// clock starts. Then each block: the next block's feed through mp_add
// (admit) and posted to the recovery workers (post), which recover those
// senders while this block is built, as a validator's workers do while it
// builds or votes; vt_node_propose on the tip (prop: the selection's
// classification, which takes the workers' senders or recovers the rest
// itself, lane nonce reads and merge, the execution, its state root, the
// seal, from propose.tl's per-stage timers) and vt_node_finalized (fin:
// commit, the mempool drops what the block included). Prints one
//   nb blk=<n> txs= gas= admit_us= post_us= prop_us= cls_us= lres_us=
//      merge_us= exec_us= root_us= seal_us= fin_us= live= cap=
//   (live: the mempool's entries after the block; cap: the selection's
//   cap it was built with, propose.tl pr_selcap)
// line per block and a summary
//   RESULT blocks= txs= gas= built= all_built= total_us= tx_per_s=
//      mgas_per_s= admit_tx_s= select_tx_s= exec_tx_s= root_tx_s=
//      seal_tx_s= fin_tx_s= p50_txs= max_txs= lwalk= ...
// (a stage's tx_s: the transactions over that stage's time alone; tx_per_s
// over all of them; all_built: 1 when every block was built and became the
// tip; lwalk: the entries propose.tl's pr_link_to met placing arrivals on
// their nonce lanes, about one an arrival when they come in order), with
// TL_PAR set followed by node/import.tl's par_* fields.

var nb_args: [u8; 32];
const NB_WN = 512;
var nb_w: [u8; NB_WN] = "admit_us post_us prop_us cls_us lres_us merge_us exec_us root_us seal_us fin_us live blocks txs gas built all_built total_us tx_per_s mgas_per_s admit_tx_s select_tx_s exec_tx_s root_tx_s seal_tx_s fin_tx_s prop_other_us p50_txs max_txs rcw_hit skip cut left wait_us fill_us dump_us e_wait_us s_wait_us apply_tx_s fill_tx_s dump_tx_s pipe s_busy_us sealer k_apply_tx_s k_root_tx_s k_rroot_tx_s k_txr_tx_s k_seal_tx_s k_fin_tx_s k_wait_us k_busy_us e_kwait_us k_slow k_retry k_bad k_reorg k_dead lwalk ";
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
var nb_n: u64;              // X lines read
var nb_used: u64;           // of them fed to the mempool
var nb_w0: u64;             // the held window's first (nb_off and nb_len index from it)
var nb_eof: u64;            // stdin ended
var nb_hold: u64;           // transactions a window holds (hold)
const NB_LOW = 4194304;     // nb_fill reads more below this many unread bytes (a line is shorter)
var nb_rk: u64;             // 64: a role slot's key
var nb_one: u64;            // 32: the word 1
var nb_chain: u64;
var nb_gas: Gas;
var nb_tok0: u64;
var nb_tok1: u64;
var nb_big: u64;
var nb_zero: u64;           // 64 zero bytes
var nb_k: u64;
const NB_BN = 65536;
var nb_bt: u64;             // per block: transactions (NB_BN x 8)

// SB (argument 9, 0: off): sub-blocks (node/val_glue.tl vg_sb_*) offline.
// Each block's pool is split among SB partitions by sender; each
// partition's sub-block is built (propose.tl pr_subblock, every
// transaction recorded) as SB validators would build theirs at once, here
// one after another, each timed; then the union of their transactions, in
// the order (block + j) mod SB, is executed with their records
// (node/import.tl imp_sb_commit) and sealed as the leader would seal it
// (pr_end), and finalized as any block. Prints "SB" with the partitions'
// slowest and summed build time, the union's, and the transactions a
// second: built_tx_s over the slowest partition (what SB builders build
// at once), union_tx_s over the union, round_tx_s over both.
const NB_SBN = 8;
const NB_SBR = 268435456;
var nb_sb: u64;
var nb_sbrec: u64;
var nb_sbsel: [u64; PR_MAXTX];
var nb_sbrk: [u64; PR_MAXTX];
var nb_sbn: u64;
var nb_sb_pmax: u64;
var nb_sb_psum: u64;
var nb_sb_uni: u64;
var nb_sb_ptx: u64;
var nb_w2: [u8; 160] = "SB parts part_max_us part_sum_us union_us part_tx built_tx_s union_tx_s round_tx_s rep rerun norec at_ms sel_ms bld_ms ";

fn nb_sbw(k: u64, v: u64) -> u64 {
    let i = 0;
    let n = 0;
    while i < 160 && n < k fuel 160 {
        if nb_w2[i] == 32 {
            n = n + 1;
        }
        i = i + 1;
    }
    put(' ');
    while i < 160 && nb_w2[i] != 32 fuel 160 {
        put(nb_w2[i]);
        i = i + 1;
    }
    put('=');
    put_num(v);
    return 0;
}

fn nb_sb_propose(bh: u64, num: u64, ts: u64, out: u64) -> u64 {
    let np = nb_sb;
    if np == 0 || np > NB_SBN {
        return 0;
    }
    let rp = 0;
    nb_sbn = 0;
    nb_sb_pmax = 0;
    nb_sb_psum = 0;
    let j = 0;
    while j < np fuel NB_SBN {
        let q = (num + j) % np;
        pr_sb_np = np;
        pr_sb_mask = 1 << q;
        pr_sb_cap = 0;
        let t0 = nb_us();
        let v = pr_subblock(bh, num, ts);
        let dt = nb_us() - t0;
        pr_sb_np = 0;
        if dt > nb_sb_pmax {
            nb_sb_pmax = dt;
        }
        nb_sb_psum = nb_sb_psum + dt;
        if v == 1 {
            let k = pr_nsel;
            let m = nb_sbn;
            let i = 0;
            while i < k && m < PR_MAXTX fuel PR_MAXTX {
                nb_sbsel[m] = pr_sel[i];
                nb_sbrk[m] = 0;
                let rl = imp_sb_rln[i];
                if rl > 0 && rp + rl <= NB_SBR {
                    mem_copy(nb_sbrec + rp, imp_sb_rbuf + imp_sb_rof[i] - 1, rl);
                    nb_sbrk[m] = nb_sbrec + rp;
                    rp = rp + ((rl + 7) & 18446744073709551608);
                }
                m = m + 1;
                i = i + 1;
            }
            nb_sb_ptx = nb_sb_ptx + m - nb_sbn;
            nb_sbn = m;
        }
        j = j + 1;
    }
    // the leader: nothing of its own to select, the union with its records
    let t1 = nb_us();
    pr_sb_np = np;
    pr_sb_mask = 0;
    pr_sb_cap = 1;
    let ok = pr_begin(bh, num, ts);
    pr_sb_np = 0;
    pr_sb_cap = 0;
    if ok == 0 {
        return 0;
    }
    pr_sb_ustart();
    let i = 0;
    while i < nb_sbn fuel PR_MAXTX {
        if pr_sb_take(nb_sbsel[i], nb_sbrk[i]) == 0 {
            break;
        }
        i = i + 1;
    }
    imp_sb_n = pr_nsel;
    pr_sb_union = 1;
    let r = pr_end(ok, bh, num, out);
    pr_sb_union = 0;
    imp_sb_n = 0;
    nb_sb_uni = nb_us() - t1;
    return r;
}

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

// a - b, or 0 when b is larger: the stage times are rounded to the
// millisecond (pr_ms_exec), so on blocks of a millisecond or less their sum
// can pass the whole proposal's.
fn nb_sat(a: u64, b: u64) -> u64 {
    if a > b {
        return a - b;
    }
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
    if get_hex(nb_e_nonce, 64) != 8 {
        exit(61);
    }
    nb_e_ts = get_dec();
    nb_e_gl = get_dec();
    nb_e_bf = get_dec();
    nb_e_fl = get_dec();
    nb_e_bu = get_dec();
    nb_e_xb = get_dec();
    if get_hex(nb_e_diff, 64) != 32 || get_hex(nb_e_mix, 64) != 32 || get_hex(nb_e_cb, 64) != 20 {
        exit(61);
    }
    nb_e_xn = get_hex(nb_e_extra, 65536);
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

// I: roles[addr][ISSUER_ROLE] of pathUSD = 1 as an alloc slot (printed as
// an S line for the chain's check).
fn nb_issuer(a20: u64) -> u64 {
    np_init();
    hd_map(nb_rk, a20, 20, T20_ROLES);
    hd_map2(nb_rk + 32, np_r_issuer, 32, nb_rk);
    prestate_slot(nb_tok0, nb_rk + 32, nb_one);
    if nb_chain == 1 {
        put('S'); put(' '); nb_hex(nb_tok0, 20); put(' '); nb_hex(nb_rk + 32, 32); put(' '); nb_hex(nb_one, 32); put('\n');
    }
    return 0;
}

// Keeps at least NB_LOW unread bytes in inb (fewer only at the end of
// stdin): the unread tail moves to the buffer's start and stdin fills the
// rest.
fn nb_fill() -> u64 {
    if nb_eof == 1 || in_len - ip >= NB_LOW {
        return 0;
    }
    let u = in_len - ip;
    mem_copy(bufaddr(inb), bufaddr(inb) + ip, u);
    in_len = u;
    ip = 0;
    while in_len < IN_CAP fuel IN_CAP {
        let r = read(0, inb, in_len, IN_CAP - in_len);
        if r == 0 || r > IN_CAP {
            nb_eof = 1;
            break;
        }
        in_len = in_len + r;
    }
    return 0;
}

// Reads the next window of X lines into nb_txb from its start (every held
// transaction was fed: mp_add copies them); the number read.
fn nb_pull() -> u64 {
    let txo = 0;
    let cnt = 0;
    nb_w0 = nb_n;
    while cnt < nb_hold && txo + MP_MAXTX <= NB_TXB fuel NB_TXN {
        nb_fill();
        let tag = get_tag();
        if tag == 0 {
            break;
        }
        if tag != 'X' {
            skip_line();
            continue;
        }
        get_dec();
        get_dec();
        let n = get_hex(nb_txb + txo, NB_TXB - txo);
        store64(nb_off + 8 * cnt, txo);
        store64(nb_len + 8 * cnt, n);
        txo = txo + n;
        cnt = cnt + 1;
    }
    nb_n = nb_n + cnt;
    return cnt;
}

// 1 when transactions are left to feed (read or still in stdin).
fn nb_more() -> u64 {
    if nb_used < nb_n {
        return 1;
    }
    return nb_pull() > 0;
}

// Adds up to k transactions to the mempool, reading more X lines as the
// window runs out; the number added.
fn nb_feed(k: u64) -> u64 {
    let a = 0;
    while a < k fuel NB_TXN {
        if mp_live >= MP_N - 1 || nb_more() == 0 {
            break;
        }
        let i = nb_used - nb_w0;
        mp_adm_pre = vt_tip_num * nb_stamp;
        if mp_add(nb_txb + load64(nb_off + 8 * i), load64(nb_len + 8 * i)) == 1 {
            if nb_pcm == 1 {
                nb_pcls(mp_slot(mp_tail - 1));
            }
        }
        mp_adm_pre = 0;
        nb_used = nb_used + 1;
        a = a + 1;
    }
    return a;
}

// TL_PRECLS set (node/pre_cls.tl; unset: no blocks, as before): the
// sequential build gives each entry it feeds the pre-classified block the
// split mempool process's admission would (node/adm_fast.tl af_admit with
// a front worker's precompute): decoded alone as pr_classify decodes it,
// its canonical check (pc_canon), its sender and replay hash recovered and
// hashed here, pc_mk under the fork of a block on the tip, is_payment
// under it, then the slot's block (pc_put); every NB_PCX-th one (env
// NB_PCX, default 5; 0 none) under the fork before (an entry admitted before a fork boundary: pr_classify must
// classify it itself). TL_PRECLS is then pc_on (0 off: the blocks are made
// but never taken; 2 the canary).
var nb_pcxn: u64;
var nb_ek13: [u8; 16] = "NB_PCX=";
var nb_ek12: [u8; 16] = "TL_PRECLS=";
var nb_pcm: u64;
var nb_pcn: u64;             // blocks made
var nb_pcq: u64;             // entries offered
var nb_pcf: [u8; 32];
var nb_pcr: [u8; 32];
var nb_pcb: [u8; 224];
var nb_pcx: [u8; 4160];
fn nb_pcls(s: u64) -> u64 {
    nb_pcq = nb_pcq + 1;
    let keep = pr_sel[0];
    let keepn = pr_nsel;
    pr_sel[0] = s;
    pr_nsel = 1;
    let len = pr_block(0, 0, pr_zero, pr_eroot, pr_eroot, pr_zero, 0);
    pr_nsel = keepn;
    pr_sel[0] = keep;
    store64(bufaddr(nb_pcb), 0);
    if vt_decode(pr_buf, len) != 0 || pl[fld(0, B_TXS)] != 1 {
        return 0;
    }
    let t = pv[fld(0, B_TXS)];
    if TxType(po[t]) != TxType.Tempo || pc_canon(t, mp_raw[s], mp_len[s]) == 0 || tx_direct_secp(t) == 0 {
        return 0;
    }
    if recover_sender(t, bufaddr(nb_pcf)) != IF_OK || tx_sighash(t, bufaddr(nb_pcr)) != 0 || wp + 20 > 4160 {
        return 0;
    }
    mem_copy(bufaddr(nb_pcx), wb, wp);
    mem_copy(bufaddr(nb_pcx) + wp, bufaddr(nb_pcf), 20);
    keccak256(bufaddr(nb_pcx), wp + 20, bufaddr(nb_pcr));
    let pms: u64 = imp_p_ms;
    let hf = imp_hf_at((pms + 1) / 1000);
    if nb_pcxn > 0 && nb_pcq % nb_pcxn == 0 && hf > 0 {
        hf = hf - 1;
    }
    if pc_mk(t, bufaddr(nb_pcf), hf, bufaddr(nb_pcr), bufaddr(nb_pcb)) == 0 {
        return 0;
    }
    pc_pay(bufaddr(nb_pcb), imp_is_payment(t, hf));
    mem_copy(bufaddr(nb_pcb) + 192, mp_h + s * 32, 32);
    nb_pcn = nb_pcn + pc_put(s, bufaddr(nb_pcb), mp_h + s * 32);
    return 1;
}

// With TL_PRECLS set, NB_SELLOG's line also carries cls=: a sum, taken
// after the block's build and before its finalization (so the entries it
// took are among them), over the classified entries (MP_OK) of a hash of each one's slot and every field
// pr_classify set for it (gas, max fee, is_payment, fork, sender and fee
// payer, nonce lane, validity window, replay hash or 2D key, fee check,
// access key check), so two runs that classify any entry differently
// differ there even when their blocks do not.
var nb_cls: u64;
var nb_csb: [u8; 512];
var nb_csh: [u8; 32];
fn nb_clsum() -> u64 {
    let sum = 0;
    let q = mp_head;
    while q < mp_tail fuel MP_N {
        let s = mp_slot(q);
        if mp_st[s] == MP_OK && pr_hf[s] != 0 {
            let b = bufaddr(nb_csb);
            hd_zero(b, 512);
            store64(b, s);
            store64(b + 8, pr_g[s]);
            store64(b + 16, pr_mf[s]);
            store64(b + 24, pr_pay[s]);
            store64(b + 32, pr_hf[s]);
            store64(b + 40, pr_hs[s]);
            store64(b + 48, pr_nchk[s]);
            store64(b + 64, pr_va[s]);
            store64(b + 72, pr_vb[s]);
            store64(b + 80, pr_fk[s]);
            store64(b + 88, pr_kc[s]);
            if pr_nchk[s] != PR_N_NONE {
                store64(b + 56, pr_non[s]);
            }
            if pr_hs[s] == 1 {
                mem_copy(b + 96, pr_from + s * 32, 20);
                mem_copy(b + 128, pr_payer + s * 32, 20);
                mem_copy(b + 160, pr_maxw + s * 32, 32);
            }
            if pr_fk[s] == PR_F_FIXED || pr_fk[s] == PR_F_INFER || pr_fk[s] == PR_F_DEX {
                mem_copy(b + 192, pr_ftok + s * 32, 20);
            }
            if pr_nchk[s] == PR_N_EXP {
                mem_copy(b + 224, pr_xh + s * 32, 32);
            } else if pr_nchk[s] == PR_N_2D {
                mem_copy(b + 224, pr_nkey + s * 32, 32);
            }
            if pr_kc[s] != PR_K_NONE {
                mem_copy(b + 256, pr_kid + s * 32, 20);
                store64(b + 288, pr_kty[s]);
                store64(b + 296, pr_kka[s]);
                store64(b + 304, pr_kl[s]);
            }
            keccak256(b, 512, bufaddr(nb_csh));
            sum = wadd(sum, load64(bufaddr(nb_csh)));
        }
        q = q + 1;
    }
    return sum;
}

// ---- pipelined build (pipe 1) ----
// The selection runs in its own process (the selector, forked once after
// the input is read) while this one (the executor) builds: the selector
// owns the mempool, the recovery workers, the classification and the
// selection (propose.tl pr_pipe_select), the executor the state, the
// chain and the build (pr_pipe_build: execution, roots, seal, then
// vt_node_finalized). They share one mapping with two rings of NBP_D slots:
// the selector writes each selection (the transactions' bytes and senders)
// to a selection slot and runs at most NBP_AHEAD blocks ahead; the executor
// builds it, then writes to a result slot which transactions the block
// included and the block's write set (state_full.tl ovl_dump), which the
// selector applies to its own copy of the state (ovl_load, no roots:
// state_par_settle) before the lane nonces it reads next. So block n + 1
// is selected while block n executes. Header: 0 selections sent, 8 blocks
// built, 16 results applied, 24 the selector is done selecting, 32 the
// executor stopped, 40 the selector's figures are in, 48 the clock's start
// (the selector's first selection), then its figures from 64.
// Selection slot: 0 transactions, then from 64 per transaction 8 length,
// 24 sender (20), 8 its conflict group (nbp_gid), its bytes padded to 8. Result slot: 0 built (1), 8
// transactions selected, 16 write set length, then from 64 a byte per
// transaction (1 included, 2 cut, 0 struck), the write set at
// 64 + PR_MAXTX.
const NBP_D = 4;
const NBP_AHEAD = 2;
const NBP_SEL = 8388608;
const NBP_RES = 33554432;
var nbp: u64;
var nbp_grp: u64;               // 1: conflict groups for the executor's TL_PAR workers (pipe 2)
var nbp_ls: u64;                // selector: each slot's mempool entries (NBP_D x PR_MAXTX x 8)
var nbp_ts: u64;                // nanosleep's timespec

fn nbp_sel(k: u64) -> u64 {
    return nbp + 4096 + (k % NBP_D) * NBP_SEL;
}

fn nbp_res(k: u64) -> u64 {
    return nbp + 4096 + NBP_D * NBP_SEL + (k % NBP_D) * NBP_RES;
}

fn nbp_nap(ns: u64) -> u64 {
    store64(nbp_ts, 0);
    store64(nbp_ts + 8, ns);
    syscall6(35, nbp_ts, 0, 0, 0, 0, 0);
    return 0;
}

// Selector: result k (the block of selection k) applied: its entries out of
// flight (included ones dropped, struck ones struck, cut ones back), its
// write set on the state. Its strikes mirror the executor's pr_strike
// verdicts (a 0 flag is an entry pr_strike struck there), so it holds the
// grant (mempool.tl mp_strike is @effect(strike)).
@grant(strike) fn nbp_apply(k: u64) -> u64 {
    let res = nbp_res(k);
    let sl = nbp_ls + (k % NBP_D) * PR_MAXTX * 8;
    let n = load64(res + 8);
    let i = 0;
    while i < n fuel PR_MAXTX {
        let s = load64(sl + 8 * i);
        pr_fly[s] = 0;
        let f = load8(res + 64 + i);
        if f == 1 {
            mp_drop(s);
        } else if f == 0 {
            mp_strike(s);
        }
        i = i + 1;
    }
    if ovl_open(0) != IF_OK || state_begin_block(k + 1, 0) != IF_OK || ovl_load(res + 64 + PR_MAXTX, load64(res + 16)) != IF_OK {
        exit(71);
    }
    state_par_settle();
    return 0;
}

// Selector: conflict groups of the selection. Each transaction's sender,
// and the recipient of a pathUSD-style transfer (a type-2 call of
// transfer(address,uint256): nbp_rcp), are nodes; a transaction joins its
// sender's and recipient's groups (union-find) unless the group would
// pass NBP_GCAP of the block, past which a recipient (a TIP-20 balance the
// workers already treat as a delta window, #383) stays apart. nbp_gid[i]:
// the index of the first transaction of i's group, which the executor's
// TL_PAR workers keep on one worker (import.tl imp_px_gid).
const NBP_HT = 131072;
const NBP_GDIV = 64;
var nbp_hk: u64;                // NBP_HT x 24: address
var nbp_hg: u64;                // NBP_HT x 8: generation
var nbp_hn: u64;                // NBP_HT x 8: node
var nbp_gen: u64;
var nbp_up: u64;                // 2 x PR_MAXTX x 8: union-find parent
var nbp_usz: u64;               // ... group size (transactions)
var nbp_ufst: u64;              // ... first transaction + 1
var nbp_nn: u64;
var nbp_snd: u64;               // PR_MAXTX x 8: the sender's node
var nbp_rnd: u64;               // PR_MAXTX x 8: the recipient's node + 1 (0 none)
var nbp_gid: u64;               // PR_MAXTX x 8
var nbp_rc: u64;                // 32 scratch: a recipient

// The node of address a20 (made when new).
fn nbp_node(a20: u64) -> u64 {
    let x = wmul(load64(a20) ^ load64(a20 + 8) ^ load64(a20 + 12), 0x9E3779B97F4A7C15);
    let i = x >> 47;
    while 1 fuel NBP_HT {
        let e = nbp_hk + 24 * i;
        if load64(nbp_hg + 8 * i) != nbp_gen {
            store64(nbp_hg + 8 * i, nbp_gen);
            mem_copy(e, a20, 20);
            let n = nbp_nn;
            nbp_nn = n + 1;
            store64(nbp_hn + 8 * i, n);
            store64(nbp_up + 8 * n, n);
            store64(nbp_usz + 8 * n, 0);
            store64(nbp_ufst + 8 * n, 0);
            return n;
        }
        if load64(e) == load64(a20) && load64(e + 8) == load64(a20 + 8) && load64(e + 12) == load64(a20 + 12) {
            return load64(nbp_hn + 8 * i);
        }
        i = (i + 1) & (NBP_HT - 1);
    }
    return 0;
}

fn nbp_find(x: u64) -> u64 {
    let r = x;
    while load64(nbp_up + 8 * r) != r fuel 65536 {
        r = load64(nbp_up + 8 * r);
    }
    while load64(nbp_up + 8 * x) != r fuel 65536 {
        let n = load64(nbp_up + 8 * x);
        store64(nbp_up + 8 * x, r);
        x = n;
    }
    return r;
}

// One RLP item at p (a string or a list header's whole item): its end, 0
// when malformed.
fn nbp_skip(p: u64, end: u64) -> u64 {
    if p >= end {
        return 0;
    }
    let b = load8(p);
    if b < 0x80 {
        return p + 1;
    }
    if b <= 0xb7 {
        return p + 1 + b - 0x80;
    }
    if b <= 0xbf {
        let ll = b - 0xb7;
        let l = 0;
        let i = 0;
        while i < ll fuel 8 {
            l = l * 256 + load8(p + 1 + i);
            i = i + 1;
        }
        return p + 1 + ll + l;
    }
    return 0;
}

// The recipient of a type-2 transaction calling transfer(address,uint256)
// into nbp_rc: 1, else 0.
fn nbp_rcp(raw: u64, len: u64) -> u64 {
    let end = raw + len;
    if len < 80 || load8(raw) != 2 {
        return 0;
    }
    let p = raw + 1;
    let b = load8(p);
    if b >= 0xf8 {
        p = p + 1 + b - 0xf7;
    } else if b >= 0xc0 {
        p = p + 1;
    } else {
        return 0;
    }
    let f = 0;
    while f < 5 fuel 5 {
        p = nbp_skip(p, end);
        if p == 0 {
            return 0;
        }
        f = f + 1;
    }
    if p + 21 > end || load8(p) != 0x94 {
        return 0;
    }
    p = nbp_skip(p + 21, end);         // value
    if p == 0 || p + 70 > end || load8(p) != 0xb8 || load8(p + 1) != 68 {
        return 0;
    }
    p = p + 2;
    if load8(p) != 0xa9 || load8(p + 1) != 0x05 || load8(p + 2) != 0x9c || load8(p + 3) != 0xbb {
        return 0;
    }
    mem_copy(nbp_rc, p + 16, 20);
    return 1;
}

fn nbp_groups() -> u64 {
    if nbp_hk == 0 {
        nbp_hk = arena_alloc(24 * NBP_HT);
        nbp_hg = arena_alloc(8 * NBP_HT);
        nbp_hn = arena_alloc(8 * NBP_HT);
        nbp_up = arena_alloc(16 * PR_MAXTX);
        nbp_usz = arena_alloc(16 * PR_MAXTX);
        nbp_ufst = arena_alloc(16 * PR_MAXTX);
        nbp_snd = arena_alloc(8 * PR_MAXTX);
        nbp_rnd = arena_alloc(8 * PR_MAXTX);
        nbp_gid = arena_alloc(8 * PR_MAXTX);
        nbp_rc = arena_alloc(32);
        hd_zero(nbp_hg, 8 * NBP_HT);
    }
    nbp_gen = nbp_gen + 1;
    nbp_nn = 0;
    let n = pr_nsel;
    let cap = n / NBP_GDIV;
    if cap < 64 {
        cap = 64;
    }
    let i = 0;
    while i < n fuel PR_MAXTX {
        let s = pr_sel[i];
        let a = nbp_node(pr_from + s * 32);
        let ra = nbp_find(a);
        store64(nbp_usz + 8 * ra, load64(nbp_usz + 8 * ra) + 1);
        store64(nbp_snd + 8 * i, a);
        store64(nbp_rnd + 8 * i, 0);
        if nbp_rcp(mp_raw[s], mp_len[s]) == 1 {
            let b = nbp_node(nbp_rc);
            store64(nbp_rnd + 8 * i, b + 1);
            let rb = nbp_find(b);
            if ra != rb && load64(nbp_usz + 8 * ra) + load64(nbp_usz + 8 * rb) <= cap {
                if load64(nbp_usz + 8 * ra) < load64(nbp_usz + 8 * rb) {
                    store64(nbp_up + 8 * ra, rb);
                    store64(nbp_usz + 8 * rb, load64(nbp_usz + 8 * rb) + load64(nbp_usz + 8 * ra));
                } else {
                    store64(nbp_up + 8 * rb, ra);
                    store64(nbp_usz + 8 * ra, load64(nbp_usz + 8 * ra) + load64(nbp_usz + 8 * rb));
                }
            }
        }
        i = i + 1;
    }
    i = 0;
    while i < n fuel PR_MAXTX {
        let r = nbp_find(load64(nbp_snd + 8 * i));
        if load64(nbp_ufst + 8 * r) == 0 {
            store64(nbp_ufst + 8 * r, i + 1);
        }
        store64(nbp_gid + 8 * i, load64(nbp_ufst + 8 * r) - 1);
        i = i + 1;
    }
    return 0;
}

// Selector: pr_sel into selection slot k.
fn nbp_put(k: u64) -> u64 {
    let sel = nbp_sel(k);
    let sl = nbp_ls + (k % NBP_D) * PR_MAXTX * 8;
    let p = sel + 64;
    let i = 0;
    while i < pr_nsel fuel PR_MAXTX {
        let s = pr_sel[i];
        let n = mp_len[s];
        if p + 40 + n > sel + NBP_SEL {
            exit(72);
        }
        store64(p, n);
        mem_copy(p + 8, pr_from + s * 32, 20);
        store64(p + 32, 0);
        if nbp_grp == 1 {
            store64(p + 32, load64(nbp_gid + 8 * i));
        }
        mem_copy(p + 40, mp_raw[s], n);
        p = p + 40 + (n + 7) / 8 * 8;
        store64(sl + 8 * i, s);
        i = i + 1;
    }
    store64(sel, pr_nsel);
    return 0;
}

// The selector process: never returns.
fn nbp_selector(bms: u64, feed: u64, nw: u64, maxb: u64, ts0: u64) -> u64 {
    syscall6(157, 1, 9, 0, 0, 0, 0);    // PR_SET_PDEATHSIG, SIGKILL
    let h = nbp;
    if nw > 0 {
        rcw_start(nw);
    }
    mp_now = imp_now_ms();
    if feed == 0 {
        nb_feed(NB_TXN);
    } else {
        nb_feed(feed);
    }
    rcw_dispatch();
    rcw_drain();
    let sent = 0;
    let applied = 0;
    let fin = 0;
    let t_admit = 0;
    let t_rec = 0;
    let t_cls = 0;
    let t_lres = 0;
    let t_merge = 0;
    let t_apply = 0;
    let t_wait = 0;
    let t_busy = 0;
    let t_grp = 0;
    store64(h + 48, nb_us());
    while 1 fuel 100000000000 {
        if load64(h + 32) == 1 {
            break;
        }
        let w0 = nb_us();
        let did = 0;
        while applied < load64(h + 8) fuel NBP_D {
            nbp_apply(applied);
            applied = applied + 1;
            store64(h + 16, applied);
            did = 1;
        }
        let w1 = nb_us();
        if did == 1 {
            t_apply = t_apply + w1 - w0;
        }
        if fin == 1 {
            if applied == sent {
                break;
            }
            nbp_nap(50000);
            t_wait = t_wait + nb_us() - w1;
            continue;
        }
        if maxb > 0 && sent >= maxb {
            fin = 1;
            store64(h + 24, 1);
            continue;
        }
        if sent - applied >= NBP_AHEAD {
            nbp_nap(50000);
            t_wait = t_wait + nb_us() - w1;
            continue;
        }
        let ta = nb_us();
        let tb = ta;
        rcw_dispatch();
        let tc = nb_us();
        let n = pr_pipe_select(ts0 + (sent + 1) * bms, sent + 1);
        let td = nb_us();
        t_admit = t_admit + tb - ta;
        t_rec = t_rec + tc - tb;
        t_cls = t_cls + pr_stg[PR_G_CLS];
        t_lres = t_lres + pr_stg[PR_G_LRES];
        t_merge = t_merge + pr_stg[PR_G_MERGE];
        if n == 0 {
            if sent == applied && nb_more() == 0 {
                fin = 1;
                store64(h + 24, 1);
                continue;
            }
            if sent == applied {
                // nothing selectable and nothing in flight: more arrivals
                mp_now = imp_now_ms();
                if feed == 0 {
                    nb_feed(NB_TXN);
                } else {
                    nb_feed(feed);
                }
                rcw_dispatch();
                rcw_drain();
            }
            nbp_nap(50000);
            t_wait = t_wait + nb_us() - td;
            continue;
        }
        let tg0 = nb_us();
        if nbp_grp == 1 {
            nbp_groups();
        }
        t_grp = t_grp + nb_us() - tg0;
        nbp_put(sent);
        let sh = nbp_sel(sent);
        store64(sh + 8, pr_stg[PR_G_CLS]);
        store64(sh + 16, pr_stg[PR_G_LRES]);
        store64(sh + 24, pr_stg[PR_G_MERGE]);
        store64(sh + 32, td - tc);
        store64(sh + 40, w1 - w0);
        sent = sent + 1;
        store64(h, sent);
        // the arrivals of the block after it, which the recovery workers
        // recover while this one executes (the first time, before)
        let tf = nb_us();
        mp_now = imp_now_ms();
        if feed == 0 {
            nb_feed(NB_TXN);
        } else {
            nb_feed(feed);
        }
        let tg = nb_us();
        rcw_dispatch();
        if sent == 1 {
            rcw_drain();
        }
        t_admit = t_admit + tg - tf;
        t_busy = t_busy + nb_us() - ta;
    }
    store64(h + 64, t_admit);
    store64(h + 72, t_rec);
    store64(h + 80, t_cls);
    store64(h + 88, t_lres);
    store64(h + 96, t_merge);
    store64(h + 104, t_apply);
    store64(h + 112, t_wait);
    store64(h + 120, vt_n_rcw_hit);
    store64(h + 128, nb_n - nb_used + mp_live);
    store64(h + 136, t_busy + t_apply);
    store64(h + 144, t_grp);
    store64(h + 24, 1);
    store64(h + 40, 1);
    syscall6(231, 0, 0, 0, 0, 0, 0);
    return 0;
}

// ---- deferred sealing (seal 1) ----
// With seal 1 (bench.sh SEAL=1) a third process, the sealer, forked from
// the executor before the first block, takes each block's roots, seal and
// finalization off the executor (node/propose.tl pr_dk, node/import.tl
// imp_b_defer). The executor builds block n + 1 while the sealer seals n:
// it executes, stages its receipts in the sealer's ring (nbk_rq) and seals
// a provisional block (zero roots: its own chain of digests), and the
// write set it already leaves in the result slot for the selector goes to
// the sealer as well. The sealer applies that write set to its copy of the
// state (ovl_load, as the selector does), computes the state root, the
// receipts root and bloom (node/import.tl imp_rq_roots) and the
// transactions root, seals the real block on its own tip exactly as the
// executor did before (pr_seal, then vt_node_finalized), prints the chain
// with chain 1, and publishes the block's digest, which the executor puts
// in its BLOCKHASH ring and takes as the parent hash of the next block it
// builds (pr_dk_sync), waiting for it only before sealing (pr_dk_fix). The
// sealer is thus at most one block behind, which keeps the four slots of
// each ring safe. Mapping: NBK_HDR bytes of header (0 blocks published, 8
// the last block sealed, 16 the executor is done, 24 the sealer exited, 32
// blocks it could not seal, 40 blocks pr_seal verified by executing them
// (not expected), 64.. its stage times; per ring slot at 1024 + 64 k the
// receipts' count and bytes and the block's gas; the digests at
// node/propose.tl PR_DK_H), then the receipts ring (NBP_D x IMP_RQ_CAP).
const NBK_HDR = 16384;
var nbs: u64;
var nbk_on: u64;
var nbk_retry: u64;
// Fuzzing the provisional chain (tests/node/build_bench): NB_SEAL_LAG=<us>
// naps the sealer up to that long (drawn from NB_SEAL_SEED) before each
// block, so the executor builds on provisional parents more often;
// NB_SEAL_KILL=<n> makes the sealer exit as a crash would (no exit flag,
// no figures) before sealing block n; NB_SEAL_BAD=<n> makes it fail to seal
// block n; NB_REORG=<k> gives up every k-th provisional block the executor
// built for a sibling on the same parent with half its transactions (the
// rest cut, back to the selector).
var nbk_lag: u64;
var nbk_kill: u64;
var nbk_badb: u64;
var nbk_reorg: u64;
var nbk_reorgs: u64;
var nbk_rng: u64;
var nb_ek1: [u8; 16] = "NB_SEAL_LAG=";
var nb_ek2: [u8; 16] = "NB_SEAL_KILL=";
var nb_ek3: [u8; 16] = "NB_SEAL_BAD=";
var nb_ek4: [u8; 16] = "NB_REORG=";
var nb_ek5: [u8; 16] = "NB_SEAL_SEED=";
// NB_BUILD_MS=<ms>: each build has the validator's deadline (propose.tl
// vt_build_ms: the time-fitted selection cap and the execution's cut), so
// the blocks show how many transactions a deadline holds (0: none).
var nb_ek6: [u8; 16] = "NB_BUILD_MS=";
var nb_bdl: u64;
// NB_DECOY=<k> (sequential loop): before every k-th block, a decoy built on
// the same parent in another view (its number + NB_DECOY_VIEW), as a
// nullified view's proposal: kept verified, never finalized, so the real
// proposal after it carries the same transactions; the RESULT line adds
// dcy=<decoys built>. Under the pipelined propose (drivers/node_build_pipe.tl)
// the decoy takes the block executed ahead, and the real proposal drops
// the next one, executed on the decoy (node/pipe.tl's drop path).
const NB_DECOY_VIEW = 1000000000;
// NB_MAXTX=<n> (sequential loop): each build seals after n executed
// transactions (propose.tl vt_build_maxtx: the rest cut, left for the
// next blocks), a per-block cap that holds whatever the clock does.
var nb_ek8: [u8; 16] = "NB_MAXTX=";
var nb_maxtx: u64;
var nb_ek7: [u8; 16] = "NB_DECOY=";
var nb_decoy: u64;
// The sequential build (not pipe) runs node/sel_seen.tl as a validator's
// consensus process does with TL_SEL_SEEN=1 (0 off, the default; 2 its
// canary): every entry fed is stamped with the finalized tip's number,
// the committed head the split mempool process would have checked it on
// (an input whose expiring transaction repeats a replay hash a block
// finalized before its feed would make that stamp a lie). NB_FIN_LAG=<k>:
// each block is built on the last one built and the block k below it is
// finalized, so the builder builds on k unfinalized ancestors (with
// twins, drivers/node_load.tl kind 9, a copy fed after its twin was built
// meets a mark above its stamp). NB_SELLOG=1: a line per block
//   nbs blk= txs= exp= strk= skip= live= rd= fast=
// (what the selection took, skipped as expired or replayed and struck,
// the mempool's entries, pr_seen's reads and answers without them).
var nb_ek9: [u8; 16] = "TL_SEL_SEEN=";
var nb_ek10: [u8; 16] = "NB_FIN_LAG=";
var nb_ek11: [u8; 16] = "NB_SELLOG=";
var nb_stamp: u64;
var nb_lag: u64;
var nb_sellog: u64;
const NB_FQ = 64;
var nb_fq: [u8; 2048];          // NB_FQ digests of the blocks built, by number % NB_FQ
var nb_ndecoy: u64;

fn nbk_rand() -> u64 {
    let x = nbk_rng;
    x = x ^ (x << 13);
    x = x ^ (x >> 7);
    x = x ^ (x << 17);
    nbk_rng = x;
    return x;
}

fn nbk_rq(k: u64) -> u64 {
    return nbs + NBK_HDR + (k % NBP_D) * IMP_RQ_CAP;
}

fn nbk_slot(k: u64) -> u64 {
    return nbs + 1024 + 64 * (k % NBP_D);
}

// Sealer: the transactions block k included (selection k's entries its
// result marks 1), in order, as pr_sel.
fn nbk_fill(k: u64) -> u64 {
    let sel = nbp_sel(k);
    let res = nbp_res(k);
    let n = load64(sel);
    let p = sel + 64;
    let i = 0;
    let j = 0;
    while i < n fuel PR_MAXTX {
        let len = load64(p);
        if len > NBP_SEL || p + 40 + len > sel + NBP_SEL {
            rt_fatal(99);                // nbp_selector keeps every entry inside the selection
            return 0;
        }
        if load8(res + 64 + i) == 1 {
            mp_raw[j] = p + 40;
            mp_cap[j] = len;             // mp_raw_of: the entry's bytes, inside the selection
            mp_len[j] = len;
            mp_strk[j] = 0;
            pr_sel[j] = j;
            j = j + 1;
        }
        p = p + 40 + (len + 7) / 8 * 8;
        i = i + 1;
    }
    pr_nsel = j;
    return j;
}

// The sealer process: never returns.
fn nbk_sealer(bms: u64, ts0: u64) -> u64 {
    syscall6(157, 1, 9, 0, 0, 0, 0);    // PR_SET_PDEATHSIG, SIGKILL
    let h = nbs;
    imp_b_defer = 0;
    pr_dk = 0;
    pr_body_ok = 1;
    let par = arena_alloc(64);
    let out = arena_alloc(64);
    let k = 0;
    let t = arena_alloc(80);
    let bad = 0;
    let slow = 0;
    while 1 fuel 100000000000 {
        let w0 = nb_us();
        while load64(h) <= k && load64(h + 16) == 0 fuel 18446744073709551615 {
            nbp_nap(20000);
        }
        if load64(h) <= k {
            break;
        }
        let num = k + 1;
        if nbk_kill == num {
            syscall6(231, 9, 0, 0, 0, 0, 0);
        }
        if nbk_lag > 0 {
            nbp_nap(1000 * (nbk_rand() % nbk_lag));
        }
        let t0 = nb_us();
        store64(t + 56, load64(t + 56) + t0 - w0);
        let ts = ts0 + num * bms;
        if ts <= imp_p_ms {
            ts = imp_p_ms + 1;
        }
        let res = nbp_res(k);
        let sl = nbk_slot(k);
        let ok = 0;
        vt_init();
        pr_init();
        mem_copy(par, bufaddr(vt_tip), 32);
        if pr_at_parent(par) == 0 {
            nbk_fill(k);
            if state_begin_block(num, 0) == IF_OK && ovl_load(res + 64 + PR_MAXTX, load64(res + 16)) == IF_OK {
                ok = 1;
            }
        }
        if nbk_badb == num {
            ok = 0;
        }
        let t1 = nb_us();
        if ok == 1 && state_root(pr_sr) != IF_OK {
            ok = 0;
        }
        let t2 = nb_us();
        if ok == 1 && imp_rq_roots(nbk_rq(k), load64(sl), pr_rr, pr_bl) != 0 {
            ok = 0;
        }
        pr_gas = load64(sl + 16);
        let t3 = nb_us();
        pr_skipped = 0;
        imp_exec_reached = 0;
        if ok == 1 && pr_root(ts, num) != 0 {
            ok = 0;
        }
        let t4 = nb_us();
        let ns = vt_n_self;
        if ok == 1 && pr_seal(par, ts, num, out) != 1 {
            ok = 0;
        }
        if ok == 1 && vt_n_self == ns {
            slow = slow + 1;
        }
        let t5 = nb_us();
        if ok == 1 && nb_chain == 1 {
            put('B'); put(' '); put_num(num); put(' '); nb_hex(out, 32); put(' '); put('0'); put('\n');
            put('R'); put(' '); nb_hex(pr_buf, pr_p); put('\n');
            flush();
        }
        let t6 = nb_us();
        if ok == 1 {
            vt_node_finalized(out, 0, num, 0, 0);
            if mem_eq(bufaddr(vt_tip), out, 32) == 0 {
                ok = 0;
            }
        }
        let t7 = nb_us();
        if ok == 0 {
            // published as failed, never as sealed: the executor stops on
            // it (node/propose.tl pr_dk_dead), and nothing is sealed past it
            vt_rewind();
            bad = bad + 1;
            store64(h + 32, bad);
            break;
        }
        store64(t, load64(t) + t1 - t0);
        store64(t + 8, load64(t + 8) + t2 - t1);
        store64(t + 16, load64(t + 16) + t3 - t2);
        store64(t + 24, load64(t + 24) + t4 - t3);
        store64(t + 32, load64(t + 32) + t5 - t4);
        store64(t + 40, load64(t + 40) + t7 - t6);
        store64(t + 48, load64(t + 48) + t6 - t5);
        store64(t + 64, load64(t + 64) + t7 - t0);
        mem_copy(h + PR_DK_H + 32 * (num % 256), out, 32);
        store64(h + 32, bad);
        store64(h + 40, slow);
        store64(h + 8, num);
        k = k + 1;
    }
    let i = 0;
    while i < 9 fuel 16 {
        store64(h + 64 + 8 * i, load64(t + 8 * i));
        i = i + 1;
    }
    flush();
    store64(h + 24, 1);
    syscall6(231, 0, 0, 0, 0, 0, 0);
    return 0;
}

// Executor: selection k's bytes and senders into its own mempool slots
// (no hashing, no recovery) as pr_sel, with its conflict groups (pipe 2):
// the number selected.
fn nbp_fill(k: u64) -> u64 {
    let sel = nbp_sel(k);
    let n = load64(sel);
    let p = sel + 64;
    let i = 0;
    while i < n fuel PR_MAXTX {
        let len = load64(p);
        if len > NBP_SEL || p + 40 + len > sel + NBP_SEL {
            rt_fatal(99);                // nbp_selector keeps every entry inside the selection
            return 0;
        }
        mem_copy(pr_from + i * 32, p + 8, 20);
        if imp_px_gid != 0 {
            store64(imp_px_gid + 8 * i, load64(p + 32));
        }
        mp_raw[i] = p + 40;
        mp_cap[i] = len;                 // mp_raw_of: the entry's bytes, inside the selection
        mp_len[i] = len;
        mp_strk[i] = 0;
        mp_st[i] = MP_OK;                // classified by the selector: pr_hints passes its sender
        pr_hs[i] = 1;
        pr_out[i] = 0;
        pr_sel[i] = i;
        p = p + 40 + (len + 7) / 8 * 8;
        i = i + 1;
    }
    pr_nsel = n;
    if nbp_grp == 1 {
        imp_px_gn = n;
    }
    return n;
}

// Executor: the block of selection seq (filled) on the tip, at out; built
// again once the sealer gave the parent's real hash when it read that hash
// before (k_retry). 1, else 0.
fn nbp_build(seq: u64, num: u64, ts: u64, bh: u64, out: u64) -> u64 {
    mem_copy(bh, bufaddr(vt_tip), 32);
    let pr = pr_pipe_build(bh, num, ts, out);
    if pr != 1 && nbk_on == 1 && (if_bh_miss == 1 || tp_bh_hit == 1) {
        while load64(nbs + 8) + 1 < num fuel 18446744073709551615 {
            if pr_dk_dead() == 1 {
                vt_propose_code = PR_E_SEALER;
                return 0;
            }
            nbp_nap(20000);
        }
        nbp_fill(seq);
        mem_copy(bh, bufaddr(vt_tip), 32);
        nbk_retry = nbk_retry + 1;
        pr = pr_pipe_build(bh, num, ts, out);
    }
    return pr;
}

// The executor (this process) over the selector's selections: the summary
// as the sequential loop prints it, with total_us the time from the first
// selection to the last block's finalization.
fn nb_pipe(bms: u64, feed: u64, nw: u64, maxb: u64, ts0: u64) -> u64 {
    // MAP_SHARED | MAP_ANONYMOUS | MAP_NORESERVE
    let m = syscall6(9, 0, 4096 + NBP_D * (NBP_SEL + NBP_RES), 3, 16417, 18446744073709551615, 0);
    if m > 18446744073709547520 {
        px_exit(70);
    }
    nbp = m;
    nbp_ts = arena_alloc(16);
    nbp_ls = arena_alloc(NBP_D * PR_MAXTX * 8);
    flush();
    let pid = syscall6(57, 0, 0, 0, 0, 0, 0);
    if pid == 0 {
        nbp_selector(bms, feed, nw, maxb, ts0);
    }
    if pid > 18446744073709547520 {
        px_exit(70);
    }
    mp_on = 0;                  // the selector's mempool: blocks drop nothing here
    sf_ws_code = 1;             // the selector reads nonces and balances, never code
    if nbk_on == 1 {
        let km = syscall6(9, 0, NBK_HDR + NBP_D * IMP_RQ_CAP, 3, 16417, 18446744073709551615, 0);
        if km > 18446744073709547520 {
            px_exit(70);
        }
        nbs = km;
        mem_copy(nbs + PR_DK_H, bufaddr(vt_tip), 32);   // block 0's (built before the forks)
        flush();
        let kp = syscall6(57, 0, 0, 0, 0, 0, 0);
        if kp == 0 {
            nbk_sealer(bms, ts0);
        }
        if kp > 18446744073709547520 {
            px_exit(70);
        }
        pr_dk = nbs;
        pr_dk_pid = kp;
        pr_dk_bh = 0;
        imp_b_defer = 1;
    }
    let h = nbp;
    let bh = arena_alloc(64);
    let out = arena_alloc(64);
    let num = 0;
    let seq = 0;
    let t_wait = 0;
    let t_fill = 0;
    let t_prop = 0;
    let t_exec = 0;
    let t_root = 0;
    let t_seal = 0;
    let t_dump = 0;
    let t_fin = 0;
    let ntx = 0;
    let built = 0;
    let bad = 0;
    let maxtx = 0;
    let tend = 0;
    let empty = 0;
    while 1 fuel 1000000 {
        if maxb > 0 && num >= maxb {
            break;
        }
        if empty >= 8 {
            // selections that build nothing (every transaction struck)
            bad = bad + 1;
            put('n'); put('b'); put(' '); put('f'); put('a'); put('i'); put('l');
            nb_kv('b', 'l', 'k', num);
            nb_kv('e', 'm', 'p', empty);
            put('\n');
            break;
        }
        let ta = nb_us();
        let stop = 0;
        while load64(h) <= seq fuel 18446744073709551615 {
            if load64(h + 24) == 1 && load64(h) <= seq {
                stop = 1;
                break;
            }
            nbp_nap(50000);
        }
        if stop == 1 {
            break;
        }
        let tb = nb_us();
        let sel = nbp_sel(seq);
        let n = nbp_fill(seq);
        num = num + 1;
        let tc = nb_us();
        if nbk_on == 1 {
            imp_rq_buf = nbk_rq(seq);
        }
        let pr = nbp_build(seq, num, ts0 + num * bms, bh, out);
        if pr == 1 && nbk_reorg > 0 && num % nbk_reorg == 0 && pr_nsel > 1 {
            let mx = vt_build_maxtx;
            vt_build_maxtx = pr_nsel / 2;
            nbp_fill(seq);
            nbk_reorgs = nbk_reorgs + 1;
            pr = nbp_build(seq, num, ts0 + num * bms, bh, out);
            vt_build_maxtx = mx;
        }
        let td = nb_us();
        if pr != 1 {
            bad = bad + 1;
            put('n'); put('b'); put(' '); put('f'); put('a'); put('i'); put('l');
            nb_kv('b', 'l', 'k', num);
            nb_kv('c', 'o', 'd', vt_propose_code);
            put('\n');
            flush();
            break;
        }
        let k = pr_nsel;
        if k == 0 {
            empty = empty + 1;
        } else {
            empty = 0;
        }
        let res = nbp_res(seq);
        let i = 0;
        while i < n fuel PR_MAXTX {
            // struck (0) only when this build's pr_strike struck it (its
            // mp_strk, 0 from nbp_fill): one it kept, above its sender's
            // nonce (#573), goes back like a cut one, and the selector,
            // which owns the mempool, keeps it too
            let f = 0;
            if i >= imp_b_cut || mp_strk[i] == 0 {
                f = 2;
            }
            store8(res + 64 + i, f);
            i = i + 1;
        }
        i = 0;
        while i < k fuel PR_MAXTX {
            store8(res + 64 + pr_sel[i], 1);
            i = i + 1;
        }
        let wl = ovl_dump(out, res + 64 + PR_MAXTX, NBP_RES - 64 - PR_MAXTX);
        if wl == 18446744073709551615 {
            bad = bad + 1;
            put('n'); put('b'); put(' '); put('f'); put('a'); put('i'); put('l');
            nb_kv('b', 'l', 'k', num);
            nb_kv('w', 's', 0, 1);

            put('\n');
            flush();
            break;
        }
        store64(res + 8, n);
        store64(res + 16, wl);
        store64(res, 1);
        if nbk_on == 1 {
            let sl = nbk_slot(seq);
            store64(sl, imp_rq_cnt);
            store64(sl + 8, imp_rq_n);
            store64(sl + 16, pr_gas);
            store64(nbs, seq + 1);
        }
        seq = seq + 1;
        store64(h + 8, seq);
        let te = nb_us();
        let len = pr_p;
        if nb_chain == 1 && nbk_on == 0 {
            put('B'); put(' '); put_num(num); put(' '); nb_hex(out, 32); put(' '); put('0'); put('\n');
            put('R'); put(' '); nb_hex(pr_buf, len); put('\n');
        }
        let tf0 = nb_us();
        vt_node_finalized(out, 0, num, 0, 0);
        let tf = nb_us();
        tend = tf;
        if mem_eq(bufaddr(vt_tip), out, 32) == 0 {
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
        t_wait = t_wait + tb - ta;
        t_fill = t_fill + tc - tb;
        t_prop = t_prop + td - tc;
        t_exec = t_exec + ex;
        t_root = t_root + root;
        t_seal = t_seal + pr_stg[PR_G_SEAL];
        t_dump = t_dump + te - td;
        t_fin = t_fin + tf - tf0;
        ntx = ntx + k;
        nb_gas = nb_gas + pr_gas;
        if k > maxtx {
            maxtx = k;
        }
        if num <= NB_BN {
            store64(nb_bt + 8 * (num - 1), k);
        }
        if nb_chain == 0 {
            put('n'); put('b'); put(' '); put('p'); put(' ');
            nb_kv('b', 'l', 'k', num);
            nb_kv('t', 'x', 's', k);
            nb_kv('g', 'a', 's', pr_gas);
            nb_kw(32, tb - ta);
            nb_kw(33, tc - tb);
            nb_kw(2, td - tc);
            nb_kw(6, ex);
            nb_kw(7, root);
            nb_kw(8, pr_stg[PR_G_SEAL]);
            nb_kw(34, te - td);
            nb_kw(9, tf - tf0);
            nb_kv('s', 'c', 'l', load64(sel + 8));
            nb_kv('s', 'l', 'r', load64(sel + 16));
            nb_kv('s', 'm', 'g', load64(sel + 24));
            nb_kv('s', 's', 'e', load64(sel + 32));
            nb_kv('s', 'a', 'p', load64(sel + 40));
            put('\n');
            flush();
        }
    }
    // the sealer's last blocks (the run ends when the last one is sealed)
    let ksealed = 0;
    if nbk_on == 1 {
        store64(nbs + 16, 1);
        let tk = nb_us();
        while load64(nbs + 24) == 0 && nb_us() < tk + 600000000 fuel 18446744073709551615 {
            if pr_dk_dead() == 1 {
                break;
            }
            nbp_nap(20000);
        }
        tend = nb_us();
        ksealed = load64(nbs + 8);
        if ksealed != num || load64(nbs + 32) != 0 {
            bad = bad + 1;
        }
    }
    // the selector's figures
    store64(h + 32, 1);
    let tw = nb_us();
    while load64(h + 40) == 0 && nb_us() < tw + 10000000 fuel 18446744073709551615 {
        nbp_nap(100000);
    }
    let t0 = load64(h + 48);
    let total = 1;
    if tend > t0 {
        total = tend - t0;
    }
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
    let sel = load64(h + 80) + load64(h + 88) + load64(h + 96);
    put('R'); put('E'); put('S'); put('U'); put('L'); put('T');
    nb_kw(40, 1 + nbp_grp);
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
    nb_kw(17, ntx * 1000000 / total);
    nb_kw(18, nb_gas / total);
    nb_kw(19, ntx * 1000000 / (load64(h + 64) + load64(h + 72) + 1));
    nb_kw(20, ntx * 1000000 / (sel + 1));
    nb_kw(21, ntx * 1000000 / (t_exec + 1));
    nb_kw(22, ntx * 1000000 / (t_root + 1));
    nb_kw(23, ntx * 1000000 / (t_seal + 1));
    nb_kw(24, ntx * 1000000 / (t_fin + 1));
    nb_kw(25, nb_sat(t_prop, t_exec + t_root + t_seal));
    nb_kw(26, p50);
    nb_kw(27, maxtx);
    nb_kw(35, t_wait);
    nb_kw(36, load64(h + 112));
    nb_kw(41, load64(h + 136));
    nb_kw(37, ntx * 1000000 / (load64(h + 104) + 1));
    nb_kw(38, ntx * 1000000 / (t_fill + 1));
    nb_kw(39, ntx * 1000000 / (t_dump + 1));
    nb_kv('g', 'r', 'p', load64(h + 144));
    if nbk_on == 1 {
        let kh = nbs + 64;
        nb_kw(42, 1);
        nb_kw(43, ntx * 1000000 / (load64(kh) + 1));
        nb_kw(44, ntx * 1000000 / (load64(kh + 8) + 1));
        nb_kw(45, ntx * 1000000 / (load64(kh + 16) + 1));
        nb_kw(46, ntx * 1000000 / (load64(kh + 24) + 1));
        nb_kw(47, ntx * 1000000 / (load64(kh + 32) + 1));
        nb_kw(48, ntx * 1000000 / (load64(kh + 40) + 1));
        nb_kw(49, load64(kh + 56));
        nb_kw(50, load64(kh + 64));
        nb_kw(51, pr_dk_wus);
        nb_kw(52, load64(nbs + 40));
        nb_kw(53, nbk_retry);
        nb_kw(54, load64(nbs + 32) + num - ksealed);
        nb_kw(55, nbk_reorgs);
        nb_kw(56, pr_dk_gone);
    }
    nb_kw(28, load64(h + 120));
    nb_kw(29, vt_n_build_skip);
    nb_kw(30, vt_n_build_cut);
    nb_kw(31, load64(h + 128));
    imp_px_summary();
    put('\n');
    flush();
    return 0;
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
    nb_rk = arena_alloc(64);
    nb_one = arena_alloc(32);
    hd_zero(nb_one, 32);
    store8(nb_one + 31, 1);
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
    nb_hold = nb_arg(7, NB_TXN);
    if nb_hold == 0 || nb_hold > NB_TXN {
        nb_hold = NB_TXN;
    }
    nb_txb = arena_alloc(NB_TXB);
    nb_off = arena_alloc(8 * NB_TXN);
    nb_len = arena_alloc(8 * NB_TXN);
    nb_bt = arena_alloc(8 * NB_BN);
    if_txquiet = 1;
    pr_init();
    mp_enable();
    let chain = 1337;
    let inited = 0;
    let anchored = 0;
    while 1 fuel 100000000 {
        nb_fill();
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
            if inited == 0 {
                imp_init(chain);
                vt_init();
                inited = 1;
            }
            prestate_reset();
            nb_gen_line();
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
        } else if tag == 'F' {
            get_hex(pa, 64);
            nb_fund(pa);
        } else if tag == 'I' {
            get_hex(pa, 64);
            nb_issuer(pa);
        } else if tag == 'X' {
            if anchored == 0 {
                if inited == 0 {
                    px_exit(60);
                }
                prestate_reset();
                let n0 = nb_gen_synth();
                if vt_anchor(raw, n0) != 0 {
                    px_exit(60);
                }
                anchored = 1;
                if nb_chain == 1 {
                    put('B'); put(' '); put('0'); put(' '); nb_hex(bufaddr(vt_tip), 32); put(' '); put('0'); put('\n');
                    put('R'); put(' '); nb_hex(raw, n0); put('\n');
                }
            }
            // the X lines are the windows' (nb_pull)
            ip = ip - 1;
            break;
        } else {
            skip_line();
        }
    }
    if anchored == 0 {
        px_exit(60);
    }
    flush();
    nb_pull();
    let pm = nb_arg(6, 0);
    nbk_on = nb_arg(8, 0);
    nb_sb = nb_arg(9, 0);
    if nb_sb > NB_SBN {
        nb_sb = NB_SBN;
    }
    if nb_sb > 0 {
        nb_sbrec = arena_alloc(NB_SBR);
    }
    nbk_lag = imp_env(bufaddr(nb_ek1), 12, 0);
    nbk_kill = imp_env(bufaddr(nb_ek2), 13, 0);
    nbk_badb = imp_env(bufaddr(nb_ek3), 12, 0);
    nbk_reorg = imp_env(bufaddr(nb_ek4), 9, 0);
    nbk_rng = imp_env(bufaddr(nb_ek5), 13, 1) * 2654435761 + 1;
    nb_bdl = imp_env(bufaddr(nb_ek6), 12, 0);
    nb_decoy = imp_env(bufaddr(nb_ek7), 9, 0);
    nb_maxtx = imp_env(bufaddr(nb_ek8), 9, 0);
    if pm == 1 || pm == 2 {
        if pm == 2 {
            nbp_grp = 1;
        }
        return nb_pipe(bms, feed, nw, maxb, nb_e_ts * 1000);
    }
    xm_start(imp_env(bufaddr(nb_ek9), 12, 0), vt_tip_num);
    nb_stamp = xm_on != 0;
    nb_lag = imp_env(bufaddr(nb_ek10), 11, 0);
    if nb_lag >= NB_FQ {
        nb_lag = NB_FQ - 1;
    }
    nb_sellog = imp_env(bufaddr(nb_ek11), 10, 0);
    let pce = imp_env(bufaddr(nb_ek12), 10, 9);
    if pce != 9 {
        nb_pcm = 1;
        pc_on = pce;
        nb_pcxn = imp_env(bufaddr(nb_ek13), 7, 5);
    }
    if nw > 0 {
        rcw_start(nw);
    }
    if imp_wm == 1 {
        vpx_init();                    // TL_WARM_BUILD: builds on persistent workers (node/vpx.tl)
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
    let t_sbmax = 0;
    let t_sbsum = 0;
    let t_sbuni = 0;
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
        mem_copy(bh, bufaddr(vt_tip), 32);
        if nb_lag > 0 && num > 1 {
            mem_copy(bh, bufaddr(nb_fq) + 32 * ((num - 1) % NB_FQ), 32);
        }
        vt_build_ms = nb_bdl;
        vt_build_maxtx = nb_maxtx;
        vpx_wm_tick();
        let pr = 0;
        if nb_sb > 0 {
            pr = nb_sb_propose(bh, num, ts, out);
            t_sbmax = t_sbmax + nb_sb_pmax;
            t_sbsum = t_sbsum + nb_sb_psum;
            t_sbuni = t_sbuni + nb_sb_uni;
        } else {
            if nb_decoy > 0 && num % nb_decoy == 0 {
                // a decoy first (NB_DECOY): a proposal on the same parent
                // in another view, kept verified and never finalized
                if nb_propose(bh, num + NB_DECOY_VIEW, ts, out) == 1 {
                    nb_ndecoy = nb_ndecoy + 1;
                }
                mem_copy(bh, bufaddr(vt_tip), 32);
            }
            pr = nb_propose(bh, num, ts, out);
        }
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
        if nb_pcm == 1 {
            nb_cls = nb_clsum();       // the classified entries, the block's still among them
        }
        let te = nb_us();
        mem_copy(bufaddr(nb_fq) + 32 * (num % NB_FQ), out, 32);
        if nb_lag == 0 {
            vt_node_finalized(out, 0, num, 0, 0);
        } else if num > nb_lag {
            vt_node_finalized(bufaddr(nb_fq) + 32 * ((num - nb_lag) % NB_FQ), 0, num - nb_lag, 0, 0);
        }
        let tf = nb_us();
        if nb_lag > 0 && num <= nb_lag {
            built = built + 1;
        } else if mem_eq(bufaddr(vt_tip), bufaddr(nb_fq) + 32 * ((num - nb_lag) % NB_FQ), 32) == 0 {
            bad = bad + 1;
        } else {
            built = built + 1;
        }
        if nb_sellog == 1 {
            put('n'); put('b'); put('s'); put(' ');
            nb_kv('b', 'l', 'k', num);
            nb_kv('t', 'x', 's', k);
            nb_kv('e', 'x', 'p', vt_n_build_expired);
            nb_kv('s', 't', 'k', mp_n_strike);
            nb_kv('s', 'k', 'p', vt_n_build_skip);
            nb_kv('l', 'i', 'v', mp_live);
            if nb_pcm == 1 {
                nb_kv('c', 'l', 's', nb_cls);
            }
            nb_kv('r', 'd', 0, xm_n_read + xm_n_nost);
            nb_kv('f', 's', 't', xm_n_fast);
            put('
');
            flush();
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
            nb_kv('c', 'a', 'p', pr_selcap);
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
    if nb_sb > 0 {
        put('S'); put('B');
        nb_sbw(1, nb_sb);
        nb_sbw(2, t_sbmax);
        nb_sbw(3, t_sbsum);
        nb_sbw(4, t_sbuni);
        nb_sbw(5, nb_sb_ptx);
        nb_sbw(6, ntx * 1000000 / (t_sbmax + 1));
        nb_sbw(7, ntx * 1000000 / (t_sbuni + 1));
        nb_sbw(8, ntx * 1000000 / (t_sbmax + t_sbuni + 1));
        nb_sbw(9, imp_sb_rep);
        nb_sbw(10, imp_sb_rerun);
        nb_sbw(11, imp_sb_norec);
        nb_sbw(12, pr_sb_tat);
        nb_sbw(13, pr_sb_tsel);
        nb_sbw(14, pr_sb_tbld);
        put('
');
    }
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
    nb_kw(25, nb_sat(t_prop, sel + t_exec + t_root + t_seal));
    nb_kw(26, p50);
    nb_kw(27, maxtx);
    nb_kw(57, vt_n_lwalk);
    nb_kw(28, vt_n_rcw_hit);
    nb_kw(29, vt_n_build_skip);
    nb_kw(30, vt_n_build_cut);
    nb_kw(31, nb_n - nb_used + mp_live);
    imp_px_summary();
    if nb_decoy > 0 {
        nb_kv('d', 'c', 'y', nb_ndecoy);
    }
    if xm_on != 0 {
        // node/sel_seen.tl: pr_seen's answers without the read, its reads
        // (a mark above the stamp, the stamp below the floor), the marks
        nb_kv('x', 'm', 'f', xm_n_fast);
        nb_kv('x', 'm', 'r', xm_n_read);
        nb_kv('x', 'm', 'm', xm_n_mark);
    }
    if nb_pcm == 1 {
        // node/pre_cls.tl: blocks made, entries pc_take classified, blocks of another fork
        nb_kv('p', 'c', 'm', nb_pcn);
        nb_kv('p', 'c', 't', pc_n_take);
        nb_kv('p', 'c', 'f', pc_n_fork);
    }
    nb_prop_summary();
    put('\n');
    flush();
    return 0;
}
@legacy;
