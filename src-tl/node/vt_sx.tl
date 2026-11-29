// node/vt_sx.tl: streamed verify (TL_SX, "X <mode>" on the node input is
// not used: the environment's TL_SX=1 or 2 at the glue's start, vsx_cfg).
// A peer's block executes in a forked child while its parts arrive
// (net/bparts.tl, node/val_glue.tl vgb_sx_*), so its verdict no longer
// waits for a whole block's execution after the channel 3 block comes.
//
//   vt_sx_begin  part 0 (the env): the parent P is sealed here (vt_settle)
//                and verified; the validator stands at P (ovl_open, its
//                parent record), the store arms its child (node/vt_sx_d3.tl
//                vsk_fork: disk3's D3cKid, kind 2) and forks it; the child
//                makes the block of the env with no transactions (pr_block
//                as the leader made it, its context from the env), decodes
//                it, reserves the list's pool slots and runs imp_execute
//                with imp_sx_on (node/import.tl imp_sx_grow).
//   vt_sx_txs    each part's transactions: their items, their senders when
//                the mempool knows them (classified, or the sender cache),
//                published in the shared ring (node/import.tl IMP_SX_*).
//   vt_sx_end    the final part: its digest and count, the stream ended.
//                The child finishes the block: gas, receipts root and bloom
//                (imp_execute1), the transactions root (imp_list_root of
//                the items), its env (imp_block_env), the write set
//                (ovl_dump) and the receipts (vt_rx_put), then exits.
//   (a stream aborted: the child dropped where it matters next, vsx_stale)
//   vt_sx_hit    node_block's channel 3 block, a hit whose items, env and
//                digest equal the stream's (vgb_bp_same): it may be adopted.
//   vt_sx_want / vt_sx_apply  vt_apply, after the header checks of the
//                block on P: the child's result is taken (waited for at
//                most VSX_WAIT_MS) and adopted only when the block's env,
//                gas, receipts root, bloom and transactions root (imp_body
//                with the child's) equal the child's and the write set
//                loaded on P (ovl_load) roots to the header's state root;
//                then the block is verified as vt_apply's execution would
//                leave it (its receipts kept, the parent record advanced).
//                Anything else (a child that failed or exited, a mismatch,
//                a stream that missed) drops the child and vt_apply
//                executes the block as before: the streamed path never
//                gives a verdict of invalid, so every invalid block's
//                verdict is the execution's.
//   TL_SX=2      check mode: an adopted block is undone and executed as
//                before, and vt_sx_check compares (the verdict, the
//                receipts) with the child's; "sx check ok/bad" counts.
// vt_sx_busy: 1 while a streamed verify's child holds the store's forked
// child (the speculative build waits: node/val_glue.tl vg_spec_run).
// Every other build links node/pr_bp_none.tl's stubs.

const VSX_WAIT_MS = 400;           // the longest wait for the child at the adoption
const VSX_RS = 64;                 // the ring's result words (IMP_SX_RES / 8):
// 0 the child's state (0 running, 1 done, 2 failed), 1 its import code,
// 2 gas used, 3 write set bytes, 4 the base (ns), 5 exec start (us,
// imp_now_us), 6 exec end, 7 dump end, 8 naps, 9 hinted, 10 recovered;
// then at bytes 128 the receipts root, 160 the transactions root, 192 the
// bloom (256), 448 the env (BE_SIZE); the digest at bytes 32 of the header.
const VSX_OW = 64;                 // the write set at IMP_SX_OUT + VSX_OW; the receipts after it
var vsx_on: u64;                   // TL_SX: 0 off, 1 adopt, 2 check
var vsx_cfg_done: u64;
var vsx_live: u64;                 // 1: a child forked for the stream of vsx_view
var vsx_pid: u64;
var vsx_view: u64;
var vsx_epoch: u64;
var vsx_ended: u64;                // 1: its final part came
var vsx_hit: u64;                  // 1: its channel 3 block matched
var vsx_k: u64;                    // transactions published
var vsx_o: u64;                    // their items' bytes (from IMP_SX_TXB)
var vsx_hf1: u64;                  // the block's fork + 1 (the hints')
var vsx_gen: u64;
var vsx_t0: u64;                   // part 0 (us)
var vsx_tf: u64;                   // the final part (us)
var vsx_fork_us: u64;              // the last fork's cost on this thread (us)
var vsx_par: [u8; 32];
var vsx_dig: [u8; 32];
var vsx_fee: [u8; 32];             // the child: the env's fee recipient
var vsx_x: [u8; 65536];            // and extra data
var vsx_envb: [u8; 136];           // part 0's env record, kept for the fork
var vsx_xn: u64;
var vsx_h: [u8; 32];
var vsx_hdr: [u8; 16];
var vsx_wst: [u8; 16];
var vsx_ts: [u8; 16];
var vsx_chk_s: u64;                // TL_SX=2: the slot whose adoption was undone, + 1
var vsx_chk_d: [u8; 32];
// counters (the stat line's "sx")
var vsx_n_fork: u64;
var vsx_n_ref: u64;                // streams not verified this way (no parent, refused)
var vsx_n_abort: u64;
var vsx_n_adopt: u64;
var vsx_n_fail: u64;               // children that failed or exited
var vsx_n_mism: u64;               // results not adopted (a mismatch, a load or root that failed)
var vsx_n_late: u64;               // waited past VSX_WAIT_MS
var vsx_n_wait: u64;               // adoptions that waited for the child
var vsx_n_specw: u64;              // speculative builds that waited for a child
var vsx_n_speca: u64;              // speculative builds on a block adopted from its stream
var vsx_ad: [u8; 32];              // the last block adopted
var vsx_have_ad: u64;
var vsx_n_hint: u64;
var vsx_n_nohint: u64;
var vsx_n_vsw: u64;                // senders posted to the sender workers
var vsx_post: u64;                 // 1: this part posted some (vs_wake)
var vsx_ptip: u64;                 // 1: the live child's parent was the finalized tip
var vsx_mwhy: u64;                 // the last result not adopted: the first check that failed (vt_sx_apply)
const VSX_JOB_US = 50000;          // the child waits at most this long for a sender job
var vsx_n_chk_ok: u64;
var vsx_n_chk_bad: u64;
var vsx_us_apply: u64;             // the last adoption's time (us)
var vsx_us_wait: u64;              // and its wait for the child
var vsx_us_end: u64;               // its child: from the final part to its result (us)
var vsx_us_exec: u64;
// diagnostics (wip): the adoption's ovl_load and root, its fills and store
// reads, and the child's words at result bytes 1024 (vsx_dg)
var vsx_us_load: u64;
var vsx_us_root: u64;
var vsx_d_af: u64;
var vsx_d_sf: u64;
var vsx_d_st: u64;
var vsx_d_pf: u64;
var vsx_m_dg: [u8; 8] = " sxd=";
var vsx_vx: u64;                   // 1: the vx line's block was adopted, 2 checked (vt_sx_vx)
var vsx_snap: [u64; 48];           // diagnostics (wip): the child's words at result bytes 1024 (16) and 1152 (32)
var vsx_m_c: [u8; 8] = " sxc=";
var vsx_m_vx: [u8; 8] = " sx=";              // its child's execution (us)
var vsx_m: [u8; 128] = " sx fork/ref/abort/adopt/fail/mism/late/wait/hint/vsw/nohint/chk_ok/chk_bad/why/specw/speca ";
var vsx_k_env: [u8; 8] = "TL_SX=";
var vsx_fresh: u64;                // wip knob (TL_SXF, default 1): the child drops its parent's exec tables (exec/state.tl sx_fresh)
var vsx_k_fr: [u8; 8] = "TL_SXF=";
var vsx_k_dec: [u8; 8] = "TL_SXD=";
var vsx_rq: u64;                   // wip knob (TL_SXRQ, default 0: slower on tests/node/tlnet/sx.sh, 1.0 + 2.8 against 1.2 + 1.0 us/tx in the loop and the root): the child stages its receipts (node/import.tl imp_sx_rq)
var vsx_k_rq: [u8; 8] = "TL_SXRQ=";
var vsx_ptx: u64;                  // wip knob (TL_SXTR, default 1): the validator roots the transactions list, the child does not (ring word 4)
var vsx_k_tr: [u8; 8] = "TL_SXTR=";
var vsx_txp: u64;                  // this stream's list root: 0 the child's, 1 the validator's to make, 2 made (vsx_txr)
var vsx_txr: [u8; 32];
var vsx_us_ltr: u64;               // its time (us)
var vsx_scan: u64;                 // wip knob (TL_SXSCAN, default 1): the child's store view keeps no union of the v2 layers (store/v2_delta.tl v2l_rd_scan, as the split mempool process's): its claim took the union's rebuild, 0.2 to 400 ms growing with the layers since the last merge
var vsx_k_sc: [u8; 12] = "TL_SXSCAN=";
var vsx_sp: [u64; 16];             // diagnostics (wip): the child's words at result bytes 1408 (the vx line's sxp=)
var vsx_m_p: [u8; 8] = " sxp=";

