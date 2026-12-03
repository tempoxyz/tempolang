// node/pipe.tl's build provider over disk3's persistent build worker
// (pp_prov D3w; node/state_disk3_fx.tl d3b_*, node/state_disk3_pws.tl
// d3q_*), linked in the PIPE_PROPOSE=1 disk3 builds
// (scripts/node-devnet/build-validator.sh, scripts/node-build/build.sh) in
// place of node/pipe_d3q_none.tl's stubs. pp_init picks it when TL_PIPE=1
// and TL_D3_PW=1 (d3q_pp_want); provider 0 (node/propose.tl's) and 1 (xe's)
// are untouched by it.
//
// Each block the pipeline executes (pp_exec, on a real parent or on the
// pending block's provisional digest) is a worker job: d3q_pp_begin (in
// pp_xbegin's place) positions the validator on the parent and posts the
// job as pr_fork does (ovl_pw_post: L's selection with TL_D3_PWSEL off, the
// worker's with it on; the parent's hash withheld from the worker when it
// is provisional, so a transaction that reads it fails the job as
// PpErr.Bh and pp_step executes the block again on the real one), and
// d3q_pp_build (in pp_xbuild's place) waits for it and takes it with the
// block left open on the parent, the worker's write set loaded
// (node/state_disk3_pws.tl d3q_ttail), its transactions and receipts roots,
// bloom, gas and receipts as pp_xbuild leaves an inline build's; pp_post
// then defers its state root (pp_st_defer) and seals it provisionally as
// before. A job not posted (no worker yet, the worker busy, a refused
// diff) builds inline (pr_begin, pp_xbuild) in the same call. Each job
// taken prints
//   PQ <number> n=<transactions> sel=<1: the worker selected> post_us=
//     job_us= (pickup to done) wait_us= (L's wait for it at the take)
//     take_us= apply_us= wsel_us= (the worker's pool apply and
//     selection) posted= taken= refused= resync= mismatch= ckbad=
//     (totals) early=<1: posted at the end of the last call, TL_D3_PWE>
//     age_us=<the post's end to the take's wait> eposted= etaken= (early
//     jobs posted, and taken up by the next call: totals)

@deterministic;

enum D3qPj {
    No,
    Posted,
}
var d3q_pj: D3qPj;                    // the block pp_exec executes is a worker job
var d3q_rxk: [u8; 32];                // its receipts' key until pp_post keeps them
var d3q_ntake: u64;                   // jobs taken
// (its parent d3q_ppar, post us d3q_ppus, post end d3q_pw0 and the posts
// d3q_npost: node/state_disk3_pws.tl d3q_pp_post's)
// TL_D3_PWE=1 (off by default): the next block's job armed at the end of
// each pipelined call (d3q_pp_arm, from node/pipe_glue.tl) on the pending
// block's provisional digest, and posted (node/state_disk3_pws.tl
// d3q_eidle, from the node's idle step) once the next call is due within
// the worker's last job time, so the worker builds it while the validator
// is between calls; the next call's step c takes it (d3q_pp_begin) when
// its parent is still that digest and it has no extra data, else drops it.
enum D3qPe {
    Unread,
    Off,
    On,
}
var d3q_pe: D3qPe;
var d3q_kpe: [u8; 16] = "TL_D3_PWE=";
var d3q_eu: u64;                      // 1: this call's job is the early one (the PQ line's early=)
var d3q_age: u64;                     // the taken job's age at the take's wait (us)
var d3q_estg: [u64; 8];               // the call's build stages, kept across the early post

// 1 when the pipeline's provider is the build worker: TL_D3_PW=1. The
// worker and its mappings come from the node's idle step (node/
// state_disk3_pws.tl d3q_idle, off the block path); until then, and while
// none lives, each block builds as provider 0's.
fn d3q_pp_want() -> u64 {
    if d3b_enabled() == 0 {
        return 0;
    }
    d3q_pp_on();
    return 1;
}

// 1 when this pp_exec's selection was posted to the worker.
@total fn d3q_pp_job() -> u64 {
    if d3q_pj == D3qPj.Posted {
        return 1;
    }
    return 0;
}

session Build {
    -> Selected by d3q_pp_begin;
    Selected -> by d3q_pp_build;
}

