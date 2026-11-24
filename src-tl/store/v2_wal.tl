// v2_wal.tl: datadir v2's logical write-ahead log and the finalize path
// (docs/DISK_NODE.md 5, M2), prefix v2w_ (the Blk session's steps v2b_).
// A finalized block is durable once its logical record is in wal.v2 (the
// sorted dirty list after its root, not pages): v2_finalize roots the
// staged batch, appends the record, fdatasyncs it, then keeps the batch as
// a delta layer (store/v2_delta.tl) that reads see over the pages. The
// merger (store/v2_merge.tl) writes the layers into pages copy-on-write
// every v2w_k blocks (or past v2w_budget layer bytes, or half the ring) and
// flips the superblock, which then names the WAL position after them.
//
// The ring: wal.v2 (store/v2_wal_file.tl) or the simulated device's tail
// (store/v2_wal_sim.tl), records 512-byte aligned. A record:
//   header (V2W_HDR): 0 magic | 8 WAL id | 16 seq | 24 block | 32 bytes
//   (header and body, padded) | 40 na | 48 ns | 56 nc | 64 parent root |
//   96 root | 128 metan | 136 body bytes | 504 checksum of the header's
//   first 504 bytes and the body
//   body: na accounts (V2W_AE: the staged account's first 176 bytes:
//   address, haddr, op, nonce, balance, code hash, cc), ns slots (V2W_SE:
//   the owner's index among the accounts | hslot | value | raw), nc codes
//   (hash | len, then the bytes padded to 8), the meta (256 bytes).
// A record is written at the write position, or at 0 when it would pass
// the end of the ring's first half, and again at the same offset in the
// second half (as v1's mirrored log: a copy that rots after its
// acknowledgment is read from the other, so recovery never takes a
// damaged acknowledged record for the torn end of the log); records [low
// water, write position) are the live ones.
//
// Recovery (v2w_open after store/v2.tl's v2_open): from the superblock's
// low water (v2_wal_lw) and its seq (v2_wal_seq), every record whose id,
// seq (one more than the last), checksum and parent root are right is
// staged, rooted, checked against its root and kept as a layer; the first
// that is not ends the log (at its offset, then at 0 for a wrapped ring).
// It yields a prefix of the acknowledged blocks, and the block in flight
// when its record was whole.
//
// Canaries (tests/store/v2_dst.sh, each must be caught): v2w_canary 1 no
// fdatasync before the acknowledgment, 2 the replay drops wipes, 3 the
// merge leaves the low water where it was, 4 the merge skips the fsync of
// the pages before the superblock.

const V2W_MAGIC = 0x314C41573256544C;
const V2W_HDR = 512;
const V2W_AE = 176;
const V2W_SE = 104;
const V2W_BUFB = 1073741824;      // one record (NORESERVE)
const V2W_MAPB = 1048576;         // V2_SACAP u32: a record's account -> staged id
const V2W_RING = 1073741824;      // a new wal.v2

session Blk {
    -> Built by v2b_built;
    Built -> Rooted by v2b_root;
    Rooted -> Logged by v2b_log;
    Rooted -> Durable by v2b_replayed;
    Rooted -> by v2b_drop;
    Logged -> Durable by v2b_sync;
    Durable -> Applied by v2b_apply;
}

var v2w_ready: u64;
var v2w_on: u64;                  // 1: a WAL is open (v2w_open)
var v2w_buf: u64;                 // V2W_BUFB
var v2w_map: u64;                 // V2W_MAPB
var v2w_size: u64;                // ring bytes
var v2w_pos: u64;                 // the write position
var v2w_seq: u64;                 // the next record's seq
var v2w_k: u64;                   // merge every k blocks (0: 32)
var v2w_budget: u64;              // merge past these layer bytes (0: 2 GiB)
var v2w_ring: u64;                // bytes of a new ring (0: V2W_RING)
var v2w_rc: u64;
var v2w_block: u64;               // the block the open Blk steps are for
var v2w_canary: u64;
var v2w_root: [u8; 32];
var v2w_path: [u8; 4096];
var v2w_hdr: [u8; 512];
// counters
var v2w_records: u64;
var v2w_bytes: u64;
var v2w_replayed: u64;
var v2w_syncs: u64;

