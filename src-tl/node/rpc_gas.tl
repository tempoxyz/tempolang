// eth_gasPrice, eth_maxPriorityFeePerGas and eth_blobBaseFee for the tl
// follower, beside node/rpc.tl (rpc_gas_dispatch, called from its
// dispatcher).
//
// The tip follows reth's GasPriceOracle::suggest_tip_cap (rpc-eth-types
// gas_oracle.rs at the reth tempo v1.18.3 pins) with the config tempo
// starts it with (bin/tempo defaults.rs: reth's defaults, but
// gpo.ignoreprice 0 and gpo.default-suggested-fee 0): from the head
// back, at most min(head number, 2 * 1024) blocks, each block gives the
// SAMPLE_NUMBER (3) lowest effective tips of its txs (min(max priority
// fee, max fee - base fee), or gas price - base fee; a tx whose fee cap is
// under the base fee and one whose sender is the block's beneficiary are
// skipped), or one 0 when it gives none; the walk stops once 20 blocks
// gave tips. The tip is the sorted values' element (len - 1) * 60 / 100,
// capped at 500 gwei; with no values (head 0) the last price, 0 at start.
// reth keeps the last price per head hash and each block's tips in an
// LRU; so does this (rg_lk/rg_lp, and per store slot the block's tips,
// keyed by number and hash). A follower that started past genesis walks
// only the blocks it holds (reth would read the rest from its database).
// eth_maxPriorityFeePerGas is that tip, eth_gasPrice the tip plus the
// head's own base fee (LoadFee::gas_price), eth_blobBaseFee the next
// block's blob base fee from the head's excess and used blob gas
// (LoadFee::blob_base_fee: node/rpc_fee.tl's Prague parameters).

const RG_BLOCKS = 20;          // gpo.blocks
const RG_PCT = 60;             // gpo.percentile
const RG_SAMPLE = 3;           // SAMPLE_NUMBER
const RG_WALK = 2048;          // 2 * max_block_history
const RG_IGNORE = 0;           // gpo.ignoreprice (tempo)
const RG_MAX = 500000000000;   // gpo.maxprice
const RG_DEFAULT = 0;          // gpo.default-suggested-fee (tempo)
const RG_E = 48;               // cache entry: number + 1, hash key, count, 3 tips

var rn_gasPrice: [u8; 16] = "eth_gasPrice";
var rn_maxPrio: [u8; 32] = "eth_maxPriorityFeePerGas";
var rn_blobBaseFee: [u8; 16] = "eth_blobBaseFee";
var rm_rg_nohdr: [u8; 24] = "header not found";
var rm_rg_noblob: [u8; 32] = "excess blob gas missing";

var rg_cache: u64;             // RS_SLOTS entries of RG_E bytes (mmap on first use)
var rg_lk: u64;                // hash key of the head rg_lp was computed for, 0 none
var rg_lp: u64;                // RG_DEFAULT (0) until the first walk
var rg_v: [u64; 64];           // tips of the populated blocks walked
var rg_nv: u64;

// The cache entry of store slot s, filled from its block when stale.
fn rg_block(s: u64) -> u64 {
    if rg_cache == 0 {
        rg_cache = mmap(RS_SLOTS * RG_E);
    }
    let e = rg_cache + s * RG_E;
    let rec = rs_rec(s);
    let num = load64(rec);
    let k = rs_key(rec + 32);
    if load64(e) == num + 1 && load64(e + 8) == k {
        return e;
    }
    let c = 0;
    rs_pool_mark();
    if rpc_open(s) == 1 {
        let bf = rpc_basefee();
        let ben = po[fld(imp_inner(fld(rpc_root, 0)), 2)];
        let n = load64(rpc_hdr() + 8);
        let i = 0;
        while i < n fuel IMP_MAX_TX {
            let ep = rpc_eff_price(rpc_tx_slot(i), bf);
            if ep >= bf && ep - bf >= RG_IGNORE && mem_eq(rpc_txe(i), ben, 20) == 0 {
                // keep the RG_SAMPLE lowest, ascending
                let tip = ep - bf;
                let j = c;
                if c == RG_SAMPLE {
                    j = RG_SAMPLE - 1;
                    if load64(e + 24 + j * 8) <= tip { j = RG_SAMPLE; }
                }
                if j < RG_SAMPLE {
                    while j > 0 && load64(e + 24 + (j - 1) * 8) > tip fuel RG_SAMPLE {
                        store64(e + 24 + j * 8, load64(e + 24 + (j - 1) * 8));
                        j = j - 1;
                    }
                    store64(e + 24 + j * 8, tip);
                    if c < RG_SAMPLE { c = c + 1; }
                }
            }
            i = i + 1;
        }
    }
    rs_pool_release();
    store64(e, num + 1);
    store64(e + 8, k);
    store64(e + 16, c);
    return e;
}

