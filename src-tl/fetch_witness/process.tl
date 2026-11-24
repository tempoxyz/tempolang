@legacy;
// Linux x86-64 boundary, adapted from witness_fix/process.tl. Every external
// child owns a fresh process group. Keep its leader reserved with WNOWAIT
// until the last group signal, then reap it AND adopted same-group children.
// The base helper can create nested groups: its separate, serial phase also
// drains exact adopted children, never guessed PIDs or descendant groups.
// No policy subprocesses; only /bin/sh canonical fetch.sh and curl transport.
var fw_memname: [u8; 14] = "fetch-witness";
var fw_clock: [u8; 16];
var fw_wait: [u8; 128];
var fw_pipe: [u8; 8];
var fw_mask: [u8; 8];
var fw_zero: [u8; 32];
var fw_sigbuf: [u8; 128];
var fw_sigfd: u64;
var fw_envp: u64;
var fw_fetch_env: u64;
var fw_av: [u64; 24];
// A transport child (#669). Each job slot's child waits in fw_pid between
// scheduler steps, so the table itself is the session's parking
// (docs/TYPESTATE.md, Parking): fw_fork makes a FwLive, fw_park and
// fw_unpark are the only writers of fw_pid, fw_finish (SIGKILL to the
// group, the leader reaped, the group drained) is the only end, and a call
// that never returns in a function naming fw_pid must be fw_abort, the
// drain, which takes every slot out and finishes it first: a cancellation
// cannot exit with a child still parked (124).
session FwChild {
    -> FwLive by fw_fork;
    FwLive -> by fw_park;
    -> FwLive by fw_unpark;
    FwLive: fw_drain;
    FwLive -> by fw_finish;
    parks fw_pid;
    drain fw_abort;
    callers;
    outlives;
}
var fw_pid: [u64; FW_JOBS];
var fw_rd: [u64; FW_JOBS];
var fw_capture: [u64; FW_JOBS];
var fw_captured: [u64; FW_JOBS];
var fw_end: [u64; FW_JOBS];
var fw_which: [u64; FW_JOBS];
var fw_done: [u64; FW_JOBS];
var fw_eof: [u64; FW_JOBS];
var fw_bad: [u64; FW_JOBS];
var fw_child_ms: u64;
var fw_retained: u64;
var fw_attempts: u64;
var fw_retry_ms: u64;
var fw_base_active: u64;
var fw_proc: [u8; 6] = "/proc";
var fw_dirents: [u8; 4096];
fn fw_now() -> u64 {
    if syscall6(228, 1, bufaddr(fw_clock), 0, 0, 0, 0) != 0 { fw_abort(4); }
    return load64(bufaddr(fw_clock)) * 1000 + load64(bufaddr(fw_clock) + 8) / 1000000;
}
fn fw_pause(ms: u64) -> u64 { syscall6(7, 0, 0, ms, 0, 0, 0); return 0; }
fn fw_drain(group: FwLive) -> u64 {
    // Use raw clock here to avoid cleanup recursion on clock failure.
    let it = 0;
    while it < 200 fuel 200 {
        let r = syscall6(61, wsub(0, group), bufaddr(fw_wait), 1, 0, 0, 0);
        if r == wsub(0, 10) { return 0; }
        if slt(r, 0) && r != wsub(0, 4) { return 1; }
        if r == 0 { fw_pause(10); }
        it = it + 1;
    }
    return 1;
}
// /proc supplies candidates only, NOT ownership. WNOWAIT waitid succeeds
// only for our unreaped child (si_pid may be zero while it is still alive).
// No reap occurs during this scan, so that positive PID cannot be reused.
fn fw_base_signal_child(pid: u64) -> u64 {
    if pid <= 1 || pid > 2147483647 { return 1; }
    let w = syscall6(247, 1, pid, bufaddr(fw_wait), 16777221, 0, 0);
    if w == wsub(0, 10) || w == wsub(0, 4) { return 0; }
    if w != 0 { return 1; }
    let k = syscall6(62, pid, 9, 0, 0, 0, 0);
    if k != 0 && k != wsub(0, 3) { return 1; } return 0;
}
fn fw_base_signal_children() -> u64 {
    // O_DIRECTORY | O_CLOEXEC. No /proc status/PPid or process-group inference.
    let fd = sys_open(bufaddr(fw_proc), 589824, 0); if slt(fd, 0) { return 1; }
    let it = 0;
    while it < 4096 fuel 4096 {
        it = it + 1;
        let n = syscall6(217, fd, bufaddr(fw_dirents), 4096, 0, 0, 0);
        if n == 0 { sys_close(fd); return 0; }
        if n == wsub(0, 4) { continue; }
        if slt(n, 0) || n > 4096 { sys_close(fd); return 1; }
        let pos = 0;
        while pos < n fuel 4096 {
            // linux_dirent64: reclen at 16, NUL-terminated name at 19.
            if n - pos < 20 { sys_close(fd); return 1; }
            let p = bufaddr(fw_dirents) + pos;
            let size = load8(p + 16) + load8(p + 17) * 256;
            if size < 20 || size > n - pos { sys_close(fd); return 1; }
            let j = 19; let pid = 0; let numeric = 1;
            while j < size fuel 4096 {
                let c = load8(p + j); if c == 0 { break; }
                if c < '0' || c > '9' { numeric = 0; }
                else if numeric != 0 {
                    pid = pid * 10 + c - '0'; if pid > 2147483647 { numeric = 0; }
                }
                j = j + 1;
            }
            if j == size { sys_close(fd); return 1; }
            if numeric != 0 && j > 19 && pid > 1 {
                if fw_base_signal_child(pid) != 0 { sys_close(fd); return 1; }
            }
            pos = pos + size;
        }
    }
    sys_close(fd); return 1;
}
fn fw_base_drain() -> u64 {
    // Base runs before any proof job/parser. Its original group has already
    // received its LAST signal, and the leader is reaped/slot cleared. Nested
    // groups orphan into this subreaper; kill only proven direct children.
    let it = 0;
    while it < 200 fuel 200 {
        let w = syscall6(247, 0, 0, bufaddr(fw_wait), 16777221, 0, 0);
        if w == wsub(0, 10) { return 0; }
        if w != 0 && w != wsub(0, 4) { return 1; }
        if fw_base_signal_children() != 0 { return 1; }
        let reaps = 0;
        while reaps < 4096 fuel 4096 {
            let r = syscall6(61, U64_ALL, bufaddr(fw_wait), 1, 0, 0, 0);
            if r == wsub(0, 10) { return 0; }
            if r == 0 { break; }
            if slt(r, 0) && r != wsub(0, 4) { return 1; }
            reaps = reaps + 1;
        }
        fw_pause(10); it = it + 1;
    }
    return 1;
}
fn fw_park(s: u64, c: FwLive) -> u64 { fw_pid[s] = c; return 0; }
fn fw_unpark(s: u64) -> FwLive { let c = fw_pid[s]; fw_pid[s] = 0; return c; }
// Ends slot s's child c (fw_unpark took it out): kill its group, reap the
// leader (sys_wait's wait4, retried on EINTR), drain the group.
fn fw_finish(s: u64, c: FwLive) -> u64 {
    syscall6(62, wsub(0, c), 9, 0, 0, 0, 0);
    let st = bufaddr(sys_stb); store64(st, 0); let it = 0;
    while it < 1048576 && syscall6(SYS_WAIT4, c, st, 0, 0, 0, 0) == wsub(0, 4) fuel 1048576 { it = it + 1; }
    let w = load64(st) & 65535; let status = 128 + (w & 127);
    if (w & 127) == 0 { status = (w >> 8) & 255; }
    let drained = fw_drain(c);
    if fw_base_active != 0 { if fw_base_drain() != 0 { drained = 1; } }
    sys_close(fw_rd[s]);
    if drained != 0 { fw_cleanup_bad = 1; return 1; } return status;
}
fn fw_abort(code: u64) -> u64 {
    // Signal every group before waiting for any one group to drain.
    let s = 0;
    while s < FW_JOBS fuel FW_JOBS {
        if fw_pid[s] != 0 { syscall6(62, wsub(0, fw_pid[s]), 9, 0, 0, 0, 0); }
        s = s + 1;
    }
    if fw_parser_pid != 0 { syscall6(62, fw_parser_pid, 9, 0, 0, 0, 0); sys_wait(fw_parser_pid); fw_parser_pid = 0; }
    s = 0;
    while s < FW_JOBS fuel FW_JOBS {
        let c = fw_unpark(s);
        if c != 0 { fw_finish(s, c); }
        s = s + 1;
    }
    return wf_die(code);
}
fn fw_cancel() -> u64 {
    let r = syscall6(0, fw_sigfd, bufaddr(fw_sigbuf), 128, 0, 0, 0);
    if r == 128 { fw_abort(128 + (load64(bufaddr(fw_sigbuf)) & 4294967295)); }
    if slt(r, 0) && r != wsub(0, 11) && r != wsub(0, 4) { fw_abort(4); }
    return 0;
}
fn fw_process_init() -> u64 {
    // PR_SET_CHILD_SUBREAPER: adopt same-group descendants.
    if syscall6(157, 36, 1, 0, 0, 0, 0) != 0 { wf_die(4); }
    if syscall6(13, 17, bufaddr(fw_zero), 0, 8, 0, 0) != 0 { wf_die(4); }
    store64(bufaddr(fw_mask), 20483); // HUP INT PIPE TERM, serviced by parent.
    if syscall6(14, 0, bufaddr(fw_mask), 0, 8, 0, 0) != 0 { wf_die(4); }
    fw_sigfd = syscall6(289, U64_ALL, bufaddr(fw_mask), 8, 526336, 0, 0);
    if slt(fw_sigfd, 0) { wf_die(4); } return 0;
}
// Preserve PATH selection as well as the inherited exec environment. Only
// argv execution: empty/relative PATH components retain their normal meaning.
// No shell-text evaluation and no subprocess for command lookup.
fn fw_exec(exe: u64, av: u64, env: u64) -> u64 {
    let len = wf_strlen(exe); let i = 0;
    while i < len fuel WF_CAP {
        if load8(exe + i) == '/' { return syscall6(59, exe, av, env, 0, 0, 0); }
        i = i + 1;
    }
    let n = wf_strlen(fw_path); let start = 0; let steps = 0;
    while start <= n && steps < WF_CAP fuel WF_CAP {
        let end = start;
        while end < n && load8(fw_path + end) != ':' fuel WF_CAP { end = end + 1; }
        wf_n = 0;
        if end > start { wf_bytes(fw_path + start, end - start); wf_c('/'); }
        wf_text(exe); if wf_n >= WF_CAP { return U64_ALL; } store8(wf_buf + wf_n, 0);
        syscall6(59, wf_buf, av, env, 0, 0, 0);
        if end == n { return U64_ALL; } start = end + 1; steps = steps + 1;
    }
    return U64_ALL;
}
// fork(2) for fw_spawn: 0 in the child. In the parent the child gets its own
// process group (parent-side setpgid closes the fork/exec race; the child
// sets it too). A fork error closes the three descriptors and aborts.
fn fw_fork(fd: u64, rd: u64, wr: u64) -> FwLive {
    let pid = syscall6(57, 0, 0, 0, 0, 0, 0);
    if slt(pid, 0) { sys_close(fd); sys_close(rd); sys_close(wr); fw_abort(4); }
    if pid != 0 { syscall6(109, pid, pid, 0, 0, 0, 0); }
    return pid;
}
fn fw_spawn(s: u64, p: u64, n: u64, env: u64, timeout: u64) -> u64 {
    let fd = syscall6(319, bufaddr(fw_memname), 1, 0, 0, 0, 0);
    if slt(fd, 0) { fw_abort(4); }
    if sys_write_all(fd, p, n) != 0 || syscall6(8, fd, 0, 0, 0, 0, 0) != 0 { sys_close(fd); fw_abort(4); }
    // CLOEXEC prevents a later child from retaining another job's pipe.
    if syscall6(293, bufaddr(fw_pipe), 524288, 0, 0, 0, 0) != 0 { sys_close(fd); fw_abort(4); }
    let rd = load64(bufaddr(fw_pipe)) & 4294967295; let wr = load64(bufaddr(fw_pipe)) >> 32;
    let c = fw_fork(fd, rd, wr);
    if c == 0 {
        if syscall6(109, 0, 0, 0, 0, 0, 0) != 0 { rt_fatal(127); }
        if slt(syscall6(33, fd, 0, 0, 0, 0, 0), 0) || slt(syscall6(33, wr, 1, 0, 0, 0, 0), 0) { rt_fatal(127); }
        sys_close(fd); sys_close(rd); sys_close(wr);
        syscall6(14, 2, bufaddr(fw_zero), 0, 8, 0, 0);
        fw_exec(fw_av[0], fw_av, env); rt_fatal(127);
    }
    sys_close(fd); sys_close(wr); fw_park(s, c); fw_rd[s] = rd;
    if slt(syscall6(72, rd, 4, 2048, 0, 0, 0), 0) { fw_abort(4); }
    if fw_capture[s] == 0 { fw_abort(4); }
    fw_captured[s] = 0; fw_done[s] = 0; fw_eof[s] = 0; fw_bad[s] = 0;
    fw_end[s] = fw_now() + timeout; return 0;
}
fn fw_step(s: u64) -> u64 {
    fw_cancel();
    if fw_captured[s] >= WF_CAP { fw_bad[s] = 1; return 1; }
    let r = syscall6(0, fw_rd[s], fw_capture[s] + fw_captured[s], WF_CAP - fw_captured[s], 0, 0, 0);
    if r == 0 { fw_eof[s] = 1; }
    else if slt(r, 0) == 0 { fw_captured[s] = fw_captured[s] + r; }
    else if r != wsub(0, 11) && r != wsub(0, 4) { fw_bad[s] = 1; }
    if fw_done[s] == 0 {
        ex_zero_s(bufaddr(fw_wait) + 16, 8);
        let w = syscall6(247, 1, fw_pid[s], bufaddr(fw_wait), 16777221, 0, 0);
        if w == 0 && (load64(bufaddr(fw_wait) + 16) & 4294967295) == fw_pid[s] { fw_done[s] = 1; }
        else if slt(w, 0) && w != wsub(0, 4) { fw_bad[s] = 1; }
    }
    if fw_done[s] == 1 && fw_eof[s] == 1 { return 1; }
    if fw_now() >= fw_end[s] { fw_bad[s] = 1; }
    return fw_bad[s];
}
fn fw_cmd(path: u64) -> u64 {
    let i = 0; while i < 24 fuel 24 { fw_av[i] = 0; i = i + 1; }
    fw_av[0] = path; return 0;
}
// Parse errors are retryable. Validate in a bounded, tool-free child before
// parsing in the parent; never leave a parser failure holding curl children.
fn fw_validate(s: u64, b: u64) -> u64 {
    let pid = syscall6(57, 0, 0, 0, 0, 0, 0); if slt(pid, 0) { fw_abort(4); }
    if pid == 0 { fw_schema(fw_capture[s], fw_captured[s], b, 0); rt_fatal(0); }
    fw_parser_pid = pid; let deadline = fw_now() + 10000; let i = 0;
    while i < 1000000 fuel 1000000 {
        fw_cancel(); ex_zero_s(bufaddr(fw_wait) + 16, 8);
        let w = syscall6(247, 1, pid, bufaddr(fw_wait), 16777221, 0, 0);
        if w == 0 && (load64(bufaddr(fw_wait) + 16) & 4294967295) == pid { let status = sys_wait(pid); fw_parser_pid = 0; return status; }
        if slt(w, 0) && w != wsub(0, 4) { break; }
        if fw_now() >= deadline { break; } fw_pause(10); i = i + 1;
    }
    syscall6(62, pid, 9, 0, 0, 0, 0); sys_wait(pid); fw_parser_pid = 0; return 1;
}
fn fw_schedule() -> u64 {
    let remaining = fw_bn; let it = 0;
    while remaining > 0 && it < 100000000 fuel 100000000 {
        it = it + 1; fw_cancel(); let s = 0;
        while s < fw_jobs fuel FW_JOBS {
            if fw_pid[s] == 0 {
                let b = 0;
                while b < fw_bn fuel FW_BATCHES {
                    if fw_complete[b] == 0 && fw_ready[b] <= fw_now() { break; } b = b + 1;
                }
                if b < fw_bn {
                    // Mark reserved before another free slot scans the queue.
                    fw_complete[b] = 2; fw_which[s] = b; fw_tries[b] = fw_tries[b] + 1;
                    fw_capture[s] = fw_result[b]; fw_curl_cmd(); fw_spawn(s, fw_request[b], fw_length[b], fw_envp, fw_child_ms);
                }
            }
            if fw_pid[s] != 0 && fw_step(s) != 0 {
                let b = fw_which[s]; let c = fw_unpark(s); if c == 0 { fw_abort(4); }
                let status = fw_finish(s, c); if fw_cleanup_bad != 0 { fw_abort(4); } let valid = 0;
                if status == 0 && fw_bad[s] == 0 { if fw_validate(s, b) == 0 { valid = 1; } }
                if valid {
                    // All capture mappings were allocated before spawning.
                    // Bound total retained pages, not just each response.
                    if fw_captured[s] > 134217728 - fw_retained { fw_abort(3); }
                    fw_retained = fw_retained + fw_captured[s];
                    fw_size[b] = fw_captured[s];
                    fw_complete[b] = 1; remaining = remaining - 1;
                } else {
                    if fw_tries[b] >= fw_attempts { fw_abort(1); }
                    // Transport/group cleanup and any parser reap are complete.
                    // Discard only this failed capture before making it retryable.
                    if syscall6(28, fw_result[b], JS_CAP, 4, 0, 0, 0) != 0 { fw_abort(4); }
                    fw_complete[b] = 0; fw_ready[b] = fw_now() + fw_retry_ms;
                }
            }
            s = s + 1;
        }
        fw_pause(1);
    }
    if remaining != 0 { fw_abort(4); } return 0;
}
