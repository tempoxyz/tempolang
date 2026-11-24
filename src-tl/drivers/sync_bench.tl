// Catch-up benchmark (tests/node/sync_bench/run.sh): a node behind the
// chain fetches the finalized blocks it lacks from tl peers over loopback
// TCP (net/peers.tl, net/resolver.tl on channel 4) and applies them on the
// full state (node/voter.tl), as the full-state validator does.
//
//   sync_bench MODE DELAY_MS PEERS LIMIT DIR [BAD] < node input
// The node input (node/genesis.sh's format: genesis alloc, R <block 0>,
// then B/R lines of blocks 1..N) gives the chain. Each block gets a
// finalization (view h, parent view h - 1) signed with a test key at
// threshold 1 (consensus/sign.tl; its key is the identity cwv_cert checks
// against), and the blocks with their finalizations go into a block store
// at DIR/sync-bench.blocks. PEERS forked peers dial the node and answer its
// channel-4 requests from that store (rv_answer), each answer DELAY_MS
// after the request (the round trip of a remote peer); LIMIT > 0 drops
// answers past LIMIT per second per peer (burst LIMIT), as Tempo's marshal
// channel quota does; peer BAD (1..PEERS) corrupts the finalizations it
// serves at heights 5 and 7 mod 10 (sb_corrupt). The node, anchored at genesis and given nothing
// else, catches up to block N:
//   MODE 0  the walk: Block(digest of N), then each missing parent in turn
//           (val_glue's vg_want_missing), the finalization of N checked,
//           then every block committed
//   MODE 1  the window: Finalized{h} for the next heights (rv_sy_*), runs
//           of held heights' finalizations checked as one batch
//           (cwv_batch_*, payload) and their blocks committed in height
//           order, as sx_validator's vd_sync
//   MODE 2  the window, only each run's top finalization BLS-checked, the
//           others deferred (rv_sy_done_anc) and checked as batches while
//           no run is ready and after the last block (dv_*), as
//           sx_validator's vd_sync and vd_dv_tick
// GAP 1 or 2 (MODE 2): the peers' store holds no finalization for the
// heights of sb_gap, as for a block finalized only as an ancestor of a
// later finalized one: every peer answers Finalized{h} there with Error,
// and the node must fetch those blocks by digest (the parent hash of the
// block above, net/resolver.tl's gap fill) and commit them under the run's
// checked top finalization (rv_sy_trim, as sx_validator's vd_sync). With
// GAP 1 peer BAD corrupts every finalization it serves, so a run's top
// fails above a gap block (rv_sy_fail_at asks the top again; failing the
// base kept the bad top held and stalled 2 of 3 runs); with GAP 2 it
// corrupts the blocks it serves by digest instead; with GAP 3 it adds a
// transaction to every block it serves (by digest or with its
// finalization), keeping the header, so the digest: the resolver refuses
// each such answer on arrival (rv_body_ok: the transactions root) and asks
// another peer, so none reaches execution.
// Prints "sync_bench mode M peers P delay D limit L blocks N ms T bps B
// bls_us U exec_us E req R tmo T err E bad B batches K batchfail F dv_ok
// dv_bad dv_us gap G body_bad Y" (G: gap blocks fetched, Y: answers
// refused for a body that does not match its header) and exits 0 when the
// tip is block N.

var sb_ns: [u8; 8] = "tl-rv";
var sb_tns: [u8; 8] = "TEMPO";
var sb_ext: [u8; 32] = "/sync-bench.blocks";
var sb_ext2: [u8; 32] = "/sync-bench-node.blocks";
var sb_m: [u8; 160] = "sync_bench mode peers delay limit blocks ms bps bls_us exec_us req tmo err bad batches batchfail dv_ok dv_bad dv_us gap body_bad ";
var sb_m_sign: [u8; 32] = "sync_bench: signing ms ";
var sb_tsb: [u8; 16];
var sb_sa: [u8; 16];
var sb_alen: [u8; 8];
const SB_MAXB = 4096;
var sb_boff: [u64; SB_MAXB];
var sb_blen: [u64; SB_MAXB];
var sb_bdig: u64;
var sb_bbuf: u64;
var sb_cert: u64;
var sb_clen: [u64; SB_MAXB];
var sb_n: u64;
var sb_ident: u64;
var sb_bls_us: u64;
var sb_exec_us: u64;
var sb_gapmode: u64;

