// filedisk.tl: the sd_* block device API of simdisk.tl on a real file.
//
// Build it in place of simdisk.tl (same function and variable names that
// kv.tl and kv_bench.tl use): tlc build0 src-tl/rt.tl
//   src-tl/store/kv_rng.tl src-tl/store/filedisk.tl src-tl/store/kv.tl
//   src-tl/store/drivers/kv_bench.tl
// The device is one file (default "kv_filedisk.img" in the working
// directory; sd_use_arg(i) takes program argument i as its path when
// given). sd_init(size, seed) truncates it to zero and back to size bytes
// (a fresh, zeroed, sparse device) and fsyncs it once. sd_write is
// pwrite, sd_read pread, sd_fsync fdatasync: every write the store
// acknowledged after an fsync is on the media, as on simdisk.
//
// Crash points work as on simdisk (sd_crash_at / sd_crash_wr /
// sd_crash_fs on the op, write and fsync counters): from the op that
// reaches one, every later write and fsync is dropped. A file cannot lose
// power, so sd_crash() models a process crash (kill -9): every write that
// reached pwrite stays (the page cache keeps it), nothing after the crash
// point does; it then closes and reopens the file. sd_kill_at kills the
// process for real (SIGKILL to itself) when the op counter reaches it,
// before that op: a crash point a driver can replay from its seed. The
// fault classes and
// their counters exist so drivers link, but no fault ever fires here.
// Syscalls are Linux x86-64, through stage0's syscall6 intrinsic; any
// failure exits (75 open, 76 pwrite, 77 pread, 78 fsync, 79 ftruncate).

const SD_SECTOR = 512;
const SD_FUEL = 1073741824;
const SD_NCLASS = 10;
const SD_SYS_OPEN = 2;
const SD_SYS_CLOSE = 3;
const SD_SYS_PREAD = 17;
const SD_SYS_PWRITE = 18;
const SD_SYS_FSYNC = 74;
const SD_SYS_FDATASYNC = 75;
const SD_SYS_FTRUNCATE = 77;
const SD_O_RDWR_CREAT = 66;
const SD_O_DIRECT = 16384;
const SD_ALIGN = 512;
const SD_BOUNCE = 1048576;
// sd_direct = 1 before sd_init / sd_attach opens the file O_DIRECT: every
// transfer goes through a page-aligned mmap'd bounce buffer, reads of
// unaligned ranges read the covering 512-byte sectors.
var sd_direct: u64;
var sd_bounce: u64;

var sd_path: [u8; 4096] = "kv_filedisk.img";
var sd_fd: u64;
var sd_open_n: u64;
var sd_size: u64;
var sd_ev: u64;
var sd_cx: u64;
var sd_fl: u64;
var sd_ops: u64;
var sd_writes: u64;
var sd_fsyncs: u64;
var sd_crash_at: u64;
var sd_crash_wr: u64;
var sd_crash_fs: u64;
var sd_crashed: u64;
var sd_kill_at: u64;
var sd_faults: u64;
var sd_lie: u64;
var sd_rot_pct: u64;
var sd_mis_pct: u64;
var sd_partial_pct: u64;
var sd_n_crashes: u64;
var sd_n_lies: u64;
var sd_bytes_written: u64;
var sd_bytes_read: u64;
// 1 in a reader (kv.tl kv_reader_on): a process that shares the device with
// the store's owner may not write it, so a write or an fsync stops it (exit
// 68) before the call (the syncer's tails and truncation follow writes).
var sd_ro: u64;

fn sd_copy(dst: u64, src: u64, n: u64) -> u64 {
    let i = 0;
    if ((dst | src | n) & 7) == 0 {
        while i < n fuel SD_FUEL {
            store64(dst + i, load64(src + i));
            i = i + 8;
        }
        return 0;
    }
    while i < n fuel SD_FUEL {
        store8(dst + i, load8(src + i));
        i = i + 1;
    }
    return 0;
}

fn sd_zero(dst: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel SD_FUEL {
        store64(dst + i, 0);
        i = i + 8;
    }
    return 0;
}

@total fn sd_neg(r: u64) -> u64 {
    return slt(r, 0);
}

// Program argument i, when given, becomes the device's path.
fn sd_use_arg(i: u64) -> u64 {
    if i >= argc() {
        return 0;
    }
    let n = argv(i, sd_path, 0, 4095);
    sd_path[n] = 0;
    return 1;
}

fn sd_open() -> u64 {
    let fl = SD_O_RDWR_CREAT;
    if sd_direct == 1 {
        fl = fl | SD_O_DIRECT;
        if sd_bounce == 0 {
            sd_bounce = mmap(SD_BOUNCE);
        }
    }
    let fd = syscall6(SD_SYS_OPEN, bufaddr(sd_path), fl, 420, 0, 0, 0);
    if sd_neg(fd) == 1 {
        exit(75);
    }
    sd_fd = fd;
    sd_open_n = 1;
    return 0;
}

