// Parity-style trace_* on the follower (node/rpc.tl dispatch, through
// node/rpc_trace.tl's dispatcher): the same replay of a held block as
// debug_trace*, written as reth's trace namespace writes it
// (revm-inspectors' ParityTraceBuilder):
//   trace_transaction [hash], trace_get [hash, [indices]], trace_block
//   [block], trace_filter [{fromBlock, toBlock, fromAddress, toAddress,
//   after, count}], trace_replayTransaction [hash, types] and
//   trace_replayBlockTransactions [block, types] (types: "trace",
//   "stateDiff", "vmTrace").
// Calls to Ethereum precompiles without value are left out (and from their
// parent's subtraces), a self-destruct adds a "suicide" trace after its
// frame's children, a 0x76 batch runs under an all-zero root, and the root's
// gasUsed is its frame's (before refunds).

var rn_trTx: [u8; 24] = "trace_transaction";
var rn_trGet: [u8; 16] = "trace_get";
var rn_trBlock: [u8; 16] = "trace_block";
var rn_trFilter: [u8; 16] = "trace_filter";
var rn_trReplayTx: [u8; 32] = "trace_replayTransaction";
var rn_trReplayBlock: [u8; 32] = "trace_replayBlockTransactions";
var rk_action: [u8; 8] = "action";
var rk_callType: [u8; 16] = "callType";
var rk_init: [u8; 8] = "init";
var rk_creationMethod: [u8; 16] = "creationMethod";
var rk_subtraces: [u8; 16] = "subtraces";
var rk_traceAddress: [u8; 16] = "traceAddress";
var rk_transactionPosition: [u8; 24] = "transactionPosition";
var rk_refundAddress: [u8; 16] = "refundAddress";
var rk_trace: [u8; 8] = "trace";
var rk_stateDiff: [u8; 16] = "stateDiff";
var rk_vmTrace: [u8; 8] = "vmTrace";
var rk_fromAddress: [u8; 16] = "fromAddress";
var rk_toAddress: [u8; 16] = "toAddress";
var rk_after: [u8; 8] = "after";
var rk_count: [u8; 8] = "count";
var rk_plus: [u8; 4] = "+";
var rk_minus: [u8; 4] = "-";
var rk_star: [u8; 4] = "*";
var rt_eq: [u8; 4] = "=";
var rt_trace: [u8; 8] = "trace";
var rt_stateDiff: [u8; 16] = "stateDiff";
var rt_vmTrace: [u8; 8] = "vmTrace";
var rpt_kinds: [u8; TraceKind] = {
    TraceKind.Call => "call",
    TraceKind.StaticCall => "staticcall",
    TraceKind.DelegateCall => "delegatecall",
    TraceKind.CallCode => "callcode",
    TraceKind.Create => "create",
    TraceKind.Create2 => "create2",
    TraceKind.SelfDestruct => "suicide",
};
var rpt_types: [u8; TraceKind] = {
    TraceKind.Call => "call",
    TraceKind.StaticCall => "call",
    TraceKind.DelegateCall => "call",
    TraceKind.CallCode => "call",
    TraceKind.Create => "create",
    TraceKind.Create2 => "create",
    TraceKind.SelfDestruct => "suicide",
};
var rpt_errs: [u8; Halt] = {
    Halt.None => "",
    Halt.Revert => "Reverted",
    Halt.OutOfGas => "Out of gas",
    Halt.OpcodeNotFound => "Bad instruction",
    Halt.InvalidFE => "Bad instruction",
    Halt.StackUnderflow => "Stack underflow",
    Halt.StackOverflow => "Out of stack",
    Halt.InvalidJump => "Bad jump destination",
    Halt.StaticChange => "Mutable Call In Static Context",
    Halt.CodeSizeLimit => "Out of gas",
    Halt.StartsWithEF => "Invalid code",
    Halt.Collision => "Contract address collision",
    Halt.CallTooDeep => "Max call depth exceeded",
    Halt.OutOfFunds => "Insufficient balance for transfer",
    Halt.OutOfOffset => "Out of bounds",
    Halt.NonceOverflow => "Nonce overflow",
};
var rpt_suicide: [u8; 8] = "suicide";

const RPT_LOCAL = 1;            // write block fields (trace_transaction, trace_block, trace_filter, trace_get)
var rpt_mode: u64;              // 0 per-method replay; RPT_LOCAL
var rpt_trace: u64;             // replay types asked
var rpt_diff: u64;
var rpt_vm: u64;
var rpt_get: u64;               // trace_get: the address asked (count in rpt_getn, at rpt_geta)
var rpt_getn: u64;
var rpt_geta: [u64; 64];
var rpt_found: u64;
var rpt_addr: [u64; 1026];      // the trace address being written
var rpt_flt: u64;               // trace_filter active
var rpt_fa: u64;                // from / to address lists (20 bytes each)
var rpt_fan: u64;
var rpt_ta: u64;
var rpt_tan: u64;
var rpt_after: u64;
var rpt_count: u64;             // RS_NONE: no limit
var rpt_seen: u64;              // traces matching the filter so far
var rpt_out: u64;               // traces written

