// Placeholder for node/rpc_call.tl (eth_call, eth_estimateGas).
var rcs_msg: [u8; 40] = "eth_call is not served by this node yet";
fn rpc_eth_call(o: u64, oe: u64) -> u64 {
    return rpc_fail(1, 32601, rcs_msg);
}
fn rpc_eth_estimate(o: u64, oe: u64) -> u64 {
    return rpc_fail(1, 32601, rcs_msg);
}
