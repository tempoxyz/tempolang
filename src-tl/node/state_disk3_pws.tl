// state_disk3_pws.tl: the persistent build worker selects (TL_D3_PWSEL,
// W3; prefix d3q_). Off by default; needs TL_D3_PW=1 (node/
// state_disk3_fx.tl d3b_*). Linked with node/state_disk3_fx.tl and the
// pool replica, node/state_disk3_pwr.tl, into the disk3 validator builds
// (scripts/node-devnet/build-validator.sh, scripts/node-build/build.sh).
//
// Without it the validator L selects each job's block on its own thread
// (pr_begin) and the worker W only executes it. With TL_D3_PWSEL=1 W
// selects too, from its copy of L's pool, in the base it builds on (P's
// state: d3w_begin), so L's post is the parent's position and a diff:
//
//   the replica   W was forked from L, so its mp_* and pr_* are L's pool
//                 at the fork. At each post L compares every pool slot
//                 with what it shipped before (d3q_sh, d3q_sf) and writes
//                 the difference into this file's shared region: the slots
//                 dropped or replaced (DEL: slot, hash key), the entries
//                 added (ADD: slot, ring position, arrival, the raw bytes,
//                 their hash, the sender L's sender cache holds), the
//                 entries L classified since they were shipped (OK: the
//                 sender), then L's ring head, tail, live count and a
//                 checksum of its live set. W applies them in order before
//                 the job (mp_drop, mp_add at the entry's own position, its
//                 sender into W's sender cache: sc_put), so its pool is
//                 L's at the post; W's checksum of its live set must equal
//                 L's, else the job fails and L resyncs (RESET: W drops
//                 everything, L ships every live entry). A diff larger than
//                 the region, or a post refused after the diff, resyncs too.
//                 W classifies its own entries (pr_classify: decode, the
//                 sender a recovery worker found, its job's position per
//                 entry L's: D3Q_RJA, or its cache's, else recovered),
//                 exactly those an
//                 inline selection would: every entry L classified, and the
//                 ones it had not, up to the first one whose recovery worker
//                 is still busy (D3Q_CQ, rcw_pending's frontier at the post).
//   the selection W: imp_p_*, the consensus context, the extra data, the
//                 selection's caps and deadlines (vt_build_ms, vt_sel_ms,
//                 pr_xns, pr_zns, pr_mns, the build's start pr_t0) are job
//                 words, then pr_fee_own and pr_sel_run with pr_dlon List
//                 (node/propose.tl pr_sdrop: no entry dropped in place, the
//                 drops listed), pr_block and pr_hints into pr_fx's mapping
//                 (the bytes d3b_build executes) and the result: the
//                 selected slots with their hash keys and lengths, the drop
//                 list, W's checksum.
//   the take      L (d3b_take): every selected slot's hash key and length
//                 must be its own pool's (an entry dropped or replaced since
//                 the post refuses the take), then the header and body as
//                 before (the body W executed compared with L's encoding of
//                 the same slots); once taken, the drops whose hash key
//                 still matches.
//
// Selection is a function of the pool at the post, P's state, the
// timestamp, the view, the fork and the caps: with the deadlines off
// (vt_build_ms = vt_sel_ms = 0) W's block is the inline build's byte for
// byte. TL_D3_PWSEL=2 (shadow) has L select too at the post and compares
// the lists at the take (d3q_c 5, the PQ line's mismatch=; the tests
// require 0).
//
// Every region word has one writer at a time: L writes the job words and
// the diff before D3B_SEQ, W its result words before D3B_DONE (one job at
// a time: node/state_disk3_fx.tl). With a selecting job W also writes
// pr_fx's D3B_LEN, D3B_NH, D3B_HO and D3B_DL (L writes 0 there) and the
// stats words 72, 88 and 96, before D3B_DONE.

@deterministic;

// TL_D3_PWSEL, read once: off (the default), on (1), shadow (2)
enum D3qKnob {
    Unread,
    Off,
    On,
    Shadow,
}
// L: the live job's kind (the take's tail).
enum D3qJob {
    Inline,      // pr_fork's: rooted and sealed at the take (ovl_kid_take)
    Pipe,        // node/pipe.tl's provider (node/pipe_d3q.tl): left open, unrooted
}
var d3q_on: D3qKnob;
var d3q_kon: [u8; 16] = "TL_D3_PWSEL=";
var d3q_job: D3qJob;
// L: node/pipe.tl's provider is the build worker (node/pipe_d3q.tl)
enum D3qPp {
    Off,
    On,
}
var d3q_ppw: D3qPp;
var d3q_z32: [u8; 32];                // the worker's fork's parent (d3b_loop reads none)
var d3q_prov: u64;                    // L: the live job's parent is provisional (pp_exec's PP_PROV)
var d3q_sel: u64;                     // L: 1 when the live job's block is W's selection
var d3q_why: u64;                     // L: the last failed selecting job's D3Q_WWHY (11: it read the parent's hash)
var d3q_xb: [u8; 16384];              // W: the job's extra data
var d3q_ls: [u64; 32768];             // L (shadow): its own selection at the post
var d3q_ln: u64;
fn d3q_enabled() -> u64 {
    if d3q_on == D3qKnob.Unread {
        d3q_on = D3qKnob.Off;
        let v = d3_env_num(bufaddr(d3q_kon), 12, 0, 0);
        if v == 1 {
            d3q_on = D3qKnob.On;
        }
        if v == 2 {
            d3q_on = D3qKnob.Shadow;
        }
    }
    if d3q_on == D3qKnob.On || d3q_on == D3qKnob.Shadow {
        return 1;
    }
    return 0;
}

