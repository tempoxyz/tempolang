// eth_call and eth_estimateGas (lane rpc-call) over the follower's latest
// state: the full state after the last imported block (node/state_full.tl)
// and that block's env (import.tl's imp_env), as reth answers "latest"
// (rpc-eth-api helpers/call.rs prepare_call_env, estimate.rs, with Tempo's
// overrides in tempo crates/node/src/rpc/mod.rs and error.rs).
//
//   rpc_eth_call(o, oe) -> 0 / 1       o..oe: the call object
//   rpc_eth_estimate(o, oe) -> 0 / 1
//
// On success the result value is written with the rj_* writer
// (node/rpc_json.tl); on failure the error goes through rpc_fail /
// rpc_fail_buf / rpc_set_data (node/rpc.tl, or node/rpc_err_stub.tl).
//
// Each execution is a synthetic transaction of the request (legacy when it
// names gasPrice or no fee at all, 1559 for maxFeePerGas /
// maxPriorityFeePerGas, 2930 for a legacy request with an access list)
// encoded and decoded through the node codec, run by handler.tl's exec_tx
// inside a block opened on the committed state and dropped afterwards
// (state_begin_block .. state_abort), so the state is left exactly as it
// was. Simulation mode (tx.tl tz_rpc, handler.tl hd_rpc): reth's call env
// removes the block gas limit, the EIP-7825 cap, the base fee and EIP-3607
// checks, and FEE_CHARGE (nothing collected, no balance check); the nonce is
// the sender's own. An eth_call with no fee (gas price 0) runs with base fee 0.

const RC_GASCAP = 50000000;     // reth RPC_DEFAULT_GAS_CAP (--rpc.gascap)
const RC_DCAP = 16777216;       // call data bytes
const RC_OUTCAP = 16777216;     // return data bytes
const RC_ALB = 131072;          // 32 * RC_ALMAX: rc_al_a's bytes
const RC_ALMAX = 4096;          // access list addresses (a request's: 64; node/rpc_access.tl's answers more)
const RC_AKMAX = 16384;         // access list keys
const RC_STIPEND = 2300;        // CALL_STIPEND_GAS (estimate's optimistic limit)
const RC_MIN_GAS = 21000;       // MIN_TRANSACTION_GAS
const RC_CMAX = 64;             // calls of an AA request

// rc_exec outcomes
const RC_OK = 0;                // success: rc_out / rc_on
const RC_REVERT = 1;            // revert: rc_out / rc_on the revert data
const RC_HALT = 2;              // exceptional halt (rc_halt)
const RC_INVALID = 3;           // not executable: rc_txerr / rc_fee_err
const RC_NA = 4;                // the node cannot execute it (unavailable seam)

var rc_inited: u64;
var rc_w: u64;                  // scratch words rc_w + 32k, k < 16
var rc_from: [u8; 32];          // 20 used
var rc_to: u64;
var rc_has_to: u64;
var rc_data: u64;               // mmap RC_DCAP
var rc_dlen: u64;
var rc_has_gas: u64;
var rc_gas: u64;
var rc_has_gp: u64;
var rc_gp: u64;                 // 32-byte BE words
var rc_has_mf: u64;
var rc_mf: u64;
var rc_has_mp: u64;
var rc_mp: u64;
var rc_value: u64;
var rc_al_n: u64;
var rc_al_a: u64;               // 32 per address (20 used)

// Address i of the request's access list (its 20 bytes).
// (halts before rc_init and on i >= RC_ALMAX)
@total @span(return, 20) fn rc_al_at(i: u64) -> u64 {
    if rc_al_a == 0 {
        rt_fatal(99);
    }
    if i >= RC_ALMAX {
        rt_fatal(99);
    }
    return mem_sl(rc_al_a, RC_ALB, 32 * i, 20);
}
var rc_al_k0: [u64; RC_ALMAX];  // first key index of each address
var rc_al_kn: [u64; RC_ALMAX];
var rc_ak: u64;                 // 32 per key
var rc_ak_n: u64;
var rc_aeo: [u64; 64];          // outer access list elements (rq_elems reuses its arrays)
var rc_aen: [u64; 64];
var rc_env: u64;                // BE_SIZE: the env of the simulated block
var rc_zero_bf: u64;            // run with base fee 0
var rc_ty: TxType;                // synthetic tx type
var rc_txb: u64;                // its encoding (mmap)
var rc_out: u64;                // mmap RC_OUTCAP
var rc_on: u64;
var rc_used: u64;               // gas used (refund applied, floor)
var rc_refund: u64;
var rc_txerr: u64;              // TXERR_* of an RC_INVALID
var rc_fee_err: u64;            // handler.tl hd_fc_last of an RC_INVALID (1 not TIP-20, 2 not USD); 4: no fee token covers the fee
var rc_halt: u64;               // RC_HALT reason (RH_*)
var rc_bal: u64;                // 32
var rc_ch: u64;                 // 32
var rc_msg: u64;                // message buffer
var rc_mn: u64;
var rc_ka: u64;                 // 20 bytes: created address
// Tempo AA requests (TempoTransactionRequest::has_aa_fields): a 0x76
// transaction of calls ++ [the to call], a mock secp256k1 signature
var rc_aa: u64;
var rc_ft: u64;                 // 32: feeToken (20 used)
var rc_has_ft: u64;
var rc_nk: u64;                 // 32: nonceKey
var rc_vb: u64;
var rc_va: u64;
var rc_nc: u64;                 // calls (the to call not counted)
var rc_c_to: u64;               // 32 per call (20 used)
var rc_c_hto: [u64; RC_CMAX];
var rc_c_val: u64;              // 32 per call
var rc_c_d: [u64; RC_CMAX];     // data offset in rc_data
var rc_c_n: [u64; RC_CMAX];
var rc_ceo: [u64; RC_CMAX];
var rc_cen: [u64; RC_CMAX];
var rc_inv: u64;                // handler.tl hd_inv_last of an invalid AA request
var rc_freq: u64;               // 32: InsufficientFeeTokenBalance fee
var rc_fhave: u64;              // 32: and balance

// (rc_et_init's error table is parsed on first use, by rc_fail_revert.)
@total fn rc_init() -> u64 {
    if rc_inited == 1 {
        return 0;
    }
    rc_inited = 1;
    rc_w = nd_alloc(32 * 16);
    rc_to = nd_alloc(32);
    rc_data = nd_mmap(RC_DCAP);
    rc_gp = nd_alloc(32);
    rc_mf = nd_alloc(32);
    rc_mp = nd_alloc(32);
    rc_value = nd_alloc(32);
    rc_al_a = nd_alloc(RC_ALB);
    rc_ak = nd_alloc(32 * RC_AKMAX);
    rc_env = nd_alloc(BE_SIZE);
    rc_txb = nd_mmap(RC_DCAP + 1048576);
    rc_out = nd_mmap(RC_OUTCAP);
    rc_bal = nd_alloc(32);
    rc_ch = nd_alloc(32);
    rc_msg = nd_alloc(65536 + 256);
    rc_ka = nd_alloc(32);
    rc_freq = nd_alloc(32);
    rc_ft = nd_alloc(32);
    rc_nk = nd_alloc(32);
    rc_c_to = nd_alloc(32 * RC_CMAX);
    rc_c_val = nd_alloc(32 * RC_CMAX);
    rc_fhave = nd_alloc(32);
    return 0;
}

@total @pre(k <= 15) fn rc_tw(k: u64) -> u64 {
    return rc_w + 32 * k;
}

@total fn rc_min(a: u64, b: u64) -> u64 {
    if a < b {
        return a;
    }
    return b;
}

// ---- messages ------------------------------------------------------------------

@total fn rc_m_reset() -> u64 {
    rc_mn = 0;
    return 0;
}

fn rc_m_b(c: u64) -> u64 {
    let n = rc_mn;
    if n < 65536 {
        store8(rc_msg + n, c & 255);
        rc_mn = n + 1;
    }
    return 0;
}

fn rc_m_lit(s: u64) -> u64 {
    let i = 0;
    while load8(s + i) != 0 fuel 65536 {
        rc_m_b(load8(s + i));
        i = i + 1;
    }
    return 0;
}

@span(p, n) @pre(n <= 16777216) fn rc_m_bytes(p: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 16777216 {
        rc_m_b(load8(p + i));
        i = i + 1;
    }
    return 0;
}

var rc_dd: [u8; 96];
fn rc_m_dec(v: u64) -> u64 {
    if v == 0 {
        return rc_m_b('0');
    }
    let k = 0;
    while v > 0 && k < 24 fuel 24 {
        rc_dd[k] = '0' + v % 10;
        v = v / 10;
        k = k + 1;
    }
    while k > 0 fuel 24 {
        k = k - 1;
        if k < 24 {
            rc_m_b(rc_dd[k]);
        }
    }
    return 0;
}

// Decimal of the 32-byte big-endian word at p (long division by 10 on a copy).
var rc_dw: [u8; 32];
fn rc_m_dec256(p: u64) -> u64 {
    let i = 0;
    while i < 32 fuel 32 {
        rc_dw[i] = load8(p + i);
        i = i + 1;
    }
    let k = 0;
    while k < 80 fuel 80 {
        let r = 0;
        let nz = 0;
        i = 0;
        while i < 32 fuel 32 {
            let cur = r * 256 + rc_dw[i];
            rc_dw[i] = cur / 10;
            r = cur % 10;
            if rc_dw[i] != 0 {
                nz = 1;
            }
            i = i + 1;
        }
        rc_dd[k] = '0' + r;
        k = k + 1;
        if nz == 0 {
            break;
        }
    }
    if k > 80 {
        k = 80;
    }
    while k > 0 fuel 96 {
        k = k - 1;
        rc_m_b(rc_dd[k]);
    }
    return 0;
}

@pre(d <= 15) fn rc_m_nib(d: u64) -> u64 {
    return rc_m_b(hex_nib(d));
}

@span(p, n) @pre(n <= 65536) fn rc_m_hex(p: u64, n: u64) -> u64 {
    rc_m_b('0');
    rc_m_b('x');
    let i = 0;
    while i < n fuel 65536 {
        rc_m_nib(load8(p + i) >> 4);
        rc_m_nib(load8(p + i) & 15);
        i = i + 1;
    }
    return 0;
}

