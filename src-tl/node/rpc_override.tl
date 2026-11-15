// State and block overrides for the call methods (eth_call,
// eth_estimateGas, debug_traceCall, trace_call), as reth applies them
// (rpc-eth-types cache/db.rs apply_state_overrides / apply_block_overrides,
// alloy's AccountOverride / BlockOverrides):
//
//   ro_parse_state(p, n, b)  the StateOverride param at p..p+n (absent / null:
//                          none) into the ro_* tables; 1 with the error set
//                          (serde columns count from b, the param's start)
//   ro_parse_block(p, n, b)  the BlockOverrides param likewise
//   ro_check()             the overrides' apply-time errors (both state and
//                          stateDiff, invalid EIP-7702 code); 1 with the error
//   ro_env(base)           base with the block overrides applied (base itself
//                          when there are none)
//   ro_apply()             writes the state overrides into the open block
//                          (node/rpc_call.tl rc_open, after exec_block_begin),
//                          so state_abort drops them with the call's writes
//   ro_begin(num) / ro_end()  the block number, blob base fee and BLOCKHASH
//                          map overrides around a run (rc_open / rc_close)
//   ro_reset()             no overrides
//
// movePrecompileToAddress is parsed and ignored: reth moves precompiles for
// eth_simulateV1 only. difficulty and beaconRoot have no effect after the
// merge (the call env runs no beacon root call).

const RO_AMAX = 256;            // overridden accounts
const RO_SMAX = 65536;          // overridden slots
const RO_HEAP = 33554432;       // override code bytes
const RO_BHMAX = 256;           // blockHash entries kept

const RO_BAL = 1;
const RO_NONCE = 2;
const RO_CODE = 4;
const RO_STATE = 8;
const RO_DIFF = 16;

var ro_inited: u64;
@capacity(RO_AMAX, full) var ro_n: u64;
var ro_addr: u64;               // 32 per account (20 used)
var ro_fl: [u64; RO_AMAX];
var ro_bal: u64;                // 32 per account
var ro_nonce: [u64; RO_AMAX];
var ro_co: [u64; RO_AMAX];      // code offset in ro_heap
var ro_cn: [u64; RO_AMAX];
var ro_s0: [u64; RO_AMAX];      // first slot
var ro_sn: [u64; RO_AMAX];
var ro_sk: u64;                 // 32 per slot
var ro_sv: u64;
@capacity(RO_SMAX, full) var ro_ns: u64;
var ro_heap: u64;
var ro_hp: u64;
var ro_w: u64;                  // scratch 32 x 8

// block overrides
var ro_b_on: u64;               // any block field (blockHash aside)
var ro_b_num: u64;
var ro_has_num: u64;
var ro_b_time: u64;
var ro_has_time: u64;
var ro_b_gl: u64;
var ro_has_gl: u64;
var ro_b_cb: u64;               // 32 (20 used)
var ro_has_cb: u64;
var ro_b_rnd: u64;              // 32
var ro_has_rnd: u64;
var ro_b_bf: u64;
var ro_has_bf: u64;
var ro_b_blob: u64;             // 32 BE
var ro_has_blob: u64;
@capacity(RO_BHMAX, full) var ro_bh_n: u64;
var ro_bh_num: [u64; RO_BHMAX];
var ro_bh_h: u64;               // 32 per entry
var ro_benv: u64;               // BE_SIZE

// saved around a run
var ro_bh_save: u64;            // 256 x 32
var ro_bhn_save: [u64; 256];
var ro_saved: u64;
var ro_blob_save: u64;
var ro_blobw_save: u64;         // 32: ev_blobfee

fn ro_init() -> u64 {
    if ro_inited == 1 {
        return 0;
    }
    ro_inited = 1;
    ro_addr = arena_alloc(32 * RO_AMAX);
    ro_bal = arena_alloc(32 * RO_AMAX);
    ro_sk = mmap(32 * RO_SMAX);
    ro_sv = mmap(32 * RO_SMAX);
    ro_heap = mmap(RO_HEAP);
    ro_w = arena_alloc(32 * 8);
    ro_b_cb = arena_alloc(32);
    ro_b_rnd = arena_alloc(32);
    ro_b_blob = arena_alloc(32);
    ro_bh_h = arena_alloc(32 * RO_BHMAX);
    ro_benv = arena_alloc(BE_SIZE);
    ro_bh_save = arena_alloc(256 * 32);
    ro_blobw_save = arena_alloc(32);
    return 0;
}

