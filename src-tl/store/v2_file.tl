// v2_file.tl: store/v2.tl's device on a real file (prefix v2d_). The raw
// syscalls sit in the @trusted functions below (rows in ARCHITECTURE.md's
// trusted table). The datadir file is opened read-write (created when
// missing) with an exclusive flock, so a second process gets 6. It grows
// with fallocate in whole steps (v2d_grow); a filesystem that refuses
// fallocate gets ftruncate (sparse).
//
// Reads come from a shared read-only mapping of the file (v2d_map, mapped
// at open over V2D_MAPB bytes of address space, so the file grows under
// it): a page read is a copy from the page cache, with no syscall. Only
// the bytes below the file's size as this process last saw it (v2d_bytes)
// are read there; a read past it (a forked reader whose size is stale), or
// with no mapping, uses pread. Writes stay pwrite, which the mapping sees
// (no O_DIRECT). A fork shares the mapping without copying page tables (a
// shared file mapping holds no anonymous pages).

const V2D_EINTR = 18446744073709551612;   // -4

const V2D_MAPB = 4398046511104;     // 4 TiB of address space for the mapping

var v2d_fd: u64;
var v2d_map: u64;                   // the file mapped read-only, 0 none
var v2d_mreads: u64;
var v2d_isopen: u64;
var v2d_bytes: u64;
var v2d_st: [u8; 256];
var v2d_ts: [u8; 16];
var v2d_path: [u8; 4096];

// 0 opened with data, 1 opened empty (new), 6 locked, 7 cannot open (or
// missing, without create).
@trusted("raw syscalls: open(O_RDWR | O_CLOEXEC, with O_CREAT when create is 1) of v2d_path, which v2d_open NUL-terminates within its 4096 bytes; flock(LOCK_EX | LOCK_NB), retried 50 times 20 ms apart (nanosleep on its own 16-byte v2d_ts) while another process holds it; fstat into its own 256-byte v2d_st (st_size at +48); close on failure") fn v2d_open_fd(create: u64) -> u64 {
    let fl = 524290;
    if create == 1 {
        fl = 524354;
    }
    let fd = syscall6(2, bufaddr(v2d_path), fl, 420, 0, 0, 0);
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
    v2d_isopen = 1;
    v2d_bytes = load64(bufaddr(v2d_st) + 48) / 4096 * 4096;
    if v2d_bytes == 0 {
        return 1;
    }
    return 0;
}

// create 1: make the file when it is missing (v2_create); else 7.
@span(path, 4096) fn v2d_open(path: u64, create: u64) -> u64 {
    if v2d_isopen == 1 {
        return 6;
    }
    let i = 0;
    while i < 4095 fuel 4095 {
        let c = load8(path + i);
        v2d_path[i] = c;
        if c == 0 {
            let rc = v2d_open_fd(create & 1);
            if rc <= 1 {
                v2d_unmap();
                v2d_map = v2d_map_fd();
            }
            return rc;
        }
        i = i + 1;
    }
    return 7;
}

@trusted("raw syscall: mmap(NULL, V2D_MAPB, PROT_READ, MAP_SHARED | MAP_NORESERVE, fd, 0) of the open datadir file; 0 when it fails. The mapping covers file offsets [0, V2D_MAPB): bytes below the file's size read the file (past it a read would fault, so v2d_read reads only below v2d_bytes, which never exceeds the file's size)") fn v2d_map_fd() -> u64 {
    let m = syscall6(9, 0, V2D_MAPB, 1, 16385, v2d_fd, 0);
    if m > 18446744073709547520 {
        return 0;
    }
    return m;
}

@trusted("raw syscall: munmap of the V2D_MAPB-byte mapping v2d_map_fd made") fn v2d_unmap() -> u64 {
    if v2d_map != 0 {
        syscall6(11, v2d_map, V2D_MAPB, 0, 0, 0, 0);
        v2d_map = 0;
    }
    return 0;
}

@trusted("v2d_map is 0 or the V2D_MAPB-byte read-only mapping of the datadir file (v2d_map_fd, its only nonzero assignment); off + n <= v2d_bytes <= the file's size is checked by the caller and again here, so the n bytes at v2d_map + off read the file: copied into the n-byte span dst") @span(dst, n) fn v2d_mcopy(off: u64, dst: u64, n: u64) -> u64 {
    if v2d_map == 0 || off > v2d_bytes || n > v2d_bytes - off || v2d_bytes > V2D_MAPB {
        return 1;
    }
    rlp_copy(dst, v2d_map + off, n);
    return 0;
}

@total fn v2d_size() -> u64 {
    return v2d_bytes;
}

@trusted("raw syscalls: fallocate(fd, 0, 0, size), or ftruncate(fd, size) when the filesystem refuses fallocate, on the open datadir file") fn v2d_grow_fd(size: u64) -> u64 {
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
    if v2d_isopen == 0 {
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

@trusted("raw syscall: pread64 of at most n bytes at off into the n-byte span dst") @span(dst, n) fn v2d_pread1(dst: u64, n: u64, off: u64) -> u64 {
    return syscall6(17, v2d_fd, dst, n, off, 0, 0);
}

@trusted("raw syscall: pwrite64 of at most n bytes of the n-byte span src at off") @span(src, n) fn v2d_pwrite1(src: u64, n: u64, off: u64) -> u64 {
    return syscall6(18, v2d_fd, src, n, off, 0, 0);
}

// n bytes at off into dst: 0, or 1 on a short read or an error.
@span(dst, n) fn v2d_read(off: u64, dst: u64, n: u64) -> u64 {
    if v2d_map != 0 && off <= v2d_bytes && n <= v2d_bytes - off {
        if v2d_mcopy(off, dst, n) == 0 {
            v2d_mreads = wadd(v2d_mreads, 1);
            return 0;
        }
    }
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
@span(src, n) fn v2d_write(off: u64, src: u64, n: u64) -> u64 {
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
    return 0;
}

@trusted("raw syscall: fdatasync of the open datadir file") fn v2d_sync() -> u64 {
    if syscall6(75, v2d_fd, 0, 0, 0, 0, 0) != 0 {
        return 1;
    }
    return 0;
}

@trusted("raw syscall: close of this process's datadir fd, in a forked child that never reads the store (the WAL's syncer): its reference to the file, and so to the node's flock, goes") fn v2d_drop_fd() -> u64 {
    if v2d_isopen == 1 {
        syscall6(3, v2d_fd, 0, 0, 0, 0, 0);
        v2d_isopen = 0;
    }
    return 0;
}

@trusted("raw syscall: close of the open datadir file (its flock goes with it)") fn v2d_close() -> u64 {
    v2d_unmap();
    if v2d_isopen == 1 {
        syscall6(3, v2d_fd, 0, 0, 0, 0, 0);
        v2d_isopen = 0;
        v2d_bytes = 0;
    }
    return 0;
}

// Simdisk's crash point, which only the simulated device has.
@total fn v2d_crashed() -> u64 {
    return 0;
}