fn sd_truncate(n: u64) -> u64 {
    if syscall6(SD_SYS_FTRUNCATE, sd_fd, n, 0, 0, 0, 0) != 0 {
        exit(79);
    }
    return 0;
}

// A fresh, zeroed device of size bytes; seed is unused (no faults).
fn sd_init(size: u64, seed: u64) -> u64 {
    if size % SD_SECTOR != 0 {
        exit(71);
    }
    if sd_ev == 0 {
        sd_ev = arena_alloc(SD_NCLASS * 8);
        sd_cx = arena_alloc(SD_NCLASS * 8);
        sd_fl = arena_alloc(SD_NCLASS * 8);
        sd_faults = 1;
    }
    if sd_open_n == 0 {
        sd_open();
    }
    sd_size = size;
    sd_truncate(0);
    sd_truncate(size);
    if syscall6(SD_SYS_FSYNC, sd_fd, 0, 0, 0, 0, 0) != 0 {
        exit(78);
    }
    sd_ops = 0;
    sd_writes = 0;
    sd_fsyncs = 0;
    sd_crashed = 0;
    sd_clear_targets();
    return 0;
}

@total fn sd_clear_targets() -> u64 {
    sd_crash_at = 0;
    sd_crash_wr = 0;
    sd_crash_fs = 0;
    return 0;
}

// Counts a disk op of kind (0 write, 1 fsync); 1 when it must be dropped.
fn sd_tick(kind: u64) -> u64 {
    if sd_crashed == 1 {
        return 1;
    }
    sd_ops = sd_ops + 1;
    if sd_kill_at != 0 && sd_ops >= sd_kill_at {
        syscall6(62, syscall6(39, 0, 0, 0, 0, 0, 0), 9, 0, 0, 0, 0);
    }
    let hit = 0;
    if kind == 0 {
        sd_writes = sd_writes + 1;
        hit = sd_crash_wr != 0 && sd_writes >= sd_crash_wr;
    } else {
        sd_fsyncs = sd_fsyncs + 1;
        hit = sd_crash_fs != 0 && sd_fsyncs >= sd_crash_fs;
    }
    if hit == 1 || (sd_crash_at != 0 && sd_ops >= sd_crash_at) {
        sd_crashed = 1;
        return 1;
    }
    return 0;
}

fn sd_pwrite(addr: u64, n: u64, off: u64) -> u64 {
    let k = 0;
    while k < n fuel SD_FUEL {
        let r = syscall6(SD_SYS_PWRITE, sd_fd, addr + k, n - k, off + k, 0, 0);
        if sd_neg(r) == 1 || r == 0 {
            exit(76);
        }
        k = k + r;
    }
    return 0;
}

fn sd_pread(addr: u64, n: u64, off: u64) -> u64 {
    let k = 0;
    while k < n fuel SD_FUEL {
        let r = syscall6(SD_SYS_PREAD, sd_fd, addr + k, n - k, off + k, 0, 0);
        if sd_neg(r) == 1 || r == 0 {
            exit(77);
        }
        k = k + r;
    }
    return 0;
}

// The device file as it is, for a new process reopening a store: opened
// (created when missing), zero-extended to size when shorter, never
// truncated.
fn sd_attach(size: u64) -> u64 {
    if size % SD_SECTOR != 0 {
        exit(71);
    }
    if sd_ev == 0 {
        sd_ev = arena_alloc(SD_NCLASS * 8);
        sd_cx = arena_alloc(SD_NCLASS * 8);
        sd_fl = arena_alloc(SD_NCLASS * 8);
        sd_faults = 1;
    }
    if sd_open_n == 0 {
        sd_open();
    }
    let st = arena_alloc(256);
    if syscall6(5, sd_fd, st, 0, 0, 0, 0) != 0 {
        exit(75);
    }
    if load64(st + 48) < size {
        sd_truncate(size);
        if syscall6(SD_SYS_FSYNC, sd_fd, 0, 0, 0, 0, 0) != 0 {
            exit(78);
        }
    }
    sd_size = size;
    sd_crashed = 0;
    sd_clear_targets();
    return 0;
}

