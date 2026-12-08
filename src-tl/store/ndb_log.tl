// ndb_log.tl: the durable half of the Nonce precompile's database
// (store/ndb.tl; TL_D3_NDB, docs/engine/ndb.md), prefixes ndbw_ (its WAL),
// ndbc_ (its checkpoint) and ndbf_ (their files' system calls).
//
// The WAL (<state file>.ndbw, a ring of NDB_WRING bytes grown once): per
// finalized block one record, a header of NDB_RH bytes (0 magic, 8 seq,
// 16 block, 24 epoch, 32 ops, 40 padded bytes, 48 flags (1: the precompile
// was destroyed before the ops), 56 the storage root after the block, 120
// checksum of the header's first 120 bytes and the body) and its ops
// (hashed slot, value; NDB_OE bytes each), padded to 4096. The stager
// appends and fdatasyncs it before v2's record of the same block
// (ndbw_log), so the WAL's durable head is v2's or one block past it. A
// record that would pass the ring's end goes to 0; one that would reach
// the live records (from the checkpoint's position on) is refused (the
// caller halts: a checkpoint is overdue).
//
// The checkpoint (<state file>.ndbc0 and .ndbc1, alternating): every
// nonzero (hashed slot, value) at one block after a header (NDB_CH: 0
// magic, 8 generation, 16 block, 24 entries, 32 WAL seq after the block,
// 40 its offset, 48 the storage root at the block, 120 checksum of the
// header's first 120 bytes and the entries), entries first, header last,
// then fdatasync: a merge child writes it at its block M (ndbc_write) and
// the superblock it flips names it (store/v2.tl v2_sb_ndb_set). A load
// (ndbc_load) refuses a file whose generation, block or root is not the
// superblock's.

@deterministic;

// units (docs/ARCHITECTURE.md, "Domain units by default")
unitless ndbw_at "off: a byte position in the WAL ring, kept modulo the ring as a plain count";
unitless ndbw_read "off: a byte position in the WAL ring, kept modulo the ring as a plain count";
unitless ndbw_kill "off: a byte position in the WAL ring, kept modulo the ring as a plain count";
unitless ndbw_log.root32 "the address of the 32-byte storage root, not the root";
unitless ndbc_write.root32 "the address of the 32-byte storage root, not the root";
unitless ndbc_load.root32 "the address of the 32-byte storage root, not the root";

const NDB_RH = 128;                 // a WAL record's header
const NDB_OE = 64;                  // an op: hashed slot, value
const NDB_CH = 128;                 // a checkpoint's header
const NDB_WRING = 2147483648;       // the WAL ring's bytes (ndbw_ring: tests make it smaller)
@range(2147483649) var ndbw_ring: u64;   // the ring's bytes (0: NDB_WRING)
const NDB_BUFB = 268435456;         // one record (NORESERVE)
const NDB_OPS = 4194240;            // ops in one record: (NDB_BUFB - NDB_RH - 4096) / NDB_OE
const NDB_CKB = 4194304;            // a checkpoint's write chunk
const NDBW_MAGIC = 0x3157424E4F4E4C54;
const NDBC_MAGIC = 0x3143424E4F4E4C54;
const NDBF_EINTR = 18446744073709551612;   // -4

// The three files: 0 the WAL, 1 and 2 the checkpoint slots.
var ndbf_fd: [u64; 3];
var ndbf_path: [u8; 4096];
var ndbf_st: [u8; 256];
var ndbw_b: u64;                    // the writer's record buffer (private)
var ndbw_pos: u64;                  // next record's offset
var ndbw_seq: u64;                  // next record's seq
var ndbw_lwo: u64;                  // the live records' first offset (the checkpoint's)
var ndbw_lws: u64;                  // and its seq
@capacity(NDB_OPS, full) var ndbw_nops: u64;   // ops in the record being built
var ndbw_bytes: u64;                // bytes appended (stats)
var ndbw_lsum: u64;                 // the last record's checksum (the next one's chain)
var ndbc_cb: u64;                   // the checkpoint's chunk buffer
var ndbc_sh: u64;                   // shared overflow+status staging for parallel ndbc_load (punched after use)
var ndbc_g0: u64;                   // the last scan's generation at its start
var ndbc_g1: u64;                   // and at its end (NDB_GONE: not reached)

world ndb_log_os { disk: ndbf_open1, ndbf_pread1, ndbf_pwrite1, ndbf_sync1, ndbf_grow1, ndbf_close1, ndbf_dsync1; }

// --- the files -----------------------------------------------------------------------