@total fn ro_block_clear() -> u64 {
    ro_b_on = 0;
    ro_has_num = 0;
    ro_has_time = 0;
    ro_has_gl = 0;
    ro_has_cb = 0;
    ro_has_rnd = 0;
    ro_has_bf = 0;
    ro_has_blob = 0;
    ro_bh_n = 0;
    return 0;
}

fn ro_reset() -> u64 {
    ro_init();
    ro_n = 0;
    ro_ns = 0;
    ro_hp = 0;
    return ro_block_clear();
}

@total fn ro_any() -> u64 {
    return ro_n != 0 || ro_b_on != 0 || ro_bh_n != 0;
}

// ---- serde errors ------------------------------------------------------------------
// "Invalid params" with serde_json's message and the column (the byte
// offset past the offending token within the param's text).

var ro_m_len: [u8; 24] = "invalid string length";
var ro_m_at: [u8; 24] = " at line 1 column ";
var ro_m_unk1: [u8; 16] = "unknown field `";
var ro_m_unk2: [u8; 128] = "`, expected one of `balance`, `nonce`, `code`, `state`, `stateDiff`, `MovePrecompileToAddress`, `movePrecompileToAddress`";
var ro_m_seq: [u8; 40] = "invalid type: sequence, expected a map";
var ro_m_qte: [u8; 16] = "expected `\"`";
var ro_m_num: [u8; 16] = "invalid number";
var ro_pbase: u64;              // the param's first byte

fn ro_serde_end(col: u64) -> u64 {
    rc_m_lit(ro_m_at);
    rc_m_dec(col);
    rpc_inv();
    rpc_set_data(rc_msg, rc_mn);
    rpc_edata_str = 1;
    return 1;
}

fn ro_err_len(end: u64) -> u64 {
    rc_m_reset();
    rc_m_lit(ro_m_len);
    return ro_serde_end(end - ro_pbase);
}

fn ro_bad() -> u64 {
    rpc_inv();
    return 1;
}

// ---- object members ------------------------------------------------------------------

var ro_ko: u64;                 // key span (quotes excluded)
var ro_kn: u64;
var ro_ke: u64;                 // past the key's closing quote
var ro_vo: u64;
var ro_vn: u64;
var ro_mend: u64;               // 1: the object ended

// The member at p of an object ending by oe (p past '{' or ','): sets the
// key and value spans and returns the position past the member's ',' or
// '}' (ro_mend 1 at '}'); 0 when malformed. An empty object answers past
// its '}' with ro_kn = 0xffffffff.
fn ro_member(p: u64, oe: u64) -> u64 {
    ro_mend = 0;
    p = rq_ws(p, oe);
    if p < oe && load8(p) == '}' {
        ro_mend = 1;
        ro_kn = 4294967295;
        return p + 1;
    }
    if p >= oe || load8(p) != '"' {
        return 0;
    }
    let ke = rq_str_end(p, oe);
    if ke == 0 {
        return 0;
    }
    ro_ko = p + 1;
    ro_kn = ke - p - 2;
    ro_ke = ke;
    p = rq_ws(ke, oe);
    if p >= oe || load8(p) != ':' {
        return 0;
    }
    let vs = rq_ws(p + 1, oe);
    let ve = rq_skip(vs, oe);
    if ve == 0 {
        return 0;
    }
    ro_vo = vs;
    ro_vn = ve - vs;
    p = rq_ws(ve, oe);
    if p >= oe {
        return 0;
    }
    if load8(p) == '}' {
        ro_mend = 1;
        return p + 1;
    }
    if load8(p) != ',' {
        return 0;
    }
    return p + 1;
}

@total @span(p, n) fn ro_is_null(p: u64, n: u64) -> u64 {
    return n == 4 && load8(p) == 'n';
}

