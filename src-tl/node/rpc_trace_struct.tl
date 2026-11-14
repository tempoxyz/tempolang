// The default struct logger of debug_trace* (no tracer named;
// node/rpc_trace.tl replays the block with ev_trace 3, exec/trace.tl
// records the steps): revm-inspectors' geth_traces as tempo's reth writes it.
// {"failed", "gas" (the receipt's), "returnValue", "structLogs": [{"pc",
// "op", "gas", "gasCost", "depth", "error" (a halting step: Some(<revm
// InstructionResult>)), "stack" (unless disableStack), "returnData"
// (enableReturnData), "memory" (enableMemory, 32-byte chunks, none when
// empty), "storage" (SLOAD / SSTORE steps unless disableStorage: every slot
// the step's contract stored or cold-loaded so far, by key), "refund" (when
// not zero)}]}. A 0x76 batch runs under a root without steps (tempo's
// handler), so its log is empty and failed is true, as reth answers.

var rk_failed: [u8; 8] = "failed";
var rk_returnValue: [u8; 16] = "returnValue";
var rk_structLogs: [u8; 16] = "structLogs";
var rk_pc: [u8; 4] = "pc";
var rk_op: [u8; 4] = "op";
var rk_gasCost: [u8; 8] = "gasCost";
var rk_depth: [u8; 8] = "depth";
var rk_stack: [u8; 8] = "stack";
var rk_memory: [u8; 8] = "memory";
var rk_returnData: [u8; 16] = "returnData";
var rk_refund: [u8; 8] = "refund";
var rk_disableStack: [u8; 16] = "disableStack";
var rk_enableMemory: [u8; 16] = "enableMemory";
var rk_enableReturnData: [u8; 24] = "enableReturnData";
var rk_dstorage: [u8; 16] = "disableStorage";
var trl_ops: [u8; 1900] = "STOP|ADD|MUL|SUB|DIV|SDIV|MOD|SMOD|ADDMOD|MULMOD|EXP|SIGNEXTEND|Unknown|Unknown|Unknown|Unknown|LT|GT|SLT|SGT|EQ|ISZERO|AND|OR|XOR|NOT|BYTE|SHL|SHR|SAR|CLZ|Unknown|KECCAK256|Unknown|Unknown|Unknown|Unknown|Unknown|Unknown|Unknown|Unknown|Unknown|Unknown|Unknown|Unknown|Unknown|Unknown|Unknown|ADDRESS|BALANCE|ORIGIN|CALLER|CALLVALUE|CALLDATALOAD|CALLDATASIZE|CALLDATACOPY|CODESIZE|CODECOPY|GASPRICE|EXTCODESIZE|EXTCODECOPY|RETURNDATASIZE|RETURNDATACOPY|EXTCODEHASH|BLOCKHASH|COINBASE|TIMESTAMP|NUMBER|DIFFICULTY|GASLIMIT|CHAINID|SELFBALANCE|BASEFEE|BLOBHASH|BLOBBASEFEE|Unknown|Unknown|Unknown|Unknown|Unknown|POP|MLOAD|MSTORE|MSTORE8|SLOAD|SSTORE|JUMP|JUMPI|PC|MSIZE|GAS|JUMPDEST|TLOAD|TSTORE|MCOPY|PUSH0|PUSH1|PUSH2|PUSH3|PUSH4|PUSH5|PUSH6|PUSH7|PUSH8|PUSH9|PUSH10|PUSH11|PUSH12|PUSH13|PUSH14|PUSH15|PUSH16|PUSH17|PUSH18|PUSH19|PUSH20|PUSH21|PUSH22|PUSH23|PUSH24|PUSH25|PUSH26|PUSH27|PUSH28|PUSH29|PUSH30|PUSH31|PUSH32|DUP1|DUP2|DUP3|DUP4|DUP5|DUP6|DUP7|DUP8|DUP9|DUP10|DUP11|DUP12|DUP13|DUP14|DUP15|DUP16|SWAP1|SWAP2|SWAP3|SWAP4|SWAP5|SWAP6|SWAP7|SWAP8|SWAP9|SWAP10|SWAP11|SWAP12|SWAP13|SWAP14|SWAP15|SWAP16|LOG0|LOG1|LOG2|LOG3|LOG4|Unknown|Unknown|Unknown|Unknown|Unknown|Unknown|Unknown|Unknown|Unknown|Unknown|Unknown|Unknown|Unknown|Unknown|Unknown|Unknown|Unknown|Unknown|Unknown|Unknown|Unknown|Unknown|Unknown|Unknown|Unknown|Unknown|Unknown|Unknown|Unknown|Unknown|Unknown|Unknown|Unknown|Unknown|Unknown|Unknown|Unknown|Unknown|Unknown|Unknown|Unknown|Unknown|Unknown|Unknown|Unknown|Unknown|Unknown|Unknown|Unknown|Unknown|Unknown|Unknown|Unknown|Unknown|Unknown|Unknown|Unknown|Unknown|Unknown|Unknown|Unknown|Unknown|Unknown|Unknown|Unknown|Unknown|Unknown|Unknown|Unknown|Unknown|Unknown|Unknown|Unknown|Unknown|Unknown|CREATE|CALL|CALLCODE|RETURN|DELEGATECALL|CREATE2|Unknown|Unknown|Unknown|Unknown|STATICCALL|Unknown|Unknown|REVERT|INVALID|SELFDESTRUCT|";
// revm InstructionResult names of trace.tl's TRH_* halts
var trl_halts: [u8; 400] = "|Revert|OutOfGas|OpcodeNotFound|InvalidFEOpcode|StackUnderflow|StackOverflow|InvalidJump|StateChangeDuringStaticCall|CreateContractSizeLimit|CreateContractStartingWithEF|CreateCollision|CallTooDeep|OutOfFunds|OutOfOffset|NonceOverflow|";
var trl_some: [u8; 8] = "Some(";
var trl_off: [u64; 257];
var trl_ready: u64;
var trl_nost: u64;              // disableStorage
var trl_buf: u64;               // 256 scratch

