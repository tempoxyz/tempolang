// Candidate fetch.sh implementation; production shell unchanged until gate.
// CLI/env deliberately identical: RPC FIRST COUNT [STRIDE], PRE FROM CHAIN REQ.
var fb_environ: [u8; 19] = "/proc/self/environ";
var fb_e_PRE: [u8; 5] = "PRE=";
var fb_e_FROM: [u8; 6] = "FROM=";
var fb_e_CHAIN: [u8; 7] = "CHAIN=";
var fb_e_REQ: [u8; 5] = "REQ=";
var fb_one: [u8; 2] = "1";
var fb_twenty: [u8; 3] = "20";
// Entry values are never rewritten or logged; first match mirrors exec env.
fn fb_env(name: u64, fallback: u64) -> u64 {
    let pos = 0; let entries = 0; let keyn = fb_len(name);
    while pos < wf_env_bytes && entries < WF_CAP fuel WF_CAP {
        let start = pos;
        while pos < wf_env_bytes && load8(wf_env_data + pos) != 0 fuel WF_CAP { pos = pos + 1; }
        if pos >= wf_env_bytes { return wf_die(64); }
        let size = pos - start;
        if size > keyn && wfb_equal_at(wf_env_data, wf_env_bytes, start, name, keyn) { return wf_env_data + start + keyn; }
        pos = pos + 1; entries = entries + 1;
    }
    return fallback;
}
fn fb_environment() -> u64 {
    let p = rt_mmap(WF_CAP); let n = sys_read_file(bufaddr(fb_environ), p, WF_CAP);
    if n == U64_ALL { return wf_die(64); }
    wf_env_data = p; wf_env_bytes = n; wf_envp = rt_mmap((n + 1) * 8);
    let pos = 0; let entries = 0;
    while pos < n && entries < WF_CAP fuel WF_CAP {
        store64(wf_envp + entries * 8, p + pos); entries = entries + 1;
        while pos < n && load8(p + pos) != 0 fuel WF_CAP { pos = pos + 1; }
        if pos >= n { return wf_die(64); } pos = pos + 1;
    }
    store64(wf_envp + entries * 8, 0); return 0;
}
fn main() -> u64 {
    if argc() < 4 { return wf_die(64); }
    fb_heap = rt_mmap(FB_HEAP); fb_buf = rt_mmap(WF_CAP); wf_capture = rt_mmap(JS_CAP);
    fb_cache = rt_mmap(J_NODE_CAP * 8); j_init(); fb_environment();
    fb_rpc = sys_argv(1); let first = fb_shellnum(sys_argv(2)); let count = fb_decimal(sys_argv(3)); let stride = 1;
    if argc() >= 5 { stride = fb_shellnum(sys_argv(4)); }
    let full = fb_cmp(fb_env(bufaddr(fb_e_FROM), bufaddr(fb_zerodec)), bufaddr(fb_one), 0) == 0;
    let k = 2; if fb_cmp(fb_env(bufaddr(fb_e_PRE), bufaddr(fb_zerodec)), bufaddr(fb_one), 0) == 0 { k = 4; }
    let req = fb_decimal(fb_env(bufaddr(fb_e_REQ), bufaddr(fb_twenty)));
    // Finite resource contract; REQ=0 in the old shell never progresses.
    if req == 0 || req > FB_ITEMS / k || count > 9223372036854775807 { return wf_die(64); }
    if fb_cmp(fb_env(bufaddr(fb_e_CHAIN), bufaddr(fb_zerodec)), bufaddr(fb_one), 0) == 0 {
        fb_request = bufaddr(fb_req_chain); if fb_curl(60) != 0 { return wf_die(1); }
        fb_parse(0); fb_c('C'); fb_c(' '); fb_num(fb_quantity(fb_get(fb_parse_root, bufaddr(fb_k_result))), 10); fb_c(10); fb_flush();
    }
    let i = 0;
    while i < count fuel 9223372036854775807 {
        // No retained per-block pointers cross the batch boundary.
        fb_used = 0; let left = count - i; let size = req; if left < req { size = left; }
        let hi = i + size; fb_batch(first, i, hi, stride, k, full); fb_post(); fb_emit(k); i = hi;
    }
    return 0;
}
@legacy;