@total fn vsx_cfg() -> u64 {
    if vsx_cfg_done == 0 {
        vsx_cfg_done = 1;
        vsx_on = imp_env(bufaddr(vsx_k_env), 6, 0);
        vsx_fresh = imp_env(bufaddr(vsx_k_fr), 7, 1);
        imp_sx_dec = imp_env(bufaddr(vsx_k_dec), 7, 1);
        vsx_rq = imp_env(bufaddr(vsx_k_rq), 8, 0);
        vsx_ptx = imp_env(bufaddr(vsx_k_tr), 8, 1);
        vsx_scan = imp_env(bufaddr(vsx_k_sc), 10, 1);
        if vsx_on > 2 {
            vsx_on = 0;
        }
    }
    return vsx_on;
}

// The ring's word i (its header and results). Budgets: today's static
// bounds, ratchets down (the mem_* call's).
@insns(28) @pre(i < 512) fn vsx_w(i: u64) -> u64 { return mem_ld64(imp_sx_m(), 23396864, i); }
@insns(31) @pre(i < 512) fn vsx_set(i: u64, v: u64) -> u64 { return mem_st64(imp_sx_m(), 23396864, i, v); }
@insns(31) @pre(i < VSX_RS) fn vsx_r(i: u64) -> u64 { return vsx_w(VSX_RS + i); }
@insns(34) @pre(i < VSX_RS) fn vsx_rset(i: u64, v: u64) -> u64 { return vsx_set(VSX_RS + i, v); }
@insns(29) @span(return, 32) fn vsx_rdig() -> u64 { return mem_sl(imp_sx_m(), IMP_SX_SZ, 32, 32); }
@insns(37) @span(return, n) fn vsx_res(o: u64, n: u64) -> u64 { return mem_sl(imp_sx_m(), IMP_SX_SZ, IMP_SX_RES + o, n); }
@insns(29) @span(return, IMP_SX_OUTCAP) fn vsx_out() -> u64 { return mem_sl(imp_sx_m(), IMP_SX_SZ, IMP_SX_OUT, IMP_SX_OUTCAP); }

// 1 while a child holds the store's forked child (a read: node/pr_bp_none.tl
// stubs it 0 for every other build, so a build's take can check it).
@total fn vt_sx_busy() -> u64 {
    return vsx_live;
}

// node/val_glue.tl vg_spec_run, before the speculative build on par: 1
// while a streamed verify's child holds the store's child (the build waits:
// asked again at the voter's next step), else 0. Counts the waits and the
// builds on a parent this validator adopted from its stream (the handoff).
@span(par, 32) fn vt_sx_spec(par: u64) -> u64 {
    vsx_stale();
    if vt_sx_busy() == 1 {
        vsx_n_specw = wadd(vsx_n_specw, 1);
        return 1;
    }
    if vsx_have_ad == 1 && mem_eq(bufaddr(vsx_ad), par, 32) == 1 {
        vsx_n_speca = wadd(vsx_n_speca, 1);
    }
    return 0;
}

