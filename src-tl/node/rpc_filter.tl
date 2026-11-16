// Polling filters for the follower's JSON-RPC (node/rpc.tl), as reth serves
// them (crates/rpc/rpc/src/eth/filter.rs): eth_newFilter,
// eth_newBlockFilter, eth_newPendingTransactionFilter, eth_getFilterChanges,
// eth_getFilterLogs and eth_uninstallFilter.
//
// A filter is a slot of FLT_MAX: its kind, its id (a random u128 written as
// a quantity, reth's EthSubscriptionIdProvider), the next block it reports
// (reth's filter.block: the head at install, then the head + 1 after each
// poll that found a new block), its last poll time and, for a log filter,
// the filter object's JSON (parsed again at each poll with node/rpc.tl's
// rpc_filter). reth's quirks are kept: a poll before a new block answers
// [] without draining or touching the poll time; the first poll of a block
// filter reports the head it was installed at; a log filter's fromBlock /
// toBlock, when given, bound every poll (a past toBlock turns later polls
// into "invalid block range params"); "pending" counts as absent (no
// pending block). Filters not polled for FLT_TTL seconds are dropped at the
// next filter call (reth sweeps every 5 minutes); a full table drops the
// least recently polled.
//
// Pending transaction filters read a ring of the hashes the mempool calls
// rpc_pending_add with (each filter keeps its position; at most FLTQ_BUF
// hashes between polls, the rest dropped, like reth's 2048-slot channel).
//
// Ids come from splitmix64 with a fixed seed while the follower only
// answers J lines (so recorded fixtures replay), and from getrandom once it
// listens over HTTP (rh_lfd).

const FLT_MAX = 1024;
const FLT_JCAP = 16384;
const FLT_TTL = 300;
const FLT_NONE = 18446744073709551615;
const FLT_LOG = 1;
const FLT_BLOCK = 2;
const FLT_PEND = 3;
const FLT_PEND_FULL = 4;
const FLTQ_CAP = 65536;
const FLTQ_BUF = 2048;
const FLT_MAX_RANGE = 100000;

var flt_kind: [u64; FLT_MAX];   // 0: free
var flt_block: [u64; FLT_MAX];
var flt_poll: [u64; FLT_MAX];
var flt_pseq: [u64; FLT_MAX];
var flt_jlen: [u64; FLT_MAX];
var flt_id: u64;               // FLT_MAX x 16: the id, big-endian
var flt_json: u64;             // FLT_MAX x FLT_JCAP
var flt_s: u64;
var flt_seeded: u64;           // 1: fixed seed, 2: random
var flt_ts: [u8; 16];
var flt_rnd: [u8; 16];
var flt_idb: [u8; 48];
var flt_idn: u64;
var flt_msg: [u8; 192];
var fltq_ring: u64;             // FLTQ_CAP x 32
var fltq_seq: u64;
var fltq_tx: u64;               // FLTQ_CAP x 8: the pooled tx's handle (node/rpc_pool.tl rpc_pending_tx_json)

var rn_newFilter: [u8; 16] = "eth_newFilter";
var rn_newBlockFilter: [u8; 24] = "eth_newBlockFilter";
var rn_newPendingFilter: [u8; 32] = "eth_newPendingTransactionFilter";
var rn_filterChanges: [u8; 24] = "eth_getFilterChanges";
var rn_filterLogs: [u8; 24] = "eth_getFilterLogs";
var rn_uninstallFilter: [u8; 24] = "eth_uninstallFilter";
var rm_nofilter: [u8; 24] = "filter not found";
var rm_nomore: [u8; 16] = "No more params";
var rm_maxrange: [u8; 40] = "query exceeds max block range 100000";
var rm_bothhash: [u8; 96] = "cannot specify both blockHash and fromBlock/toBlock, choose one or the other at line 1 column ";
var rm_fl_beyond: [u8; 64] = "block range extends beyond current head block: requested ";
var rm_head: [u8; 8] = ", head ";
var rm_nohash: [u8; 32] = "block not found: hash 0x";
var rm_expbool: [u8; 48] = "\", expected a boolean at line 1 column ";
var rm_invstr: [u8; 32] = "invalid type: string \"";
var rk_pending_flt: [u8; 8] = "pending";

@once @total fn flt_init() -> u64 {
    if flt_id != 0 {
        return 0;
    }
    flt_id = nd_mmap(FLT_MAX * 16);
    flt_json = nd_mmap(FLT_MAX * FLT_JCAP);
    fltq_ring = nd_mmap(FLTQ_CAP * 32);
    fltq_tx = nd_mmap(FLTQ_CAP * 8);
    return 0;
}