// Fixed bytes (an address, a B256) from the string at a..a+n: exactly nb
// bytes; 1 with the error set.
fn ro_fixed(a: u64, n: u64, dst: u64, nb: u64) -> u64 {
    if n < 2 || load8(a) != '"' {
        return ro_bad();
    }
    if n != 2 * nb + 4 {
        return ro_err_len(a + n);
    }
    if rq_hex(a, n, dst, nb) != nb {
        return ro_bad();
    }
    return 0;
}

// A 32-byte big-endian word from a U256 quantity string; 1 with the error set.
fn ro_u256(a: u64, n: u64, dst: u64) -> u64 {
    if rq_word(a, n, dst) != 0 {
        return ro_bad();
    }
    return 0;
}

// The low 64 bits of a 32-byte big-endian word; ro_big 1 when it is larger.
var ro_big: u64;
fn ro_low64(w: u64) -> u64 {
    ro_big = 0;
    let j = 0;
    while j < 24 fuel 24 {
        if load8(w + j) != 0 {
            ro_big = 1;
        }
        j = j + 1;
    }
    let v = 0;
    j = 24;
    while j < 32 fuel 8 {
        v = (v << 8) | load8(w + j);
        j = j + 1;
    }
    return v;
}

// ---- StateOverride -------------------------------------------------------------------

var ro_k_bal: [u8; 8] = "balance";
var ro_k_nonce: [u8; 8] = "nonce";
var ro_k_code: [u8; 8] = "code";
var ro_k_state: [u8; 8] = "state";
var ro_k_diff: [u8; 16] = "stateDiff";
var ro_k_mv1: [u8; 32] = "movePrecompileToAddress";
var ro_k_mv2: [u8; 32] = "MovePrecompileToAddress";

// The storage map (state or stateDiff) of account i at a..a+n.
@must fn ro_slots(i: u64, a: u64, n: u64) -> u64 {
    let oe = a + n;
    if load8(a) != '{' {
        return ro_bad();
    }
    let p = a + 1;
    while p != 0 fuel 1048576 {
        p = ro_member(p, oe);
        if p == 0 {
            return ro_bad();
        }
        if ro_kn == 4294967295 {
            return 0;
        }
        if ro_ns >= RO_SMAX {
            return ro_bad();
        }
        let end = ro_mend;
        let vo = ro_vo;
        let vn = ro_vn;
        if ro_fixed(ro_ko - 1, ro_kn + 2, ro_sk + 32 * ro_ns, 32) != 0 {
            return 1;
        }
        if ro_fixed(vo, vn, ro_sv + 32 * ro_ns, 32) != 0 {
            return 1;
        }
        ro_ns = ro_ns + 1;
        ro_sn[i] = ro_sn[i] + 1;
        if end == 1 {
            return 0;
        }
    }
    return 0;
}

fn ro_account(i: u64, a: u64, n: u64) -> u64 {
    let oe = a + n;
    if load8(a) != '{' {
        return ro_bad();
    }
    let p = a + 1;
    while p != 0 fuel 64 {
        p = ro_member(p, oe);
        if p == 0 {
            return ro_bad();
        }
        if ro_kn == 4294967295 {
            return 0;
        }
        let ko = ro_ko;
        let kn = ro_kn;
        let ke = ro_ke;
        let vo = ro_vo;
        let vn = ro_vn;
        let end = ro_mend;
        let null = ro_is_null(vo, vn);
        if rq_eq(ko, kn, ro_k_bal) == 1 {
            if null == 0 {
                if ro_u256(vo, vn, ro_bal + 32 * i) != 0 {
                    return 1;
                }
                ro_fl[i] = ro_fl[i] | RO_BAL;
            }
        } else if rq_eq(ko, kn, ro_k_nonce) == 1 {
            if null == 0 {
                ro_nonce[i] = rq_qty(vo, vn);
                if rq_bad == 1 {
                    return ro_bad();
                }
                ro_fl[i] = ro_fl[i] | RO_NONCE;
            }
        } else if rq_eq(ko, kn, ro_k_code) == 1 {
            if null == 0 {
                if vn < 4 || load8(vo) != '"' || (vn % 2) != 0 {
                    return ro_bad();
                }
                let nb = (vn - 4) / 2;
                if ro_hp + nb > RO_HEAP {
                    return ro_bad();
                }
                if nb > 0 && rq_hex(vo, vn, ro_heap + ro_hp, nb) != nb {
                    return ro_bad();
                }
                ro_co[i] = ro_hp;
                ro_cn[i] = nb;
                ro_hp = ro_hp + nb;
                ro_fl[i] = ro_fl[i] | RO_CODE;
            }
        } else if rq_eq(ko, kn, ro_k_state) == 1 || rq_eq(ko, kn, ro_k_diff) == 1 {
            if null == 0 {
                let f = RO_STATE;
                if rq_eq(ko, kn, ro_k_diff) == 1 {
                    f = RO_DIFF;
                }
                if (ro_fl[i] & (RO_STATE | RO_DIFF)) == 0 {
                    ro_s0[i] = ro_ns;
                    ro_sn[i] = 0;
                }
                ro_fl[i] = ro_fl[i] | f;
                if ro_slots(i, vo, vn) != 0 {
                    return 1;
                }
            }
        } else if rq_eq(ko, kn, ro_k_mv1) == 1 || rq_eq(ko, kn, ro_k_mv2) == 1 {
            if null == 0 {
                if ro_fixed(vo, vn, ro_w, 20) != 0 {
                    return 1;
                }
            }
        } else {
            rc_m_reset();
            rc_m_lit(ro_m_unk1);
            rc_m_bytes(ko, kn);
            rc_m_lit(ro_m_unk2);
            return ro_serde_end(ke - ro_pbase);
        }
        if end == 1 {
            return 0;
        }
    }
    return 0;
}

