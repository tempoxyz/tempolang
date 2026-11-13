// Live follower driver (node lane). Built like drivers/node_import.tl (rt,
// hex, crypto, rlp, codec, tempo, sig, vectors, sighash, iface, hooks,
// tries, import.tl) plus sources.sh's FINS (FIN=1) and node/follow.tl, by
// scripts/node-follow/build.sh.
//
// Reads node/fetch.sh vector lines (C / B / T / F / A / S / R) as a stream
// from scripts/node-follow/fetch-live.sh, imports each block as soon as its
// R line arrives, keeps the parent between blocks (imp_advance), and prints
// one line per block:
//
//   blk <number> <hash> txs=<n> link=<ok|anchor|reorg:<depth>|gap:<missed>|orphan>
//       hdr=.. body=.. txroot=.. senders=.. exec=.. gas=.. rcpt=.. bloom=..
//       state=.. fin=.. code=<first failing stage or unavailable hook>
//       us=<import us> lag_ms=<now - block timestamp>
//
// each verdict ok / bad / na (not reached or the hook is a stub). A block
// whose parent hash is a recent block other than the last one (the fetcher
// re-sending from a common ancestor after a reorg) is linked to that block
// from the ring in node/follow.tl; a block past a hole re-anchors (gap).
// fin: the block's finalization certificate (a "Z <hex>" line before its R
// line, from consensus_getFinalization) verified by node/fin.tl: it must
// be a commonware simplex Finalization of this block's hash, in epoch
// number / epoch length (E line; 21600 on presto), with a round above the
// last verified one, and both BLS12-381 threshold signatures (the vote
// under TEMPO_FINALIZE, the VRF seed under TEMPO_SEED) must verify against
// the epoch's network identity. fin=ok: verified; bad: any of that fails;
// na: no certificate, or no identity known for its epoch.
// Identities: a "K <extra data hex>" line (scripts/node-follow/fetch-live.sh
// sends the outcome of the boundary block before the first block's epoch)
// and the extra data of every boundary block (the last of an epoch, whose
// OnchainDkgOutcome gives the next epoch's identity) once that block
// imported with its hash matching and fin not bad; on presto, tempo's
// mainnet network identity (from epoch 2042) when none is known. Each
// learned outcome prints
//   fin_identity <at block|0 for K> epoch=<e> kind=<new|reshare|full|bad>
// (reshare: same identity as epoch e - 1; full: a new one).
// Snapshots (node/snap.tl, full-state builds): "P <every> <path>" writes
// one after every block number divisible by every and at EOF (and, with
// Q's stop, the parent of the first bad block when that block committed
// nothing), atomically, while every block was all ok; "U <path>" loads one
// instead of the genesis, checks its state root (snapshot_root=ok|bad,
// exit 9 on bad) and links the next R line to its block.
// Every SUMMARY_EVERY blocks and at EOF a summary line gives the counts,
// blocks/s over wall time and the mean import time and lag, then fin_bad,
// fin_na and the mean and largest certificate verification time (fin_us_avg,
// fin_us_max; included in us=).

const SUMMARY_EVERY = 100;

var clbl: [u8; 512] = "ok millis shared_gas general_gas extra gas_used gas_limit_max base_fee_missing difficulty nonce ommers_hash wd_root_missing blob_fields parent_hash number gas_limit_delta gas_limit_min base_fee excess_blob timestamp ommers_body tx_root wd_root tx_invalid gas_sum receipts_root bloom state_root sender ";
var ulbl: [u8; 128] = "x u_sender u_state u_exec u_trie u_state_root u_cap ";
var fw: [u8; 512] = "blk txs link hdr body txroot senders exec gas rcpt bloom state code us lag_ms ok bad na reorg gap anchor orphan decode_fail summary blocks hash_ok linked executed gas_ok rcpt_ok bloom_ok state_ok all_ok reorgs gaps wall_ms blocks_per_s_x100 import_us_avg lag_ms_avg txs_total exec_with_txs first last fin fin_ok fin_bad fin_na fin_us_avg fin_us_max fin_identity epoch kind new reshare full genesis ";