@once fn v2w_init() -> u64 {
    if v2w_ready == 1 {
        return 0;
    }
    v2w_buf = mpt_block(V2W_BUFB, 1);
    v2w_map = mpt_block(V2W_MAPB, 1);
    v2w_ready = 1;
    return 0;
}

// Merge every k blocks, past budget layer bytes; a new ring of ring bytes
// (0 keeps a default; before open).
@total fn v2w_config(k: u64, budget: u64, ring: u64) -> u64 {
    v2w_k = k;
    v2w_budget = budget;
    v2w_ring = ring / 512 * 512;
    return 0;
}

@total fn v2w_kk() -> u64 {
    if v2w_k == 0 {
        return 32;
    }
    return v2w_k;
}

@total fn v2w_bud() -> u64 {
    if v2w_budget == 0 {
        return 2147483648;
    }
    return v2w_budget;
}

@span(return, n) fn v2w_at(off: u64, n: u64) -> u64 {
    if v2w_buf == 0 || off > V2W_BUFB || n > V2W_BUFB - off {
        exit(V2_HALT);
    }
    return mpt_sl(v2w_buf, V2W_BUFB, off, n);
}

// A word checksum of n bytes (a multiple of 8) of the record buffer at
// off, chained from s.
fn v2w_sum(s: u64, off: u64, n: u64) -> u64 {
    let p = v2w_at(off, n);
    let x = s;
    let i = 0;
    while i + 8 <= n && i < V2W_BUFB fuel 134217728 {
        x = wmul(x ^ pf_r64(p, n, i), 0x9E3779B97F4A7C15);
        x = x ^ (x >> 29);
        i = i + 8;
    }
    return x;
}

// The live ring bytes: [low water, write position).
@total fn v2w_live() -> u64 {
    if v2w_pos >= v2_wal_lw {
        return v2w_pos - v2_wal_lw;
    }
    return wsub(wadd(v2w_size, v2w_pos), v2_wal_lw);
}

// --- the record -----------------------------------------------------------------

// The rooted staged batch as a record in v2w_buf for block (seq v2w_seq,
// parent root the committed one): its padded length, or 0 when it does
// not fit the buffer.
fn v2w_encode(block: u64) -> u64 {
    let na = v2_nsa;
    let ns = v2_nso;
    let nc = v2_ncs;
    let o = V2W_HDR;
    let q = 0;
    while q < na && q < V2_SACAP fuel V2_SACAP {
        if o > V2W_BUFB - V2W_AE {
            return 0;
        }
        let a = v2_sap(v2_u32(0, V2_SSCAP + q));
        rlp_copy_from(v2w_at(o, V2W_AE), V2W_AE, 0, a, V2_SAE, 0, V2W_AE);
        o = wadd(o, V2W_AE);
        q = q + 1;
    }
    // slots, with their owner's position among the sorted accounts
    let cur = 0;
    let i = 0;
    while i < ns && i < V2_SSCAP fuel V2_SSCAP {
        if o > V2W_BUFB - V2W_SE {
            return 0;
        }
        let r = v2_ssp(v2_u32(0, i));
        let it = 0;
        while cur < na && it < V2_SACAP fuel V2_SACAP {
            it = it + 1;
            let ha = mpt_sl(v2_sap(v2_u32(0, V2_SSCAP + cur)), V2_SAE, 32, 32);
            if pf_cmp(ha, r) != 0 {
                break;
            }
            cur = cur + 1;
        }
        if cur >= na {
            return v2_halt(V2_HALT + 20);
        }
        let e = v2w_at(o, V2W_SE);
        pf_w64(e, V2W_SE, 0, cur);
        rlp_copy_from(e, V2W_SE, 8, r, V2_SSE, 32, 96);
        o = wadd(o, V2W_SE);
        i = i + 1;
    }
    let c = 0;
    while c < nc && c < V2_CSCAP fuel V2_CSCAP {
        let cs = v2_csp(c);
        let len = pf_r64(cs, 48, 40);
        if len > V2_CBUF || v2_cbuf == 0 {
            return 0;
        }
        let pl = (len + 7) / 8 * 8;
        if o > V2W_BUFB - 40 - pl {
            return 0;
        }
        let e2 = v2w_at(o, 40);
        v2_cp32(e2, cs);
        pf_w64(e2, 40, 32, len);
        o = wadd(o, 40);
        pf_zero(v2w_at(o, pl), pl);
        rlp_copy_from(v2w_at(o, pl), pl, 0, v2_cbuf, V2_CBUF, pf_r64(cs, 48, 32), len);
        o = wadd(o, pl);
        c = c + 1;
    }
    if o > V2W_BUFB - 256 - 512 {
        return 0;
    }
    rlp_copy_from(v2w_at(o, 256), 256, 0, bufaddr(v2_metab), 256, 0, 256);
    o = wadd(o, 256);
    let body = wsub(o, V2W_HDR);
    let tot = wadd(o, 511) / 512 * 512;
    let pad = wsub(tot, o);
    pf_zero(v2w_at(o, pad), pad);
    let h = v2w_at(0, V2W_HDR);
    pf_zero(h, V2W_HDR);
    pf_w64(h, V2W_HDR, 0, V2W_MAGIC);
    pf_w64(h, V2W_HDR, 8, v2_wal_id);
    pf_w64(h, V2W_HDR, 16, v2w_seq);
    pf_w64(h, V2W_HDR, 24, block);
    pf_w64(h, V2W_HDR, 32, tot);
    pf_w64(h, V2W_HDR, 40, na);
    pf_w64(h, V2W_HDR, 48, ns);
    pf_w64(h, V2W_HDR, 56, nc);
    rlp_copy_from(h, V2W_HDR, 64, bufaddr(v2_root_c), 32, 0, 32);
    rlp_copy_from(h, V2W_HDR, 96, bufaddr(v2_pend_root), 32, 0, 32);
    pf_w64(h, V2W_HDR, 128, v2_metan);
    pf_w64(h, V2W_HDR, 136, body);
    let s = v2w_sum(0x6A09E667F3BCC909, 0, 504);
    s = v2w_sum(s, V2W_HDR, wadd(body, 7) / 8 * 8);
    pf_w64(h, V2W_HDR, 504, s);
    return tot;
}

