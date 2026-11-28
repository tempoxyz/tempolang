// simdisk.tl: a simulated block device for crash-consistency DST (the
// device of store/v2_sim.tl, store/v2_wal_sim.tl and drivers/sd_batch_dst.tl).
//
// The device is sd_size bytes of 512-byte sectors held in one arena block
// (sd_mem) as two images, the cache's data and a map: the durable image at
// 0, what survives a power loss; the current image at sd_size, what reads
// see (durable bytes plus every buffered write, in order); the pending
// writes' data (SD_PEND_BYTES) at 2 sd_size; and one byte per sector after
// it, 1 once a write landed there. sd_write(off, src, n) takes
// sector-aligned off and n and buffers the write in a volatile cache (a
// pending list with a copy of the data); sd_fsync() makes every buffered
// write durable, in order; sd_read(off, dst, n) reads the current image
// (read-your-writes).
//
// Crash points. Every sd_write and sd_fsync is one disk op (sd_ops). Power
// is lost at the first op that reaches sd_crash_at (an op number; 0 =
// unset): sd_crashed is then set, that op and every later write and fsync
// are dropped (the process is dead; the caller's code keeps running but
// nothing reaches the disk). The driver then calls sd_crash(), which
// applies the fault model and resets the current image to the durable one.
//
// Fault model (all draws from the seeded RNG sd_rng). Fault classes, the
// index of each in sd_fl (set when this crash exercised it):
//   0 lost       a pending write never reaches the media (35%)
//   1 applied    a pending write lands whole (35%)
//   2 torn       a pending write lands partly (30%): half the time a
//                prefix of its sectors (sectors are atomic) and then, half
//                of those, the next sector is random garbage (3); the
//                other half an arbitrary subset of its sectors (9)
//   3 garbage    a sector caught mid-write holds random bytes
//   4 reordered  the crash left a non-prefix outcome: a later-issued write
//                landed (in part) while an earlier one did not land whole.
//                Pending writes drain in a random order.
//   6 bitrot     with sd_rot_pct per crash, 1..4 random bits flip in
//                durable sectors that were written before (half from the
//                64 most recently written sectors, half from all of them)
//   7 misdir     with sd_mis_pct per crash, one pending write lands whole
//                at a wrong, previously written sector instead of its own
//   9 scatter    the subset kind of torn write
// Durable sectors not covered by a landed write, a flip or a misdirected
// write never change. Bitrot and misdirected writes damage acknowledged
// data, so a store can only detect them: sd_flag(6) | sd_flag(7) tells the
// driver this crash corrupted media. sd_faults = 0 turns every fault off
// (a clean power cycle: pending writes are lost, nothing else).
//
// When the pending list or its data store fills up (only possible when
// the caller skips fsyncs), the oldest writes are written back in order, as
// a real cache evicts dirty blocks.

const SD_SECTOR = 512;
const SD_PEND_MAX = 2048;
const SD_PEND_BYTES = 8388608;
const SD_NCLASS = 10;
const SD_RING = 64;
const SD_MAXSIZE = 1099511627776;

var sd_size: u64;
var sd_mem: u64;
var sd_memsz: u64;
var sd_p_off: [u64; SD_PEND_MAX];
var sd_p_len: [u64; SD_PEND_MAX];
var sd_p_dat: [u64; SD_PEND_MAX];
var sd_perm: [u64; SD_PEND_MAX];
var sd_outc: [u64; SD_PEND_MAX];
var sd_ring: [u64; SD_RING];
var sd_ring_n: u64;
var sd_fl: [u64; SD_NCLASS];
var sd_rngw: [u8; 8];
@range(SD_PEND_MAX) var sd_n_pend: u64;
@range(SD_PEND_BYTES) var sd_data_used: u64;
var sd_ops: u64;
var sd_crash_at: u64;
var sd_crashed: u64;
var sd_faults: u64;
var sd_rot_pct: u64;
var sd_mis_pct: u64;
var sd_dropped: u64;

@trusted("arena_alloc halts when the arena is full, and gives n zeroed bytes") @span(return, n) fn sd_alloc(n: u64) -> u64 {
    return arena_alloc(n);
}

