// eng_file.tl: eng.tl's device glue over store/filedisk.tl (a real file).
// Build after store/filedisk.tl and store/eng.tl. eng_dev_open opens (or
// creates) the NUL-terminated path, takes an exclusive flock (LOCK_EX |
// LOCK_NB: a second process gets 6), and attaches the file at its size.
// The raw syscalls and the caller's C string sit in the @trusted functions
// below; filedisk.tl is @legacy, reached through forwarders.

var eng_fst: u64;

@trusted("reads the caller's NUL-terminated path, at most 4095 bytes, into filedisk's 4096-byte sd_path") fn eng_dev_path(path: u64) -> u64 {
    let i = 0;
    while i < 4095 fuel 4096 {
        let c = load8(path + i);
        sd_path[i] = c;
        if c == 0 {
            return 0;
        }
        i = i + 1;
    }
    sd_path[4095] = 0;
    return 0;
}

@trusted("filedisk.tl's sd_attach (@legacy): maps the file at size bytes") fn eng_file_attach(size: u64) -> u64 {
    sd_attach(size);
    return 0;
}

@trusted("filedisk.tl's sd_init (@legacy): truncates the open file to a fresh, zeroed size bytes") fn eng_file_init(size: u64) -> u64 {
    sd_init(size, 0);
    return 0;
}

// 0 opened, 1 opened empty (new), 6 locked by another process, 7 cannot open.
@trusted("raw syscalls: open, flock(LOCK_EX | LOCK_NB), close and fstat into its own 256-byte eng_fst; the file's size from st_size at +48") fn eng_dev_open(path: u64) -> u64 {
    eng_dev_path(path);
    let fd = syscall6(SD_SYS_OPEN, bufaddr(sd_path), SD_O_RDWR_CREAT, 420, 0, 0, 0);
    if sd_neg(fd) == 1 {
        return 7;
    }
    // flock(fd, LOCK_EX | LOCK_NB)
    if syscall6(73, fd, 6, 0, 0, 0, 0) != 0 {
        syscall6(SD_SYS_CLOSE, fd, 0, 0, 0, 0, 0);
        return 6;
    }
    sd_fd = fd;
    sd_open_n = 1;
    if eng_fst == 0 {
        eng_fst = arena_alloc(256);
    }
    if syscall6(5, fd, eng_fst, 0, 0, 0, 0) != 0 {
        eng_dev_close();
        return 7;
    }
    let size = load64(eng_fst + 48) / 4096 * 4096;
    if size == 0 {
        sd_size = 0;
        return 1;
    }
    eng_file_attach(size);
    return 0;
}

fn eng_dev_size() -> u64 {
    return sd_size;
}

// Grow the file to size (sparse).
fn eng_dev_resize(size: u64) -> u64 {
    eng_file_attach(size);
    return 0;
}

// A fresh, zeroed datadir of size bytes at path (truncated if it exists).
fn eng_dev_create(path: u64, size: u64) -> u64 {
    let rc = eng_dev_open(path);
    if rc > 1 {
        return rc;
    }
    eng_file_init(size);
    return 0;
}

@trusted("raw syscall: close of filedisk's open fd") fn eng_dev_close() -> u64 {
    if sd_open_n == 1 {
        syscall6(SD_SYS_CLOSE, sd_fd, 0, 0, 0, 0, 0);
        sd_open_n = 0;
    }
    return 0;
}

@trusted("filedisk.tl's sd_truncate (@legacy): cuts the file to size bytes when it is longer (the import's spool)") fn eng_dev_trim(size: u64) -> u64 {
    if size < sd_size {
        sd_truncate(size);
        sd_size = size;
    }
    return 0;
}
