// warm.tl: the records a reader of the disk store read, handed to the
// store's owner so that its own misses on those keys need no store read
// (prefix wm_). node/state_disk.tl is the only caller: with TL_SPLITVAL=1
// over a disk store the split mempool process (a reader, node/spv.tl)
// executes every arriving transaction before the validator builds it, and
// reads the same accounts and slots from disk first; the validator then
// reads them again in its build. On the 10 GiB load (docs/REAL_STATE.md,
// "The split mempool with warm entries") the entries answered ~360k of the
// validator's misses per run but did not change its execution time per
// transaction: the split's slower build comes from double roots, not reads.
//
// An entry is one key's committed value as of block b, the block of the
// superblock the reader read it from (its kv_block). The owner may use it
// for a key missing from its record tables when b <= the block its own
// store view has committed (its kv_block): the tables never evict, so a
// key missing there was not written between the store's open and that
// block, and every superblock since the open holds the value it had then
// (the owner checkpoints at open, so no older superblock is read). A
// forked child of the owner (a TL_PAR worker, a speculative build) keeps
// the kv_block it was forked at, so an entry read after a newer commit is
// not used there. An entry is a hint: one lost (the reader's buffer full,
// the ready ring full, a table cell overwritten) only costs a store read.
//
// An entry is WM_E bytes in the reader's buffer and on the ready ring
// (type 3), and the same layout in the owner's tables:
//   account (a WM_AE-byte cell): +0 tag (1 found, 2 absent), +8 b, +16 the
//     address (20, zero padded to +40), +40 eng_account's record (136:
//     nonce, balance, code hash, storage root, TIP-1108 commitment)
//   slot (a WM_SE-byte cell): +0 tag 3, +8 b, +16 the address (20, zero
//     padded to +40), +40 the raw slot (32), +72 the value (32)
// Tables: open addressing over WM_PROBE cells from the key's home; a key
// that finds neither itself nor a free cell there overwrites its home.

const WM_E = 176;
const WM_AE = 176;
const WM_SE = 104;
const WM_AN = 65536;             // account cells (a power of two)
const WM_SN = 262144;            // slot cells (a power of two)
const WM_PROBE = 8;
const WM_BCAP = 262144;          // the reader's buffer
const WM_ABYTES = 11534336;      // WM_AN * WM_AE
const WM_SBYTES = 27262976;      // WM_SN * WM_SE

var wm_at: [u8; 11534336];
var wm_st: [u8; 27262976];
var wm_buf: [u8; 262144];
var wm_eb: [u8; 176];            // the entry being put or looked up
var wm_bn: u64;                  // bytes in the reader's buffer
var wm_n_note: u64;              // reader: entries noted
var wm_n_drop: u64;              // reader: entries dropped, the buffer full
var wm_n_put: u64;               // owner: entries taken from the ring
var wm_n_hit: u64;               // owner: misses answered from the tables
var wm_n_late: u64;              // owner: entries newer than its view, not used
var wm_canary: u64;              // tests/store/warm.sh: 1 skips the view check

@total fn wm_mix(x: u64) -> u64 {
    let h = wmul(x ^ (x >> 33), 0xff51afd7ed558ccd);
    h = wmul(h ^ (h >> 33), 0xc4ceb9fe1a85ec53);
    return h ^ (h >> 33);
}

@total @span(d, n, s, n) fn wm_cp(d: u64, s: u64, n: u64) -> u64 {
    rlp_copy(d, s, n);
    return 0;
}

@total @span(d, n) @pre(n <= 256) fn wm_z(d: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 256 {
        store8(d + i, 0);
        i = i + 1;
    }
    return 0;
}

// The key of entry e: its address words, with the slot's for a slot.
@total @span(e, WM_E) fn wm_hash(e: u64, slot: u64) -> u64 {
    let h = wm_mix(load64(e + 16) ^ wmul(load64(e + 24), 0x9e3779b97f4a7c15) ^ wmul(load64(e + 32), 0x94d049bb133111eb));
    if slot == 0 {
        return h;
    }
    h = wm_mix(h ^ load64(e + 40) ^ wmul(load64(e + 48), 0x9e3779b97f4a7c15));
    return wm_mix(h ^ wmul(load64(e + 56), 0x94d049bb133111eb) ^ wmul(load64(e + 64), 0xbf58476d1ce4e5b9));
}