// The transactions root of the stream's vsx_k items in the ring (each a
// block list item: a typed transaction's RLP string, a legacy one's list;
// the trie's value is its EIP-2718 bytes, the item less a string's
// header), into out32: IF_OK, else an error (an index the ring does not
// hold). The validator's, while it waits for the child (vt_sx_want).
@grant(decode) @span(out32, 32) fn vsx_list_root(out32: u64) -> u64 {
    let s = trie_begin();
    if s != IF_OK {
        return s;
    }
    let q = imp_sx_m();
    let n = vsx_k;
    let k = 0;
    while k < n && k < IMP_SX_MAXTX fuel IMP_SX_MAXTX {
        let at = mem_ld64(q, 23396864, IMP_SX_IDX / 8 + 2 * k);
        let mi = mem_ld64(q, 23396864, IMP_SX_IDX / 8 + 2 * k + 1);
        if at < IMP_SX_TXB || mi == 0 || mi > IMP_SX_TXCAP {
            return U_CAP;
        }
        if at - IMP_SX_TXB > IMP_SX_TXCAP - mi {
            return U_CAP;
        }
        let it = mem_sl(q, IMP_SX_SZ, at, mi);
        let b0 = mem_ld8(it, mi, 0);
        let hn = 0;
        if b0 < 0xc0 {
            hn = 1;
            if b0 >= 0xb8 {
                hn = 1 + (b0 - 0xb7);
            }
        }
        if hn >= mi {
            return U_CAP;
        }
        let vn = mi - hn;
        let v = mem_sl(it, mi, hn, vn);
        enc_init();
        enc_u64(k);
        let kl = wp;
        s = trie_put(enc_at(0, kl), kl, v, vn);
        if s != IF_OK {
            return s;
        }
        k = k + 1;
    }
    return trie_root(out32);
}

// The live child gone: killed when still running, reaped, its slot given back.
// Budget: today's static bound, ratchets down (the kill, the reap and the store slot released).
@insns(678)
fn vsx_drop() -> u64 {
    if vsx_live == 0 {
        return 0;
    }
    vsx_set(0, 3);
    let p = vsx_pid;
    if p != 0 {
        syscall6(62, p, 9, 0, 0, 0, 0);
        syscall6(61, p, bufaddr(vsx_wst), 0, 0, 0, 0);
    }
    vsk_done();
    vsx_pid = 0;
    vsx_live = 0;
    vsx_hit = 0;
    vsx_ended = 0;
    return 0;
}

// The child reaped after it wrote its result (it exits right after).
// Budget: today's static bound, ratchets down (the reap and the store slot released).
@insns(632)
fn vsx_reap() -> u64 {
    let p = vsx_pid;
    if p != 0 {
        syscall6(61, p, bufaddr(vsx_wst), 0, 0, 0, 0);
    }
    vsk_done();
    vsx_pid = 0;
    vsx_live = 0;
    vsx_hit = 0;
    vsx_ended = 0;
    return 0;
}

// The validator at P (p32: the finalized tip, or a verified block whose
// overlay is kept): P's overlay open with no block, P the parent record
// (imp_p_*), the hashes of the blocks below it in the BLOCKHASH ring (as
// vt_at leaves them for a block on P). 1 there, else 0.
@grant(decode) @span(p32, 32) fn vt_sx_at(p32: u64) -> u64 {
    vsx_ptip = 0;
    if vt_have_tip == 1 && mem_eq(p32, bufaddr(vt_tip), 32) == 1 {
        vsx_ptip = 1;
        state_abort();
        if ovl_open(bufaddr(vt_tip)) != IF_OK || vt_parent_at(0) != 0 {
            return 0;
        }
        return 1;
    }
    let s = vt_find(p32);
    if s >= VT_N || vt_st[s] != VT_VALID || ovl_has(p32) == 0 {
        return 0;
    }
    let n = vt_path(s);
    if n == 0 || n > VT_DEPTH {
        return 0;
    }
    state_abort();
    if ovl_open(p32) != IF_OK || vt_parent_at(n) != 0 {
        return 0;
    }
    return 1;
}

// Part 0 of the stream of view v (epoch e): env (envn bytes: BP_ENV and
// the extra data). 1 when a child verifies it.
@span(env, envn) fn vt_sx_begin(e: u64, v: u64, env: u64, envn: u64) -> u64 {
    if vsx_cfg() == 0 {
        return 0;
    }
    vsx_drop();
    if envn < 132 || envn > 132 + 65536 {
        vsx_n_ref = wadd(vsx_n_ref, 1);
        return 0;
    }
    let xn = load64(mem_sl(env, envn, 124, 8));
    if xn != envn - 132 {
        vsx_n_ref = wadd(vsx_n_ref, 1);
        return 0;
    }
    mem_copy(bufaddr(vsx_envb), mem_sl(env, envn, 0, 132), 132);
    vsx_xn = xn;
    if xn > 0 {
        mem_copy(mem_sl(bufaddr(vsx_x), 65536, 0, xn), mem_sl(env, envn, 132, xn), xn);
    }
    mem_copy(bufaddr(vsx_par), mem_sl(env, envn, 40, 32), 32);
    vsx_t0 = imp_now_us();
    // P sealed (its deferred seal, vt_ds) and verified: the validator at P
    vt_settle(VT_DS_SX);
    if vt_sx_at(bufaddr(vsx_par)) == 0 {
        vt_rewind_rec();
        vsx_n_ref = wadd(vsx_n_ref, 1);
        return 0;
    }
    let ts = load64(bufaddr(vsx_envb) + 16);
    let hf = imp_hf_at(ts / 1000);
    if load64(bufaddr(vsx_envb) + 8) != wadd(imp_p_number, 1) || load64(bufaddr(vsx_envb) + 24) != imp_p_gas_limit || load64(bufaddr(vsx_envb) + 32) != imp_next_base_fee(ts / 1000) || hf < HF_T4 {
        vt_rewind_rec();
        vsx_n_ref = wadd(vsx_n_ref, 1);
        return 0;
    }
    vsx_hf1 = hf + 1;
    imp_sx_ring();
    vsx_gen = wadd(vsx_gen, 1);
    vsx_set(1, 0);
    vsx_set(2, 0);
    vsx_set(3, vsx_gen);
    vsx_set(4, 0);
    vsx_txp = 0;
    vsx_rset(0, 0);
    vsx_set(0, 1);
    vsx_k = 0;
    vsx_o = 0;
    vsx_view = v;
    vsx_epoch = e;
    vsx_hit = 0;
    vsx_ended = 0;
    let t0 = imp_now_us();
    let pid = vsk_fork(bufaddr(vsx_par));
    vsx_fork_us = wsub(imp_now_us(), t0);
    vt_rewind_rec();
    if pid == 0 {
        vsx_n_ref = wadd(vsx_n_ref, 1);
        return 0;
    }
    vsx_pid = pid;
    vsx_live = 1;
    vsx_n_fork = wadd(vsx_n_fork, 1);
    return 1;
}

