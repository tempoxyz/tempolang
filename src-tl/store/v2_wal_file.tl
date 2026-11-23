// v2_wal_file.tl: store/v2_wal.tl's device on a real file (prefix v2wd_),
// wal.v2 beside state.v2. The raw syscalls sit in the @trusted functions
// below (rows in ARCHITECTURE.md's trusted table). The state file's flock
// (store/v2_file.tl) keeps a second process out of the datadir, and so out
// of its WAL. The ring is the whole file, grown once with fallocate.

const V2WD_EINTR = 18446744073709551612;   // -4

var v2wd_fd: u64;
var v2wd_isopen: u64;
var v2wd_bytes: u64;
var v2wd_st: [u8; 256];
var v2wd_ts: [u8; 16];
var v2wd_path: [u8; 4096];

@trusted("raw syscalls: open(O_RDWR | O_CLOEXEC, with O_CREAT when create is 1) of v2wd_path, which v2wd_open NUL-terminates within its 4096 bytes; fstat into its own 256-byte v2wd_st (st_size at +48); close on failure") fn v2wd_open_fd(create: u64) -> u64 {
    let fl = 524290;
    if create == 1 {
        fl = 524354;
    }
    let fd = syscall6(2, bufaddr(v2wd_path), fl, 420, 0, 0, 0);
    if slt(fd, 0) == 1 {
        return 7;
    }
    if syscall6(5, fd, bufaddr(v2wd_st), 0, 0, 0, 0) != 0 {
        syscall6(3, fd, 0, 0, 0, 0, 0);
        return 7;
    }
    v2wd_fd = fd;
    v2wd_isopen = 1;
    v2wd_bytes = load64(bufaddr(v2wd_st) + 48) / 4096 * 4096;
    return 0;
}

// The WAL file at path (NUL-terminated within 4096 bytes): 0, or 7.
@span(path, 4096) fn v2wd_open(path: u64, create: u64) -> u64 {
    if v2wd_isopen == 1 {
        return 6;
    }
    let i = 0;
    while i < 4095 fuel 4095 {
        let c = load8(path + i);
        v2wd_path[i] = c;
        if c == 0 {
            return v2wd_open_fd(create & 1);
        }
        i = i + 1;
    }
    return 7;
}

@total fn v2wd_size() -> u64 {
    return v2wd_bytes;
}

@trusted("raw syscalls: fallocate(fd, 0, 0, size), or ftruncate(fd, size) when the filesystem refuses fallocate, on the open WAL file") fn v2wd_grow_fd(size: u64) -> u64 {
    if syscall6(285, v2wd_fd, 0, 0, size, 0, 0) != 0 {
        if syscall6(77, v2wd_fd, size, 0, 0, 0, 0) != 0 {
            return 1;
        }
    }
    return 0;
}

fn v2wd_grow(size: u64) -> u64 {
    if v2wd_isopen == 0 {
        return 1;
    }
    if size <= v2wd_bytes {
        return 0;
    }
    if v2wd_grow_fd(size) != 0 {
        return 1;
    }
    v2wd_bytes = size;
    return 0;
}

@trusted("raw syscall: pread64 of at most n bytes at off of the WAL file into the n-byte span dst") @span(dst, n) fn v2wd_pread1(dst: u64, n: u64, off: u64) -> u64 {
    return syscall6(17, v2wd_fd, dst, n, off, 0, 0);
}

@trusted("raw syscall: pwrite64 of at most n bytes of the n-byte span src at off of the WAL file") @span(src, n) fn v2wd_pwrite1(src: u64, n: u64, off: u64) -> u64 {
    return syscall6(18, v2wd_fd, src, n, off, 0, 0);
}

@span(dst, n) fn v2wd_read(off: u64, dst: u64, n: u64) -> u64 {
    let k = 0;
    let t = 0;
    while k < n && t < 1048576 fuel 1048576 {
        t = t + 1;
        let room = n - k;
        let r = v2wd_pread1(mpt_sl(dst, n, k, room), room, wadd(off, k));
        if r == V2WD_EINTR {
            r = 0;
        } else if r == 0 || slt(r, 0) == 1 || r > room {
            return 1;
        }
        k = k + r;
    }
    if k != n {
        return 1;
    }
    return 0;
}

@span(src, n) fn v2wd_write(off: u64, src: u64, n: u64) -> u64 {
    let k = 0;
    let t = 0;
    while k < n && t < 1048576 fuel 1048576 {
        t = t + 1;
        let room = n - k;
        let r = v2wd_pwrite1(mpt_sl(src, n, k, room), room, wadd(off, k));
        if r == V2WD_EINTR {
            r = 0;
        } else if r == 0 || slt(r, 0) == 1 || r > room {
            return 1;
        }
        k = k + r;
    }
    if k != n {
        return 1;
    }
    return 0;
}

@trusted("raw syscall: fdatasync of the open WAL file") fn v2wd_sync() -> u64 {
    if syscall6(75, v2wd_fd, 0, 0, 0, 0, 0) != 0 {
        return 1;
    }
    return 0;
}

@trusted("raw syscall: close of the open WAL file") fn v2wd_close() -> u64 {
    if v2wd_isopen == 1 {
        syscall6(3, v2wd_fd, 0, 0, 0, 0, 0);
        v2wd_isopen = 0;
        v2wd_bytes = 0;
    }
    return 0;
}

@trusted("raw syscalls: clock_gettime(CLOCK_REALTIME) into its own 16-byte v2wd_ts and getpid, mixed into a WAL id") fn v2wd_nonce() -> u64 {
    syscall6(228, 0, bufaddr(v2wd_ts), 0, 0, 0, 0);
    let x = wadd(wmul(load64(bufaddr(v2wd_ts)), 1000000000), load64(bufaddr(v2wd_ts) + 8));
    x = x ^ (syscall6(39, 0, 0, 0, 0, 0, 0) << 40);
    x = wmul(x ^ (x >> 31), 0xBF58476D1CE4E5B9);
    return (x ^ (x >> 29)) | 1;
}

// A file grows: nothing to reserve.
@total fn v2wd_reserve(n: u64) -> u64 {
    return 0;
}