fn flt_now() -> u64 {
    syscall6(228, 1, bufaddr(flt_ts), 0, 0, 0, 0);
    return load64(bufaddr(flt_ts));
}

// splitmix64
fn flt_rand() -> u64 {
    if flt_seeded != 2 && rh_lfd != 0 {
        syscall6(318, bufaddr(flt_rnd), 16, 0, 0, 0, 0);
        flt_s = load64(bufaddr(flt_rnd)) ^ load64(bufaddr(flt_rnd) + 8);
        flt_seeded = 2;
    }
    if flt_seeded == 0 {
        flt_s = 7640891576956012809;
        flt_seeded = 1;
    }
    flt_s = wadd(flt_s, 11400714819323198485);
    let z = flt_s;
    z = wmul(z ^ (z >> 30), 13787848793156543929);
    z = wmul(z ^ (z >> 27), 10723151780598845931);
    return z ^ (z >> 31);
}

@total fn flt_best() -> u64 {
    if rs_have == 0 {
        return 0;
    }
    return rs_head;
}

@total @pre(d <= 15) fn flt_nibc(d: u64) -> u64 {
    if d < 10 {
        return '0' + d;
    }
    return 'a' + d - 10;
}

// The id of slot i as reth writes it (a quantity) into flt_idb / flt_idn.
fn flt_fmt(i: u64) -> u64 {
    let a = flt_id + i * 16;
    flt_idb[0] = '0';
    flt_idb[1] = 'x';
    let o = 2;
    let k = 0;
    while k < 16 && load8(a + k) == 0 fuel 16 {
        k = k + 1;
    }
    if k == 16 {
        flt_idb[2] = '0';
        flt_idn = 3;
        return 0;
    }
    let first = 1;
    while k < 16 fuel 16 {
        let b = load8(a + k);
        let h = b >> 4;
        if first == 0 || h != 0 {
            flt_idb[o] = flt_nibc(h);
            o = o + 1;
        }
        flt_idb[o] = flt_nibc(b & 15);
        o = o + 1;
        first = 0;
        k = k + 1;
    }
    flt_idn = o;
    return 0;
}

// The slot whose id is the JSON value a..a+n (a string, compared exactly
// as reth's FilterId map does), or FLT_NONE.
fn flt_find(a: u64, n: u64) -> u64 {
    if n < 2 || load8(a) != '"' {
        return FLT_NONE;
    }
    let i = 0;
    while i < FLT_MAX fuel FLT_MAX {
        if flt_kind[i] != 0 {
            flt_fmt(i);
            if flt_idn == n - 2 && mem_eq(bufaddr(flt_idb), a + 1, n - 2) == 1 {
                return i;
            }
        }
        i = i + 1;
    }
    return FLT_NONE;
}

// Drops the filters not polled for FLT_TTL seconds.
fn flt_sweep() -> u64 {
    let now = flt_now();
    let i = 0;
    while i < FLT_MAX fuel FLT_MAX {
        let t = flt_poll[i];
        if flt_kind[i] != 0 && now >= t {
            if now - t >= FLT_TTL {
                flt_kind[i] = 0;
            }
        }
        i = i + 1;
    }
    return 0;
}

// A free slot (the least recently polled one when the table is full).
@total fn flt_alloc() -> u64 {
    let i = 0;
    let old = 0;
    while i < FLT_MAX fuel FLT_MAX {
        if flt_kind[i] == 0 {
            return i;
        }
        if flt_poll[i] < flt_poll[old] {
            old = i;
        }
        i = i + 1;
    }
    return old;
}

// Installs a filter of kind k; answers its id.
fn flt_install(k: u64, jo: u64, jn: u64) -> u64 {
    let i = flt_alloc();
    flt_kind[i] = k;
    flt_block[i] = flt_best();
    flt_poll[i] = flt_now();
    flt_pseq[i] = fltq_seq;
    flt_jlen[i] = jn;
    if jn > 0 {
        mem_copy(flt_json + i * FLT_JCAP, jo, jn);
    }
    let hi = flt_rand();
    let lo = flt_rand();
    let a = flt_id + i * 16;
    let j = 0;
    while j < 8 fuel 8 {
        store8(a + j, (hi >> (56 - 8 * j)) & 255);
        store8(a + 8 + j, (lo >> (56 - 8 * j)) & 255);
        j = j + 1;
    }
    return rj_qty_be(a, 16);
}