// The heights without a finalization in GAP mode (below the tip N): every
// tenth from 3, a run of five (41..45), both edges of the 64-height
// window (64, 127 and 128) and the one under the tip.
fn sb_gap(h: u64) -> u64 {
    if sb_gapmode == 0 || h == 0 || h >= sb_n {
        return 0;
    }
    if h % 10 == 3 || (h >= 41 && h <= 45) || h == 64 || h == 127 || h == 128 || h + 1 == sb_n {
        return 1;
    }
    return 0;
}

fn sb_us() -> u64 {
    syscall6(228, 1, bufaddr(sb_tsb), 0, 0, 0, 0);
    return load64(bufaddr(sb_tsb)) * 1000000 + load64(bufaddr(sb_tsb) + 8) / 1000;
}

fn sb_num(p: u64) -> u64 {
    let v = 0;
    let i = 0;
    while load8(p + i) >= 48 && load8(p + i) <= 57 fuel 20 {
        v = v * 10 + load8(p + i) - 48;
        i = i + 1;
    }
    return v;
}

// " word v": word k of sb_m and v.
fn sb_kv(k: u64, v: u64) -> u64 {
    let i = 0;
    while k > 0 fuel 160 {
        if sb_m[i] == ' ' {
            k = k - 1;
        }
        i = i + 1;
    }
    put(' ');
    while sb_m[i] != ' ' fuel 160 {
        put(sb_m[i]);
        i = i + 1;
    }
    put(' ');
    put_num(v);
    return 0;
}

fn sb_key(dst: u64, seed: u64) -> u64 {
    let i = 0;
    while i < 32 fuel 32 {
        store8(dst + i, (seed * 59 + i * 11 + 5) & 255);
        i = i + 1;
    }
    return 0;
}

// dir || ext, NUL-terminated (the file unlinked).
fn sb_path(dir: u64, dl: u64, ext: u64) -> u64 {
    let n = 0;
    while load8(ext + n) != 0 fuel 64 {
        n = n + 1;
    }
    let p = arena_alloc(dl + n + 1);
    rv_cpy(p, dir, dl);
    rv_cpy(p + dl, ext, n);
    store8(p + dl + n, 0);
    syscall6(87, p, 0, 0, 0, 0, 0);
    return p;
}

// The node input: anchor at block 0, keep blocks 1..N.
fn sb_load() -> u64 {
    tempo_schemas();
    raw = arena_alloc(RAW_CAP);
    bh = arena_alloc(64);
    tmp = arena_alloc(64);
    let pa = arena_alloc(64);
    let pb = arena_alloc(64);
    let pc = arena_alloc(1048576);
    pr_init();
    sb_bdig = arena_alloc(32 * SB_MAXB);
    sb_bbuf = arena_alloc(67108864);
    read_in();
    let chain = 4217;
    let inited = 0;
    let num = 0;
    let anch = 0;
    let off = 0;
    while 1 fuel 100000000 {
        let tag = get_tag();
        if tag == 0 {
            break;
        }
        if tag == 'C' {
            chain = get_dec();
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
            if anch == 0 {
                if num != 0 || vt_anchor(raw, n) != 0 {
                    exit(60);
                }
                anch = 1;
            } else if num == sb_n + 1 && num < SB_MAXB && off + n < 67108864 {
                sb_n = num;
                sb_boff[num] = off;
                sb_blen[num] = n;
                rv_cpy(sb_bbuf + off, raw, n);
                mem_copy(sb_bdig + 32 * num, bh, 32);
                off = off + n;
            }
        } else {
            skip_line();
        }
    }
    prestate_reset();
    return anch;
}