// 1 when the next job's block is the worker's selection.
fn d3q_wsel() -> u64 {
    if d3q_g == 0 || d3b_enabled() == 0 || d3q_enabled() == 0 {
        return 0;
    }
    return 1;
}

// L, before the worker's fork (d3b_pre): the region mapped once (with
// TL_D3_PW alone too: its D3Q_PROV word), and with TL_D3_PWSEL what W will
// hold (the pool now, which the fork copies) recorded as shipped.
fn d3q_pre() -> u64 {
    if d3q_g == 0 {
        d3q_g = nd_mmap_sharedt(D3Q_SZ, ND_P_PR_FX);
    }
    if d3q_enabled() == 0 {
        return 0;
    }
    d3q_rinit();
    return 1;
}

// node/pipe_d3q.tl's choice (pp_init): the pipeline's blocks are jobs.
@total fn d3q_pp_on() -> u64 {
    d3q_ppw = D3qPp.On;
    return 0;
}

// The node's idle step (node/state_disk3_fx.tl ovl_kid_early, from
// val_glue node_idle): for the pipeline's provider, pr_fx's mapping and the
// worker, forked when none lives (again after a death, at most
// D3B_RESPAWN times), off the block path, as pr_fork forks it for a
// speculative build.
fn d3q_idle() -> u64 {
    if d3q_ppw != D3qPp.On || if_par_veto == 0 || d3b_enabled() == 0 {
        return 0;
    }
    pr_fx_init();
    if pr_fx != 0 && d3b_v[1] != 0 && d3q_ej == D3qEj.Armed {
        d3q_eidle();                           // TL_D3_PWE: the pipeline's next job (node/pipe_d3q.tl d3q_pp_arm)
    }
    if pr_fx == 0 || ovl_pw_live() == 1 || ovl_pw_need() == 0 {
        return 0;
    }
    let c = pr_fx_spawn(bufaddr(d3q_z32), 0, imp_now_ms());
    if c != 0 {
        pr_pw_park(c);
    }
    return 1;
}

// 1 while the live job is node/pipe.tl's (node/pipe_d3q.tl): the node's
// idle step leaves it to the next call (TL_D3_PWE posts one between calls).
@total fn d3q_pj_live() -> u64 {
    if d3q_job == D3qJob.Pipe && ovl_pw_live() == 1 {
        return 1;
    }
    return 0;
}

// The live job's kind and parent (node/pipe_d3q.tl before ovl_pw_post:
// pipe 1 for the pipeline's, prov 1 when the parent's hash is provisional).
// Its D3Q_PROV word and D3Q_SEL (0 until d3q_post) for the next job: W
// is idle (the last job done) at each call but an abandoned job's.
fn d3q_pipe(pipe: u64, prov: u64) -> u64 {
    d3q_job = D3qJob.Inline;
    if pipe == 1 {
        d3q_job = D3qJob.Pipe;
    }
    d3q_prov = prov;
    if d3q_g != 0 {
        store64(d3q_g + D3Q_PROV, prov);
        store64(d3q_g + D3Q_SEL, wmul(prov, 0));
    }
    return 0;
}

// ovl_pw_post's selection step: pr_begin's (node/state_disk3_fx.tl
// d3b_begin) without TL_D3_PWSEL; with it, pr_begin's positioning on the
// parent (pr_at_parent, the beneficiary) and no selection, but L's own
// in shadow mode (kept in d3q_ls for the take). 1, else 0 (pr_fail).
session Build {
    -> Selected by d3q_begin;
}
@span(parent, 32) fn d3q_begin(parent: u64, view: View, ts_ms: Millis) -> Selected {
    if d3q_wsel() == 0 {
        return d3b_begin(parent, view, ts_ms);
    }
    vt_init();
    pr_init();
    pr_t0 = imp_now_ms();
    vt_n_propose = wadd(vt_n_propose, 1);
    pr_pre = 0;
    pr_stg0();
    let n = pr_at_parent(parent, ts_ms);
    if n == VT_NONE {
        return pr_fail(vt_propose_code);
    }
    let ts = ts_ms;
    if ts <= imp_p_ms {
        ts = wadd(imp_p_ms, 1);
    }
    pr_pid = wadd(pr_pid, 1);
    pr_nanc = n;
    pr_ms_exec = 0;
    pr_us_exec = 0;
    pr_nsel = 0;
    d3q_ln = 0;
    if d3q_on == D3qKnob.Shadow {
        pr_select(ts, view);
        let k = 0;
        while k < pr_nsel && k < PR_MAXTX fuel PR_MAXTX {
            d3q_ls[k] = pr_sel[k];
            k = k + 1;
        }
        d3q_ln = pr_nsel;
    }
    pr_ms_sel = wsub(imp_now_ms(), pr_t0);
    pr_b_ts = ts;
    pr_b_n = n;
    return 1;
}