// sd_mem[off..off + k): sd_mem maps sd_memsz bytes (sd_alloc, set once
// with sd_memsz); halts (74) unless off + k <= sd_memsz.
@trusted("sd_mem maps sd_memsz bytes once sd_init set both (sd_alloc's n-byte span, never freed); sd_mem != 0, off <= sd_memsz and k <= sd_memsz - off are checked (halts otherwise), so sd_mem + off maps k bytes") @span(return, k) fn sd_at(off: u64, k: u64) -> u64 {
    if sd_mem == 0 || off > sd_memsz || k > sd_memsz - off {
        exit(74);
    }
    return sd_mem + off;
}

// The durable image's bytes off..off + k (halts past the device).
@total @span(return, k) fn sd_durp(off: u64, k: u64) -> u64 {
    let sz = sd_size;
    if off > sz || k > sz - off {
        exit(74);
        return sd_at(0, k);
    }
    return sd_at(off, k);
}

// The current image's bytes off..off + k (halts past the device).
@total @span(return, k) fn sd_curp(off: u64, k: u64) -> u64 {
    let sz = sd_size;
    if off > sz || k > sz - off || sz > SD_MAXSIZE {
        exit(74);
        return sd_at(0, k);
    }
    return sd_at(sz + off, k);
}

// The written mark of sector s (the map after the cache's data).
@total fn sd_wget(s: u64) -> u64 {
    let sz = sd_size;
    if sz > SD_MAXSIZE || s > sz {
        exit(74);
        return 0;
    }
    let p = sd_at(2 * sz + SD_PEND_BYTES + s, 1);
    return load8(p);
}

@total fn sd_wset(s: u64) -> u64 {
    let sz = sd_size;
    if sz > SD_MAXSIZE || s > sz {
        exit(74);
        return 0;
    }
    let p = sd_at(2 * sz + SD_PEND_BYTES + s, 1);
    store8(p, 1);
    return 0;
}

// The pending data's bytes off..off + k (halts past the cache).
@total @span(return, k) fn sd_datp(off: u64, k: u64) -> u64 {
    let sz = sd_size;
    if off > SD_PEND_BYTES || k > SD_PEND_BYTES - off || sz > SD_MAXSIZE {
        exit(74);
        return sd_at(0, k);
    }
    return sd_at(2 * sz + off, k);
}

@total @span(dst, n, src, n) fn sd_copy(dst: u64, src: u64, n: u64) -> u64 {
    let i = 0;
    if ((dst | src | n) & 7) == 0 {
        while i + 8 <= n && i < SD_MAXSIZE fuel SD_MAXSIZE {
            store64(dst + i, load64(src + i));
            i = i + 8;
        }
        return 0;
    }
    while i < n && i < SD_MAXSIZE fuel SD_MAXSIZE {
        store8(dst + i, load8(src + i));
        i = i + 1;
    }
    return 0;
}

@total @span(dst, n) fn sd_zero(dst: u64, n: u64) -> u64 {
    let i = 0;
    while i + 8 <= n && i < SD_MAXSIZE fuel SD_MAXSIZE {
        store64(dst + i, 0);
        i = i + 8;
    }
    while i < n && i < SD_MAXSIZE fuel SD_MAXSIZE {
        store8(dst + i, 0);
        i = i + 1;
    }
    return 0;
}

// A fresh, zeroed device of size bytes whose faults follow seed. Fault
// settings (sd_rot_pct, sd_mis_pct, sd_faults) persist.
@total fn sd_init(size: u64, seed: u64) -> u64 {
    if size % SD_SECTOR != 0 || size > SD_MAXSIZE {
        exit(71);
        return 0;
    }
    let total = 2 * size + SD_PEND_BYTES + size / SD_SECTOR + 8;
    if sd_mem == 0 {
        sd_mem = sd_alloc(total);
        sd_memsz = total;
        sd_size = size;
        sd_faults = 1;
    } else {
        if size != sd_size || total != sd_memsz {
            exit(72);
            return 0;
        }
        sd_zero(sd_at(0, total), total);
    }
    kvr_seed(bufaddr(sd_rngw), seed);
    sd_ring_n = 0;
    sd_n_pend = 0;
    sd_data_used = 0;
    sd_ops = 0;
    sd_crash_at = 0;
    sd_crashed = 0;
    return 0;
}