@must fn ro_parse_state(a: u64, n: u64, base: u64) -> u64 {
    ro_init();
    ro_n = 0;
    ro_ns = 0;
    ro_hp = 0;
    if n == 0 || ro_is_null(a, n) == 1 {
        return 0;
    }
    ro_pbase = base;
    if load8(a) == '[' {
        rc_m_reset();
        rc_m_lit(ro_m_seq);
        return ro_serde_end(a - base);
    }
    if load8(a) != '{' {
        return ro_bad();
    }
    let oe = a + n;
    let p = a + 1;
    while p != 0 fuel 1048576 {
        p = ro_member(p, oe);
        if p == 0 {
            return ro_bad();
        }
        if ro_kn == 4294967295 {
            return 0;
        }
        let vo = ro_vo;
        let vn = ro_vn;
        let end = ro_mend;
        let ad = ro_w + 32;
        if ro_fixed(ro_ko - 1, ro_kn + 2, ad, 20) != 0 {
            return 1;
        }
        // a repeated address replaces the earlier entry (serde's map)
        let i = 0;
        while i < ro_n && mem_eq(ro_addr + 32 * i, ad, 20) == 0 fuel RO_AMAX {
            i = i + 1;
        }
        if i == ro_n {
            if ro_n >= RO_AMAX {
                return ro_bad();
            }
            ro_n = ro_n + 1;
        }
        mem_copy(ro_addr + 32 * i, ad, 20);
        ro_fl[i] = 0;
        ro_sn[i] = 0;
        ro_s0[i] = ro_ns;
        if ro_account(i, vo, vn) != 0 {
            return 1;
        }
        if end == 1 {
            return 0;
        }
    }
    return 0;
}

// ---- apply-time errors -----------------------------------------------------------------

var ro_m_both1: [u8; 16] = "account ";
var ro_m_both2: [u8; 40] = " has both 'state' and 'stateDiff'";
var ro_m_7702a: [u8; 64] = "Invalid bytecode: Eip7702 is not 23 bytes long";
var ro_m_7702b: [u8; 64] = "Invalid bytecode: Unsupported Eip7702 version.";

fn ro_check() -> u64 {
    let i = 0;
    while i < ro_n fuel RO_AMAX {
        let f = ro_fl[i];
        if (f & RO_CODE) != 0 && ro_cn[i] >= 2 {
            let c = ro_heap + ro_co[i];
            if load8(c) == 0xef && load8(c + 1) == 0x01 {
                if ro_cn[i] != 23 {
                    return rpc_fail(1, 32602, ro_m_7702a);
                }
                if load8(c + 2) != 0 {
                    return rpc_fail(1, 32602, ro_m_7702b);
                }
            }
        }
        if (f & RO_STATE) != 0 && (f & RO_DIFF) != 0 {
            rc_m_reset();
            rc_m_lit(ro_m_both1);
            rc_m_hex(ro_addr + 32 * i, 20);
            rc_m_lit(ro_m_both2);
            return rc_fail_msg(1, 32602);
        }
        i = i + 1;
    }
    return 0;
}

