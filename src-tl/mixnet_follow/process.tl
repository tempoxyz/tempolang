@legacy;
// Small Linux x86-64 exec/env adapter. Existing sys.tl owns pipes/wait/I/O.
// No trusted exemption: raw C-string discovery and OS provenance remain legacy.
var mf_pool: u64;
var mf_buf: [u8; 65536];
var mf_filtered: [u8; 65537];
var mf_url: [u8; MF_CAP];
var mf_header: [u8; 24];
var mf_proc: [u8; 20] = "/proc/self/environ";
var mf_empty: [u8; 1];
var mf_null: [u8; 10] = "/dev/null";

fn mf_len(p: u64) -> u64 {
    if p == 0 { return 0; }
    let i = 0;
    while i < MF_CAP fuel MF_CAP {
        if load8(p + i) == 0 { return i; } i = i + 1;
    }
    return rt_fatal(70);
}
fn mf_cat(a: u64, b: u64) -> u64 {
    return mf_owned_cat(mf_pool, FL_MEM, a, mf_len(a), b, mf_len(b));
}
fn mf_dec(v: u64) -> u64 {
    return mf_owned_dec(mf_pool, FL_MEM, v);
}
fn mf_get(key: u64) -> u64 {
    return mf_owned_get(mf_pool, FL_MEM, key, mf_len(key));
}
fn mf_default(key: u64, value: u64) -> u64 {
    return mf_owned_default(mf_pool, FL_MEM, key, mf_len(key), value);
}
fn mf_set(key: u64, value: u64) -> u64 {
    return mf_owned_set(mf_pool, FL_MEM, key, mf_len(key), value, mf_len(value));
}
// Preserve the export attribute of shell assignments, without exporting new keys.
fn mf_assign(key: u64, value: u64) -> u64 {
    return mf_owned_assign(mf_pool, FL_MEM, key, mf_len(key), value, mf_len(value));
}
fn mf_init() -> u64 {
    mf_pool = rt_mmap(FL_MEM); mf_used = 0;
    let p = mf_owned_alloc(mf_pool, FL_MEM, MF_CAP);
    let n = sys_read_file(bufaddr(mf_proc), p, MF_CAP);
    if n == U64_ALL { return rt_fatal(74); }
    let status = mf_env_decode(p, n);
    if status != 0 { return rt_fatal(status); }
    return 0;
}
fn mf_exec_abi(exe: u64, av: u64, env: u64) -> u64 {
    return syscall6(59, exe, av, env, 0, 0, 0);
}
fn mf_exec() -> u64 {
    mf_exec_abi(bufaddr(mf_envexe), mf_av, mf_env); return rt_fatal(127);
}
// Run inherited stdout (0), stdout -> stderr (1), discard stdout (2).
fn mf_run(mode: u64) -> u64 {
    flush(); let pid = syscall6(57, 0, 0, 0, 0, 0, 0);
    if slt(pid, 0) { return rt_fatal(71); }
    if pid == 0 {
        if mode == 1 && syscall6(33, 2, 1, 0, 0, 0, 0) != 1 { exit(126); }
        if mode == 2 {
            let fd = sys_open(bufaddr(mf_null), 1, 0);
            if slt(fd, 0) || syscall6(33, fd, 1, 0, 0, 0, 0) != 1 { exit(126); }
            if fd != 1 { sys_close(fd); }
        }
        mf_exec();
    }
    return sys_wait(pid);
}
fn mf_capture() -> u64 {
    let pid = sys_fork_capture(); if pid == 0 { mf_exec(); }
    let n = sys_collect(bufaddr(mf_buf), 65536);
    let status = sys_wait(pid);
    if status != 0 { exit(status); }
    if n >= 65536 { return rt_fatal(70); }
    n = mf_trim(bufaddr(mf_buf), n); return mf_owned_copy(mf_pool, FL_MEM, bufaddr(mf_buf), n);
}
fn mf_text(fd: u64, p: u64) -> u64 {
    if sys_write_all(fd, p, mf_len(p)) != 0 { return rt_fatal(74); } return 0;
}
// Read only the snapshot header, not the potentially very large state body.
fn mf_next(path: u64) -> u64 {
    if mf_len(path) == 0 { return 1; }
    let fd = sys_open(path, 0, 0); if slt(fd, 0) { return 1; }
    let n = 0; let i = 0;
    while n < 24 && i < 1048576 fuel 1048576 {
        i = i + 1;
        let r = syscall6(0, fd, bufaddr(mf_header) + n, 24 - n, 0, 0, 0);
        if r == wsub(0, 4) { continue; }
        if r == 0 { break; }
        if slt(r, 0) || r > 24 - n { sys_close(fd); return rt_fatal(74); }
        n = n + r;
    }
    sys_close(fd); if n == 0 { return 1; }
    let next = mf_snapshot_next(bufaddr(mf_header), n);
    if next == U64_ALL { return rt_fatal(64); } return next;
}
// Streaming filter: no complete genesis buffering, including across 64 KiB.
fn mf_genesis() -> u64 {
    mf_filter_state = 0;
    let pid = sys_fork_capture(); if pid == 0 { mf_exec(); }
    let fd = sys_rfd; let i = 0;
    while i < 1073741824 fuel 1073741824 {
        i = i + 1;
        let n = syscall6(0, fd, bufaddr(mf_buf), 65536, 0, 0, 0);
        if slt(n, 0) && rt_retry(n, fd, 1) { continue; }
        if n == 0 { break; }
        if slt(n, 0) || n > 65536 { return rt_fatal(74); }
        let used = mf_genesis_chunk(bufaddr(mf_buf), n, bufaddr(mf_filtered), 65537);
        if used == U64_ALL || sys_write_all(1, bufaddr(mf_filtered), used) != 0 { exit(74); }
    }
    // grep emits a newline for an unterminated kept last line.
    if mf_filter_state == 1 { put('G'); }
    if mf_filter_state == 1 || mf_filter_state == 2 { put(10); }
    flush(); sys_close(fd); sys_wait(pid); return 0;
}
