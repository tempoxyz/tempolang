// debug_trace* on the follower (node/rpc.tl dispatch): every block the RPC
// keeps can be re-executed over the state its import read
// (node/rpc_trace_state.tl's capture), with tl-exec's tracer
// (exec/trace.tl) on for the traced transactions, and the result written
// as reth's debug API writes it (revm-inspectors' geth builders):
//   debug_traceTransaction [hash, opts]
//   debug_traceBlockByNumber [tag | number, opts], debug_traceBlockByHash
//                 [hash, opts]: [{"result": .., "txHash": ..}, ...]
// opts.tracer: callTracer (tracerConfig withLog, onlyTopCall),
// prestateTracer (diffMode, disableCode, disableStorage), 4byteTracer,
// noopTracer.
//
// A replay runs the block's transactions in order from the block's first
// one, each on a fresh tl-exec state cache (so the state.tl entries at its
// end are exactly what it loaded, as revm's per-transaction state), checks
// each transaction's status and gas against the receipt the import kept,
// and answers "historical state unavailable" when the block's records are
// gone or a read missed them.

var rn_dtTx: [u8; 24] = "debug_traceTransaction";
var rn_dtNum: [u8; 32] = "debug_traceBlockByNumber";
var rn_dtHash: [u8; 32] = "debug_traceBlockByHash";
var rk_tracer: [u8; 8] = "tracer";
var rk_tracerConfig: [u8; 16] = "tracerConfig";
var rk_withLog: [u8; 8] = "withLog";
var rk_onlyTopCall: [u8; 16] = "onlyTopCall";
var rk_diffMode: [u8; 16] = "diffMode";
var rk_disableCode: [u8; 16] = "disableCode";
var rk_disableStorage: [u8; 16] = "disableStorage";
var rt_call: [u8; 16] = "callTracer";
var rt_pre: [u8; 16] = "prestateTracer";
var rt_4b: [u8; 16] = "4byteTracer";
var rt_noop: [u8; 16] = "noopTracer";
var rk_txHash: [u8; 8] = "txHash";
var rk_gas: [u8; 4] = "gas";
var rk_input: [u8; 8] = "input";
var rk_output: [u8; 8] = "output";
var rk_value: [u8; 8] = "value";
var rk_calls: [u8; 8] = "calls";
var rk_error2: [u8; 8] = "error";
var rk_revertReason: [u8; 16] = "revertReason";
var rk_position: [u8; 16] = "position";
var rk_data2: [u8; 8] = "data";
var rk_balance: [u8; 8] = "balance";
var rk_tcode: [u8; 8] = "code";
var rk_storage: [u8; 8] = "storage";
var rk_pre: [u8; 4] = "pre";
var rk_post: [u8; 8] = "post";
var rm_txnf: [u8; 24] = "transaction not found";
var rm_genesis: [u8; 32] = "genesis is not traceable";
var rm_block: [u8; 8] = "block ";
var rm_notfound: [u8; 16] = " not found";
var rm_mismatch: [u8; 40] = "replay differs from the imported block";
var rm_tracer: [u8; 32] = "JS Tracer is not enabled";  // any other tracer name (-32603)
// '|'-separated tables (trs_nth): frame kinds (TraceKind), geth error strings
// (Halt), geth panic strings (by trp_panic's index)
var rtk_names: [u8; TraceKind] = {
    TraceKind.Call => "CALL",
    TraceKind.StaticCall => "STATICCALL",
    TraceKind.DelegateCall => "DELEGATECALL",
    TraceKind.CallCode => "CALLCODE",
    TraceKind.Create => "CREATE",
    TraceKind.Create2 => "CREATE2",
    TraceKind.SelfDestruct => "SELFDESTRUCT",
};
var rte_msgs: [u8; Halt] = {
    Halt.None => "",
    Halt.Revert => "execution reverted",
    Halt.OutOfGas => "out of gas",
    Halt.OpcodeNotFound => "invalid opcode",
    Halt.InvalidFE => "invalid opcode: INVALID",
    Halt.StackUnderflow => "stack underflow",
    Halt.StackOverflow => "Out of stack",
    Halt.InvalidJump => "invalid jump destination",
    Halt.StaticChange => "write protection",
    Halt.CodeSizeLimit => "max code size exceeded",
    Halt.StartsWithEF => "invalid code: must not begin with 0xef",
    Halt.Collision => "contract address collision",
    Halt.CallTooDeep => "max call depth exceeded",
    Halt.OutOfFunds => "insufficient balance for transfer",
    Halt.OutOfOffset => "return data out of bounds",
    Halt.NonceOverflow => "nonce uint64 overflow",
};
var rtp_msgs: [u8; 400] = "generic panic|assert(false)|arithmetic underflow or overflow|division or modulo by zero|enum overflow|invalid encoded storage byte array accessed|out-of-bounds array access; popping on an empty array|out-of-bounds access of an array or bytesN|out of memory|uninitialized function|";
var rtp_unknown: [u8; 24] = "unknown panic code: 0x";

const TRQ_STRUCT = 0;
const TRQ_CALL = 1;
const TRQ_PRE = 2;
const TRQ_4B = 3;
const TRQ_NOOP = 4;
const TRQ_PARITY = 5;           // trace_* (node/rpc_trace_parity.tl)
const TRQ_BAD = 9;