// The next k transactions of the stream (n bytes of records: u64 LE length,
// EIP-2718 bytes): their items and hints into the ring, then published.
// 1 go on; 0 the child gave up (it is dropped).
@span(recs, n) fn vt_sx_txs(recs: u64, n: u64, k: u64) -> u64 {
    if vsx_stale() == 0 {
        return 1;
    }
    if vsx_r(0) == 2 {
        vsx_n_fail = wadd(vsx_n_fail, 1);
        vsx_drop();
        return 1;
    }
    let q = imp_sx_m();
    let hints = 0;
    if mp_on == 1 && mp_live != 0 && pr_ready == 1 {
        hints = 1;
    }
    let o = 0;
    let i = 0;
    while i < k && o < n fuel IMP_SX_MAXTX {
        let j = vsx_k;
        if j >= IMP_SX_MAXTX {
            vsx_drop();
            return 1;
        }
        let left = n - o;
        if left < 8 {
            vsx_drop();
            return 1;
        }
        let m = load64(mem_sl(recs, n, o, 8));
        let lim = left - 8;
        if m == 0 {
            vsx_drop();
            return 1;
        }
        if m > lim {
            vsx_drop();
            return 1;
        }
        let raw = mem_sl(recs, n, o + 8, m);
        // the item: a typed transaction's RLP string, a legacy one's list
        let hn = 0;
        if mem_ld8(raw, m, 0) < 0xc0 {
            hn = 1;
            if m >= 56 {
                hn = 1 + be_len(m);
            }
        }
        let at = vsx_o;
        if hn > 9 {
            vsx_drop();
            return 1;
        }
        if at > IMP_SX_TXCAP || wadd(m, hn) > IMP_SX_TXCAP - at {
            vsx_drop();
            return 1;
        }
        let hb = bufaddr(vsx_hdr);
        if hn == 1 {
            store8(hb, 0x80 | (m & 63));
        } else if hn > 1 {
            store8(hb, 0xb6 + hn);
            let b = 1;
            while b < hn && b < 9 fuel 9 {
                store8(hb + b, (m >> (wmul(8, wsub(wsub(hn, 1), b)) & 63)) & 255);
                b = b + 1;
            }
        }
        let mi = m + hn;
        let it = mem_sl(q, IMP_SX_SZ, IMP_SX_TXB + at, mi);
        if hn > 0 {
            mem_copy(mem_sl(it, mi, 0, hn), mem_sl(hb, 16, 0, hn), hn);
        }
        mem_copy(mem_sl(it, mi, hn, m), raw, m);
        mem_st64(q, 23396864, IMP_SX_IDX / 8 + 2 * j, IMP_SX_TXB + at);
        mem_st64(q, 23396864, IMP_SX_IDX / 8 + 2 * j + 1, mi);
        // its sender when this validator knows it
        let hp = mem_sl(q, IMP_SX_SZ, IMP_SX_HNT + 64 * j, 64);
        store8(hp, 1);
        if hints == 1 {
            keccak256(raw, m, bufaddr(vsx_h));
            let s = mp_find(bufaddr(vsx_h));
            if s < MP_N && mp_st[s] == MP_OK && pr_hf[s] == vsx_hf1 && pr_hs[s] == 1 {
                mem_copy(mem_sl(hp, 64, 1, 20), pr_from_at(s), 20);
                store8(hp, 0);
            } else {
                let c = sc_get(bufaddr(vsx_h));
                if c != 0 {
                    mem_copy(mem_sl(hp, 64, 1, 20), vtx_sc_from(c), 20);
                    store8(hp, 0);
                } else if vt_vs_own() == 1 {
                    // the sender workers recover it while the part waits
                    let p1 = vs_post(bufaddr(vsx_h), raw, m);
                    if p1 != 0 {
                        mem_st64(hp, 8, 3, p1);
                        mem_copy(mem_sl(hp, 64, 32, 32), bufaddr(vsx_h), 32);
                        store8(hp, 2);
                        vsx_post = 1;
                    }
                }
            }
        }
        let hk = load8(hp);
        if hk == 0 {
            vsx_n_hint = wadd(vsx_n_hint, 1);
        } else if hk == 2 {
            vsx_n_vsw = wadd(vsx_n_vsw, 1);
        } else {
            vsx_n_nohint = wadd(vsx_n_nohint, 1);
        }
        vsx_o = wadd(at, mi);
        vsx_k = j + 1;
        o = o + 8 + m;
        i = i + 1;
    }
    if vsx_post == 1 {
        vsx_post = 0;
        vs_wake();
    }
    vsx_set(1, vsx_k);
    return 1;
}

// The child: the sender of a streamed transaction its validator posted to
// the sender workers (its hint entry h: the job's position + 1 at 24, the
// hash at 32) into out20 when the job still holds it and recovered it: 1;
// else 0 (the child recovers it). Waits for the job at most VSX_JOB_US.
@span(h, 64, out20, 32) fn vt_sx_jtake(h: u64, out20: u64) -> u64 {
    let p1 = mem_ld64(h, 8, 3);
    if p1 == 0 || vs_ring == 0 {
        return 0;
    }
    let j = vs_job(p1 - 1);
    if load64(j) != p1 || mem_eq(mem_sl(j, VS_JOB, 64, 32), mem_sl(h, 64, 32, 32), 32) == 0 {
        return 0;
    }
    if load64(j + 8) != p1 {
        let t0 = imp_now_us();
        let dl = wadd(t0, VSX_JOB_US);
        let t = t0;
        while load64(j + 8) != p1 && t < dl fuel 18446744073709551615 {
            t = imp_now_us();
        }
        if load64(j + 8) != p1 {
            return 0;
        }
    }
    if load64(j + 24) != IF_OK || load64(j) != p1 {
        return 0;
    }
    mem_copy(mem_sl(out20, 32, 0, 20), mem_sl(j, VS_JOB, 32, 20), 20);
    return 1;
}