// L, d3b_post's place with TL_D3_PWSEL (ovl_pw_post after d3q_begin): the
// diff and the job words, then d3b_post's header words with no block (W
// selects it), then the generation (D3B_SEQ, last) and a futex wake. 1,
// else 0 (built in this process).
@span(parent, 32) fn d3q_post(parent: u64, view: View) -> u64 {
    let h = pr_fxm();
    let g = d3q_m();
    let xn = vt_extra_n;
    if xn > D3Q_XMAX || (xn > 0 && vt_extra == 0) {
        return 0;
    }
    if d3q_diff() == 0 {
        d3q_c[2] = wadd(d3q_c[2], 1);
        return 0;
    }
    // the classification frontier: an inline selection classifies from
    // pr_pcq up to the first arrival its recovery worker is still on (in
    // shadow mode where L's own selection stopped: pr_pcq)
    let now = imp_now_ms();
    let q = pr_pcq;
    if q < mp_head {
        q = mp_head;
    }
    let c = 0;
    while q < mp_tail && c < MP_N && d3q_on != D3qKnob.Shadow fuel MP_N {
        if rcw_pending(mp_slot(q), now) == 1 {
            break;
        }
        q = wadd(q, 1);
        c = c + 1;
    }
    store64(g + D3Q_CQ, q);
    let hd = d3w_hand(parent);
    if hd == 0 {
        d3q_rs = D3qRs.Need;                   // the diff never reaches W
        d3q_c[2] = wadd(d3q_c[2], 1);
        return 0;
    }
    let ts = pr_b_ts;
    let none = 0;
    store64(g + D3Q_SEL, d3q_wsel());
    store64(g + D3Q_PROV, d3q_prov);                // (d3q_pipe's)
    store64(g + D3Q_TS, ts);
    store64(g + D3Q_VIEW, view);
    store64(g + D3Q_NANC, pr_nanc);
    store64(g + D3Q_BMS, vt_build_ms);
    store64(g + D3Q_SMS, vt_sel_ms);
    store64(g + D3Q_XNS, pr_xns);
    store64(g + D3Q_ZNS, pr_zns);
    store64(g + D3Q_MNS, pr_mns);
    store64(g + D3Q_T0, pr_t0);
    store64(g + D3Q_EPOCH, vt_ctx_epoch);
    store64(g + D3Q_PVIEW, vt_ctx_pview);
    mem_copy(g + D3Q_LEADER, bufaddr(vt_ctx_leader), 32);
    store64(g + D3Q_XN, xn);
    if xn > 0 {
        mem_copy(g + D3Q_XA, vt_extra, xn);
    }
    store64(g + D3Q_STRICT, pr_strict);
    // the recovery workers' jobs (node/propose.tl rcw_*: the ring is
    // shared, its positions per entry L's): W takes a sender a worker
    // recovered as L's pr_classify does (rcw_state checks the job's hash)
    let rn = rcw_n;
    if rcw_base == 0 || rn > RCW_MAXW {
        rn = 0;
    }
    store64(g + D3Q_RN, rn);
    if rn > 0 {
        let z = 0;
        while z < MP_N fuel MP_N {
            mem_st64(g, D3Q_SZ / 8, D3Q_RJA / 8 + z, rcw_jp[z]);
            z = z + 1;
        }
        store64(g + D3Q_RPOST, rcw_post);
    }
    // node/state_disk3_fx.tl d3b_post's words, the block left to W
    store64(h + D3B_HAND, hd);
    store64(h + D3B_LEN, none);
    store64(h + D3B_NH, none);
    store64(h + D3B_HO, none);
    store64(h + D3B_DL, none);
    store64(h + D3B_MX, vt_build_maxtx);
    store64(h + D3B_PR, imp_p_number);
    store64(h + D3B_PR + 8, imp_p_ms);
    store64(h + D3B_PR + 16, imp_p_gas_limit);
    store64(h + D3B_PR + 24, imp_p_gas_used);
    store64(h + D3B_PR + 32, imp_p_base_fee);
    store64(h + D3B_PR + 40, imp_p_excess);
    store64(h + D3B_PR + 48, imp_p_blob_used);
    mem_copy(h + D3B_PH, imp_p_hash, 32);
    mem_copy(h + D3B_PS, imp_p_state_root, 32);
    if vt_fee_recipient != 0 {
        mem_copy(h + D3B_FR, vt_fee_recipient, 20);
    }
    store64(h + 72, pr_ms_sel);
    store64(h + 88, none);
    store64(h + 96, pr_selcap);
    store64(h + 168, none);
    store64(h + 176, none);
    store64(h + 184, none);
    store64(h + 344, none);
    store64(h + 352, none);
    store64(h + 360, none);
    let z = 440;
    while z < 496 fuel 7 {
        store64(h + z, none);           // the child's counters (ovl_kid_take sums them)
        z = z + 8;
    }
    let pg = 0;
    while pg < PR_G_N fuel PR_G_N {
        mem_st64(h, PR_FX_SZ / 8, PR_FX_STG / 8 + pg, pr_stg[pg]);
        pg = pg + 1;
    }
    d3b_v[7] = 0;
    d3b_v[8] = ts;
    d3b_v[9] = view;
    d3b_v[4] = hd;
    d3q_sel = 1;
    let gen = load64(h);
    d3b_v[2] = gen;
    d3b_v[3] = gen;
    d3q_c[0] = wadd(d3q_c[0], 1);
    d3b_post_feed(h, gen);                     // the chunks' words (node/state_disk3_fx.tl)
    store64(h + D3B_SEQ, gen);
    imp_px_futex(mem_sl(h, PR_FX_SZ, D3B_SEQ, 8), 1, 1, 0);
    return 1;
}