// The record in v2w_buf staged over the committed state: 0, or 2.
fn v2w_stage() -> u64 {
    let h = v2w_at(0, V2W_HDR);
    let na = pf_r64(h, V2W_HDR, 40);
    let ns = pf_r64(h, V2W_HDR, 48);
    let nc = pf_r64(h, V2W_HDR, 56);
    if na > V2_SACAP || ns > V2_SSCAP || nc > V2_CSCAP {
        return 2;
    }
    v2_abort();
    let o = V2W_HDR;
    let q = 0;
    while q < na && q < V2_SACAP fuel V2_SACAP {
        let a = v2w_at(o, V2W_AE);
        let op = pf_r64(a, V2W_AE, 64);
        let addr = mpt_sl(a, V2W_AE, 0, 20);
        if (op & V2_OP_WIPE) != 0 && v2w_canary != 2 {
            if v2_del_account(addr) != 0 {
                return 2;
            }
        }
        if (op & V2_OP_PUT) != 0 {
            if v2_put_account(addr, pf_r64(a, V2W_AE, 72), mpt_sl(a, V2W_AE, 80, 32), mpt_sl(a, V2W_AE, 112, 32), mpt_sl(a, V2W_AE, 144, 32)) != 0 {
                return 2;
            }
        }
        let ai = v2_sa_get(addr);
        if ai == V2_NONE || v2w_map == 0 {
            return 2;
        }
        pf_w32(v2w_map, V2W_MAPB, 4 * q, ai & 0xFFFFFFFF);
        o = o + V2W_AE;
        q = q + 1;
    }
    let i = 0;
    while i < ns && i < V2_SSCAP fuel V2_SSCAP {
        let e = v2w_at(o, V2W_SE);
        let ix = pf_r64(e, V2W_SE, 0);
        if ix >= na || ix >= V2_SACAP || v2w_map == 0 {
            return 2;
        }
        let ai2 = pf_r32(v2w_map, V2W_MAPB, 4 * ix);
        if v2_put_slot_h(ai2, mpt_sl(e, V2W_SE, 8, 32), mpt_sl(e, V2W_SE, 72, 32), mpt_sl(e, V2W_SE, 40, 32)) != 0 {
            return 2;
        }
        o = o + V2W_SE;
        i = i + 1;
    }
    let c = 0;
    while c < nc && c < V2_CSCAP fuel V2_CSCAP {
        let e2 = v2w_at(o, 40);
        let len = pf_r64(e2, 40, 32);
        if len > V2_CBUF {
            return 2;
        }
        let pl = (len + 7) / 8 * 8;
        if v2_put_code(e2, v2w_at(wadd(o, 40), len), len) != 0 {
            return 2;
        }
        o = wadd(o, wadd(40, pl));
        c = c + 1;
    }
    let mn = pf_r64(h, V2W_HDR, 128);
    if mn > 256 {
        return 2;
    }
    v2_set_meta(v2w_at(o, 256), mn);
    return 0;
}