// The final part: digest d, count total.
// Budget: today's static bound, ratchets down (the ring's words and vsx_drop).
@insns(2195)
@span(d, 32) fn vt_sx_end(d: u64, total: u64) -> u64 {
    if vsx_live == 0 {
        return 0;
    }
    vsx_tf = imp_now_us();
    if total != vsx_k {
        vsx_drop();
        return 0;
    }
    mem_copy(bufaddr(vsx_dig), d, 32);
    mem_copy(vsx_rdig(), d, 32);
    // the list's root is the validator's (vt_sx_want, while it waits for
    // the child): published before the end, which the child reads first
    vsx_txp = 0;
    if vsx_ptx == 1 {
        vsx_set(4, 1);
        vsx_txp = 1;
    }
    vsx_set(2, total);
    vsx_set(0, 2);
    vsx_ended = 1;
    return 1;
}

// The live child's stream is gone (net/bparts.tl's stream state: aborted,
// timed out, or a newer view's block came before its own) and its block
// did not come: the child dropped. The aborts themselves (vgb_sx_abort,
// under vg_bp_idle's instruction budget) only reset the stream; this runs
// where the child matters (a new stream, a part, a verify, the spec build).
// Budget: today's static bound, ratchets down (a stream state compare and vsx_drop).
@insns(709)
fn vsx_stale() -> u64 {
    if vsx_live == 1 && vsx_hit == 0 && (bps_st == 0 || bps_view != vsx_view || bps_epoch != vsx_epoch) {
        vsx_n_abort = wadd(vsx_n_abort, 1);
        vsx_drop();
    }
    return vsx_live;
}

// node_block: the channel 3 block of digest d matched the stream (same 1)
// or did not.
// Budget: today's static bound, ratchets down (two digest compares and vsx_drop).
@insns(1873)
@span(d, 32) fn vt_sx_hit(d: u64, same: u64) -> u64 {
    if vsx_live == 0 {
        return 0;
    }
    if same == 1 && vsx_ended == 1 && mem_eq(bufaddr(vsx_dig), d, 32) == 1 {
        vsx_hit = 1;
        return 1;
    }
    vsx_n_abort = wadd(vsx_n_abort, 1);
    vsx_drop();
    return 0;
}

// 1 when the block of digest d32 is the live stream's hit: its parts'
// senders went to the workers already (node/voter.tl vt_vs_block skips it).
// Budget: today's static bound, ratchets down (a digest compare).
@insns(1182)
@span(d32, 32) fn vt_sx_mine(d32: u64) -> u64 {
    if vsx_live == 1 && vsx_hit == 1 && mem_eq(bufaddr(vsx_dig), d32, 32) == 1 {
        return 1;
    }
    return 0;
}

// 1 when the child's result for slot s (its block on its parent, decoded
// by vt_apply) is there to adopt: waited for at most VSX_WAIT_MS.
@pre(s < VT_N) fn vt_sx_want(s: u64) -> u64 {
    if vsx_stale() == 0 || vsx_hit == 0 || mem_eq(vt_dg(s), bufaddr(vsx_dig), 32) == 0 || mem_eq(bufaddr(vt_par) + s * 32, bufaddr(vsx_par), 32) == 0 {
        return 0;
    }
    vsx_us_ltr = 0;
    if vsx_txp == 1 {
        let tl0 = imp_now_us();
        if vsx_list_root(bufaddr(vsx_txr)) != IF_OK {
            vsx_n_fail = wadd(vsx_n_fail, 1);
            vsx_drop();
            return 0;
        }
        vsx_txp = 2;
        vsx_us_ltr = wsub(imp_now_us(), tl0);
    }
    let t0 = imp_now_us();
    let dl = wadd(t0, VSX_WAIT_MS * 1000);
    vsx_us_wait = 0;
    let w = 0;
    while vsx_r(0) == 0 && w < 100000000 fuel 100000000 {
        if imp_now_us() >= dl {
            vsx_n_late = wadd(vsx_n_late, 1);
            vsx_drop();
            return 0;
        }
        // gone without its result (a store exit: 81, 82, 84)
        if syscall6(61, vsx_pid, bufaddr(vsx_wst), 1, 0, 0, 0) == vsx_pid {
            vsx_pid = 0;
            vsx_n_fail = wadd(vsx_n_fail, 1);
            vsx_drop();
            return 0;
        }
        store64(bufaddr(vsx_ts), 0);
        store64(bufaddr(vsx_ts) + 8, 50000);
        syscall6(35, bufaddr(vsx_ts), 0, 0, 0, 0, 0);
        w = w + 1;
    }
    vsx_us_wait = wsub(imp_now_us(), t0);
    if w > 0 {
        vsx_n_wait = wadd(vsx_n_wait, 1);
    }
    if vsx_r(0) != 1 {
        vsx_n_fail = wadd(vsx_n_fail, 1);
        vsx_drop();
        return 0;
    }
    return 1;
}