// A word as hex without leading zeros ({:x}).
fn rc_m_hexw(w: u64) -> u64 {
    let i = 0;
    while i < 31 && load8(w + i) == 0 fuel 32 {
        i = i + 1;
    }
    let b = load8(w + i);
    if b >= 16 {
        rc_m_nib(b >> 4);
    }
    rc_m_nib(b & 15);
    i = i + 1;
    while i < 32 fuel 32 {
        rc_m_nib(load8(w + i) >> 4);
        rc_m_nib(load8(w + i) & 15);
        i = i + 1;
    }
    return 0;
}

// EIP-55 checksummed address (alloy's Address Display).
var rc_cs: [u8; 48];
var rc_csh: [u8; 32];
fn rc_m_addr_cs(a20: u64) -> u64 {
    let i = 0;
    while i < 20 fuel 20 {
        let b = load8(a20 + i);
        let h = b >> 4;
        let l = b & 15;
        if h < 10 {
            rc_cs[2 * i] = '0' + h;
        } else {
            rc_cs[2 * i] = 'a' + h - 10;
        }
        if l < 10 {
            rc_cs[2 * i + 1] = '0' + l;
        } else {
            rc_cs[2 * i + 1] = 'a' + l - 10;
        }
        i = i + 1;
    }
    keccak256(bufaddr(rc_cs), 40, bufaddr(rc_csh));
    rc_m_b('0');
    rc_m_b('x');
    i = 0;
    while i < 40 fuel 40 {
        let c = rc_cs[i];
        let hn = rc_csh[i / 2];
        if i % 2 == 0 {
            hn = hn >> 4;
        } else {
            hn = hn & 15;
        }
        if c >= 'a' && hn >= 8 {
            c = c - 32;
        }
        rc_m_b(c);
        i = i + 1;
    }
    return 0;
}

fn rc_fail_msg(neg: u64, code: u64) -> u64 {
    return rpc_fail_buf(neg, code, rc_msg, rc_mn);
}

// ---- request -------------------------------------------------------------------

var rc_k_from: [u8; 8] = "from";
var rc_k_to: [u8; 8] = "to";
var rc_k_gas: [u8; 8] = "gas";
var rc_k_gp: [u8; 16] = "gasPrice";
var rc_k_mf: [u8; 16] = "maxFeePerGas";
var rc_k_mp: [u8; 24] = "maxPriorityFeePerGas";
var rc_k_value: [u8; 8] = "value";
var rc_k_data: [u8; 8] = "data";
var rc_k_input: [u8; 8] = "input";
var rc_k_al: [u8; 16] = "accessList";
var rc_k_addr: [u8; 8] = "address";
var rc_k_keys: [u8; 16] = "storageKeys";
var rc_lnull: [u8; 8] = "null";
var rc_m_badp: [u8; 32] = "invalid call object";
var rc_m_both: [u8; 72] = "both gasPrice and (maxFeePerGas or maxPriorityFeePerGas) specified";
var rc_m_dboth: [u8; 64] = "both \"data\" and \"input\" are set and not equal";

// The value of key k in o..oe when present and not null (rq_vo / rq_vn).
fn rc_get(o: u64, oe: u64, k: u64) -> u64 {
    if rq_get(o, oe - o, k) == 0 {
        return 0;
    }
    if rq_vn == 4 && rq_eq(rq_vo, 4, rc_lnull) == 1 {
        return 0;
    }
    return 1;
}

// A quantity at key k as a word at dst: 0 absent, 1 present, 2 malformed.
fn rc_word_opt(o: u64, oe: u64, k: u64, dst: u64) -> u64 {
    hd_zero(dst, 32);
    if rc_get(o, oe, k) == 0 {
        return 0;
    }
    if rq_word(rq_vo, rq_vn, dst) != 0 {
        return 2;
    }
    return 1;
}

fn rc_parse(o: u64, oe: u64) -> u64 {
    rc_init();
    hd_zero(bufaddr(rc_from), 32);
    hd_zero(rc_to, 32);
    rc_has_to = 0;
    rc_dlen = 0;
    rc_has_gas = 0;
    rc_gas = 0;
    rc_al_n = 0;
    rc_ak_n = 0;
    let i = 0;
    let p = rq_ws(o, oe - o);
    if p >= oe || load8(p) != '{' {
        return rpc_fail(1, 32602, rc_m_badp, 32);
    }
    if rc_get(o, oe, rc_k_from) == 1 {
        if rq_hex(rq_vo, rq_vn, bufaddr(rc_from), 20) != 20 {
            return rpc_fail(1, 32602, rc_m_badp, 32);
        }
    }
    if rc_get(o, oe, rc_k_to) == 1 {
        if rq_hex(rq_vo, rq_vn, rc_to, 20) != 20 {
            return rpc_fail(1, 32602, rc_m_badp, 32);
        }
        rc_has_to = 1;
    }
    if rc_get(o, oe, rc_k_gas) == 1 {
        rc_gas = rq_qty(rq_vo, rq_vn);
        if rq_bad == 1 {
            return rpc_fail(1, 32602, rc_m_badp, 32);
        }
        rc_has_gas = 1;
    }
    rc_has_gp = rc_word_opt(o, oe, rc_k_gp, rc_gp);
    rc_has_mf = rc_word_opt(o, oe, rc_k_mf, rc_mf);
    rc_has_mp = rc_word_opt(o, oe, rc_k_mp, rc_mp);
    let hv = rc_word_opt(o, oe, rc_k_value, rc_value);
    if rc_has_gp == 2 || rc_has_mf == 2 || rc_has_mp == 2 || hv == 2 {
        return rpc_fail(1, 32602, rc_m_badp, 32);
    }
    if rc_has_gp == 1 && (rc_has_mf == 1 || rc_has_mp == 1) {
        return rpc_fail(1, 32602, rc_m_both, 72);
    }
    // input wins over data; both set and different is an error
    let hi = rc_get(o, oe, rc_k_input);
    let io = rq_vo;
    let inn = rq_vn;
    let hd = rc_get(o, oe, rc_k_data);
    if hi == 1 {
        let n = rq_hex(io, inn, rc_data, RC_DCAP);
        if n == 4294967295 {
            return rpc_fail(1, 32602, rc_m_badp, 32);
        }
        rc_dlen = n;
        if hd == 1 {
            if rq_vn != inn || mem_eq(rq_vo, io, inn) == 0 {
                return rpc_fail(1, 32602, rc_m_dboth, 64);
            }
        }
    } else if hd == 1 {
        let n = rq_hex(rq_vo, rq_vn, rc_data, RC_DCAP);
        if n == 4294967295 {
            return rpc_fail(1, 32602, rc_m_badp, 32);
        }
        rc_dlen = n;
    }
    if rc_get(o, oe, rc_k_al) == 1 {
        let ae = rq_vo + rq_vn;
        let na = rq_elems(rq_vo, ae - rq_vo);
        if na == 4294967295 || na > RC_ALMAX {
            return rpc_fail(1, 32602, rc_m_badp, 32);
        }
        i = 0;
        while i < na fuel 64 {
            rc_aeo[i] = rq_eo[i];
            rc_aen[i] = rq_en[i];
            i = i + 1;
        }
        i = 0;
        while i < na fuel 64 {
            let eo = rc_aeo[i];
            let ee = eo + rc_aen[i];
            if rc_get(eo, ee, rc_k_addr) == 0 || rq_hex(rq_vo, rq_vn, rc_al_a + 32 * i, 20) != 20 {
                return rpc_fail(1, 32602, rc_m_badp, 32);
            }
            rc_al_k0[i] = rc_ak_n;
            rc_al_kn[i] = 0;
            if rc_get(eo, ee, rc_k_keys) == 1 {
                let nk = rq_elems(rq_vo, rq_vn);
                if nk == 4294967295 || nk > 64 || rc_ak_n + nk > RC_AKMAX {
                    return rpc_fail(1, 32602, rc_m_badp, 32);
                }
                let j = 0;
                while j < nk fuel 64 {
                    if rq_hex(rq_eo[j], rq_en[j], rc_ak + 32 * rc_ak_n, 32) != 32 {
                        return rpc_fail(1, 32602, rc_m_badp, 32);
                    }
                    rc_ak_n = rc_ak_n + 1;
                    j = j + 1;
                }
                rc_al_kn[i] = nk;
            }
            i = i + 1;
        }
        rc_al_n = na;
    }
    return rc_parse_aa(o, oe);
}

var rc_k_ft: [u8; 16] = "feeToken";
var rc_k_nk: [u8; 16] = "nonceKey";
var rc_k_calls: [u8; 8] = "calls";
var rc_k_vb: [u8; 16] = "validBefore";
var rc_k_va: [u8; 16] = "validAfter";
var rc_k_un1: [u8; 8] = "keyType";
var rc_k_un2: [u8; 8] = "keyData";
var rc_k_un3: [u8; 8] = "keyId";
var rc_k_un4: [u8; 24] = "keyAuthorization";
var rc_k_un5: [u8; 24] = "aaAuthorizationList";
var rc_k_un6: [u8; 24] = "feePayerSignature";
var rc_m_unsup: [u8; 64] = "unsupported Tempo call field (keys, authorizations, sponsor)";
var rc_m_invp: [u8; 16] = "Invalid params";
var rc_m_noval: [u8; 56] = "\"missing field `value` at line 1 column ";
var rc_m_nocall: [u8; 56] = "Missing 'calls' or 'to' field for Tempo transaction.";