// A JSON number (decimal digits) at a..a+n: its value, rq_bad = 1 when it
// is not one.
fn rq_num_or(a: u64, n: u64) -> u64 {
    rq_bad = 1;
    if n == 0 || n > 19 {
        return 0;
    }
    let v = 0;
    let i = 0;
    while i < n fuel 19 {
        let c = load8(a + i);
        if c < '0' || c > '9' {
            return 0;
        }
        v = v * 10 + (c - '0');
        i = i + 1;
    }
    rq_bad = 0;
    return v;
}

var rpt_zero: u64;              // 32 zero bytes

@total fn rpt_init() -> u64 {
    if rpt_fa == 0 {
        rpt_zero = nd_alloc(32);
        rpt_fa = nd_alloc(20 * 256);
        rpt_ta = nd_alloc(20 * 256);
    }
    return 0;
}

// 1 when frame f is a call parity leaves out: an Ethereum precompile called
// without value.
fn rpt_excluded(f: u64) -> u64 {
    let r = tr_fr(f);
    if load64(r + TRF_PRE) == 0 || hd_iszero(r + TRF_TO, 18) == 0 {
        return 0;
    }
    return hd_iszero(r + TRF_VAL, 32);
}

// Subtraces of frame f: children parity keeps (plus a self-destruct).
fn rpt_subtraces(f: u64) -> u64 {
    let n = 0;
    let c = load64(tr_fr(f) + TRF_FIRST);
    while c != 0 fuel TR_MAXF {
        if rpt_excluded(c - 1) == 0 {
            n = n + 1;
        }
        c = load64(tr_fr(c - 1) + TRF_NEXT);
    }
    return n + load64(tr_fr(f) + TRF_SD);
}

// The addresses of a trace_filter match (from, to).
fn rpt_in(list: u64, n: u64, a: u64) -> u64 {
    if n == 0 {
        return 1;
    }
    let i = 0;
    while i < n fuel 256 {
        if mem_eq(list + 20 * i, a, 20) == 1 {
            return 1;
        }
        i = i + 1;
    }
    return 0;
}

// 1 when the trace about to be written is wanted (trace_get's address,
// trace_filter's addresses and window); counts it.
fn rpt_want(depth: u64, from: u64, to: u64) -> u64 {
    if rpt_get == 1 {
        if depth != rpt_getn || rpt_found == 1 {
            return 0;
        }
        let i = 0;
        while i < depth fuel 64 {
            if rpt_addr[i] != rpt_geta[i] {
                return 0;
            }
            i = i + 1;
        }
        rpt_found = 1;
        return 1;
    }
    if rpt_flt == 1 {
        if rpt_in(rpt_fa, rpt_fan, from) == 0 || rpt_in(rpt_ta, rpt_tan, to) == 0 {
            return 0;
        }
        rpt_seen = rpt_seen + 1;
        if rpt_seen <= rpt_after {
            return 0;
        }
        if rpt_count != RS_NONE && rpt_out >= rpt_count {
            return 0;
        }
    }
    rpt_out = rpt_out + 1;
    return 1;
}

fn rpt_trace_address(depth: u64) -> u64 {
    rj_key(rk_traceAddress);
    rj_arr();
    let i = 0;
    while i < depth fuel 1026 {
        rj_num(rpt_addr[i]);
        i = i + 1;
    }
    return rj_end_arr();
}

@total fn rpt_local() -> u64 {
    if rpt_mode != RPT_LOCAL {
        return 0;
    }
    rj_key(rk_blockHash);
    rj_hex(rpc_hdr() + 32, 32);
    rj_key(rk_blockNumber);
    rj_num(load64(rpc_hdr()));
    return 0;
}

fn rpt_local_tx() -> u64 {
    if rpt_mode != RPT_LOCAL {
        return 0;
    }
    rj_key(rk_transactionHash);
    rj_hex(trp_e + 32, 32);
    rj_key(rk_transactionPosition);
    rj_num((trp_e - rpc_hdr() - RS_HDR) / RS_TX);
    return 0;
}