var trq_t: u64;
var trq_log: u64;
var trq_top: u64;
var trq_diff: u64;
var trq_nocode: u64;
var trq_nost: u64;
var trp_env: [u8; 256];
var trp_bh: u64;                // 256 x 32 saved BLOCKHASH ring
var trp_bhn: [u64; 256];
var trp_t: u64;                 // the traced tx's codec slot
var trp_e: u64;                 // its RS_TX entry
var trp_idx: u64;               // scratch index arrays
var trp_idx2: u64;
var trp_w: u64;                 // scratch

fn trp_init() -> u64 {
    if trp_bh == 0 {
        trp_bh = arena_alloc(256 * 32);
        trp_idx = mmap(8 * 524288);
        trp_idx2 = mmap(8 * 524288);
        trp_w = arena_alloc(256);
    }
    return 0;
}

// Writes the '|'-separated string k of tab as a JSON string.
fn trs_nth(tab: u64, k: u64) -> u64 {
    let p = tab;
    let i = 0;
    while i < k fuel 64 {
        while load8(p) != '|' fuel 256 {
            p = p + 1;
        }
        p = p + 1;
        i = i + 1;
    }
    let n = 0;
    while load8(p + n) != '|' fuel 256 {
        n = n + 1;
    }
    return rj_str(p, n);
}

// Index of a panic code in rtp_msgs, 10 when unknown.
@total fn trp_panic(c: u64) -> u64 {
    if c == 0x00 { return 0; }
    if c == 0x01 { return 1; }
    if c == 0x11 { return 2; }
    if c == 0x12 { return 3; }
    if c == 0x21 { return 4; }
    if c == 0x22 { return 5; }
    if c == 0x31 { return 6; }
    if c == 0x32 { return 7; }
    if c == 0x41 { return 8; }
    if c == 0x51 { return 9; }
    return 10;
}

@total @span(a, n) fn rq_true(a: u64, n: u64) -> u64 {
    return n == 4 && load8(a) == 't';
}

// A tracer config flag: 1 for true; a value other than true, false or null
// makes the config invalid (trq_cfg_bad, reth's "invalid tracer config").
var trq_cfg_bad: u64;
var rm_tracer_cfg: [u8; 24] = "invalid tracer config";
@total @span(a, n) fn trq_flag(a: u64, n: u64) -> u64 {
    let b = (n == 4 && load8(a) == 't') || (n == 5 && load8(a) == 'f') || (n == 4 && load8(a) == 'n');
    if b == 0 {
        trq_cfg_bad = 1;
    }
    return rq_true(a, n);
}

// Reads the options object (param i, when given).
fn trq_parse(i: u64) -> u64 {
    trq_t = TRQ_STRUCT;
    trq_log = 0;
    trq_top = 0;
    trq_diff = 0;
    trq_nocode = 0;
    trq_nost = 0;
    trq_cfg_bad = 0;
    if i >= rpc_np {
        return 0;
    }
    let o = rpc_pa[i];
    let oe = o + rpc_pl[i];
    if rpc_pl[i] == 0 || load8(o) != '{' {
        return 0;
    }
    if rq_get(o, oe, rk_tracer) == 1 {
        if rq_is_str(rq_vo, rq_vn, rt_call) == 1 {
            trq_t = TRQ_CALL;
        } else if rq_is_str(rq_vo, rq_vn, rt_pre) == 1 {
            trq_t = TRQ_PRE;
        } else if rq_is_str(rq_vo, rq_vn, rt_4b) == 1 {
            trq_t = TRQ_4B;
        } else if rq_is_str(rq_vo, rq_vn, rt_noop) == 1 {
            trq_t = TRQ_NOOP;
        } else {
            trq_t = TRQ_BAD;
        }
    }
    if rq_get(o, oe, rk_tracerConfig) == 1 && rq_vn > 0 && load8(rq_vo) == '{' {
        let c = rq_vo;
        let ce = rq_vo + rq_vn;
        let cl = trq_t == TRQ_CALL;
        let pr = trq_t == TRQ_PRE;
        if cl && rq_get(c, ce, rk_withLog) == 1 { trq_log = trq_flag(rq_vo, rq_vn); }
        if cl && rq_get(c, ce, rk_onlyTopCall) == 1 { trq_top = trq_flag(rq_vo, rq_vn); }
        if pr && rq_get(c, ce, rk_diffMode) == 1 { trq_diff = trq_flag(rq_vo, rq_vn); }
        if pr && rq_get(c, ce, rk_disableCode) == 1 { trq_nocode = trq_flag(rq_vo, rq_vn); }
        if pr && rq_get(c, ce, rk_disableStorage) == 1 { trq_nost = trq_flag(rq_vo, rq_vn); }
    }
    return 0;
}

// ---- replay --------------------------------------------------------------------

