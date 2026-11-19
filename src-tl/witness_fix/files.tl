var wf_s0_files: [u8; 14] = ".witness-fix.";

// Stage all outputs only after the entire fetch/state computation succeeds.
// Reject symlinks, non-regular inputs and duplicate (dev,inode) aliases.
// Each rename is atomic, not a multi-file transaction: a rename failure can
// leave an already-renamed prefix updated. No rollback overwrites others.
var wf_orig: [u64; WF_FILES];
var wf_olen: [u64; WF_FILES];
var wf_dev: [u64; WF_FILES];
var wf_ino: [u64; WF_FILES];
var wf_mode: [u64; WF_FILES];
var wf_stage: [u64; WF_FILES];
var wf_stat: [u8; 144];
fn wf_same(a: u64, b: u64, n: u64) -> u64 {
    if n > WF_CAP { wf_die(3); }
    return wfb_equal(a, b, n);
}
fn wf_read(path: u64, dst: u64) -> u64 {
    let fd = sys_open(path, 131072, 0); // O_NOFOLLOW
    if slt(fd, 0) { wf_die(2); }
    if syscall6(5, fd, bufaddr(wf_stat), 0, 0, 0, 0) != 0 { sys_close(fd); wf_die(2); }
    if (load64(bufaddr(wf_stat) + 24) & 61440) != 32768 { sys_close(fd); wf_die(2); }
    let n = 0; let it = 0;
    while it < WF_CAP fuel WF_CAP {
        it = it + 1;
        if n >= WF_CAP { sys_close(fd); wf_die(3); }
        let r = syscall6(0, fd, dst + n, WF_CAP - n, 0, 0, 0);
        if r == 0 { sys_close(fd); return n; }
        if slt(r, 0) { if r != wsub(0, 4) { sys_close(fd); wf_die(2); } }
        else { n = n + r; }
    }
    sys_close(fd); return wf_die(3);
}
fn wf_load(path: u64) -> u64 {
    if wf_fn >= WF_FILES { wf_die(3); }
    let p = rt_mmap(WF_CAP); let n = wf_read(path, p);
    let d = load64(bufaddr(wf_stat)); let inode = load64(bufaddr(wf_stat) + 8);
    let i = 0;
    while i < wf_fn fuel WF_FILES {
        if wf_dev[i] == d && wf_ino[i] == inode { wf_die(2); }
        i = i + 1;
    }
    wf_paths[wf_fn] = path; wf_orig[wf_fn] = p; wf_olen[wf_fn] = n;
    wf_files[wf_fn] = rt_mmap(WF_CAP); wf_copy(wf_files[wf_fn], p, n); wf_lens[wf_fn] = n;
    wf_dev[wf_fn] = d; wf_ino[wf_fn] = inode; wf_mode[wf_fn] = load64(bufaddr(wf_stat) + 24) & 4095;
    wf_fn = wf_fn + 1; return 0;
}
fn wf_cleanup() -> u64 {
    let i = 0;
    while i < wf_fn fuel WF_FILES { if wf_stage[i] != 0 { syscall6(87, wf_stage[i], 0, 0, 0, 0, 0); } i = i + 1; }
    return 0;
}
fn wf_commit() -> u64 {
    let i = 0; let check = rt_mmap(WF_CAP);
    while i < wf_fn fuel WF_FILES {
        let n = wf_read(wf_paths[i], check);
        if n != wf_olen[i] || load64(bufaddr(wf_stat)) != wf_dev[i] || load64(bufaddr(wf_stat) + 8) != wf_ino[i] || !wf_same(check, wf_orig[i], n) { wf_die(1); }
        i = i + 1;
    }
    i = 0;
    while i < wf_fn fuel WF_FILES {
        if wf_lens[i] != wf_olen[i] || !wf_same(wf_files[i], wf_orig[i], wf_lens[i]) {
            wf_n = 0; wf_text(wf_paths[i]); wf_text(bufaddr(wf_s0_files)); wf_num(syscall6(39, 0, 0, 0, 0, 0, 0), 10); wf_c('.'); wf_num(i, 10);
            let path = wf_save();
            let fd = sys_open(path, 131265, 384); // O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW, 0600
            if slt(fd, 0) { wf_cleanup(); wf_die(1); }
            wf_stage[i] = path;
            let failed = sys_write_all(fd, wf_files[i], wf_lens[i]);
            if syscall6(91, fd, wf_mode[i], 0, 0, 0, 0) != 0 { failed = 1; }
            if syscall6(74, fd, 0, 0, 0, 0, 0) != 0 { failed = 1; }
            if sys_close(fd) != 0 { failed = 1; }
            if failed { wf_cleanup(); wf_die(1); }
        }
        i = i + 1;
    }
    i = 0;
    while i < wf_fn fuel WF_FILES {
        if wf_stage[i] != 0 {
            if syscall6(82, wf_stage[i], wf_paths[i], 0, 0, 0, 0) != 0 { wf_cleanup(); wf_die(1); }
            wf_stage[i] = 0;
        }
        i = i + 1;
    }
    return 0;
}

@legacy;