// Writes frame f's trace (at trace address rpt_addr[0..depth)) and its
// descendants', in reth's order.
fn rpt_frame(f: u64, depth: u64) -> u64 {
    let r = tr_fr(f);
    let kind = TraceKind(load64(r + TRF_KIND));
    let st = load64(r + TRF_ST);
    let zero_root = f == 0 && tr_batch == 1;
    let create = kind == TraceKind.Create || kind == TraceKind.Create2;
    let rev = st == EV_REVERT;
    let err = st != EV_OK && zero_root == 0;
    let to = r + TRF_TO;
    let from = r + TRF_FROM;
    if zero_root {
        to = rpt_zero;
        from = rpt_zero;
    }
    if rpt_want(depth, from, to) == 1 {
        // field order: a replay's (TransactionTrace) puts the type first; a
        // localized trace's own serializer writes action, blockHash,
        // blockNumber, error, result, subtraces, traceAddress,
        // transactionHash, transactionPosition, type
        rj_obj();
        if rpt_mode != RPT_LOCAL {
            rj_key(rk_type);
            trs_nth(bufaddr(rpt_types), kind);
        }
        rj_key(rk_action);
        rj_obj();
        rj_key(rk_from);
        if zero_root {
            rj_hex(to, 20);
        } else {
            rj_hex(r + TRF_FROM, 20);
        }
        if create == 0 {
            rj_key(rk_callType);
            if zero_root {
                trs_nth(bufaddr(rpt_kinds), 0);
            } else {
                trs_nth(bufaddr(rpt_kinds), kind);
            }
        }
        rj_key(rk_gas);
        if zero_root {
            rj_qty(0);
        } else {
            rj_qty(load64(r + TRF_GAS));
        }
        if create {
            rj_key(rk_init);
        } else {
            rj_key(rk_input);
        }
        rj_hex(tr_heap + load64(r + TRF_IN), load64(r + TRF_INN));
        if create == 0 {
            rj_key(rk_to);
            rj_hex(to, 20);
        }
        rj_key(rk_value);
        rj_qty_be(r + TRF_VAL, 32);
        if create {
            rj_key(rk_creationMethod);
            trs_nth(bufaddr(rpt_kinds), kind);
        }
        rj_end_obj();
        rpt_local();
        if err {
            rj_key(rk_error2);
            trs_nth(bufaddr(rpt_errs), load64(r + TRF_HALT));
        }
        if err == 0 || rev {
            rj_key(rk_result);
            rj_obj();
            let used = load64(r + TRF_GAS) - load64(r + TRF_LEFT);
            if zero_root {
                used = 0;
            }
            if create && rev == 0 {
                rj_key(rk_address);
                rj_hex(r + TRF_TO, 20);
                rj_key(rk_tcode);
                rj_hex(tr_heap + load64(r + TRF_OUT), load64(r + TRF_OUTN));
                rj_key(rk_gasUsed);
                rj_qty(used);
            } else {
                rj_key(rk_gasUsed);
                rj_qty(used);
                rj_key(rk_output);
                rj_hex(tr_heap + load64(r + TRF_OUT), load64(r + TRF_OUTN));
            }
            rj_end_obj();
        } else {
            rj_key(rk_result);
            rj_null();
        }
        rj_key(rk_subtraces);
        rj_num(rpt_subtraces(f));
        rpt_trace_address(depth);
        rpt_local_tx();
        if rpt_mode == RPT_LOCAL {
            rj_key(rk_type);
            trs_nth(bufaddr(rpt_types), kind);
        }
        rj_end_obj();
    }
    let k = 0;
    let c = load64(r + TRF_FIRST);
    while c != 0 fuel TR_MAXF {
        if rpt_excluded(c - 1) == 0 {
            if depth < 1024 {
                rpt_addr[depth] = k;
            }
            rpt_frame(c - 1, depth + 1);
            k = k + 1;
        }
        c = load64(tr_fr(c - 1) + TRF_NEXT);
    }
    if load64(r + TRF_SD) == 1 {
        rpt_addr[depth] = k;
        let self = r + TRF_TO;
        if kind == TraceKind.DelegateCall || kind == TraceKind.CallCode {
            self = r + TRF_FROM;
        }
        if rpt_want(depth + 1, self, r + TRF_SDTO) == 1 {
            rj_obj();
            if rpt_mode != RPT_LOCAL {
                rj_key(rk_type);
                rj_strz(rpt_suicide);
            }
            rj_key(rk_action);
            rj_obj();
            rj_key(rk_address);
            rj_hex(self, 20);
            rj_key(rk_balance);
            rj_qty_be(r + TRF_SDVAL, 32);
            rj_key(rk_refundAddress);
            rj_hex(r + TRF_SDTO, 20);
            rj_end_obj();
            rpt_local();
            rj_key(rk_result);
            rj_null();
            rj_key(rk_subtraces);
            rj_num(0);
            rpt_trace_address(depth + 1);
            rpt_local_tx();
            if rpt_mode == RPT_LOCAL {
                rj_key(rk_type);
                rj_strz(rpt_suicide);
            }
            rj_end_obj();
        }
    }
    return 0;
}