// Counts a disk op; 1 when it must be dropped.
@total fn sd_tick() -> u64 {
    if sd_crashed == 1 {
        return 1;
    }
    sd_ops = wadd(sd_ops, 1);
    if sd_crash_at != 0 && sd_ops >= sd_crash_at {
        sd_crashed = 1;
        return 1;
    }
    return 0;
}

@total @pre(c < SD_NCLASS) fn sd_event(c: u64) -> u64 {
    sd_fl[c] = 1;
    return 0;
}

// 1 when the last crash exercised fault class c.
@total fn sd_flag(c: u64) -> u64 {
    if c >= SD_NCLASS {
        return 0;
    }
    return sd_fl[c];
}

// n bytes of src reach the durable image at off; marks them written.
@total @span(src, n) fn sd_land(off: u64, src: u64, n: u64) -> u64 {
    if off > SD_MAXSIZE || n > SD_MAXSIZE {
        exit(74);
        return 0;
    }
    sd_copy(sd_durp(off, n), src, n);
    let s = off / SD_SECTOR;
    let e = (off + n) / SD_SECTOR;
    while s < e && s < SD_MAXSIZE fuel SD_MAXSIZE {
        sd_wset(s);
        sd_ring[sd_ring_n % SD_RING] = s;
        sd_ring_n = wadd(sd_ring_n, 1);
        s = s + 1;
    }
    return 0;
}

// Pending write i lands whole.
@total @pre(i < SD_PEND_MAX) fn sd_land_p(i: u64) -> u64 {
    let n = sd_p_len[i];
    let d = sd_datp(sd_p_dat[i], n);
    sd_land(sd_p_off[i], d, n);
    return 0;
}

// Writes every pending write back to the durable image, in order.
@total fn sd_writeback() -> u64 {
    let n = sd_n_pend;
    let i = 0;
    while i < n && i < SD_PEND_MAX fuel SD_PEND_MAX {
        sd_land_p(i);
        i = i + 1;
    }
    sd_n_pend = 0;
    sd_data_used = 0;
    return 0;
}

@total @span(src, n) fn sd_push(off: u64, src: u64, n: u64) -> u64 {
    if n > SD_PEND_BYTES {
        exit(75);
        return 0;
    }
    if sd_n_pend >= SD_PEND_MAX || n > SD_PEND_BYTES - sd_data_used {
        sd_writeback();
    }
    let k = sd_n_pend;
    let u = sd_data_used;
    if k >= SD_PEND_MAX || n > SD_PEND_BYTES - u {
        exit(75);
        return 0;
    }
    sd_copy(sd_datp(u, n), src, n);
    sd_p_off[k] = off;
    sd_p_len[k] = n;
    sd_p_dat[k] = u;
    let nu = n + u;
    if nu > SD_PEND_BYTES {
        exit(75);
        return 0;
    }
    sd_data_used = nu;
    sd_n_pend = k + 1;
    return 0;
}

@total @span(src, n) fn sd_write(off: u64, src: u64, n: u64) -> u64 {
    if off % SD_SECTOR != 0 || n % SD_SECTOR != 0 || n == 0 || off > sd_size || n > sd_size - off {
        exit(73);
        return 0;
    }
    if sd_tick() == 1 {
        // The dying process still reads what it wrote (its page cache);
        // sd_crash() resets every byte to the durable image.
        sd_copy(sd_curp(off, n), src, n);
        sd_dropped = 1;
        return 0;
    }
    sd_copy(sd_curp(off, n), src, n);
    sd_push(off, src, n);
    return 1;
}

@total fn sd_fsync() -> u64 {
    if sd_tick() == 1 {
        return 0;
    }
    sd_writeback();
    return 1;
}

@total @span(dst, n) fn sd_read(off: u64, dst: u64, n: u64) -> u64 {
    if off > sd_size || n > sd_size - off {
        exit(74);
        return 0;
    }
    sd_copy(dst, sd_curp(off, n), n);
    return n;
}

// A random previously written sector, or sd_size / SD_SECTOR when none.
@total fn sd_pick_sector() -> u64 {
    let rng = bufaddr(sd_rngw);
    let ns = sd_size / SD_SECTOR;
    let rn = sd_ring_n;
    if rn != 0 && kvr_next(rng) % 2 == 0 {
        let m = rn;
        if m > SD_RING {
            m = SD_RING;
        }
        let back = kvr_next(rng) % m;
        return sd_ring[wsub(wsub(rn, 1), back) % SD_RING];
    }
    if ns == 0 {
        return ns;
    }
    let t = 0;
    while t < 64 fuel 65 {
        let s = kvr_next(rng) % ns;
        if sd_wget(s) == 1 {
            return s;
        }
        t = t + 1;
    }
    return ns;
}