// --- the worker ---

// W: the entries an inline selection would classify, classified (every
// one L had, those it had not up to the frontier cq), the lanes linked,
// as pr_sel_run's pass does; then nothing left for pr_sel_run's own pass
// (pr_pcq at the tail).
@grant(decode) fn d3q_wcls(ts: u64, view: View, cq: u64) -> u64 {
    let hf = imp_hf_at(ts / 1000);
    let hf1 = hf_num(hf) + 1;
    if pr_lhf != hf1 {
        pr_lreset(hf);
    }
    let nb = pr_x_sigbatch();
    pr_dfr_on = 0;
    if nb > 1 {
        pr_dfr_on = 1;
    }
    let q = mp_head;
    let c = 0;
    while q < mp_tail && c < MP_N fuel MP_N {
        let s = mp_slot(q);
        let st = mp_st[s];
        if (st == MpState.New && (d3q_lok[s] == D3qLok.Yes || q < cq)) || (st == MpState.Ok && pr_hf[s] != hf1) {
            pr_classify(s, ts, view, hf);
            if pr_dqn >= nb {
                pr_dresolve(hf);
            }
        } else if st == MpState.Ok && pr_eln[s] == 0 {
            pr_link(s);
        }
        q = q + 1;
        c = c + 1;
    }
    pr_dresolve(hf);
    pr_dfr_on = 0;
    pr_pcq = mp_tail;
    return 0;
}

// W, d3b_job's build step (node/state_disk3_fx.tl, on the open base): a
// selecting job's pool applied, its block selected and written where
// d3b_build reads it, then d3b_build; 0, else D3B_WHY's code.
@grant(decode) fn d3q_wbuild(h: u64, gen: u64) -> u64 {
    if d3q_g == 0 || load64(d3q_m() + D3Q_SEL) != 1 {
        return d3b_build(h, gen);
    }
    let g = d3q_m();
    let none = 0;
    store64(g + D3Q_WN, none);
    store64(g + D3Q_WDN, none);
    store64(g + D3Q_WBH, none);
    let why = d3q_wsel_run();
    store64(g + D3Q_WWHY, why);
    if why != 0 {
        return why;
    }
    let e = d3b_build(h, gen);
    if e == 3 && (if_bh_miss == 1 || tp_bh_hit == 1) {
        store64(g + D3Q_WBH, wadd(none, 1));
    }
    return e;
}