// The Tempo fields of the call object.
fn rc_parse_aa(o: u64, oe: u64) -> u64 {
    rc_aa = 0;
    rc_has_ft = 0;
    rc_nc = 0;
    rc_vb = 0;
    rc_va = 0;
    hd_zero(rc_nk, 32);
    if rc_get(o, oe, rc_k_un1) + rc_get(o, oe, rc_k_un2) + rc_get(o, oe, rc_k_un3) + rc_get(o, oe, rc_k_un4) + rc_get(o, oe, rc_k_un5) + rc_get(o, oe, rc_k_un6) != 0 {
        return rpc_fail(1, 32603, rc_m_unsup, 64);
    }
    if rc_get(o, oe, rc_k_ft) == 1 {
        hd_zero(rc_ft, 32);
        if rq_hex(rq_vo, rq_vn, rc_ft, 20) != 20 {
            return rpc_fail(1, 32602, rc_m_badp, 32);
        }
        rc_has_ft = 1;
        rc_aa = 1;
    }
    let h = rc_word_opt(o, oe, rc_k_nk, rc_nk);
    if h == 2 {
        return rpc_fail(1, 32602, rc_m_badp, 32);
    }
    if h == 1 {
        rc_aa = 1;
    }
    if rc_get(o, oe, rc_k_vb) == 1 {
        rc_vb = rq_qty(rq_vo, rq_vn);
        if rq_bad == 1 {
            return rpc_fail(1, 32602, rc_m_badp, 32);
        }
        rc_aa = 1;
    }
    if rc_get(o, oe, rc_k_va) == 1 {
        rc_va = rq_qty(rq_vo, rq_vn);
        if rq_bad == 1 {
            return rpc_fail(1, 32602, rc_m_badp, 32);
        }
        rc_aa = 1;
    }
    if rc_get(o, oe, rc_k_calls) == 1 {
        let nc = rq_elems(rq_vo, rq_vn);
        if nc == 4294967295 || nc > RC_CMAX - 1 {
            return rpc_fail(1, 32602, rc_m_badp, 32);
        }
        let i = 0;
        while i < nc fuel RC_CMAX {
            rc_ceo[i] = rq_eo[i];
            rc_cen[i] = rq_en[i];
            i = i + 1;
        }
        let used = rc_dlen;
        i = 0;
        while i < nc fuel RC_CMAX {
            let co = rc_ceo[i];
            let ce = co + rc_cen[i];
            rc_c_hto[i] = 0;
            hd_zero(rc_c_to + 32 * i, 32);
            if rc_get(co, ce, rc_k_to) == 1 {
                if rq_hex(rq_vo, rq_vn, rc_c_to + 32 * i, 20) != 20 {
                    return rpc_fail(1, 32602, rc_m_badp, 32);
                }
                rc_c_hto[i] = 1;
            }
            let hvv = rc_word_opt(co, ce, rc_k_value, rc_c_val + 32 * i);
            if hvv == 2 {
                return rpc_fail(1, 32602, rc_m_badp, 32);
            }
            if hvv == 0 && rq_get(co, ce - co, rc_k_value) == 0 {
                // Call { to, value, input }: value is required (serde)
                rpc_fail(1, 32602, rc_m_invp, 16);
                if rpc_req_base != 0 && ce > rpc_req_base {
                    rc_m_reset();
                    rc_m_lit(rc_m_noval);
                    rc_m_dec(ce - rpc_req_base);
                    rc_m_b('"');
                    rpc_set_data_json(rc_msg, rc_mn);
                }
                return 1;
            }
            rc_c_d[i] = used;
            rc_c_n[i] = 0;
            let hd = rc_get(co, ce, rc_k_input);
            if hd == 0 {
                hd = rc_get(co, ce, rc_k_data);
            }
            if hd == 1 {
                let n = rq_hex(rq_vo, rq_vn, rc_data + used, RC_DCAP - used);
                if n == 4294967295 {
                    return rpc_fail(1, 32602, rc_m_badp, 32);
                }
                rc_c_n[i] = n;
                used = used + n;
            }
            i = i + 1;
        }
        rc_nc = nc;
        if nc > 0 {
            rc_aa = 1;
        }
    }
    if rc_aa == 1 && rc_nc == 0 && rc_has_to == 0 {
        return rpc_fail(1, 32602, rc_m_nocall, 56);
    }
    return 0;
}

// ---- fees ----------------------------------------------------------------------

// reth request_gas_price: gasPrice, else min(maxFee or MAX, base fee +
// priority) when either is given, else 0; as a word in d.
fn rc_req_price(d: u64) -> u64 {
    if rc_has_gp == 1 {
        w_from_be(d, rc_gp, 0, 32);
        return 0;
    }
    if rc_has_mf == 0 && rc_has_mp == 0 {
        w_zero(d);
        return 0;
    }
    let t = rc_tw(14);
    w_set64(t, load64(rc_benv + BE_BASE_FEE));
    let p = rc_tw(15);
    w_from_be(p, rc_mp, 0, 32);
    w_add(t, t, p);
    if rc_has_mf == 1 {
        w_from_be(d, rc_mf, 0, 32);
        if w_lt(t, d) {
            w_copy(d, t);
        }
    } else {
        w_copy(d, t);
    }
    return 0;
}

// The max fee per gas of the request as a word in d (gasPrice for legacy;
// base fee + priority when maxFeePerGas is absent).
fn rc_max_fee(d: u64) -> u64 {
    if rc_has_gp == 1 {
        w_from_be(d, rc_gp, 0, 32);
    } else if rc_has_mf == 1 {
        w_from_be(d, rc_mf, 0, 32);
    } else if rc_has_mp == 1 {
        let p = rc_tw(15);
        w_set64(d, load64(rc_benv + BE_BASE_FEE));
        w_from_be(p, rc_mp, 0, 32);
        w_add(d, d, p);
    } else {
        w_zero(d);
    }
    return 0;
}

var rc_m_feecap: [u8; 48] = "max fee per gas less than block base fee";
var rc_m_tip: [u8; 64] = "max priority fee per gas higher than max fee per gas";

// reth CallFees::ensure_fees checks for a 1559 request.
fn rc_fee_checks() -> u64 {
    if rc_has_gp == 1 || rc_has_mf == 0 {
        return 0;
    }
    let mf = rc_tw(12);
    let mp = rc_tw(13);
    w_from_be(mf, rc_mf, 0, 32);
    w_from_be(mp, rc_mp, 0, 32);
    let bf = rc_tw(14);
    w_set64(bf, load64(rc_benv + BE_BASE_FEE));
    if (w_is_zero(mf) == 0 || w_is_zero(mp) == 0) && w_lt(mf, bf) {
        return rpc_fail(1, 32000, rc_m_feecap, 48);
    }
    if w_lt(mf, mp) {
        return rpc_fail(1, 32003, rc_m_tip, 64);
    }
    return 0;
}

// ---- the synthetic transaction -------------------------------------------------

// The minimal big-endian bytes of the 32-byte word at p as an RLP string.
fn rc_enc_w(p: u64) -> u64 {
    let i = 0;
    while i < 32 && load8(p + i) == 0 fuel 32 {
        i = i + 1;
    }
    return enc_str(p + i, 32 - i);
}

fn rc_enc_al() -> u64 {
    let b = enc_list_begin();
    let i = 0;
    while i < rc_al_n fuel RC_ALMAX {
        let it = enc_list_begin();
        enc_str(rc_al_a + 32 * i, 20);
        let kb = enc_list_begin();
        let j = 0;
        while j < rc_al_kn[i] fuel RC_AKMAX {
            enc_str(rc_ak + 32 * (rc_al_k0[i] + j), 32);
            j = j + 1;
        }
        enc_list_end(kb);
        enc_list_end(it);
        i = i + 1;
    }
    return enc_list_end(b);
}

// Encodes the request as a transaction (nonce, gas limit gl) and decodes it
// into a codec pool slot; returns the slot, or POOL when it does not decode.
// The bytes live in rc_txb (the pool's spans point there), not in the
// shared encoder buffer the handler reuses.
fn rc_build_tx(nonce: u64, gl: u64) -> u64 {
    if rc_aa == 1 {
        return rc_build_aa(nonce, gl);
    }
    enc_init();
    let ty = TxType.Legacy;
    if rc_has_gp == 0 && (rc_has_mf == 1 || rc_has_mp == 1) {
        ty = TxType.Eip1559;
    } else if rc_al_n > 0 {
        ty = TxType.Eip2930;
    }
    rc_ty = ty;
    let b = enc_list_begin();
    if ty != TxType.Legacy {
        enc_u64(load64(imp_env + BE_CHAIN_ID));
    }
    enc_u64(nonce);
    if ty == TxType.Eip1559 {
        let mf = rc_tw(10);
        rc_max_fee(mf);
        let mb = rc_tw(9);
        w_to_be(mb, 0, mf);
        rc_enc_w(rc_mp);
        rc_enc_w(mb);
    } else {
        rc_enc_w(rc_gp);
    }
    enc_u64(gl);
    if rc_has_to == 1 {
        enc_str(rc_to, 20);
    } else {
        enc_byte(0x80);
    }
    rc_enc_w(rc_value);
    enc_str(rc_data, rc_dlen);
    if ty != TxType.Legacy {
        rc_enc_al();
        enc_bool(0);
    } else {
        enc_u64(27);
    }
    enc_byte(0x80);
    enc_byte(0x80);
    enc_list_end(b);
    return rc_dec(ty, wp);
}

// Decodes the typed (ty != 0: wb holds the list after the type byte) or
// legacy transaction of n bytes in wb into a pool slot (POOL on failure):
// rc_txb holds [string header][type][list] for a typed tx (a block body's
// form), the bare list for legacy.
fn rc_dec(ty: TxType, n: u64) -> u64 {
    let s = 0;
    if ty == TxType.Legacy {
        mem_copy(rc_txb + 16, wb, n);
        s = 16;
    } else {
        store8(rc_txb + 16, ty);
        mem_copy(rc_txb + 17, wb, n);
        n = n + 1;
        if n <= 55 {
            store8(rc_txb + 15, 0x80 + n);
            s = 15;
        } else {
            let nl = be_len(n);
            store8(rc_txb + 15 - nl, 0x80 + 55 + nl);
            let k = 0;
            while k < nl fuel 8 {
                store8(rc_txb + 16 - nl + k, (n >> (8 * (nl - 1 - k))) & 255);
                k = k + 1;
            }
            s = 15 - nl;
        }
        n = n + 16 - s;
    }
    let t = pool_alloc(1);
    if t >= POOL {
        return POOL;
    }
    codec_err = 0;
    if dec_tx(DEC_DEP, t, rc_txb + s, n) != 0 {
        return POOL;
    }
    return t;
}

var rc_sig65: [u8; 72];         // the mock signature: r = s = 0, v = 27

