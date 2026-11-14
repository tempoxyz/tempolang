// debug_traceCall and trace_call on the follower (node/rpc_trace.tl's
// dispatch): the request is prepared as eth_call prepares it
// (node/rpc_call.tl rc_prepare: its checks, errors and gas limit) and run
// once at the head with tl-exec's tracer on (rc_tr: rc_exec calls
// rc_tr_begin before the run and rc_tr_done once it ran, before the block
// is dropped), and the result is written by the same builders as a replayed
// transaction's (callTracer, prestateTracer, 4byteTracer, noopTracer, the
// struct logger; trace_call's trace, stateDiff and vmTrace), as reth's
// debug_trace_call and trace_call write them.
//   debug_traceCall [call, block, opts]   (opts.stateOverrides, blockOverrides)
//   trace_call      [call, types, block, stateOverrides, blockOverrides]
// The follower keeps the head state only: another block answers
// "historical state unavailable" (eth_call's answer), an unknown one
// reth's not-found error.

var rn_dtCall: [u8; 16] = "debug_traceCall";
var rn_trCall: [u8; 16] = "trace_call";

// node/rpc_call.tl's hooks around a traced run.
fn rc_tr_begin() -> u64 {
    trp_init();
    let tm = tp_miss;
    tp_miss = 0;
    sx_reset();
    tp_miss = tm;
    tr_begin();
    tr_on = 1;
    tr_st_vm = 0;
    if trq_t == TRQ_STRUCT {
        tr_steps_init();
        ev_trace = 3;
    }
    if trq_t == TRQ_PARITY && rpt_vm == 1 {
        tr_steps_init();
        tr_st_vm = 1;
        tr_st_stack = 0;
        tr_st_mem = 0;
        tr_st_rd = 0;
        ev_trace = 3;
    }
    return 0;
}

fn rc_tr_done(t: u64) -> u64 {
    trp_t = t;
    trp_e = 0;
    return trf_result();
}

// The block of param i (absent or null: latest) must be the head: 0, or 1
// with the error set (nf 0: debug's "block <id> not found", 1: trace's
// "block not found: <id>").
fn trc_block(i: u64, nf: u64) -> u64 {
    if rs_have == 0 {
        return rpc_fail(1, 32000, rm_nostate);
    }
    if i >= rpc_np || (rpc_pl[i] == 4 && load8(rpc_pa[i]) == 'n') {
        return 0;
    }
    let s = rpc_sel_tag(rpc_pa[i], rpc_pl[i]);
    if rpc_bad == 1 {
        return rpc_inv();
    }
    if rpc_sel_pend == 1 {
        return 0;
    }
    if s == RS_NONE {
        return trc_nf(nf);
    }
    if rpc_sel_num != rs_head {
        return rpc_fail(1, 32000, rm_hist);
    }
    return 0;
}

// reth's not-found error of the block rpc_sel_tag selected: debug's
// "block <id> not found" (-32000), trace's "block not found: <id>" (-32001),
// the id a number as a quantity or "[hash ]0x<hash>".
var rm_trc_nf1: [u8; 8] = "block ";
var rm_trc_nf2: [u8; 16] = " not found";
var rm_trc_nf3: [u8; 24] = "block not found: ";
var rm_trc_hash: [u8; 8] = "hash ";
fn trc_nf(nf: u64) -> u64 {
    let b = rpc_emsg;
    let n = 0;
    if nf == 1 {
        mem_copy(b, bufaddr(rm_trc_nf3), 17);
        n = 17;
        if rpc_sel_hash == 1 {
            mem_copy(b + n, bufaddr(rm_trc_hash), 5);
            n = n + 5;
        }
    } else {
        mem_copy(b, bufaddr(rm_trc_nf1), 6);
        n = 6;
    }
    store8(b + n, '0');
    store8(b + n + 1, 'x');
    n = n + 2;
    if rpc_sel_hash == 1 {
        let k = 0;
        while k < 32 fuel 32 {
            store8(b + n, trf_nib(load8(rs_tmp + k) >> 4));
            store8(b + n + 1, trf_nib(load8(rs_tmp + k) & 15));
            n = n + 2;
            k = k + 1;
        }
    } else {
        let v = rpc_sel_num;
        let d = 16;
        while d > 1 && ((v >> (4 * (d - 1))) & 15) == 0 fuel 16 {
            d = d - 1;
        }
        while d > 0 fuel 16 {
            store8(b + n, trf_nib((v >> (4 * (d - 1))) & 15));
            n = n + 1;
            d = d - 1;
        }
    }
    if nf == 1 {
        return rpc_fail_buf(1, 32001, b, n);
    }
    mem_copy(b + n, bufaddr(rm_trc_nf2), 10);
    return rpc_fail_buf(1, 32000, b, n + 10);
}