fn flt_no_more() -> u64 {
    rpc_inv();
    rpc_set_data(bufaddr(rm_nomore), 14);
    rpc_edata_str = 1;
    return 1;
}

// A serde error as Invalid params data: flt_msg[0..n).
fn flt_serde(n: u64) -> u64 {
    rpc_inv();
    rpc_set_data(bufaddr(flt_msg), n);
    rpc_edata_str = 1;
    return 1;
}

fn flt_put_lit(o: u64, s: u64) -> u64 {
    let i = 0;
    while load8(s + i) != 0 && o + i < 192 fuel 192 {
        flt_msg[o + i] = load8(s + i);
        i = i + 1;
    }
    return o + i;
}

fn flt_put_dec(o: u64, v: u64) -> u64 {
    let d = 1;
    let t = v;
    while t >= 10 fuel 24 {
        t = t / 10;
        d = d + 1;
    }
    let k = d;
    while k > 0 fuel 24 {
        k = k - 1;
        flt_msg[o + k] = '0' + v % 10;
        v = v / 10;
    }
    return o + d;
}

// A filter's fromBlock / toBlock (the JSON value a..a+n) as reth converts
// it: 1 with flt_tv set, 0 for none (pending), 2 when malformed.
var flt_tv: u64;
fn flt_tag(a: u64, n: u64) -> u64 {
    if rq_is_str(a, n, rk_pending_flt) == 1 {
        return 0;
    }
    if n == 4 && load8(a) == 'n' {
        return 0;
    }
    if n > 0 && load8(a) == '{' {
        return 2;
    }
    rpc_sel_tag(a, n);
    if rpc_bad == 1 {
        return 2;
    }
    flt_tv = rpc_sel_num;
    return 1;
}

// Checks a filter object o..oe the way alloy's Filter deserializer does
// (the cases the fixture covers); 0 when good, else the error is set.
fn flt_check(o: u64, oe: u64) -> u64 {
    if rpc_filter(o, oe) != 0 {
        return rpc_inv();
    }
    let hf = rq_get(o, oe - o, rk_fromBlock);
    if hf == 1 && flt_tag(rq_vo, rq_vn) == 2 {
        return rpc_inv();
    }
    let ht = rq_get(o, oe - o, rk_toBlock);
    if ht == 1 && flt_tag(rq_vo, rq_vn) == 2 {
        return rpc_inv();
    }
    if rq_get(o, oe - o, rk_blockHash) == 1 {
        if rq_hex(rq_vo, rq_vn, rs_tmp, 32) != 32 {
            return rpc_inv();
        }
        if hf == 1 || ht == 1 {
            let m = flt_put_lit(0, bufaddr(rm_bothhash));
            let col = oe - o;
            if rpc_req_base != 0 && oe > rpc_req_base {
                col = oe - rpc_req_base;
            }
            m = flt_put_dec(m, col);
            return flt_serde(m);
        }
    }
    return 0;
}

fn m_new_filter() -> u64 {
    flt_init();
    flt_sweep();
    if rpc_np < 1 {
        return flt_no_more();
    }
    let o = rpc_pa[0];
    let n = rpc_pl[0];
    if load8(o) != '{' {
        return rpc_inv();
    }
    if n > FLT_JCAP {
        return rpc_inv();
    }
    if flt_check(o, o + n) != 0 {
        return 1;
    }
    return flt_install(FLT_LOG, o, n);
}

fn m_new_block_filter() -> u64 {
    flt_init();
    flt_sweep();
    return flt_install(FLT_BLOCK, 0, 0);
}

// eth_newPendingTransactionFilter [full]: true for whole transactions.
fn m_new_pending_filter() -> u64 {
    flt_init();
    flt_sweep();
    let k = FLT_PEND;
    if rpc_np >= 1 {
        let a = rpc_pa[0];
        let n = rpc_pl[0];
        if n == 4 && load8(a) == 't' {
            k = FLT_PEND_FULL;
        } else if n == 5 && load8(a) == 'f' {
            k = FLT_PEND;
        } else if n == 4 && load8(a) == 'n' {
            k = FLT_PEND;
        } else if n >= 2 && load8(a) == '"' {
            let m = flt_put_lit(0, bufaddr(rm_invstr));
            let j = 1;
            while j + 1 < n && m < 100 fuel 100 {
                flt_msg[m] = load8(a + j);
                m = m + 1;
                j = j + 1;
            }
            m = flt_put_lit(m, bufaddr(rm_expbool));
            let col = n;
            if rpc_req_base != 0 && a + n > rpc_req_base {
                col = a + n - rpc_req_base;
            }
            m = flt_put_dec(m, col);
            return flt_serde(m);
        } else {
            return rpc_inv();
        }
    }
    return flt_install(k, 0, 0);
}