// W: the selection and its block (see the file's header); 0, else 8, 9
// or 10.
@grant(decode) fn d3q_wsel_run() -> u64 {
    let h = pr_fxm();
    let g = d3q_m();
    let t0 = imp_now_us();
    // the recovery ring is L's (W never posts: pr_fx_child's rcw_ro), its
    // finished jobs W's too where L's positions name them
    let rn = load64(g + D3Q_RN);
    if rn == 0 || rn > RCW_MAXW || rcw_base == 0 {
        rcw_n = 0;
    } else {
        let z = 0;
        while z < MP_N fuel MP_N {
            rcw_jp[z] = mem_ld64(g, D3Q_SZ / 8, D3Q_RJA / 8 + z);
            z = z + 1;
        }
        rcw_post = load64(g + D3Q_RPOST);
        rcw_n = rn;
        rcw_ro = 1;
    }
    mh_on = 1;                                 // node/pr_held.tl's marks are L's: the state answers
    if d3q_apply() != 0 {
        store64(g + D3Q_WAUS, wsub(imp_now_us(), t0));
        return 8;
    }
    let t1 = imp_now_us();
    store64(g + D3Q_WAUS, wsub(t1, t0));
    // P's record, the context and the caps, as at the post
    imp_have_parent = 1;
    mem_copy(imp_p_hash, h + D3B_PH, 32);
    mem_copy(imp_p_state_root, h + D3B_PS, 32);
    imp_p_number = load64(h + D3B_PR);
    imp_p_ms = load64(h + D3B_PR + 8);
    imp_p_gas_limit = load64(h + D3B_PR + 16);
    imp_p_gas_used = load64(h + D3B_PR + 24);
    imp_p_base_fee = load64(h + D3B_PR + 32);
    imp_p_excess = load64(h + D3B_PR + 40);
    imp_p_blob_used = load64(h + D3B_PR + 48);
    let ts = load64(g + D3Q_TS);
    let view = load64(g + D3Q_VIEW);
    vt_ctx_epoch = load64(g + D3Q_EPOCH);
    vt_ctx_pview = load64(g + D3Q_PVIEW);
    mem_copy(bufaddr(vt_ctx_leader), g + D3Q_LEADER, 32);
    let xn = load64(g + D3Q_XN);
    if xn > D3Q_XMAX {
        return 10;
    }
    vt_extra_n = xn;
    vt_extra = 0;
    if xn > 0 {
        mem_copy(bufaddr(d3q_xb), g + D3Q_XA, xn);
        vt_extra = bufaddr(d3q_xb);
    }
    vt_build_ms = load64(g + D3Q_BMS);
    vt_sel_ms = load64(g + D3Q_SMS);
    pr_xns = load64(g + D3Q_XNS);
    pr_zns = load64(g + D3Q_ZNS);
    pr_mns = load64(g + D3Q_MNS);
    pr_t0 = load64(g + D3Q_T0);
    pr_strict = load64(g + D3Q_STRICT);
    pr_nanc = load64(g + D3Q_NANC);
    pr_pid = wadd(pr_pid, 1);
    pr_fee_own(ts, 1);
    if vt_fee_recipient != 0 {
        mem_copy(vt_fee_recipient, h + D3B_FR, 20);
    }
    let c0 = vt_n_sel_cap;
    let c1 = vt_n_sel_full;
    let c2 = vt_n_sel_slow;
    pr_dlon = PrDl.List;
    pr_dln = 0;
    d3q_wcls(ts, view, load64(g + D3Q_CQ));
    pr_sel_run(ts, view);
    pr_dlon = PrDl.Drop;
    store64(g + D3Q_WCAP, wsub(vt_n_sel_cap, c0));
    store64(g + D3Q_WCAP + 8, wsub(vt_n_sel_full, c1));
    store64(g + D3Q_WCAP + 16, wsub(vt_n_sel_slow, c2));
    store64(g + D3Q_WMNS, pr_mns);
    store64(g + D3Q_WSEL, pr_selcap);
    // the drops, by slot and hash key
    let dn = pr_dln;
    if dn > PR_DLN {
        dn = PR_DLN;
    }
    let i = 0;
    while i < dn && i < PR_DLN fuel PR_DLN {
        let s = pr_dl[i];
        if s < MP_N {
            store64(g + D3Q_DA + 16 * i, s);
            store64(g + D3Q_DA + 16 * i + 8, mp_h64[s]);
        }
        i = i + 1;
    }
    store64(g + D3Q_WDN, dn);
    let n = pr_nsel;
    store64(g + D3Q_WN, n);
    if n == 0 || n > PR_MAXTX {
        store64(g + D3Q_WSUS, wsub(imp_now_us(), t1));
        return 9;
    }
    let k = 0;
    while k < n && k < PR_MAXTX fuel PR_MAXTX {
        let s = pr_sel[k];
        if s >= MP_N {
            return 10;
        }
        store64(g + D3Q_SA + 16 * k, s | (mp_len[s] << 20));
        store64(g + D3Q_SA + 16 * k + 8, mp_h64[s]);
        k = k + 1;
    }
    // the block with zero roots (as pr_build makes it) and the senders'
    // hints, where d3b_build reads them (d3b_post's on L without it)
    let len = pr_block(ts, view, bufaddr(pr_zero), bufaddr(pr_eroot), bufaddr(pr_eroot), bufaddr(pr_zero), 0);
    if len == 0 || len > PR_CAP || len > PR_FX_RAW {
        return 10;
    }
    let ho = (len + 7) / 8 * 8;
    if ho > PR_FX_RAW || wmul(n, 21) > PR_FX_RAW - ho {
        return 10;
    }
    pr_hints();
    mem_copy(mem_sl(h, PR_FX_SZ, PR_FX_HDR, len), mem_sl(pr_bufm(), PR_CAP, 0, len), len);
    mem_copy(mem_sl(h, PR_FX_SZ, PR_FX_HDR + ho, wmul(n, 21)), imp_hint_m(), wmul(n, 21));
    let dl = 0;
    if vt_build_ms > 0 {
        let zz = wmul(n, pr_zns) / 1000000;
        if zz > vt_build_ms / 3 {
            zz = vt_build_ms / 3;
        }
        dl = wsub(wadd(pr_t0, vt_build_ms), zz);
    }
    store64(h + D3B_LEN, len);
    store64(h + D3B_NH, n);
    store64(h + D3B_HO, ho);
    store64(h + D3B_DL, dl);
    store64(h + 72, wsub(imp_now_ms(), pr_t0));
    store64(h + 88, n);
    store64(h + 96, pr_selcap);
    store64(g + D3Q_WSUS, wsub(imp_now_us(), t1));
    return 0;
}

// d3b_build's imp_b_preal (W): the parent's real digest at real, or 0
// when the job's parent is provisional (the pipeline's block ahead: its
// BLOCKHASH guarded, node/import.tl tp_bh_guard).
@total fn d3q_preal(real: u64) -> u64 {
    if d3q_g != 0 && load64(d3q_g + D3Q_PROV) == 1 {
        return 0;
    }
    return real;
}