// Replays block slot s (decoded: rpc_open) through tx last, tracing tx want
// (RS_NONE: each one), writing each traced result (block 1: an array of
// {"result": .., "txHash": ..}; 2: each into the caller's open array). 0,
// or 1 with the error set.
fn trp_run(s: u64, last: u64, want: u64, block: u64) -> u64 {
    trp_init();
    let rec = rpc_rec;
    let num = load64(rec);
    let hdr = fld(rpc_root, 0);
    let txs = fld(rpc_root, B_TXS);
    if (load64(rec + 24) & RS_F_RCPT) == 0 || trs_load(num) != 0 {
        return rpc_fail(1, 32000, rm_hist);
    }
    // the env, the BLOCKHASH ring and the head's fork rule are the import's:
    // put them back afterwards
    mem_copy(bufaddr(trp_env), imp_env, BE_SIZE);
    let hf_save = if_state_hf;
    if if_bh == 0 {
        if_bh = arena_alloc(256 * 32);
    }
    mem_copy(trp_bh, if_bh, 256 * 32);
    let i = 0;
    while i < 256 fuel 256 {
        trp_bhn[i] = if_bh_num[i];
        i = i + 1;
    }
    if_bh_reset();
    let m = 0;
    if num > 256 {
        m = num - 256;
    }
    while m < num fuel 256 {
        let bs = rs_slot(m);
        if bs != RS_NONE {
            if_bh_put(m, rs_rec(bs) + 32);
        }
        m = m + 1;
    }
    let env = imp_block_env(hdr);
    trs_mode = 2;
    let err = 0;
    if exec_block_begin(env) != IF_OK {
        err = 1;
    }
    if block == 1 {
        rj_arr();
    }
    let k = 0;
    while err == 0 && k <= last && k < pl[txs] fuel IMP_MAX_TX {
        let t = pv[txs] + k;
        let e = rec + RS_HDR + k * RS_TX;
        if trc_idx_on == 1 && k == want {
            // debug_traceCall's txIndex: the call in the tx's place
            // (node/rpc_trace_call.tl)
            err = trc_idx_hook(env);
            break;
        }
        let tm = tp_miss;
        tp_miss = 0;
        sx_reset();
        tp_miss = tm;
        let on = want == RS_NONE || want == k;
        if on {
            tr_begin();
            tr_on = 1;
            tr_st_vm = 0;
            if trq_t == TRQ_STRUCT {
                tr_steps_init();
                ev_trace = 3;            // the struct logger's steps (node/rpc_trace_struct.tl)
            }
            if trq_t == TRQ_PARITY && rpt_vm == 1 {
                tr_steps_init();         // vmTrace (node/rpc_trace_parity.tl)
                tr_st_vm = 1;
                tr_st_stack = 0;
                tr_st_mem = 0;
                tr_st_rd = 0;
                ev_trace = 3;
            }
        }
        let r = IF_OK;
        if imp_is_system(t) == 1 {
            if_success = 1;
            if_gas_used = 0;
        } else {
            r = exec_tx(t, e, env);
        }
        tr_on = 0;
        ev_trace = 0;
        if r != IF_OK || trs_miss == 1 || if_bh_miss == 1 {
            err = 1;
        } else if if_success != load64(e + 88) || if_gas_used != load64(e + 104) {
            err = 2;
        } else if on {
            trp_t = t;
            trp_e = e;
            if block == 1 {
                rj_obj();
                rj_key(rk_result);
            }
            trf_result();
            if block == 1 {
                rj_key(rk_txHash);
                rj_hex(e + 32, 32);
                rj_end_obj();
            }
        }
        k = k + 1;
    }
    if block == 1 {
        rj_end_arr();
    }
    trs_mode = 0;
    mem_copy(imp_env, bufaddr(trp_env), BE_SIZE);
    if_state_hf = hf_save;
    mem_copy(if_bh, trp_bh, 256 * 32);
    i = 0;
    while i < 256 fuel 256 {
        if_bh_num[i] = trp_bhn[i];
        i = i + 1;
    }
    if_bh_miss = 0;
    if err == 3 {
        return 1;               // the hook's error, already set
    }
    if err == 1 {
        return rpc_fail(1, 32000, rm_hist);
    }
    if err == 2 {
        return rpc_fail(1, 32000, rm_mismatch);
    }
    return 0;
}

fn trf_result() -> u64 {
    if trq_t == TRQ_CALL {
        return trf_call_root();
    }
    if trq_t == TRQ_PRE {
        if trq_diff == 1 {
            return trf_diff();
        }
        return trf_prestate();
    }
    if trq_t == TRQ_4B {
        return trf_4byte();
    }
    if trq_t == TRQ_STRUCT {
        return trf_struct();
    }
    if trq_t == TRQ_PARITY {
        return trf_parity();
    }
    rj_obj();
    return rj_end_obj();
}

// ---- methods ---------------------------------------------------------------------

fn m_trace_tx() -> u64 {
    if rpc_np < 1 {
        return rpc_inv();
    }
    if rq_hex(rpc_pa[0], rpc_pl[0], rs_tmp, 32) != 32 {
        return rpc_inv();
    }
    let s = rs_tx_by_hash(rs_tmp);
    if s == RS_NONE {
        return rpc_fail(1, 32000, rm_txnf);
    }
    let k = rs_found_idx;
    trq_parse(1);
    trl_parse(1);
    if trq_t == TRQ_BAD {
        return rpc_fail(1, 32603, rm_tracer);
    }
    if trq_cfg_bad == 1 {
        return rpc_fail(1, 32602, rm_tracer_cfg);
    }
    rs_pool_mark();
    if rpc_open(s) == 0 {
        rs_pool_release();
        return rpc_fail(1, 32000, rm_txnf);
    }
    let r = trp_run(s, k, k, 0);
    rs_pool_release();
    return r;
}

