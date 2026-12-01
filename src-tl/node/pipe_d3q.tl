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
//     job_us= (pickup to done) wait_us= (L's wait for it) take_us=
//     apply_us= wsel_us= (the worker's pool apply and selection)
//     posted= taken= refused= resync= mismatch= ckbad= (totals)

@deterministic;

enum D3qPj {
    No,
    Posted,
}
var d3q_pj: D3qPj;                    // the block pp_exec executes is a worker job
var d3q_ppar: [u8; 32];               // its parent
var d3q_rxk: [u8; 32];                // its receipts' key until pp_post keeps them
var d3q_pw0: u64;                     // L's wait's start (r3s_now)
var d3q_ppus: u64;                    // the job's post us
var d3q_npost: u64;                   // jobs posted
var d3q_ntake: u64;                   // jobs taken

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
    if ovl_pw_on() == 1 && d3b_v[1] != 0 {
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
        let prov = 0;
        if imp_b_preal == 0 {
            prov = 1;
        }
        d3q_pipe(1, prov);
        let t0 = r3s_now();
        if ovl_pw_post(parent, view, ts_ms) == 1 {
            mem_copy(bufaddr(d3q_ppar), parent, 32);
            d3q_pj = D3qPj.Posted;
            d3q_pw0 = r3s_now();
            d3q_ppus = wsub(d3q_pw0, t0) / 1000;
            d3q_npost = wadd(d3q_npost, 1);
            pr_fee_own(ts_ms, 0);           // (pp_xbuild's @after: on every path; the post resolved it)
            return 1;
        }
        d3q_pipe(0, 0);
    }
    return pr_begin(parent, view, ts_ms);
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
    let st = ovl_pw_wait(wadd(wadd(pr_fx_t0, w), PR_FX_WAIT_MS));
    let wt = wsub(r3s_now(), d3q_pw0) / 1000;
    pr_fx_reap(st);
    if st != 2 {
        let e = PpErr.Exec;
        let why = 0;
        if st == 3 {
            ovl_pw_failed();                   // (d3q_failed: a refused replica resyncs)
            why = d3q_lastwhy();
        }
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
    put(10);
    return 0;
}
