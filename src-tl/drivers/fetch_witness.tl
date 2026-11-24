@legacy;
// Binary: fetch_witness ROOT RPC FIRST COUNT [test/control options].
// Canonical bootstrap supplies ROOT; normal script API stays RPC FIRST COUNT.
// This is an unproved OS/argv/JSON adapter, NOT a trusted policy boundary.
var fw_envfile: [u8; 19] = "/proc/self/environ";
var fw_batchkey: [u8; 13] = "PROOF_BATCH=";
var fw_jobskey: [u8; 12] = "PROOF_JOBS=";
var fw_prekey: [u8; 5] = "PRE=";
var fw_fromkey: [u8; 6] = "FROM=";
var fw_pre: [u8; 6] = "PRE=1";
var fw_from: [u8; 7] = "FROM=1";
var fw_shell: [u8; 8] = "/bin/sh";
var fw_curl_default: [u8; 5] = "curl";
var fw_pathkey: [u8; 6] = "PATH=";
var fw_path_default: [u8; 61] = "/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin";
var fw_path: u64;
var fw_fetch_suffix: [u8; 22] = "/src-tl/node/fetch.sh";
var fw_opt_curl: [u8; 7] = "--curl";
var fw_opt_fetch: [u8; 8] = "--fetch";
var fw_opt_attempts: [u8; 11] = "--attempts";
var fw_opt_retry: [u8; 11] = "--retry-ms";
var fw_opt_child: [u8; 11] = "--child-ms";
var fw_fetch: u64;
var fw_first: u64;
var fw_count: u64;
var fw_parser_pid: u64;
var fw_cleanup_bad: u64;
fn fw_environment() -> u64 {
    fw_path = bufaddr(fw_path_default);
    let p = rt_mmap(WF_CAP); let n = sys_read_file(bufaddr(fw_envfile), p, WF_CAP);
    if n == U64_ALL { wf_die(2); }
    fw_envp = rt_mmap((n + 3) * 8); fw_fetch_env = rt_mmap((n + 3) * 8);
    let i = 0; let e = 0; let f = 0;
    while i < n fuel WF_CAP {
        let start = i;
        while i < n && load8(p + i) != 0 fuel WF_CAP { i = i + 1; }
        if i == n { wf_die(2); } let len = i - start;
        store64(fw_envp + e * 8, p + start); e = e + 1;
        if len >= 5 && wfb_equal_at(p, n, start, bufaddr(fw_pathkey), 5) { fw_path = p + start + 5; }
        let pre = wfb_equal_at(p, n, start, bufaddr(fw_prekey), 4);
        let from = wfb_equal_at(p, n, start, bufaddr(fw_fromkey), 5);
        if len < 4 { pre = 0; } if len < 5 { from = 0; }
        if pre == 0 && from == 0 { store64(fw_fetch_env + f * 8, p + start); f = f + 1; }
        if len > 12 && wfb_equal_at(p, n, start, bufaddr(fw_batchkey), 12) { fw_batch = wf_decimal(p + start + 12); }
        if len > 11 && wfb_equal_at(p, n, start, bufaddr(fw_jobskey), 11) { fw_jobs = wf_decimal(p + start + 11); }
        i = i + 1;
    }
    store64(fw_fetch_env + f * 8, bufaddr(fw_pre)); store64(fw_fetch_env + (f + 1) * 8, bufaddr(fw_from));
    return 0;
}
fn fw_fetch_base() -> u64 {
    fw_cmd(bufaddr(fw_shell)); fw_av[1] = fw_fetch; fw_av[2] = fw_rpc;
    fw_av[3] = fw_first; fw_av[4] = fw_count;
    fw_capture[0] = rt_mmap(JS_CAP);
    // Only this serial phase owns all adopted children; proof jobs stay grouped.
    fw_base_active = 1;
    fw_spawn(0, wf_buf, 0, fw_fetch_env, 300000);
    let it = 0;
    while it < 100000000 fuel 100000000 {
        if fw_step(0) != 0 { break; } fw_pause(1); it = it + 1;
    }
    let c = fw_unpark(0); if c == 0 { fw_abort(4); }
    let status = fw_finish(0, c); fw_base_active = 0;
    if status != 0 || fw_bad[0] != 0 || fw_cleanup_bad != 0 || it == 100000000 { fw_abort(1); }
    fw_base = fw_capture[0]; fw_base_n = fw_captured[0]; fw_capture[0] = 0;
    return 0;
}
// The arguments and environment, before any child starts: its exits need
// no drain (main reaches the job table through fw_schedule, so an exit of
// main's own is fw_abort's: docs/TYPESTATE.md, Parking).
fn fw_args() -> u64 {
    if argc() < 5 || argc() > 15 { wf_die(2); }
    wf_heap = rt_mmap(134217728); wf_buf = rt_mmap(WF_CAP); j_init();
    fw_batch = 40; fw_jobs = 4; fw_attempts = 60; fw_retry_ms = 2000; fw_child_ms = 121000;
    fw_environment();
    let root = sys_argv(1); if load8(root) != '/' { wf_die(2); }
    wf_n = 0; wf_text(root); wf_text(bufaddr(fw_fetch_suffix)); fw_fetch = wf_save();
    fw_rpc = sys_argv(2); fw_first = sys_argv(3); fw_count = sys_argv(4);
    if wf_strlen(fw_rpc) == 0 || wf_decimal(fw_count) == 0 { wf_die(2); }
    fw_curl = bufaddr(fw_curl_default); let i = 5;
    while i < argc() fuel 10 {
        let a = sys_argv(i); i = i + 1; if i >= argc() { wf_die(2); } let v = sys_argv(i);
        if wf_eq(a, bufaddr(fw_opt_curl)) { fw_curl = v; }
        else if wf_eq(a, bufaddr(fw_opt_fetch)) { fw_fetch = v; }
        else if wf_eq(a, bufaddr(fw_opt_attempts)) { fw_attempts = wf_decimal(v); }
        else if wf_eq(a, bufaddr(fw_opt_retry)) { fw_retry_ms = wf_decimal(v); }
        else if wf_eq(a, bufaddr(fw_opt_child)) { fw_child_ms = wf_decimal(v); }
        else { wf_die(2); } i = i + 1;
    }
    if fw_batch == 0 || fw_batch > 1000 || fw_jobs == 0 || fw_jobs > FW_JOBS || fw_attempts == 0 || fw_attempts > 60 || fw_retry_ms > 2000 || fw_child_ms == 0 || fw_child_ms > 121000 { wf_die(2); }
    if load8(fw_fetch) != '/' || wf_strlen(fw_curl) == 0 { wf_die(2); }
    return 0;
}
fn main() -> u64 {
    fw_args();
    fw_process_init(); fw_fetch_base(); fw_plan(); fw_batches();
    let b = 0;
    while b < fw_bn fuel FW_BATCHES { fw_result[b] = rt_mmap(JS_CAP); b = b + 1; }
    fw_schedule();
    // Every external child is quiescent before parent JSON parsing/output.
    b = 0;
    while b < fw_bn fuel FW_BATCHES {
        fw_cancel(); fw_schema(fw_result[b], fw_size[b], b, 1);
        syscall6(11, fw_result[b], JS_CAP, 0, 0, 0, 0); b = b + 1;
    }
    let status = fw_output(); fw_cancel(); if status != 0 { return 1; } return 0;
}