// open(O_RDWR | O_CREAT | O_CLOEXEC) of ndbf_path (NUL-terminated by
// ndbf_open): the fd, or all ones.
@total fn ndbf_open1() -> u64 {
    let fd = syscall6(2, bufaddr(ndbf_path), 524354, 420, 0, 0, 0);
    if slt(fd, 0) == 1 {
        return 18446744073709551615;
    }
    return fd;
}

@total @span(dst, n) fn ndbf_pread1(fd: u64, dst: u64, n: u64, off: Off) -> u64 {
    return syscall6(17, fd, dst, n, off, 0, 0);
}

@total @span(src, n) fn ndbf_pwrite1(fd: u64, src: u64, n: u64, off: Off) -> u64 {
    return syscall6(18, fd, src, n, off, 0, 0);
}

@total fn ndbf_sync1(fd: u64) -> u64 {
    if syscall6(75, fd, 0, 0, 0, 0, 0) != 0 {
        return 1;
    }
    return 0;
}

// fallocate, else ftruncate, to size bytes: 0, or 1.
@total fn ndbf_grow1(fd: u64, size: u64) -> u64 {
    if syscall6(285, fd, 0, 0, size, 0, 0) != 0 {
        if syscall6(77, fd, size, 0, 0, 0, 0) != 0 {
            return 1;
        }
    }
    return 0;
}

@total fn ndbf_close1(fd: u64) -> u64 {
    syscall6(3, fd, 0, 0, 0, 0, 0);
    return 0;
}