// "block <param> not found"
fn trp_block_nf(i: u64) -> u64 {
    let p = rpc_pa[i];
    let n = rpc_pl[i];
    if n >= 2 && load8(p) == '"' {
        p = p + 1;
        n = n - 2;
    }
    let b = rpc_emsg;
    let j = 0;
    while j < 6 fuel 6 {
        store8(b + j, rm_block[j]);
        j = j + 1;
    }
    let q = 0;
    while q < n && q < 200 fuel 200 {
        store8(b + 6 + q, load8(p + q));
        q = q + 1;
    }
    j = 0;
    while j < 10 fuel 10 {
        store8(b + 6 + q + j, rm_notfound[j]);
        j = j + 1;
    }
    return rpc_fail_buf(1, 32000, b, 16 + q);
}

fn m_trace_block(by_hash: u64) -> u64 {
    if rpc_np < 1 {
        return rpc_inv();
    }
    let s = rpc_sel0(by_hash);
    if rpc_bad == 1 {
        return rpc_inv();
    }
    if s == RS_NONE {
        return trp_block_nf(0);
    }
    if load64(rs_rec(s)) == 0 {
        return rpc_fail(1, 32000, rm_genesis);
    }
    trq_parse(1);
    trl_parse(1);
    if trq_t == TRQ_BAD {
        return rpc_fail(1, 32603, rm_tracer);
    }
    if trq_cfg_bad == 1 {
        return rpc_fail(1, 32602, rm_tracer_cfg);
    }
    rs_pool_mark();
    if rpc_open(s) == 0 {
        rs_pool_release();
        return trp_block_nf(0);
    }
    let r = trp_run(s, RS_NONE - 1, RS_NONE, 1);
    rs_pool_release();
    return r;
}

@roots(report) fn rpc_trace_dispatch(m: u64, mn: u64) -> u64 {
    if rpc_ptrace_dispatch(m, mn) == 1 {
        return 1;
    }
    if rpc_tcall_dispatch(m, mn) == 1 {
        return 1;               // node/rpc_trace_call.tl
    }
    if rq_eq(m, mn, rn_dtTx) == 1 {
        rpc_extra_ret = m_trace_tx();
        return 1;
    }
    if rq_eq(m, mn, rn_dtNum) == 1 {
        rpc_extra_ret = m_trace_block(0);
        return 1;
    }
    if rq_eq(m, mn, rn_dtHash) == 1 {
        rpc_extra_ret = m_trace_block(1);
        return 1;
    }
    return 0;
}

// ---- callTracer ------------------------------------------------------------------

// The revert reason of an output (revm-inspectors maybe_revert_reason):
// Error(string) as its string, Panic(uint256) as geth names it; written
// with the key when there is one.
fn trf_revert_reason(p: u64, n: u64) -> u64 {
    if n < 4 {
        return 0;
    }
    let sel = (load8(p) << 24) | (load8(p + 1) << 16) | (load8(p + 2) << 8) | load8(p + 3);
    if sel == 0x08c379a0 && n >= 68 {
        let off = trf_be64(p + 4);
        if off == RS_NONE || off + 32 > n - 4 {
            return 0;
        }
        let len = trf_be64(p + 4 + off);
        if len == RS_NONE || len > n - 4 - off - 32 {
            return 0;
        }
        let a = p + 4 + off + 32;
        let nz = 0;
        let i = 0;
        while i < len fuel 268435456 {
            if load8(a + i) != 0 {
                nz = 1;
            }
            i = i + 1;
        }
        if nz == 0 {
            return 0;
        }
        rj_key(rk_revertReason);
        return rj_str(a, len);
    }
    if sel == 0x4e487b71 && n >= 36 {
        let c = trf_be64(p + 4);
        rj_key(rk_revertReason);
        let pk = trp_panic(c);
        if pk < 10 {
            return trs_nth(bufaddr(rtp_msgs), pk);
        }
        // unknown panic code: {:#x}
        let b = trp_w;
        let j = 0;
        while j < 22 fuel 22 {
            store8(b + j, rtp_unknown[j]);
            j = j + 1;
        }
        let w = p + 4;
        let q = 0;
        while q < 31 && load8(w + q) == 0 fuel 32 {
            q = q + 1;
        }
        let first = 1;
        while q < 32 fuel 32 {
            let x = load8(w + q);
            if first == 0 || x >= 16 {
                store8(b + j, trf_nib(x >> 4));
                j = j + 1;
            }
            store8(b + j, trf_nib(x & 15));
            j = j + 1;
            first = 0;
            q = q + 1;
        }
        return rj_str(b, j);
    }
    return 0;
}

@total @pre(d <= 15) fn trf_nib(d: u64) -> u64 {
    if d < 10 {
        return '0' + d;
    }
    return 'a' + d - 10;
}

// A 32-byte big-endian word as u64, RS_NONE when it does not fit.
fn trf_be64(p: u64) -> u64 {
    let i = 0;
    while i < 24 fuel 24 {
        if load8(p + i) != 0 {
            return RS_NONE;
        }
        i = i + 1;
    }
    let v = 0;
    while i < 32 fuel 8 {
        v = (v << 8) | load8(p + i);
        i = i + 1;
    }
    return v;
}

