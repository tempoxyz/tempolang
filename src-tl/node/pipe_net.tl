// node/pipe.tl's networked deferred root, the validator's half
// (TL_PIPE_NET=1 with TL_PIPE=1, more than one validator; docs/engine/disk3.md
// section 10.1). scripts/node-devnet/build-validator.sh links it after
// node/pipe_glue.tl in a PIPE_PROPOSE=1 validator; node/val_glue_prop.tl and
// xe/xe_glue.tl define both functions as the plain verification's
// (vgl_verify_want 0, vgl_verify_root the voter's verdict).

@deterministic;

// ---- TL_PIPE_NET=1: the verifier's root under the next block's execution ----
// node/pipe.tl's networked deferred root. node_verify asks vgl_verify_want
// before it verifies a peer's block: 1 when this validator would build the
// next view's block on it now (it leads that view or its leader is not
// known yet, speculative builds are on and fed, no epoch boundary, its
// dealer log or outcome near, and its builds run on this thread: disk3, or
// r3's roots; TL_PIPE_NET=2 everywhere, for the in-memory tests). The
// voter then leaves the block's state root posted, not compared
// (node/voter.tl vt_vr_want, node/import.tl imp_v_post), and
// vgl_verify_root gives the verdict: with the cadence's build time come
// and the store's deferral taken, the block sealed under its digest, the
// next one executed on it and parked (node/pipe.tl ppn_build), then the
// root taken and compared; else the root now, as vt_apply takes it. Each
// call prints
//   PN <view> <number> go=<1: the root under the next block's execution,
//     0: at once> ok=<the verdict> nt=<the parked block's transactions, 0
//     none> why=<none parked: node/pipe.tl PP_W_*, 6 nothing to select> pre_ms=<its selection and execution> wait_us=<the root's wait
//     after it> v_us=<this call> go_n= now_n= built= used= bad=
//     (node/pipe.tl ppn_n_* totals)
var ppg_n1: [u8; 8] = "go";
var ppg_n2: [u8; 8] = "ok";
var ppg_n3: [u8; 8] = "pre_ms";
var ppg_n4: [u8; 8] = "wait_us";
var ppg_n5: [u8; 8] = "v_us";
var ppg_n6: [u8; 8] = "go_n";
var ppg_n7: [u8; 8] = "now_n";
var ppg_n8: [u8; 8] = "built";
var ppg_n9: [u8; 8] = "used";
var ppg_n10: [u8; 8] = "bad";
var ppg_n11: [u8; 8] = "nt";

@span(parent, 32, digest, 32) fn vgl_verify_want(parent: u64, digest: u64) -> u64 {
    pp_init();
    if pp_on == 0 || ppn_on == 0 {
        return 0;
    }
    let s = vt_find(digest);
    if s >= VT_N || vt_st[s] == VtSt.Valid || vtx_ovl_has(digest) == 1 {
        return 0;
    }
    // a block that executes: a parked one's chance went with its view
    pp_flush();
    let nv = vd_n;
    if nv <= 1 || vt_self_check != 0 {
        return 0;
    }
    if ppn_on == 1 && if_par_veto == 0 && if_root_here == 0 {
        return 0;
    }
    if vg_spec == 0 || vg_inrun == 0 || vg_spec_fed() == 0 || pr_ready == 0 {
        return 0;
    }
    let v = sx_hook_view;
    if v >= U64_ALL - 1 {
        return 0;
    }
    if vg_other_leads(v + 1) == 1 {
        return 0;
    }
    if ep_len != 0 {
        let ph = vg_height(digest);
        if ph >= U64_ALL - 2 {
            return 0;
        }
        if ph + 2 >= ep_last(sx_hook_epoch) || vg_can_log(sx_hook_epoch, ph + 1) == 1 {
            return 0;
        }
    }
    return 1;
}