// Adopts the child's result for slot s, its header hdr decoded (vt_apply,
// the validator at the block's parent with no block open): 0 adopted (the
// block open with the write set, rooted, its receipts kept); 1 not (the
// state back at the parent, the child dropped): vt_apply executes it.
@pre(s < VT_N) fn vt_sx_apply(s: u64, hdr: u64) -> u64 {
    let t0 = imp_now_us();
    let si = 0;
    while si < 48 fuel 48 {
        vsx_snap[si] = mem_ld64(vsx_res(1024, 384), 48, si);
        si = si + 1;
    }
    si = 0;
    while si < 16 fuel 16 {
        vsx_sp[si] = mem_ld64(vsx_res(1408, 128), 16, si);
        si = si + 1;
    }
    vsx_us_end = wsub(vsx_r(7), vsx_tf);
    vsx_us_exec = wsub(vsx_r(6), vsx_r(5));
    let inner = imp_inner(hdr);
    let env = imp_block_env(hdr);
    let ok = 1;
    let why = 0;
    if mem_eq(env, vsx_res(448, BE_SIZE), BE_SIZE) == 0 {
        why = 1;
    } else if imp_u(hdr, I_GAS_USED) != vsx_r(2) {
        why = 2;
    } else if mem_eq(pool_span(fld(inner, I_RECEIPTS_ROOT), 32), vsx_res(128, 32), 32) == 0 {
        why = 3;
    } else if mem_eq(pool_span(fld(inner, I_BLOOM), 256), vsx_res(192, 256), 256) == 0 {
        why = 4;
    }
    if why == 0 && vsx_txp == 1 {
        why = 5;
    }
    if why == 0 {
        if vsx_txp == 2 {
            mem_copy(bufaddr(imp_sx_txroot), bufaddr(vsx_txr), 32);
        } else {
            mem_copy(bufaddr(imp_sx_txroot), vsx_res(160, 32), 32);
        }
        imp_sx_txon = 1;
        let be = imp_body(0);
        imp_sx_txon = 0;
        if be != 0 || imp_tx_root_checked != 1 {
            why = 5;
        }
    }
    let wn = vsx_r(3);
    if why == 0 && (wn > IMP_SX_OUTCAP - VSX_OW || vsk_ws_ok() == 0) {
        why = 6;
    }
    if why != 0 {
        ok = 0;
    }
    let opened = 0;
    if ok == 1 {
        let proot = imp_p_state_root;
        if imp_root_deferred == 1 || imp_b_defer == 1 {
            proot = 0;
        }
        let num = imp_u(hdr, I_NUMBER);
        if imp_st_begin(num, proot) != IF_OK {
            ok = 0;
            why = 7;
        } else {
            opened = 1;
            let a0 = vsk_diag(0);
            let s0 = vsk_diag(1);
            let st0 = vsk_diag(2);
            let p0 = vsk_diag(3);
            let tl0 = imp_now_us();
            let lr = ovl_load(mem_sl(vsx_out(), IMP_SX_OUTCAP, VSX_OW, wn), wn);
            let tl1 = imp_now_us();
            vsx_us_load = wsub(tl1, tl0);
            vsx_d_af = wsub(vsk_diag(0), a0);
            vsx_d_sf = wsub(vsk_diag(1), s0);
            vsx_d_st = wsub(vsk_diag(2), st0);
            vsx_d_pf = wsub(vsk_diag(3), p0);
            let rr = IF_OK;
            if lr == IF_OK {
                rr = imp_st_root(imp_root_m());
                vsx_us_root = wsub(imp_now_us(), tl1);
            }
            if lr != IF_OK {
                ok = 0;
                why = 8;
            } else if rr != IF_OK {
                ok = 0;
                why = 9;
            } else if mem_eq(imp_root_m(), pool_span(fld(inner, I_STATE_ROOT), 32), 32) == 0 {
                ok = 0;
                why = 10;
            }
        }
    }
    if ok == 1 && vsx_on == 2 {
        // check mode: the block executes as before, then vt_sx_check
        mem_copy(bufaddr(vsx_chk_d), vt_dg(s), 32);
        vsx_chk_s = s + 1;
        vsx_vx = 2;
        ok = 0;
    } else if ok == 0 {
        vsx_n_mism = wadd(vsx_n_mism, 1);
        vsx_mwhy = why;
        put('S'); put('X'); put(' '); put('M'); put(' ');
        put_num(vt_num[s]); put(' '); put_num(why); put(' '); put_num(vsx_ptip); put(' '); put_num(wn); put(' '); put_num(vsx_r(4)); put(10); flush();
    }
    if ok == 0 {
        if opened == 1 {
            state_abort();
        }
        if vsx_on != 2 || vsx_chk_s == 0 {
            vsx_drop();
        }
        vsx_us_apply = wsub(imp_now_us(), t0);
        return 1;
    }
    let num2 = imp_u(hdr, I_NUMBER);
    if num2 > 0 {
        if_bh_put(num2 - 1, env + BE_PARENT_HASH);
    }
    imp_root_deferred = 0;
    vt_rx_take(vt_dg(s), vsx_out(), IMP_SX_OUTCAP, 0);
    imp_exec_reached = 3;
    vsx_us_end = wsub(vsx_r(7), vsx_tf);
    vsx_us_exec = wsub(vsx_r(6), vsx_r(5));
    mem_copy(bufaddr(vsx_ad), vt_dg(s), 32);
    vsx_have_ad = 1;
    vsx_reap();
    vsx_vx = 1;
    vsx_n_adopt = wadd(vsx_n_adopt, 1);
    vsx_us_apply = wsub(imp_now_us(), t0);
    return 0;
}

// TL_SX=2: slot c's execution gave code e (vt_at): compared with the
// child's result its adoption undid (a verdict of valid and the receipts
// that execution kept).
fn vt_sx_check(c: u64, e: u64) -> u64 {
    if vsx_chk_s == 0 || c >= VT_N || vsx_chk_s != c + 1 {
        return 0;
    }
    vsx_chk_s = 0;
    let ok = 0;
    if e == 0 && mem_eq(vt_dg(c), bufaddr(vsx_chk_d), 32) == 1 && vsx_rx_same() == 1 {
        ok = 1;
    }
    if ok == 1 {
        vsx_n_chk_ok = wadd(vsx_n_chk_ok, 1);
        mem_copy(bufaddr(vsx_ad), vt_dg(c), 32);
        vsx_have_ad = 1;
    } else {
        vsx_n_chk_bad = wadd(vsx_n_chk_bad, 1);
        put('S'); put('X'); put(' '); put('B'); put('A'); put('D'); put(' ');
        put_num(vt_num[c]); put(' '); put_num(e); put(10); flush();
    }
    vsx_drop();
    return 0;
}

// 1 when the receipts the child wrote (vt_rx_put's) equal the ones the
// execution just kept (imp_senders, imp_kept, imp_kept_logs), or neither kept any.
fn vsx_rx_same() -> u64 {
    let q = vsx_out();
    let ro = load64(q);
    if imp_keep == 0 {
        return 1;
    }
    if ro < 8 || ro > IMP_SX_OUTCAP - 24 {
        return 0;
    }
    let r = mem_sl(q, IMP_SX_OUTCAP, ro, 24);
    let kn = load64(r);
    let ku = load64(r + 8);
    if kn != imp_kept_n || ku != imp_kept_used {
        return 0;
    }
    if kn > IMP_MAX_TX {
        return 0;
    }
    if ku > IMP_KEPT_CAP {
        return 0;
    }
    let m = IMP_SX_OUTCAP - ro - 24;
    let bn = kn * 64 + ku;
    if bn > m {
        return 0;
    }
    let b = mem_sl(q, IMP_SX_OUTCAP, ro + 24, bn);
    let s1 = kn * 32;
    if s1 > IMP_KEPT_REC {
        return 0;
    }
    if mem_eq(mem_sl(b, bn, 0, s1), mem_sl(imp_senders_m(), IMP_KEPT_REC, 0, s1), s1) == 0 {
        return 0;
    }
    if mem_eq(mem_sl(b, bn, s1, s1), mem_sl(imp_kept_m(), IMP_KEPT_REC, 0, s1), s1) == 0 {
        return 0;
    }
    if mem_eq(mem_sl(b, bn, s1 + s1, ku), mem_sl(imp_kept_logs_m(), IMP_KEPT_CAP, 0, ku), ku) == 0 {
        return 0;
    }
    return 1;
}