// The AA request as a 0x76 transaction (S_TEMPO): gasPrice sets both fee
// caps (reth_compat.rs try_into_tx_env), calls ++ [to call], no sponsor.
fn rc_build_aa(nonce: u64, gl: u64) -> u64 {
    enc_init();
    rc_ty = TxType.Tempo;
    let b = enc_list_begin();
    enc_u64(load64(imp_env + BE_CHAIN_ID));
    let mf = rc_tw(10);
    rc_max_fee(mf);
    let mb = rc_tw(9);
    w_to_be(mb, 0, mf);
    if rc_has_gp == 1 {
        rc_enc_w(mb);
    } else {
        rc_enc_w(rc_mp);
    }
    rc_enc_w(mb);
    enc_u64(gl);
    let cb = enc_list_begin();
    let i = 0;
    while i < rc_nc fuel RC_CMAX {
        let c = enc_list_begin();
        if rc_c_hto[i] == 1 {
            enc_str(rc_c_to + 32 * i, 20);
        } else {
            enc_byte(0x80);
        }
        rc_enc_w(rc_c_val + 32 * i);
        enc_str(rc_data + rc_c_d[i], rc_c_n[i]);
        enc_list_end(c);
        i = i + 1;
    }
    if rc_has_to == 1 {
        let c = enc_list_begin();
        enc_str(rc_to, 20);
        rc_enc_w(rc_value);
        enc_str(rc_data, rc_dlen);
        enc_list_end(c);
    }
    enc_list_end(cb);
    rc_enc_al();
    rc_enc_w(rc_nk);
    enc_u64(nonce);
    enc_u64(rc_vb);
    enc_u64(rc_va);
    if rc_has_ft == 1 {
        enc_str(rc_ft, 20);
    } else {
        enc_byte(0x80);
    }
    enc_byte(0x80);
    enc_byte(0xc0);
    rc_sig65[64] = 27;
    enc_str(bufaddr(rc_sig65), 65);
    enc_list_end(b);
    return rc_dec(TxType.Tempo, wp);
}

// The nonce an AA request runs with (create_txn_env): 0 for the expiring
// key, the 2D key's stored nonce, else the account's (an open block).
var rc_ns: [u8; 32];
var rc_nv: [u8; 32];
fn rc_aa_nonce(acct_nonce: u64) -> u64 {
    if rc_aa == 0 || hd_iszero(rc_nk, 32) {
        return acct_nonce;
    }
    let i = 0;
    let max = 1;
    while i < 32 fuel 32 {
        if load8(rc_nk + i) != 255 {
            max = 0;
        }
        i = i + 1;
    }
    if max == 1 {
        return 0;
    }
    hd_aa_init();
    hd_nonce_slot(bufaddr(rc_ns), bufaddr(rc_from), rc_nk);
    state_sload(hd_a_nonce, bufaddr(rc_ns), bufaddr(rc_nv));
    return hd_be64(bufaddr(rc_nv));
}

// ---- execution -----------------------------------------------------------------

const RH_OOG = 0;
const RH_FE = 1;
const RH_NOTFOUND = 2;
const RH_UNDER = 3;
const RH_OVER = 4;
const RH_JUMP = 5;
const RH_PCOOG = 6;             // PrecompileOOG
const RH_CSIZE = 7;             // CreateContractSizeLimit (evm.tl ev_halt_create 1)
const RH_CEF = 8;               // CreateContractStartingWithEF (2)
const RH_CDEP = 9;              // code deposit out of gas (3): OutOfGas

// Why a top-level frame halted, from evm.tl's ev_halt_* (the op it stopped
// at): ev_run checks an op's static gas before its stack bounds.
@total fn rc_halt_reason() -> u64 {
    if ev_halt_set == 0 {
        return RH_OOG;
    }
    let op = ev_halt_op;
    if op == 0xfe {
        return RH_FE;
    }
    if op_valid[op] == 0 {
        return RH_NOTFOUND;
    }
    let t = ev_tab[op];
    if t >= EV_TBAD {
        return RH_NOTFOUND;
    }
    if ev_halt_gas < (t & EV_M32) {
        return RH_OOG;
    }
    let sp = ev_halt_sp;
    if sp < ((t >> 32) & 255) {
        return RH_UNDER;
    }
    if sp > (t >> 40) {
        return RH_OVER;
    }
    if op == 0x56 || op == 0x57 {
        return RH_JUMP;
    }
    return RH_OOG;
}

// The address from creates at nonce, into rc_ka.
var rc_cb: [u8; 64];
var rc_ch2: [u8; 32];
fn rc_create_addr(nonce: u64) -> u64 {
    let nl = 1;
    if nonce >= 0x80 {
        nl = 1 + be_len(nonce);
    }
    rc_cb[0] = 0xc0 + 21 + nl;
    rc_cb[1] = 0x94;
    let i = 0;
    while i < 20 fuel 20 {
        rc_cb[2 + i] = load8(bufaddr(rc_from) + i);
        i = i + 1;
    }
    if nonce == 0 {
        rc_cb[22] = 0x80;
    } else if nonce < 0x80 {
        rc_cb[22] = nonce;
    } else {
        let bl = nl - 1;
        rc_cb[22] = 0x80 + bl;
        let k = 0;
        while k < bl fuel 8 {
            rc_cb[23 + k] = (nonce >> (8 * (bl - 1 - k))) & 255;
            k = k + 1;
        }
    }
    keccak256(bufaddr(rc_cb), 22 + nl, bufaddr(rc_ch2));
    mem_copy(rc_ka, bufaddr(rc_ch2) + 12, 20);
    return 0;
}

// Opens the simulated block on the committed state with the latest block's
// env (base fee 0 when rc_zero_bf); 0 ok. rc_close drops it.
// The env of the call: rc_base (imp_env, the head's, unless 0 or set by
// a caller) with the request's block overrides (node/rpc_override.tl
// ro_env), set by rc_set_env before the request is checked; the state
// overrides are written into the opened block after exec_block_begin.
var rc_save_pn: u64;
var rc_save_q: u64;
var rc_base: u64;
var rc_benv: u64;
@total fn rc_set_env() -> u64 {
    if rc_base == 0 {
        rc_base = imp_env;
    }
    rc_benv = ro_env(rc_base);
    return 0;
}

// rc_many 1 (node/rpc_trace_call.tl trace_callMany): the block stays open
// across the request's calls; each run opens at a checkpoint, and rc_close
// keeps its writes when rc_keep is 1 (the calls after see them) or reverts
// to the checkpoint.
var rc_many: u64;
var rc_keep: u64;
var rc_cp: u64;
fn rc_open() -> u64 {
    rc_save_pn = pn;
    if rc_many == 1 {
        rc_cp = state_checkpoint();
    } else if state_begin_block(load64(imp_env + BE_NUMBER) + 1, 0) != IF_OK {
        return 1;
    }
    mem_copy(rc_env, rc_benv, BE_SIZE);
    if rc_zero_bf == 1 {
        store64(rc_env + BE_BASE_FEE, 0);
    }
    // the block's own number for exec_block_begin's EIP-2935 write and
    // BLOCKHASH note; an overridden one goes in after (ro_begin)
    let nb = load64(rc_env + BE_NUMBER);
    store64(rc_env + BE_NUMBER, load64(rc_base + BE_NUMBER));
    if exec_block_begin(rc_env) != IF_OK {
        if rc_many == 1 {
            state_revert(rc_cp);
        } else {
            state_abort();
        }
        return 1;
    }
    store64(rc_env + BE_NUMBER, nb);
    ro_begin(nb);
    ro_apply();
    gas_set_fork(FORK_OSAKA, na_tempo(load64(rc_env + BE_HARDFORK)));
    return 0;
}

// InsufficientFeeTokenBalance: required max_fee, have the larger fallback
// balance (fee_manager.rs resolve_fee_token's richest candidate).
@grant(rawstate) @effect(txstate) fn rc_fee_numbers() -> u64 {
    w_to_be(rc_freq, 0, hd_rpc_mw);
    let b2 = rc_tw(9);
    hd_balance(hd_a_path, bufaddr(rc_from), rc_fhave);
    hd_balance(hd_a_ousd, bufaddr(rc_from), b2);
    let x = rc_tw(10);
    let y = rc_tw(11);
    w_from_be(x, rc_fhave, 0, 32);
    w_from_be(y, b2, 0, 32);
    if w_lt(x, y) {
        mem_copy(rc_fhave, b2, 32);
    }
    return 0;
}

fn rc_close() -> u64 {
    hd_rpc = 0;
    tz_rpc = 0;
    ro_end();
    if rc_many == 1 {
        if rc_keep == 0 {
            state_revert(rc_cp);
        }
    } else {
        state_abort();
    }
    pn = rc_save_pn;
    return 0;
}

// The request's (last) call is a CREATE: no to, or an AA batch of one call
// without one.
@total fn rc_is_create() -> u64 {
    if rc_aa == 0 {
        return rc_has_to == 0;
    }
    return rc_has_to == 0 && rc_nc == 1 && rc_c_hto[0] == 0;
}

@total fn rc_take_out(p: u64, n: u64) -> u64 {
    if n > RC_OUTCAP {
        n = RC_OUTCAP;
    }
    mem_copy(rc_out, p, n);
    rc_on = n;
    return 0;
}