// The flat traces of the traced tx (into an open array).
fn rpt_traces() -> u64 {
    if tr_nf == 0 {
        return 0;
    }
    return rpt_frame(0, 0);
}

// ---- stateDiff -----------------------------------------------------------------------

@total fn rpt_delta1(key: u64) -> u64 {
    rj_obj();
    rj_key(key);
    return 0;
}

fn rpt_state_diff() -> u64 {
    let n = trf_accounts();
    rj_obj();
    let i = 0;
    while i < n fuel TR_MAXA {
        let j = load64(trp_idx + 8 * i);
        let r = tr_acct(j);
        let existed = load64(r + 152) & 1;
        let dead = (load64(r + 152) >> 1) & 1;
        let created = (load64(r + 144) >> 2) & 1;
        let pn = load64(r + 96);
        let qn = load64(r + 104);
        let post_empty = qn == 0 && w_is_zero(r + 64) == 1 && load64(r + 136) == 0;
        let same_code = trf_same_code(r);
        let m = trf_slots(j, 1);
        let show = 1;
        let born = existed == 0 && (created == 1 || post_empty == 0);
        if dead == 1 && existed == 0 {
            show = 0;
        }
        if dead == 0 && born == 0 && m == 0 && sx_weq(r + 32, r + 64) == 1 && pn == qn && same_code == 1 {
            show = 0;
        }
        if show == 1 {
            trf_addr_key(trf_aaddr(r));
            rj_obj();
            if dead == 1 {
                rj_key(rk_balance); rpt_delta1(rk_minus); trf_bal(r + 32); rj_end_obj();
                rj_key(rk_tcode); rpt_delta1(rk_minus); rj_hex(load64(r + 112), load64(r + 120)); rj_end_obj();
                rj_key(rk_nonce); rpt_delta1(rk_minus); rj_qty(pn); rj_end_obj();
                rj_key(rk_storage); rj_obj(); rj_end_obj();
            } else if born == 1 {
                rj_key(rk_balance); rpt_delta1(rk_plus); trf_bal(r + 64); rj_end_obj();
                rj_key(rk_tcode); rpt_delta1(rk_plus); rj_hex(load64(r + 128), load64(r + 136)); rj_end_obj();
                rj_key(rk_nonce); rpt_delta1(rk_plus); rj_qty(qn); rj_end_obj();
                rj_key(rk_storage);
                rj_obj();
                let q = 0;
                while q < m fuel TR_MAXS {
                    let s = tr_slot(load64(trp_idx2 + 8 * q));
                    trf_word_key(s + 8);
                    rpt_delta1(rk_plus);
                    trf_word(s + 72);
                    rj_end_obj();
                    q = q + 1;
                }
                rj_end_obj();
            } else {
                rj_key(rk_balance);
                if sx_weq(r + 32, r + 64) == 1 {
                    rj_strz(rt_eq);
                } else {
                    rpt_delta1(rk_star);
                    rj_obj();
                    rj_key(rk_from); trf_bal(r + 32);
                    rj_key(rk_to); trf_bal(r + 64);
                    rj_end_obj();
                    rj_end_obj();
                }
                rj_key(rk_tcode);
                if same_code == 1 {
                    rj_strz(rt_eq);
                } else {
                    rpt_delta1(rk_star);
                    rj_obj();
                    rj_key(rk_from); rj_hex(load64(r + 112), load64(r + 120));
                    rj_key(rk_to); rj_hex(load64(r + 128), load64(r + 136));
                    rj_end_obj();
                    rj_end_obj();
                }
                rj_key(rk_nonce);
                if pn == qn {
                    rj_strz(rt_eq);
                } else {
                    rpt_delta1(rk_star);
                    rj_obj();
                    rj_key(rk_from); rj_qty(pn);
                    rj_key(rk_to); rj_qty(qn);
                    rj_end_obj();
                    rj_end_obj();
                }
                rj_key(rk_storage);
                rj_obj();
                let q = 0;
                while q < m fuel TR_MAXS {
                    let s = tr_slot(load64(trp_idx2 + 8 * q));
                    trf_word_key(s + 8);
                    rpt_delta1(rk_star);
                    rj_obj();
                    rj_key(rk_from); trf_word(s + 40);
                    rj_key(rk_to); trf_word(s + 72);
                    rj_end_obj();
                    rj_end_obj();
                    q = q + 1;
                }
                rj_end_obj();
            }
            rj_end_obj();
        }
        i = i + 1;
    }
    return rj_end_obj();
}