// Whether entries a and b have the same key: the address words (3 at 16),
// with the slot's (4 more) for a slot.
@total @span(a, WM_SE, b, WM_E) fn wm_same(a: u64, b: u64, slot: u64) -> u64 {
    let w = 3;
    if slot == 1 {
        w = 7;
    }
    let i = 0;
    while i < w fuel 7 {
        if load64(a + 16 + 8 * i) != load64(b + 16 + 8 * i) {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

@span(return, WM_SE) fn wm_cell(i: u64, slot: u64) -> u64 {
    if slot == 1 {
        return mem_sl(bufaddr(wm_st), WM_SBYTES, (i & (WM_SN - 1)) * WM_SE, WM_SE);
    }
    return mem_sl(bufaddr(wm_at), WM_ABYTES, (i & (WM_AN - 1)) * WM_AE, WM_SE);
}

@span(return, WM_AE) fn wm_acell(i: u64) -> u64 {
    return mem_sl(bufaddr(wm_at), WM_ABYTES, (i & (WM_AN - 1)) * WM_AE, WM_AE);
}

// The cell index for entry e's key (slot: 1 a slot; below WM_AN or WM_SN):
// the cell holding it, or with miss 1 the first free one, within WM_PROBE
// of its home; else (miss 1) its home, else WM_AN + WM_SN (not there).
@span(e, WM_E) fn wm_find(e: u64, slot: u64, miss: u64) -> u64 {
    let m = WM_AN - 1;
    if slot == 1 {
        m = WM_SN - 1;
    }
    let h = wm_hash(e, slot) & m;
    let k = 0;
    while k < WM_PROBE fuel WM_PROBE {
        let i = (h + k) & m;
        let c = wm_cell(i, slot);
        if load64(c) == 0 {
            if miss == 1 {
                return i;
            }
            return WM_AN + WM_SN;
        }
        if wm_same(c, e, slot) == 1 {
            return i;
        }
        k = k + 1;
    }
    if miss == 1 {
        return h;
    }
    return WM_AN + WM_SN;
}

// The entry buffer emptied, with the address of a key.
@span(addr20, 20) fn wm_key(addr20: u64) -> u64 {
    let e = bufaddr(wm_eb);
    wm_z(e, WM_E);
    wm_cp(e + 16, addr20, 20);
    return 0;
}

// --- the reader ------------------------------------------------------------

// The entry buffer appended to the reader's buffer, or dropped when full.
fn wm_note() -> u64 {
    if wm_bn > WM_BCAP - WM_E {
        wm_n_drop = wadd(wm_n_drop, 1);
        return 0;
    }
    wm_cp(mem_sl(bufaddr(wm_buf), WM_BCAP, wm_bn, WM_E), bufaddr(wm_eb), WM_E);
    wm_bn = wadd(wm_bn, WM_E);
    wm_n_note = wadd(wm_n_note, 1);
    return 1;
}

// Account addr20's record as read at block b (found 1, else absent).
@span(addr20, 20, rec, 136) fn wm_note_acct(addr20: u64, rec: u64, found: u64, b: u64) -> u64 {
    wm_key(addr20);
    let e = bufaddr(wm_eb);
    store64(e, 2 - (found & 1));
    store64(e + 8, b);
    wm_cp(e + 40, rec, 136);
    return wm_note();
}

// Slot slot32 of addr20 as read at block b.
@span(addr20, 20, slot32, 32, val32, 32) fn wm_note_slot(addr20: u64, slot32: u64, val32: u64, b: u64) -> u64 {
    wm_key(addr20);
    let e = bufaddr(wm_eb);
    store64(e, 3);
    store64(e + 8, b);
    wm_cp(e + 40, slot32, 32);
    wm_cp(e + 72, val32, 32);
    return wm_note();
}

// The entries noted since the last take: their address into out, their
// bytes returned, the buffer empty again (the caller copies them before
// the next note).
@span(out, 8) fn wm_take(out: u64) -> u64 {
    store64(out, bufaddr(wm_buf));
    let n = wm_bn;
    wm_bn = 0;
    return n;
}

// --- the owner -------------------------------------------------------------

// Entries p[0..n) from a reader into the tables; 0 at a malformed entry
// (the rest dropped).
@span(p, n) @pre(n <= 268435456) fn wm_put(p: u64, n: u64) -> u64 {
    let o = 0;
    let e = bufaddr(wm_eb);
    while o < n && o < 268435456 fuel 1525202 {
        if n - o < WM_E {
            return 0;
        }
        wm_cp(e, mem_sl(p, n, o, WM_E), WM_E);
        let tag = load64(e);
        if tag == 1 || tag == 2 {
            wm_cp(wm_acell(wm_find(e, 0, 1)), e, WM_AE);
        } else if tag == 3 {
            wm_cp(wm_cell(wm_find(e, 1, 1), 1), e, WM_SE);
        } else {
            return 0;
        }
        wm_n_put = wadd(wm_n_put, 1);
        o = o + WM_E;
    }
    return 1;
}

// The cell of the entry buffer's key (slot: 1 a slot) when it is known as
// of a view committed through block view, else WM_AN + WM_SN.
fn wm_get(slot: u64, view: u64) -> u64 {
    let i = wm_find(bufaddr(wm_eb), slot, 0);
    if i >= WM_AN + WM_SN {
        return i;
    }
    if load64(wm_cell(i, slot) + 8) > view && wm_canary == 0 {
        wm_n_late = wadd(wm_n_late, 1);
        return WM_AN + WM_SN;
    }
    wm_n_hit = wadd(wm_n_hit, 1);
    return i;
}

// Account addr20's record as of a view committed through block view: 1
// found (its record into rec), 2 absent, 0 not known.
@span(addr20, 20, rec, 136) fn wm_acct(addr20: u64, rec: u64, view: u64) -> u64 {
    wm_key(addr20);
    let i = wm_get(0, view);
    if i >= WM_AN + WM_SN {
        return 0;
    }
    let c = wm_acell(i);
    if load64(c) == 1 {
        wm_cp(rec, c + 40, 136);
        return 1;
    }
    return 2;
}

// Slot slot32 of addr20 as of a view committed through block view: 1 (its
// value into val32), 0 not known.
@span(addr20, 20, slot32, 32, val32, 32) fn wm_slot(addr20: u64, slot32: u64, val32: u64, view: u64) -> u64 {
    wm_key(addr20);
    wm_cp(bufaddr(wm_eb) + 40, slot32, 32);
    let i = wm_get(1, view);
    if i >= WM_AN + WM_SN {
        return 0;
    }
    wm_cp(val32, wm_cell(i, 1) + 72, 32);
    return 1;
}