// Runs the request with gas limit gl on the latest state, which is left as
// it was; returns RC_*. rc_trace 2: with exec/alist.tl's access-list step
// hook (node/rpc_access.tl). rc_tr 1: traced (node/rpc_trace_call.tl
// rc_tr_begin before the run, rc_tr_done with the tx once it ran, before
// the block is dropped).
var rc_trace: u64;
var rc_tr: u64;
@grant(txstate) fn rc_exec(gl: u64) -> u64 {
    rc_on = 0;
    rc_used = 0;
    rc_refund = 0;
    rc_txerr = 0;
    rc_fee_err = 0;
    if rc_open() != 0 {
        return RC_NA;
    }
    state_account(bufaddr(rc_from), rc_bal, rc_ch);
    let nonce = if_nonce;
    let t = rc_build_tx(rc_aa_nonce(nonce), gl);
    if t >= POOL {
        rc_close();
        return RC_NA;
    }
    hd_rpc = 1;
    hd_inv_last = 0;
    tz_rpc = 1;
    rc_save_q = if_txquiet;
    if_txquiet = 1;
    ev_halt_set = 0;
    ev_halt_create = 0;
    ev_r_out = 0;
    ev_r_len = 0;
    na_txerr = 0;
    hd_fc_last = 0;
    let et = ev_trace;
    if rc_trace != 0 {
        ev_trace = rc_trace;
    }
    if rc_tr == 1 {
        rc_tr_begin();
    }
    let r = exec_tx(t, bufaddr(rc_from), rc_env);
    if r == IF_OK && rpc_sim_missed() == 1 {
        // a read the build does not hold (witness build): no answer
        r = IF_UNAVAILABLE;
    }
    tr_on = 0;
    ev_trace = et;
    if rc_tr == 1 && r == IF_OK {
        rc_tr_done(t);
    }
    if_txquiet = rc_save_q;
    let k = RC_NA;
    if r == IF_OK {
        rc_used = if_gas_used;
        rc_refund = tz_refund;
        if tz_status == EV_OK {
            k = RC_OK;
            if rc_is_create() {
                // a create answers the deployed code
                rc_create_addr(nonce);
                if state_account(rc_ka, rc_bal, rc_ch) == IF_OK && state_code(rc_ch) == IF_OK {
                    rc_take_out(if_code, if_code_len);
                }
            } else if rc_aa == 1 {
                rc_take_out(hd_aa_out, hd_aa_outn);
            } else {
                rc_take_out(ev_r_out, ev_r_len);
            }
        } else if tz_status == EV_REVERT {
            k = RC_REVERT;
            if rc_aa == 1 {
                rc_take_out(hd_aa_out, hd_aa_outn);
            } else {
                rc_take_out(ev_r_out, ev_r_len);
            }
        } else {
            k = RC_HALT;
            rc_halt = rc_halt_reason();
            if ev_halt_set == 0 {
                if ev_halt_create != 0 {
                    rc_halt = RH_CSIZE + ev_halt_create - 1;
                } else {
                    // no frame halted: a top-level precompile ran out of gas
                    rc_halt = RH_PCOOG;
                }
            }
        }
    } else if r == IF_INVALID && rc_aa == 1 {
        k = RC_INVALID;
        rc_inv = hd_inv_last;
        rc_txerr = 0;
        rc_fee_err = 0;
        if rc_inv == 10 {
            rc_txerr = TXERR_INTRINSIC_GAS;
        } else if rc_inv == 25 {
            rc_txerr = TXERR_NONCE;
        } else if rc_inv == 31 {
            rc_fee_err = hd_fc_last;
        } else if rc_inv == 13 {
            rc_fee_err = 4;
            rc_fee_numbers();
        }
    } else if r == IF_INVALID {
        k = RC_INVALID;
        rc_txerr = na_txerr;
        if rc_txerr == TXERR_FUNDS && hd_rpc_ferr != 0 {
            rc_txerr = 0;
            rc_fee_err = hd_rpc_ferr;
            if rc_fee_err == 4 {
                rc_fee_numbers();
            }
        }
    }
    rc_close();
    return k;
}

// ---- errors --------------------------------------------------------------------

var rc_m_rev: [u8; 24] = "execution reverted";
var rc_m_colon: [u8; 4] = ": ";
var rc_m_intr: [u8; 24] = "intrinsic gas too low";
var rc_m_value: [u8; 32] = "value transfer not allowed";
var rc_m_oog: [u8; 40] = "out of gas: gas required exceeds: ";
var rc_m_evm: [u8; 16] = "EVM error: ";
var rc_m_allow: [u8; 40] = "gas required exceeds allowance (";
var rc_m_na: [u8; 40] = "the node cannot execute this call";
var rc_m_nonce: [u8; 24] = "nonce has max value";
var rc_m_invtok: [u8; 48] = "TIP20 token error: InvalidToken(InvalidToken)";
var rc_m_initcode: [u8; 32] = "max initcode size exceeded";
var rc_m_eoa: [u8; 24] = "sender is not an EOA";
var rc_m_type: [u8; 32] = "transaction type not supported";
var rc_m_notip20a: [u8; 16] = "fee token ";
var rc_m_notip20b: [u8; 64] = " is not a TIP-20 token; fee tokens must be TIP-20 tokens";
var rc_m_feebal: [u8; 32] = "insufficient fee token balance";
var rc_m_rejected: [u8; 24] = "transaction rejected";
var rc_h_fe: [u8; 24] = "InvalidFEOpcode";
var rc_h_nf: [u8; 24] = "OpcodeNotFound";
var rc_h_under: [u8; 24] = "StackUnderflow";
var rc_h_over: [u8; 24] = "StackOverflow";
var rc_h_jump: [u8; 16] = "InvalidJump";
var rc_h_csize: [u8; 32] = "CreateContractSizeLimit";
var rc_h_cef: [u8; 32] = "CreateContractStartingWithEF";
var rc_m_pcoog: [u8; 80] = "out of gas: gas exhausted during precompiled contract execution: ";
var rc_m_feebal2: [u8; 24] = ", but only have ";
var rc_m_feebal1: [u8; 48] = "insufficient fee token balance: required ";

// reth from_evm_halt(reason, gas_limit).
fn rc_fail_halt(reason: u64, gl: u64) -> u64 {
    rc_m_reset();
    if reason == RH_OOG || reason == RH_CDEP {
        rc_m_lit(rc_m_oog);
        rc_m_dec(gl);
        return rc_fail_msg(1, 32003);
    }
    if reason == RH_PCOOG {
        rc_m_lit(rc_m_pcoog);
        rc_m_dec(gl);
        return rc_fail_msg(1, 32003);
    }
    rc_m_lit(rc_m_evm);
    if reason == RH_CSIZE {
        rc_m_lit(rc_h_csize);
    } else if reason == RH_CEF {
        rc_m_lit(rc_h_cef);
    } else if reason == RH_FE {
        rc_m_lit(rc_h_fe);
    } else if reason == RH_NOTFOUND {
        rc_m_lit(rc_h_nf);
    } else if reason == RH_UNDER {
        rc_m_lit(rc_h_under);
    } else if reason == RH_OVER {
        rc_m_lit(rc_h_over);
    } else {
        rc_m_lit(rc_h_jump);
    }
    return rc_fail_msg(1, 32003);
}

var rc_j1: [u8; 48] = "{\"name\":\"FeeTokenNotTip20Error\",\"token\":\"";
var rc_j2: [u8; 4] = "\"}";
fn rc_fee_json(a20: u64) -> u64 {
    let m0 = rc_mn;
    rc_m_lit(rc_j1);
    rc_m_addr_cs(a20);
    rc_m_lit(rc_j2);
    rpc_set_data_json(rc_msg + m0, rc_mn - m0);
    rc_mn = m0;
    return 0;
}

var rc_m_aavalue: [u8; 56] = "value transfer in Tempo Transaction not allowed";
var rc_m_vb0: [u8; 64] = "expiring nonce transaction requires valid_before to be set";
var rc_m_va1: [u8; 64] = "transaction not valid yet: current block timestamp ";
var rc_m_va2: [u8; 16] = " < validAfter ";
var rc_m_vb1: [u8; 56] = "transaction expired: current block timestamp ";
var rc_m_vb2: [u8; 24] = " >= validBefore ";

var rc_m_nm: [u8; 24] = "nonce manager error: ";
var rc_m_ex1: [u8; 56] = "expiring nonce transaction expired: valid_before (";
var rc_m_ex2: [u8; 32] = ") <= block timestamp (";
var rc_m_ex3: [u8; 32] = "expiring nonce valid_before (";
var rc_m_ex4: [u8; 48] = ") too far in the future: must be within ";
var rc_m_ex5: [u8; 32] = "s of block timestamp (";
var rc_m_ex6: [u8; 24] = "), max allowed is ";
var rc_m_replay: [u8; 48] = "expiring nonce transaction already included";

// handler.rs check_and_mark_expiring_nonce errors (the window is 30 s
// before T11, 300 s from it).
fn rc_fail_expiring() -> u64 {
    let now = load64(rc_benv + BE_TIMESTAMP);
    let maxs = 30;
    if gas_tempo >= Fork.T11 {
        maxs = 300;
    }
    rc_m_reset();
    if rc_vb <= now {
        rc_m_lit(rc_m_nm);
        rc_m_lit(rc_m_ex1);
        rc_m_dec(rc_vb);
        rc_m_lit(rc_m_ex2);
        rc_m_dec(now);
        rc_m_b(')');
    } else if rc_vb > now + maxs {
        rc_m_lit(rc_m_nm);
        rc_m_lit(rc_m_ex3);
        rc_m_dec(rc_vb);
        rc_m_lit(rc_m_ex4);
        rc_m_dec(maxs);
        rc_m_lit(rc_m_ex5);
        rc_m_dec(now);
        rc_m_lit(rc_m_ex6);
        rc_m_dec(now + maxs);
    } else {
        rc_m_lit(rc_m_replay);
    }
    return rc_fail_msg(1, 32003);
}