// One tx's replay result {output, stateDiff, trace, vmTrace} (and
// transactionHash for a block).
fn rpt_replay_result(block: u64) -> u64 {
    rj_obj();
    rj_key(rk_output);
    trl_init();
    trl_return_value();
    rj_key(rk_stateDiff);
    if rpt_diff == 1 && tr_nf > 0 {
        rpt_state_diff();
    } else {
        rj_null();
    }
    rj_key(rk_trace);
    rj_arr();
    if rpt_trace == 1 {
        rpt_traces();
    }
    rj_end_arr();
    rj_key(rk_vmTrace);
    if rpt_vm == 1 {
        rpt_vm_root();
    } else {
        rj_null();
    }
    if trp_e != 0 {
        rj_key(rk_transactionHash);  // not for trace_call (node/rpc_trace_call.tl)
        rj_hex(trp_e + 32, 32);
    }
    return rj_end_obj();
}

// ---- vmTrace -------------------------------------------------------------------------
// The struct log steps (exec/trace.tl, with tr_st_vm) of each frame as
// revm-inspectors' make_vm_trace nests them: {code, ops: [{cost, ex: {used,
// push, mem, store} (null for a halting step), pc, sub (the frame a call or
// create step entered), op}]}. Steps rejected before they ran (undefined
// opcode, INVALID, stack under/overflow) and the implicit STOP past the end
// of the code are left out; a 0x76 batch's root has no steps.

var rk_ops: [u8; 4] = "ops";
var rk_cost: [u8; 8] = "cost";
var rk_ex: [u8; 4] = "ex";
var rk_used: [u8; 8] = "used";
var rk_push: [u8; 8] = "push";
var rk_mem: [u8; 4] = "mem";
var rk_off: [u8; 4] = "off";
var rk_store: [u8; 8] = "store";
var rk_key2: [u8; 4] = "key";
var rk_val: [u8; 4] = "val";
var rk_sub: [u8; 4] = "sub";

// Each frame's steps as a chain and each call step's child frame, built in
// one pass, so writing a frame walks its own steps only.
var rpt_vm_next: u64;           // per step: the next step of its frame + 1
var rpt_vm_kid: u64;            // per step: the frame its call entered + 1
var rpt_vm_first: u64;          // per frame: its first step + 1
var rpt_vm_last: u64;           // per frame: its last step + 1

fn rpt_vm_index() -> u64 {
    if rpt_vm_next == 0 {
        rpt_vm_next = nd_mmap(8 * TR_MAXST);
        rpt_vm_kid = nd_mmap(8 * TR_MAXST);
        rpt_vm_first = nd_mmap(8 * TR_MAXF);
        rpt_vm_last = nd_mmap(8 * TR_MAXF);
    }
    let f = 0;
    while f < tr_nf fuel TR_MAXF {
        store64(rpt_vm_first + 8 * f, 0);
        store64(rpt_vm_last + 8 * f, 0);
        f = f + 1;
    }
    let i = 0;
    while i < tr_nst fuel TR_MAXST {
        store64(rpt_vm_next + 8 * i, 0);
        store64(rpt_vm_kid + 8 * i, 0);
        let g = load64(tr_sr2(i) + 104);
        if g != 0 {
            let l = load64(rpt_vm_last + 8 * (g - 1));
            if l == 0 {
                store64(rpt_vm_first + 8 * (g - 1), i + 1);
            } else {
                store64(rpt_vm_next + 8 * (l - 1), i + 1);
            }
            store64(rpt_vm_last + 8 * (g - 1), i + 1);
        }
        i = i + 1;
    }
    let c = 1;
    while c < tr_nf fuel TR_MAXF {
        let s = load64(tr_fr(c) + TRF_CSTEP);
        if s != 0 && s <= tr_nst && load64(rpt_vm_kid + 8 * (s - 1)) == 0 {
            store64(rpt_vm_kid + 8 * (s - 1), c + 1);
        }
        c = c + 1;
    }
    return 0;
}

fn rpt_vm_root() -> u64 {
    if tr_nf == 0 || tr_batch == 1 {
        rj_obj();
        rj_key(rk_tcode);
        rj_hex(rpt_zero, 0);
        rj_key(rk_ops);
        rj_arr();
        rj_end_arr();
        return rj_end_obj();
    }
    rpt_vm_index();
    return rpt_vm_frame(0, 0);
}

// The frame child of f whose call step is step s, or TR_MAXF.
fn rpt_vm_child(f: u64, s: u64) -> u64 {
    let c = load64(rpt_vm_kid + 8 * s);
    if c == 0 || load64(tr_fr(c - 1) + TRF_PARENT) != f + 1 {
        return TR_MAXF;
    }
    return c - 1;
}

