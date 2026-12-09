// v2_file.tl: store/v2.tl's device on a real file (prefix v2d_). The raw
// syscalls sit in the @trusted functions below (rows in ARCHITECTURE.md's
// trusted table). The datadir file is opened read-write (created when
// missing) with an exclusive flock, so a second process gets 6. A file
// opened empty has its directory fsynced (v2d_dsync) before anything is
// written to it, so its name is durable before a superblock is. It grows
// with fallocate in whole steps (v2d_grow); a filesystem that refuses
// fallocate gets ftruncate (sparse).

@deterministic;

const V2D_EINTR = 18446744073709551612;   // -4
const V2D_PACE_CHUNK = 33554432;          // 32 MiB writeback window during merges

var v2d_fd: u64;
var v2d_pace_on: u64;
var v2d_pace_dirty: u64;
// The datadir file: closed, or open from v2d_open_fd until v2d_close or
// v2d_drop_fd. v2d_open runs v2d_open_fd only while it is closed, but from
// inside its path loop, whose calls store the place, so the open's store
// may see Open too (Open -> Open).
machine V2dFile {
    Closed, Open;
    Closed -> Open;
    Open -> Open;
    Open -> Closed;
}
var v2d_isopen: V2dFile;
var v2d_bytes: u64;
var v2d_st: [u8; 256];
var v2d_ts: [u8; 16];
var v2d_path: [u8; 4096];
var v2d_dir: [u8; 4096];          // v2d_path's directory (v2d_dirof)

// The datadir file's syscalls (store/v2_sim.tl defines the same functions
// over the simulated disk).
world v2_file_os { disk: v2d_open_fd, v2d_dsync, v2d_grow_fd, v2d_pread1, v2d_pwrite1, v2d_sync, v2d_drop_fd, v2d_close; }

// 0 opened with data, 1 opened empty (new), 6 locked, 7 cannot open (or
// missing, without create).
// open(O_RDWR | O_CLOEXEC, with O_CREAT when create is 1: a constant per
// call, as the open contract asks) of v2d_path, which v2d_open
// NUL-terminates within its 4096 bytes; flock(LOCK_EX | LOCK_NB), retried 50
// times 20 ms apart (nanosleep on its own 16-byte v2d_ts) while another
// process holds it; fstat into its own 256-byte v2d_st (st_size at +48);
// close on failure.
@total fn v2d_open_fd(create: u64) -> u64 {
    let fd = 0;
    if create == 1 {
        fd = syscall6(2, bufaddr(v2d_path), 524354, 420, 0, 0, 0);
    } else {
        fd = syscall6(2, bufaddr(v2d_path), 524290, 420, 0, 0, 0);
    }
    if slt(fd, 0) == 1 {
        return 7;
    }
    // a process that just died (an import's workers after a kill) may
    // hold the lock for a moment
    let t = 0;
    let locked = 1;
    while t < 50 && locked == 1 fuel 50 {
        if syscall6(73, fd, 6, 0, 0, 0, 0) == 0 {
            locked = 0;
        } else {
            store64(bufaddr(v2d_ts), 0);
            store64(bufaddr(v2d_ts) + 8, 20000000);
            syscall6(35, bufaddr(v2d_ts), 0, 0, 0, 0, 0);
        }
        t = t + 1;
    }
    if locked == 1 {
        syscall6(3, fd, 0, 0, 0, 0, 0);
        return 6;
    }
    if syscall6(5, fd, bufaddr(v2d_st), 0, 0, 0, 0) != 0 {
        syscall6(3, fd, 0, 0, 0, 0, 0);
        return 7;
    }
    v2d_fd = fd;
    v2d_isopen = V2dFile.Open;
    if v2d_rand == 1 {
        // TL_V2_FADV: posix_fadvise(fd, 0, 0, POSIX_FADV_RANDOM)
        v2d_rand_rc = syscall6(221, fd, 0, 0, 1, 0, 0);
    }
    v2d_bytes = load64(bufaddr(v2d_st) + 48) / 4096 * 4096;
    if v2d_bytes == 0 {
        return 1;
    }
    return 0;
}

// v2d_dir from v2d_path (NUL-terminated at n): everything before its
// last '/' ("/" for a file in the root), or "." for a bare name.
fn v2d_dirof(n: u64) -> u64 {
    let cut = 4096;
    let i = 0;
    while i < n && i < 4095 fuel 4095 {
        if v2d_path[i] == '/' {
            cut = i;
        }
        i = i + 1;
    }
    if cut == 4096 {
        v2d_dir[0] = '.';
        v2d_dir[1] = 0;
        return 0;
    }
    if cut == 0 {
        cut = 1;
    }
    let j = 0;
    while j < cut && j < 4095 fuel 4095 {
        v2d_dir[j] = v2d_path[j];
        j = j + 1;
    }
    if cut < 4096 {
        v2d_dir[cut] = 0;
    }
    return 0;
}

// fsync of v2d_path's directory (open O_RDONLY | O_DIRECTORY | O_CLOEXEC,
// fsync, close), so a file just created keeps its name across a power
// loss: 0, or 1.
fn v2d_dsync(n: u64) -> u64 {
    v2d_dirof(n);
    let dfd = syscall6(2, bufaddr(v2d_dir), 589824, 0, 0, 0, 0);
    if slt(dfd, 0) == 1 {
        return 1;
    }
    let rc = 0;
    if syscall6(74, dfd, 0, 0, 0, 0, 0) != 0 {
        rc = 1;
    }
    syscall6(3, dfd, 0, 0, 0, 0, 0);
    return rc;
}