// 1 when frame f's logs show: withLog, and neither it nor an ancestor failed.
fn trf_logs_visible(f: u64) -> u64 {
    if trq_log == 0 {
        return 0;
    }
    let g = f + 1;
    while g != 0 fuel TR_MAXF {
        let r = tr_fr(g - 1);
        let failed = load64(r + TRF_ST) != EV_OK;
        if g == 1 && tr_batch == 1 {
            failed = 0;
        }
        if failed == 1 {
            return 0;
        }
        g = load64(r + TRF_PARENT);
    }
    return 1;
}

fn trf_call_root() -> u64 {
    if tr_nf == 0 {
        rj_obj();
        return rj_end_obj();
    }
    return trf_call(0, 1);
}

fn trf_call(f: u64, root: u64) -> u64 {
    let r = tr_fr(f);
    let kind = TraceKind(load64(r + TRF_KIND));
    let st = load64(r + TRF_ST);
    if root == 1 && tr_batch == 1 {
        st = EV_OK;
    }
    let ok = st == EV_OK;
    let rev = st == EV_REVERT;
    rj_obj();
    rj_key(rk_from);
    rj_hex(r + TRF_FROM, 20);
    rj_key(rk_gas);
    let gas = load64(r + TRF_GAS);
    if root == 1 {
        gas = hd_gas_limit(trp_t);
    }
    rj_qty(gas);
    rj_key(rk_gasUsed);
    let used = load64(r + TRF_GAS) - load64(r + TRF_LEFT);
    let h = Halt(load64(r + TRF_HALT));
    if ok == 0 && rev == 0 && h != Halt.OutOfFunds && h != Halt.CallTooDeep {
        used = load64(r + TRF_GAS);  // a halt spends it all; a call refused before its frame spends none
    }
    if root == 1 {
        used = if_gas_used;
    }
    rj_qty(used);
    if ok == 1 || (kind != TraceKind.Create && kind != TraceKind.Create2) {
        rj_key(rk_to);
        rj_hex(r + TRF_TO, 20);
    }
    rj_key(rk_input);
    rj_hex(tr_heap + load64(r + TRF_IN), load64(r + TRF_INN));
    let on = load64(r + TRF_OUTN);
    if on > 0 && (ok == 1 || rev == 1) {
        rj_key(rk_output);
        rj_hex(tr_heap + load64(r + TRF_OUT), on);
    }
    if ok == 0 {
        rj_key(rk_error2);
        trs_nth(bufaddr(rte_msgs), load64(r + TRF_HALT));
        trf_revert_reason(tr_heap + load64(r + TRF_OUT), on);
    }
    let sd = load64(r + TRF_SD);
    if (load64(r + TRF_FIRST) != 0 || sd == 1) && (root == 0 || trq_top == 0) {
        rj_key(rk_calls);
        rj_arr();
        let c = load64(r + TRF_FIRST);
        while c != 0 fuel TR_MAXF {
            trf_call(c - 1, 0);
            c = load64(tr_fr(c - 1) + TRF_NEXT);
        }
        if sd == 1 {
            rj_obj();
            rj_key(rk_from);
            if kind == TraceKind.DelegateCall || kind == TraceKind.CallCode {
                rj_hex(r + TRF_FROM, 20);
            } else {
                rj_hex(r + TRF_TO, 20);
            }
            rj_key(rk_gas);
            rj_qty(0);
            rj_key(rk_gasUsed);
            rj_qty(0);
            rj_key(rk_to);
            rj_hex(r + TRF_SDTO, 20);
            rj_key(rk_input);
            rj_hex(r, 0);
            rj_key(rk_value);
            rj_qty_be(r + TRF_SDVAL, 32);
            rj_key(rk_type);
            trs_nth(bufaddr(rtk_names), TraceKind.SelfDestruct);
            rj_end_obj();
        }
        rj_end_arr();
    }
    if load64(r + TRF_LOG0) != 0 && trf_logs_visible(f) == 1 {
        rj_key(rk_logs);
        rj_arr();
        let l = load64(r + TRF_LOG0);
        while l != 0 fuel TR_MAXL {
            let lr = tr_l + TR_LS * (l - 1);
            let p = tr_heap + load64(lr + 32);
            let nt = load64(lr + 40);
            rj_obj();
            rj_key(rk_address);
            rj_hex(p, 20);
            rj_key(rk_topics);
            rj_arr();
            let t = 0;
            while t < nt fuel 4 {
                rj_hex(p + 20 + 32 * t, 32);
                t = t + 1;
            }
            rj_end_arr();
            rj_key(rk_data2);
            rj_hex(p + 20 + 32 * nt, load64(lr + 48));
            rj_key(rk_position);
            rj_qty(load64(lr + 8));
            rj_key(rk_index);
            rj_qty(load64(lr + 16));
            rj_end_obj();
            l = load64(lr + 24);
        }
        rj_end_arr();
    }
    if kind != TraceKind.StaticCall {
        rj_key(rk_value);
        rj_qty_be(r + TRF_VAL, 32);
    }
    rj_key(rk_type);
    trs_nth(bufaddr(rtk_names), kind);
    return rj_end_obj();
}