fn rpt_vm_frame(f: u64, from: u64) -> u64 {
    trl_init();
    let r = tr_fr(f);
    let clen = load64(r + TRF_CODE_LEN);
    rj_obj();
    rj_key(rk_tcode);
    rj_hex(tr_heap + load64(r + TRF_CODE_OFF), clen);
    rj_key(rk_ops);
    rj_arr();
    let q = load64(rpt_vm_first + 8 * f);
    while q != 0 fuel TR_MAXST {
        let i = q - 1;
        q = load64(rpt_vm_next + 8 * i);
        let s = tr_sr(i);
        let s2 = tr_sr2(i);
        if i >= from {
            let op = load64(s + 8);
            let h = trl_halt(i);
            let rejected = h == Halt.OpcodeNotFound || h == Halt.InvalidFE || h == Halt.StackUnderflow || h == Halt.StackOverflow || load64(s) >= clen;
            if rejected == 0 {
                rj_obj();
                rj_key(rk_cost);
                if h == Halt.OutOfGas {
                    rj_num(load64(s + 16));
                } else {
                    rj_num(load64(s + 24));
                }
                rj_key(rk_ex);
                if h != Halt.None {
                    rj_null();
                } else {
                    rj_obj();
                    rj_key(rk_used);
                    rj_num(load64(s2 + 144));
                    rj_key(rk_push);
                    rj_arr();
                    let k = 0;
                    while k < load64(s2 + 136) fuel 1025 {
                        trl_word_qty(tr_heap + load64(s2 + 128) + 32 * k);
                        k = k + 1;
                    }
                    rj_end_arr();
                    rj_key(rk_mem);
                    if load64(s2 + 120) != TRS_NONE {
                        rj_obj();
                        rj_key(rk_off);
                        rj_num(load64(s2 + 112));
                        rj_key(rk_data2);
                        rpt_vm_mem(s2);
                        rj_end_obj();
                    } else {
                        rj_null();
                    }
                    rj_key(rk_store);
                    if op == 0x55 {
                        rj_obj();
                        rj_key(rk_key2);
                        rj_qty_be(s2 + 8, 32);
                        rj_key(rk_val);
                        rj_qty_be(s2 + 40, 32);
                        rj_end_obj();
                    } else {
                        rj_null();
                    }
                    rj_end_obj();
                }
                rj_key(rk_pc);
                rj_num(load64(s));
                rj_key(rk_sub);
                let c = TR_MAXF;
                if h == Halt.None && (op == 0xf0 || op == 0xf1 || op == 0xf2 || op == 0xf4 || op == 0xf5 || op == 0xfa) {
                    c = rpt_vm_child(f, i);
                    if c != TR_MAXF {
                        let ch = load64(tr_fr(c) + TRF_HALT);
                        if ch == Halt.OutOfFunds || ch == Halt.CallTooDeep {
                            c = TR_MAXF;     // refused before its frame: no sub
                        }
                    }
                }
                if c == TR_MAXF {
                    rj_null();
                } else {
                    rpt_vm_frame(c, i + 1);
                }
                rj_key(rk_op);
                rj_str(bufaddr(trl_ops) + trl_off[op], trl_off[op + 1] - trl_off[op] - 1);
                rj_end_obj();
            }
        }
    }
    rj_end_arr();
    return rj_end_obj();
}

// The bytes a step wrote, zero past the memory it had then.
fn rpt_vm_mem(s2: u64) -> u64 {
    let n = load64(s2 + 120);
    let have = load64(s2 + 160);
    // tr_bytes copied only what memory held: the rest reads as zero
    let p = tr_heap + load64(s2 + 152);
    rj_pre();
    rj_b('"');
    rj_b('0');
    rj_b('x');
    let k = 0;
    while k < n fuel 268435456 {
        let b = 0;
        if k < have {
            b = load8(p + k);
        }
        rj_nib(b >> 4);
        rj_nib(b & 15);
        k = k + 1;
    }
    rj_b('"');
    return 0;
}

// ---- methods ---------------------------------------------------------------------------