// pp_xbegin's step: the job posted (pr_fork's header words, the worker
// forked when none lives), else pr_begin's selection here. The parent is
// provisional when pp_exec gave the build no real parent hash (PP_PROV).
@span(parent, 32) fn d3q_pp_begin(parent: u64, view: View, ts_ms: Millis) -> Selected {
    d3q_pj = D3qPj.No;
    d3q_eu = 0;
    if d3q_ej != D3qEj.No {
        // the job armed at the last call's end (d3q_pp_arm): this block's
        // when it was posted and is still live on this parent, else dropped
        // (the worker finishes it on its own) or never posted
        let ej = d3q_ej;
        d3q_ej = D3qEj.No;
        if ej == D3qEj.Posted && ovl_pw_live() == 1 && d3q_pj_live() == 1 && vt_extra_n == 0 && mem_eq(parent, bufaddr(d3q_ppar), 32) == 1 {
            d3q_pj = D3qPj.Posted;
            d3q_eu = 1;
            d3q_neuse = wadd(d3q_neuse, 1);
            pr_fx_t0 = imp_now_ms();            // the take's deadline from now
            pr_fee_own(ts_ms, 0);
            return 1;
        }
        if ej == D3qEj.Posted {
            pr_fx_reap(0);
            d3q_pipe(0, 0);
        }
    }
    if ovl_pw_on() == 1 && d3b_v[1] != 0 {
        let prov = 0;
        if imp_b_preal == 0 {
            prov = 1;
        }
        if d3q_pp_post(parent, view, ts_ms, prov) == 1 {
            d3q_pj = D3qPj.Posted;
            pr_fee_own(ts_ms, 0);           // (pp_xbuild's @after: on every path; the post resolved it)
            return 1;
        }
    }
    return pr_begin(parent, view, ts_ms);
}

// 1 when TL_D3_PWE=1 (read once).
fn d3q_pe_on() -> u64 {
    if d3q_pe == D3qPe.Unread {
        d3q_pe = D3qPe.Off;
        if imp_env(bufaddr(d3q_kpe), 10, 0) == 1 {
            d3q_pe = D3qPe.On;
        }
    }
    if d3q_pe == D3qPe.On {
        return 1;
    }
    return 0;
}

// node/pipe_glue.tl after a pipelined call proposed out on view (its
// cadence set, TL_D3_PWE=1): the next block's job armed on the pending
// block's provisional digest (or, with none pending, on out) with this
// call's context, due when the next
// call is (node/val_glue.tl vg_pace_wait on out); posted here when that is
// within the worker's last job time (the proposal's measures, node_propose's
// P line, and the sealed block's bytes, pp_redone's, put back after it),
// else from the idle step (node/state_disk3_pws.tl d3q_eidle). 1 posted,
// else 0.
@span(out, 32) fn d3q_pp_arm(view: View, out: u64) -> u64 {
    if d3q_ej == D3qEj.Posted && ovl_pw_live() == 1 {
        return 0;
    }
    d3q_ej = D3qEj.No;
    if pp_prov != PpProv.D3w || d3q_pe_on() == 0 || ovl_pw_on() == 0 || vt_extra_n != 0 {
        return 0;
    }
    // on the pending block (step c's next block), or with none pending on
    // out itself (the next call's step b: pp_fresh on a real parent)
    let t = pp_tok[0];
    if t != 0 {
        let q = pp_slot(t);
        mem_copy(bufaddr(d3q_ppar), bufaddr(pp_dg) + 32 * q, 32);
        d3q_ets = pp_tm[q];
        d3q_eprov = D3qEProv.Provisional;
    } else {
        let so = vt_find(out);
        if so >= VT_N {
            return 0;
        }
        mem_copy(bufaddr(d3q_ppar), out, 32);
        d3q_ets = vt_ms[so];
        d3q_eprov = D3qEProv.Real;
    }
    d3q_estep = pp_tsstep;
    d3q_eview = view;
    d3q_eep = vt_ctx_epoch;
    d3q_epv = vt_ctx_pview;
    let now = vt_now_ms();
    d3q_edue = wadd(now, vg_pace_wait(out, sk_now_ms()));
    d3q_etry = 0;
    d3q_ej = D3qEj.Armed;
    if d3q_edue > wadd(now, d3q_elead) || mp_live == 0 || d3b_v[1] == 0 {
        return 0;
    }
    let nsel = pr_nsel;
    let gas = pr_gas;
    let ms = pr_ms;
    let msel = pr_ms_sel;
    let mex = pr_ms_exec;
    let cap = pr_selcap;
    let pre = pr_pre;
    let code = vt_propose_code;
    let g = 0;
    while g < PR_G_N && g < 8 fuel 8 {
        d3q_estg[g] = pr_stg[g];
        g = g + 1;
    }
    d3q_etry = now;
    let ok = d3q_epost();
    pr_nsel = nsel;
    pr_gas = gas;
    pr_ms = ms;
    pr_ms_sel = msel;
    pr_ms_exec = mex;
    pr_selcap = cap;
    pr_pre = pre;
    vt_propose_code = code;
    g = 0;
    while g < PR_G_N && g < 8 fuel 8 {
        pr_stg[g] = d3q_estg[g];
        g = g + 1;
    }
    let s = vt_find(out);
    if s < VT_N {
        pp_xbuf(vt_raw[s], vt_len[s]);
    }
    return ok;
}