// ---- applying the state overrides ----------------------------------------------------------

// Into the open block: each account as overridden (an empty one given no
// storage is removed, as the override touches it under EIP-161; a full
// storage replacement wipes its slots first), then its slots.
fn ro_apply() -> u64 {
    let i = 0;
    let bal = ro_w + 64;
    let ch = ro_w + 96;
    while i < ro_n fuel RO_AMAX {
        let a = ro_addr + 32 * i;
        let f = ro_fl[i];
        state_account(a, bal, ch);
        let nonce = if_nonce;
        if (f & RO_NONCE) != 0 {
            nonce = ro_nonce[i];
        }
        if (f & RO_BAL) != 0 {
            mem_copy(bal, ro_bal + 32 * i, 32);
        }
        let c = 0;
        let cn = 0;
        if (f & RO_CODE) != 0 {
            c = ro_heap + ro_co[i];
            cn = ro_cn[i];
            if cn == 0 {
                mem_copy(ch, imp_ehash, 32);
            } else {
                keccak256(c, cn, ch);
            }
        } else if (f & RO_STATE) != 0 && mem_eq(ch, imp_ehash, 32) == 0 {
            // the destroy below drops the code: keep it
            if state_code(ch) == IF_OK {
                c = if_code;
                cn = if_code_len;
            }
        }
        let empty = 0;
        if nonce == 0 && hd_iszero(bal, 32) == 1 && mem_eq(ch, imp_ehash, 32) == 1 {
            empty = 1;
        }
        let keep = 1;
        if empty == 1 && (f & RO_STATE) == 0 && ((f & RO_DIFF) == 0 || ro_sn[i] == 0) {
            keep = 0;
        }
        if (f & RO_STATE) != 0 || keep == 0 {
            state_destroy(a);
        }
        if keep == 1 {
            if cn != 0 && ((f & RO_CODE) != 0 || (f & RO_STATE) != 0) {
                state_set_code(a, c, cn);
            }
            state_set_account(a, nonce, bal, ch);
        }
        let k = 0;
        while k < ro_sn[i] fuel RO_SMAX {
            let s = ro_s0[i] + k;
            state_sstore(a, ro_sk + 32 * s, ro_sv + 32 * s);
            k = k + 1;
        }
        i = i + 1;
    }
    return 0;
}

// ---- BlockOverrides --------------------------------------------------------------------

var ro_k_num: [u8; 8] = "number";
var ro_k_num2: [u8; 16] = "blockNumber";
var ro_k_diffy: [u8; 16] = "difficulty";
var ro_k_time: [u8; 8] = "time";
var ro_k_time2: [u8; 16] = "timestamp";
var ro_k_gl: [u8; 16] = "gasLimit";
var ro_k_cb: [u8; 16] = "coinbase";
var ro_k_cb2: [u8; 16] = "feeRecipient";
var ro_k_rnd: [u8; 8] = "random";
var ro_k_rnd2: [u8; 16] = "prevRandao";
var ro_k_bf: [u8; 8] = "baseFee";
var ro_k_bf2: [u8; 16] = "baseFeePerGas";
var ro_k_blob: [u8; 16] = "blobBaseFee";
var ro_k_br: [u8; 16] = "beaconRoot";
var ro_k_br2: [u8; 24] = "parentBeaconBlockRoot";
var ro_k_bh: [u8; 16] = "blockHash";