// The error of an RC_INVALID outcome.
fn rc_fail_invalid() -> u64 {
    if rc_aa == 1 && rc_txerr == 0 && rc_fee_err == 0 {
        if rc_inv == 7 {
            return rpc_fail(1, 32003, rc_m_aavalue, 56);
        }
        if rc_inv == 16 {
            return rpc_fail(1, 32003, rc_m_vb0, 64);
        }
        if rc_inv == 3 || rc_inv == 4 {
            rc_m_reset();
            if rc_inv == 3 {
                rc_m_lit(rc_m_va1);
                rc_m_dec(load64(rc_benv + BE_TIMESTAMP));
                rc_m_lit(rc_m_va2);
                rc_m_dec(rc_va);
            } else {
                rc_m_lit(rc_m_vb1);
                rc_m_dec(load64(rc_benv + BE_TIMESTAMP));
                rc_m_lit(rc_m_vb2);
                rc_m_dec(rc_vb);
            }
            return rc_fail_msg(1, 32003);
        }
        if rc_inv == 1 {
            return rpc_fail(1, 32003, rc_m_tip, 64);
        }
        if rc_inv == 17 {
            return rc_fail_expiring();
        }
        return rpc_fail(1, 32003, rc_m_rejected, 24);
    }
    if rc_txerr == TXERR_INTRINSIC_GAS {
        return rpc_fail(1, 32000, rc_m_intr, 24);
    }
    if rc_txerr == TXERR_NONCE {
        return rpc_fail(1, 32003, rc_m_nonce, 24);
    }
    if rc_txerr == TXERR_INITCODE {
        return rpc_fail(1, 32003, rc_m_initcode, 32);
    }
    if rc_txerr == TXERR_SENDER_CODE {
        return rpc_fail(1, 32003, rc_m_eoa, 24);
    }
    if rc_txerr == TXERR_TYPE {
        return rpc_fail(1, 32003, rc_m_type, 32);
    }
    if rc_txerr == TXERR_FEE {
        return rpc_fail(1, 32003, rc_m_tip, 64);
    }
    if rc_txerr != 0 {
        // root-key retirement, an empty 7702 list (value is checked first)
        return rpc_fail(1, 32003, rc_m_rejected, 24);
    }
    if rc_fee_err == 1 {
        rc_m_reset();
        rc_m_lit(rc_m_notip20a);
        rc_m_addr_cs(hd_fee_token);
        rc_m_lit(rc_m_notip20b);
        rc_fail_msg(1, 32003);
        rc_fee_json(hd_fee_token);
        return 1;
    }
    if rc_fee_err == 4 {
        rc_m_reset();
        rc_m_lit(rc_m_feebal1);
        rc_m_dec256(rc_freq);
        rc_m_lit(rc_m_feebal2);
        rc_m_dec256(rc_fhave);
        return rc_fail_msg(1, 32003);
    }
    return rpc_fail(1, 32003, rc_m_feebal, 32);
}

// Tempo rejects native value before any state access
// (handler/config.rs validate_no_native_value).
fn rc_value_check() -> u64 {
    if rc_aa == 1 {
        return 0;
    }
    let i = 0;
    while i < 32 fuel 32 {
        if load8(rc_value + i) != 0 {
            return rpc_fail(1, 32003, rc_m_value, 32);
        }
        i = i + 1;
    }
    return 0;
}

// ---- revert reasons ------------------------------------------------------------
// TempoEthApiError::from_revert: a Tempo precompile error (tempo_precompiles
// error::decode_error over ERROR_REGISTRY) reads "execution reverted:
// <category>: <Name>(<Name> { field: value, .. })" (the Rust Debug form);
// otherwise reth's RevertError: Error(string), Panic(uint256) or UTF-8 text.

// "<category>|<Name>|<type name>,..;" per error in ERROR_REGISTRY order (a
// later interface's selector replaces an earlier one), from tempoxyz/tempo
// crates/contracts/src/precompiles/*.rs.
var rc_errtab: [u8; 4096] = "0|Unauthorized|;0|PairDoesNotExist|;0|PairAlreadyExists|;0|OrderDoesNotExist|;0|IdenticalTokens|;0|InvalidToken|;0|TickOutOfBounds|int16 tick;0|InvalidTick|;0|InvalidFlipTick|;0|InsufficientBalance|;0|InsufficientLiquidity|;0|InsufficientOutput|;0|MaxInputExceeded|;0|BelowMinimumOrderSize|uint128 amount;0|InvalidBaseToken|;0|OrderNotStale|;0|IndexAlreadySet|;1|InsufficientBalance|uint256 available,uint256 required,address token;1|InsufficientAllowance|;1|SupplyCapExceeded|;1|InvalidSupplyCap|;1|InvalidPayload|;1|PolicyForbids|;1|InvalidRecipient|;1|ContractPaused|;1|InvalidCurrency|;1|InvalidQuoteToken|;1|InvalidAmount|;1|NoOptedInSupply|;1|Unauthorized|;1|ProtectedAddress|;1|InvalidToken|;1|Uninitialized|;1|InvalidTransferPolicyId|;1|PermitExpired|;1|InvalidSignature|;1|LogoURITooLong|;1|InvalidLogoURI|;1|RootKeyRetired|address account;1|UnsupportedAddressVersion|uint8 version;1|ZoneUnregistered|uint32 zoneId;2|AddressReserved|;2|AddressNotReserved|;2|InvalidQuoteToken|;2|TokenAlreadyExists|address token;3|ChannelAlreadyExists|;3|ChannelNotFound|;3|NotPayer|;3|NotPayeeOrOperator|;3|InvalidPayee|;3|ZeroDeposit|;3|ExpiringNonceHashNotSet|;3|InvalidSignature|;3|AmountExceedsDeposit|;3|AmountNotIncreasing|;3|CaptureAmountInvalid|;3|CloseNotReady|;3|DepositOverflow|;3|RootKeyRetired|address account;4|Unauthorized|;5|MasterIdCollision|address master;5|InvalidMasterAddress|;5|ProofOfWorkFailed|;5|VirtualAddressUnregistered|;6|Unauthorized|;6|PolicyNotFound|;6|PolicyNotSimple|;6|InvalidPolicyType|;6|IncompatiblePolicyType|;6|VirtualAddressNotAllowed|;6|InvalidReceivePolicyType|;6|InvalidRecoveryAuthority|;7|InvalidToken|;7|InsufficientFeeTokenBalance|;7|CannotChangeWithinBlock|;8|IdenticalAddresses|;8|InvalidToken|;8|InsufficientLiquidity|;8|InsufficientReserves|;8|InvalidAmount|;8|DivisionByZero|;8|InvalidSwapCalculation|;9|ProtocolNonceNotSupported|;9|InvalidNonceKey|;9|NonceOverflow|;9|ExpiringNonceReplay|;9|ExpiringNonceSetFull|;9|InvalidExpiringNonceExpiry|;10|Unauthorized|;10|ValidatorAlreadyExists|;10|ValidatorNotFound|;10|InvalidPublicKey|;10|NotHostPort|string field,string input,string backtrace;10|NotIpPort|string field,string input,string backtrace;11|AlreadyInitialized|;11|IngressAlreadyExists|string ingress;11|EmptyV1ValidatorSet|;11|InvalidMigrationIndex|;11|InvalidIp|string input,string reason;11|InvalidOwner|;11|InvalidPublicKey|;11|InvalidSignature|;11|InvalidSignatureFormat|;11|InvalidValidatorAddress|;11|MigrationNotComplete|;11|NotInitialized|;11|NotIp|string input,string backtrace;11|NotIpPort|string input,string backtrace;11|PublicKeyAlreadyExists|;11|Unauthorized|;11|AddressAlreadyHasValidator|;11|ValidatorAlreadyDeactivated|;11|ValidatorNotFound|;12|UnauthorizedCaller|;12|KeyAlreadyExists|;12|KeyNotFound|;12|KeyExpired|;12|SpendingLimitExceeded|;12|InvalidSpendingLimit|;12|InvalidSignatureType|;12|ZeroPublicKey|;12|ExpiryInPast|;12|KeyAlreadyRevoked|;12|SignatureTypeMismatch|uint8 expected,uint8 actual;12|CallNotAllowed|;12|InvalidCallScope|;12|InvalidKeyId|;12|InvalidKeyAuthorizationWitness|;12|KeyAuthorizationWitnessAlreadyBurned|;12|LegacyAuthorizeKeySelectorChanged|bytes4 newSelector;13|InvalidFormat|;13|InvalidSignature|;14|InvalidReceipt|;14|InvalidClaimAddress|;14|UnauthorizedClaimer|;14|AddressReserved|;15|InvalidMode|;15|OnlyDirectCall|;16|Unauthorized|;17|InvalidToken|;17|TokenTransferPolicyNotSet|;17|InvalidClosedLoopConfig|;17|NotOwner|;17|InvalidAdmin|;17|InvalidSequencerSet|;17|AlreadyInitialized|;17|TokenMetadataTooLong|;18|InvalidAccount|;18|InvalidConfig|;18|InvalidThreshold|;18|InvalidConfigurableAccountOwner|;18|InvalidWeight|;18|TooManyOwners|;18|DuplicateOwner|;18|InvalidOwnerOrder|;18|UnauthorizedConfigurableAccountCaller|;18|PrimitiveRootRequired|;18|UpgradeMustBeDirectCall|;18|AccountAlreadyConfigurable|;18|AccountHasCode|;18|UnsupportedOnZone|;";
var rc_pfx: [u8; 640] = "Stablecoin DEX error: |TIP20 token error: |TIP20 factory error: |TIP20 channel reserve error: |Roles auth error: |TIP20 registry error: |TIP403 registry error: |TIP fee manager error: |TIP fee AMM error: |Tempo Transaction nonce error: |Validator config error: |Validator config v2 error: |Account keychain error: |Signature verifier error: |TIP1028 blocked transfers error: |TIP1060 storage credits error: |Current committee error: |ZoneFactory error: |configurable account error: |";

const RC_ETMAX = 256;
var rc_et_n: u64;
var rc_et_sel: [u64; RC_ETMAX];
var rc_et_cat: [u64; RC_ETMAX];
var rc_et_name: [u64; RC_ETMAX];      // offset in rc_errtab
var rc_et_nlen: [u64; RC_ETMAX];
var rc_et_args: [u64; RC_ETMAX];
var rc_et_alen: [u64; RC_ETMAX];
var rc_sig: [u8; 512];

