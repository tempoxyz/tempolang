// simdisk.tl: a simulated block device for crash-consistency DST.
//
// The device is sd_size bytes of 512-byte sectors held in arena memory as
// two images: sd_dur, what survives a power loss, and sd_cur, what reads
// see (durable bytes plus every buffered write, in order). sd_write(off,
// src, n) takes sector-aligned off and n and buffers the write in a
// volatile cache (a pending list with a copy of the data); sd_fsync()
// makes every buffered write durable, in order; sd_read(off, dst, n) reads
// sd_cur (read-your-writes).
//
// Crash points. Every sd_write and sd_fsync is one disk op (sd_ops); writes
// and fsyncs are also counted apart (sd_writes, sd_fsyncs). Power is lost
// at the first op that reaches one of three targets (0 = unset):
// sd_crash_at (an op number), sd_crash_wr (a write number) or sd_crash_fs
// (an fsync number), so a driver can aim a crash at "the 2nd fsync from
// now" (the end of a checkpoint) as well as at a uniform op. sd_crashed is
// then set, that op and every later write and fsync are dropped (the
// process is dead; the caller's code keeps running but nothing reaches the
// disk). The driver then calls sd_crash(), which applies the fault model
// and resets sd_cur to the durable image.
//
// Fault model (all draws from the seeded RNG sd_rng). Fault classes, the
// index of each in the per-class counters (sd_ev: events, sd_cx: crashes
// that exercised the class, sd_fl: this crash):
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
//   5 lying      the crash hit writes that a lying fsync had acknowledged
//                (sd_lie, a percentage of fsyncs that return success and
//                do nothing). A canary: no store can keep its promise.
//   6 bitrot     with sd_rot_pct per crash, 1..4 random bits flip in
//                durable sectors that were written before (half from the
//                64 most recently written sectors, half from all of them)
//   7 misdir     with sd_mis_pct per crash, one pending write lands whole
//                at a wrong, previously written sector instead of its own
//   8 partial    with sd_partial_pct, the write the crash interrupts got
//                a prefix of its sectors (1..n-1 of n, or its only one)
//                to the device: they land, at their place in the drain
//   9 scatter    the subset kind of torn write
//  10 stale      (driver-aimed, sd_stale) a durable write of n bytes
//                reverts to what it overwrote: a stale but once valid
//                page or superblock at the right address (a lost acked
//                write); needs sd_hist_on, which keeps the old contents of
//                the last SD_HIST overwrites of up to SD_HE bytes
//  11 sbfall     (driver-aimed) the newest superblock is reverted or
//                damaged, so recovery would fall back to an older one
//  12 logrot     (driver-aimed) rot in the newest acknowledged commit
// Classes 10..12 are applied by the driver after sd_crash() through
// sd_stale, sd_flip and sd_note; the store must detect them (or recover
// exactly), never roll back silently.
// Durable sectors not covered by a landed write, a flip or a misdirected
// write never change. Bitrot and misdirected writes damage acknowledged
// data, so a store can only detect them: sd_fl[6] | sd_fl[7] tells the
// driver this crash corrupted media. sd_faults = 0 turns every fault off
// (a clean power cycle: pending writes are lost, nothing else).
//
// When the pending list or its data store fills up (only possible when
// the caller skips fsyncs or the device lies), the oldest writes are
// written back in order, as a real cache evicts dirty blocks.

const SD_SECTOR = 512;
const SD_PEND_MAX = 2048;
const SD_PEND_BYTES = 8388608;
const SD_FUEL = 1073741824;
const SD_PE = 32;
const SD_NCLASS = 13;
const SD_RING = 64;
const SD_HIST = 128;
const SD_HE = 4096;
const SD_HIST1 = 129;

var sd_size: u64;
var sd_dur: u64;
var sd_cur: u64;
var sd_pend: u64;
var sd_data: u64;
var sd_perm: u64;
var sd_outc: u64;
var sd_wmap: u64;
var sd_ring: u64;
var sd_ring_n: u64;
var sd_ev: u64;
var sd_cx: u64;
var sd_fl: u64;
@capacity(SD_PEND_MAX, fatal) var sd_n_pend: u64;
var sd_data_used: u64;
var sd_rng: u64;
var sd_ops: u64;
var sd_writes: u64;
var sd_fsyncs: u64;
var sd_crash_at: u64;
var sd_crash_wr: u64;
var sd_crash_fs: u64;
var sd_crashed: u64;
var sd_faults: u64;
var sd_lie: u64;
var sd_lied_pend: u64;
var sd_rot_pct: u64;
var sd_mis_pct: u64;
var sd_partial_pct: u64;
var sd_n_crashes: u64;
var sd_n_lies: u64;
// kv.tl kv_reader_on's flag (filedisk.tl refuses a reader's writes; no
// simulated disk has a reader).
var sd_ro: u64;
var sd_n_lost: u64;
var sd_n_torn: u64;
var sd_n_garbage: u64;
var sd_dropped: u64;
var sd_n_applied: u64;
var sd_hist_on: u64;
var sd_hist: u64;
var sd_hent: u64;
var sd_hist_n: u64;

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