// ---- 4byteTracer -------------------------------------------------------------------

fn trf_4byte() -> u64 {
    // keys "0x<selector>-<calldata size>" with counts, in key order
    let n = 0;
    let f = 0;
    while f < tr_nf fuel TR_MAXF {
        let r = tr_fr(f);
        let k = load64(r + TRF_KIND);
        // evm2's precompile set is Ethereum's: calls to Tempo's precompiles count
        let std = load64(r + TRF_PRE) == 1 && hd_iszero(r + TRF_TO, 18) == 1;
        if load64(r + TRF_INN) >= 4 && std == 0 && k != TraceKind.Create && k != TraceKind.Create2 {
            store64(trp_idx + 8 * n, f);
            n = n + 1;
        }
        f = f + 1;
    }
    trs_sort(n, 2);
    rj_obj();
    let i = 0;
    while i < n fuel TR_MAXF {
        let r = tr_fr(load64(trp_idx + 8 * i));
        let c = 1;
        while i + c < n && trs_cmp4(load64(trp_idx + 8 * i), load64(trp_idx + 8 * (i + c))) == 1 fuel TR_MAXF {
            c = c + 1;
        }
        // the key
        let b = trp_w;
        let p = tr_heap + load64(r + TRF_IN);
        store8(b, '0');
        store8(b + 1, 'x');
        let j = 0;
        while j < 4 fuel 4 {
            store8(b + 2 + 2 * j, trf_nib(load8(p + j) >> 4));
            store8(b + 3 + 2 * j, trf_nib(load8(p + j) & 15));
            j = j + 1;
        }
        store8(b + 10, '-');
        let q = trf_dec(b + 11, load64(r + TRF_INN) - 4);
        store8(b + 11 + q, 0);
        rj_key(b);
        rj_num(c);
        i = i + c;
    }
    return rj_end_obj();
}

fn trf_dec(d: u64, v: u64) -> u64 {
    let t = trp_w + 128;
    let k = 0;
    if v == 0 {
        store8(d, '0');
        return 1;
    }
    while v > 0 fuel 24 {
        store8(t + k, '0' + v % 10);
        v = v / 10;
        k = k + 1;
    }
    let i = 0;
    while i < k fuel 24 {
        store8(d + i, load8(t + k - 1 - i));
        i = i + 1;
    }
    return k;
}

// The key order of frames a and b for 4byteTracer: selector bytes, then
// the size as its decimal string (HashMap keys sorted as strings).
fn trs_cmp4(a: u64, b: u64) -> u64 {
    let ra = tr_fr(a);
    let rb = tr_fr(b);
    let c = trs_memcmp(tr_heap + load64(ra + TRF_IN), tr_heap + load64(rb + TRF_IN), 4);
    if c != 1 {
        return c;
    }
    let x = trp_w + 160;
    let y = trp_w + 200;
    let nx = trf_dec(x, load64(ra + TRF_INN) - 4);
    let ny = trf_dec(y, load64(rb + TRF_INN) - 4);
    let m = nx;
    if ny < m {
        m = ny;
    }
    c = trs_memcmp(x, y, m);
    if c != 1 {
        return c;
    }
    if nx < ny {
        return 0;
    }
    if nx > ny {
        return 2;
    }
    return 1;
}

// 0 when a < b, 1 equal, 2 greater (n bytes).
@total @span(a, n, b, n) @pre(n <= 268435456) fn trs_memcmp(a: u64, b: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 268435456 {
        let x = load8(a + i);
        let y = load8(b + i);
        if x < y {
            return 0;
        }
        if x > y {
            return 2;
        }
        i = i + 1;
    }
    return 1;
}

// Order of elements a, b of the index array for mode: 0 accounts by
// address, 1 slots by key, 2 4byte keys.
fn trs_less(mode: u64, a: u64, b: u64) -> u64 {
    if mode == 0 {
        return trs_word_cmp(tr_acct(a), tr_acct(b));
    }
    if mode == 1 {
        return trs_slot_cmp(a, b);
    }
    return trs_cmp4(a, b);
}

fn trs_slot_cmp(a: u64, b: u64) -> u64 {
    return trs_word_cmp(tr_slot(a) + 8, tr_slot(b) + 8);
}

// Words (little-endian limbs) compared from the top limb: 0 less, 1 equal, 2 greater.
fn trs_word_cmp(x: u64, y: u64) -> u64 {
    let i = 4;
    while i > 0 fuel 4 {
        i = i - 1;
        let u = load64(x + 8 * i);
        let v = load64(y + 8 * i);
        if u < v {
            return 0;
        }
        if u > v {
            return 2;
        }
    }
    return 1;
}

// Insertion sort of n indices at trp_idx (stable).
fn trs_sort(n: u64, mode: u64) -> u64 {
    let i = 1;
    while i < n fuel TR_MAXF {
        let v = load64(trp_idx + 8 * i);
        let j = i;
        while j > 0 && trs_less(mode, v, load64(trp_idx + 8 * (j - 1))) == 0 fuel TR_MAXF {
            store64(trp_idx + 8 * j, load64(trp_idx + 8 * (j - 1)));
            j = j - 1;
        }
        store64(trp_idx + 8 * j, v);
        i = i + 1;
    }
    return 0;
}