fn rc_et_init() -> u64 {
    let t = bufaddr(rc_errtab);
    let p = 0;
    rc_et_n = 0;
    while load8(t + p) != 0 && rc_et_n < RC_ETMAX fuel 256 {
        let cat = 0;
        while load8(t + p) != '|' fuel 8 {
            cat = cat * 10 + load8(t + p) - '0';
            p = p + 1;
        }
        p = p + 1;
        let ns = p;
        while load8(t + p) != '|' fuel 128 {
            p = p + 1;
        }
        let nl = p - ns;
        p = p + 1;
        let as = p;
        while load8(t + p) != ';' fuel 512 {
            p = p + 1;
        }
        let al = p - as;
        p = p + 1;
        // its signature Name(type,..)
        let s = bufaddr(rc_sig);
        mem_copy(s, t + ns, nl);
        let k = nl;
        store8(s + k, '(');
        k = k + 1;
        let i = 0;
        let intype = 1;
        while i < al fuel 512 {
            let c = load8(t + as + i);
            if c == ',' {
                store8(s + k, ',');
                k = k + 1;
                intype = 1;
            } else if c == ' ' {
                intype = 0;
            } else if intype == 1 {
                store8(s + k, c);
                k = k + 1;
            }
            i = i + 1;
        }
        store8(s + k, ')');
        k = k + 1;
        keccak256(s, k, bufaddr(rc_csh));
        let e = rc_et_n;
        rc_et_sel[e] = (rc_csh[0] << 24) | (rc_csh[1] << 16) | (rc_csh[2] << 8) | rc_csh[3];
        rc_et_cat[e] = cat;
        rc_et_name[e] = ns;
        rc_et_nlen[e] = nl;
        rc_et_args[e] = as;
        rc_et_alen[e] = al;
        rc_et_n = e + 1;
    }
    return 0;
}

// The k-th '|'-separated item of the literal list at p.
fn rc_m_item(p: u64, k: u64) -> u64 {
    let i = 0;
    let c = 0;
    while c < k fuel 1024 {
        if load8(p + i) == '|' {
            c = c + 1;
        }
        i = i + 1;
    }
    while load8(p + i) != '|' fuel 128 {
        rc_m_b(load8(p + i));
        i = i + 1;
    }
    return 0;
}

// Rust Debug of a str.
@span(p, n) @pre(n <= 65536) fn rc_m_dbg_str(p: u64, n: u64) -> u64 {
    rc_m_b('"');
    let i = 0;
    while i < n fuel 65536 {
        let c = load8(p + i);
        if c == '"' || c == 92 {
            rc_m_b(92);
            rc_m_b(c);
        } else if c == 10 {
            rc_m_b(92);
            rc_m_b('n');
        } else if c == 13 {
            rc_m_b(92);
            rc_m_b('r');
        } else if c == 9 {
            rc_m_b(92);
            rc_m_b('t');
        } else if c == 0 {
            rc_m_b(92);
            rc_m_b('0');
        } else if c < 32 || c == 127 {
            rc_m_b(92);
            rc_m_b('u');
            rc_m_b('{');
            if c >= 16 {
                rc_m_nib(c >> 4);
            }
            rc_m_nib(c & 15);
            rc_m_b('}');
        } else {
            rc_m_b(c);
        }
        i = i + 1;
    }
    rc_m_b('"');
    return 0;
}

// The word at w as a u64 when it is at most lim, else lim.
@total @span(w, 32) fn rc_w_small(w: u64, lim: u64) -> u64 {
    let i = 0;
    while i < 24 fuel 24 {
        if load8(w + i) != 0 {
            return lim;
        }
        i = i + 1;
    }
    let v = 0;
    i = 24;
    while i < 32 fuel 32 {
        v = (v << 8) | load8(w + i);
        i = i + 1;
    }
    if v > lim {
        return lim;
    }
    return v;
}

// Formats Tempo precompile error e of the revert data d..d+n; 1 when the
// data decodes.
fn rc_m_tempo_err(e: u64, d: u64, n: u64) -> u64 {
    let t = bufaddr(rc_errtab);
    let as = rc_et_args[e];
    let al = rc_et_alen[e];
    let nf = 0;
    if al > 0 {
        nf = 1;
        let i = 0;
        while i < al fuel 512 {
            if load8(t + as + i) == ',' {
                nf = nf + 1;
            }
            i = i + 1;
        }
    }
    if 4 + 32 * nf > n {
        return 0;
    }
    rc_m_item(bufaddr(rc_pfx), rc_et_cat[e]);
    rc_m_bytes(t + rc_et_name[e], rc_et_nlen[e]);
    rc_m_b('(');
    rc_m_bytes(t + rc_et_name[e], rc_et_nlen[e]);
    if nf > 0 {
        rc_m_b(' ');
        rc_m_b('{');
        rc_m_b(' ');
    }
    let i = 0;
    let f = 0;
    while f < nf fuel 16 {
        let ts = i;
        while load8(t + as + i) != ' ' fuel 64 {
            i = i + 1;
        }
        i = i + 1;
        let ns = i;
        while i < al && load8(t + as + i) != ',' fuel 64 {
            i = i + 1;
        }
        let nl = i - ns;
        i = i + 1;
        if f > 0 {
            rc_m_b(',');
            rc_m_b(' ');
        }
        rc_m_bytes(t + as + ns, nl);
        rc_m_b(':');
        rc_m_b(' ');
        let w = d + 4 + 32 * f;
        let c0 = load8(t + as + ts);
        if c0 == 'a' {
            rc_m_hex(w + 12, 20);
        } else if c0 == 'b' {
            rc_m_hex(w, 4);
        } else if c0 == 's' {
            let off = rc_w_small(w, n);
            if off + 32 > n - 4 {
                return 0;
            }
            let ln = rc_w_small(d + 4 + off, n);
            if off + 32 + ln > n - 4 {
                return 0;
            }
            rc_m_dbg_str(d + 4 + off + 32, ln);
        } else if c0 == 'i' {
            // int16: the low 16 bits, two's complement
            let v = (load8(w + 30) << 8) | load8(w + 31);
            if v >= 32768 {
                rc_m_b('-');
                rc_m_dec(65536 - v);
            } else {
                rc_m_dec(v);
            }
        } else {
            rc_m_dec256(w);
        }
        f = f + 1;
    }
    if nf > 0 {
        rc_m_b(' ');
        rc_m_b('}');
    }
    rc_m_b(')');
    return 1;
}

// 1 when the n bytes at p are valid UTF-8.
fn rc_utf8(p: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 16777216 {
        let c = load8(p + i);
        if c < 0x80 {
            i = i + 1;
            continue;
        }
        let k = 0;
        let min = 0;
        if c >= 0xc2 && c < 0xe0 {
            k = 1;
            min = 0x80;
        } else if c >= 0xe0 && c < 0xf0 {
            k = 2;
            min = 0x800;
        } else if c >= 0xf0 && c < 0xf5 {
            k = 3;
            min = 0x10000;
        } else {
            return 0;
        }
        if i + k >= n {
            return 0;
        }
        let v = c & (0x7f >> (k + 1));
        let j = 1;
        while j <= k fuel 3 {
            let cc = load8(p + i + j);
            if (cc & 0xc0) != 0x80 {
                return 0;
            }
            v = (v << 6) | (cc & 0x3f);
            j = j + 1;
        }
        if v < min || v > 0x10ffff || (v >= 0xd800 && v <= 0xdfff) {
            return 0;
        }
        i = i + k + 1;
    }
    return 1;
}

var rc_pk: [u8; 400] = "generic/unspecified error|assertion failed|arithmetic underflow or overflow|division or modulo by zero|failed to convert value into enum type|storage byte array incorrectly encoded|called `.pop()` on an empty array|array out-of-bounds access|memory allocation error|called an invalid internal function|";
// Solidity panic codes, in rc_pk's order.
@total fn rc_pcode(i: u64) -> u64 {
    if i < 2 {
        return i;
    }
    // 0x11 0x12 0x21 0x22 0x31 0x32 0x41 0x51
    if i < 8 {
        return 16 * (i / 2) + 1 + i % 2;
    }
    if i == 8 {
        return 0x41;
    }
    return 0x51;
}
var rc_m_panic: [u8; 8] = "panic: ";
var rc_m_unk: [u8; 16] = "unknown code";

// The revert error (code 3, data the revert bytes) of rc_out / rc_on.
var rc_rev_tempo: u64;          // the last revert read as a Tempo precompile error
fn rc_fail_revert() -> u64 {
    if rc_et_n == 0 && rc_inited == 1 {
        rc_et_init(); // the Tempo error table, once (rc_init leaves it to its first use)
    }
    let d = rc_out;
    let n = rc_on;
    rc_rev_tempo = 0;
    rc_m_reset();
    rc_m_lit(rc_m_rev);
    let done = 0;
    if n >= 4 {
        let sel = (load8(d) << 24) | (load8(d + 1) << 16) | (load8(d + 2) << 8) | load8(d + 3);
        let e = rc_et_n;
        while e > 0 && done == 0 fuel 256 {
            e = e - 1;
            if rc_et_sel[e] == sel {
                let m0 = rc_mn;
                rc_m_lit(rc_m_colon);
                if rc_m_tempo_err(e, d, n) == 1 {
                    done = 1;
                    rc_rev_tempo = 1;
                } else {
                    rc_mn = m0;
                    done = 2;
                }
            }
        }
        if done == 0 && sel == 0x08c379a0 && n >= 4 + 64 {
            let off = rc_w_small(d + 4, n);
            if off + 32 <= n - 4 {
                let ln = rc_w_small(d + 4 + off, n);
                if off + 32 + ln <= n - 4 {
                    rc_m_lit(rc_m_colon);
                    rc_m_bytes(d + 4 + off + 32, ln);
                    done = 1;
                }
            }
        }
        if done == 0 && sel == 0x4e487b71 && n >= 4 + 32 {
            rc_m_lit(rc_m_colon);
            rc_m_lit(rc_m_panic);
            let w = d + 4;
            let code = rc_w_small(w, 4294967296);
            let kind = 99;
            let i = 0;
            while i < 10 fuel 10 {
                if rc_pcode(i) == code {
                    kind = i;
                }
                i = i + 1;
            }
            if kind == 99 {
                rc_m_lit(rc_m_unk);
                rc_m_b(' ');
                rc_m_b('(');
                rc_m_b('0');
                rc_m_b('x');
                rc_m_hexw(w);
                rc_m_b(')');
            } else {
                rc_m_item(bufaddr(rc_pk), kind);
                rc_m_b(' ');
                rc_m_b('(');
                rc_m_b('0');
                rc_m_b('x');
                rc_m_nib(code >> 4);
                rc_m_nib(code & 15);
                rc_m_b(')');
            }
            done = 1;
        }
    }
    if done != 1 && n > 0 && rc_utf8(d, n) == 1 {
        rc_m_lit(rc_m_colon);
        rc_m_bytes(d, n);
    }
    rc_fail_msg(0, 3);
    rpc_set_data(d, n);
    return 1;
}

