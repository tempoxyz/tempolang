// The JSON-RPC's block-store lookups and block selectors, checked (no
// @legacy): the ring slot of a block number or hash (rs_*, over rpc.tl's
// rs_num ring and rs_ht_* hash table), a JSON block tag, number, hash or
// BlockId to its slot (rpc_sel_*), and the per-type field positions of a
// transaction (rpc_f_*), its effective gas price (rpc_eff_price) and
// pool slot (rpc_tx_slot). rpc.tl keeps the store itself and its writers.

// ---- the request's params ----------------------------------------------------
// rpc_one copies the params array into rq_buf (RQ_CAP mapped bytes, a span
// global): param i is rpc_pl[i] <= RQ_CAP bytes at offset rpc_po[i], read
// through rq_param (checked); rq_elem reads an element rq_elems found in one.
const RQ_CAP = 16777216;     // RH_BUF: no request body is larger
var rq_buf: u64;
var rpc_po: [u64; 64];
var rpc_pl: [u64; 64];
var rpc_np: u64;

// The first n <= rpc_pl[i] bytes of param i (halts otherwise; the
// mapping after rt_fatal is never reached).
@span(return, n) fn rq_param(i: u64, n: u64) -> u64 {
    if i < 64 {
        if rq_buf != 0 {
            if n <= rpc_pl[i] {
                return span_sl(rq_buf, RQ_CAP, rpc_po[i], n);
            }
        }
    }
    rt_fatal(99);
    return nd_mmap(n);
}

// The first n <= rq_en[k] bytes of element k of the last rq_elems over a
// param, which lies in rq_buf (halts otherwise, as rq_param).
@span(return, n) fn rq_elem(k: u64, n: u64) -> u64 {
    if k < 64 {
        let b = rq_buf;
        let e = rq_eo[k];
        if rq_buf != 0 {
            if n <= rq_en[k] {
                if e >= b {
                    return span_sl(rq_buf, RQ_CAP, e - b, n);
                }
            }
        }
    }
    rt_fatal(99);
    return nd_mmap(n);
}

// Copies the params array a[0..n] into rq_buf (mapping it the first time),
// its elements' offsets and lengths into rpc_po/rpc_pl and their count into
// rpc_np: 1, or 0 when malformed, past 64 elements or past RQ_CAP bytes.
@span(a, n) fn rpc_params(a: u64, n: u64) -> u64 {
    if rq_buf == 0 {
        rq_buf = nd_mmap(RQ_CAP);
    }
    if n > RQ_CAP || rq_buf == 0 {
        return 0;
    }
    let b = rq_buf;
    ex_copy_s(span_sl(rq_buf, RQ_CAP, 0, n), a, n);
    // serde error columns count from the byte after the params' '['
    rpc_req_base = b + 1;
    let c = rq_elems(span_sl(rq_buf, RQ_CAP, 0, n), n);
    if c == 4294967295 {
        return 0;
    }
    if c > 64 {
        return 0;
    }
    let i = 0;
    while i < c fuel 64 {
        let e = rq_eo[i];
        let l = rq_en[i];
        if e < b {
            return 0;
        }
        if l > RQ_CAP {
            return 0;
        }
        rpc_po[i] = e - b;
        rpc_pl[i] = l;
        i = i + 1;
    }
    rpc_np = c;
    return 1;
}

// Param i is JSON true.
fn rpc_bool_param(i: u64) -> u64 {
    if i >= rpc_np {
        return 0;
    }
    if i >= 64 {
        return 0;
    }
    if rpc_pl[i] == 4 {
        if load8(rq_param(i, 4)) == 't' {
            return 1;
        }
    }
    return 0;
}

// The block of param 0 by hash (by_hash) or by tag/number.
fn rpc_sel0(by_hash: u64) -> u64 {
    let n = rpc_pl[0];
    if n > RQ_CAP {
        rt_fatal(99);
        return 0;
    }
    if by_hash == 1 {
        return rpc_sel_hashv(rq_param(0, n), n);
    }
    return rpc_sel_tag(rq_param(0, n), n);
}

@total @span(h32, 8) fn rs_key(h32: u64) -> u64 {
    return load64(h32) | 1;
}