// pp_xbuild's step for a posted job: its block open on the parent with
// the worker's writes (the state root left to pp_post), else the job's
// failure with the state rewound.
fn d3q_pp_build(b: Selected, view: View) -> PpErr {
    d3q_pj = D3qPj.No;
    let h = pr_fxm();
    let w = vt_build_ms;
    if w == 0 {
        w = 30000;
    }
    let tw = r3s_now();
    d3q_age = wsub(tw, d3q_pw0) / 1000;
    let st = ovl_pw_wait(wadd(wadd(pr_fx_t0, w), PR_FX_WAIT_MS));
    let wt = wsub(r3s_now(), tw) / 1000;
    pr_fx_reap(st);
    if st != 2 {
        let e = PpErr.Exec;
        let why = 0;
        if st == 3 {
            ovl_pw_failed();                   // (d3q_failed: a refused replica resyncs)
            why = d3q_lastwhy();
        }
        d3q_px_line(st, why, 0, wt);
        if why == 9 {
            e = PpErr.None;
        }
        if why == 11 {
            e = PpErr.Bh;
        }
        d3q_pipe(0, 0);
        vt_rewind();
        return e;
    }
    let t0 = r3s_now();
    let ok = ovl_pw_take(bufaddr(d3q_ppar));
    d3q_pipe(0, 0);
    if ok != 1 {
        d3q_px_line(st, 0, d3b_tkw, wt);
        state_abort();
        vt_rewind();
        return PpErr.Exec;
    }
    // the roots the worker computed (a deadline cut's transactions root is
    // the take's: pr_root over the executed prefix), its gas and receipts
    let cut = load64(h + D3B_CUT);
    if cut == 0 {
        mem_copy(bufaddr(pr_txroot), h + D3B_TR, 32);
    } else {
        vt_n_build_cut = wadd(vt_n_build_cut, cut);
    }
    mem_copy(bufaddr(pr_rr), h + D3B_RR, 32);
    mem_copy(bufaddr(pr_bl), h + D3B_BL, 256);
    hd_zero(bufaddr(pr_sr), 32);
    pr_gas = load64(h + D3B_GAS);
    pr_b_ts = d3b_v[8];
    pr_skipped = 0;
    pr_ms_sel = load64(h + 72);
    pr_ms_exec = load64(h + 80);
    imp_kept_over = 1;
    if load64(h + PR_FX_RX) != 0 {
        store64(bufaddr(d3q_rxk), pr_fx_gen);
        if vt_rx_take(bufaddr(d3q_rxk), h, PR_FX_SZ, PR_FX_RX) == 1 {
            // loaded where pp_post's vt_rx_save keeps them under the
            // block's digest: the entry vt_rx_take kept under the job's key
            // is given back (the ring holds VT_RXN)
            imp_kept_over = 0;
            let e = (vt_rx_next + VT_RXN - 1) % VT_RXN;
            vt_rx_ok[e] = 0;
            vt_rx_next = e;
        }
    }
    d3q_ntake = wadd(d3q_ntake, 1);
    d3q_ejob(wsub(load64(h + D3B_TE), load64(h + D3B_TP)) / 1000000);   // TL_D3_PWE's lead (node/state_disk3_pws.tl)
    d3q_pp_line(wt, wsub(r3s_now(), t0) / 1000);
    return PpErr.Ok;
}

