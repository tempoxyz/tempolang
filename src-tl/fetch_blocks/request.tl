// Exact JSON-RPC spelling and global request IDs match the shell reference.
var fb_req_head: [u8; 23] = "{\"jsonrpc\":\"2.0\",\"id\":";
var fb_req_block: [u8; 47] = ",\"method\":\"eth_getBlockByNumber\",\"params\":[\"0x";
var fb_req_raw: [u8; 44] = ",\"method\":\"debug_getRawBlock\",\"params\":[\"0x";
var fb_req_plain: [u8; 51] = ",\"method\":\"debug_traceBlockByNumber\",\"params\":[\"0x";
var fb_req_full: [u8; 9] = "\",true]}";
var fb_req_hashes: [u8; 10] = "\",false]}";
var fb_req_end: [u8; 4] = "\"]}";
var fb_req_plainend: [u8; 32] = "\",{\"tracer\":\"prestateTracer\"}]}";
var fb_req_diffend: [u8; 65] = "\",{\"tracer\":\"prestateTracer\",\"tracerConfig\":{\"diffMode\":true}}]}";
var fb_req_chain: [u8; 60] = "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"eth_chainId\",\"params\":[]}";

fn fb_request_call(id: u64, method: u64, height: u64, ending: u64) -> u64 {
    fb_text(bufaddr(fb_req_head)); fb_num(id, 10); fb_text(method); fb_num(height, 16); fb_text(ending); return 0;
}
// Storage and formatting boundary; checked fbp_plan owns batching/IDs.
var fb_plan_rows: [u64; 12288];
fn fb_batch(first: u64, lo: u64, hi: u64, stride: u64, k: u64, full: u64) -> u64 {
    if hi < lo { return wf_die(64); }
    let calls = fbp_plan(fb_plan_rows, FB_ITEMS, first, lo, hi - lo, stride, k);
    if calls == U64_ALL { return wf_die(64); }
    fb_n = 0; fb_c('['); let i = 0;
    while i < calls && i < FB_ITEMS fuel FB_ITEMS {
        if i != 0 { fb_c(','); }
        let id = fb_plan_rows[i * 3]; let height = fb_plan_rows[i * 3 + 1]; let kind = fb_plan_rows[i * 3 + 2];
        let method = bufaddr(fb_req_block); let ending = bufaddr(fb_req_hashes);
        if full != 0 { ending = bufaddr(fb_req_full); }
        if kind == 1 { method = bufaddr(fb_req_raw); ending = bufaddr(fb_req_end); }
        if kind == 2 { method = bufaddr(fb_req_plain); ending = bufaddr(fb_req_plainend); }
        if kind == 3 { method = bufaddr(fb_req_plain); ending = bufaddr(fb_req_diffend); }
        fb_request_call(id, method, height, ending); i = i + 1;
    }
    fb_c(']'); fb_request = fb_dup(fb_buf, fb_n); fb_request_n = fb_n; fb_n = 0; return 0;
}
@legacy;