// Finalizations of blocks 1..N under the test key; 1 when the first checks.
fn sb_sign() -> u64 {
    cw_init();
    cwv_init(bufaddr(sb_tns), 5);
    let sk = arena_alloc(32);
    let i = 0;
    while i < 32 fuel 32 {
        store8(sk + i, i + 1);
        i = i + 1;
    }
    cws_set_share(sk);
    sb_ident = arena_alloc(96);
    cws_my_pk(sb_ident);
    sb_cert = arena_alloc(256 * SB_MAXB);
    let v = arena_alloc(512);
    let h = 1;
    while h <= sb_n fuel SB_MAXB {
        let vl = cws_vote(v, VoteKind.Finalize, 0, h, h - 1, sb_bdig + 32 * h, 0);
        if vl == 0 || cw_decode_vote(v, vl) != 1 {
            return 0;
        }
        sb_clen[h] = cw_encode_cert(sb_cert + 256 * h, VoteKind.Finalize, 0, h, h - 1, sb_bdig + 32 * h, cw_vsig, cw_ssig);
        h = h + 1;
    }
    if cw_decode_cert(sb_cert + 256, sb_clen[1]) != 1 {
        return 0;
    }
    return cwv_cert(sb_ident);
}

// --- a peer -------------------------------------------------------------------------

const SB_Q = 256;
const SB_QSZ = 133120;
var sb_qdue: [u64; SB_Q];
var sb_qlen: [u64; SB_Q];

// Peer BAD's Finalized answers at heights 5 mod 10 carry the seed signature
// in place of the vote signature (both valid points: only the pairing
// check tells), at 7 mod 10 a vote signature with its last byte flipped.
fn sb_corrupt(k: u64) -> u64 {
    // GAP 2: a block by digest with its last byte flipped; GAP 1: every
    // finalization (below, at any height)
    if sb_gapmode == 2 && rv_ksub == 0 {
        if rv_decode(rv_tx, k) == 1 && rv_kind == 1 && rv_len > 0 {
            store8(rv_tx + rv_off + rv_len - 1, load8(rv_tx + rv_off + rv_len - 1) ^ 1);
            return 1;
        }
        return 0;
    }
    if rv_ksub != 1 || (sb_gapmode != 1 && rv_kh % 10 != 5 && rv_kh % 10 != 7) {
        return 0;
    }
    let h = rv_kh;
    if rv_decode(rv_tx, k) != 1 || rv_kind != 1 {
        return 0;
    }
    let end = rv_off + rv_len;
    pp_pos = rv_off;
    pp_varint(rv_tx, end, 64);
    pp_varint(rv_tx, end, 64);
    pp_varint(rv_tx, end, 64);
    let vs = rv_tx + pp_pos + 32;
    if h % 10 == 5 {
        rv_cpy(vs, vs + 48, 48);
    } else {
        store8(vs + 47, load8(vs + 47) ^ 1);
    }
    return 1;
}

// GAP 3: the block the answer k carries (by digest, or after its
// finalization) with one more transaction (a 3-byte typed one) appended to
// its list, its header, so its digest, kept. The answer's new length.
var sb_xb: u64;
fn sb_body(k: u64) -> u64 {
    let sub = rv_ksub;
    if sub > 1 || rv_decode(rv_tx, k) != 1 || rv_kind != 1 {
        return k;
    }
    let end = rv_off + rv_len;
    pp_pos = rv_off;
    if sub == 1 {
        pp_varint(rv_tx, end, 64);
        pp_varint(rv_tx, end, 64);
        pp_varint(rv_tx, end, 64);
        pp_pos = pp_pos + 32 + 96;
    }
    if pp_err == 1 || pp_pos >= end {
        return k;
    }
    let pre = pp_pos - rv_off;
    let b = rv_tx + pp_pos;
    let be = rv_tx + end;
    if rlp_list(b, be) != 0 || rlp_list(rd_off, be) != 0 {
        return k;
    }
    let he = rd_end;
    if rlp_list(he, be) != 0 {
        return k;
    }
    let tp = rd_off;
    let te = rd_end;
    if sb_xb == 0 {
        sb_xb = arena_alloc(1048576);
    }
    let x = sb_xb;
    rv_cpy(x, rv_tx + rv_off, pre);
    let txl = te - tp + 4;
    let tl = rlp_put_hdr_len(txl) + txl;
    // the block's payload: its header, the longer list, the rest
    rlp_list(b, be);
    let h0 = rd_off;
    let bl = (he - h0) + tl + (be - te);
    let p = pre;
    p = p + rlp_put_hdr_s(x, 1048576, p, 0xc0, bl);
    rv_cpy(x + p, h0, he - h0);
    p = p + he - h0;
    p = p + rlp_put_hdr_s(x, 1048576, p, 0xc0, txl);
    rv_cpy(x + p, tp, te - tp);
    p = p + te - tp;
    store8(x + p, 0x83);
    store8(x + p + 1, 2);
    store8(x + p + 2, 0xab);
    store8(x + p + 3, 0xcd);
    p = p + 4;
    rv_cpy(x + p, te, be - te);
    p = p + be - te;
    return rv_resp(rv_tx, rv_id, x, p);
}