// Torn write p: a prefix of its sectors, then half the time a garbage
// sector after it (3); outcome bits as sd_drain_one's.
@total @pre(p < SD_PEND_MAX) fn sd_torn(p: u64) -> u64 {
    let rng = bufaddr(sd_rngw);
    let off = sd_p_off[p];
    let ln = sd_p_len[p];
    if ln > SD_PEND_BYTES || off > SD_MAXSIZE {
        exit(75);
        return 0;
    }
    let nsec = ln / SD_SECTOR;
    if nsec == 0 {
        return 2;
    }
    let k = kvr_next(rng) % nsec;
    let kb = k * SD_SECTOR;
    if k != 0 {
        let d = sd_datp(sd_p_dat[p], kb);
        sd_land(off, d, kb);
    }
    if kvr_next(rng) % 2 == 0 {
        let g = sd_durp(off + kb, SD_SECTOR);
        let w = 0;
        while w < 64 fuel 64 {
            store64(g + 8 * w, kvr_next(rng));
            w = w + 1;
        }
        sd_wset(off / SD_SECTOR + k);
        sd_event(3);
        return 3;
    }
    if k != 0 {
        return 3;
    }
    return 2;
}

// Scattered write p: each of its sectors lands or not.
@total @pre(p < SD_PEND_MAX) fn sd_scatter(p: u64) -> u64 {
    let rng = bufaddr(sd_rngw);
    let off = sd_p_off[p];
    let dat = sd_p_dat[p];
    let ln = sd_p_len[p];
    if ln > SD_PEND_BYTES || off > SD_MAXSIZE || dat > SD_PEND_BYTES {
        exit(75);
        return 0;
    }
    let nsec = ln / SD_SECTOR;
    let any = 0;
    let s = 0;
    while s < nsec && s < SD_PEND_BYTES fuel SD_PEND_BYTES {
        if kvr_next(rng) % 2 == 0 {
            let d = sd_datp(dat + s * SD_SECTOR, SD_SECTOR);
            sd_land(off + s * SD_SECTOR, d, SD_SECTOR);
            any = 1;
        }
        s = s + 1;
    }
    return any | 2;
}

// One pending write p lands per the fault model; returns its outcome:
// bit 0 some sector landed, bit 1 it did not land whole.
@total @pre(p < SD_PEND_MAX) fn sd_drain_one(p: u64, mis: u64) -> u64 {
    let rng = bufaddr(sd_rngw);
    let off = sd_p_off[p];
    let ln = sd_p_len[p];
    if mis == 1 {
        // Misdirected: lands whole somewhere it was not meant to go.
        let ps = sd_pick_sector();
        if ps > SD_MAXSIZE / SD_SECTOR {
            return 2;
        }
        let t = ps * SD_SECTOR;
        sd_event(7);
        if t != off && t <= sd_size && ln <= sd_size - t {
            let d = sd_datp(sd_p_dat[p], ln);
            sd_land(t, d, ln);
        }
        return 2;
    }
    if sd_faults == 0 {
        sd_event(0);
        return 2;
    }
    let r = kvr_next(rng) % 100;
    if r < 35 {
        sd_event(0);
        return 2;
    }
    if r < 70 {
        sd_land_p(p);
        sd_event(1);
        return 1;
    }
    sd_event(2);
    if kvr_next(rng) % 2 == 0 {
        return sd_torn(p);
    }
    sd_event(9);
    return sd_scatter(p);
}

// Bitrot: 1..4 random bits flip in written durable sectors; 1 when one did.
@total fn sd_rot() -> u64 {
    let rng = bufaddr(sd_rngw);
    let full = 0;
    let f = 1 + kvr_next(rng) % 4;
    while f > 0 fuel 5 {
        let s = sd_pick_sector();
        if s < sd_size / SD_SECTOR {
            let bit = kvr_next(rng) % (SD_SECTOR * 8);
            let a = sd_durp(s * SD_SECTOR + bit / 8, 1);
            store8(a, (load8(a) ^ (1 << (bit % 8))) & 255);
            sd_event(6);
            full = 1;
        }
        f = f - 1;
    }
    return full;
}