// ---- prestateTracer ------------------------------------------------------------------

// The accounts in address order at trp_idx: their count.
fn trf_accounts() -> u64 {
    let i = 0;
    while i < tr_na fuel TR_MAXA {
        store64(trp_idx + 8 * i, i);
        i = i + 1;
    }
    trs_sort(tr_na, 0);
    // the account index's position, for the slot pass
    return tr_na;
}

// Account j's slots in key order at trp_idx2 (only changed ones when
// changed): their count.
fn trf_slots(j: u64, changed: u64) -> u64 {
    let n = 0;
    let e = 0;
    while e < tr_ns fuel TR_MAXS {
        let s = tr_slot(e);
        if load64(s) == j && (changed == 0 || sx_weq(s + 40, s + 72) == 0) {
            store64(trp_idx2 + 8 * n, e);
            n = n + 1;
        }
        e = e + 1;
    }
    // insertion sort by key (trs_slot_cmp)
    let i = 1;
    while i < n fuel TR_MAXS {
        let v = load64(trp_idx2 + 8 * i);
        let k = i;
        while k > 0 && trs_slot_cmp(v, load64(trp_idx2 + 8 * (k - 1))) == 0 fuel TR_MAXS {
            store64(trp_idx2 + 8 * k, load64(trp_idx2 + 8 * (k - 1)));
            k = k - 1;
        }
        store64(trp_idx2 + 8 * k, v);
        i = i + 1;
    }
    return n;
}

// A balance word (little-endian limbs) as a quantity.
fn trf_bal(w: u64) -> u64 {
    w_to_be(trp_w, 0, w);
    return rj_qty_be(trp_w, 32);
}

fn trf_word(w: u64) -> u64 {
    w_to_be(trp_w, 0, w);
    return rj_hex(trp_w, 32);
}

// A storage key written as an object key.
fn trf_word_key(w: u64) -> u64 {
    w_to_be(trp_w, 0, w);
    let b = trp_w + 64;
    store8(b, '0');
    store8(b + 1, 'x');
    let i = 0;
    while i < 32 fuel 32 {
        store8(b + 2 + 2 * i, trf_nib(load8(trp_w + i) >> 4));
        store8(b + 3 + 2 * i, trf_nib(load8(trp_w + i) & 15));
        i = i + 1;
    }
    store8(b + 66, 0);
    return rj_key(b);
}

fn trf_addr_key(a: u64) -> u64 {
    let b = trp_w + 160;
    store8(b, '0');
    store8(b + 1, 'x');
    let i = 0;
    while i < 20 fuel 20 {
        store8(b + 2 + 2 * i, trf_nib(load8(a + i) >> 4));
        store8(b + 3 + 2 * i, trf_nib(load8(a + i) & 15));
        i = i + 1;
    }
    store8(b + 42, 0);
    return rj_key(b);
}

// The 20 address bytes of account record r.
fn trf_aaddr(r: u64) -> u64 {
    w_to_be(trp_w + 224, 0, r);
    return trp_w + 236;
}

// 1 when account j is a Tempo precompile (code 0xef) that tl-exec looked at
// without revm loading it: no frame calls it and no slot of it was read
// (the handler's keychain transient slot, configurable-account checks).
fn trf_internal(j: u64) -> u64 {
    let r = tr_acct(j);
    if (load64(r + 120) != 1 || load8(load64(r + 112)) != 0xef) && trf_delegate_target(j) == 0 {
        return 0;
    }
    let e = 0;
    while e < tr_ns fuel TR_MAXS {
        if load64(tr_slot(e)) == j {
            return 0;
        }
        e = e + 1;
    }
    let a = trf_aaddr(r);
    let f = 0;
    while f < tr_nf fuel TR_MAXF {
        let fr = tr_fr(f);
        if mem_eq(fr + TRF_TO, a, 20) == 1 || mem_eq(fr + TRF_FROM, a, 20) == 1 {
            return 0;
        }
        f = f + 1;
    }
    return 1;
}

// 1 when account j is the code an EIP-7702 delegation of another loaded
// account points at (tl-exec loads it to run the code; revm reads only its
// code).
// 1 when code c (n bytes) is an EIP-7702 designator for the address at trp_w + 96.
fn trf_delegates(c: u64, n: u64) -> u64 {
    return n == 23 && load8(c) == 0xef && load8(c + 1) == 0x01 && load8(c + 2) == 0x00 && mem_eq(c + 3, trp_w + 96, 20) == 1;
}

fn trf_delegate_target(j: u64) -> u64 {
    let a = trf_aaddr(tr_acct(j));
    mem_copy(trp_w + 96, a, 20);
    let k = 0;
    while k < tr_na fuel TR_MAXA {
        let r = tr_acct(k);
        let pre = k != j && trf_delegates(load64(r + 112), load64(r + 120)) == 1;
        let post = k != j && trf_delegates(load64(r + 128), load64(r + 136)) == 1;
        if pre || post {
            // a call into the delegating account ran the code (the
            // delegation in force after the authorizations): revm loaded it
            if post {
                let ka = trf_aaddr(r);
                let f = 0;
                while f < tr_nf fuel TR_MAXF {
                    if mem_eq(tr_fr(f) + TRF_TO, ka, 20) == 1 {
                        return 0;
                    }
                    f = f + 1;
                }
            }
            return 1;
        }
        k = k + 1;
    }
    return 0;
}