// filedisk.tl takes program argument i as its file; the simulated disk
// has none.
@total fn sd_use_arg(i: u64) -> u64 {
    return 0;
}

// A fresh, zeroed device of size bytes whose faults follow seed. Fault
// settings (sd_lie, sd_rot_pct, ...) and the class counters persist.
fn sd_init(size: u64, seed: u64) -> u64 {
    if size % SD_SECTOR != 0 {
        exit(71);
    }
    if sd_dur == 0 {
        sd_dur = arena_alloc(size);
        sd_cur = arena_alloc(size);
        sd_wmap = arena_alloc(size / SD_SECTOR + 8);
        sd_pend = arena_alloc(SD_PEND_MAX * SD_PE);
        sd_perm = arena_alloc(SD_PEND_MAX * 8);
        sd_outc = arena_alloc(SD_PEND_MAX * 8);
        sd_data = arena_alloc(SD_PEND_BYTES);
        sd_ring = arena_alloc(SD_RING * 8);
        sd_ev = arena_alloc(SD_NCLASS * 8);
        sd_cx = arena_alloc(SD_NCLASS * 8);
        sd_fl = arena_alloc(SD_NCLASS * 8);
        sd_rng = arena_alloc(8);
        sd_hist = arena_alloc(SD_HIST * SD_HE);
        sd_hent = arena_alloc(SD_HIST * 16);
        sd_size = size;
        sd_faults = 1;
    } else {
        if size != sd_size {
            exit(72);
        }
        sd_zero(sd_dur, size);
        sd_zero(sd_cur, size);
        sd_zero(sd_wmap, size / SD_SECTOR + 8);
    }
    kvr_seed(sd_rng, seed);
    sd_ring_n = 0;
    sd_hist_n = 0;
    sd_n_pend = 0;
    sd_data_used = 0;
    sd_ops = 0;
    sd_writes = 0;
    sd_fsyncs = 0;
    sd_crash_at = 0;
    sd_crash_wr = 0;
    sd_crash_fs = 0;
    sd_crashed = 0;
    sd_lied_pend = 0;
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

fn sd_p_off(i: u64) -> u64 { return load64(sd_pend + i * SD_PE); }
fn sd_p_len(i: u64) -> u64 { return load64(sd_pend + i * SD_PE + 8); }
fn sd_p_dat(i: u64) -> u64 { return load64(sd_pend + i * SD_PE + 16); }
fn sd_p_forced(i: u64) -> u64 { return load64(sd_pend + i * SD_PE + 24); }

fn sd_event(c: u64) -> u64 {
    store64(sd_ev + c * 8, load64(sd_ev + c * 8) + 1);
    store64(sd_fl + c * 8, 1);
    return 0;
}

fn sd_flag(c: u64) -> u64 { return load64(sd_fl + c * 8); }
fn sd_events(c: u64) -> u64 { return load64(sd_ev + c * 8); }
fn sd_crashes_with(c: u64) -> u64 { return load64(sd_cx + c * 8); }

// Keeps what a durable write of n bytes at off is about to overwrite.
fn sd_hist_save(off: u64, n: u64) -> u64 {
    let i = sd_hist_n % SD_HIST;
    store64(sd_hent + i * 16, off);
    store64(sd_hent + i * 16 + 8, n);
    sd_copy(sd_hist + i * SD_HE, sd_dur + off, n);
    sd_hist_n = sd_hist_n + 1;
    return 0;
}

// n bytes of src reach the durable image at off; marks them written.
fn sd_land(off: u64, src: u64, n: u64) -> u64 {
    if sd_hist_on == 1 && n <= SD_HE && load8(sd_wmap + off / SD_SECTOR) == 1 {
        sd_hist_save(off, n);
    }
    sd_copy(sd_dur + off, src, n);
    let s = off / SD_SECTOR;
    while s < (off + n) / SD_SECTOR fuel SD_FUEL {
        store8(sd_wmap + s, 1);
        store64(sd_ring + (sd_ring_n % SD_RING) * 8, s);
        sd_ring_n = sd_ring_n + 1;
        s = s + 1;
    }
    return 0;
}

// Writes every pending write back to the durable image, in order.
fn sd_writeback() -> u64 {
    let i = 0;
    while i < sd_n_pend fuel SD_PEND_MAX {
        sd_land(sd_p_off(i), sd_p_dat(i), sd_p_len(i));
        i = i + 1;
    }
    sd_n_pend = 0;
    sd_data_used = 0;
    sd_lied_pend = 0;
    return 0;
}

fn sd_push(off: u64, src: u64, n: u64, forced: u64) -> u64 {
    if sd_n_pend == SD_PEND_MAX || sd_data_used + n > SD_PEND_BYTES {
        sd_writeback();
    }
    if sd_n_pend == SD_PEND_MAX {
        exit(75);
    }
    let d = sd_data + sd_data_used;
    sd_copy(d, src, n);
    sd_data_used = sd_data_used + n;
    let e = sd_pend + sd_n_pend * SD_PE;
    store64(e, off);
    store64(e + 8, n);
    store64(e + 16, d);
    store64(e + 24, forced);
    sd_n_pend = sd_n_pend + 1;
    return 0;
}

fn sd_write(off: u64, src: u64, n: u64) -> u64 {
    if off % SD_SECTOR != 0 || n % SD_SECTOR != 0 || n == 0 || off + n > sd_size {
        exit(73);
    }
    let was = sd_crashed;
    if sd_tick(0) == 1 {
        if was == 0 && sd_faults == 1 && sd_partial_pct != 0 && kvr_below(sd_rng, 100) < sd_partial_pct {
            // Power failed during this write: a prefix of it got out.
            let nsec = n / SD_SECTOR;
            let k = 1;
            if nsec > 1 {
                k = 1 + kvr_below(sd_rng, nsec - 1);
            }
            sd_push(off, src, k * SD_SECTOR, 1);
        }
        // The dying process still reads what it wrote (its page cache);
        // sd_crash() resets every byte to the durable image.
        sd_copy(sd_cur + off, src, n);
        sd_dropped = 1;
        return 0;
    }
    sd_copy(sd_cur + off, src, n);
    sd_push(off, src, n, 0);
    return 1;
}

fn sd_fsync() -> u64 {
    if sd_tick(1) == 1 {
        return 0;
    }
    if sd_lie != 0 && kvr_below(sd_rng, 100) < sd_lie {
        sd_n_lies = sd_n_lies + 1;
        if sd_n_pend != 0 {
            sd_lied_pend = 1;
        }
        return 1;
    }
    sd_writeback();
    return 1;
}

// filedisk's read hint: the simulated device has no cache to fill.
fn sd_willneed(off: u64, n: u64) -> u64 { return 0; }

fn sd_read(off: u64, dst: u64, n: u64) -> u64 {
    if off + n > sd_size {
        exit(74);
    }
    sd_copy(dst, sd_cur + off, n);
    return n;
}

// A random previously written sector, or sd_size / SD_SECTOR when none.
fn sd_pick_sector() -> u64 {
    let ns = sd_size / SD_SECTOR;
    if sd_ring_n != 0 && kvr_below(sd_rng, 2) == 0 {
        let m = sd_ring_n;
        if m > SD_RING {
            m = SD_RING;
        }
        return load64(sd_ring + ((sd_ring_n - 1 - kvr_below(sd_rng, m)) % SD_RING) * 8);
    }
    let t = 0;
    while t < 64 fuel 65 {
        let s = kvr_below(sd_rng, ns);
        if load8(sd_wmap + s) == 1 {
            return s;
        }
        t = t + 1;
    }
    return ns;
}

// One pending write p lands per the fault model; returns its outcome:
// bit 0 some sector landed, bit 1 it did not land whole.
fn sd_drain_one(p: u64, mis: u64) -> u64 {
    let off = sd_p_off(p);
    let ln = sd_p_len(p);
    let dat = sd_p_dat(p);
    let nsec = ln / SD_SECTOR;
    if mis == 1 {
        // Misdirected: lands whole somewhere it was not meant to go.
        let t = sd_pick_sector() * SD_SECTOR;
        sd_event(7);
        if t != off && t + ln <= sd_size {
            sd_land(t, dat, ln);
        }
        return 2;
    }
    if sd_p_forced(p) == 1 {
        sd_land(off, dat, ln);
        return 1;
    }
    if sd_faults == 0 {
        sd_event(0);
        sd_n_lost = sd_n_lost + 1;
        return 2;
    }
    let r = kvr_below(sd_rng, 100);
    if r < 35 {
        sd_event(0);
        sd_n_lost = sd_n_lost + 1;
        return 2;
    }
    if r < 70 {
        sd_land(off, dat, ln);
        sd_event(1);
        sd_n_applied = sd_n_applied + 1;
        return 1;
    }
    sd_event(2);
    sd_n_torn = sd_n_torn + 1;
    if kvr_below(sd_rng, 2) == 0 {
        let k = kvr_below(sd_rng, nsec);
        if k != 0 {
            sd_land(off, dat, k * SD_SECTOR);
        }
        if kvr_below(sd_rng, 2) == 0 {
            let g = sd_dur + off + k * SD_SECTOR;
            let w = 0;
            while w < SD_SECTOR fuel SD_SECTOR {
                store64(g + w, kvr_next(sd_rng));
                w = w + 8;
            }
            store8(sd_wmap + off / SD_SECTOR + k, 1);
            sd_event(3);
            sd_n_garbage = sd_n_garbage + 1;
            return 3;
        }
        if k != 0 {
            return 3;
        }
        return 2;
    }
    sd_event(9);
    let any = 0;
    let s = 0;
    while s < nsec fuel SD_FUEL {
        if kvr_below(sd_rng, 2) == 0 {
            sd_land(off + s * SD_SECTOR, dat + s * SD_SECTOR, SD_SECTOR);
            any = 1;
        }
        s = s + 1;
    }
    return any | 2;
}

// Power loss: applies the fault model to the pending writes, then the
// device restarts with sd_cur equal to what is durable. Returns how many
// writes were pending.
fn sd_crash() -> u64 {
    let n = sd_n_pend;
    let i = 0;
    while i < SD_NCLASS fuel SD_NCLASS {
        store64(sd_fl + i * 8, 0);
        i = i + 1;
    }
    sd_n_crashes = sd_n_crashes + 1;
    if sd_lied_pend == 1 && n != 0 {
        sd_event(5);
    }
    if sd_faults == 1 {
        i = 0;
        while i < n fuel SD_PEND_MAX {
            if sd_p_forced(i) == 1 {
                sd_event(8);
            }
            i = i + 1;
        }
    }
    i = 0;
    while i < n fuel SD_PEND_MAX {
        store64(sd_perm + i * 8, i);
        i = i + 1;
    }
    // Fisher-Yates: the order the cache happened to drain in.
    i = n;
    while i > 1 fuel SD_PEND_MAX {
        let j = kvr_below(sd_rng, i);
        let a = load64(sd_perm + (i - 1) * 8);
        store64(sd_perm + (i - 1) * 8, load64(sd_perm + j * 8));
        store64(sd_perm + j * 8, a);
        i = i - 1;
    }
    let mis = n;
    if sd_faults == 1 && n != 0 && sd_mis_pct != 0 && kvr_below(sd_rng, 100) < sd_mis_pct {
        mis = kvr_below(sd_rng, n);
    }
    i = 0;
    while i < n fuel SD_PEND_MAX {
        let p = load64(sd_perm + i * 8);
        store64(sd_outc + p * 8, sd_drain_one(p, p == mis));
        i = i + 1;
    }
    // Reordering: in issue order, a write landed after one that did not.
    let gap = 0;
    i = 0;
    while i < n fuel SD_PEND_MAX {
        let o = load64(sd_outc + i * 8);
        if gap == 1 && (o & 1) == 1 {
            sd_event(4);
            break;
        }
        if (o & 2) == 2 {
            gap = 1;
        }
        i = i + 1;
    }
    let full = mis != n;
    if sd_faults == 1 && sd_rot_pct != 0 && kvr_below(sd_rng, 100) < sd_rot_pct {
        let f = 1 + kvr_below(sd_rng, 4);
        while f > 0 fuel 5 {
            let s = sd_pick_sector();
            if s < sd_size / SD_SECTOR {
                let bit = kvr_below(sd_rng, SD_SECTOR * 8);
                let a = sd_dur + s * SD_SECTOR + bit / 8;
                store8(a, load8(a) ^ (1 << (bit % 8)));
                sd_event(6);
                full = 1;
            }
            f = f - 1;
        }
    }
    if sd_dropped == 1 {
        full = 1;
        sd_dropped = 0;
    }
    if full == 1 {
        sd_copy(sd_cur, sd_dur, sd_size);
    } else {
        // sd_cur differed from sd_dur only where writes were pending.
        i = 0;
        while i < n fuel SD_PEND_MAX {
            sd_copy(sd_cur + sd_p_off(i), sd_dur + sd_p_off(i), sd_p_len(i));
            i = i + 1;
        }
    }
    i = 0;
    while i < SD_NCLASS fuel SD_NCLASS {
        store64(sd_cx + i * 8, load64(sd_cx + i * 8) + load64(sd_fl + i * 8));
        i = i + 1;
    }
    sd_n_pend = 0;
    sd_data_used = 0;
    sd_lied_pend = 0;
    sd_crashed = 0;
    sd_clear_targets();
    return n;
}

// Counts a driver-aimed fault of class c as an event and a crash with it.
fn sd_note(c: u64) -> u64 {
    sd_event(c);
    store64(sd_cx + c * 8, load64(sd_cx + c * 8) + 1);
    return 0;
}

// Flips bit (0..7) of byte off on the device (durable and read images).
fn sd_flip(off: u64, bit: u64) -> u64 {
    store8(sd_dur + off, load8(sd_dur + off) ^ (1 << (bit & 7)));
    store8(sd_cur + off, load8(sd_dur + off));
    return 0;
}

// Between crashes (nothing pending): a random kept overwrite of exactly n
// bytes at an offset in [lo, hi) reverts to the old contents (class 10
// when c = 10; the caller passes its own class otherwise). 1 when one did.
fn sd_stale(lo: u64, hi: u64, n: u64, c: u64) -> u64 {
    let m = sd_hist_n;
    if m > SD_HIST {
        m = SD_HIST;
    }
    let cnt = 0;
    let j = 0;
    while j < m fuel SD_HIST1 {
        let i = (sd_hist_n - m + j) % SD_HIST;
        let o = load64(sd_hent + i * 16);
        if load64(sd_hent + i * 16 + 8) == n && o >= lo && o < hi {
            cnt = cnt + 1;
        }
        j = j + 1;
    }
    if cnt == 0 || sd_n_pend != 0 {
        return 0;
    }
    // Half the time one of the 8 newest matches (likelier still live).
    let pick = kvr_below(sd_rng, cnt);
    if cnt > 8 && kvr_below(sd_rng, 2) == 0 {
        pick = cnt - 1 - kvr_below(sd_rng, 8);
    }
    j = 0;
    while j < m fuel SD_HIST1 {
        let i = (sd_hist_n - m + j) % SD_HIST;
        let o = load64(sd_hent + i * 16);
        if load64(sd_hent + i * 16 + 8) == n && o >= lo && o < hi {
            if pick == 0 {
                sd_copy(sd_dur + o, sd_hist + i * SD_HE, n);
                sd_copy(sd_cur + o, sd_hist + i * SD_HE, n);
                store64(sd_hent + i * 16 + 8, 0);
                sd_note(c);
                return 1;
            }
            pick = pick - 1;
        }
        j = j + 1;
    }
    return 0;
}

// 1 when this crash damaged media beyond its pending writes.
fn sd_corrupted() -> u64 {
    return sd_flag(6) | sd_flag(7);
}
// The syncer of filedisk.tl's deferred checkpoint tails: none here (kv.tl
// runs a deferred tail itself when it ends the checkpoint).
@total fn sd_syncer_start() -> u64 { return 0; }
@total fn sd_tail_send(sboff: u64, sb: u64, mkoff: u64, mk: u64) -> u64 { return 0; }
@total fn sd_tail_wait() -> u64 { return 0; }
@total fn sd_sync_send() -> u64 { return 0; }

// The batched page read (store/uring.tl's ur_get_batch on a real file,
// store/filedisk_batch.tl): SD_BPAGE bytes at offs[i] into bufs[i] for
// each i < n (n-word arrays), each exactly what sd_read returns (sd_cur:
// read-your-writes, the durable image after sd_crash), so the crash DSTs
// see the same bytes a batch reads. A read past the device halts (74), as
// sd_read does. Returns the items not read whole: 0 here. Checked
// (@total in this @legacy file), through one @trusted read per item.
const SD_BPAGE = 4096;
var sd_batches: u64;
@trusted("simdisk.tl's sd_read (@legacy): SD_BPAGE bytes at off into the caller's buffer p; sd_get_batch's contract is that every bufs[i] has SD_BPAGE bytes") fn sd_bread(off: u64, p: u64) -> u64 {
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

@legacy;