// The logs of blocks from..to (inclusive) that pass rpc_filter's filter.
fn flt_logs_range(from: u64, to: u64) -> u64 {
    if to < from {
        return rpc_fail(1, 32602, rm_badrange);
    }
    if to - from > FLT_MAX_RANGE {
        return rpc_fail(1, 32602, rm_maxrange);
    }
    rj_arr();
    let span = to - from;
    let k = 0;
    while k <= span fuel 100001 {
        let s = rs_slot(from + k);
        if s != RS_NONE {
            rpc_logs_block(s);
        }
        k = k + 1;
    }
    rj_end_arr();
    return 0;
}

fn flt_beyond(t: u64, best: u64) -> u64 {
    let m = flt_put_lit(0, bufaddr(rm_fl_beyond));
    m = flt_put_dec(m, t);
    m = flt_put_lit(m, bufaddr(rm_head));
    m = flt_put_dec(m, best);
    return rpc_fail_buf(1, 32602, bufaddr(flt_msg), m);
}

// A blockHash filter's block: answers its logs, or reth's -32001.
fn flt_logs_hash(o: u64, oe: u64) -> u64 {
    rq_get(o, oe - o, rk_blockHash);
    rq_hex(rq_vo, rq_vn, rs_tmp, 32);
    let s = rs_by_hash(rs_tmp);
    if s == RS_NONE {
        let m = flt_put_lit(0, bufaddr(rm_nohash));
        let i = 0;
        while i < 32 fuel 32 {
            let b = load8(rs_tmp + i);
            flt_msg[m] = flt_nibc(b >> 4);
            flt_msg[m + 1] = flt_nibc(b & 15);
            m = m + 2;
            i = i + 1;
        }
        return rpc_fail_buf(1, 32001, bufaddr(flt_msg), m);
    }
    rj_arr();
    rpc_logs_block(s);
    rj_end_arr();
    return 0;
}

// The log filter of slot i over its changes since start (getFilterChanges).
fn flt_log_changes(i: u64, start: u64, best: u64) -> u64 {
    let o = flt_json + i * FLT_JCAP;
    let oe = o + flt_jlen[i];
    rpc_filter(o, oe);
    if rq_get(o, oe - o, rk_blockHash) == 1 {
        return flt_logs_hash(o, oe);
    }
    let from = start;
    let to = best;
    if rq_get(o, oe - o, rk_fromBlock) == 1 && flt_tag(rq_vo, rq_vn) == 1 {
        from = flt_tv;
    }
    if rq_get(o, oe - o, rk_toBlock) == 1 && flt_tag(rq_vo, rq_vn) == 1 {
        to = flt_tv;
    }
    if from > to {
        return rpc_fail(1, 32602, rm_badrange);
    }
    if to > best {
        return flt_beyond(to, best);
    }
    return flt_logs_range(from, to);
}

// The log filter of slot i over its whole range (getFilterLogs: reth's
// logs_for_filter, without a pending block).
fn flt_log_all(i: u64) -> u64 {
    let o = flt_json + i * FLT_JCAP;
    let oe = o + flt_jlen[i];
    rpc_filter(o, oe);
    if rq_get(o, oe - o, rk_blockHash) == 1 {
        return flt_logs_hash(o, oe);
    }
    let best = flt_best();
    let pf = 0;
    let from = best;
    let to = best;
    if rq_get(o, oe - o, rk_fromBlock) == 1 {
        if rq_is_str(rq_vo, rq_vn, rk_pending_flt) == 1 {
            pf = 1;
        } else if flt_tag(rq_vo, rq_vn) == 1 {
            from = flt_tv;
        }
    }
    let tnum = 0;
    let tother = 0;
    if rq_get(o, oe - o, rk_toBlock) == 1 {
        if rq_is_str(rq_vo, rq_vn, rk_pending_flt) == 0 && flt_tag(rq_vo, rq_vn) == 1 {
            to = flt_tv;
            if load8(rq_vo) == '"' && load8(rq_vo + 1) == '0' {
                tnum = 1;
            } else {
                tother = 1;
            }
        }
    }
    // a pending fromBlock with a toBlock tag other than pending: always empty
    if pf == 1 && tother == 1 {
        rj_arr();
        rj_end_arr();
        return 0;
    }
    if (tnum == 1 || tother == 1) && to > best {
        return flt_beyond(to, best);
    }
    if from > to {
        return rpc_fail(1, 32602, rm_badrange);
    }
    return flt_logs_range(from, to);
}