// The blockHash map: u64 keys (decimal strings), B256 values.
@must fn ro_bhash(a: u64, n: u64) -> u64 {
    let oe = a + n;
    if load8(a) != '{' {
        return ro_bad();
    }
    let p = a + 1;
    while p != 0 fuel 1048576 {
        p = ro_member(p, oe);
        if p == 0 {
            return ro_bad();
        }
        if ro_kn == 4294967295 {
            return 0;
        }
        let end = ro_mend;
        if ro_kn == 0 {
            return ro_bad();
        }
        let v = 0;
        let j = 0;
        while j < ro_kn fuel 32 {
            let d = load8(ro_ko + j);
            if d < '0' || d > '9' || (j == 1 && v == 0) {
                if j == 0 {
                    return ro_bad();
                }
                rc_m_reset();
                if d >= '0' && d <= '9' {
                    rc_m_lit(ro_m_num);     // a leading zero
                } else {
                    rc_m_lit(ro_m_qte);
                }
                return ro_serde_end(ro_ko + j + 1 - ro_pbase);
            }
            v = v * 10 + d - '0';
            j = j + 1;
        }
        let h = ro_w + 128;
        if ro_fixed(ro_vo, ro_vn, h, 32) != 0 {
            return 1;
        }
        // a repeated number keeps the last hash (BTreeMap)
        let i = 0;
        while i < ro_bh_n && ro_bh_num[i] != v fuel RO_BHMAX {
            i = i + 1;
        }
        if i == ro_bh_n {
            if ro_bh_n >= RO_BHMAX {
                return ro_bad();
            }
            ro_bh_n = ro_bh_n + 1;
        }
        ro_bh_num[i] = v;
        mem_copy(ro_bh_h + 32 * i, h, 32);
        if end == 1 {
            return 0;
        }
    }
    return 0;
}

fn ro_parse_block(a: u64, n: u64, base: u64) -> u64 {
    ro_init();
    ro_block_clear();
    if n == 0 || ro_is_null(a, n) == 1 {
        return 0;
    }
    ro_pbase = base;
    if load8(a) != '{' {
        return ro_bad();
    }
    let oe = a + n;
    let p = a + 1;
    let w = ro_w + 160;
    while p != 0 fuel 64 {
        p = ro_member(p, oe);
        if p == 0 {
            return ro_bad();
        }
        if ro_kn == 4294967295 {
            break;
        }
        let ko = ro_ko;
        let kn = ro_kn;
        let vo = ro_vo;
        let vn = ro_vn;
        let end = ro_mend;
        if ro_is_null(vo, vn) == 0 {
            if rq_eq(ko, kn, ro_k_num) == 1 || rq_eq(ko, kn, ro_k_num2) == 1 {
                if ro_u256(vo, vn, w) != 0 {
                    return 1;
                }
                ro_b_num = ro_low64(w);
                if ro_big == 1 {
                    ro_b_num = 18446744073709551615;
                }
                ro_has_num = 1;
            } else if rq_eq(ko, kn, ro_k_diffy) == 1 {
                if ro_u256(vo, vn, w) != 0 {
                    return 1;
                }
            } else if rq_eq(ko, kn, ro_k_time) == 1 || rq_eq(ko, kn, ro_k_time2) == 1 {
                ro_b_time = rq_qty(vo, vn);
                if rq_bad == 1 {
                    return ro_bad();
                }
                ro_has_time = 1;
            } else if rq_eq(ko, kn, ro_k_gl) == 1 {
                ro_b_gl = rq_qty(vo, vn);
                if rq_bad == 1 {
                    return ro_bad();
                }
                ro_has_gl = 1;
            } else if rq_eq(ko, kn, ro_k_cb) == 1 || rq_eq(ko, kn, ro_k_cb2) == 1 {
                if ro_fixed(vo, vn, ro_b_cb, 20) != 0 {
                    return 1;
                }
                ro_has_cb = 1;
            } else if rq_eq(ko, kn, ro_k_rnd) == 1 || rq_eq(ko, kn, ro_k_rnd2) == 1 {
                if ro_fixed(vo, vn, ro_b_rnd, 32) != 0 {
                    return 1;
                }
                ro_has_rnd = 1;
            } else if rq_eq(ko, kn, ro_k_bf) == 1 || rq_eq(ko, kn, ro_k_bf2) == 1 {
                if ro_u256(vo, vn, w) != 0 {
                    return 1;
                }
                ro_b_bf = ro_low64(w);       // saturating to u64
                if ro_big == 1 {
                    ro_b_bf = 18446744073709551615;
                }
                ro_has_bf = 1;
            } else if rq_eq(ko, kn, ro_k_blob) == 1 {
                if ro_u256(vo, vn, ro_b_blob) != 0 {
                    return 1;
                }
                // saturating to u128
                let big = 0;
                let j = 0;
                while j < 16 fuel 16 {
                    if load8(ro_b_blob + j) != 0 {
                        big = 1;
                    }
                    j = j + 1;
                }
                if big == 1 {
                    j = 0;
                    while j < 32 fuel 32 {
                        if j < 16 {
                            store8(ro_b_blob + j, 0);
                        } else {
                            store8(ro_b_blob + j, 255);
                        }
                        j = j + 1;
                    }
                }
                ro_has_blob = 1;
            } else if rq_eq(ko, kn, ro_k_br) == 1 || rq_eq(ko, kn, ro_k_br2) == 1 {
                if ro_fixed(vo, vn, w, 32) != 0 {
                    return 1;
                }
            } else if rq_eq(ko, kn, ro_k_bh) == 1 {
                if ro_bhash(vo, vn) != 0 {
                    return 1;
                }
            }
        }
        if end == 1 {
            break;
        }
    }
    ro_b_on = ro_has_num | ro_has_time | ro_has_gl | ro_has_cb | ro_has_rnd | ro_has_bf | ro_has_blob;
    return 0;
}