// Power loss: applies the fault model to the pending writes, then the
// device restarts with the current image equal to what is durable. Returns
// how many writes were pending.
@total fn sd_crash() -> u64 {
    let rng = bufaddr(sd_rngw);
    let n = sd_n_pend;
    let i = 0;
    while i < SD_NCLASS fuel SD_NCLASS {
        sd_fl[i] = 0;
        i = i + 1;
    }
    i = 0;
    while i < n && i < SD_PEND_MAX fuel SD_PEND_MAX {
        sd_perm[i] = i;
        i = i + 1;
    }
    // Fisher-Yates: the order the cache happened to drain in.
    i = n;
    while i > 1 && i <= SD_PEND_MAX fuel SD_PEND_MAX {
        let j = kvr_next(rng) % i;
        let a = sd_perm[i - 1];
        sd_perm[i - 1] = sd_perm[j];
        sd_perm[j] = a;
        i = i - 1;
    }
    let mis = n;
    if sd_faults == 1 && n != 0 && sd_mis_pct != 0 && kvr_next(rng) % 100 < sd_mis_pct {
        mis = kvr_next(rng) % n;
    }
    i = 0;
    while i < n && i < SD_PEND_MAX fuel SD_PEND_MAX {
        let p = sd_perm[i];
        if p < SD_PEND_MAX {
            sd_outc[p] = sd_drain_one(p, p == mis);
        }
        i = i + 1;
    }
    // Reordering: in issue order, a write landed after one that did not.
    let gap = 0;
    let more = 1;
    i = 0;
    let it = 0;
    while more == 1 && i < n && i < SD_PEND_MAX && it < SD_PEND_MAX fuel SD_PEND_MAX {
        it = it + 1;
        let o = sd_outc[i];
        if gap == 1 && (o & 1) == 1 {
            sd_event(4);
            more = 0;
        } else {
            if (o & 2) == 2 {
                gap = 1;
            }
            i = i + 1;
        }
    }
    let full = mis != n;
    if sd_faults == 1 && sd_rot_pct != 0 && kvr_next(rng) % 100 < sd_rot_pct {
        if sd_rot() == 1 {
            full = 1;
        }
    }
    if sd_dropped == 1 {
        full = 1;
        sd_dropped = 0;
    }
    let sz = sd_size;
    if full == 1 {
        sd_copy(sd_curp(0, sz), sd_durp(0, sz), sz);
    } else {
        // the current image differed from the durable one only where
        // writes were pending
        i = 0;
        while i < n && i < SD_PEND_MAX fuel SD_PEND_MAX {
            let o = sd_p_off[i];
            let l = sd_p_len[i];
            sd_copy(sd_curp(o, l), sd_durp(o, l), l);
            i = i + 1;
        }
    }
    sd_n_pend = 0;
    sd_data_used = 0;
    sd_crashed = 0;
    sd_crash_at = 0;
    return n;
}

// The batched page read (store/uring.tl's ur_get_batch on a real file):
// SD_BPAGE bytes at offs[i] into bufs[i] for each i < n (n-word arrays),
// each exactly what sd_read returns (the current image: read-your-writes,
// the durable image after sd_crash), so the crash DSTs see the same bytes a
// batch reads. A read past the device halts (74), as sd_read does. Returns
// the items not read whole: 0 here.
const SD_BPAGE = 4096;
var sd_batches: u64;
@trusted("p is a raw page address from the caller's bufs word array; sd_get_batch's contract is that every bufs[i] has SD_BPAGE bytes") fn sd_bread(off: u64, p: u64) -> u64 {
    sd_read(off, p, SD_BPAGE);
    return 0;
}

@total @span(offs, n * 8, bufs, n * 8) fn sd_get_batch(offs: u64, bufs: u64, n: u64) -> u64 {
    if n > 4294967296 {
        exit(74);
    }
    sd_batches = wadd(sd_batches, 1);
    let i = 0;
    while i < n fuel 4294967297 {
        sd_bread(load64(offs + i * 8), load64(bufs + i * 8));
        i = i + 1;
    }
    return 0;
}
