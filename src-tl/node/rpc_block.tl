// Block objects of the node's Ethereum JSON-RPC, checked (no @legacy): the
// consensus form of a block's transaction objects (rpc_strip_block_fields,
// for consensus_getFinalization's body). rpc_block_json and rpc_tx_obj are
// still in node/rpc.tl (rpc_tx_obj calls sighash.tl's tx_keyid, @legacy).

// The consensus form of the tx object written at rj[at..rj_n]: drops its
// top-level blockHash, blockNumber, blockTimestamp, transactionIndex, from
// and gasPrice (what a block body's transactions lack), compacting the
// response in place (each kept field moves down, never up).
var rsb_k1: [u8; 16] = "blockHash";
var rsb_k2: [u8; 16] = "blockNumber";
var rsb_k3: [u8; 16] = "blockTimestamp";
var rsb_k4: [u8; 24] = "transactionIndex";
var rsb_k5: [u8; 8] = "from";
var rsb_k6: [u8; 16] = "gasPrice";
fn rpc_strip_block_fields(at: u64) -> u64 {
    let e = rj_n;
    if e > RJ_CAP {
        return 0;
    }
    let b = mem_sl(rj_mem(), RJ_CAP, 0, e);
    // the object may follow a comma
    let p = at;
    let j = 0;
    while j < 8 && p < e fuel 8 {
        if load8(b + p) == '{' {
            break;
        }
        p = p + 1;
        j = j + 1;
    }
    if p >= e {
        return 0;
    }
    if load8(b + p) != '{' {
        return 0;
    }
    let o = p + 1;               // the write index: at most q (fields move down)
    let q = rq_ws_i(b, e, o);
    let first = 1;
    let nf = 0;                  // fields read: a tx object has a few dozen
    while nf < 4096 && q < e fuel 4096 {
        nf = nf + 1;
        if load8(b + q) != '"' {
            break;
        }
        let ke = rq_str_end_i(b, e, q);
        if ke < q + 2 || ke > e {
            return 0;
        }
        let k = q + 1;
        let kn = wsub(ke, k + 1);
        let c = rq_ws_i(b, e, ke);
        if c >= e {
            return 0;
        }
        let vs = rq_ws_i(b, e, c + 1);
        let ve = rq_skip_i(b, e, vs);
        if ve <= q || ve > e || o > q {
            return 0;
        }
        let drop = rq_eq_at(b, e, k, kn, rsb_k1) | rq_eq_at(b, e, k, kn, rsb_k2) | rq_eq_at(b, e, k, kn, rsb_k3) | rq_eq_at(b, e, k, kn, rsb_k4) | rq_eq_at(b, e, k, kn, rsb_k5) | rq_eq_at(b, e, k, kn, rsb_k6);
        if drop == 0 {
            if first == 0 {
                if o >= q || o >= e {
                    return 0;
                }
                store8(b + o, ',');
                o = o + 1;
            }
            // b[q..ve] down to b[o..]: a forward copy, o <= q
            let n = ve - q;
            let i = 0;
            while i < n fuel 67108864 {
                let d = o + i;
                let s = q + i;
                if d >= e || s >= e {
                    return 0;
                }
                store8(b + d, load8(b + s));
                i = i + 1;
            }
            o = o + n;
            first = 0;
        }
        q = rq_ws_i(b, e, ve);
        if q < e {
            if load8(b + q) == ',' {
                q = rq_ws_i(b, e, q + 1);
            }
        }
    }
    if o >= e {
        return 0;
    }
    store8(b + o, '}');
    rj_n = o + 1;
    return 0;
}