// --- the take (L) ---

// d3b_take's selection (before its checks): with a selecting job, W's
// selected slots into d3b_sel and d3b_v[7] when each slot still holds the
// entry W selected (its hash key and length): 1, else 0 (refused). 1 with
// nothing done for any other job.
fn d3q_tsel() -> u64 {
    if d3q_sel != 1 || d3q_g == 0 {
        return 1;
    }
    let g = d3q_m();
    let n = load64(g + D3Q_WN);
    if n == 0 || n > PR_MAXTX {
        return 0;
    }
    if load64(g + D3Q_WCK) != d3q_ck {
        d3q_c[6] = wadd(d3q_c[6], 1);
    }
    let k = 0;
    while k < n && k < PR_MAXTX fuel PR_MAXTX {
        let w = load64(g + D3Q_SA + 16 * k);
        let s = w & 1048575;
        if s >= MP_N || mp_st[s] == MpState.Free || mp_h64[s] != load64(g + D3Q_SA + 16 * k + 8) || mp_len[s] != w >> 20 {
            d3q_c[4] = wadd(d3q_c[4], 1);
            return 0;
        }
        d3b_sel[k] = s;
        k = k + 1;
    }
    d3b_v[7] = n;
    if d3q_on == D3qKnob.Shadow {
        let same = 0;
        if d3q_ln == n {
            same = 1;
            let j = 0;
            while j < n && j < PR_MAXTX fuel PR_MAXTX {
                if d3q_ls[j] != d3b_sel[j] {
                    same = 0;
                    break;
                }
                j = j + 1;
            }
        }
        if same == 0 {
            d3q_c[5] = wadd(d3q_c[5], 1);
            d3q_mline(n);
        }
    }
    return 1;
}

// d3b_take's tail: pr_fork's job sealed (ovl_kid_take: loaded, rooted by
// r3, sealed), the pipeline's left open with its write set loaded on the
// parent (node/pipe.tl posts its root: pp_st_defer). 1, else 0 with the
// open block aborted.
@grant(decode) @span(parent, 32) fn d3q_ttail(hh: u64, parent: u64) -> u64 {
    if d3q_job != D3qJob.Pipe {
        return ovl_kid_take(hh, parent);
    }
    let h = pr_fxm();
    let wn = load64(h + 24);
    let num = load64(h + 320);
    let cap = PR_FX_SZ - PR_FX_HDR - PR_FX_RAW;
    if wn > cap {
        return 0;
    }
    state_abort();
    if ovl_open(parent) == IfRes.Ok && bk_state_begin_block(num, 0) == IfRes.Ok && ovl_load(mem_sl(h, PR_FX_SZ, PR_FX_HDR + PR_FX_RAW, wn), wn) == IfRes.Ok {
        return 1;
    }
    state_abort();
    vt_rewind();
    return 0;
}

// After d3b_take's tail (ok 1 taken): a selecting job's drops applied
// where the entry is still the one W listed, the RPC hold told (pr_select's
// vr_sel_note), W's merge estimate and cap stops kept; the PQ line.
fn d3q_took(ok: u64) -> u64 {
    if d3q_sel != 1 || d3q_g == 0 {
        return 0;
    }
    d3q_sel = 0;
    let g = d3q_m();
    if ok != 1 {
        return 0;
    }
    d3q_c[1] = wadd(d3q_c[1], 1);
    d3q_c[16] = wadd(d3q_c[16], pr_nsel);
    let dn = load64(g + D3Q_WDN);
    let i = 0;
    while i < dn && i < PR_DLN fuel PR_DLN {
        let s = load64(g + D3Q_DA + 16 * i);
        if s < MP_N && mp_st[s] != MpState.Free && mp_h64[s] == load64(g + D3Q_DA + 16 * i + 8) {
            pr_unlink(s);
            mp_drop(s);
            d3q_c[7] = wadd(d3q_c[7], 1);
        }
        i = i + 1;
    }
    d3q_c[8] = wadd(d3q_c[8], dn);
    if d3q_on != D3qKnob.Shadow {
        vr_sel_note(pr_nsel);
    }
    if load64(g + D3Q_WMNS) > 0 {
        pr_mns = load64(g + D3Q_WMNS);
    }
    vt_n_sel_cap = wadd(vt_n_sel_cap, load64(g + D3Q_WCAP));
    vt_n_sel_full = wadd(vt_n_sel_full, load64(g + D3Q_WCAP + 8));
    vt_n_sel_slow = wadd(vt_n_sel_slow, load64(g + D3Q_WCAP + 16));
    d3q_c[13] = wadd(d3q_c[13], load64(g + D3Q_WAUS));
    d3q_c[14] = wadd(d3q_c[14], load64(g + D3Q_WSUS));
    d3q_line();
    return 0;
}

