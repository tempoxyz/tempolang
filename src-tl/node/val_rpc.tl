// The validator's JSON-RPC (node lane): the follower's node/rpc*.tl served
// by a validator (drivers/sx_validator.tl over node/val_glue.tl, or a
// voter driver), with node/rpc_pool.tl's transactions handed to the block
// builder's mempool (node/mempool.tl), so a raw transaction sent to a tl
// validator lands in the blocks it proposes.
//
//   vr_listen(port)       "H <port>" on the node input: keeps every committed
//                         block for the RPC and listens on 127.0.0.1:port
//                         (0: the store only). 0 ok, 1 the port is taken.
//   vr_poll()             serves the requests and WebSocket frames that are
//                         ready, without waiting (the validator's loop
//                         between its network polls).
//   vr_anchor(raw, n)     the anchor block (genesis): the RPC's first block.
//   vt_committed(s)       node/voter.tl, for each block node_finalized
//                         commits (slot s, state committed, imp_kept its
//                         receipts): the RPC's head moves to it, and its
//                         pool drops what it included and offers the rest
//                         again (rpool_on_block). So every RPC read is the
//                         finalized tip's state, never a candidate overlay.
//   pl_sink_add(p, n, h)  node/rpc_pool.tl: a transaction that turned
//                         pending (complete nonce chain, fee cap at the base
//                         fee) goes to the mempool unless it is there or was
//                         included already; a queued one never does, so the
//                         builder spends no build on a nonce gap.
//   pl_sink_del(h)        a pooled transaction replaced by a higher-priced
//                         one leaves the mempool, so the builder takes the
//                         replacement, as tempo's pool does.
//   vr_pool_has(h32), vr_pool_raw(h32)   the pool's transaction by hash
//                         (devp2p's NewPooledTransactionHashes and
//                         GetPooledTransactions, node/val_glue.tl)
//   vr_gossip_in(p, n)    a transaction a peer gossiped (channel 6, node/
//                         val_glue.tl node_tx_in): admitted to the pool as
//                         eth_sendRawTransaction admits it; 1 admitted.
// Each transaction pl_sink_add hands to the mempool, unless it came from
// a peer, is also gossiped to the validator's tempolang peers
// (node_gossip_tx) and announced to its devp2p peers (dw_announce), so the
// next proposer has it whoever it was sent to.
// The mempool keeps its own rules (arrival order, nonce lanes, strikes,
// time to live) and its other sources (the "M" file); a transaction it
// drops comes back after the next block while the RPC pool holds it.
// Builds without RPC link node/vt_commit_none.tl instead. Names vr_.

var vr_on: u64;
var vr_n_sink: u64;          // handed to the mempool
var vr_n_del: u64;           // replaced, taken out of the mempool
var vr_n_blk: u64;           // committed blocks given to the RPC
var vr_n_req: u64;           // connections and frames served
var vr_gin: u64;             // 1 while a gossiped transaction is admitted

fn vr_listen(port: u64) -> u64 {
    mp_enable();
    if rh_listen(port) != 0 {
        return 1;
    }
    vr_on = 1;
    return 0;
}

fn vr_poll() -> u64 {
    if vr_on == 0 {
        return 0;
    }
    let k = rh_serve_ready(16);
    vr_n_req = vr_n_req + k;
    return k;
}

fn vr_anchor(raw: u64, n: u64) -> u64 {
    if vr_on == 0 {
        return 0;
    }
    return rpc_after_block(raw, n, 0, 0);
}

// 1 when each committed block's receipts must come from its own
// execution on the committed state (node/voter.tl vt_fin_ovl).
@total fn vt_wants_receipts() -> u64 {
    return vr_on;
}

@effect(final) fn vt_committed(s: u64) -> u64 {
    if vr_on == 0 {
        return 0;
    }
    vr_n_blk = vr_n_blk + 1;
    return rpc_after_block(vt_raw[s], vt_len[s], 0, 0);
}

fn pl_sink_add(p: u64, n: u64, h32: u64) -> u64 {
    if vr_on == 0 || mp_find(h32) != MP_NONE || mp_was_included(h32) == 1 {
        return 0;
    }
    if mp_add(p, n) == 1 {
        vr_n_sink = vr_n_sink + 1;
        if vr_gin == 0 {
            node_gossip_tx(p, n);
            dw_announce(p, n, h32);
        }
        return 1;
    }
    return 0;
}

fn vr_gossip_in(p: u64, n: u64) -> u64 {
    if vr_on == 0 {
        return 0;
    }
    vr_gin = 1;
    let r = rpool_gossip_in(p, n);
    vr_gin = 0;
    return r;
}

// The RPC pool's transaction with hash h32 (net/dpeers.tl's lookups):
// vr_pool_has 1 when held; vr_pool_raw its length (vr_rawp its bytes), 0.
var vr_rawp: u64;
fn vr_pool_has(h32: u64) -> u64 {
    if vr_on == 0 {
        return 0;
    }
    return rpool_raw(h32) != 0;
}

fn vr_pool_raw(h32: u64) -> u64 {
    if vr_on == 0 {
        return 0;
    }
    let n = rpool_raw(h32);
    vr_rawp = rpool_rawp;
    return n;
}

fn pl_sink_del(h32: u64) -> u64 {
    if vr_on == 0 {
        return 0;
    }
    let s = mp_find(h32);
    if s != MP_NONE {
        mp_drop(s);
        vr_n_del = vr_n_del + 1;
    }
    return 0;
}
@legacy;