// --- the Blk session -------------------------------------------------------------

// The staged batch is block's writes.
fn v2b_built(block: u64) -> Built {
    if v2_isopen == 0 || v2w_on == 0 {
        v2w_rc = 12;
        return 0;
    }
    v2w_block = block;
    return 1;
}

// Its root (the pending one when nothing was staged since).
fn v2b_root(b: Built) -> Rooted {
    if v2_pending == 0 || v2_root_ver != v2_stage_ver {
        let rc = v2_root_pending(bufaddr(v2w_root));
        if rc != 0 {
            v2w_rc = rc;
            return 0;
        }
    }
    v2_cp32(bufaddr(v2w_root), bufaddr(v2_pend_root));
    return 1;
}

// Dropped before it was logged (a replayed record whose root differs).
fn v2b_drop(r: Rooted) -> u64 {
    v2_abort();
    return 0;
}

// Its record in the ring (not yet synced).
fn v2b_log(r: Rooted) -> Logged {
    let n = v2w_encode(v2w_block);
    if n == 0 || n > v2w_size {
        v2w_rc = 9;
        return 0;
    }
    let at = v2w_pos;
    if n > wsub(v2w_size, at) || at > v2w_size {
        at = 0;
    }
    // it must not reach the live records (v2_finalize merges first)
    if v2w_live() > 0 && at < v2_wal_lw && wadd(at, n) > v2_wal_lw {
        v2w_rc = 9;
        return 0;
    }
    if v2wd_write(at, v2w_at(0, n), n) != 0 || v2wd_write(wadd(at, v2w_size), v2w_at(0, n), n) != 0 {
        return v2_halt(78);
    }
    v2w_pos = wadd(at, n);
    v2w_seq = wadd(v2w_seq, 1);
    v2w_records = wadd(v2w_records, 1);
    v2w_bytes = wadd(v2w_bytes, n);
    return 1;
}

// The record durable: the block is acknowledged after this.
fn v2b_sync(l: Logged) -> Durable {
    if v2w_canary != 1 {
        if v2wd_sync() != 0 {
            return v2_halt(78);
        }
        v2w_syncs = wadd(v2w_syncs, 1);
    }
    return 1;
}

// A record recovery read back: durable already.
fn v2b_replayed(r: Rooted) -> Durable {
    v2w_replayed = wadd(v2w_replayed, 1);
    return 1;
}

// The batch kept as the newest delta layer; the summaries kept, tries
// promoted, deepened or dropped; the block and root committed in RAM.
fn v2b_apply(d: Durable) -> Applied {
    if v2l_append(v2w_block, bufaddr(v2w_root)) != 0 {
        // durable in the WAL but not kept: recovery replays it
        flush();
        return v2_halt(V2_HALT + 21);
    }
    // the summaries kept: what the tries' changes write is not undone
    v2_undo_on = 0;
    v2_undo_keep();
    v2_commit_tries();
    v2_blk = v2w_block;
    v2_cp32(bufaddr(v2_root_c), bufaddr(v2w_root));
    v2_nbkt = 0;
    v2_pending = 0;
    v2_abort();
    return 1;
}