// The first difference of a shadow mismatch (W's n entries in d3b_sel):
//   PQM <number> l=<L's count> w=<W's> at=<first index that differs>
//     ls=<L's slot there> ws=<W's>
fn d3q_mline(n: u64) -> u64 {
    let j = 0;
    while j < n && j < d3q_ln && j < PR_MAXTX fuel PR_MAXTX {
        if d3q_ls[j] != d3b_sel[j] {
            break;
        }
        j = j + 1;
    }
    put('P');
    put('Q');
    put('M');
    put(' ');
    put_num(wadd(imp_p_number, 1));
    d3q_kv(66, 1, d3q_ln);
    d3q_kv(67, 1, n);
    d3q_kv(68, 2, j);
    let a = MP_NONE;
    let b = MP_NONE;
    if j < d3q_ln && j < PR_MAXTX {
        a = d3q_ls[j];
    }
    if j < n && j < PR_MAXTX {
        b = d3b_sel[j];
    }
    d3q_kv(64, 2, a);
    d3q_kv(70, 2, b);
    put(10);
    return 0;
}

var d3q_k: [u8; 80] = "taken shipped resync refused mismatch ckbad dropped listed emptylslwatws";
// " k=v" with k the n bytes at offset o of d3q_k.
fn d3q_kv(o: u64, n: u64, v: u64) -> u64 {
    put(' ');
    let i = 0;
    while i < n && i < 16 fuel 16 {
        let j = wadd(o, i);
        if j >= 80 {
            break;
        }
        put(d3q_k[j]);
        i = i + 1;
    }
    put('=');
    put_num(v);
    return 0;
}

// The line of each selecting job taken (totals):
//   PQS <number> n=<transactions> taken= shipped= (entries in the diffs)
//     resync= refused= (takes: an entry changed since the post) mismatch=
//     (shadow: L's own selection not the worker's) ckbad= (W's pool not
//     L's) dropped= listed= (W's drops applied, listed) empty=
fn d3q_line() -> u64 {
    put('P');
    put('Q');
    put('S');
    put(' ');
    put_num(wadd(imp_p_number, 1));
    put(' ');
    put('n');
    put('=');
    put_num(pr_nsel);
    d3q_kv(0, 5, d3q_c[1]);
    d3q_kv(6, 7, d3q_c[3]);
    d3q_kv(14, 6, d3q_c[2]);
    d3q_kv(21, 7, d3q_c[4]);
    d3q_kv(29, 8, d3q_c[5]);
    d3q_kv(38, 5, d3q_c[6]);
    d3q_kv(44, 7, d3q_c[7]);
    d3q_kv(52, 6, d3q_c[8]);
    d3q_kv(59, 5, d3q_c[9]);
    put(10);
    return 0;
}

// A selecting job that failed (L, after the wait): W's reason (9 nothing
// selected, 8 its pool not L's: resync), and whether its execution read
// the parent's hash (1). Returns D3Q_WWHY's code, 0 for any other job.
fn d3q_failed() -> u64 {
    d3q_why = 0;
    if d3q_sel != 1 || d3q_g == 0 {
        return 0;
    }
    d3q_sel = 0;
    let g = d3q_m();
    let w = load64(g + D3Q_WWHY);
    if w == 8 {
        d3q_rs = D3qRs.Need;
        d3q_c[2] = wadd(d3q_c[2], 1);
    }
    if w == 9 {
        d3q_c[9] = wadd(d3q_c[9], 1);
    }
    d3q_why = w;
    if load64(g + D3Q_WBH) == 1 {
        d3q_why = 11;
    }
    return d3q_why;
}

// The last failed selecting job's code (d3q_failed), then 0.
fn d3q_lastwhy() -> u64 {
    let w = d3q_why;
    d3q_why = 0;
    return w;
}

@total fn d3q_stat(i: u64) -> u64 {
    if i >= 24 {
        return 0;
    }
    return d3q_c[i];
}

// --- TL_D3_PWE: node/pipe.tl's next job posted between calls ---
//
// node/pipe_d3q.tl d3q_pp_arm arms it at a pipelined call's end (the
// pending block's provisional digest d3q_ppar, its timestamp and this
// call's context); d3q_eidle posts it from the node's idle step once the
// next call is due within d3q_elead (the worker's last job: the post's end
// to its done, plus D3Q_ELEAD_MS), a refused post (nothing to select yet)
// again every D3Q_ETRY_MS; node/pipe_d3q.tl d3q_pp_begin takes it up.
enum D3qEj {
    No,
    Armed,
    Posted,
}
const D3Q_ELEAD_MS = 5;
const D3Q_ETRY_MS = 5;
var d3q_ej: D3qEj;
var d3q_ppar: [u8; 32];               // the armed or posted job's parent (and node/pipe_d3q.tl's posted job's)
var d3q_ets: u64;                     // the parent's header timestamp (ms)
var d3q_eprov: u64;                   // 1: the parent is the pending block's provisional digest, 0 a real block
var d3q_ereal: [u8; 32];              // a real parent's digest (imp_b_preal's)
var d3q_estep: u64;                   // node/pipe.tl pp_tsstep when armed (TL_PIPE_TS)
var d3q_eview: View;
var d3q_eep: u64;
var d3q_epv: u64;
var d3q_edue: u64;                    // the next call's due time (vt_now_ms)
var d3q_elead: u64;                   // ms before it the job is posted
var d3q_etry: u64;                    // the last post tried (vt_now_ms)
var d3q_nearly: u64;                  // early jobs posted
var d3q_neuse: u64;                   // early jobs the next call took up
var d3q_ppus: u64;                    // the last job's post us
var d3q_pw0: u64;                     // the last job's post end (r3s_now)
var d3q_npost: u64;                   // node/pipe.tl's jobs posted

