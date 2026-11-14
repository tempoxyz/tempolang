// Placeholder for node/rpc_tx.tl (the full transaction object): hash,
// block fields, index and sender only.
var rtx_k_hash: [u8; 8] = "hash";
var rtx_k_bh: [u8; 16] = "blockHash";
var rtx_k_bn: [u8; 16] = "blockNumber";
var rtx_k_ti: [u8; 24] = "transactionIndex";
var rtx_k_from: [u8; 8] = "from";
var rtx_k_type: [u8; 8] = "type";
fn rpc_tx_json(t: u64, hash32: u64, from20: u64, bhash32: u64, number: u64, ts: u64, idx: u64, basefee: u64) -> u64 {
    rj_obj();
    rj_key(rtx_k_type); rj_qty(po[t]);
    rj_key(rtx_k_hash); rj_hex(hash32, 32);
    rj_key(rtx_k_bh); rj_hex(bhash32, 32);
    rj_key(rtx_k_bn); rj_qty(number);
    rj_key(rtx_k_ti); rj_qty(idx);
    rj_key(rtx_k_from); rj_hex(from20, 20);
    rj_end_obj();
    return 0;
}