var d3q_k0: [u8; 8] = "n";
var d3q_k1: [u8; 8] = "sel";
var d3q_k2: [u8; 8] = "post_us";
var d3q_k3: [u8; 8] = "job_us";
var d3q_k4: [u8; 8] = "wait_us";
var d3q_k5: [u8; 8] = "take_us";
var d3q_k6: [u8; 8] = "apply_us";
var d3q_k7: [u8; 8] = "wsel_us";
var d3q_k8: [u8; 8] = "posted";
var d3q_k9: [u8; 8] = "taken";
var d3q_k10: [u8; 8] = "refused";
var d3q_k11: [u8; 8] = "resync";
var d3q_k12: [u8; 8] = "mismatch";
var d3q_k13: [u8; 8] = "ckbad";
var d3q_k14: [u8; 8] = "early";
var d3q_k15: [u8; 8] = "age_us";
var d3q_k16: [u8; 8] = "eposted";
var d3q_k17: [u8; 8] = "etaken";

// " k=v" (k: an 8-byte key, 0-padded).
@span(k, 8) fn d3q_pp_kv(k: u64, v: u64) -> u64 {
    put(' ');
    let i = 0;
    while i < 8 fuel 8 {
        let c = load8(k + i);
        if c == 0 {
            break;
        }
        put(c);
        i = i + 1;
    }
    put('=');
    put_num(v);
    return 0;
}

var d3q_k18: [u8; 8] = "st";
var d3q_k19: [u8; 8] = "why";
var d3q_k20: [u8; 8] = "tk";
var d3q_k21: [u8; 8] = "cut";

// The PQX line of a job not taken (st: the take's wait's state, 2 built,
// 3 failed, 1 not done by the deadline; why: the worker's D3B_WHY or a
// selecting job's code when it failed; tk: the take's refusal,
// node/state_disk3_fx.tl d3b_tkw; wt: L's wait us).
fn d3q_px_line(st: u64, why: u64, tk: u64, wt: u64) -> u64 {
    let h = pr_fxm();
    put('P');
    put('Q');
    put('X');
    put(' ');
    put_num(wadd(imp_p_number, 1));
    d3q_pp_kv(bufaddr(d3q_k18), st);
    d3q_pp_kv(bufaddr(d3q_k19), why);
    d3q_pp_kv(bufaddr(d3q_k20), tk);
    d3q_pp_kv(bufaddr(d3q_k0), d3b_v[7]);
    d3q_pp_kv(bufaddr(d3q_k21), load64(h + D3B_CUT));
    d3q_pp_kv(bufaddr(d3q_k3), wsub(load64(h + D3B_TE), load64(h + D3B_TG)) / 1000);
    d3q_pp_kv(bufaddr(d3q_k4), wt);
    d3q_pp_kv(bufaddr(d3q_k14), d3q_eu);
    d3q_pp_kv(bufaddr(d3q_k15), d3q_age);
    put(10);
    return 0;
}

// The PQ line of a taken job (wt: L's wait us, tk: its take us).
fn d3q_pp_line(wt: u64, tk: u64) -> u64 {
    let h = pr_fxm();
    put('P');
    put('Q');
    put(' ');
    put_num(wadd(imp_p_number, 1));
    d3q_pp_kv(bufaddr(d3q_k0), pr_nsel);
    d3q_pp_kv(bufaddr(d3q_k1), d3q_wsel());
    d3q_pp_kv(bufaddr(d3q_k2), d3q_ppus);
    d3q_pp_kv(bufaddr(d3q_k3), wsub(load64(h + D3B_TE), load64(h + D3B_TG)) / 1000);
    d3q_pp_kv(bufaddr(d3q_k4), wt);
    d3q_pp_kv(bufaddr(d3q_k5), tk);
    let ap = 0;
    let ws = 0;
    if d3q_wsel() == 1 {
        ap = load64(d3q_m() + D3Q_WAUS);
        ws = load64(d3q_m() + D3Q_WSUS);
    }
    d3q_pp_kv(bufaddr(d3q_k6), ap);
    d3q_pp_kv(bufaddr(d3q_k7), ws);
    d3q_pp_kv(bufaddr(d3q_k8), d3q_npost);
    d3q_pp_kv(bufaddr(d3q_k9), d3q_ntake);
    d3q_pp_kv(bufaddr(d3q_k10), d3q_stat(4));
    d3q_pp_kv(bufaddr(d3q_k11), d3q_stat(2));
    d3q_pp_kv(bufaddr(d3q_k12), d3q_stat(5));
    d3q_pp_kv(bufaddr(d3q_k13), d3q_stat(6));
    d3q_pp_kv(bufaddr(d3q_k14), d3q_eu);
    d3q_pp_kv(bufaddr(d3q_k15), d3q_age);
    d3q_pp_kv(bufaddr(d3q_k16), d3q_nearly);
    d3q_pp_kv(bufaddr(d3q_k17), d3q_neuse);
    put(10);
    return 0;
}