// ---- the child --------------------------------------------------------------

// Diagnostics (wip): word i (< 16) of the child's at result bytes 1024.
@pre(i < 16) fn vsx_dgset(i: u64, v: u64) -> u64 {
    return mem_st64(vsx_res(1024, 128), 16, i, v);
}

@pre(i < 16) fn vsx_dg(i: u64) -> u64 {
    return vsx_snap[i];
}

// Diagnostics (wip): word i (< 16) of the child's at result bytes 1408: 0
// its start, 1 its claim's end (us), 2 its CPU then, 3..7 its base
// (vsk_pdiag), 8 transactions published at its execution's start, 9 its
// receipts staged, 10 the list root left to the validator.
@insns(47) @pre(i < 16) fn vsx_pset(i: u64, v: u64) -> u64 {
    return mem_st64(vsx_res(1408, 128), 16, i, v);
}


// The child's kept receipts (node/import.tl imp_kept, imp_kept_logs: its
// block's are written from their start) dropped from it (MADV_DONTNEED) and
// asked for huge pages, as exec/state.tl sx_fresh drops its exec tables: its
// writes fault fresh pages, 2 MiB at a time where the host gives them,
// instead of copying each page of its parent's last block's.
fn vsx_kept_fresh() -> u64 {
    if imp_kept != 0 {
        imp_sx_madv(imp_kept, IMP_KEPT_REC, 4);
        imp_sx_madv(imp_kept, IMP_KEPT_REC, 14);
    }
    if imp_kept_logs != 0 {
        imp_sx_madv(imp_kept_logs, IMP_KEPT_CAP, 4);
        imp_sx_madv(imp_kept_logs, IMP_KEPT_CAP, 14);
    }
    return 0;
}

// The forked child, its store claimed (node/vt_sx_d3.tl): the stream's
// block executed as it arrives, its result in the ring; exits.
@grant(decode) fn vsx_child() -> u64 {
    if imp_wm_box != 0 && imp_px_pool == 1 {
        imp_px_pub = 0;
    } else {
        imp_px_own();
    }
    ovl_mirror(0, 0, 0, 0, 0);
    rcw_ro = 1; pr_fx_kid = 1;
    rcw_own(); state_cow_own();
    imp_px_w = 0;
    imp_pa_on = 0;
    let env = bufaddr(vsx_envb);
    let ts = load64(env + 16);
    vt_ctx_epoch = vsx_epoch;
    vt_ctx_pview = load64(env);
    mem_copy(bufaddr(vt_ctx_leader), env + 72, 32);
    mem_copy(bufaddr(vsx_fee), env + 104, 20);
    vt_fee_recipient = bufaddr(vsx_fee);
    vt_extra_n = vsx_xn;
    vt_extra = bufaddr(vsx_x);
    pr_nsel = 0;
    let st = 2;
    // the header writer's resolution (pr_fee_own); the stream's own
    // beneficiary (part 0's) is the one executed, as before
    pr_fee_own(ts, 1);
    vt_fee_recipient = bufaddr(vsx_fee);
    let len = pr_block(ts, vsx_view, bufaddr(pr_zero), bufaddr(pr_eroot), bufaddr(pr_eroot), bufaddr(pr_zero), 0);
    let e = vt_decode(pr_buf, len);
    if e == 0 {
        let txs = fld(0, B_TXS);
        let t0 = pool_alloc(IMP_SX_MAXTX);
        if t0 >= POOL {
            e = U_CAP;
        } else {
            pool_list_at(txs, t0, 0);
            imp_build = 0;
            imp_hint_n = 0;
            imp_sx_rq = 0;
            if vsx_rq == 1 {
                imp_sx_rq = imp_rq_start();
            }
            vsx_pset(8, vsx_w(1));
            vsx_pset(9, imp_sx_rq);
            vsx_pset(10, 0);
            imp_sx_on = 1;
            vsx_rset(5, imp_now_us());
            let c0 = vsx_cpu_us();
            let f0 = vsx_minflt();
            let fb = 0;
            while fb < 4 fuel 4 {
                imp_sx_dg[22 + fb] = hd_ft_c[fb];
                fb = fb + 1;
            }
            imp_sx_dg[26] = hd_ftk_hit;
            sx_fresh = vsx_fresh;
            if vsx_fresh == 1 {
                vsx_kept_fresh();
            }
            e = imp_execute(0);
            imp_sx_on = 0;
            fb = 0;
            while fb < 4 fuel 4 {
                imp_sx_dg[22 + fb] = wsub(hd_ft_c[fb], imp_sx_dg[22 + fb]);
                fb = fb + 1;
            }
            imp_sx_dg[26] = wsub(hd_ftk_hit, imp_sx_dg[26]);
            vsx_rset(6, imp_now_us());
            vsx_dgset(0, wsub(vsx_cpu_us(), c0));
            vsx_dgset(1, wsub(vsx_minflt(), f0));
            if vsx_w(4) == 1 {
                vsx_pset(10, 1);
            } else if e == 0 && imp_list_root(txs, 1, vsx_res(160, 32)) != IF_OK {
                e = U_TRIE;
            }
            imp_sx_dg[19] = imp_now_us();
        }
    }
    vsx_rset(1, e);
    if e == 0 {
        let hdr = fld(0, 0);
        mem_copy(vsx_res(448, BE_SIZE), imp_block_env(hdr), BE_SIZE);
        mem_copy(vsx_res(128, 32), imp_b_rroot_m(), 32);
        mem_copy(vsx_res(192, 256), imp_bloom_m(), 256);
        vsx_rset(2, imp_b_gas);
        let q = vsx_out();
        store64(q, 0);
        let w = vsk_dump(mem_sl(q, IMP_SX_OUTCAP, VSX_OW, IMP_SX_OUTCAP - VSX_OW), IMP_SX_OUTCAP - VSX_OW);
        imp_sx_dg[20] = imp_now_us();
        if w <= IMP_SX_OUTCAP - VSX_OW - 8 {
            vsx_rset(3, w);
            let ro = VSX_OW + (w + 7) / 8 * 8;
            vt_rx_save(vsx_rdig(), imp_exec_reached);
            vt_rx_put(vsx_rdig(), q, IMP_SX_OUTCAP, ro, 0);
            st = 1;
        }
        imp_sx_dg[21] = imp_now_us();
    }
    vsx_dgset(2, vsk_diag(10));
    vsx_dgset(3, vsk_diag(11));
    vsx_dgset(4, vsk_diag(12));
    vsx_dgset(5, vsk_diag(15));
    vsx_dgset(6, vsk_diag(16));
    vsx_dgset(7, vsk_diag(17));
    vsx_dgset(8, vsk_diag(20));
    vsx_dgset(9, vsx_minflt());
    vsx_dgset(10, vsx_cpu_us());
    vsx_dgset(11, vsk_diag(4));
    vsx_dgset(12, vsk_diag(5));
    vsx_dgset(13, vsk_diag(6));
    let pi = 0;
    while pi < 8 fuel 8 {
        vsx_pset(pi, vsk_pdiag(pi));
        pi = pi + 1;
    }
    let di = 0;
    while di < 32 fuel 32 {
        mem_st64(vsx_res(1152, 256), 32, di, imp_sx_dg[di]);
        di = di + 1;
    }
    vsx_rset(7, imp_now_us());
    vsx_rset(8, imp_sx_naps);
    vsx_rset(0, st);
    syscall6(60, 0, 0, 0, 0, 0, 0);
    return 0;
}