// create 1: make the file when it is missing (v2_create); else 7 (also
// when an empty file's directory cannot be fsynced).
@span(path, 4096) fn v2d_open(path: u64, create: u64) -> u64 {
    if v2d_isopen == V2dFile.Open {
        return 6;
    }
    let i = 0;
    while i < 4095 fuel 4095 {
        let c = load8(path + i);
        v2d_path[i] = c;
        if c == 0 {
            let rc = v2d_open_fd(create & 1);
            if rc == 1 && v2d_dsync(i) != 0 {
                v2d_close();
                return 7;
            }
            return rc;
        }
        i = i + 1;
    }
    return 7;
}

// TL_V2_FADV (store/v2.tl v2_fadv_prep sets v2d_rand before v2d_open):
// v2d_open_fd gives the file it opens posix_fadvise(POSIX_FADV_RANDOM)
// (fadvise64, no memory). The store reads its pages one at a time where
// the index says, so the kernel's readahead would only bring pages no read
// asks for. The advice belongs to the open file description, so every
// forked child that inherits the descriptor (merger, readers, warmer, root
// workers) reads under it too. v2d_rand_rc: the kernel's answer, 0 or
// -errno.
var v2d_rand: u64;
var v2d_rand_rc: u64;

@total fn v2d_size() -> u64 {
    return v2d_bytes;
}

@total fn v2d_grow_fd(size: u64) -> u64 {
    if syscall6(285, v2d_fd, 0, 0, size, 0, 0) != 0 {
        if syscall6(77, v2d_fd, size, 0, 0, 0, 0) != 0 {
            return 1;
        }
    }
    return 0;
}

// The file at least size bytes, grown in whole 64 MiB steps (one
// fallocate per step, not per page): 0, or 1 when it cannot grow.
fn v2d_grow(size: u64) -> u64 {
    if v2d_isopen == V2dFile.Closed {
        return 1;
    }
    if size <= v2d_bytes {
        return 0;
    }
    let want = wmul(wadd(size, 67108863) / 67108864, 67108864);
    if want < size {
        return 1;
    }
    if v2d_grow_fd(want) != 0 {
        return 1;
    }
    v2d_bytes = want;
    return 0;
}

@total @span(dst, n) fn v2d_pread1(dst: u64, n: u64, off: Off) -> u64 {
    return syscall6(17, v2d_fd, dst, n, off, 0, 0);
}

@total fn v2d_pace_set(on: u64) -> u64 {
    v2d_pace_on = on;
    v2d_pace_dirty = 0;
    return 0;
}

@total @span(src, n) fn v2d_pwrite1(src: u64, n: u64, off: Off) -> u64 {
    return syscall6(18, v2d_fd, src, n, off, 0, 0);
}

// n bytes at off into dst: 0, or 1 on a short read or an error.
@span(dst, n) fn v2d_read(off: Off, dst: u64, n: u64) -> u64 {
    let k = 0;
    let t = 0;
    while k < n && t < 1048576 fuel 1048576 {
        t = t + 1;
        let room = n - k;
        let r = v2d_pread1(mpt_sl(dst, n, k, room), room, wadd(off, k));
        if r == V2D_EINTR {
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

// n bytes of src at off: 0, or 1 on an error.
@span(src, n) fn v2d_write(off: Off, src: u64, n: u64) -> u64 {
    let k = 0;
    let t = 0;
    while k < n && t < 1048576 fuel 1048576 {
        t = t + 1;
        let room = n - k;
        let r = v2d_pwrite1(mpt_sl(src, n, k, room), room, wadd(off, k));
        if r == V2D_EINTR {
            r = 0;
        } else if r == 0 || slt(r, 0) == 1 || r > room {
            return 1;
        }
        k = k + r;
    }
    if k != n {
        return 1;
    }
    if v2d_pace_on != 0 {
        v2d_pace_dirty = wadd(v2d_pace_dirty, n);
        if v2d_pace_dirty >= V2D_PACE_CHUNK {
            v2d_pace_dirty = 0;
            if v2d_sync() != 0 {
                return 1;
            }
        }
    }
    return 0;
}

@total fn v2d_sync() -> u64 {
    if syscall6(75, v2d_fd, 0, 0, 0, 0, 0) != 0 {
        return 1;
    }
    return 0;
}

@total fn v2d_drop_fd() -> u64 {
    if v2d_isopen == V2dFile.Open {
        syscall6(3, v2d_fd, 0, 0, 0, 0, 0);
        v2d_isopen = V2dFile.Closed;
    }
    return 0;
}

// close(2) of the open datadir file (its flock goes with it).
@total fn v2d_close() -> u64 {
    if v2d_isopen == V2dFile.Open {
        syscall6(3, v2d_fd, 0, 0, 0, 0, 0);
        v2d_isopen = V2dFile.Closed;
        v2d_bytes = 0;
    }
    return 0;
}

// Simdisk's crash point, which only the simulated device has.
@total fn v2d_crashed() -> u64 {
    return 0;
}