var n_blocks: u64;
var n_hash_ok: u64;
var n_linked: u64;
var n_hdr_ok: u64;
var n_body_ok: u64;
var n_exec: u64;
var n_exec_tx: u64;
var n_gas_ok: u64;
var n_rcpt_ok: u64;
var n_bloom_ok: u64;
var n_state_ok: u64;
var n_all_ok: u64;
var n_reorg: u64;
var n_gap: u64;
var n_txs: u64;
var t_first: u64;
var t_last: u64;
var sum_us: u64;
var sum_lag: u64;
var b_first: u64;
var b_last: u64;
var pa: u64;
var pb: u64;
var pc: u64;
var fin: u64;          // arena: certificate bytes
var fin_len: u64;
var have_fin: u64;
var epoch_len: u64;
var n_fin_ok: u64;
var n_fin_bad: u64;
var n_fin_na: u64;
var fin_us: u64;
var fin_us_max: u64;
var kx: u64;           // arena: K line extra data
var quiet: u64;        // Q line: print blk lines only for blocks not all ok
var stop_bad: u64;     // Q line: exit 7 after the first block not all ok
var sum_every: u64;    // blocks between summaries (Q line; SUMMARY_EVERY)
var have_b: u64;       // a B line came since the last R line
var g_extra: u64;      // arena: G line extra data
var g_bad: u64;        // block 0 failed its genesis checks
var n_genesis_ok: u64; // block 0 matched the chainspec genesis and its alloc root
var snap_on: u64;      // P line: snapshots enabled
var snap_every: u64;   // P line: a snapshot after every block number divisible by it (0: at EOF only)
var snap_bad: u64;     // a block was not all ok: no more snapshots
var snap_last: u64;    // block of the last snapshot written or loaded