fn sb_peer(port: u64, sk: u64, lpk: u64, delay: u64, limit: u64, bad: u64) -> u64 {
    let c = arena_alloc(NS_BYTES);
    let buf = arena_alloc(1048576);
    let tx = arena_alloc(1048576);
    let q = arena_alloc(SB_QSZ * SB_Q);
    let fd = sk_connect(2130706433, port);
    if nc_dial(c, fd, 0, 0, sk, bufaddr(sb_ns), 5, lpk) != 0 {
        exit(20);
    }
    let qh = 0;
    let qt = 0;
    let tok = 1000 * limit;
    let tt = sk_now_ms();
    let t0 = tt;
    while sk_now_ms() < t0 + 300000 fuel 100000000 {
        let wait = 5;
        if qt < qh {
            let now = sk_now_ms();
            if sb_qdue[qt % SB_Q] <= now {
                wait = 0;
            } else if sb_qdue[qt % SB_Q] - now < wait {
                wait = sb_qdue[qt % SB_Q] - now;
            }
        }
        let n = NC_TIMEOUT;
        if wait > 0 {
            n = nc_recv(c, fd, buf, 1048576, wait);
        }
        if n == NS_FAIL {
            exit(0);
        }
        if n != NC_TIMEOUT && pp_decode(buf, n, 1048576) == 1 && pp_kind == 0 && pp_ch == RV_CH {
            let m = buf + pp_off;
            if rv_decode(m, pp_len) == 1 && rv_kind == 0 && qh - qt < SB_Q {
                let k = rv_answer(m);
                if bad == 1 && sb_gapmode == 3 {
                    k = sb_body(k);
                } else if bad == 1 {
                    sb_corrupt(k);
                }
                let e = qh % SB_Q;
                rv_cpy(q + SB_QSZ * e, rv_tx, k);
                sb_qlen[e] = k;
                sb_qdue[e] = sk_now_ms() + delay;
                qh = qh + 1;
            }
        }
        let now = sk_now_ms();
        while qt < qh && sb_qdue[qt % SB_Q] <= now fuel SB_Q {
            let e = qt % SB_Q;
            qt = qt + 1;
            let send = 1;
            if limit > 0 {
                tok = tok + (now - tt) * limit;
                if tok > 1000 * limit {
                    tok = 1000 * limit;
                }
                tt = now;
                if tok < 1000 {
                    send = 0;
                } else {
                    tok = tok - 1000;
                }
            }
            if send == 1 {
                let k = pp_data_s(tx, 1048576, RV_CH, q + SB_QSZ * e, sb_qlen[e]);
                if nc_send(c, fd, tx, k) != 0 {
                    exit(0);
                }
            }
        }
    }
    exit(0);
    return 0;
}

// --- the node -----------------------------------------------------------------------

// The finalization at c (cl bytes, with its tag) of block d checked as
// sx_validator's vd_sync does; 1 ok.
fn sb_check(c: u64, cl: u64, d: u64) -> u64 {
    let t = sb_us();
    let ok = cw_decode_cert(c, cl) == 1 && cw_kind == VoteKind.Finalize && mem_eq(cw_payload, d, 32) == 1 && cwv_cert(sb_ident) == 1;
    sb_bls_us = sb_bls_us + sb_us() - t;
    return ok;
}

fn sb_commit(d: u64, b: u64, bl: u64, view: u64, c: u64, cl: u64) -> u64 {
    let t = sb_us();
    vt_node_block(d, b, bl);
    vt_node_finalized(d, 0, view, c, cl);
    sb_exec_us = sb_exec_us + sb_us() - t;
    return vt_have_tip == 1 && mem_eq(bufaddr(vt_tip), d, 32) == 1;
}

