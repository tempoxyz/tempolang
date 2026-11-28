@legacy;
// STATIC Linux x86-64 adapter. No proof claim. rt.tl + sys.tl are read-only
// dependencies. Commands are argv arrays, never evaluated command strings.
var fl_pool: u64;
var fl_used: u64;
var fl_floor: u64;
var fl_data: u64;
var fl_n: u64;
var fl_env: [u64; 8193];
var fl_ec: u64;
var fl_av: [u64; 128];
var fl_ac: u64;
var fl_tmp: u64;
var fl_owned: u64;
var fl_pid: u64;
var fl_group: u64;
var fl_cancel: u64;
var fl_sigfd: u64;
var fl_mask: [u8; 8];
var fl_info: [u8; 128];
var fl_st: [u8; 256];
var fl_ts: [u8; 16];
var fl_action: [u8; 32];
var fl_random: [u8; 8];
var fl_envfile: [u8; 20] = "/proc/self/environ";
var fl_empty: [u8; 1];
var fl_slash: [u8; 2] = "/";
var fl_eqsign: [u8; 2] = "=";
var fl_pathkey: [u8; 8] = "PATH";
var fl_pathdefault: [u8; 32] = "/usr/local/bin:/usr/bin:/bin";
var fl_clean: [u64; 16];
var fl_nc: u64;