fn ro_env(base: u64) -> u64 {
    ro_init();
    if ro_b_on == 0 {
        return base;
    }
    mem_copy(ro_benv, base, BE_SIZE);
    if ro_has_num == 1 {
        store64(ro_benv + BE_NUMBER, ro_b_num);
    }
    if ro_has_time == 1 {
        store64(ro_benv + BE_TIMESTAMP, ro_b_time);
    }
    if ro_has_gl == 1 {
        store64(ro_benv + BE_GAS_LIMIT, ro_b_gl);
    }
    if ro_has_bf == 1 {
        store64(ro_benv + BE_BASE_FEE, ro_b_bf);
    }
    if ro_has_cb == 1 {
        let j = 0;
        while j < 32 fuel 32 {
            store8(ro_benv + BE_COINBASE + j, 0);
            j = j + 1;
        }
        mem_copy(ro_benv + BE_COINBASE, ro_b_cb, 20);
    }
    if ro_has_rnd == 1 {
        mem_copy(ro_benv + BE_PREVRANDAO, ro_b_rnd, 32);
    }
    return ro_benv;
}

// After exec_block_begin: the overridden number (num, the block's own
// when there is none), blob base fee and BLOCKHASH entries in place;
// ro_end puts the hash ring and the blob fee back.
fn ro_begin(num: u64) -> u64 {
    ro_saved = 0;
    ro_blob_save = tp_blobfee_fixed;
    if ro_any() == 0 {
        return 0;
    }
    if ro_has_num == 1 {
        let w = ro_w + 192;
        w_set64(w, ro_b_num);
        env_set(ENV_NUMBER, w);
    }
    if ro_has_blob == 1 {
        w_copy(ro_blobw_save, ev_blobfee);
        tp_blobfee_fixed = 1;
        w_from_be(ev_blobfee, ro_b_blob, 0, 32);
    }
    if ro_bh_n != 0 {
        if if_bh == 0 {
            if_bh = arena_alloc(256 * 32);
        }
        mem_copy(ro_bh_save, if_bh, 256 * 32);
        let i = 0;
        while i < 256 fuel 256 {
            ro_bhn_save[i] = if_bh_num[i];
            i = i + 1;
        }
        ro_saved = 1;
        i = 0;
        while i < ro_bh_n fuel RO_BHMAX {
            let b = ro_bh_num[i];
            if b < num && b + 256 >= num {
                if_bh_put(b, ro_bh_h + 32 * i);
            }
            i = i + 1;
        }
    }
    return 0;
}

fn ro_end() -> u64 {
    if ro_has_blob == 1 {
        w_copy(ev_blobfee, ro_blobw_save);
    }
    tp_blobfee_fixed = ro_blob_save;
    if ro_saved == 1 {
        mem_copy(if_bh, ro_bh_save, 256 * 32);
        let i = 0;
        while i < 256 fuel 256 {
            if_bh_num[i] = ro_bhn_save[i];
            i = i + 1;
        }
        ro_saved = 0;
    }
    return 0;
}
@legacy;