// The trace types of param i: 0 ok, 1 malformed.
fn rpt_types_parse(i: u64) -> u64 {
    rpt_trace = 0;
    rpt_diff = 0;
    rpt_vm = 0;
    if i >= rpc_np || rpc_pl[i] == 0 || load8(rq_param(i, rpc_pl[i])) != '[' {
        return 1;
    }
    let c = rq_elems(rq_param(i, rpc_pl[i]), rpc_pl[i]);
    if c == 4294967295 || c > 8 {
        return 1;
    }
    let k = 0;
    while k < c fuel 8 {
        let a = rq_eo[k];
        let n = rq_en[k];
        if rq_is_str(a, n, rt_trace) == 1 {
            rpt_trace = 1;
        } else if rq_is_str(a, n, rt_stateDiff) == 1 {
            rpt_diff = 1;
        } else if rq_is_str(a, n, rt_vmTrace) == 1 {
            rpt_vm = 1;
        } else {
            return 1;
        }
        k = k + 1;
    }
    return 0;
}

@total fn rpt_reset() -> u64 {
    rpt_init();
    rpt_mode = RPT_LOCAL;
    rpt_get = 0;
    rpt_found = 0;
    rpt_flt = 0;
    rpt_count = RS_NONE;
    rpt_after = 0;
    rpt_seen = 0;
    rpt_out = 0;
    trq_t = TRQ_PARITY;
    return 0;
}

// trace_transaction / trace_get / trace_replayTransaction: replays tx hash's
// block through it. mode: 0 traces, 1 get, 2 replay.
fn m_ptrace_tx(mode: u64) -> u64 {
    if rpc_np < 1 {
        return rpc_inv();
    }
    if rq_hex(rq_param(0, rpc_pl[0]), rpc_pl[0], rs_tmp, 32) != 32 {
        return rpc_inv();
    }
    rpt_reset();
    if mode == 1 {
        if rpc_np < 2 || rpc_pl[1] == 0 || load8(rq_param(1, rpc_pl[1])) != '[' {
            return rpc_inv();
        }
        let c = rq_elems(rq_param(1, rpc_pl[1]), rpc_pl[1]);
        if c == 4294967295 || c > 64 {
            return rpc_inv();
        }
        let k = 0;
        while k < c fuel 64 {
            let v = rq_qty(rq_eo[k], rq_en[k]);
            if rq_bad == 1 {
                v = rq_num_or(rq_eo[k], rq_en[k]);
                if rq_bad == 1 {
                    return rpc_inv();
                }
            }
            rpt_geta[k] = v;
            k = k + 1;
        }
        rpt_get = 1;
        rpt_getn = c;
    }
    if mode == 2 {
        rpt_mode = 0;
        if rpt_types_parse(1) != 0 {
            return rpc_inv();
        }
    }
    let s = rs_tx_by_hash(rs_tmp);
    if s == RS_NONE {
        return rj_null();
    }
    let k = rs_found_idx;
    rs_pool_mark();
    if rpc_open(s) == 0 {
        rs_pool_release();
        return rj_null();
    }
    trp_pmode = mode;
    let mark = rj_n;
    if mode == 0 {
        rj_arr();
    }
    let r = trp_run(s, k, k, 0);
    if r == 0 && mode == 0 {
        rj_end_arr();
    }
    if r == 0 && mode == 1 && rpt_found == 0 {
        rj_n = mark;
        rj_need = 0;
        rj_afterkey = 1;
        rj_null();
    }
    rs_pool_release();
    return r;
}

var trp_pmode: u64;             // what trf_result writes per traced tx (m_ptrace_*)

// The parity result of the traced tx (trf_result's TRQ_PARITY case).
fn trf_parity() -> u64 {
    if trp_pmode == 2 {
        return rpt_replay_result(0);
    }
    if trp_pmode == 3 {
        return rpt_replay_result(1);
    }
    return rpt_traces();
}

// trace_block / trace_replayBlockTransactions / trace_filter's blocks.
fn m_ptrace_block(mode: u64) -> u64 {
    if rpc_np < 1 {
        return rpc_inv();
    }
    rpt_reset();
    if mode == 3 {
        rpt_mode = 0;
        if rpt_types_parse(1) != 0 {
            return rpc_inv();
        }
    }
    let s = rpc_sel_tag(rq_param(0, rpc_pl[0]), rpc_pl[0]);
    if rpc_bad == 1 {
        return rpc_inv();
    }
    if s == RS_NONE {
        return rpt_block_nf(0);
    }
    rs_pool_mark();
    if rpc_open(s) == 0 {
        rs_pool_release();
        return rpt_block_nf(0);
    }
    trp_pmode = mode;
    rj_arr();
    let r = 0;
    if load64(rpc_hdr()) != 0 {
        r = trp_run(s, RS_NONE - 1, RS_NONE, 2);
    }
    if r == 0 {
        rj_end_arr();
    }
    rs_pool_release();
    return r;
}