// The staged writes final as block's state (docs/DISK_NODE.md 5): its
// record durable in the WAL, then a delta layer; the merger runs when the
// layers reach v2w_k blocks, v2w_budget bytes or half the ring. 0, or 8,
// 9 (a record or a layer that does not fit), 12, or the merger's code.
fn v2_finalize(block: u64) -> u64 {
    let b = v2b_built(block);
    if b == 0 {
        return v2w_rc;
    }
    let r = v2b_root(b);
    if r == 0 {
        return v2w_rc;
    }
    let l = v2b_log(r);
    if l == 0 {
        return v2w_rc;
    }
    let d = v2b_sync(l);
    if d == 0 {
        return 2;
    }
    let ap = v2b_apply(d);
    if ap == 0 {
        return 2;
    }
    return v2m_after();
}

// --- open, recovery, close ------------------------------------------------------

// wal.v2 beside the state file at path (NUL-terminated within 4096) into
// v2w_path: 0, or 7.
@span(path, 4096) fn v2w_walpath(path: u64) -> u64 {
    let n = 0;
    let slash = 0;
    let has = 0;
    while n < 4095 && load8(path + n) != 0 fuel 4095 {
        if load8(path + n) == '/' {
            slash = n;
            has = 1;
        }
        n = n + 1;
    }
    let base = 0;
    if has == 1 {
        base = slash + 1;
    }
    if base > 4080 {
        return 7;
    }
    let i = 0;
    while i < base && i < 4080 fuel 4080 {
        v2w_path[i] = load8(path + i);
        i = i + 1;
    }
    v2w_path[base] = 'w';
    v2w_path[base + 1] = 'a';
    v2w_path[base + 2] = 'l';
    v2w_path[base + 3] = '.';
    v2w_path[base + 4] = 'v';
    v2w_path[base + 5] = '2';
    v2w_path[base + 6] = 0;
    return 0;
}

// The record at ring offset at with seq, from either copy: its length
// when whole and ours (read into v2w_buf), else 0.
fn v2w_read_rec(at: u64, seq: u64) -> u64 {
    let n = v2w_read_copy(at, seq);
    if n == 0 {
        n = v2w_read_copy(wadd(at, v2w_size), seq);
    }
    return n;
}

fn v2w_read_copy(at: u64, seq: u64) -> u64 {
    let lim = wmul(v2w_size, 2);
    if at > lim || V2W_HDR > lim - at {
        return 0;
    }
    let h = v2w_at(0, V2W_HDR);
    if v2wd_read(at, h, V2W_HDR) != 0 {
        return 0;
    }
    if pf_r64(h, V2W_HDR, 0) != V2W_MAGIC || pf_r64(h, V2W_HDR, 8) != v2_wal_id || pf_r64(h, V2W_HDR, 16) != seq {
        return 0;
    }
    let tot = pf_r64(h, V2W_HDR, 32);
    let body = pf_r64(h, V2W_HDR, 136);
    if tot < V2W_HDR || tot % 512 != 0 || tot > lim - at || tot > V2W_BUFB || body > tot - V2W_HDR {
        return 0;
    }
    if tot > V2W_HDR {
        let rest = wsub(tot, V2W_HDR);
        if v2wd_read(wadd(at, V2W_HDR), v2w_at(V2W_HDR, rest), rest) != 0 {
            return 0;
        }
    }
    let s = v2w_sum(0x6A09E667F3BCC909, 0, 504);
    s = v2w_sum(s, V2W_HDR, wadd(body, 7) / 8 * 8);
    if s != pf_r64(h, V2W_HDR, 504) {
        return 0;
    }
    return tot;
}

