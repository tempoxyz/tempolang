// sd_batch_dst.tl: the device layer's batched page read (sd_get_batch)
// against sd_read, through random writes, fsyncs and crashes. Build it on
// the simulated disk (rt.tl store/kv_rng.tl store/simdisk.tl
// store/drivers/sd_batch_dst.tl: power loss with simdisk's fault model)
// or on a real file (rt.tl store/filedisk.tl store/uring.tl
// store/filedisk_batch.tl store/drivers/sd_batch_dst.tl: io_uring reads,
// process crashes). Every batch must return exactly the bytes sd_read
// returns for the same offsets in that state: unsynced writes (read your
// writes), after an fsync, and after a crash.
//
//   sd_batch_dst seed ops [path]
//
// Prints "sd_batch seed=... ops=... batches=... items=... writes=...
// fsyncs=... crashes=... mismatches=0"; exits 1 on a mismatch.

const SBD_SIZE = 16777216;
const SBD_MAXB = 64;
const SBD_BUF = 262144;

var sbd_a: [u8; 262144];
var sbd_b: [u8; 262144];
var sbd_w: [u8; 4096];
var sbd_offs: [u8; 512];       // 64 words
var sbd_bufs: [u8; 512];       // 64 words
var sbd_arg: [u8; 40];
var sbd_rng: u64;

@trusted("simdisk.tl or filedisk.tl's sd_use_arg (@legacy): program argument i, when given, is the device's path") fn sbd_use_arg(i: u64) -> u64 {
    sd_use_arg(i);
    return 0;
}

@trusted("the device's sd_init (@legacy): a fresh, zeroed device of size bytes") fn sbd_init(size: u64, seed: u64) -> u64 {
    sd_init(size, seed);
    return 0;
}

@trusted("the device's sd_write (@legacy): n bytes of the n-byte span src at the sector-aligned off, off + n <= SBD_SIZE") @span(src, n) fn sbd_write(off: u64, src: u64, n: u64) -> u64 {
    sd_write(off, src, n);
    return 0;
}

@trusted("the device's sd_fsync (@legacy)") fn sbd_fsync() -> u64 {
    sd_fsync();
    return 0;
}

@trusted("the device's sd_crash (@legacy): power loss on simdisk, a process crash (close and reopen) on filedisk") fn sbd_crash() -> u64 {
    sd_crash();
    return 0;
}

@trusted("the device's sd_read (@legacy): n bytes at off into the n-byte span dst, off + n <= SBD_SIZE") @span(dst, n) fn sbd_read(off: u64, dst: u64, n: u64) -> u64 {
    sd_read(off, dst, n);
    return 0;
}

@trusted("the device's sd_get_batch: 4096 bytes at offs[i] into bufs[i] for i < n; every bufs[i] here is a 4096-byte page of sbd_a") @span(offs, n * 8, bufs, n * 8) fn sbd_batch(offs: u64, bufs: u64, n: u64) -> u64 {
    return sd_get_batch(offs, bufs, n);
}

@trusted("argv(i) into its own 40-byte sbd_arg, at most 32 bytes") fn sbd_argv(i: u64) -> u64 {
    return argv(i, sbd_arg, 0, 32);
}

fn sbd_num(i: u64, dflt: u64) -> u64 {
    if i >= argc() {
        return dflt;
    }
    let n = sbd_argv(i);
    if n > 32 {
        exit(64);
    }
    let v = 0;
    let j = 0;
    while j < n && j < 32 fuel 33 {
        let c = sbd_arg[j];
        if c < '0' || c > '9' || v > 100000000000000000 {
            exit(64);
        }
        v = v * 10 + (c - '0');
        j = j + 1;
    }
    return v;
}

fn sbd_rand(m: u64) -> u64 {
    let x = sbd_rng;
    if x == 0 {
        x = 2463534242;
    }
    x = x ^ (x << 13);
    x = x ^ (x >> 7);
    x = x ^ (x << 17);
    sbd_rng = x;
    if m == 0 {
        return 0;
    }
    return x % m;
}