fn sd_write(off: u64, src: u64, n: u64) -> u64 {
    if sd_ro == 1 {
        exit(68);
    }
    if off % SD_SECTOR != 0 || n % SD_SECTOR != 0 || n == 0 || off + n > sd_size {
        exit(73);
    }
    if sd_tick(0) == 1 {
        return 0;
    }
    if sd_direct == 1 {
        let o = 0;
        while o < n fuel SD_FUEL {
            let c = n - o;
            if c > SD_BOUNCE {
                c = SD_BOUNCE;
            }
            sd_copy(sd_bounce, src + o, c);
            sd_pwrite(sd_bounce, c, off + o);
            o = o + c;
        }
    } else {
        sd_pwrite(src, n, off);
    }
    sd_bytes_written = sd_bytes_written + n;
    return 1;
}

fn sd_fsync() -> u64 {
    if sd_ro == 1 {
        exit(68);
    }
    if sd_tick(1) == 1 {
        return 0;
    }
    if syscall6(SD_SYS_FDATASYNC, sd_fd, 0, 0, 0, 0, 0) != 0 {
        exit(78);
    }
    return 1;
}

fn sd_read(off: u64, dst: u64, n: u64) -> u64 {
    if off + n > sd_size {
        exit(74);
    }
    if n == 0 {
        return 0;
    }
    if sd_direct == 0 {
        sd_pread(dst, n, off);
    } else {
        let lo = off - off % SD_ALIGN;
        let hi = off + n;
        if hi % SD_ALIGN != 0 {
            hi = hi + SD_ALIGN - hi % SD_ALIGN;
        }
        let p = lo;
        while p < hi fuel SD_FUEL {
            let c = hi - p;
            if c > SD_BOUNCE {
                c = SD_BOUNCE;
            }
            sd_pread(sd_bounce, c, p);
            let a = p;
            if a < off {
                a = off;
            }
            let b = p + c;
            if b > off + n {
                b = off + n;
            }
            if b > a {
                sd_copy(dst + (a - off), sd_bounce + (a - p), b - a);
            }
            p = p + c;
        }
    }
    sd_bytes_read = sd_bytes_read + n;
    return n;
}

// posix_fadvise(POSIX_FADV_WILLNEED): the kernel starts reading [off,
// off + n) into its page cache and returns; a hint, so its result is not
// checked (O_DIRECT bypasses that cache: nothing to do).
fn sd_willneed(off: u64, n: u64) -> u64 {
    if sd_direct == 0 { syscall6(221, sd_fd, off, n, 3, 0, 0); }
    return 0;
}

fn sd_flag(c: u64) -> u64 { return load64(sd_fl + c * 8); }
fn sd_events(c: u64) -> u64 { return load64(sd_ev + c * 8); }
fn sd_crashes_with(c: u64) -> u64 { return load64(sd_cx + c * 8); }

// Process crash: writes issued before the crash point stay, later ones
// never happened; the file is closed and reopened. Returns 0 (no write is
// ever pending in a cache this layer can see).
fn sd_crash() -> u64 {
    sd_n_crashes = sd_n_crashes + 1;
    syscall6(SD_SYS_CLOSE, sd_fd, 0, 0, 0, 0, 0);
    sd_open();
    sd_crashed = 0;
    sd_clear_targets();
    return 0;
}

// Media corruption never happens on a file here.
@total fn sd_corrupted() -> u64 {
    return 0;
}
// The syncer (kv.tl's deferred checkpoints): a process forked by
// sd_syncer_start that runs a checkpoint's durability tail off the
// caller's thread. sd_tail_send hands it the superblock and gen marker
// (one 1,040-byte pipe write, atomic); it runs fdatasync, the superblock's
// pwrite, fdatasync, the marker's pwrite, fdatasync, in that order, on the
// same open file, and answers one status byte; sd_tail_wait reads it (a
// failure or a dead syncer exits 78, as a failed fsync does). The caller
// writes nothing to the file in between (kv_quiet), so the device sees
// the synchronous checkpoint's order. The syncer dies with its caller
// (PR_SET_PDEATHSIG SIGKILL): a power loss or kill at any point of the
// tail is a crash at that point. Started after sd_attach, not O_DIRECT;
// 1 once running. It syncs the file open when it started: sd_tail_send
// hands it nothing (the caller runs the tail) once sd_fd names another
// file (fstat's st_dev and st_ino, sd_tid).
const SD_TMSG = 1040;
const SD_SYNC1 = 18446744073709551615;   // a message's superblock offset: fsync only
var sd_tid: u64;
var sd_tq: u64;
var sd_tr: u64;
var sd_tmsg: u64;
var sd_n_tails: u64;