// MODE 0: Block(N), then its missing parents one at a time.
fn sb_walk(t0: u64) -> u64 {
    let top = sb_bdig + 32 * sb_n;
    rv_want(top, t0);
    let now = t0;
    while now < t0 + 600000 fuel 100000000 {
        rv_tick(now);
        if np_poll(1) == 1 && np_ch == RV_CH {
            if rv_on_msg(np_from, np_msg, np_len, sk_now_ms()) == 2 {
                let t = sb_us();
                vt_node_block(rv_got_dig, np_msg + rv_off, rv_len);
                sb_exec_us = sb_exec_us + sb_us() - t;
                // the first block missing on the way back to the tip
                let s = vt_find(top);
                let done = 0;
                while s != VT_NONE fuel 100000 {
                    let pd = bufaddr(vt_par) + 32 * s;
                    if mem_eq(pd, bufaddr(vt_tip), 32) == 1 {
                        done = 1;
                        break;
                    }
                    let p = vt_find(pd);
                    if p == VT_NONE {
                        rv_want(pd, sk_now_ms());
                    }
                    s = p;
                }
                if done == 1 {
                    let c = sb_cert + 256 * sb_n;
                    if sb_check(c, sb_clen[sb_n], top) == 0 {
                        return 0;
                    }
                    let t1 = sb_us();
                    vt_node_finalized(top, 0, sb_n, c, sb_clen[sb_n]);
                    sb_exec_us = sb_exec_us + sb_us() - t1;
                    return vt_have_tip == 1 && mem_eq(bufaddr(vt_tip), top, 32) == 1;
                }
            }
        }
        now = sk_now_ms();
    }
    return 0;
}

// MODE 2: a run whose top finalization checks commits every block of it,
// the ones below deferred; 1 at block N.
var sb_top: u64;
var sb_dv_ok: u64;
var sb_dv_bad: u64;
var sb_dv_us: u64;
fn sb_run_top(cb: u64, k: u64, now: u64) -> u64 {
    // gap blocks: the run ends at its last finalization
    let run = rv_sy_cut(k);
    if run == 0 {
        return 0;
    }
    k = rv_sy_len(run);
    let gap = rv_sy_rgap;
    let t = sb_us();
    let good = 1;
    let bad = rv_sy_fin(mem_sub(k, 1));
    let i = 0;
    while i < k fuel SB_BATCH {
        rv_sy_pick_at(i);
        let c = cb + 256 * i;
        sb_len[i] = 0;
        if rv_sy_cl != 0 {
            sb_len[i] = rv_sy_cl + 1;
            store8(c, VoteKind.Finalize);
            rv_cpy(c + 1, rv_sy_c, rv_sy_cl);
            if cw_decode_cert(c, rv_sy_cl + 1) == 0 || cw_kind != VoteKind.Finalize || mem_eq(cw_payload, rv_sy_d, 32) == 0 {
                if good == 1 {
                    bad = rv_sy_fin(i);
                }
                good = 0;
            }
        }
        i = i + 1;
    }
    sb_batches = sb_batches + 1;
    let ok = 0;
    if good == 1 {
        rv_sy_pick_at(k - 1);
        if cw_decode_cert(cb + 256 * (k - 1), sb_len[k - 1]) == 1 && cwv_cert(sb_ident) == 1 {
            ok = k;
        }
    }
    if ok == 0 && gap == 1 {
        sb_bfail = sb_bfail + 1;
        sb_bls_us = sb_bls_us + sb_us() - t;
        if bad == 0 {
            rt_fatal(70);
            return 0;
        }
        rv_sy_refuse(run, bad, now);
        return 0;
    }
    if ok == 0 {
        // one by one, up to the first bad one
        sb_bfail = sb_bfail + 1;
        while ok < k fuel SB_BATCH {
            rv_sy_pick_at(ok);
            let c = cb + 256 * ok;
            if cw_decode_cert(c, sb_len[ok]) == 0 || cw_kind != VoteKind.Finalize || mem_eq(cw_payload, rv_sy_d, 32) == 0 || cwv_cert(sb_ident) != 1 {
                break;
            }
            ok = ok + 1;
        }
    }
    sb_bls_us = sb_bls_us + sb_us() - t;
    if ok == 0 {
        let f0 = rv_sy_fin(0);
        if f0 == 0 {
            rt_fatal(70);
            return 0;
        }
        rv_sy_refuse(run, f0, now);
        return 0;
    }
    let rok = rv_sy_accept(run, ok);
    if rok == 0 {
        return 0;
    }
    let topok = 0;
    if ok == k && good == 1 {
        topok = 1;
    }
    i = 0;
    while i < ok fuel SB_BATCH {
        rv_sy_pick_at(0);
        let c = cb + 256 * i;
        let view = 0;
        if sb_len[i] != 0 {
            cw_decode_cert(c, sb_len[i]);
            view = cw_view;
        }
        let cl = sb_len[i];
        if topok == 1 && i + 1 < ok {
            cl = 0;
        }
        let done = sb_commit(rv_sy_d, rv_sy_b, rv_sy_bl, view, c, cl);
        if done == 0 {
            rv_sy_unapplied(rok, now);
            return 0;
        }
        if cl == 0 {
            rv_sy_apply(rok, 1, now);
        } else {
            rv_sy_apply(rok, 0, now);
        }
        if vt_tip_num == sb_n {
            return 1;
        }
        i = i + 1;
    }
    return 0;
}