// One batch of n pages at random sector-aligned offsets: the batch into
// sbd_a, sd_read into sbd_b, then the pages compared. 1 on a mismatch.
@pre(n <= 64) fn sbd_check(n: u64) -> u64 {
    let i = 0;
    while i < n fuel 65 {
        let off = sbd_rand(SBD_SIZE / 512 - 7) * 512;
        store64(bufaddr(sbd_offs) + i * 8, off);
        store64(bufaddr(sbd_bufs) + i * 8, bufaddr(sbd_a) + i * 4096);
        let k = 0;
        while k < 512 fuel 513 {
            store64(bufaddr(sbd_a) + i * 4096 + k * 8, 6148914691236517205);
            store64(bufaddr(sbd_b) + i * 4096 + k * 8, 12297829382473034410);
            k = k + 1;
        }
        i = i + 1;
    }
    if sbd_batch(bufaddr(sbd_offs), bufaddr(sbd_bufs), n) != 0 {
        return 1;
    }
    let bad = 0;
    i = 0;
    while i < n fuel 65 {
        let off = load64(bufaddr(sbd_offs) + i * 8);
        if off > SBD_SIZE - 4096 {
            exit(70);
        }
        sbd_read(off, bufaddr(sbd_b) + i * 4096, 4096);
        let k = 0;
        while k < 512 fuel 513 {
            if load64(bufaddr(sbd_a) + i * 4096 + k * 8) != load64(bufaddr(sbd_b) + i * 4096 + k * 8) {
                bad = 1;
            }
            k = k + 1;
        }
        i = i + 1;
    }
    return bad;
}

fn main() -> u64 {
    let seed = sbd_num(1, 1);
    let ops = sbd_num(2, 2000);
    sbd_use_arg(3);
    sbd_rng = wadd(wmul(seed, 2654435761), 1);
    sbd_init(SBD_SIZE, seed);
    let batches = 0;
    let items = 0;
    let writes = 0;
    let fsyncs = 0;
    let crashes = 0;
    let mism = 0;
    let op = 0;
    while op < ops && op < 100000000 fuel 100000001 {
        op = op + 1;
        let r = sbd_rand(100);
        if r < 50 {
            // 1..8 sectors of fresh bytes at a sector-aligned offset
            let ns = 1 + (sbd_rand(8) & 7);
            let off = sbd_rand(SBD_SIZE / 512 - 8) * 512;
            let k = 0;
            while k < 512 fuel 513 {
                store64(bufaddr(sbd_w) + k * 8, wadd(wmul(sbd_rand(4294967296), 4294967296), op));
                k = k + 1;
            }
            sbd_write(off, bufaddr(sbd_w), ns * 512);
            writes = wadd(writes, 1);
        } else if r < 60 {
            sbd_fsync();
            fsyncs = wadd(fsyncs, 1);
        } else if r < 63 {
            sbd_crash();
            crashes = wadd(crashes, 1);
        } else {
            let n = 1 + (sbd_rand(SBD_MAXB) & 63);
            mism = wadd(mism, sbd_check(n));
            batches = wadd(batches, 1);
            items = wadd(items, n);
        }
    }
    sbd_kv(0, 0);
    sbd_kv(1, seed);
    sbd_kv(2, ops);
    sbd_kv(3, batches);
    sbd_kv(4, items);
    sbd_kv(5, writes);
    sbd_kv(6, fsyncs);
    sbd_kv(7, crashes);
    sbd_kv(8, mism);
    put(10);
    flush();
    if mism != 0 {
        return 1;
    }
    return 0;
}

var sbd_lbls: [u8; 128] = "sd_batch seed= ops= batches= items= writes= fsyncs= crashes= mismatches= ";

// Label k of sbd_lbls (space-separated), then v (not for the first).
fn sbd_kv(k: u64, v: u64) -> u64 {
    let w = 0;
    let i = 0;
    while i < 128 && sbd_lbls[i] != 0 fuel 129 {
        let c = sbd_lbls[i];
        if c == ' ' {
            w = wadd(w, 1);
        } else if w == k {
            put(c);
        }
        i = i + 1;
    }
    if k != 0 {
        put_num(v);
    }
    put(' ');
    return 0;
}