// fsync of the directory ndbf_path names up to its last '/' (cut there,
// "." for a bare name): a file just created keeps its name. 0, or 1.
@total fn ndbf_dsync1() -> u64 {
    let dfd = syscall6(2, bufaddr(ndbf_path), 589824, 0, 0, 0, 0);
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

// File k (0 the WAL, 1 and 2 the checkpoint's slots) of the store at path
// (NUL-terminated within 4096 bytes): opened (created) as path plus
// ".ndbw", ".ndbc0" or ".ndbc1", its directory synced when it was made.
// 0, or 7.
@span(path, 4096) fn ndbf_open(path: u64, k: u64) -> u64 {
    ndbw_bufs();
    if k >= 3 {
        return 7;
    }
    if ndbf_fd[k] != 0 {
        return 0;
    }
    let n = 0;
    while n < 4080 && load8(path + n) != 0 fuel 4080 {
        ndbf_path[n] = load8(path + n);
        n = n + 1;
    }
    if n >= 4080 {
        return 7;
    }
    ndbf_path[n] = '.';
    ndbf_path[n + 1] = 'n';
    ndbf_path[n + 2] = 'd';
    ndbf_path[n + 3] = 'b';
    let e = n + 4;
    if k == 0 {
        ndbf_path[e] = 'w';
        ndbf_path[e + 1] = 0;
    } else {
        ndbf_path[e] = 'c';
        ndbf_path[e + 1] = '0' + (k - 1);
        ndbf_path[e + 2] = 0;
    }
    let fd = ndbf_open1();
    if fd == 18446744073709551615 {
        return 7;
    }
    ndbf_fd[k] = wadd(fd, 1);
    // the directory: the path cut at its last '/'
    let cut = 4096;
    let i = 0;
    while i < n && i < 4080 fuel 4080 {
        if ndbf_path[i] == '/' {
            cut = i;
        }
        i = i + 1;
    }
    if cut == 4096 {
        ndbf_path[0] = '.';
        ndbf_path[1] = 0;
    } else if cut == 0 {
        ndbf_path[1] = 0;
    } else if cut < 4080 {
        ndbf_path[cut] = 0;
    }
    if ndbf_dsync1() != 0 {
        return 7;
    }
    return 0;
}

@total fn ndbf_fdk(k: u64) -> u64 {
    if k >= 3 || ndbf_fd[k] == 0 {
        return 18446744073709551615;
    }
    return wsub(ndbf_fd[k], 1);
}

@span(dst, n) fn ndbf_read(k: u64, off: Off, dst: u64, n: u64) -> u64 {
    let fd = ndbf_fdk(k);
    if fd == 18446744073709551615 {
        return 1;
    }
    let got = 0;
    let t = 0;
    while got < n && t < 1048576 fuel 1048576 {
        t = t + 1;
        let room = n - got;
        let r = ndbf_pread1(fd, mpt_sl(dst, n, got, room), room, wadd(off, got));
        if r == NDBF_EINTR {
            r = 0;
        } else if r == 0 || slt(r, 0) == 1 || r > room {
            return 1;
        }
        got = got + r;
    }
    if got != n {
        return 1;
    }
    return 0;
}

@span(src, n) fn ndbf_write(k: u64, off: Off, src: u64, n: u64) -> u64 {
    let fd = ndbf_fdk(k);
    if fd == 18446744073709551615 {
        return 1;
    }
    let put = 0;
    let t = 0;
    while put < n && t < 1048576 fuel 1048576 {
        t = t + 1;
        let room = n - put;
        let r = ndbf_pwrite1(fd, mpt_sl(src, n, put, room), room, wadd(off, put));
        if r == NDBF_EINTR {
            r = 0;
        } else if r == 0 || slt(r, 0) == 1 || r > room {
            return 1;
        }
        put = put + r;
    }
    if put != n {
        return 1;
    }
    return 0;
}

@total fn ndbf_sync(k: u64) -> u64 {
    let fd = ndbf_fdk(k);
    if fd == 18446744073709551615 {
        return 1;
    }
    return ndbf_sync1(fd);
}

// A checksum of n bytes at p (n a multiple of 8), from s.
@span(p, n) fn ndb_sum(s0: u64, p: u64, n: u64) -> u64 {
    let s = s0;
    let w = n / 8;
    let i = 0;
    while i < w fuel 536870912 {
        s = wmul(s ^ pf_r64(p, n, 8 * i), 0x100000001B3) ^ (s >> 29);
        i = i + 1;
    }
    return s;
}

// --- the WAL -------------------------------------------------------------------------

// The buffers, once (ndbw_open and ndbc_open call it).
fn ndbw_bufs() -> u64 {
    if ndbw_b == 0 {
        ndbw_b = mpt_block(NDB_BUFB, 1);
    }
    if ndbc_cb == 0 {
        ndbc_cb = mpt_block(NDB_CKB, 1);
    }
    if ndbc_sh == 0 {
        ndbc_sh = os_shm(NDBC_SHB, 0, R3S_HALT);
    }
    return 0;
}

// Tests: the ring's bytes (a multiple of 4096, at most NDB_WRING), before
// ndbw_open.
@total fn ndbw_config_ring(n: u64) -> u64 {
    if n >= 4096 && n <= NDB_WRING {
        ndbw_ring = n / 4096 * 4096;
    }
    return 0;
}

@total fn ndbw_ringb() -> u64 {
    if ndbw_ring == 0 {
        return NDB_WRING;
    }
    return ndbw_ring;
}

// The WAL of the store at path opened, its ring grown: 0, or 7.
@span(path, 4096) fn ndbw_open(path: u64) -> u64 {
    ndbw_bufs();
    if ndbf_open(path, 0) != 0 {
        return 7;
    }
    if ndbw_ring == 0 || ndbw_ring > NDB_WRING {
        ndbw_ring = NDB_WRING;
    }
    if ndbf_grow1(ndbf_fdk(0), ndbw_ring) != 0 {
        return 7;
    }
    return 0;
}

// The writer's position: the next record at off with seq, the live
// records from (lws, lwo) (the checkpoint's).
fn ndbw_at(seq: u64, off: u64, lws: u64, lwo: u64) -> u64 {
    ndbw_seq = seq;
    ndbw_pos = off;
    ndbw_lws = lws;
    ndbw_lwo = lwo;
    return 0;
}

@total fn ndbw_stat(k: u64) -> u64 {
    if k == 0 {
        return ndbw_seq;
    }
    if k == 3 {
        return ndbw_lsum;
    }
    if k == 1 {
        return ndbw_pos;
    }
    if k == 2 {
        return ndbw_bytes;
    }
    return 0;
}

// A record begun (its ops then added with ndbw_op).
fn ndbw_begin() -> u64 {
    ndbw_nops = 0;
    return 0;
}

@must @span(hs, 32, v32, 32) fn ndbw_op(hs: u64, v32: u64) -> u64 {
    if ndbw_nops == NDB_OPS || ndbw_b == 0 {
        return 1;
    }
    let o = NDB_RH + ndbw_nops * NDB_OE;
    std_bytes_cp32(mpt_sl(ndbw_b, NDB_BUFB, o, 32), hs);
    std_bytes_cp32(mpt_sl(ndbw_b, NDB_BUFB, o + 32, 32), v32);
    ndbw_nops = ndbw_nops + 1;
    return 0;
}

// 1 when [at, at + n) holds a live record: one from the checkpoint's
// position (ndbw_lwo) up to the write position (ndbw_pos), in ring order.
@total fn ndbw_hits(at: u64, n: u64) -> u64 {
    let lo = ndbw_lwo;
    let hi = ndbw_pos;
    if ndbw_lws == ndbw_seq {
        return 0;
    }
    if lo == hi {
        // live records and the write position at their start: the ring is
        // full
        return 1;
    }
    let end = wadd(at, n);
    if lo < hi {
        // live [lo, hi): a write at or past hi, or wrapped below lo, is free
        if at >= hi || end <= lo {
            return 0;
        }
        return 1;
    }
    // live [lo, ring end) and [0, hi)
    if at >= hi && end <= lo {
        return 0;
    }
    return 1;
}

// The record of block (epoch e, flags, the storage root after it) with
// the ops added since ndbw_begin, appended at the write position and
// fdatasynced: 0, or 1 (a write or the sync failed), or 2 (the ring has no
// room before the checkpoint's position: a checkpoint is overdue).
@span(root32, 32) fn ndbw_log(block: u64, e: u64, flags: u64, root32: u64) -> u64 {
    if ndbw_b == 0 {
        return 1;
    }
    let body = ndbw_nops * NDB_OE;
    let tot = wadd(NDB_RH + body, 4095) / 4096 * 4096;
    if tot > NDB_BUFB || tot > ndbw_ring {
        return 2;
    }
    let at = ndbw_pos;
    if wadd(at, tot) > ndbw_ring {
        at = 0;
    }
    if ndbw_hits(at, tot) == 1 {
        return 2;
    }
    let h = mpt_sl(ndbw_b, NDB_BUFB, 0, NDB_RH);
    pf_zero(h, NDB_RH);
    pf_w64(h, NDB_RH, 0, NDBW_MAGIC);
    pf_w64(h, NDB_RH, 8, ndbw_seq);
    pf_w64(h, NDB_RH, 16, block);
    pf_w64(h, NDB_RH, 24, e);
    pf_w64(h, NDB_RH, 32, ndbw_nops);
    pf_w64(h, NDB_RH, 40, tot);
    pf_w64(h, NDB_RH, 48, flags);
    std_bytes_cp32(mpt_sl(h, NDB_RH, 56, 32), root32);
    // the chain: the record before this one's checksum (0 after a fresh
    // WAL), so a replay never takes a record a lost block left on the ring
    pf_w64(h, NDB_RH, 96, ndbw_lsum);
    let pad = wsub(tot, NDB_RH + body);
    pf_zero(mpt_sl(ndbw_b, NDB_BUFB, NDB_RH + body, pad), pad);
    let s = ndb_sum(0x6A09E667F3BCC909, h, 120);
    s = ndb_sum(s, mpt_sl(ndbw_b, NDB_BUFB, NDB_RH, body), body);
    pf_w64(h, NDB_RH, 120, s);
    if ndbf_write(0, at, mpt_sl(ndbw_b, NDB_BUFB, 0, tot), tot) != 0 {
        return 1;
    }
    if ndbf_sync(0) != 0 {
        return 1;
    }
    ndbw_pos = wadd(at, tot);
    ndbw_seq = wadd(ndbw_seq, 1);
    ndbw_bytes = wadd(ndbw_bytes, tot);
    ndbw_lsum = s;
    return 0;
}

// The record at off with seq, chained to the record whose checksum is
// prev, into the buffer, checked: its padded bytes (ndbw_rsum its
// checksum), or 0 when none is whole there.
var ndbw_rsum: u64;
fn ndbw_read(off: u64, seq: u64, prev: u64) -> u64 {
    if ndbw_b == 0 {
        return 0;
    }
    if ndbw_ring < NDB_RH || off > ndbw_ring - NDB_RH {
        return 0;
    }
    let h = mpt_sl(ndbw_b, NDB_BUFB, 0, NDB_RH);
    if ndbf_read(0, off, h, NDB_RH) != 0 {
        return 0;
    }
    let n = pf_r64(h, NDB_RH, 32);
    let tot = pf_r64(h, NDB_RH, 40);
    if pf_r64(h, NDB_RH, 0) != NDBW_MAGIC || pf_r64(h, NDB_RH, 8) != seq || pf_r64(h, NDB_RH, 96) != prev || n > NDB_OPS || tot > NDB_BUFB || tot < NDB_RH || wadd(off, tot) > ndbw_ring {
        return 0;
    }
    let body = n * NDB_OE;
    if NDB_RH + body > tot {
        return 0;
    }
    if ndbf_read(0, off + NDB_RH, mpt_sl(ndbw_b, NDB_BUFB, NDB_RH, body), body) != 0 {
        return 0;
    }
    let s = ndb_sum(0x6A09E667F3BCC909, h, 120);
    s = ndb_sum(s, mpt_sl(ndbw_b, NDB_BUFB, NDB_RH, body), body);
    if s != pf_r64(h, NDB_RH, 120) {
        return 0;
    }
    ndbw_rsum = s;
    return tot;
}

// Replay from the checkpoint's position (seq, off) to the record of v2's
// block upto: the whole records in order are found first (the first that
// is not whole ends them), then every one up to the last whose block is
// upto is applied to the table (store/ndb.tl ndb_put at its epoch,
// ndb_publish); records past it (a block NDB logged that v2 did not) are
// dropped, and none is applied when no record names upto (v2's block is the
// checkpoint's). The removals each record makes due are reaped after it
// (store/ndb.tl ndb_reap), as the stager did. Block numbers are compared for equality only (a test
// chain's need not grow). The writer's position is set after the last
// applied record. Returns the number applied; ndbw_lastb the last block,
// ndbw_rerr Yes when a record could not be applied (the table full).
var ndbw_lastb: u64;
// whether the replay met a record it could not apply (the table full)
machine NdbwRerr {
    No, Yes;
    * -> No;
    * -> Yes;
}
var ndbw_rerr: NdbwRerr;
fn ndbw_replay(seq0: u64, off0: u64, prev0: u64, upto: u64) -> u64 {
    ndbw_lastb = 0;
    ndbw_rerr = NdbwRerr.No;
    // pass 1: the whole records, and the last that names upto
    let seq = seq0;
    let off = off0;
    let prev = prev0;
    let n = 0;
    let want = 0;
    while n < 4294967296 && ndbw_b != 0 fuel 4294967296 {
        let tot = ndbw_read(off, seq, prev);
        if tot == 0 && off != 0 {
            tot = ndbw_read(0, seq, prev);
            if tot != 0 {
                off = 0;
            }
        }
        if tot == 0 || ndbw_b == 0 {
            break;
        }
        n = n + 1;
        if pf_r64(ndbw_b, NDB_BUFB, 16) == upto {
            want = n;
        }
        prev = ndbw_rsum;
        off = wadd(off, tot);
        seq = wadd(seq, 1);
    }
    // pass 2: the first want of them applied
    seq = seq0;
    off = off0;
    prev = prev0;
    let k = 0;
    while k < want && ndbw_b != 0 fuel 4294967296 {
        let tot = ndbw_read(off, seq, prev);
        if tot == 0 && off != 0 {
            tot = ndbw_read(0, seq, prev);
            if tot != 0 {
                off = 0;
            }
        }
        if tot == 0 || ndbw_b == 0 {
            ndbw_rerr = NdbwRerr.Yes;
            break;
        }
        let h = mpt_sl(ndbw_b, NDB_BUFB, 0, NDB_RH);
        let blk = pf_r64(h, NDB_RH, 16);
        let e = pf_r64(h, NDB_RH, 24);
        let m = pf_r64(h, NDB_RH, 32);
        if (pf_r64(h, NDB_RH, 48) & 1) != 0 {
            if ndb_wipe(e) != 0 {
                ndbw_rerr = NdbwRerr.Yes;
                break;
            }
        }
        let i = 0;
        while i < m && i < NDB_OPS && ndbw_b != 0 fuel 4194240 {
            let o = NDB_RH + i * NDB_OE;
            if ndb_put(mpt_sl(ndbw_b, NDB_BUFB, o, 32), mpt_sl(ndbw_b, NDB_BUFB, o + 32, 32), e) != 0 {
                ndbw_rerr = NdbwRerr.Yes;
                break;
            }
            i = i + 1;
        }
        if ndbw_rerr != NdbwRerr.No || ndbw_b == 0 {
            break;
        }
        ndb_publish(e, blk, mpt_sl(ndbw_b, NDB_BUFB, 56, 32));
        if ndb_reap(e) != 0 {
            ndbw_rerr = NdbwRerr.Yes;
            break;
        }
        ndbw_lastb = blk;
        prev = ndbw_rsum;
        off = wadd(off, tot);
        seq = wadd(seq, 1);
        k = k + 1;
    }
    ndbw_seq = seq;
    ndbw_pos = off;
    ndbw_lws = seq0;
    ndbw_lwo = off0;
    ndbw_lsum = prev;
    // the first record not applied (a block v2 does not hold) made unreadable
    // on the ring, so no later replay takes it after a wrap
    if ndbw_kill(off) != 0 {
        ndbw_rerr = NdbwRerr.Yes;
    }
    return k;
}

// The chain's start: s the checksum the next record names (0 for a
// fresh WAL).
@total fn ndbw_chain(s: u64) -> u64 {
    ndbw_lsum = s;
    return 0;
}

// The record header at off zeroed and synced: 0, or 1 when the write failed.
var ndbw_z: [u8; 128];
fn ndbw_kill(off: u64) -> u64 {
    if ndbw_ring < NDB_RH || off > ndbw_ring - NDB_RH {
        return 0;
    }
    if ndbf_write(0, off, bufaddr(ndbw_z), NDB_RH) != 0 {
        return 1;
    }
    return ndbf_sync(0);
}

// --- the checkpoint ------------------------------------------------------------------

// The table as of epoch e (block, its root, the WAL's position after it)
// into checkpoint slot k (1 or 2) as generation gen: entries first, the
// header last, then fdatasync. 0, 1 (a write or the sync failed), or 2 (a
// version it needed was gone: the writer ran too far ahead; or the table's
// generation moved during the scan: a reap moved cells, so one may have
// been missed; nothing is named by it). Its caller marks the scan
// (store/ndb.tl ndb_scan_set) so reaps wait while it runs.
@span(root32, 32) fn ndbc_write(k: u64, gen: u64, block: u64, e: u64, root32: u64, wseq: u64, woff: u64, wsum: u64) -> u64 {
    if k < 1 || k > 2 || ndbc_cb == 0 {
        return 1;
    }
    ndbc_g0 = NDB_GONE;
    ndbc_g1 = NDB_GONE;
    let g0 = ndb_gen_wait();
    if g0 == NDB_GONE {
        return 2;
    }
    let s = 0x6A09E667F3BCC909;
    let off = NDB_CH;
    let fill = 0;
    let cnt = 0;
    let i = 0;
    let nc = ndb_nc();
    while i < nc && i < NDB_NC fuel 16777216 {
        let r = ndb_cell_at(i, e, mpt_sl(ndbc_cb, NDB_CKB, fill, 32), mpt_sl(ndbc_cb, NDB_CKB, wadd(fill, 32), 32));
        if r == 2 {
            return 2;
        }
        if r == 1 {
            fill = wadd(fill, NDB_OE);
            cnt = wadd(cnt, 1);
            if fill == NDB_CKB {
                s = ndb_sum(s, ndbc_cb, NDB_CKB);
                if ndbf_write(k, off, ndbc_cb, NDB_CKB) != 0 {
                    return 1;
                }
                off = wadd(off, NDB_CKB);
                fill = 0;
            }
        }
        i = i + 1;
    }
    if fill > NDB_CKB {
        return 1;
    }
    if fill > 0 {
        let fl = fill;
        let tl = mpt_sl(ndbc_cb, NDB_CKB, 0, fl);
        s = ndb_sum(s, tl, fl);
        if ndbf_write(k, off, tl, fl) != 0 {
            return 1;
        }
    }
    xo_fence();
    ndbc_g0 = g0;
    ndbc_g1 = ndb_gen();
    if ndbc_g1 != g0 && ndb_canary != 4 {
        return 2;
    }
    let h = bufaddr(ndbc_h);
    pf_zero(h, NDB_CH);
    pf_w64(h, NDB_CH, 0, NDBC_MAGIC);
    pf_w64(h, NDB_CH, 8, gen);
    pf_w64(h, NDB_CH, 16, block);
    pf_w64(h, NDB_CH, 24, cnt);
    pf_w64(h, NDB_CH, 32, wseq);
    pf_w64(h, NDB_CH, 40, woff);
    pf_w64(h, NDB_CH, 80, wsum);
    std_bytes_cp32(mpt_sl(h, NDB_CH, 48, 32), root32);
    // the header's sum covers its first 120 bytes after the entries'
    let hs = ndb_sum(s, h, 120);
    pf_w64(h, NDB_CH, 120, hs);
    if ndbf_sync(k) != 0 {
        return 1;
    }
    if ndbf_write(k, 0, h, NDB_CH) != 0 {
        return 1;
    }
    if ndbf_sync(k) != 0 {
        return 1;
    }
    return 0;
}
var ndbc_h: [u8; 128];
var ndbc_pids: [u64; 16];
const NDBC_OVCAP = 1024;
const NDBC_SHB = 1052672;          // 4096 header + 16 * 1024 * 64 overflow

// Checkpoint slot k (1 or 2) loaded into the cleared table at epoch e:
// refused unless its generation, block and root are gen, block and
// root32 (the superblock's) and its entries sum to its header's. 0, or 4
// (refused), or 1 (a read failed). ndbc_wseq / ndbc_woff: the WAL's
// position it names.
var ndbc_wseq: u64;
var ndbc_woff: u64;
var ndbc_wsum: u64;                 // the checksum of the WAL record before ndbc_woff (its chain)
@span(root32, 32) fn ndbc_load(k: u64, gen: u64, block: u64, root32: u64, e: u64) -> u64 {
    if k < 1 || k > 2 {
        return 1;
    }
    let h = bufaddr(ndbc_h);
    if ndbf_read(k, 0, h, NDB_CH) != 0 {
        return 1;
    }
    if pf_r64(h, NDB_CH, 0) != NDBC_MAGIC || pf_r64(h, NDB_CH, 8) != gen || pf_r64(h, NDB_CH, 16) != block || pf_cmp(mpt_sl(h, NDB_CH, 48, 32), root32) != 1 {
        return 4;
    }
    let cnt = pf_r64(h, NDB_CH, 24);
    if cnt > ndb_max() {
        return 4;
    }
    if ndb_clear() != 0 || ndbc_cb == 0 {
        return 1;
    }
    let s = 0x6A09E667F3BCC909;
    let left = cnt * NDB_OE;
    let off = NDB_CH;
    let chunks = (left + NDB_CKB - 1) / NDB_CKB;
    let nc = ndb_nc();
    if cnt >= 65536 && nc >= 65536 && (nc % 16) == 0 && ndbc_sh != 0 {
        let nw = 16;
        let part = nc / nw;
        let sh = mpt_sl(ndbc_sh, NDBC_SHB, 0, NDBC_SHB);
        pf_zero(mpt_sl(sh, NDBC_SHB, 0, 4096), 4096);
        let ppid = r3s_getpid();
        let wi = 0;
        let forked = 0;
        while wi < 16 fuel 16 {
            let pid = r3s_fork();
            if pid == 0 {
                r3s_pdeath(ppid);
                let lo = wmul(wi, part);
                let hi = wadd(lo, part);
                let wlive = 0;
                let wnz = 0;
                let wov = 0;
                let wrc = 0;
                let wleft = left;
                let woff = NDB_CH;
                let wci = 0;
                while wci < chunks && wci < 256 && wrc == 0 fuel 256 {
                    wci = wci + 1;
                    let wn0 = wleft;
                    if wn0 > NDB_CKB {
                        wn0 = NDB_CKB;
                    }
                    let wn = wn0;
                    let wcs = mpt_sl(ndbc_cb, NDB_CKB, 0, wn);
                    if ndbf_read(k, woff, wcs, wn) != 0 {
                        wrc = 1;
                        break;
                    }
                    let wm = wn / NDB_OE;
                    let wq = 0;
                    while wq < wm && wq < 65536 fuel 65536 {
                        let hs = mpt_sl(ndbc_cb, NDB_CKB, wq * NDB_OE, 32);
                        let hm = ndb_home(hs);
                        if hm >= lo && hm < hi {
                            let val = mpt_sl(ndbc_cb, NDB_CKB, wq * NDB_OE + 32, 32);
                            let pr = ndb_bulk_put_part(hs, val, e, lo, hi);
                            if pr == 0 {
                                wlive = wadd(wlive, 1);
                                if v3t_zero(val) == 0 {
                                    wnz = wadd(wnz, 1);
                                }
                            } else if pr == 1 && wov < NDBC_OVCAP {
                                let dst_o = wadd(4096, wmul(wadd(wmul(wi, NDBC_OVCAP), wov), NDB_OE));
                                std_bytes_cp32(mpt_sl(sh, NDBC_SHB, dst_o, 32), hs);
                                std_bytes_cp32(mpt_sl(sh, NDBC_SHB, wadd(dst_o, 32), 32), val);
                                wov = wadd(wov, 1);
                            } else {
                                wrc = 2;
                                break;
                            }
                        }
                        wq = wq + 1;
                    }
                    woff = wadd(woff, wn);
                    wleft = wsub(wleft, wn);
                }
                if wrc != 0 {
                    pf_w64(sh, NDBC_SHB, wadd(wmul(wi, 32), 24), wrc);
                } else {
                    xo_fence();
                    pf_w64(sh, NDBC_SHB, wmul(wi, 32), wlive);
                    pf_w64(sh, NDBC_SHB, wadd(wmul(wi, 32), 8), wnz);
                    pf_w64(sh, NDBC_SHB, wadd(wmul(wi, 32), 16), wov);
                }
                r3s_exit(wrc);
            }
            if slt(pid, 0) == 1 {
                break;
            }
            ndbc_pids[wi] = pid;
            forked = wadd(forked, 1);
            wi = wi + 1;
        }
        // Parent overlaps full checksum scan while workers populate ndb_t
        let rerr = 0;
        if forked == nw {
            let pci = 0;
            while pci < chunks && pci < 256 fuel 256 {
                pci = pci + 1;
                let pn0 = left;
                if pn0 > NDB_CKB {
                    pn0 = NDB_CKB;
                }
                let pn = pn0;
                let pcs = mpt_sl(ndbc_cb, NDB_CKB, 0, pn);
                if ndbf_read(k, off, pcs, pn) != 0 {
                    rerr = 1;
                    break;
                }
                s = ndb_sum(s, pcs, pn);
                off = wadd(off, pn);
                left = wsub(left, pn);
            }
        } else {
            rerr = 1;
        }
        let werr = 0;
        let ri = 0;
        while ri < forked && ri < 16 fuel 16 {
            let wt = 0;
            let got = 0;
            while wt < 1000000 && got == 0 fuel 1000000 {
                wt = wt + 1;
                let rr = r3s_reap(ndbc_pids[ri], 0);
                if rr == ndbc_pids[ri] {
                    got = 1;
                    if r3s_wstatus() != 0 {
                        werr = 1;
                    }
                } else if rr != 18446744073709551612 {
                    got = 1;
                    werr = 1;
                }
            }
            if pf_r64(sh, NDBC_SHB, wadd(wmul(ri, 32), 24)) != 0 {
                werr = 1;
            }
            ri = ri + 1;
        }
        if rerr != 0 || werr != 0 {
            os_punch(sh, NDBC_SHB);
            ndb_touched = NdbTouched.Dirty;
            ndb_clear();
            return 1;
        }
        if ndb_sum(s, h, 120) != pf_r64(h, NDB_CH, 120) {
            os_punch(sh, NDBC_SHB);
            ndb_touched = NdbTouched.Dirty;
            ndb_clear();
            return 4;
        }
        let tlive = 0;
        let tnz = 0;
        let ai = 0;
        while ai < nw fuel 16 {
            tlive = wadd(tlive, pf_r64(sh, NDBC_SHB, wmul(ai, 32)));
            tnz = wadd(tnz, pf_r64(sh, NDBC_SHB, wadd(wmul(ai, 32), 8)));
            ai = ai + 1;
        }
        ndb_bulk_finish(tlive, tnz);
        let oi = 0;
        while oi < nw fuel 16 {
            let nov = pf_r64(sh, NDBC_SHB, wadd(wmul(oi, 32), 16));
            let oj = 0;
            while oj < nov && oj < 1024 fuel 1024 {
                let src_o = wadd(4096, wmul(wadd(wmul(oi, NDBC_OVCAP), oj), NDB_OE));
                if ndb_put(mpt_sl(sh, NDBC_SHB, src_o, 32), mpt_sl(sh, NDBC_SHB, wadd(src_o, 32), 32), e) != 0 {
                    os_punch(sh, NDBC_SHB);
                    ndb_clear();
                    return 1;
                }
                oj = oj + 1;
            }
            oi = oi + 1;
        }
        os_punch(sh, NDBC_SHB);
    } else {
        let ci = 0;
        while ci < chunks && ci < 256 fuel 256 {
            ci = ci + 1;
            let n0 = left;
            if n0 > NDB_CKB {
                n0 = NDB_CKB;
            }
            let n = n0;
            let cs = mpt_sl(ndbc_cb, NDB_CKB, 0, n);
            if ndbf_read(k, off, cs, n) != 0 {
                return 1;
            }
            s = ndb_sum(s, cs, n);
            let m = n / NDB_OE;
            let q = 0;
            while q < m && q < 65536 fuel 65536 {
                if ndb_put(mpt_sl(ndbc_cb, NDB_CKB, q * NDB_OE, 32), mpt_sl(ndbc_cb, NDB_CKB, q * NDB_OE + 32, 32), e) != 0 {
                    return 1;
                }
                q = q + 1;
            }
            off = wadd(off, n);
            left = wsub(left, n);
        }
        if ndb_sum(s, h, 120) != pf_r64(h, NDB_CH, 120) {
            return 4;
        }
    }
    ndb_publish(e, block, root32);
    ndbc_wseq = pf_r64(h, NDB_CH, 32);
    ndbc_woff = pf_r64(h, NDB_CH, 40);
    ndbc_wsum = pf_r64(h, NDB_CH, 80);
    return 0;
}