// "Invalid params" with jsonrpsee's "No more params" (a required param absent).
fn trc_no_more() -> u64 {
    return flt_no_more();
}

// Runs the prepared request traced; its result is written, or the error set.
fn trc_run() -> u64 {
    rc_tr = 1;
    let k = rc_exec(rc_gl);
    rc_tr = 0;
    if k == RC_INVALID {
        return rc_fail_invalid();
    }
    if k == RC_NA {
        return rpc_fail(1, 32603, rc_m_na);
    }
    return 0;
}

// The options' stateOverrides and blockOverrides (node/rpc_override.tl)
// apply as eth_call's; txIndex is refused rather than answered without it.
var rk_stateOv: [u8; 16] = "stateOverrides";
var rk_blockOv: [u8; 16] = "blockOverrides";
var rk_txIndex: [u8; 8] = "txIndex";
var rm_trc_ov: [u8; 32] = "txIndex is not supported";
fn trc_has(o: u64, oe: u64, k: u64) -> u64 {
    return rq_get(o, oe, k) == 1 && (rq_vn != 4 || load8(rq_vo) != 'n');
}

fn m_trace_call() -> u64 {
    if rpc_np < 1 {
        return trc_no_more();
    }
    if rpc_pl[0] == 0 || load8(rpc_pa[0]) != '{' {
        return rpc_inv();
    }
    if rpc_np > 2 && rpc_pl[2] > 0 && load8(rpc_pa[2]) == '{' {
        let o = rpc_pa[2];
        let oe = o + rpc_pl[2];
        if trc_has(o, oe, rk_stateOv) && ro_parse_state(rq_vo, rq_vn, o) != 0 {
            return 1;
        }
        if trc_has(o, oe, rk_blockOv) && ro_parse_block(rq_vo, rq_vn, o) != 0 {
            return 1;
        }
        if trc_has(o, oe, rk_txIndex) {
            return rpc_fail(1, 32602, rm_trc_ov);
        }
    }
    trq_parse(2);
    trl_parse(2);
    if trc_block(1, 0) != 0 {
        return 1;
    }
    if rc_prepare(rpc_pa[0], rpc_pa[0] + rpc_pl[0]) != 0 {
        return 1;
    }
    if trq_t == TRQ_BAD {
        return rpc_fail(1, 32603, rm_tracer);
    }
    if trq_cfg_bad == 1 {
        return rpc_fail(1, 32602, rm_tracer_cfg);
    }
    return trc_run();
}

fn m_ptrace_call() -> u64 {
    if rpc_np < 2 {
        return trc_no_more();
    }
    if rpc_pl[0] == 0 || load8(rpc_pa[0]) != '{' {
        return rpc_inv();
    }
    rpt_reset();
    rpt_mode = 0;
    if rpt_types_parse(1) != 0 {
        return rpc_inv();
    }
    if rpc_np > 3 && ro_parse_state(rpc_pa[3], rpc_pl[3], rpc_pa[3]) != 0 {
        return 1;
    }
    if rpc_np > 4 && ro_parse_block(rpc_pa[4], rpc_pl[4], rpc_pa[4]) != 0 {
        return 1;
    }
    if trc_block(2, 1) != 0 {
        return 1;
    }
    if rc_prepare(rpc_pa[0], rpc_pa[0] + rpc_pl[0]) != 0 {
        return 1;
    }
    trp_pmode = 2;
    return trc_run();
}

fn rpc_tcall_dispatch(m: u64, mn: u64) -> u64 {
    if rq_eq(m, mn, rn_dtCall) == 1 { rpc_extra_ret = m_trace_call(); return 1; }
    if rq_eq(m, mn, rn_trCall) == 1 { rpc_extra_ret = m_ptrace_call(); return 1; }
    return 0;
}