// "block not found: <param>" (-32001, reth's trace namespace)
var rm_bnf: [u8; 24] = "block not found: ";
fn rpt_block_nf(i: u64) -> u64 {
    let p = rq_param(i, rpc_pl[i]);
    let n = rpc_pl[i];
    if n >= 2 && load8(p) == '"' {
        p = p + 1;
        n = n - 2;
    }
    let b = rpc_emsg;
    let j = 0;
    while j < 17 fuel 17 {
        store8(b + j, rm_bnf[j]);
        j = j + 1;
    }
    let q = 0;
    while q < n && q < 200 fuel 200 {
        store8(b + 17 + q, load8(p + q));
        q = q + 1;
    }
    return rpc_fail_buf(1, 32001, b, 17 + q);
}

fn rpt_addr_list(o: u64, oe: u64, k: u64, list: u64) -> u64 {
    if rq_get(o, oe - o, k) == 0 {
        return 0;
    }
    if rq_vn == 4 && load8(rq_vo) == 'n' {
        return 0;
    }
    if load8(rq_vo) != '[' {
        return RS_NONE;
    }
    let c = rq_elems(rq_vo, rq_vn);
    if c == 4294967295 || c > 256 {
        return RS_NONE;
    }
    let i = 0;
    while i < c fuel 256 {
        if rq_hex(rq_eo[i], rq_en[i], list + 20 * i, 20) != 20 {
            return RS_NONE;
        }
        i = i + 1;
    }
    return c;
}

var rk_fromBlock2: [u8; 16] = "fromBlock";
var rm_range100: [u8; 56] = "Block range too large; currently limited to 100 blocks";
var rk_toBlock2: [u8; 8] = "toBlock";

fn m_ptrace_filter() -> u64 {
    if rpc_np < 1 || rpc_pl[0] == 0 || load8(rq_param(0, rpc_pl[0])) != '{' {
        return rpc_inv();
    }
    rpt_reset();
    rpt_flt = 1;
    let o = rq_param(0, rpc_pl[0]);
    let oe = o + rpc_pl[0];
    rpt_fan = rpt_addr_list(o, oe, rk_fromAddress, rpt_fa);
    rpt_tan = rpt_addr_list(o, oe, rk_toAddress, rpt_ta);
    if rpt_fan == RS_NONE || rpt_tan == RS_NONE {
        return rpc_inv();
    }
    if rq_get(o, oe - o, rk_after) == 1 {
        rpt_after = rq_qty(rq_vo, rq_vn);
        if rq_bad == 1 { rpt_after = rq_num_or(rq_vo, rq_vn); }
    }
    if rq_get(o, oe - o, rk_count) == 1 {
        rpt_count = rq_qty(rq_vo, rq_vn);
        if rq_bad == 1 { rpt_count = rq_num_or(rq_vo, rq_vn); }
    }
    let from = 0;
    let to = rs_head;
    if rq_get(o, oe - o, rk_fromBlock2) == 1 {
        rpc_sel_tag(rq_vo, rq_vn);
        if rpc_bad == 1 { return rpc_inv(); }
        from = rpc_sel_num;
    }
    if rq_get(o, oe - o, rk_toBlock2) == 1 {
        rpc_sel_tag(rq_vo, rq_vn);
        if rpc_bad == 1 { return rpc_inv(); }
        to = rpc_sel_num;
    }
    if to > from + 100 {
        return rpc_fail(1, 32602, rm_range100, 56);
    }
    trp_pmode = 0;
    rj_arr();
    let b = from;
    while b <= to fuel RS_SLOTS {
        let s = rs_slot(b);
        if s != RS_NONE && b != 0 {
            rs_pool_mark();
            if rpc_open(s) == 1 {
                let r = trp_run(s, RS_NONE - 1, RS_NONE, 2);
                if r != 0 {
                    rs_pool_release();
                    return r;
                }
            }
            rs_pool_release();
        }
        b = b + 1;
    }
    return rj_end_arr();
}

fn rpc_ptrace_dispatch(m: u64, mn: u64) -> u64 {
    if rq_eq(m, mn, rn_trTx) == 1 { rpc_extra_ret = m_ptrace_tx(0); return 1; }
    if rq_eq(m, mn, rn_trGet) == 1 { rpc_extra_ret = m_ptrace_tx(1); return 1; }
    if rq_eq(m, mn, rn_trReplayTx) == 1 { rpc_extra_ret = m_ptrace_tx(2); return 1; }
    if rq_eq(m, mn, rn_trBlock) == 1 { rpc_extra_ret = m_ptrace_block(0); return 1; }
    if rq_eq(m, mn, rn_trReplayBlock) == 1 { rpc_extra_ret = m_ptrace_block(3); return 1; }
    if rq_eq(m, mn, rn_trFilter) == 1 { rpc_extra_ret = m_ptrace_filter(); return 1; }
    return 0;
}
@legacy;