// Deferred finalizations, as sx_validator's vd_dv_tick: up to SB_BATCH as
// one batch, one by one when it fails.
fn sb_dv_tick() -> u64 {
    let n = rv_dv_count();
    if n == 0 {
        return 0;
    }
    if n > SB_BATCH {
        n = SB_BATCH;
    }
    let cb = sb_dvb;
    cwv_batch_reset();
    let good = 1;
    let i = 0;
    while i < n fuel SB_BATCH {
        let d = rv_dv_at(i);
        let c = cb + 256 * i;
        sb_len[i] = 0;
        if d != 0 && rv_dv_ccl + 1 <= 256 {
            store8(c, VoteKind.Finalize);
            rv_cpy(c + 1, rv_dv_c, rv_dv_ccl);
            sb_len[i] = rv_dv_ccl + 1;
        }
        if sb_len[i] == 0 {
            good = 0;
        } else if cw_decode_cert(c, sb_len[i]) == 0 || cw_kind != VoteKind.Finalize || mem_eq(cw_payload, d, 32) == 0 || cwv_batch_add() != 1 {
            good = 0;
        }
        i = i + 1;
    }
    let all = 0;
    if good == 1 && cwv_batch_check(sb_ident) == 1 {
        all = 1;
    }
    i = 0;
    while i < n fuel SB_BATCH {
        let ok = all;
        if all == 0 && sb_len[i] != 0 {
            let d = rv_dv_at(i);
            let c = cb + 256 * i;
            if cw_decode_cert(c, sb_len[i]) == 1 && cw_kind == VoteKind.Finalize && mem_eq(cw_payload, d, 32) == 1 && cwv_cert(sb_ident) == 1 {
                ok = 1;
            }
        }
        if ok == 1 && rv_dv_store(i) == 1 {
            sb_dv_ok = sb_dv_ok + 1;
        } else if ok == 0 {
            sb_dv_bad = sb_dv_bad + 1;
        }
        i = i + 1;
    }
    rv_dv_pop(n);
    return n;
}
var sb_dvb: u64;