// The pending hashes (or transactions) slot i has not reported.
fn flt_drain(i: u64) -> u64 {
    let s = flt_pseq[i];
    flt_pseq[i] = fltq_seq;
    if fltq_seq - s > FLTQ_CAP {
        s = fltq_seq;
    }
    let e = fltq_seq;
    if e - s > FLTQ_BUF {
        e = s + FLTQ_BUF;
    }
    rj_arr();
    while s < e fuel FLTQ_CAP {
        let r = s % FLTQ_CAP;
        if flt_kind[i] == FLT_PEND_FULL {
            // handle 0: a promotion, which the full listener does not see
            if load64(fltq_tx + r * 8) != 0 {
                rpc_pending_tx_json(load64(fltq_tx + r * 8), fltq_ring + r * 32);
            }
        } else {
            rj_hex(fltq_ring + r * 32, 32);
        }
        s = s + 1;
    }
    rj_end_arr();
    return 0;
}

fn m_filter_changes() -> u64 {
    flt_init();
    flt_sweep();
    if rpc_np < 1 {
        return flt_no_more();
    }
    let i = flt_find(rpc_pa[0], rpc_pl[0]);
    if i == FLT_NONE {
        return rpc_fail(1, 32000, rm_nofilter);
    }
    let best = flt_best();
    if flt_block[i] > best {
        rj_arr();
        rj_end_arr();
        return 0;
    }
    let start = flt_block[i];
    flt_block[i] = best + 1;
    flt_poll[i] = flt_now();
    let k = flt_kind[i];
    if k == FLT_BLOCK {
        rj_arr();
        let b = start;
        while b <= best fuel 1048576 {
            let s = rs_slot(b);
            if s != RS_NONE {
                rj_hex(rs_rec(s) + 32, 32);
            }
            b = b + 1;
        }
        rj_end_arr();
        return 0;
    }
    if k == FLT_LOG {
        return flt_log_changes(i, start, best);
    }
    return flt_drain(i);
}

fn m_filter_logs() -> u64 {
    flt_init();
    flt_sweep();
    if rpc_np < 1 {
        return flt_no_more();
    }
    let i = flt_find(rpc_pa[0], rpc_pl[0]);
    if i == FLT_NONE || flt_kind[i] != FLT_LOG {
        return rpc_fail(1, 32000, rm_nofilter);
    }
    flt_poll[i] = flt_now();
    return flt_log_all(i);
}

fn m_uninstall_filter() -> u64 {
    flt_init();
    flt_sweep();
    if rpc_np < 1 {
        return flt_no_more();
    }
    let i = flt_find(rpc_pa[0], rpc_pl[0]);
    if i >= FLT_MAX {
        return rj_bool(0); // FLT_NONE
    }
    flt_kind[i] = 0;
    return rj_bool(1);
}

// A transaction that entered the pending pool (h32: its hash; t: the
// pool's handle for rpc_pending_tx_json, 0 for a promotion, which full
// pending filters do not report), for pending filters.
fn rpc_pending_add(h32: u64, t: u64) -> u64 {
    flt_init();
    let r = fltq_seq % FLTQ_CAP;
    mem_copy(fltq_ring + r * 32, h32, 32);
    store64(fltq_tx + r * 8, t);
    fltq_seq = fltq_seq + 1;
    // and to newPendingTransactions subscriptions (node/rpc_ws.tl)
    return rws_on_pending(h32, t);
}

// Called from rpc_dispatch (node/rpc.tl): 1 when m is a filter method, its
// answer's return in rpc_extra_ret.
@roots(report) fn rpc_filters(m: u64, mn: u64) -> u64 {
    if rq_eq(m, mn, rn_newFilter) == 1 { rpc_extra_ret = m_new_filter(); return 1; }
    if rq_eq(m, mn, rn_newBlockFilter) == 1 { rpc_extra_ret = m_new_block_filter(); return 1; }
    if rq_eq(m, mn, rn_newPendingFilter) == 1 { rpc_extra_ret = m_new_pending_filter(); return 1; }
    if rq_eq(m, mn, rn_filterChanges) == 1 { rpc_extra_ret = m_filter_changes(); return 1; }
    if rq_eq(m, mn, rn_filterLogs) == 1 { rpc_extra_ret = m_filter_logs(); return 1; }
    if rq_eq(m, mn, rn_uninstallFilter) == 1 { rpc_extra_ret = m_uninstall_filter(); return 1; }
    return 0;
}

@legacy;