// The record of slot s (its number must be checked by the caller).
@trusted("callers pass a live slot (checked against RS_NONE); its record starts with the RS_HDR-byte header in rs_mem") @span(return, 80) fn rs_rec(s: u64) -> u64 {
    return rs_mem + rs_off[s];
}

// Slot of block number n, or RS_NONE.
@total fn rs_slot(n: u64) -> u64 {
    let s = n % RS_SLOTS;
    let v = rs_num[s];
    if rs_have == 0 || n > rs_head || v == 0 || v - 1 != n {
        return RS_NONE;
    }
    return s;
}

// Slot of the block whose hash is h32[0..32], or RS_NONE (also before
// rpc_init maps the hash table).
@total @span(h32, 32) fn rs_by_hash(h32: u64) -> u64 {
    if rs_ht_key == 0 || rs_ht_num == 0 {
        return RS_NONE;
    }
    let k = rs_key(h32);
    let i = (k >> 8) % RS_HT;
    let j = 0;
    while j < RS_PROBE fuel RS_PROBE {
        let e = (i + j) % RS_HT;
        if load64(rs_ht_key + e * 8) == k {
            let s = rs_slot(load64(rs_ht_num + e * 8));
            if s != RS_NONE && mem_eq(rs_rec(s) + 32, h32, 32) == 1 {
                return s;
            }
        }
        j = j + 1;
    }
    return RS_NONE;
}

// ---- block selectors --------------------------------------------------------
// A block tag or number (a JSON value): its slot, RS_NONE when unknown;
// rpc_bad = 1 when the value is malformed (invalid params). rpc_sel_num:
// the number asked for (or the head for a tag). "pending" has no block
// (tempo builds no local pending block: PendingBlockKind::None), so it is
// RS_NONE with rpc_sel_pend = 1 and rpc_sel_num the head, whose state
// the state methods read for it, as the Rust node does.
var rpc_bad: u64;
var rpc_sel_num: u64;
var rpc_sel_hash: u64;       // 1: selected by hash (EIP-1898)
var rpc_sel_pend: u64;       // 1: "pending"
@total @span(a, n) @pre(n <= 268435456) fn rpc_sel_tag(a: u64, n: u64) -> u64 {
    rpc_bad = 0;
    rpc_sel_hash = 0;
    rpc_sel_pend = 0;
    if n > 0 && load8(a) == '{' {
        if rq_get(a, n, rk_blockHash) == 1 {
            return rpc_sel_val(a, n, rq_voff, rq_vn, 1);
        }
        if rq_get(a, n, rk_blockNumber) == 1 {
            return rpc_sel_val(a, n, rq_voff, rq_vn, 0);
        }
        rpc_bad = 1;
        return RS_NONE;
    }
    return rpc_sel_num_tag(a, n);
}

// The value at a[o..o + m] of the object rpc_sel_tag read (rq_get's
// rq_voff and rq_vn): a block hash when hash is 1, else a tag or number.
@total @span(a, n) @pre(n <= 268435456) fn rpc_sel_val(a: u64, n: u64, o: u64, m: u64, hash: u64) -> u64 {
    if o > n {
        rpc_bad = 1;
        return RS_NONE;
    }
    return rpc_sel_vrest(a + o, n - o, m, hash);
}

// rpc_sel_val's value: the first m bytes of b[0..r].
@total @span(b, r) @pre(r <= 268435456) fn rpc_sel_vrest(b: u64, r: u64, m: u64, hash: u64) -> u64 {
    if m > r {
        rpc_bad = 1;
        return RS_NONE;
    }
    if hash == 0 {
        return rpc_sel_num_tag(b, m);
    }
    if rs_tmp == 0 || rq_hex(b, m, rs_tmp, 32) != 32 {
        rpc_bad = 1;
        return RS_NONE;
    }
    rpc_sel_hash = 1;
    let s = rpc_tmp_slot();
    if s != RS_NONE {
        rpc_sel_num = load64(rs_rec(s));
    }
    return s;
}