fn trl_init() -> u64 {
    if trl_ready == 1 {
        return 0;
    }
    trl_ready = 1;
    trl_buf = arena_alloc(256);
    let p = 0;
    let k = 0;
    while k < 256 fuel 256 {
        trl_off[k] = p;
        while trl_ops[p] != '|' fuel 32 {
            p = p + 1;
        }
        p = p + 1;
        k = k + 1;
    }
    trl_off[256] = p;
    return 0;
}

// Reads the struct logger's options (param i) into trace.tl's tr_st_*.
fn trl_parse(i: u64) -> u64 {
    tr_st_stack = 1;
    tr_st_mem = 0;
    tr_st_rd = 0;
    trl_nost = 0;
    if i >= rpc_np || rpc_pl[i] == 0 || load8(rpc_pa[i]) != '{' {
        return 0;
    }
    let o = rpc_pa[i];
    let oe = o + rpc_pl[i];
    if rq_get(o, oe, rk_disableStack) == 1 && rq_true(rq_vo, rq_vn) == 1 { tr_st_stack = 0; }
    if rq_get(o, oe, rk_enableMemory) == 1 && rq_true(rq_vo, rq_vn) == 1 { tr_st_mem = 1; }
    if rq_get(o, oe, rk_enableReturnData) == 1 && rq_true(rq_vo, rq_vn) == 1 { tr_st_rd = 1; }
    if rq_get(o, oe, rk_dstorage) == 1 && rq_true(rq_vo, rq_vn) == 1 { trl_nost = 1; }
    return 0;
}

fn trl_word_qty(w: u64) -> u64 {
    w_to_be(trl_buf, 0, w);
    return rj_qty_be(trl_buf, 32);
}

// The storage map step i shows: every change of its contract up to it, the
// latest value of each key, in key order.
fn trl_storage(i: u64) -> u64 {
    let a = tr_sr2(i) + 72;
    let n = 0;
    let j = 0;
    while j <= i fuel TR_MAXST {
        let r2 = tr_sr2(j);
        if (load64(r2) & (TRSF_SLOAD | TRSF_SSTORE)) != 0 && mem_eq(r2 + 72, a, 20) == 1 && trl_change(j) == 1 {
            // replace an earlier change of the same key
            let q = 0;
            let found = 0;
            while q < n fuel TR_MAXST {
                if mem_eq(tr_sr2(load64(trp_idx2 + 8 * q)) + 8, r2 + 8, 32) == 1 {
                    store64(trp_idx2 + 8 * q, j);
                    found = 1;
                    break;
                }
                q = q + 1;
            }
            if found == 0 {
                store64(trp_idx2 + 8 * n, j);
                n = n + 1;
            }
        }
        j = j + 1;
    }
    // insertion sort by key bytes
    let s = 1;
    while s < n fuel TR_MAXST {
        let v = load64(trp_idx2 + 8 * s);
        let t = s;
        while t > 0 && trs_memcmp(tr_sr2(v) + 8, tr_sr2(load64(trp_idx2 + 8 * (t - 1))) + 8, 32) == 0 fuel TR_MAXST {
            store64(trp_idx2 + 8 * t, load64(trp_idx2 + 8 * (t - 1)));
            t = t - 1;
        }
        store64(trp_idx2 + 8 * t, v);
        s = s + 1;
    }
    rj_key(rk_storage);
    rj_obj();
    let q = 0;
    while q < n fuel TR_MAXST {
        let r2 = tr_sr2(load64(trp_idx2 + 8 * q));
        // the key as an object key
        let b = trl_buf + 64;
        store8(b, '0');
        store8(b + 1, 'x');
        let x = 0;
        while x < 32 fuel 32 {
            store8(b + 2 + 2 * x, trf_nib(load8(r2 + 8 + x) >> 4));
            store8(b + 3 + 2 * x, trf_nib(load8(r2 + 8 + x) & 15));
            x = x + 1;
        }
        store8(b + 66, 0);
        rj_key(b);
        rj_hex(r2 + 40, 32);
        q = q + 1;
    }
    return rj_end_obj();
}