fn sd_syncer_start() -> u64 {
    if sd_tq != 0 || sd_direct == 1 {
        return sd_tq != 0;
    }
    sd_tmsg = arena_alloc(SD_TMSG + 160);
    sd_tid = sd_file_id();
    let p = sd_tmsg + SD_TMSG;
    if syscall6(22, p, 0, 0, 0, 0, 0) != 0 || syscall6(22, p + 8, 0, 0, 0, 0, 0) != 0 {
        exit(75);
    }
    let parent = syscall6(39, 0, 0, 0, 0, 0, 0);
    let pid = syscall6(57, 0, 0, 0, 0, 0, 0);
    if pid == 0 {
        sd_syncer(load64(p) & 0xFFFFFFFF, load64(p + 8) >> 32, parent);
    }
    if sd_neg(pid) == 1 {
        exit(75);
    }
    syscall6(SD_SYS_CLOSE, load64(p) & 0xFFFFFFFF, 0, 0, 0, 0, 0);
    syscall6(SD_SYS_CLOSE, load64(p + 8) >> 32, 0, 0, 0, 0, 0);
    sd_tq = load64(p) >> 32;
    sd_tr = load64(p + 8) & 0xFFFFFFFF;
    return 1;
}

// The syncer's loop: never returns (exits when the request pipe ends).
fn sd_syncer(rq: u64, ws: u64, parent: u64) -> u64 {
    syscall6(157, 1, 9, 0, 0, 0, 0);
    let st = sd_tmsg + SD_TMSG;
    while syscall6(110, 0, 0, 0, 0, 0, 0) == parent fuel SD_FUEL {
        let k = 0;
        while k < SD_TMSG fuel SD_FUEL {
            let r = syscall6(0, rq, sd_tmsg + k, SD_TMSG - k, 0, 0, 0);
            if r == 0 || (sd_neg(r) == 1 && r != wsub(0, 4)) {
                exit(0);
            }
            k = k + r * (1 - sd_neg(r));
        }
        let only = 0;
        if load64(sd_tmsg) == SD_SYNC1 { only = 1; }
        store64(st, syscall6(SD_SYS_FDATASYNC, sd_fd, 0, 0, 0, 0, 0));
        if load64(st) == 0 && only == 0 {
            sd_pwrite(sd_tmsg + 16, 512, load64(sd_tmsg));
            store64(st, syscall6(SD_SYS_FDATASYNC, sd_fd, 0, 0, 0, 0, 0));
        }
        if load64(st) == 0 && only == 0 {
            sd_pwrite(sd_tmsg + 528, 512, load64(sd_tmsg + 8));
            store64(st, syscall6(SD_SYS_FDATASYNC, sd_fd, 0, 0, 0, 0, 0));
        }
        store64(st, load64(st) != 0);
        if syscall6(1, ws, st, 1, 0, 0, 0) != 1 {
            exit(0);
        }
    }
    exit(0);
    return 0;
}

// 1 when the syncer took the tail (superblock sb to sboff, marker mk to
// mkoff); 0 without one (the caller runs it).
fn sd_tail_send(sboff: u64, sb: u64, mkoff: u64, mk: u64) -> u64 {
    if sd_tq == 0 || sd_file_id() != sd_tid {
        return 0;
    }
    store64(sd_tmsg, sboff);
    store64(sd_tmsg + 8, mkoff);
    sd_copy(sd_tmsg + 16, sb, 512);
    sd_copy(sd_tmsg + 528, mk, 512);
    if syscall6(1, sd_tq, sd_tmsg, SD_TMSG, 0, 0, 0) != SD_TMSG {
        exit(78);
    }
    sd_n_tails = sd_n_tails + 1;
    return 1;
}

// 1 when the syncer took an fsync alone (sd_tail_wait reads its status);
// 0 without one (the caller fsyncs).
fn sd_sync_send() -> u64 {
    if sd_tq == 0 || sd_file_id() != sd_tid { return 0; }
    store64(sd_tmsg, SD_SYNC1);
    if syscall6(1, sd_tq, sd_tmsg, SD_TMSG, 0, 0, 0) != SD_TMSG { exit(78); }
    sd_n_tails = sd_n_tails + 1;
    return 1;
}

fn sd_tail_wait() -> u64 {
    let st = sd_tmsg + SD_TMSG;
    store64(st, 1);
    let r = wsub(0, 4);
    while r == wsub(0, 4) fuel SD_FUEL {
        r = syscall6(0, sd_tr, st, 1, 0, 0, 0);
    }
    if r != 1 || (load64(st) & 255) != 0 {
        exit(78);
    }
    return 0;
}

// sd_fd's file: st_dev and st_ino (fstat), mixed.
fn sd_file_id() -> u64 {
    let st = sd_tmsg + SD_TMSG + 16;
    if syscall6(5, sd_fd, st, 0, 0, 0, 0) != 0 {
        exit(75);
    }
    return wmul(load64(st), 0x9E3779B97F4A7C15) ^ load64(st + 8);
}
@legacy;