@total fn fl_bad(v: u64) -> u64 { return slt(v, 0); }
fn fl_len(p: u64) -> u64 {
    if p == 0 { return 0; }
    let n = 0;
    while n < FL_STR fuel FL_STR { if load8(p + n) == 0 { return n; } n = n + 1; }
    return fl_die(70);
}
fn fl_alloc(n: u64) -> u64 {
    if n > FL_MEM || fl_used > FL_MEM - n { return fl_die(70); }
    let p = flb_alloc_at(fl_pool, FL_MEM, fl_used, n); fl_used = fl_used + n; return p;
}
fn fl_copy(p: u64, n: u64) -> u64 {
    if n >= FL_STR { return fl_die(70); }
    let q = fl_alloc(n + 1);
    flb_copy(q, n + 1, p, n); return q;
}
fn fl_cat(a: u64, b: u64) -> u64 {
    let n = fl_len(a); let m = fl_len(b);
    if n + m >= FL_STR { return fl_die(70); }
    let p = fl_alloc(n + m + 1);
    if flb_cat(p, n + m + 1, a, n, b, m) != 0 { return fl_die(70); }
    return p;
}
fn fl_eq(a: u64, b: u64) -> u64 {
    let n = fl_len(a); if n != fl_len(b) { return 0; }
    return flb_eq(a, b, n);
}
fn fl_num(p: u64) -> u64 {
    let v = flb_num(p, fl_len(p));
    if v == U64_ALL { return fl_die(64); }
    return v;
}
fn fl_fmt(v: u64, base: u64) -> u64 {
    let q = fl_alloc(32);
    if flb_fmt(q, 32, v, base) != 0 { return fl_die(70); }
    return q;
}
fn fl_get(key: u64) -> u64 {
    let n = fl_len(key); let i = 0;
    while i < fl_ec fuel 8192 {
        let p = fl_env[i];
        if flb_env_match(p, fl_len(p), key, n) != 0 { return p + n + 1; }
        i = i + 1;
    }
    return 0;
}
fn fl_default(key: u64, value: u64) -> u64 {
    let p = fl_get(key); if fl_len(p) == 0 { return value; } return p;
}
fn fl_export(key: u64, value: u64) -> u64 {
    let n = fl_len(key); let i = 0;
    let entry = fl_cat(fl_cat(key, bufaddr(fl_eqsign)), value);
    while i < fl_ec fuel 8192 {
        let p = fl_env[i];
        if flb_env_match(p, fl_len(p), key, n) != 0 { fl_env[i] = entry; return 0; }
        i = i + 1;
    }
    if fl_ec == 8192 { return fl_die(70); }
    fl_env[fl_ec] = entry; fl_ec = fl_ec + 1; fl_env[fl_ec] = 0; return 0;
}
// Parse a complete /proc/self/environ buffer into the fixed owned table.
// Status preserves fl_init's capacity70 / unterminated-record71 policy.
@total @span(p, n) fn fl_env_parse(p: u64, n: u64) -> u64 {
    if n > FL_STR { return 71; }
    fl_ec = 0;
    let i = 0; let rows = 0;
    while i < n && rows < 8192 fuel 8192 {
        rows = rows + 1;
        if fl_ec >= 8192 { return 70; }
        fl_env[fl_ec] = p + i; fl_ec = fl_ec + 1;
        while i < n fuel FL_STR {
            let c = load8(p + i); i = i + 1;
            if c == 0 { break; }
        }
        if i == 0 { return 71; }
        let last = i - 1;
        if last >= n { return 71; }
        if load8(p + last) != 0 { return 71; }
    }
    if i < n || fl_ec > 8192 { return 70; }
    fl_env[fl_ec] = 0;
    return 0;
}
// Non-truncating bounded read into caller-owned buffer; NUL terminates.
@total @span(dst, cap) fn fl_read(path: u64, dst: u64, cap: u64) -> u64 {
    if cap == 0 || cap > FL_FILE { return U64_ALL; }
    let fd = sys_open(path, 524288, 0); if fl_bad(fd) { return U64_ALL; }
    let room = cap - 1;
    let buf = flb_prefix(dst, cap, room);
    let n = 0; let i = 0; let result = U64_ALL;
    while i < FL_FILE fuel FL_FILE {
        i = i + 1;
        if n > room { break; }
        let r = syscall6(0, fd, buf + n, room - n, 0, 0, 0);
        if r == wsub(0, 4) { continue; }
        if r == 0 { result = n; break; }
        if fl_bad(r) || r > room - n { break; }
        n = n + r; if n == room { break; }
    }
    sys_close(fd);
    if n >= cap { return U64_ALL; }
    store8(dst + n, 0); return result;
}
fn fl_load(path: u64) -> u64 {
    fl_n = fl_read(path, fl_data, FL_FILE);
    if fl_n == U64_ALL { return fl_die(74); } return fl_n;
}
fn fl_fd(fd: u64) -> u64 {
    if fl_bad(fd) || fd > 2 { return fd; }
    let copy = syscall6(72, fd, 1030, 3, 0, 0, 0);
    sys_close(fd); return copy;
}
@total @span(p, n) fn fl_write(fd: u64, p: u64, n: u64) -> u64 {
    if n > FL_FILE { return 1; }
    let i = 0; let tries = 0;
    while i < n && tries < FL_FILE fuel FL_FILE {
        tries = tries + 1; let r = syscall6(1, fd, p + i, n - i, 0, 0, 0);
        if r == wsub(0, 4) { continue; }
        if r == wsub(0, 11) { syscall6(7, bufaddr(fl_st), 0, 10, 0, 0, 0); continue; }
        if r == 0 || fl_bad(r) || r > n - i { return 1; }
        i = i + r;
    }
    return i != n;
}
fn fl_text(fd: u64, p: u64) -> u64 { return fl_write(fd, p, fl_len(p)); }
fn fl_save(path: u64, p: u64, n: u64) -> u64 {
    let fd = sys_open(path, 524865, 384); if fl_bad(fd) { return fl_die(74); }
    let r = fl_write(fd, p, n); sys_close(fd); if r != 0 { return fl_die(74); } return 0;
}
@total fn fl_now() -> u64 {
    if syscall6(228, 1, bufaddr(fl_ts), 0, 0, 0, 0) != 0 { return U64_ALL; }
    let s = load64(bufaddr(fl_ts)); let ns = load64(bufaddr(fl_ts) + 8);
    if s > 18446744073709550 || ns >= 1000000000 { return U64_ALL; }
    return s * 1000 + ns / 1000000;
}
@total fn fl_signal() -> u64 {
    let r = syscall6(0, fl_sigfd, bufaddr(fl_info), 128, 0, 0, 0);
    if r == 128 { fl_cancel = load64(bufaddr(fl_info)) & 4294967295; }
    return fl_cancel;
}
fn fl_pause(ms: u64) -> u64 {
    let start = fl_now(); if start == U64_ALL { return fl_die(71); }
    while 1 fuel 1073741824 {
        if fl_signal() != 0 { return fl_die(128 + fl_cancel); }
        let now = fl_now(); if now == U64_ALL || now < start { return fl_die(71); }
        if now - start >= ms { return 0; }
        let left = ms - (now - start); if left > 10 { left = 10; }
        syscall6(7, 0, 0, left, 0, 0, 0);
    }
    return fl_die(71);
}
fn fl_args(exe: u64) -> u64 { fl_ac = 0; return fl_arg(exe); }
fn fl_arg(p: u64) -> u64 {
    if fl_ac >= 127 { return fl_die(70); }
    fl_av[fl_ac] = p; fl_ac = fl_ac + 1; fl_av[fl_ac] = 0; return 0;
}
fn fl_resolve(exe: u64) -> u64 {
    let n = fl_len(exe); let j = 0;
    while j < n fuel FL_STR { if load8(exe + j) == '/' { return exe; } j = j + 1; }
    let path = fl_default(bufaddr(fl_pathkey), bufaddr(fl_pathdefault)); let i = 0; n = fl_len(path);
    while i <= n fuel FL_STR {
        let a = i;
        while i < n fuel FL_STR { if load8(path + i) == ':' { break; } i = i + 1; }
        let p = exe;
        if i > a { p = fl_cat(fl_cat(fl_copy(path + a, i - a), bufaddr(fl_slash)), exe); }
        if syscall6(21, p, 1, 0, 0, 0, 0) == 0 { return p; }
        i = i + 1;
    }
    return 0;
}
// WNOWAIT reserves the child PID while killing its process group. Never
// signal after ECHILD. No other waiters exist in this single-child adapter.
fn fl_observe() -> u64 {
    if fl_pid <= 1 { return 2; }
    store64(bufaddr(fl_info) + 16, 0);
    let r = syscall6(247, 1, fl_pid, bufaddr(fl_info), 16777221, 0, 0);
    if r == wsub(0, 4) { return 0; }
    if r != 0 { if r == wsub(0, 10) { fl_pid = 0; fl_group = 0; } return 2; }
    if (load64(bufaddr(fl_info) + 16) & 4294967295) == fl_pid { return 1; }
    return 0;
}
fn fl_kill(sig: u64) -> u64 {
    if fl_pid <= 1 { return 1; }
    let target = fl_pid; if fl_group != 0 { target = wsub(0, fl_pid); }
    return syscall6(62, target, sig, 0, 0, 0, 0);
}
fn fl_stop() -> u64 {
    if fl_pid == 0 { return 0; }
    if fl_observe() == 2 { return 1; }
    fl_kill(15); let i = 0;
    while i < 100 fuel 100 {
        let r = fl_observe(); if r == 2 { return 1; } if r == 1 { break; }
        syscall6(7, 0, 0, 10, 0, 0, 0); i = i + 1;
    }
    fl_kill(9); i = 0;
    while i < 1048576 fuel 1048576 {
        let r = syscall6(61, fl_pid, bufaddr(fl_st), 1, 0, 0, 0);
        if r == fl_pid { fl_pid = 0; fl_group = 0; return 0; }
        if r == wsub(0, 10) { fl_pid = 0; fl_group = 0; return 1; }
        if r != 0 && r != wsub(0, 4) { return 1; }
        // Bounded reap, never block indefinitely on a failed helper.
        if i >= 1000 { return 1; }
        syscall6(7, 0, 0, 1, 0, 0, 0); i = i + 1;
    }
    return 1;
}
// Ordinary function args accept global aggregate addresses; syscall6's
// intrinsic args require scalar values, so bridge argv/envp here.
fn fl_execve(exe: u64, av: u64, env: u64) -> u64 {
    return syscall6(59, exe, av, env, 0, 0, 0);
}
// File redirections avoid pipe deadlock; only fresh CLOEXEC fds >=3 are
// duped. The explicit timeout is a safety bound, not a proof of helper work.
fn fl_run(input: u64, output: u64, errors: u64, ms: u64) -> u64 {
    if fl_pid != 0 { return fl_die(71); }
    // A helper missing from PATH (jq on a fresh box) would otherwise end the
    // run with exit 1 and no output at all: say which one.
    let exe = fl_resolve(fl_av[0]);
    if exe == 0 { fl_text(2, bufaddr(fls_noexe_pre)); fl_text(2, fl_av[0]); fl_text(2, bufaddr(fls_noexe_end)); return 127; }
    let infd = U64_ALL; let outfd = U64_ALL; let errfd = U64_ALL;
    if input != 0 { infd = fl_fd(sys_open(input, 524288, 0)); }
    if output != 0 { outfd = fl_fd(sys_open(output, 524865, 384)); }
    if errors != 0 { errfd = fl_fd(sys_open(errors, 524865, 384)); }
    if (input != 0 && fl_bad(infd)) || (output != 0 && fl_bad(outfd)) || (errors != 0 && fl_bad(errfd)) { return fl_die(74); }
    let start = fl_now(); if start == U64_ALL { return fl_die(71); }
    let pid = syscall6(57, 0, 0, 0, 0, 0, 0);
    if pid == 0 {
        if syscall6(109, 0, 0, 0, 0, 0, 0) != 0 { exit(126); }
        if input != 0 && syscall6(33, infd, 0, 0, 0, 0, 0) != 0 { exit(126); }
        if output != 0 && syscall6(33, outfd, 1, 0, 0, 0, 0) != 1 { exit(126); }
        if errors != 0 && syscall6(33, errfd, 2, 0, 0, 0, 0) != 2 { exit(126); }
        syscall6(14, 1, bufaddr(fl_mask), 0, 8, 0, 0);
        fl_execve(exe, fl_av, fl_env); exit(127);
    }
    if input != 0 { sys_close(infd); } if output != 0 { sys_close(outfd); } if errors != 0 { sys_close(errfd); }
    if fl_bad(pid) { return 125; }
    fl_pid = pid; fl_group = 0;
    if syscall6(109, pid, pid, 0, 0, 0, 0) == 0 || syscall6(121, pid, 0, 0, 0, 0, 0) == pid { fl_group = 1; }
    else { fl_stop(); return 125; }
    let result = 125;
    while 1 fuel 1073741824 {
        let r = fl_observe(); if r == 2 { break; }
        if r == 1 {
            // waitid si_status (x86-64 offset 24) survives cleanup scratch.
            let status = load64(bufaddr(fl_info) + 24) & 4294967295;
            let code = load64(bufaddr(fl_info) + 8) & 4294967295;
            result = status; if code != 1 { result = 128 + status; } break;
        }
        if fl_signal() != 0 { result = 128 + fl_cancel; break; }
        let now = fl_now(); if now == U64_ALL || now < start { break; }
        if now - start >= ms { result = 124; break; }
        syscall6(7, 0, 0, 10, 0, 0, 0);
    }
    if fl_stop() != 0 { return fl_die(125); }
    if fl_cancel != 0 { return fl_die(128 + fl_cancel); }
    return result;
}
fn fl_cleanup() -> u64 {
    let result = fl_stop();
    if fl_pid != 0 { return 1; }
    let i = 0;
    while i < fl_nc fuel 16 { syscall6(87, fl_clean[i], 0, 0, 0, 0, 0); i = i + 1; }
    if fl_owned != 0 { if syscall6(84, fl_tmp, 0, 0, 0, 0, 0) != 0 { result = 1; } else { fl_owned = 0; } }
    return result;
}
fn fl_die(code: u64) -> u64 { fl_cleanup(); exit(code); return code; }
fn fl_tempfile(name: u64) -> u64 {
    if fl_nc >= 16 { return fl_die(70); }
    let path = fl_cat(fl_cat(fl_tmp, bufaddr(fl_slash)), name);
    fl_clean[fl_nc] = path; fl_nc = fl_nc + 1; return path;
}