// ---- caller allowance ----------------------------------------------------------
// Tempo caller_gas_allowance: the balance of the fee token the request
// resolves to (or, when no fallback token covers the fee, the larger
// candidate balance) times 1e12 over the max fee per gas, saturated to u64.
var rc_allow: u64;
@grant(rawstate) @effect(txstate) fn rc_allowance(gl: u64) -> u64 {
    rc_allow = 0;
    if rc_open() != 0 {
        return 1;
    }
    state_account(bufaddr(rc_from), rc_bal, rc_ch);
    let t = rc_build_tx(if_nonce, gl);
    if t >= POOL {
        rc_close();
        return 1;
    }
    hd_rpc = 1;
    let mf = rc_tw(4);
    rc_max_fee(mf);
    let maxw = rc_tw(6);
    hd_spend(maxw, gl, mf);
    hd_copy(hd_fee_payer, bufaddr(rc_from), 20);
    let v = rc_tw(7);
    let bw = rc_tw(8);
    if hd_resolve_token(t, bufaddr(rc_from), maxw) == IF_OK {
        if hd_is_tip20(hd_fee_token) == 0 {
            // get_token_balance: TIP20Token::from_address fails (a provider error)
            rc_close();
            return 2;
        }
        hd_balance(hd_fee_token, bufaddr(rc_from), v);
        w_from_be(bw, v, 0, 32);
    } else {
        hd_balance(hd_a_path, bufaddr(rc_from), v);
        w_from_be(bw, v, 0, 32);
        hd_balance(hd_a_ousd, bufaddr(rc_from), v);
        let b2 = rc_tw(9);
        w_from_be(b2, v, 0, 32);
        if w_lt(bw, b2) {
            w_copy(bw, b2);
        }
    }
    // balance * 1e12, saturating, over the max fee
    let s = rc_tw(10);
    w_set64(s, HD_SCALE);
    let hi = rc_tw(11);
    w_mul(hi, bw, s);
    let back = rc_tw(12);
    w_div(back, hi, s);
    if w_eq(back, bw) == 0 {
        let i = 0;
        while i < 4 fuel 4 {
            store64(hi + 8 * i, 18446744073709551615);
            i = i + 1;
        }
    }
    if w_is_zero(mf) == 0 {
        w_div(hi, hi, mf);
        if w_fits64(hi) {
            rc_allow = w_low64(hi);
        } else {
            rc_allow = 18446744073709551615;
        }
    }
    rc_close();
    return 0;
}

// ---- eth_call ------------------------------------------------------------------

// The request at o..oe parsed and checked, and its gas limit (rc_gl) set as
// reth's prepare_call_env sets it for eth_call and eth_createAccessList
// (node/rpc_access.tl); 1 when an error was set.
var rc_gl: u64;
@grant(txstate) fn rc_prepare(o: u64, oe: u64) -> u64 {
    rc_set_env();
    if rc_parse(o, oe) != 0 {
        return 1;
    }
    if ro_check() != 0 {
        return 1;
    }
    if rc_fee_checks() != 0 {
        return 1;
    }
    let pw = rc_tw(3);
    rc_req_price(pw);
    rc_zero_bf = w_is_zero(pw);
    // gas: the request's under the RPC gas cap; else the cap (calls lift the
    // EIP-7825 cap), and with a gas price the caller's allowance, under the
    // block gas limit
    let gl = RC_GASCAP;
    if rc_has_gas == 1 {
        gl = rc_min(rc_gas, RC_GASCAP);
    } else if rc_zero_bf == 0 {
        let ra = rc_allowance(gl);
        if ra == 2 {
            return rpc_fail(1, 32603, rc_m_invtok, 48);
        }
        if ra != 0 {
            return rpc_fail(1, 32603, rc_m_na, 40);
        }
        gl = rc_min(rc_min(rc_allow, gl), load64(rc_benv + BE_GAS_LIMIT));
    }
    if rc_value_check() != 0 {
        return 1;
    }
    rc_gl = gl;
    return 0;
}

fn rpc_eth_call(o: u64, oe: u64) -> u64 {
    if rc_prepare(o, oe) != 0 {
        return 1;
    }
    let gl = rc_gl;
    let k = rc_exec(gl);
    if k == RC_OK {
        rj_hex(rc_out, rc_on);
        return 0;
    }
    if k == RC_REVERT {
        return rc_fail_revert();
    }
    if k == RC_HALT {
        return rc_fail_halt(rc_halt, gl);
    }
    if k == RC_INVALID {
        return rc_fail_invalid();
    }
    return rpc_fail(1, 32603, rc_m_na, 40);
}

// ---- eth_estimateGas -----------------------------------------------------------
// reth estimate_gas_with: the highest limit (the request's gas, else the
// smaller of the transaction gas cap and the block gas limit, under the RPC
// gas cap, and with a gas price the caller's allowance), a 21000 try for a
// plain transfer, the 64/63 optimistic limit, then a binary search that
// stops once the range is within 1.5% of the highest limit.

@total fn rc_gas_low(k: u64) -> u64 {
    return k == RC_INVALID && rc_txerr == TXERR_INTRINSIC_GAS;
}

// map_out_of_gas_result of a retry at the max limit.
fn rc_map_oog(k: u64, req: u64) -> u64 {
    if k == RC_OK {
        return rc_fail_halt(RH_OOG, req);
    }
    if k == RC_REVERT {
        return rc_fail_revert();
    }
    if k == RC_HALT {
        return rc_fail_halt(rc_halt, req);
    }
    if k == RC_INVALID {
        return rc_fail_invalid();
    }
    return rpc_fail(1, 32603, rc_m_na, 40);
}

fn rc_fail_allow(gl: u64) -> u64 {
    rc_m_reset();
    rc_m_lit(rc_m_allow);
    rc_m_dec(gl);
    rc_m_b(')');
    return rc_fail_msg(1, 32000);
}

var rc_runs: u64;               // executions of the last estimate (stats)

@grant(txstate) fn rpc_eth_estimate(o: u64, oe: u64) -> u64 {
    rc_set_env();
    if rc_parse(o, oe) != 0 {
        return 1;
    }
    if ro_check() != 0 {
        return 1;
    }
    if rc_fee_checks() != 0 {
        return 1;
    }
    let pw = rc_tw(3);
    rc_req_price(pw);
    // the block's base fee stays (eth_call zeroes it); BASE_FEE_CHECK is off
    rc_zero_bf = 0;
    let bgl = load64(rc_benv + BE_GAS_LIMIT);
    gas_set_fork(FORK_OSAKA, na_tempo(load64(rc_benv + BE_HARDFORK)));
    let cap = gp(GP_TX_GAS_CAP);
    let maxgl = bgl;
    if cap != 0 && cap < maxgl {
        maxgl = cap;
    }
    maxgl = rc_min(maxgl, RC_GASCAP);
    let hi = maxgl;
    if rc_has_gas == 1 {
        hi = rc_min(rc_gas, maxgl);
    }
    // a plain transfer: no data, to an account without code
    let basic = 0;
    if rc_dlen == 0 && rc_has_to == 1 {
        // through the overrides, as reth reads it from the overridden db
        if ro_n != 0 && rc_open() == 0 {
            state_account(rc_to, rc_bal, rc_ch);
            rc_close();
        } else {
            state_account(rc_to, rc_bal, rc_ch);
        }
        basic = 1;
        let i = 0;
        while i < 32 fuel 32 {
            if load8(rc_ch + i) != tp_empty_hash_byte(i) {
                basic = 0;
            }
            i = i + 1;
        }
    }
    if w_is_zero(pw) == 0 {
        let ra = rc_allowance(hi);
        if ra == 2 {
            return rpc_fail(1, 32603, rc_m_invtok, 48);
        }
        if ra != 0 {
            return rpc_fail(1, 32603, rc_m_na, 40);
        }
        hi = rc_min(hi, rc_allow);
    }
    if rc_value_check() != 0 {
        return 1;
    }
    rc_runs = 0;
    if basic == 1 {
        let kb = rc_exec(rc_min(RC_MIN_GAS, maxgl));
        rc_runs = rc_runs + 1;
        if kb == RC_OK {
            rj_qty(rc_used);
            return 0;
        }
    }
    let retry = rc_has_gas == 1 || rc_has_gp == 1;
    let k = rc_exec(hi);
    rc_runs = rc_runs + 1;
    if rc_gas_low(k) {
        return rc_fail_allow(hi);
    }
    if k == RC_INVALID {
        return rc_fail_invalid();
    }
    if k == RC_NA {
        return rpc_fail(1, 32603, rc_m_na, 40);
    }
    if k == RC_REVERT {
        if retry {
            return rc_map_oog(rc_exec(maxgl), hi);
        }
        return rc_fail_revert();
    }
    if k == RC_HALT {
        return rc_fail_halt(rc_halt, hi);
    }
    let used = rc_used;
    let lo = 0;
    if used > 0 {
        lo = used - 1;
    }
    let opt = (used + rc_refund + RC_STIPEND) * 64 / 63;
    if opt < hi {
        let ko = rc_exec(opt);
        rc_runs = rc_runs + 1;
        if ko == RC_INVALID {
            return rc_fail_invalid();
        }
        if ko == RC_NA {
            return rpc_fail(1, 32603, rc_m_na, 40);
        }
        used = rc_used;
        if ko == RC_OK {
            hi = opt;
        } else {
            lo = opt;
        }
    }
    let mid = rc_min(used * 3, (hi + lo) / 2);
    while lo + 1 < hi fuel 256 {
        if (hi - lo) * 1000 < 15 * hi {
            break;
        }
        let km = rc_exec(mid);
        rc_runs = rc_runs + 1;
        if rc_gas_low(km) {
            lo = mid;
        } else if km == RC_INVALID {
            return rc_fail_invalid();
        } else if km == RC_NA {
            return rpc_fail(1, 32603, rc_m_na, 40);
        } else if km == RC_OK {
            hi = mid;
        } else {
            lo = mid;
        }
        mid = (hi + lo) / 2;
    }
    rj_qty(hi);
    return 0;
}
@legacy;