// Every whole record after the superblock's block replayed as a layer:
// 0, or 4 (a whole record that does not follow: corrupt).
fn v2w_recover() -> u64 {
    let pos = v2_wal_lw;
    let seq = v2_wal_seq;
    if seq == 0 {
        seq = 1;
        pos = 0;
    }
    let it = 0;
    while it < 4294967296 fuel 4294967296 {
        it = it + 1;
        let at = pos;
        let n = v2w_read_rec(at, seq);
        if n == 0 && at != 0 {
            at = 0;
            n = v2w_read_rec(0, seq);
        }
        if n == 0 {
            break;
        }
        let h = v2w_at(0, V2W_HDR);
        if v2_eq32(mpt_sl(h, V2W_HDR, 64, 32), bufaddr(v2_root_c)) == 0 {
            v2_corrupt(2);
            return 4;
        }
        let blk = pf_r64(h, V2W_HDR, 24);
        if v2w_stage() != 0 {
            v2_abort();
            v2_corrupt(2);
            return 4;
        }
        let b = v2b_built(blk);
        if b == 0 {
            return 12;
        }
        let r = v2b_root(b);
        if r == 0 {
            v2_abort();
            return 4;
        }
        if v2_eq32(bufaddr(v2w_root), mpt_sl(v2w_at(0, V2W_HDR), V2W_HDR, 96, 32)) == 0 {
            v2b_drop(r);
            v2_corrupt(2);
            return 4;
        }
        let d = v2b_replayed(r);
        if d == 0 {
            return 4;
        }
        let ap = v2b_apply(d);
        if ap == 0 {
            return 4;
        }
        pos = wadd(at, n);
        seq = wadd(seq, 1);
        v2w_pos = pos;
        v2w_seq = seq;
        if v2l_count() >= v2w_kk() || v2l_bytes() > v2w_bud() || v2w_live() > v2w_size / 2 {
            let mrc = v2m_merge();
            if mrc != 0 {
                return mrc;
            }
        }
    }
    v2w_pos = pos;
    v2w_seq = seq;
    return 0;
}

// The datadir at path with its WAL (created when missing) and every
// record after the superblock replayed: 0, or v2_open's codes, 4, 7.
@span(path, 4096) fn v2w_open(path: u64) -> u64 {
    v2w_init();
    let rc = v2_open(path);
    if rc != 0 {
        return rc;
    }
    if v2w_walpath(path) != 0 {
        v2_close();
        return 7;
    }
    if v2wd_open(bufaddr(v2w_path), 1) != 0 {
        v2_close();
        return 7;
    }
    let ring = v2w_ring;
    if ring == 0 {
        ring = V2W_RING;
    }
    if v2wd_size() < ring && v2_wal_id == 0 {
        // a device of fixed size (the simulated one) keeps its own
        if v2wd_grow(ring) != 0 {
            v2w_rc = 7;
        }
    }
    v2w_size = v2wd_size() / 1024 * 512;
    if v2w_size < 1048576 {
        v2wd_close();
        v2_close();
        return 7;
    }
    v2w_on = 1;
    v2e_init();
    if v2_wal_id == 0 {
        // a datadir without a WAL yet: its id durable before any record
        v2_wal_id = v2wd_nonce();
        v2_wal_lw = 0;
        v2_wal_seq = 1;
        let g = wadd(v2_gen, 1);
        v2_sb_write(g);
        if v2d_sync() != 0 {
            return v2_halt(78);
        }
        v2_gen = g;
    }
    v2w_pos = v2_wal_lw;
    v2w_seq = v2_wal_seq;
    let rc2 = v2w_recover();
    if rc2 != 0 {
        v2w_drop();
        return rc2;
    }
    return 0;
}

// A fresh datadir at path (flags as v2_create) with an empty WAL.
@span(path, 4096) fn v2w_create(path: u64, flags: u64) -> u64 {
    let rc = v2_create(path, flags);
    if rc != 0 {
        return rc;
    }
    v2_close();
    return v2w_open(path);
}

// Closed without writing (after a crash, or to reopen from the WAL).
fn v2w_drop() -> u64 {
    v2m_stop();
    v2l_reset();
    v2wd_close();
    v2w_on = 0;
    v2_close();
    return 0;
}

// A clean close: the layers merged into pages first (the WAL then holds
// nothing the superblock does not cover).
fn v2w_close() -> u64 {
    let rc = 0;
    if v2w_on == 1 && v2_isopen == 1 {
        v2_abort();
        rc = v2m_poll(1);
        if rc == 0 && v2l_count() > 0 {
            rc = v2m_start();
            if rc == 0 {
                rc = v2m_poll(1);
            }
        }
    }
    v2w_drop();
    return rc;
}

// Counters: 0 records, 1 bytes logged, 2 records replayed, 3 fdatasyncs,
// 4 merges, 5 live ring bytes.
@total fn v2w_stat(i: u64) -> u64 {
    if i == 0 {
        return v2w_records;
    }
    if i == 1 {
        return v2w_bytes;
    }
    if i == 2 {
        return v2w_replayed;
    }
    if i == 3 {
        return v2w_syncs;
    }
    if i == 4 {
        return v2m_merges;
    }
    return v2w_live();
}