fn wch(which: u64, i: u64) -> u64 {
    if which == 0 {
        return clbl[i];
    }
    if which == 1 {
        return ulbl[i];
    }
    return fw[i];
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

fn w(k: u64) -> u64 {
    return put_word(2, k);
}

fn put_code(e: u64) -> u64 {
    if e > 100 && e < 107 {
        return put_word(1, e - 100);
    }
    if e >= E_COUNT {
        return put_num(e);
    }
    return put_word(0, e);
}

// " <word>=<verdict>": v 0 ok, 1 bad, 2 na.
fn verdict(k: u64, v: u64) -> u64 {
    put(' ');
    w(k);
    put('=');
    w(15 + v);
    return 0;
}

fn kv(k: u64, v: u64) -> u64 {
    put(' ');
    w(k);
    put('=');
    put_num(v);
    return 0;
}

fn hex_digit(d: u64) -> u64 {
    if d < 10 {
        return '0' + d;
    }
    return 'a' + d - 10;
}

fn put_hash(a: u64) -> u64 {
    put('0');
    put('x');
    let i = 0;
    while i < 32 fuel 32 {
        let b = load8(a + i);
        put(hex_digit(b / 16));
        put(hex_digit(b % 16));
        i = i + 1;
    }
    return 0;
}

fn summary() -> u64 {
    w(23);
    kv(24, n_blocks);
    kv(41, b_first);
    kv(42, b_last);
    kv(25, n_hash_ok);
    kv(26, n_linked);
    kv(27, n_exec);
    kv(40, n_exec_tx);
    kv(28, n_gas_ok);
    kv(29, n_rcpt_ok);
    kv(30, n_bloom_ok);
    kv(31, n_state_ok);
    kv(32, n_all_ok);
    kv(33, n_reorg);
    kv(34, n_gap);
    kv(39, n_txs);
    kv(44, n_fin_ok);
    kv(35, (t_last - t_first) / 1000);
    if n_blocks > 1 && t_last > t_first {
        kv(36, (n_blocks - 1) * 100000000 / (t_last - t_first));
    }
    if n_blocks > 0 {
        kv(37, sum_us / n_blocks);
        kv(38, sum_lag / n_blocks);
    }
    kv(45, n_fin_bad);
    kv(46, n_fin_na);
    if n_fin_ok + n_fin_bad > 0 {
        kv(47, fin_us / (n_fin_ok + n_fin_bad));
        kv(48, fin_us_max);
    }
    put('\n');
    flush();
    return 0;
}

fn b2v(c: u64) -> u64 {
    if c {
        return 1;
    }
    return 0;
}

// 0 ok, 1 bad, 2 no certificate (or no identity) for this block.
fn fin_check(num: u64) -> u64 {
    if have_fin == 0 {
        return 2;
    }
    let t0 = fol_now_us();
    let v = nfin_verify(fin, fin_len, imp_hash, num, epoch_len);
    let dt = fol_now_us() - t0;
    fin_us = fin_us + dt;
    if dt > fin_us_max {
        fin_us_max = dt;
    }
    return v;
}

// Learns the outcome at a..a+n; prints its fin_identity line.
fn fin_learn(at: u64, a: u64, n: u64) -> u64 {
    let r = nfin_learn(a, n);
    w(49);
    put(' ');
    put_num(at);
    if r != 0 {
        kv(50, nfin_o_epoch);
    }
    put(' ');
    w(51);
    put('=');
    if r == 0 {
        w(16);
    } else {
        w(51 + r);
    }
    put('\n');
    return 0;
}

fn do_block(num: u64, rawlen: u64) -> u64 {
    let t0 = fol_now_us();
    let mark = n_out;
    pn = 1;
    codec_err = 0;
    cap_full = 0;
    let e = dec_field(K_STRUCT, S_BLOCK, 0, raw, raw + rawlen);
    if have_b == 0 {
        // An R line alone: the number is the header's (the previous block's
        // + 1 when it does not decode) and the hash the sealed header's, so
        // hash_ok checks nothing; parent links still chain every block.
        num = imp_p_number + 1;
        if e == 0 && rd_end == raw + rawlen {
            num = imp_u(fld(0, 0), I_NUMBER);
            imp_seal(0);
            mem_copy(bh, imp_hash, 32);
        }
    }
    have_b = 0;
    if n_blocks == 0 {
        t_first = t0;
        b_first = num;
    }
    n_blocks = n_blocks + 1;
    b_last = num;
    w(0);
    put(' ');
    put_num(num);
    put(' ');
    put_hash(bh);
    if e != 0 || rd_end != raw + rawlen {
        put(' ');
        w(22);
        if cap_full != 0 {
            put(' ');
            put_code(U_CAP);
        }
        put('\n');
        imp_have_parent = 0;
        snap_bad = 1;
        t_last = fol_now_us();
        return 0;
    }
    let hdr = fld(0, 0);
    let inner = imp_inner(hdr);
    let ntx = pl[fld(0, B_TXS)];
    n_txs = n_txs + ntx;
    kv(1, ntx);
    imp_seal(0);
    let hash_ok = mem_eq(imp_hash, bh, 32);
    n_hash_ok = n_hash_ok + hash_ok;
    if imp_u(hdr, I_NUMBER) == 0 {
        // Block 0: checked against the chainspec genesis (G line) and the
        // root of its alloc (A/S lines after B 0), as drivers/node_import.tl.
        put(' ');
        w(55);
        put('=');
        e = imp_genesis(0);
        if e == 0 && hash_ok == 1 {
            w(15);
            n_genesis_ok = n_genesis_ok + imp_genesis_root_ok;
            n_all_ok = n_all_ok + 1;
            imp_advance(0);
            fol_ring_save();
        } else {
            w(16);
            put(' ');
            w(12);
            put('=');
            put_code(e);
            g_bad = 1;
            snap_bad = 1;
        }
        put('\n');
        t_last = fol_now_us();
        return 0;
    }
    // Link: the last block, a recent one (reorg), or none (anchor / gap).
    put(' ');
    w(2);
    put('=');
    let par = po[fld(inner, I_PARENT)];
    let linked = 0;
    let anchored = 0;
    if imp_have_parent == 0 {
        w(20);
        anchored = 1;
    } else if num == imp_p_number + 1 && mem_eq(par, imp_p_hash, 32) == 1 {
        w(15);
        linked = 1;
    } else if num > 0 && num <= imp_p_number && fol_ring_has(num - 1, par) == 1 {
        w(18);
        put(':');
        put_num(imp_p_number + 1 - num);
        n_reorg = n_reorg + 1;
        fol_ring_drop_above(num - 1, imp_p_number);
        fol_ring_restore(num - 1);
        linked = 1;
    } else if num > imp_p_number + 1 {
        w(19);
        put(':');
        put_num(num - imp_p_number - 1);
        n_gap = n_gap + 1;
        imp_have_parent = 0;
        anchored = 1;
    } else {
        w(21);
        imp_have_parent = 0;
    }
    e = imp_header_alone(hdr);
    if e == 0 && linked == 1 {
        e = imp_header_parent(hdr);
    }
    let first = e;
    if e == 0 {
        n_hdr_ok = n_hdr_ok + 1;
        n_linked = n_linked + linked;
    }
    verdict(3, b2v(e != 0));
    e = imp_body(0);
    if first == 0 {
        first = e;
    }
    if e == 0 {
        n_body_ok = n_body_ok + 1;
    }
    verdict(4, b2v(e != 0));
    verdict(5, 2 - 2 * imp_tx_root_checked);
    e = imp_execute(0);
    let r = imp_exec_reached;
    let v = 2;
    if r >= 1 {
        v = 0;
    }
    verdict(6, v);
    v = 2;
    if r >= 2 {
        v = 0;
        n_exec = n_exec + 1;
        if ntx > 0 {
            n_exec_tx = n_exec_tx + 1;
        }
    }
    verdict(7, v);
    v = 2;
    if r >= 2 {
        v = 1;
        if imp_gas_sum == imp_u(hdr, I_GAS_USED) {
            v = 0;
            n_gas_ok = n_gas_ok + 1;
        }
    }
    verdict(8, v);
    let gas_v = v;
    v = 2;
    if e == E_RECEIPTS_ROOT {
        v = 1;
    } else if e == 0 || e == E_BLOOM || e == E_STATE_ROOT || e == U_STATE_ROOT {
        v = 0;
        n_rcpt_ok = n_rcpt_ok + 1;
    }
    verdict(9, v);
    let rcpt_v = v;
    // Bloom: accumulated over every executed tx, compared here so it is
    // known even when an earlier check failed.
    v = 2;
    if r >= 2 {
        v = 1;
        if mem_eq(imp_bloom, po[fld(inner, I_BLOOM)], 256) == 1 {
            v = 0;
            n_bloom_ok = n_bloom_ok + 1;
        }
    }
    verdict(10, v);
    let bloom_v = v;
    v = 2;
    if e == 0 {
        v = 0;
        n_state_ok = n_state_ok + 1;
    } else if e == E_STATE_ROOT {
        v = 1;
    }
    verdict(11, v);
    let fs0 = nfin_seen;
    let fe0 = nfin_r_epoch;
    let fv0 = nfin_r_view;
    v = fin_check(num);
    if v == 0 {
        n_fin_ok = n_fin_ok + 1;
    } else if v == 1 {
        n_fin_bad = n_fin_bad + 1;
    } else {
        n_fin_na = n_fin_na + 1;
    }
    verdict(43, v);
    let fin_v = v;
    if gas_v == 0 && rcpt_v == 0 && bloom_v == 0 && first == 0 && hash_ok == 1 && linked + anchored > 0 {
        n_all_ok = n_all_ok + 1;
    }
    if first == 0 {
        first = e;
    }
    put(' ');
    w(12);
    put('=');
    put_code(first);
    // Same commit / abort rule as drivers/node_import.tl.
    let committed = 0;
    if e == 0 || e == U_STATE_ROOT {
        state_commit();
        committed = 1;
    } else if e > 100 && e < 107 {
        e = e;
    } else {
        state_abort();
    }
    imp_advance(0);
    fol_ring_save();
    let t1 = fol_now_us();
    t_last = t1;
    sum_us = sum_us + (t1 - t0);
    kv(13, t1 - t0);
    let bms = imp_ms(hdr);
    let lag = 0;
    if t1 / 1000 > bms {
        lag = t1 / 1000 - bms;
    }
    sum_lag = sum_lag + lag;
    kv(14, lag);
    put('\n');
    let all_ok = gas_v == 0 && rcpt_v == 0 && bloom_v == 0 && first == 0 && hash_ok == 1 && linked + anchored > 0 && fin_v != 1;
    if quiet == 1 && all_ok {
        n_out = mark;
    }
    if all_ok == 0 && snap_on == 1 && snap_bad == 0 && stop_bad == 1 && committed == 0 && linked == 1 && snap_last != num - 1 {
        // The block changed no committed state: snapshot its parent (from
        // the ring, the fin round as before its certificate), where a
        // replay resumes once the block imports after a fix.
        fol_ring_restore(num - 1);
        nfin_seen = fs0;
        nfin_r_epoch = fe0;
        nfin_r_view = fv0;
        snap_write(epoch_len);
        snap_last = num - 1;
    }
    if all_ok == 0 {
        snap_bad = 1;
    }
    if stop_bad == 1 && all_ok == 0 {
        summary();
        exit(7);
    }
    if all_ok && snap_on == 1 && snap_bad == 0 && snap_every != 0 && num % snap_every == 0 {
        snap_write(epoch_len);
        snap_last = num;
    }
    if epoch_len != 0 && (num + 1) % epoch_len == 0 && hash_ok == 1 && fin_v != 1 {
        let ex = fld(inner, I_EXTRA);
        fin_learn(num, po[ex], pl[ex]);
    }
    if n_blocks % sum_every == 0 {
        summary();
    }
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
    fin = arena_alloc(4096);
    kx = arena_alloc(65536);
    g_extra = arena_alloc(65536);
    sum_every = SUMMARY_EVERY;
    nfin_init();
    nfin_chain = 4217;
    epoch_len = 21600;
    fol_init();
    let chain = 4217;
    let inited = 0;
    let num = 0;
    let nt = 0;
    while 1 fuel 1000000000 {
        if fol_line() == 0 {
            break;
        }
        let tag = get_tag();
        if tag == 'C' {
            chain = get_dec();
            nfin_chain = chain;
        } else if tag == 'B' {
            if inited == 0 {
                imp_init(chain);
                inited = 1;
            }
            num = get_dec();
            get_hex(bh);
            get_dec();
            nt = 0;
            have_fin = 0;
            have_b = 1;
            prestate_reset();
            if num == 0 {
                imp_genesis_reset();
            }
        } else if tag == 'T' {
            if nt >= MAX_TX {
                exit(6);
            }
            get_hex(txh + nt * 32);
            nt = nt + 1;
        } else if tag == 'A' {
            get_hex(pa);
            get_hex(pb);
            let pnonce = get_dec();
            let cl = get_hex(pc);
            prestate_account(pa, pb, pnonce, pc, cl);
            if num == 0 {
                imp_genesis_account(pa, pb, pnonce, pc, cl);
            }
        } else if tag == 'S' {
            get_hex(pa);
            get_hex(pb);
            get_hex(pc);
            prestate_slot(pa, pb, pc);
            if num == 0 {
                imp_genesis_slot(pa, pb, pc);
            }
        } else if tag == 'W' {
            let wl = get_hex(pc);
            witness_node(pc, wl);
        } else if tag == 'F' {
            get_hex(tmp);
        } else if tag == 'G' {
            // G <nonce> <timestamp> <gas limit> <base fee> <extra> <mix> <coinbase>
            if inited == 0 {
                imp_init(chain);
                inited = 1;
            }
            get_hex(pa);
            let gts = get_dec();
            let ggl = get_dec();
            let gbf = get_dec();
            let gxl = get_hex(g_extra);
            get_hex(pb);
            get_hex(tmp);
            imp_genesis_header(pa, gts, ggl, gbf, g_extra, gxl, pb, tmp);
        } else if tag == 'Q' {
            // Q <summary every> <stop at the first bad block: 0|1>: replay
            // mode, a blk line only for a block that is not all ok, no TXG lines.
            quiet = 1;
            if_txquiet = 1;
            sum_every = get_dec();
            if sum_every == 0 {
                sum_every = SUMMARY_EVERY;
            }
            stop_bad = get_dec();
        } else if tag == 'L' {
            // L: live (after a replay): one blk line per block again,
            // a summary every SUMMARY_EVERY blocks.
            quiet = 0;
            sum_every = SUMMARY_EVERY;
        } else if tag == 'R' {
            if inited == 0 {
                imp_init(chain);
                inited = 1;
            }
            let n = get_hex(raw);
            if have_b == 0 {
                // no B line: what B does for the prestate and certificate
                prestate_reset();
            }
            do_block(num, n);
            flush();
        } else if tag == 'P' {
            // P <every> <path>: write snapshots (node/snap.tl) to path after
            // every block number divisible by every (0: none) and at EOF,
            // while every block so far was all ok.
            snap_every = get_dec();
            snap_get_path(0);
            snap_on = 1;
        } else if tag == 'U' {
            // U <path>: resume from a snapshot instead of the genesis (no
            // G / block 0 lines); its state root must match its header
            // (snapshot_root=ok) or the run stops (exit 9). The next R line
            // is the snapshot block's child.
            if inited == 0 {
                imp_init(chain);
                inited = 1;
            }
            snap_get_path(1);
            if snap_load() != 0 {
                exit(9);
            }
            if sn_epoch_len != 0 {
                epoch_len = sn_epoch_len;
            }
            snap_last = imp_p_number;
            fol_ring_save();
        } else if tag == 'Z' {
            fin_len = get_hex(fin);
            have_fin = 1;
        } else if tag == 'K' {
            fin_learn(0, kx, get_hex(kx));
        } else if tag == 'E' {
            epoch_len = get_dec();
        } else if tag == '#' {
            skip_line();
        } else {
            exit(4);
        }
    }
    if snap_on == 1 && snap_bad == 0 && imp_have_parent == 1 && snap_last != imp_p_number {
        snap_write(epoch_len);
    }
    summary();
    return 0;
}