// MODE 1: the window, runs of held heights checked as one batch, as
// sx_validator's vd_sync.
const SB_BATCH = 32;
var sb_len: [u64; SB_BATCH];
var sb_batches: u64;
var sb_bfail: u64;
// MODE 1's run: its finalizations checked as one batch (one by one when
// it fails) and committed up to the first bad one; 1 at block N.
fn sb_run_batch(cb: u64, k: u64, now: u64) -> u64 {
    let run = rv_sy_cut(k);
    if run == 0 {
        return 0;
    }
    k = rv_sy_len(run);
    let t = sb_us();
    cwv_batch_reset();
    let good = 1;
    let i = 0;
    while i < k fuel SB_BATCH {
        rv_sy_pick_at(i);
        let c = cb + 256 * i;
        sb_len[i] = rv_sy_cl + 1;
        store8(c, VoteKind.Finalize);
        rv_cpy(c + 1, rv_sy_c, rv_sy_cl);
        if cw_decode_cert(c, rv_sy_cl + 1) == 0 || cw_kind != VoteKind.Finalize || mem_eq(cw_payload, rv_sy_d, 32) == 0 || cwv_batch_add() != 1 {
            good = 0;
        }
        i = i + 1;
    }
    sb_batches = sb_batches + 1;
    let ok = 0;
    if good == 1 && cwv_batch_check(sb_ident) == 1 {
        ok = k;
    } else {
        // one by one, up to the first bad one
        sb_bfail = sb_bfail + 1;
        while ok < k fuel SB_BATCH {
            rv_sy_pick_at(ok);
            let c = cb + 256 * ok;
            if cw_decode_cert(c, sb_len[ok]) == 0 || cw_kind != VoteKind.Finalize || mem_eq(cw_payload, rv_sy_d, 32) == 0 || cwv_cert(sb_ident) != 1 {
                break;
            }
            ok = ok + 1;
        }
    }
    sb_bls_us = sb_bls_us + sb_us() - t;
    if ok == 0 {
        let f0 = rv_sy_fin(0);
        if f0 == 0 {
            rt_fatal(70);
            return 0;
        }
        rv_sy_refuse(run, f0, now);
        return 0;
    }
    let rok = rv_sy_accept(run, ok);
    if rok == 0 {
        return 0;
    }
    i = 0;
    while i < ok fuel SB_BATCH {
        rv_sy_pick_at(0);
        let c = cb + 256 * i;
        cw_decode_cert(c, sb_len[i]);
        if sb_commit(rv_sy_d, rv_sy_b, rv_sy_bl, cw_view, c, sb_len[i]) == 0 {
            rv_sy_unapplied(rok, now);
            return 0;
        }
        rv_sy_apply(rok, 0, now);
        if vt_tip_num == sb_n {
            return 1;
        }
        i = i + 1;
    }
    return 0;
}

fn sb_window(t0: u64) -> u64 {
    let cb = arena_alloc(256 * SB_BATCH);
    let now = t0;
    rv_sy_set(vt_tip_num + 1, bufaddr(vt_tip));
    while now < t0 + 600000 fuel 100000000 {
        rv_sy_tick(now);
        if np_poll(1) == 1 && np_ch == RV_CH {
            rv_on_msg(np_from, np_msg, np_len, sk_now_ms());
        }
        now = sk_now_ms();
        let k = rv_sy_run(now, SB_BATCH);
        if k == 0 && sb_top == 1 {
            let t = sb_us();
            sb_dv_tick();
            sb_dv_us = sb_dv_us + sb_us() - t;
        }
        if k > 0 && sb_top == 1 {
            if sb_run_top(cb, k, now) == 1 {
                return 1;
            }
            rv_sy_set(vt_tip_num + 1, bufaddr(vt_tip));
        } else if k > 0 {
            if sb_run_batch(cb, k, now) == 1 {
                return 1;
            }
            rv_sy_set(vt_tip_num + 1, bufaddr(vt_tip));
        }
    }
    return 0;
}

