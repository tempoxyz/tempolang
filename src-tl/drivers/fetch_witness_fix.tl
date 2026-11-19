var wf_child_ms: [u8; 11] = "--child-ms";
var wf_s0_fetch_witness_fix: [u8; 19] = "/proc/self/environ";
var wf_s1_fetch_witness_fix: [u8; 7] = "EPOCH=";
var wf_s2_fetch_witness_fix: [u8; 13] = "PROOF_BATCH=";
var wf_s3_fetch_witness_fix: [u8; 14] = "/usr/bin/curl";
var wf_s4_fetch_witness_fix: [u8; 3] = "--";
var wf_s5_fetch_witness_fix: [u8; 8] = "--epoch";
var wf_s6_fetch_witness_fix: [u8; 8] = "--batch";
var wf_s7_fetch_witness_fix: [u8; 11] = "--attempts";
var wf_s8_fetch_witness_fix: [u8; 11] = "--retry-ms";
var wf_s9_fetch_witness_fix: [u8; 7] = "--curl";

// Witness algorithm behind node/fetch_witness_fix.sh; canonical input list: witness_fix/sources.list.
// Usage: fetch_witness_fix RPC STATE_BIN GRIND_BIN [options] -- VECTORS...
// Options --epoch N --batch N --curl ABS_PATH --attempts N --retry-ms N.
// EPOCH and PROOF_BATCH environment defaults retain shell compatibility.
// No shell, jq, awk, numeric JSON roundtrip, or executable text generation.
var wf_epoch: u64;
var wf_defaults: [u8; 16];
fn wf_environment() -> u64 {
    // This program never mutates its environment. /proc/self/environ is the
    // complete inherited exec-time byte sequence, not a filtered key map.
    // Linux x86_64 exec environments fit below this explicit 8 MiB bound;
    // sys_read_file rejects the cap instead of silently dropping entries.
    let p = rt_mmap(WF_CAP);
    let n = sys_read_file(bufaddr(wf_s0_fetch_witness_fix), p, WF_CAP);
    if n == U64_ALL { wf_die(2); }
    wf_env_data = p; wf_env_bytes = n;
    // At most n entries, including any empty entries. mmap zeroes the final
    // NULL pointer even when the inherited environment itself is empty.
    wf_envp = rt_mmap((n + 1) * 8);
    store64(bufaddr(wf_defaults), wf_epoch);
    store64(bufaddr(wf_defaults) + 8, wf_batch);
    if wfp_environment(p, n, wf_envp, (n + 1) * 8, bufaddr(wf_defaults)) != 0 { wf_die(2); }
    wf_epoch = load64(bufaddr(wf_defaults));
    wf_batch = load64(bufaddr(wf_defaults) + 8);
    // Keep the raw byte mapping alive through every child exec. Only this
    // pointer table is written; values are never printed or written to disk.
    return 0;
}
fn main() -> u64 {
    let n = argc();
    if n < 4 { wf_die(2); }
    wf_heap = rt_mmap(134217728); wf_buf = rt_mmap(WF_CAP); wf_capture = rt_mmap(JS_CAP);
    j_init(); wf_epoch = 21600; wf_batch = 40; wf_attempts = 60; wf_retry_ms = 2000; wf_timeout = 300000;
    wf_environment();
    wf_rpc = sys_argv(1); wf_state = sys_argv(2); wf_grind = sys_argv(3);
    if wf_strlen(wf_rpc) == 0 || load8(wf_state) != '/' || load8(wf_grind) != '/' { wf_die(2); }
    wf_curl = bufaddr(wf_s3_fetch_witness_fix);
    let i = 4;
    while i < n && i < 64 fuel 64 {
        let a = sys_argv(i); if wf_strlen(a) == 0 { break; }
        if wf_eq(a, bufaddr(wf_s4_fetch_witness_fix)) { i = i + 1; break; }
        if wf_eq(a, bufaddr(wf_s5_fetch_witness_fix)) { i = i + 1; if i >= n { wf_die(2); } wf_epoch = wf_decimal(sys_argv(i)); }
        else if wf_eq(a, bufaddr(wf_s6_fetch_witness_fix)) { i = i + 1; if i >= n { wf_die(2); } wf_batch = wf_decimal(sys_argv(i)); }
        else if wf_eq(a, bufaddr(wf_s7_fetch_witness_fix)) { i = i + 1; if i >= n { wf_die(2); } wf_attempts = wf_decimal(sys_argv(i)); }
        else if wf_eq(a, bufaddr(wf_s8_fetch_witness_fix)) { i = i + 1; if i >= n { wf_die(2); } wf_retry_ms = wf_decimal(sys_argv(i)); }
        else if wf_eq(a, bufaddr(wf_child_ms)) { i = i + 1; if i >= n { wf_die(2); } wf_timeout = wf_decimal(sys_argv(i)); }
        else if wf_eq(a, bufaddr(wf_s9_fetch_witness_fix)) { i = i + 1; if i >= n { wf_die(2); } wf_curl = sys_argv(i); }
        else { break; }
        i = i + 1;
    }
    if wf_timeout == 0 || wf_timeout > 300000 || wf_epoch == 0 || wf_batch == 0 || wf_batch > WF_ITEMS || wf_attempts == 0 || wf_attempts > 60 || wf_retry_ms > 2000 || load8(wf_curl) != '/' { wf_die(2); }
    while i < n && i < 64 fuel 64 {
        let path = sys_argv(i); if wf_strlen(path) == 0 { break; }
        wf_load(path); i = i + 1;
    }
    if wf_fn == 0 || i == 64 { wf_die(2); }
    wf_initial(wf_epoch); wf_committee(); wf_collapse(); wf_commit();
    return 0;
}

@legacy;