// 1 when step i records a storage change: an SLOAD or SSTORE that did not
// halt (tempo's reth shows the map on those steps alone).
fn trl_change(i: u64) -> u64 {
    if (load64(tr_sr2(i)) & (TRSF_SLOAD | TRSF_SSTORE)) == 0 {
        return 0;
    }
    return trl_halt(i) == TRH_NONE;
}

// The halt of step i (TRH_NONE unless it ended its frame exceptionally).
fn trl_halt(i: u64) -> u64 {
    let r2 = tr_sr2(i);
    if load64(r2 + 96) != 1 || load64(r2 + 104) == 0 {
        return TRH_NONE;
    }
    let h = load64(tr_fr(load64(r2 + 104) - 1) + TRF_HALT);
    if h == TRH_REVERT {
        return TRH_NONE;
    }
    return h;
}

// The returned bytes of the tx (struct logger "returnValue").
fn trl_return_value() -> u64 {
    if tr_nf == 0 {
        return rj_hex(trl_buf, 0);
    }
    let f = 0;
    if tr_batch == 1 {
        let l = load64(tr_fr(0) + TRF_LAST);
        if l == 0 {
            return rj_hex(trl_buf, 0);
        }
        f = l - 1;
    }
    let r = tr_fr(f);
    let st = load64(r + TRF_ST);
    if st != EV_OK && st != EV_REVERT {
        return rj_hex(trl_buf, 0);
    }
    return rj_hex(tr_heap + load64(r + TRF_OUT), load64(r + TRF_OUTN));
}

fn trf_struct() -> u64 {
    trl_init();
    rj_obj();
    rj_key(rk_failed);
    let failed = 1;
    if tr_batch == 0 && tr_nf > 0 && load64(tr_fr(0) + TRF_ST) == EV_OK {
        failed = 0;
    }
    if tr_nf == 0 && if_success == 1 {
        failed = 0;
    }
    rj_bool(failed);
    rj_key(rk_gas);
    rj_num(if_gas_used);
    rj_key(rk_returnValue);
    trl_return_value();
    rj_key(rk_structLogs);
    rj_arr();
    let i = 0;
    let n = tr_nst;
    if tr_batch == 1 {
        n = 0;                       // the batch root has no steps of its own
    }
    while i < n fuel TR_MAXST {
        let r = tr_sr(i);
        let r2 = tr_sr2(i);
        let op = load64(r + 8);
        rj_obj();
        rj_key(rk_pc);
        rj_num(load64(r));
        rj_key(rk_op);
        rj_str(bufaddr(trl_ops) + trl_off[op], trl_off[op + 1] - trl_off[op] - 1);
        rj_key(rk_gas);
        rj_num(load64(r + 16));
        // revm spends all the gas of a step that runs out of it
        let h = trl_halt(i);
        rj_key(rk_gasCost);
        if h == TRH_OOG {
            rj_num(load64(r + 16));
        } else {
            rj_num(load64(r + 24));
        }
        rj_key(rk_depth);
        rj_num(load64(r + 32));
        if h != TRH_NONE {
            if h != TRH_REVERT {
                let b = trl_buf + 128;
                let n = 0;
                while n < 5 fuel 5 {
                    store8(b + n, trl_some[n]);
                    n = n + 1;
                }
                let p = 0;
                let k = 0;
                while k < h fuel 32 {
                    while trl_halts[p] != '|' fuel 64 {
                        p = p + 1;
                    }
                    p = p + 1;
                    k = k + 1;
                }
                while trl_halts[p] != '|' fuel 64 {
                    store8(b + n, trl_halts[p]);
                    n = n + 1;
                    p = p + 1;
                }
                store8(b + n, ')');
                rj_key(rk_error2);
                rj_str(b, n + 1);
            }
        }
        if tr_st_stack == 1 {
            rj_key(rk_stack);
            rj_arr();
            let s = 0;
            while s < load64(r + 56) fuel 1025 {
                trl_word_qty(tr_heap + load64(r + 48) + 32 * s);
                s = s + 1;
            }
            rj_end_arr();
        }
        if tr_st_rd == 1 && load64(r + 88) > 0 {
            rj_key(rk_returnData);
            rj_hex(tr_heap + load64(r + 80), load64(r + 88));
        }
        if tr_st_mem == 1 && load64(r + 72) > 0 {
            rj_key(rk_memory);
            rj_arr();
            let m = 0;
            while m < load64(r + 72) fuel 67108864 {
                rj_hex(tr_heap + load64(r + 64) + m, 32);
                m = m + 32;
            }
            rj_end_arr();
        }
        if trl_nost == 0 && trl_change(i) == 1 {
            trl_storage(i);
        }
        if load64(r + 40) != 0 {
            rj_key(rk_refund);
            rj_num(load64(r + 40));
        }
        rj_end_obj();
        i = i + 1;
    }
    rj_end_arr();
    return rj_end_obj();
}