fn trf_prestate() -> u64 {
    let n = trf_accounts();
    rj_obj();
    let i = 0;
    while i < n fuel TR_MAXA {
        let j = load64(trp_idx + 8 * i);
        let r = tr_acct(j);
        let nonce = load64(r + 96);
        let clen = load64(r + 120);
        // geth omits accounts that were empty before the transaction
        if (nonce != 0 || sx_wiszero(r + 32) == 0 || clen != 0) && trf_internal(j) == 0 {
            trf_addr_key(trf_aaddr(r));
            rj_obj();
            rj_key(rk_balance);
            trf_bal(r + 32);
            if clen != 0 && trq_nocode == 0 {
                rj_key(rk_tcode);
                rj_hex(load64(r + 112), clen);
            }
            if nonce != 0 {
                rj_key(rk_nonce);
                rj_num(nonce);
            }
            if trq_nost == 0 {
                let m = trf_slots(j, 0);
                if m > 0 {
                    rj_key(rk_storage);
                    rj_obj();
                    let q = 0;
                    while q < m fuel TR_MAXS {
                        let s = tr_slot(load64(trp_idx2 + 8 * q));
                        trf_word_key(s + 8);
                        trf_word(s + 40);
                        q = q + 1;
                    }
                    rj_end_obj();
                }
            }
            rj_end_obj();
        }
        i = i + 1;
    }
    return rj_end_obj();
}

// 1 when account record r's pre and post code bytes are the same.
fn trf_same_code(r: u64) -> u64 {
    let n = load64(r + 120);
    if n != load64(r + 136) {
        return 0;
    }
    return trs_memcmp(load64(r + 112), load64(r + 128), n) == 1;
}

// prestateTracer diffMode (geth_prestate_diff_traces, retain_changed,
// remove_zero_storage_values, diff_traces).
fn trf_diff() -> u64 {
    let n = trf_accounts();
    rj_obj();
    let side = 0;
    while side < 2 fuel 2 {
        if side == 0 {
            rj_key(rk_post);
        } else {
            rj_key(rk_pre);
        }
        rj_obj();
        let i = 0;
        while i < n fuel TR_MAXA {
            let j = load64(trp_idx + 8 * i);
            let r = tr_acct(j);
            let pn = load64(r + 96);
            let qn = load64(r + 104);
            let pc = load64(r + 120);
            let dead = (load64(r + 152) >> 1) & 1;
            let created = (load64(r + 144) >> 2) & 1;
            let pre_empty = pn == 0 && sx_wiszero(r + 32) == 1 && pc == 0;
            // an EIP-7702 delegation installed on an empty account counts
            // as its creation (evm2 marks the authority created)
            if pre_empty == 1 && (qn != 0 || load64(r + 136) != 0 || sx_wiszero(r + 64) == 0) {
                created = 1;                 // evm2 marks an account that comes into being created
            }
            let same_bal = sx_weq(r + 32, r + 64);
            let same_code = trf_same_code(r);
            let m = trf_slots(j, 1);
            let unchanged = same_bal && pn == qn && same_code && m == 0;
            let show = 1;
            if dead == 0 && unchanged == 1 {
                show = 0;                    // retain_changed
            }
            if side == 0 && dead == 1 {
                show = 0;                    // no post state for a self-destructed account
            }
            if side == 1 && created == 1 && pre_empty == 1 {
                show = 0;                    // diff_traces: created accounts have no pre state
            }
            if trq_nost == 1 {
                m = 0;
            }
            if show == 1 {
                trf_addr_key(trf_aaddr(r));
                rj_obj();
                if side == 1 {
                    rj_key(rk_balance);
                    trf_bal(r + 32);
                    if pc != 0 && trq_nocode == 0 {
                        rj_key(rk_tcode);
                        rj_hex(load64(r + 112), pc);
                    }
                    if pn != 0 {
                        rj_key(rk_nonce);
                        rj_num(pn);
                    }
                } else {
                    if same_bal == 0 {
                        rj_key(rk_balance);
                        trf_bal(r + 64);
                    }
                    if same_code == 0 && trq_nocode == 0 {
                        rj_key(rk_tcode);
                        rj_hex(load64(r + 128), load64(r + 136));
                    }
                    if pn != qn && qn != 0 {
                        rj_key(rk_nonce);
                        rj_num(qn);
                    }
                }
                // changed slots, zero values left out
                let nz = 0;
                let q = 0;
                while q < m fuel TR_MAXS {
                    let s = tr_slot(load64(trp_idx2 + 8 * q));
                    let v = s + 72;
                    if side == 1 {
                        v = s + 40;
                    }
                    if sx_wiszero(v) == 0 {
                        if nz == 0 {
                            rj_key(rk_storage);
                            rj_obj();
                        }
                        nz = 1;
                        trf_word_key(s + 8);
                        trf_word(v);
                    }
                    q = q + 1;
                }
                if nz == 1 {
                    rj_end_obj();
                }
                rj_end_obj();
            }
            i = i + 1;
        }
        rj_end_obj();
        side = side + 1;
    }
    return rj_end_obj();
}
@legacy;