fn main() -> u64 {
    if argc() < 6 {
        return 2;
    }
    let mode = sb_num(sys_argv(1));
    let delay = sb_num(sys_argv(2));
    let npeer = sb_num(sys_argv(3));
    let limit = sb_num(sys_argv(4));
    let dir = sys_argv(5);
    let dl = sys_n;
    let badp = 0;
    if argc() > 6 {
        badp = sb_num(sys_argv(6));
    }
    if argc() > 7 {
        sb_gapmode = sb_num(sys_argv(7));
    }
    if sb_gapmode == 1 && mode != 2 {
        return 2;
    }
    if npeer == 0 || npeer + 1 > NP_MAX {
        return 2;
    }
    keccak_init();
    if sb_load() == 0 || sb_n == 0 {
        return 3;
    }
    let ts = sk_now_ms();
    if sb_sign() != 1 {
        return 4;
    }
    let sign_ms = sk_now_ms() - ts;
    // the peers' store
    rv_init(sk_now_ms());
    if bs_open(sb_path(dir, dl, bufaddr(sb_ext)), 65536) != 1 {
        return 5;
    }
    let h = 1;
    while h <= sb_n fuel SB_MAXB {
        let c = sb_cert + 256 * h;
        let cl = sb_clen[h] - 1;
        if sb_gap(h) == 1 {
            cl = 0;
        }
        bs_put(h, sb_bdig + 32 * h, c + 1, cl, sb_bbuf + sb_boff[h], sb_blen[h]);
        h = h + 1;
    }
    let sks = arena_alloc(32 * NP_MAX);
    let keys = arena_alloc(32 * NP_MAX);
    let i = 0;
    while i <= npeer fuel NP_MAX {
        sb_key(sks + 32 * i, i + 1);
        ed25519_pubkey(sks + 32 * i, keys + 32 * i);
        i = i + 1;
    }
    npv_init(sks, bufaddr(sb_ns), 5, keys, npeer + 1, 0);
    np_lfd = sk_listen(2130706433, 0);
    store64(bufaddr(sb_alen), 16);
    syscall6(51, np_lfd, bufaddr(sb_sa), bufaddr(sb_alen), 0, 0, 0);
    let port = sb_sa[2] * 256 + sb_sa[3];
    flush();
    i = 1;
    while i <= npeer fuel NP_MAX {
        let pid = syscall6(SYS_FORK, 0, 0, 0, 0, 0, 0);
        if pid == 0 {
            sb_peer(port, sks + 32 * i, keys, delay, limit, i == badp);
        }
        i = i + 1;
    }
    // the node's own store, empty
    sys_close(bs_fd);
    if bs_open(sb_path(dir, dl, bufaddr(sb_ext2)), 65536) != 1 {
        return 5;
    }
    let now = sk_now_ms();
    let tc = now;
    while np_connected() < npeer && now < tc + 10000 fuel 1000000 {
        np_poll(20);
        now = sk_now_ms();
    }
    if np_connected() < npeer {
        return 6;
    }
    let t0 = sk_now_ms();
    let ok = 0;
    if mode == 0 {
        ok = sb_walk(t0);
    } else {
        if mode == 2 {
            sb_top = 1;
        }
        sb_dvb = arena_alloc(256 * SB_BATCH);
        ok = sb_window(t0);
    }
    let ms = sk_now_ms() - t0;
    if ms == 0 {
        ms = 1;
    }
    // the deferred finalizations left, checked after the last block
    let tdv = sb_us();
    while rv_dv_count() > 0 fuel 1000 {
        sb_dv_tick();
    }
    sb_dv_us = sb_dv_us + sb_us() - tdv;
    put('s'); put('y'); put('n'); put('c'); put('_'); put('b'); put('e'); put('n'); put('c'); put('h');
    sb_kv(1, mode);
    sb_kv(2, npeer);
    sb_kv(3, delay);
    sb_kv(4, limit);
    sb_kv(5, vt_tip_num);
    sb_kv(6, ms);
    sb_kv(7, vt_tip_num * 1000 / ms);
    sb_kv(8, sb_bls_us);
    sb_kv(9, sb_exec_us);
    sb_kv(10, rv_reqs + rv_sy_req);
    sb_kv(11, rv_tmos + rv_sy_tmo);
    sb_kv(12, rv_errs + rv_sy_err);
    sb_kv(13, rv_bad + rv_sy_bad);
    sb_kv(14, sb_batches);
    sb_kv(15, sb_bfail);
    sb_kv(16, sb_dv_ok);
    sb_kv(17, sb_dv_bad);
    sb_kv(18, sb_dv_us);
    sb_kv(19, rv_sy_gap);
    sb_kv(20, rv_body_bad);
    put(10);
    flush();
    na_eputs(bufaddr(sb_m_sign), 32);
    na_enum(sign_ms);
    na_eput(10);
    na_eflush();
    syscall6(87, sb_path(dir, dl, bufaddr(sb_ext)), 0, 0, 0, 0, 0);
    syscall6(87, sb_path(dir, dl, bufaddr(sb_ext2)), 0, 0, 0, 0, 0);
    if ok == 1 && vt_tip_num == sb_n {
        return 0;
    }
    return 1;
}
@legacy;