// The suggested tip at the head; rg_err = 1 when there is no head.
var rg_err: u64;
fn rg_tip() -> u64 {
    rg_err = 0;
    if rs_have == 0 {
        rg_err = 1;
        return 0;
    }
    let hs = rs_slot(rs_head);
    if hs == RS_NONE {
        rg_err = 1;
        return 0;
    }
    let hk = rs_key(rs_rec(hs) + 32);
    if rg_lk != 0 && rg_lk == hk {
        return rg_lp;
    }
    let maxb = rs_head;
    if maxb > RG_WALK { maxb = RG_WALK; }
    rg_nv = 0;
    let zeros = 0;
    let filled = 0;
    let i = 0;
    while i < maxb fuel RG_WALK {
        let s = rs_slot(rs_head - i);
        if s == RS_NONE { break; }
        let e = rg_block(s);
        let c = load64(e + 16);
        if c == 0 {
            zeros = zeros + 1;
        } else {
            let j = 0;
            while j < c fuel RG_SAMPLE {
                rg_v[rg_nv] = load64(e + 24 + j * 8);
                rg_nv = rg_nv + 1;
                j = j + 1;
            }
            filled = filled + 1;
        }
        if filled >= RG_BLOCKS { break; }
        i = i + 1;
    }
    let price = rg_lp;
    let total = zeros + rg_nv;
    if total > 0 {
        // insertion sort of the (at most 60) tips; the zeros sort first
        let a = 1;
        while a < rg_nv fuel 64 {
            let v = rg_v[a];
            let b = a;
            while b > 0 && rg_v[b - 1] > v fuel 64 {
                rg_v[b] = rg_v[b - 1];
                b = b - 1;
            }
            rg_v[b] = v;
            a = a + 1;
        }
        let idx = (total - 1) * RG_PCT / 100;
        if idx < zeros {
            price = 0;
        } else {
            price = rg_v[idx - zeros];
        }
    }
    if price > RG_MAX { price = RG_MAX; }
    rg_lp = price;
    rg_lk = hk;
    return price;
}

fn m_gas_price(with_base: u64) -> u64 {
    let tip = rg_tip();
    if rg_err == 1 {
        return rpc_fail(1, 32001, rm_rg_nohdr, 24);
    }
    if with_base == 0 {
        return rj_qty(tip);
    }
    rs_pool_mark();
    let bf = 0;
    if rpc_open(rs_slot(rs_head)) == 1 {
        bf = rpc_basefee();
    }
    rs_pool_release();
    return rj_qty(tip + bf);
}

fn m_blob_base_fee() -> u64 {
    if rs_have == 0 || rs_slot(rs_head) == RS_NONE {
        return rpc_fail(1, 32001, rm_rg_nohdr, 24);
    }
    rs_pool_mark();
    if rpc_open(rs_slot(rs_head)) == 0 {
        rs_pool_release();
        return rpc_fail(1, 32001, rm_rg_nohdr, 24);
    }
    let inner = imp_inner(fld(rpc_root, 0));
    if pl[inner] <= 18 {
        rs_pool_release();
        return rpc_fail(1, 32000, rm_rg_noblob, 32);
    }
    let x = pv[fld(inner, 18)] + pv[fld(inner, 17)];
    rs_pool_release();
    if x < RF_BLOB_TARGET { x = 0; } else { x = x - RF_BLOB_TARGET; }
    return rj_qty(rf_blob_fee(x));
}

// Called from rpc_dispatch (node/rpc.tl): 1 when m is one of these
// methods, its answer's return in rpc_gas_ret.
var rpc_gas_ret: u64;
@roots(report) fn rpc_gas_dispatch(m: u64, mn: u64) -> u64 {
    if rq_eq(m, mn, rn_gasPrice) == 1 { rpc_gas_ret = m_gas_price(1); return 1; }
    if rq_eq(m, mn, rn_maxPrio) == 1 { rpc_gas_ret = m_gas_price(0); return 1; }
    if rq_eq(m, mn, rn_blobBaseFee) == 1 { rpc_gas_ret = m_blob_base_fee(); return 1; }
    return 0;
}
@legacy;