// A block tag or number (not an object) for rpc_sel_tag: its slot, as
// rpc_sel_tag sets rpc_bad and rpc_sel_*; an object here (a blockNumber
// that is itself an object) is malformed, as reth's BlockNumberOrTag reads it.
@total @span(a, n) @pre(n <= 268435456) fn rpc_sel_num_tag(a: u64, n: u64) -> u64 {
    if rq_is_str(a, n, rt_pending) == 1 {
        rpc_sel_pend = 1;
        rpc_sel_num = rs_head;
        return RS_NONE;
    }
    if rq_is_str(a, n, rt_latest) == 1 || rq_is_str(a, n, rt_finalized) == 1 || rq_is_str(a, n, rt_safe) == 1 {
        if rs_have == 0 {
            rpc_sel_num = 0;
            return RS_NONE;
        }
        rpc_sel_num = rs_head;
        return rs_slot(rs_head);
    }
    if rq_is_str(a, n, rt_earliest) == 1 {
        rpc_sel_num = 0;
        return rs_slot(0);
    }
    let v = rq_qty(a, n);
    if rq_bad == 1 {
        rpc_bad = 1;
        return RS_NONE;
    }
    rpc_sel_num = v;
    return rs_slot(v);
}

// The slot of the block hash rq_hex left in rs_tmp (the guard is again
// here: rq_hex's callees may store rs_tmp as far as check0 knows).
@total fn rpc_tmp_slot() -> u64 {
    if rs_tmp == 0 {
        return RS_NONE;
    }
    return rs_by_hash(rs_tmp);
}

// A block hash value: its slot or RS_NONE; rpc_bad on a malformed hash.
@total @span(a, n) @pre(n <= 268435456) fn rpc_sel_hashv(a: u64, n: u64) -> u64 {
    rpc_bad = 0;
    if rs_tmp == 0 || rq_hex(a, n, rs_tmp, 32) != 32 {
        rpc_bad = 1;
        return RS_NONE;
    }
    return rpc_tmp_slot();
}

// Field positions per type: gas price (legacy, 0x1) or max fee, priority
// fee (99: none), to (99: the first call's), nonce.
@total fn rpc_f_price(ty: TxType) -> u64 {
    if ty == TxType.Legacy { return 1; }
    if ty == TxType.Eip2930 { return 2; }
    if ty == TxType.Tempo { return 2; }
    return 3;
}
@total fn rpc_f_prio(ty: TxType) -> u64 {
    if ty == TxType.Legacy || ty == TxType.Eip2930 { return 99; }
    if ty == TxType.Tempo { return 1; }
    return 2;
}
@total fn rpc_f_nonce(ty: TxType) -> u64 {
    if ty == TxType.Legacy { return 0; }
    if ty == TxType.Tempo { return 7; }
    return 1;
}

// A block id (reth's BlockId): a tag, number or {"blockHash"|"blockNumber"}
// as rpc_sel_tag reads it, or a bare 32-byte hash.
@total @span(a, n) @pre(n <= 268435456) fn rpc_sel_id(a: u64, n: u64) -> u64 {
    if n == 68 && load8(a) == '"' && load8(a + 1) == '0' && (load8(a + 2) == 'x' || load8(a + 2) == 'X') {
        rpc_sel_hash = 1;
        rpc_sel_pend = 0;
        let s = rpc_sel_hashv(a, n);
        if s != RS_NONE {
            rpc_sel_num = load64(rs_rec(s));
        }
        return s;
    }
    return rpc_sel_tag(a, n);
}

// Pool slot of tx k of the open block (rpc_open).
@total fn rpc_tx_slot(k: u64) -> u64 {
    return wadd(pool_v(fld(rpc_root, B_TXS)), k);
}

// A span as u64 (saturating past 8 bytes).
@total fn rpc_su64(f: u64) -> u64 {
    let n = pool_l(f);
    if n > 8 {
        return 18446744073709551615;
    }
    let a = pool_span(f, n);
    let v = 0;
    let i = 0;
    while i < n fuel 8 {
        v = (v << 8) | load8(a + i);
        i = i + 1;
    }
    return v;
}

// Effective gas price of tx slot t at base fee bf (reth's
// effective_gas_price): the gas price, or min(max fee, bf + priority).
@total fn rpc_eff_price(t: u64, bf: u64) -> u64 {
    let ty = TxType(pool_o(t));
    let s = pool_v(t);
    let mf = rpc_su64(fld(s, rpc_f_price(ty)));
    let fp = rpc_f_prio(ty);
    if fp == 99 {
        return mf;
    }
    let pr = rpc_su64(fld(s, fp));
    if pr > 18446744073709551615 - bf {
        return mf;
    }
    if bf + pr < mf {
        return bf + pr;
    }
    return mf;
}