// Block digest's verdict, its state root posted and not compared (r: the
// voter's verdict without it, 1). 1 when its root is its header's.
@span(parent, 32, digest, 32) fn vgl_verify_root(parent: u64, digest: u64, r: u64) -> u64 {
    let t0 = imp_now_us();
    vt_vr_built = 0;
    let s = vt_find(digest);
    if r != 1 || s >= VT_N || vt_ds != 1 || mem_eq(bufaddr(vt_ds_d), digest, 32) == 0 {
        // its root unchecked, the block no longer open: never a vote
        if s < VT_N {
            vt_mark_bad(s);
        }
        ppn_n_bad = wadd(ppn_n_bad, 1);
        return 0;
    }
    let num = vt_num[s];
    let view = sx_hook_view;
    let now = sk_now_ms();
    let go = 1;
    if vg_pace_wait(digest, now) > 0 {
        go = 0;
    }
    if go == 1 {
        if pp_st_defer(num) != 0 {
            go = 0;
        }
    }
    let ok = 0;
    ppn_l_nt = 0;
    ppn_l_pre = 0;
    ppn_l_wait = 0;
    pp_why = 0;
    if go == 0 {
        // the root now, the block still open (vt_settle seals it later)
        ppn_n_now = wadd(ppn_n_now, 1);
        if pp_xroot(bufaddr(ppn_rt)) == 0 && ppn_same(bufaddr(imp_v_hroot)) == 1 {
            ok = 1;
        } else {
            vt_ds = 0;
            vt_rewind();
        }
    } else {
        ppn_n_go = wadd(ppn_n_go, 1);
        vt_settle(VtSite.Verify);     // its receipts kept, its overlay sealed under its digest, rewound
        if vtx_ovl_has(digest) != 1 {
            pp_st_drop(num);
        } else {
            // the next view's build context, as node/val_glue.tl vg_spec_run sets it
            let co = vt_ctx_on;
            vt_ctx_on = 0;
            vt_extra_n = 0;
            vt_ctx_epoch = sx_hook_epoch;
            vt_ctx_pview = view;
            sx_participant_pk(vd_me, vgc_v32(VT_N + 1));
            vt_build_ms = vg_build_ms;
            vt_sel_ms = vg_sel_ms;
            mp_poll(now);
            spv_drain();
            ok = ppn_build(num, digest, view, now, bufaddr(imp_v_hroot));
            vt_ctx_on = co;
            vt_vr_built = ppn_built;
            if ok == 0 {
                vtx_ovl_drop(digest);
            }
        }
    }
    if ok == 0 {
        vt_mark_bad(s);
        vt_code[s] = ImpErr.StateRoot;
        vt_last_code = ImpErr.StateRoot;
        vt_n_valid = wsub(vt_n_valid, 1);
        vt_n_invalid = wadd(vt_n_invalid, 1);
    }
    put('P');
    put('N');
    put(' ');
    put_num(view);
    put(' ');
    put_num(num);
    vg_kv(bufaddr(ppg_n1), 8, go);
    vg_kv(bufaddr(ppg_n2), 8, ok);
    vg_kv(bufaddr(ppg_n11), 8, ppn_l_nt);
    vg_kv(bufaddr(ppg_k13), 8, pp_why);
    vg_kv(bufaddr(ppg_n3), 8, ppn_l_pre);
    vg_kv(bufaddr(ppg_n4), 8, ppn_l_wait);
    vg_kv(bufaddr(ppg_n5), 8, wsub(imp_now_us(), t0));
    vg_kv(bufaddr(ppg_n6), 8, ppn_n_go);
    vg_kv(bufaddr(ppg_n7), 8, ppn_n_now);
    vg_kv(bufaddr(ppg_n8), 8, ppn_n_built);
    vg_kv(bufaddr(ppg_n9), 8, ppn_n_used);
    vg_kv(bufaddr(ppg_n10), 8, ppn_n_bad);
    put(10);
    return ok;
}