// node/pipe.tl's job on parent posted as pr_fork posts one (its header
// words, then ovl_pw_post: L's selection with TL_D3_PWSEL off, the
// worker's with it on), prov 1 when parent's hash is provisional: 1, else
// 0 (not posted).
@span(parent, 32) fn d3q_pp_post(parent: u64, view: View, ts_ms: Millis, prov: u64) -> u64 {
    pr_fx_reap(0);
    pr_sp_ok = 0;
    let h = pr_fxm();
    pr_fx_gen = wadd(pr_fx_gen, 1);
    store64(h, pr_fx_gen);
    store64(h + 8, 1);
    store64(h + 32, view);
    store64(h + 40, vt_ctx_pview);
    store64(h + 48, vt_ctx_epoch);
    store64(h + 56, ts_ms);
    mem_copy(h + 104, parent, 32);
    store64(h + PR_FX_RX, 0);
    store64(h + 368, 0);
    pr_fx_t0 = imp_now_ms();
    d3q_pipe(1, prov);
    let t0 = r3s_now();
    if ovl_pw_post(parent, view, ts_ms) == 1 {
        mem_copy(bufaddr(d3q_ppar), parent, 32);
        d3q_pw0 = r3s_now();
        d3q_ppus = wsub(d3q_pw0, t0) / 1000;
        d3q_npost = wadd(d3q_npost, 1);
        return 1;
    }
    d3q_pipe(0, 0);
    return 0;
}

// The armed job posted now, at the timestamp node/pipe.tl pp_next_ts
// gives the pending block's successor now, with its call's context: 1,
// else 0 (still armed).
fn d3q_epost() -> u64 {
    let ts = wadd(d3q_ets, 1);
    if d3q_estep > 0 {
        ts = wadd(d3q_ets, d3q_estep);
    } else {
        let now = vt_now_ms();
        if now > d3q_ets {
            ts = now;
        }
    }
    let e0 = vt_ctx_epoch;
    let p0 = vt_ctx_pview;
    let xn = vt_extra_n;
    vt_ctx_epoch = d3q_eep;
    vt_ctx_pview = d3q_epv;
    vt_extra_n = 0;
    // node/pipe.tl pp_exec's: a provisional parent's hash withheld, a
    // real one's known
    imp_b_preal = 0;
    imp_b_defer = 1;
    if d3q_eprov == 0 {
        mem_copy(bufaddr(d3q_ereal), bufaddr(d3q_ppar), 32);
        imp_b_preal = bufaddr(d3q_ereal);
        imp_b_defer = 0;
    }
    let ok = d3q_pp_post(bufaddr(d3q_ppar), d3q_eview, ts, d3q_eprov);
    imp_b_defer = 0;
    imp_b_preal = 0;
    vt_ctx_epoch = e0;
    vt_ctx_pview = p0;
    vt_extra_n = xn;
    if ok == 1 {
        d3q_ej = D3qEj.Posted;
        d3q_nearly = wadd(d3q_nearly, 1);
        return 1;
    }
    vt_rewind_rec();
    return 0;
}

// A taken job's time, ms from the post's end to the worker done: the lead
// the next armed job is posted with, the larger of 5/4 of it and 7/8 of
// the last lead, plus D3Q_ELEAD_MS (a job that runs over its lead is
// waited for at the take), at most 1 s.
fn d3q_ejob(ms: u64) -> u64 {
    let a = wmul(ms, 5) / 4;
    let b = wmul(wsub(d3q_elead, D3Q_ELEAD_MS), 7) / 8;
    if d3q_elead < D3Q_ELEAD_MS {
        b = 0;
    }
    if b > a {
        a = b;
    }
    if a > 1000 {
        a = 1000;
    }
    d3q_elead = wadd(a, D3Q_ELEAD_MS);
    return 0;
}

// The node's idle step (d3q_idle): the armed job posted once the next call
// is due within d3q_elead. 1 posted, else 0.
fn d3q_eidle() -> u64 {
    if d3q_ej != D3qEj.Armed || mp_live == 0 || ovl_pw_live() == 1 {
        return 0;
    }
    let now = vt_now_ms();
    if wadd(now, d3q_elead) < d3q_edue {
        return 0;
    }
    if d3q_etry != 0 && now < wadd(d3q_etry, D3Q_ETRY_MS) {
        return 0;
    }
    d3q_etry = now;
    return d3q_epost();
}

unitless d3q_wcls.ts "the header timestamp in ms as node/propose.tl pr_sel_run and pr_preclassify take it (a u64 they divide into imp_hf_at seconds)";