// The vx line's " sx=adopted/apply_us/wait_us/end_us/exec_us/fork_us":
// adopted 1 when this block's child result was taken (vt_sx_apply's time,
// its wait for the child, the child's result after the final part and
// its execution, the last fork on this thread).
// Budget: today's static bound, ratchets down (put_num's digits).
@insns(161394133677358)
fn vt_sx_vx() -> u64 {
    if vsx_on == 0 {
        return 0;
    }
    vga_puts(bufaddr(vsx_m_vx), 4);
    put_num(vsx_vx);
    put('/');
    if vsx_vx != 0 {
        put_num(vsx_us_apply); put('/'); put_num(vsx_us_wait); put('/'); put_num(vsx_us_end); put('/'); put_num(vsx_us_exec);
    } else {
        put('0'); put('/'); put('0'); put('/'); put('0'); put('/'); put('0');
    }
    put('/');
    put_num(vsx_fork_us);
    if vsx_vx != 0 {
        // load_us/root_us/afill/sfill/store/pfill, then the child's: exec
        // cpu_us/minflt/reads/misses/repins/chit/waits/lagged/seen answers/
        // minflt/cpu_us (whole life)
        vga_puts(bufaddr(vsx_m_dg), 5);
        put_num(vsx_us_load); put('/'); put_num(vsx_us_root); put('/'); put_num(vsx_d_af); put('/');
        put_num(vsx_d_sf); put('/'); put_num(vsx_d_st); put('/'); put_num(vsx_d_pf);
        let i = 0;
        while i < 14 fuel 14 {
            put('/');
            put_num(vsx_dg(i));
            i = i + 1;
        }
        // the child's split (node/import.tl imp_sx_dg): times relative to
        // the execution's start (r5) where they are clock readings, and
        // the stream's end seen relative to the final part here
        vga_puts(bufaddr(vsx_m_c), 5);
        let x0 = vsx_snap[16 + 11];
        let j = 0;
        while j < 32 fuel 32 {
            let v = vsx_snap[16 + j];
            if (j >= 11 && j <= 14) || (j >= 19 && j <= 21) {
                v = wsub(v, x0);
            } else if j == 31 {
                v = wsub(v, vsx_tf);
            }
            if j > 0 {
                put('/');
            }
            put_num(v);
            j = j + 1;
        }
    }
    if vsx_vx != 0 {
        // the child's timeline from part 0's arrival (us): its start, its
        // claim's end, its execution's start, the final part; then its CPU
        // after the claim, its base (us, ops, ring KiB, path slots, ring
        // entries), transactions published at its start of the stream's,
        // receipts staged, the list root the validator's and its us
        vga_puts(bufaddr(vsx_m_p), 5);
        put_num(wsub(vsx_sp[0], vsx_t0)); put('/'); put_num(wsub(vsx_sp[1], vsx_t0)); put('/');
        put_num(wsub(vsx_r(5), vsx_t0)); put('/'); put_num(wsub(vsx_tf, vsx_t0)); put('/');
        put_num(vsx_sp[2]); put('/'); put_num(vsx_sp[3]); put('/'); put_num(vsx_sp[4]); put('/');
        put_num(vsx_sp[5] / 1024); put('/'); put_num(vsx_sp[6]); put('/'); put_num(vsx_sp[7]); put('/');
        put_num(vsx_sp[8]); put('/'); put_num(vsx_k); put('/'); put_num(vsx_sp[9]); put('/');
        put_num(vsx_sp[10]); put('/'); put_num(vsx_us_ltr);
    }
    vsx_vx = 0;
    return 0;
}

// The stat line's fields.
fn vt_sx_stats() -> u64 {
    if vsx_on == 0 {
        return 0;
    }
    na_eputs(bufaddr(vsx_m), 92);
    na_enum(vsx_n_fork); na_eput(47); na_enum(vsx_n_ref); na_eput(47); na_enum(vsx_n_abort); na_eput(47);
    na_enum(vsx_n_adopt); na_eput(47); na_enum(vsx_n_fail); na_eput(47); na_enum(vsx_n_mism); na_eput(47);
    na_enum(vsx_n_late); na_eput(47); na_enum(vsx_n_wait); na_eput(47); na_enum(vsx_n_hint); na_eput(47); na_enum(vsx_n_vsw); na_eput(47);
    na_enum(vsx_n_nohint); na_eput(47); na_enum(vsx_n_chk_ok); na_eput(47); na_enum(vsx_n_chk_bad); na_eput(47); na_enum(vsx_mwhy);
    na_eput(47); na_enum(vsx_n_specw); na_eput(47); na_enum(vsx_n_speca);
    return 0;
}

