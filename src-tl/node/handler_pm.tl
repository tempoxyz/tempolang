// Merge commit for parallel builds (TL_PAR_MERGE=1 with TL_PAR=<n>;
// docs/engine/par_build.md). A build's TL_PAR workers run their senders'
// transactions as before (node/import.tl imp_px_child_aff, sender
// affinity), and each then folds its own records into a table of the keys
// they touched (pm_wbuild): per key its last written value, how the
// worker's transactions read it (exactly, or as a delta window: the
// additive balances of exec/tempo.tl px_*), the value its first read saw
// (the block's), the sum of its transactions' net debits of the key and
// the least slack any of them had (what it saw over what it needed). The
// committer then merges the workers' tables (pm_plan) instead of walking
// every record: a key one worker touched takes that worker's last value; a
// key several touched must be a delta window in all of them, and then takes
// the block's value plus every worker's change, provided each worker's
// least slack covers every other worker's debits (credits only raise what
// a transaction reads, so its checks pass as they did in its worker, and
// the result is the one serial execution in block order gives). The
// expiring-nonce ring pointer (the Nonce precompile's slot 3, which
// TL_PAR_XPTR workers guess) is checked by each worker against the block's
// order: its k-th expiring transaction must have read the pointer at block
// start plus k and written one more, so the pointer's last value is the
// block start plus the expiring transactions. Anything else (a key two
// workers write exactly, an exact read of a key another worker writes, a
// record kind the table does not fold, a full table, a transaction that is
// not a record) leaves the block to the per-record commit, which replays
// the records in order as before. Merged, the committer only takes each
// transaction's status, gas and logs for its receipt (pm_tx) and writes the
// merged keys once after the last one (pm_end); a build cut short (gas
// limit, deadline) replays the records it kept in order instead.
//
// Shared mapping pm_sh (made before the first fork, pm_init): a control
// word pair per worker (its table's generation once complete, and why it
// cannot merge: 0 when it can), then a PM_TB table per worker. A table:
// header words (count, the ring pointer at block start, the block's
// expiring transactions, records folded), PM_CN index cells (the key hash's
// high half over entry index + 1), then PM_E-byte entries. The committer's
// merged table pm_g has the same layout, bigger.
//
// Entry (PM_E bytes): 0 kind (PX_W_SLOT or PX_W_ACCT), 8 address (24), 32
// slot (32; 0 for an account), 64 the value (a slot's or an account's
// balance: the worker's last, or the merged one), 96 the first read's value,
// 128 the net debits (summed over transactions), 160 the least slack (in
// the merged table: the least slack plus that worker's own debits), 192
// the net credits, 224 flags, 232 workers that touched it, 240 wrote it,
// 248 wrote it exactly, 256 read it exactly, 264 read it as a delta window
// (merged table), 272 an account's nonce, 280 its code hash (32), 312 the
// key's hash, 320 its index cell, 328 the slot's trie key (PM_F_HS).
//
// Receipts (pm_wrcpt): once every worker's table is in, each worker sums
// the gas of every record in block order and encodes its own transactions'
// whole receipts (rlp([status, cumulative gas, bloom, logs]) after a byte
// left for the type) after its records; the committer checks the
// cumulative gas against its own and only puts them in the receipts trie
// (node/import.tl imp_receipt_put).

const PM_MAXW = 16;
const PM_E = 368;
const PM_HDR = 4096;
const PM_CN = 131072;
const PM_EMAX = 65536;
const PM_EO = 1052672;           // PM_HDR + 8 * PM_CN
const PM_LS = 25169920;          // PM_EO + PM_E * PM_EMAX: the list of entries to write, 8 bytes each
const PM_TB = 25694208;          // PM_LS + 8 * PM_EMAX
const PM_RCO = 411111424;        // PM_HDR + PM_MAXW * PM_TB: the receipts table, PM_RCE bytes a transaction
const PM_RCE = 32;               // its offset in the TL_PAR mapping, its length (0: none), its cumulative gas
const PM_SHB = 413208576;        // PM_RCO + PM_RCE * PM_TXMAX
const PM_GCN = 1048576;
const PM_GEMAX = 262144;
const PM_GEO = 8392704;          // PM_HDR + 8 * PM_GCN
const PM_GB = 96473088;          // PM_GEO + PM_E * PM_GEMAX
const PM_TXMAX = 65536;          // node/import.tl IMP_MAX_TX
const PM_WAIT_US = 2000000;      // the committer waits this long for the tables, twice
const PM_PXHDR = 72;             // node/import.tl PX_HDR
const PM_F_WR = 1;
const PM_F_EXW = 2;
const PM_F_EXR = 4;
const PM_F_ADD = 8;
const PM_F_NEED = 16;
const PM_F_RING = 32;
const PM_F_BASE = 64;
const PM_F_BAD = 128;
const PM_F_HS = 512;             // the slot's trie key (keccak of the slot) at 328, for a new slot
const PM_K_AST = 4;              // an entry kind of its own: an account's storage (any slot written), as px_wnote's tag 4

var pm_sh: u64;                  // the shared tables (pm_init): a span global, nd_mmap_shared(PM_SHB) its only assignment
// pm_wslot's new slots' trie keys, hashed PM_HB at a time (keccak256_many:
// the same digests as keccak256): the keys' addresses (in the records,
// which stay put until pm_wbuild returns), their lengths, the digests'
// (PM_F_HS entries' 328), then the count.
const PM_HB = 64;
const PM_HBB = 1536;             // 3 * 8 * PM_HB
var pm_ha: u64;
var pm_hn: u64;
// pm_wflag's memo: the entry index + 1 of an account key (kind, a20) in the
// worker's table this block, PM_FMN direct-mapped cells (a hint: the entry
// is compared before use), and the flags already set there.
const PM_FMN = 256;
var pm_fmi: [u64; 256];
var pm_fmf: [u64; 256];
var pm_rv: u64;                  // pm_tx: the transaction's receipts table entry (0: the committer encodes it)
var pm_nw: u64;                  // pm_plan: the workers whose lists pm_apply writes
var pm_ae: [u64; 16];            // the record's delta-window reads: entry index + 1 (0: written)
var pm_ao: [u64; 16];            // their offsets in the record
@range(16) var pm_an: u64;
var pm_off: u64;                 // pm_wreads: the record offset of its first write
var pm_ring: u64;                // pm_wreads: 1 when it read the ring pointer
var pm_t: [u8; 128];
var pm_sc: [u8; 368];             // pm_wmerge: a merged entry (PM_E bytes)
var pm_nblk: u64;                // blocks merged
var pm_nfall: u64;               // parallel builds left to the per-record commit
var pm_why: u64;                 // the last reason
var pm_wa: u64;                  // its key's address (first 8 bytes)
var pm_wm: u64;                  // its workers: touched, wrote << 16, read exactly << 32
var pm_ncut: u64;                // merged builds cut short (records replayed instead)
var pm_wus: u64;                 // committer: waiting for the tables (us)
var pm_pus: u64;                 // merging and checking them
var pm_lus: u64;                 // the transactions' loop (receipts)
var pm_aus: u64;                 // writing the merged keys
var pm_nrc: u64;                 // receipts the workers encoded (pm_wrcpt), offered to the committer
var pm_nhs: u64;                 // slot writes given their trie key (state_hslot_offer)
var pm_nkeys: u64;               // merged keys written
var pm_t1: u64;
var pm_t0: u64;                  // pm_ready: when the committer began waiting (0: not)
var pm_g: u64;                   // pm_ready: the generation it saw merged
var pm_rm: u64;                  // this merged block's receipts root and bloom come from worker 0 (pm_wroot)
var pm_rok: u64;                 // pm_end: worker 0's root taken, in pm_rroot (pm_rtake)
var pm_rroot: [u8; 32];
var pm_nrr: u64;                 // blocks whose receipts root worker 0 gave
const PM_RR = 1024;              // control page: pm_wroot's generation, 1 when whole, its root (32) and bloom (256)
var pm_lbl2: [u8; 32] = " pm_rcpt= pm_hs= pm_rroot=";
var pm_lbl: [u8; 128] = " pm_blocks= pm_fall= pm_why= pm_cut= pm_wait_us= pm_plan_us= pm_loop_us= pm_apply_us= pm_keys=";

// Before the first fork of a build's workers (node/import.tl imp_px_init),
// with TL_PAR_MERGE=1 (on).
fn pm_init(on: u64) -> u64 {
    if on == 1 && pm_sh == 0 {
        pm_sh = nd_mmap_shared(PM_SHB);
    }
    if on == 1 {
        px_warm = 1;             // workers keep exec's cache across their transactions (exec/tempo.tl)
    }
    return 0;
}

@span(return, PM_SHB) fn pm_shg() -> u64 {
    if pm_sh == 0 {
        exit(99);
    }
    return pm_sh;
}

// Worker w's table.
@span(return, PM_TB) fn pm_wt(w: u64) -> u64 {
    if w >= PM_MAXW {
        exit(99);
    }
    return pm_shg() + PM_HDR + PM_TB * w;
}

// Entry i of a table (entries from eo).
@span(tb, tbn, return, PM_E) fn pm_ent(tb: u64, tbn: u64, eo: u64, i: u64) -> u64 {
    if tbn > PM_GB || eo > tbn || i >= PM_GEMAX {
        exit(70);
    }
    let o = eo + PM_E * i;
    if o > tbn || tbn - o < PM_E {
        exit(70);
    }
    return tb + o;
}

@span(tb, tbn) fn pm_cell(tb: u64, tbn: u64, i: u64) -> u64 {
    if i >= PM_GCN {
        exit(70);
    }
    let o = PM_HDR + 8 * i;
    if o > tbn || tbn - o < 8 {
        exit(70);
    }
    return load64(tb + o);
}

@span(tb, tbn) fn pm_cset(tb: u64, tbn: u64, i: u64, v: u64) -> u64 {
    if i >= PM_GCN {
        exit(70);
    }
    let o = PM_HDR + 8 * i;
    if o > tbn || tbn - o < 8 {
        exit(70);
    }
    store64(tb + o, v);
    return 0;
}

@span(e, PM_E) fn pm_zero(e: u64) -> u64 {
    let j = 0;
    while j < 46 fuel 46 {
        store64(e + 8 * j, 0);
        j = j + 1;
    }
    return 0;
}

// 1 for a record entry kind that ends its reads: a write, or the end.
@total fn pm_isw(k: u64) -> u64 {
    if k == PX_END || k == PX_W_SLOT || k == PX_W_ACCT || k == PX_W_CC || k == PX_W_CODE || k == PX_W_DESTROY {
        return 1;
    }
    return 0;
}

// The low word of a 32-byte big-endian value, all ones when it is 2^64 or more.
@span(p, 32) fn pm_beu(p: u64) -> u64 {
    if (load64(p) | load64(p + 8) | load64(p + 16)) != 0 {
        return 18446744073709551615;
    }
    return w_bswap(load64(p + 24));
}

// 1 when the 32-byte big-endian value at p is below 2^128.
@span(p, 32) fn pm_lo128(p: u64) -> u64 {
    if (load64(p) | load64(p + 8)) != 0 {
        return 0;
    }
    return 1;
}

// bit w (w < 16)
fn pm_bit(w: u64) -> u64 {
    let b = 1;
    let i = 0;
    while i < w && i < PM_MAXW fuel PM_MAXW {
        b = wadd(b, b);
        i = i + 1;
    }
    return b;
}

// The key's entry index + 1 in the table (cn cells, a power of 2 at most
// PM_GCN; entries from eo, at most emax), hash h, inserted when absent;
// 0 when the table is full.
@span(tb, tbn, a20, 20, k32, 32) fn pm_put(tb: u64, tbn: u64, cn: u64, eo: u64, emax: u64, h: u64, kind: u64, a20: u64, k32: u64) -> u64 {
    if tbn < PM_HDR || cn == 0 || cn > PM_GCN {
        exit(70);
    }
    let i = h & (cn - 1);
    let tg = h >> 32;
    let c = 0;
    while c < cn fuel PM_GCN {
        let x = pm_cell(tb, tbn, i);
        if x == 0 {
            let nn = load64(tb);
            if nn >= emax || nn >= PM_GEMAX || nn >= cn / 2 {
                return 0;
            }
            let e = pm_ent(tb, tbn, eo, nn);
            pm_zero(e);
            store64(e, kind);
            ev_move(e + 8, a20, 20);
            if kind == PX_W_SLOT {
                ev_move(e + 32, k32, 32);
            }
            store64(e + 312, h);
            store64(e + 320, i);
            store64(e + 160, 18446744073709551615);   // no slack yet: the most
            store64(e + 168, 18446744073709551615);
            store64(e + 176, 18446744073709551615);
            store64(e + 184, 18446744073709551615);
            store64(tb, nn + 1);
            pm_cset(tb, tbn, i, (tg << 32) | (nn + 1));
            return nn + 1;
        }
        if (x >> 32) == tg {
            let ix = x & 4294967295;
            if ix != 0 && ix <= PM_GEMAX {
                let e2 = pm_ent(tb, tbn, eo, ix - 1);
                if px_bw_same(e2, kind, a20, k32) == 1 {
                    return ix;
                }
            }
        }
        i = (i + 1) & (cn - 1);
        c = c + 1;
    }
    return 0;
}

// A worker's entry for the key (inserted when new): 0 when its table is full.
@span(tb, PM_TB, a20, 20, k32, 32) @pre(a20 < TP_ADDR_MAX) fn pm_wput(tb: u64, kind: u64, a20: u64, k32: u64) -> u64 {
    return pm_put(tb, PM_TB, PM_CN, PM_EO, PM_EMAX, px_bw_hash(kind, a20, k32), kind, a20, k32);
}

// An account key's entry (kind PX_W_ACCT or PM_K_AST) in table tb with
// flags f added: its index + 1, 0 when the table is full.
@span(tb, PM_TB, a20, 20) @pre(a20 < TP_ADDR_MAX) fn pm_wflag(tb: u64, kind: u64, a20: u64, f: u64) -> u64 {
    let c = (wmul(load64(a20) ^ load64(a20 + 12) ^ kind, 0x9E3779B97F4A7C15) >> 56) & (PM_FMN - 1);
    let m = pm_fmi[c];
    if m != 0 && m <= PM_EMAX && (pm_fmf[c] & f) == f {
        let e0 = pm_ent(tb, PM_TB, PM_EO, m - 1);
        if px_bw_same(e0, kind, a20, bufaddr(px_zk)) == 1 {
            return m;                    // the flags are there already
        }
    }
    let i = pm_wput(tb, kind, a20, bufaddr(px_zk));
    if i != 0 {
        let e = pm_ent(tb, PM_TB, PM_EO, i - 1);
        let nf = load64(e + 224) | f;
        store64(e + 224, nf);
        pm_fmi[c] = i;
        pm_fmf[c] = nf;
    }
    return i;
}

@span(return, PM_HBB) fn pm_hab() -> u64 {
    if pm_ha == 0 {
        pm_ha = nd_alloc(PM_HBB);
    }
    if pm_ha == 0 { exit(99); }
    return pm_ha;
}

// The batch's keys hashed into their entries.
fn pm_hflush() -> u64 {
    let n = pm_hn;
    if n == 0 || n > PM_HB {
        pm_hn = 0;
        return 0;
    }
    let a = pm_hab();
    keccak256_many(n, a, a + 8 * PM_HB, a + 16 * PM_HB);
    pm_hn = 0;
    return 0;
}

// The trie key of the slot key at k32 into the entry at e + 328, batched.
@span(k32, 32, e, PM_E) fn pm_hput(k32: u64, e: u64) -> u64 {
    if pm_hn >= PM_HB {
        pm_hflush();
    }
    let j = pm_hn;
    if j >= PM_HB {
        exit(70);
    }
    let a = pm_hab();
    store64(a + 8 * j, k32);
    store64(a + 8 * (PM_HB + j), 32);
    store64(a + 8 * (2 * PM_HB + j), e + 328);
    pm_hn = j + 1;
    return 0;
}

// The slack of the delta-window read at r (a record's PX_R_SLOT): what it
// saw over what it needed, into entry e's least.
@span(r, 160, e, PM_E) fn pm_slack(r: u64, e: u64) -> u64 {
    if px_z32(r + 120) == 1 {
        return 0;
    }
    let t = bufaddr(pm_t);
    px_dsub(t, r + 80, r + 120, t + 64);
    if (load64(e + 224) & PM_F_NEED) == 0 || px_lt32(t, e + 160) == 1 {
        ev_move(e + 160, t, 32);
    }
    store64(e + 224, load64(e + 224) | PM_F_NEED);
    return 0;
}

// Worker: the reads of record rec, as pm_wrec; pm_off the offset of its
// first write, pm_ring 1 once it read the ring pointer.
@span(rec, n, tb, PM_TB) fn pm_wreads(rec: u64, n: u64, tb: u64, isx: u64, xg: u64) -> u64 {
    if rec >= PX_RMAX || n >= PX_NMAX || n < 32 {
        exit(70);
    }
    pm_an = 0;
    pm_ring = 0;
    let ring = 0;
    let off = 32;
    let it = 0;
    // its reads, all before its writes
    while it < PX_SCAN fuel PX_SCAN {
        it = it + 1;
        if off > n || n - off < 8 {
            exit(70);
        }
        let k = load64(rec + off);
        if pm_isw(k) == 1 {
            break;
        }
        if n - off < 40 {
            exit(70);
        }
        let p = rec + off;
        if k == PX_R_SLOT {
            if n - off < 160 {
                exit(70);
            }
            let q = rec + off;
            let fl = load64(q + 112);
            if px_tr_xkey(q + 16, q + 40) == 1 {
                if isx == 0 || (fl & 1) != 0 || ring != 0 || pm_beu(q + 80) != xg {
                    return 11;
                }
                ring = 1;
                let ir = pm_wput(tb, PX_W_SLOT, q + 16, q + 40);
                if ir == 0 {
                    return 12;
                }
                let er = pm_ent(tb, PM_TB, PM_EO, ir - 1);
                store64(er + 224, load64(er + 224) | PM_F_RING | PM_F_EXR);
            } else {
                let i = pm_wput(tb, PX_W_SLOT, q + 16, q + 40);
                if i == 0 {
                    return 12;
                }
                let e = pm_ent(tb, PM_TB, PM_EO, i - 1);
                let f = load64(e + 224);
                if (f & PM_F_BASE) == 0 {
                    ev_move(e + 96, q + 80, 32);     // the block's value: the first read of it here
                    f = f | PM_F_BASE;
                }
                if (fl & 1) == 1 {
                    if fl != 1 || load64(q + 72) != IF_OK || pm_lo128(q + 80) == 0 || pm_lo128(q + 120) == 0 || pm_an >= 16 {
                        return 13;
                    }
                    pm_ae[pm_an] = i;
                    pm_ao[pm_an] = off;
                    pm_an = pm_an + 1;
                    f = f | PM_F_ADD;
                } else {
                    f = f | PM_F_EXR;
                }
                store64(e + 224, f);
            }
        } else if k == PX_R_ACCT || k == PX_R_EXISTS || k == PX_R_HASST {
            // the account read exactly; a missing one (or its storage
            // presence) also as its storage, which another worker's slot
            // write may make
            let miss = 0;
            if (k == PX_R_EXISTS && load64(p + 32) != 1) || (k == PX_R_ACCT && load64(p + 32) != IF_OK) || k == PX_R_HASST {
                miss = 1;
            }
            if k != PX_R_HASST && pm_wflag(tb, PX_W_ACCT, p + 8, PM_F_EXR) == 0 {
                return 12;
            }
            if miss == 1 && pm_wflag(tb, PM_K_AST, p + 8, PM_F_EXR) == 0 {
                return 12;
            }
        } else if k != PX_R_CC {
            return 15;                   // a kind not folded
        }
        off = px_rnext(rec, n, off);
    }
    pm_ring = ring;
    pm_off = off;
    return 0;
}

// Worker: a record's slot write at q (a PX_W_SLOT entry of record rec, n
// bytes) into table tb, xg the ring pointer its transaction read: 0, else
// why the block cannot merge.
@span(q, 104, rec, n, tb, PM_TB) @pre(q < PX_EMAX) fn pm_wslot(q: u64, rec: u64, n: u64, tb: u64, xg: u64) -> u64 {
    if pm_wflag(tb, PM_K_AST, q + 8, PM_F_WR) == 0 {
        return 12;
    }
    let i = pm_wput(tb, PX_W_SLOT, q + 8, q + 32);
    if i == 0 {
        return 12;
    }
    let e = pm_ent(tb, PM_TB, PM_EO, i - 1);
    let f0 = load64(e + 224);
    if (f0 & PM_F_WR) == 0 && ((f0 & PM_F_BASE) == 0 || px_z32(e + 96) == 1) {
        pm_hput(q + 32, e);              // a slot that was zero: likely new to the committer's table too
        store64(e + 224, f0 | PM_F_HS);
    }
    let f = load64(e + 224) | PM_F_WR;
    if px_tr_xkey(q + 8, q + 32) == 1 {
        if pm_ring != 1 || pm_beu(q + 64) != wadd(xg, 1) {
            return 17;
        }
        pm_ring = 2;
        ev_move(e + 64, q + 64, 32);
        store64(e + 224, f);
        return 0;
    }
    let a = 16;
    let j = 0;
    while j < pm_an && j < 16 fuel 16 {
        if pm_ae[j] == i {
            a = j;
        }
        j = j + 1;
    }
    if a >= 16 {
        ev_move(e + 64, q + 64, 32);
        store64(e + 224, f | PM_F_EXW);
        return 0;
    }
    pm_ae[a] = 0;                    // one write for the read
    let ro = pm_ao[a];
    if ro > n || n - ro < 160 {
        exit(70);
    }
    if pm_lo128(q + 64) == 0 {
        return 18;
    }
    store64(e + 224, f);
    pm_wadd(q, rec + ro, e);
    ev_move(e + 64, q + 64, 32);
    return 0;
}

// The net change of a delta-window slot: written at q (a PX_W_SLOT), read
// at r (its PX_R_SLOT), into entry e's debits or credits and least slack.
@span(q, 104, r, 160, e, PM_E) fn pm_wadd(q: u64, r: u64, e: u64) -> u64 {
    let t = bufaddr(pm_t);
    if px_lt32(q + 64, r + 80) == 1 {
        px_dsub(t, r + 80, q + 64, t + 64);    // a net debit
        px_dadd(e + 128, e + 128, t, t + 64);
    } else {
        px_dsub(t, q + 64, r + 80, t + 64);
        px_dadd(e + 192, e + 192, t, t + 64);
    }
    return pm_slack(r, e);
}

// Worker: the writes of record rec (from offset pm_off), as pm_wrec.
@span(rec, n, tb, PM_TB) fn pm_wwrites(rec: u64, n: u64, tb: u64, isx: u64, xg: u64) -> u64 {
    if rec >= PX_RMAX || n >= PX_NMAX || n < 32 {
        exit(70);
    }
    let off = pm_off;
    // its writes
    let it2 = 0;
    while it2 < PX_SCAN fuel PX_SCAN {
        it2 = it2 + 1;
        if off > n || n - off < 8 {
            exit(70);
        }
        let k = load64(rec + off);
        if k == PX_END {
            break;
        }
        if n - off < 40 {
            exit(70);
        }
        if k == PX_W_SLOT {
            if n - off < 104 {
                exit(70);
            }
            let rs = pm_wslot(rec + off, rec, n, tb, xg);
            if rs != 0 {
                return rs;
            }
        } else if k == PX_W_ACCT {
            if n - off < 112 {
                exit(70);
            }
            let q = rec + off;
            if px_bw_acct(q) == 0 {
                return 19;               // an emptied account (EIP-161): not kept
            }
            let ia = pm_wput(tb, PX_W_ACCT, q + 8, bufaddr(px_zk));
            if ia == 0 {
                return 12;
            }
            let ea = pm_ent(tb, PM_TB, PM_EO, ia - 1);
            store64(ea + 272, load64(q + 32));
            ev_move(ea + 64, q + 40, 32);
            ev_move(ea + 280, q + 72, 32);
            store64(ea + 224, load64(ea + 224) | PM_F_WR | PM_F_EXW);
        } else {
            return 20;
        }
        off = px_rnext(rec, n, off);
    }
    if isx == 1 && pm_ring != 2 {
        return 21;                       // an expiring transaction that did not advance the pointer once
    }
    // delta-window reads it did not write: their slack only
    let j2 = 0;
    while j2 < pm_an && j2 < 16 fuel 16 {
        let i2 = pm_ae[j2];
        if i2 != 0 {
            let ro2 = pm_ao[j2];
            if ro2 > n || n - ro2 < 160 {
                exit(70);
            }
            pm_slack(rec + ro2, pm_ent(tb, PM_TB, PM_EO, i2 - 1));
        }
        j2 = j2 + 1;
    }
    return 0;
}

// Worker: folds record rec (n bytes) into table tb; isx 1 for an expiring
// nonce transaction, whose ring pointer read must be xg. 0, else why the
// block cannot merge.
@span(rec, n, tb, PM_TB) fn pm_wrec(rec: u64, n: u64, tb: u64, isx: u64, xg: u64) -> u64 {
    let r = pm_wreads(rec, n, tb, isx, xg);
    if r != 0 {
        return r;
    }
    return pm_wwrites(rec, n, tb, isx, xg);
}


// 1 when transaction k is an expiring-nonce one off the system lane
// (sys: system flags, tg: lane tags, import.tl PX_TEXP 1).
@span(sys, sysn, tg, tgn) fn pm_xtag(sys: u64, sysn: u64, tg: u64, tgn: u64, k: u64) -> u64 {
    if k >= sysn || k >= PM_TXMAX {
        exit(70);
    }
    let o = 8 * k;
    if o > tgn || tgn - o < 8 {
        exit(70);
    }
    if load8(sys + k) == 0 && load64(tg + o) == 1 {
        return 1;
    }
    return 0;
}

// Worker w (node/import.tl imp_px_child_aff, after its transactions): its
// records of the block's n transactions (headers at mem, PX_HDR bytes each;
// sys and tg the block's system flags and lane tags) folded into its table,
// x0 the ring pointer at block start; then its generation gen.
@span(mem, memn, sys, sysn, tg, tgn) fn pm_wbuild(mem: u64, memn: u64, w: u64, n: u64, sys: u64, sysn: u64, tg: u64, tgn: u64, x0: u64, gen: u64) -> u64 {
    if pm_sh == 0 || w >= PM_MAXW {
        return 0;
    }
    let tb = pm_wt(w);
    let z = 0;
    while z < 131584 fuel 131584 {        // PM_EO / 8: the header and the index
        store64(tb + 8 * z, 0);
        z = z + 1;
    }
    let zm = 0;
    while zm < PM_FMN fuel PM_FMN {
        pm_fmi[zm] = 0;
        zm = zm + 1;
    }
    pm_hn = 0;
    let bad = 0;
    let nx = 0;
    let recs = 0;

    let k = 0;
    while k < n && k < PM_TXMAX fuel PM_TXMAX {
        let ho = PM_PXHDR * k;
        if ho > memn || memn - ho < PM_PXHDR {
            exit(70);
        }
        let h = mem + ho;
        let xp = pm_xtag(sys, sysn, tg, tgn, k);
        if (load64(h + 64) & 255) == w + 1 {
            store64(pm_shg() + PM_RCO + PM_RCE * k + 8, 0);   // its receipt: none until pm_wrcpt
        }
        if bad == 0 && (load64(h + 64) & 255) == w + 1 && load64(h) == 1 {
            let ro = load64(h + 8);
            let rl = load64(h + 16);
            if ro > memn || memn - ro < rl {
                exit(70);
            }
            bad = pm_wrec(mem_sl(mem, memn, ro, rl), rl, tb, xp, wadd(x0, nx));
            recs = wadd(recs, 1);
        }
        nx = wadd(nx, xp);
        k = k + 1;
    }
    pm_hflush();
    store64(tb + 8, x0);
    store64(tb + 16, nx);
    store64(tb + 24, recs);
    let c = pm_shg();
    store64(c + 16 * w + 8, bad);
    store64(c + 16 * w, gen);        // last: the others take its table (node/import.tl imp_pm_bar)
    return 0;
}

// Worker w, past the barrier (ok 1: every worker's table of generation gen
// in, node/import.tl imp_pm_bar; 0 it timed out): merges the keys it leads
// (pm_wmerge), encodes its receipts (pm_wrcpt), then publishes its done
// word for the committer (pm_ready).
@span(mem, memn) fn pm_wfinish(mem: u64, memn: u64, w: u64, nw: u64, n: u64, gen: u64, ro: u64, room: u64, ok: u64) -> u64 {
    if pm_sh == 0 || w >= PM_MAXW {
        return 0;
    }
    let bad = 53;
    if ok == 1 {
        bad = pm_wmerge(pm_wt(w), w, nw, gen);
    }
    if bad == 0 {
        pm_wrcpt(mem, memn, w, n, ro, room, gen);
    }
    let c = pm_shg();
    store64(c + 2048 + 16 * w + 8, bad);
    store64(c + 2048 + 16 * w, gen);
    return 0;
}

// The shared word worker w's waiters sleep on (node/import.tl
// imp_pm_sleep): its table's (k 0) or its merge's (k 1) generation.
fn pm_word(w: u64, k: u64) -> u64 {
    return wadd(pm_shg(), 2048 * (k & 1) + 16 * (w % PM_MAXW));
}

// The first of nw workers' words of kind k (pm_word) that does not hold g
// yet; 0 once all do.
fn pm_wfirst(nw: u64, k: u64, g: u64) -> u64 {
    let c = pm_shg() + 2048 * (k & 1);
    let v = 0;
    while v < nw && v < PM_MAXW fuel PM_MAXW {
        if load64(c + 16 * v) != g {
            return wadd(c, 16 * v);
        }
        v = v + 1;
    }
    return 0;
}

// Folds entry x of worker w (bit, its pm_bit) into the merged entry ge
// (pm_zero'd, then folded in worker order): the masks, the base, the
// merged value (the base plus each worker's change; for the ring pointer
// the largest written), the summed debits and the least slack plus that
// worker's own debits.
@span(ge, PM_E, x, PM_E) fn pm_fold(ge: u64, x: u64, bit: u64) -> u64 {
    let t = bufaddr(pm_t);
    let f = load64(x + 224);
    let gf = load64(ge + 224);
    let first = 0;
    if load64(ge + 232) == 0 {
        first = 1;
        store64(ge, load64(x));
    }
    store64(ge + 232, load64(ge + 232) | bit);
    if (f & PM_F_WR) != 0 {
        store64(ge + 240, load64(ge + 240) | bit);
    }
    if (f & PM_F_EXW) != 0 {
        store64(ge + 248, load64(ge + 248) | bit);
    }
    if (f & PM_F_EXR) != 0 {
        store64(ge + 256, load64(ge + 256) | bit);
    }
    if (f & PM_F_ADD) != 0 {
        store64(ge + 264, load64(ge + 264) | bit);
    }
    if (f & PM_F_RING) != 0 {
        gf = gf | PM_F_RING;
        if (f & PM_F_WR) != 0 && px_lt32(ge + 64, x + 64) == 1 {
            ev_move(ge + 64, x + 64, 32);    // the last expiring transaction's
        }
    } else if first == 1 {
        ev_move(ge + 96, x + 96, 32);
        if (f & PM_F_WR) != 0 {
            ev_move(ge + 64, x + 64, 32);
        } else {
            ev_move(ge + 64, x + 96, 32);
        }
        ev_move(ge + 128, x + 128, 32);
        if (f & PM_F_NEED) != 0 {
            px_dadd(ge + 160, x + 160, x + 128, t + 64);
            gf = gf | PM_F_NEED;
        }
    } else {
        if px_eq32(ge + 96, x + 96) == 0 {
            gf = gf | PM_F_BAD;
        }
        if (f & PM_F_WR) != 0 {
            px_dsub(t, x + 64, x + 96, t + 64);
            px_dadd(ge + 64, ge + 64, t, t + 64);
        }
        px_dadd(ge + 128, ge + 128, x + 128, t + 64);
        if (f & PM_F_NEED) != 0 {
            px_dadd(t, x + 160, x + 128, t + 64);
            if (gf & PM_F_NEED) == 0 || px_lt32(t, ge + 160) == 1 {
                ev_move(ge + 160, t, 32);
            }
            gf = gf | PM_F_NEED;
        }
    }
    store64(ge + 224, gf);
    return 0;
}

// The entry index + 1 of x's key in table tb (0: none), never inserting.
@span(tb, PM_TB, x, PM_E) fn pm_find(tb: u64, x: u64) -> u64 {
    let h = load64(x + 312);
    let i = h & (PM_CN - 1);
    let tg = h >> 32;
    let c = 0;
    while c < PM_CN fuel PM_CN {
        let y = pm_cell(tb, PM_TB, i);
        if y == 0 {
            return 0;
        }
        if (y >> 32) == tg {
            let ix = y & 4294967295;
            if ix != 0 && ix <= PM_EMAX {
                let e2 = pm_ent(tb, PM_TB, PM_EO, ix - 1);
                if px_bw_same(e2, load64(x), x + 8, x + 32) == 1 {
                    return ix;
                }
            }
        }
        i = (i + 1) & (PM_CN - 1);
        c = c + 1;
    }
    return 0;
}

// Worker w of nw, its table of generation gen in: once every worker's is,
// each key of its own table either only it touched (written as it is) or
// several did, and then the lowest of them merges the others' entries into
// its own (pm_fold, pm_rule) and writes it; the entries to write go to its
// list. 0, else why the block cannot merge. Only the merging worker writes
// a shared key's entry, and only its own, so the tables are read while
// others merge.
@span(tb, PM_TB) fn pm_wmerge(tb: u64, w: u64, nw: u64, gen: u64) -> u64 {
    if nw > PM_MAXW || w >= nw {
        return 51;
    }
    let c = pm_shg();
    let v = 0;
    while v < nw && v < PM_MAXW fuel PM_MAXW {
        if load64(c + 16 * v) != gen {
            return 53;                   // a worker's table not in (node/import.tl imp_pm_bar timed out)
        }
        if load64(c + 16 * v + 8) != 0 {
            return 52;                   // another worker's records do not fold
        }
        v = v + 1;
    }
    let xe = wadd(load64(tb + 8), load64(tb + 16));
    let sc = bufaddr(pm_sc);
    let ne = load64(tb);
    let nl = 0;
    let j = 0;
    while j < ne && j < PM_EMAX fuel PM_EMAX {
        let x = pm_ent(tb, PM_TB, PM_EO, j);
        let lead = 1;
        let shared = 0;
        let u = 0;
        while u < nw && u < PM_MAXW fuel PM_MAXW {
            if u != w && pm_find(pm_wt(u), x) != 0 {
                shared = 1;
                if u < w {
                    lead = 0;
                }
            }
            u = u + 1;
        }
        let f = load64(x + 224);
        if shared == 0 {
            if (f & PM_F_RING) != 0 && (f & PM_F_WR) != 0 && pm_beu(x + 64) != xe {
                return 31;
            }
        } else if lead == 1 {
            pm_zero(sc);
            u = 0;
            while u < nw && u < PM_MAXW fuel PM_MAXW {
                let tu = pm_wt(u);
                let iu = j + 1;
                if u != w {
                    iu = pm_find(tu, x);
                }
                if iu != 0 {
                    pm_fold(sc, pm_ent(tu, PM_TB, PM_EO, iu - 1), pm_bit(u));
                }
                u = u + 1;
            }
            let r = pm_rule(sc, xe);
            if r != 0 {
                pm_wa = w_bswap(load64(x + 8));
                pm_wm = load64(sc + 232) | (load64(sc + 240) << 16) | (load64(sc + 256) << 32);
                return r;
            }
            ev_move(x + 64, sc + 64, 32);    // the merged value
            if load64(sc + 240) != 0 {
                f = f | PM_F_WR;
            }
        }
        if lead == 1 && (f & PM_F_WR) != 0 && load64(x) != PM_K_AST && nl < PM_EMAX {
            store64(tb + PM_LS + 8 * nl, j);
            nl = nl + 1;
        }
        j = j + 1;
    }
    store64(tb + 32, nl);
    return 0;
}

// 0 when merged entry ge stands for serial execution (xe: the ring pointer
// at block start plus the block's expiring transactions), else why not.
@span(ge, PM_E) fn pm_rule(ge: u64, xe: u64) -> u64 {
    let f = load64(ge + 224);
    if (f & PM_F_RING) != 0 {
        if load64(ge + 240) != 0 && pm_beu(ge + 64) != xe {
            return 31;
        }
        return 0;
    }
    if load64(ge) == PM_K_AST {
        let o = load64(ge + 240) | load64(ge + 256);
        if load64(ge + 256) != 0 && load64(ge + 240) != 0 && o != 0 && (o & (o - 1)) != 0 {
            return 35;                   // storage one worker found missing, another wrote
        }
        return 0;
    }
    let wm = load64(ge + 232);
    if wm == 0 || (wm & (wm - 1)) == 0 || load64(ge + 240) == 0 {
        return 0;                        // one worker's, or only read
    }
    if load64(ge) != PX_W_SLOT || load64(ge + 248) != 0 || load64(ge + 256) != 0 || load64(ge + 264) != wm || (f & PM_F_BAD) != 0 {
        return 32;                       // several workers', not all as a delta window
    }
    if (f & PM_F_NEED) != 0 && px_lt32(ge + 160, ge + 128) == 1 {
        return 33;                       // a worker's slack short of the others' debits
    }
    if pm_lo128(ge + 64) == 0 {
        return 34;
    }
    return 0;
}

// Committer, a parallel build's workers forked (node/import.tl
// imp_pm_plan, which waits on pm_ready): 1 when every worker's table of
// generation gen is merged, 0 while one is not, 2 when one did not come in
// within twice PM_WAIT_US (the block then takes the per-record commit).
fn pm_ready(nw: u64, gen: u64) -> u64 {
    if pm_sh == 0 || nw == 0 || nw > PM_MAXW {
        pm_t0 = 0;
        return 2;
    }
    pm_g = gen;
    let now = imp_now_us();
    if pm_t0 == 0 {
        pm_t0 = now;
    }
    let c = pm_shg();
    let w = 0;
    while w < nw && w < PM_MAXW fuel PM_MAXW {
        if load64(c + 2048 + 16 * w) != gen {
            if now > wadd(pm_t0, 2 * PM_WAIT_US) {
                pm_t0 = 0;
                return 2;
            }
            return 0;
        }
        w = w + 1;
    }
    if now >= pm_t0 {
        pm_wus = wadd(pm_wus, now - pm_t0);
    }
    pm_t0 = 0;
    return 1;
}

// Committer, every worker's table in (pm_ready 1), or ok 0 (a worker did
// not come in, or died: reason 54): 1 when the block's n transactions
// merge (headers at mem; sys and skip its system and skip flags), 0 when
// they take the per-record commit. With rq 0 (the committer builds the
// receipts trie, node/import.tl imp_rq_on) and every receipt the workers'
// (pm_rplan), worker 0's receipts root and bloom stand for the block's.
@span(mem, memn, sys, sysn, skip, skipn) fn pm_plan(mem: u64, memn: u64, nw: u64, n: u64, sys: u64, sysn: u64, skip: u64, skipn: u64, ok: u64, rq: u64) -> u64 {
    pm_rm = 0;
    pm_rok = 0;
    if ok != 1 {
        pm_why = 54;
        pm_nfall = wadd(pm_nfall, 1);
        return 0;
    }
    let now = pm_clk();
    let r = pm_plan1(mem, memn, nw, n, sys, sysn, skip, skipn);
    if r == 0 && rq == 0 {
        pm_rm = pm_rplan(mem, memn, n);
    }
    let t1 = pm_clk();
    if t1 >= now {
        pm_pus = wadd(pm_pus, t1 - now);
    }
    pm_t1 = t1;
    if r != 0 {
        pm_why = r;
        pm_nfall = wadd(pm_nfall, 1);
        return 0;
    }
    pm_nblk = wadd(pm_nblk, 1);
    return 1;
}

@span(mem, memn, sys, sysn, skip, skipn) fn pm_plan1(mem: u64, memn: u64, nw: u64, n: u64, sys: u64, sysn: u64, skip: u64, skipn: u64) -> u64 {
    let c = pm_shg();
    let w = 0;
    while w < nw && w < PM_MAXW fuel PM_MAXW {
        let b = load64(c + 2048 + 16 * w + 8);
        if b != 0 {
            return b;
        }
        w = w + 1;
    }
    let k = 0;
    while k < n && k < PM_TXMAX fuel PM_TXMAX {
        let ho = PM_PXHDR * k;
        if ho > memn || memn - ho < PM_PXHDR || k >= sysn || k >= skipn {
            exit(70);
        }
        let h = mem + ho;
        let tag = load64(h + 64);
        // every transaction a worker's record
        if load8(sys + k) != 0 {
            return 41;
        }
        if load8(skip + k) != 0 {
            return 42;
        }
        if load64(h) != 1 {
            return 43;
        }
        if (tag & 255) == 0 || (tag & 255) > nw {
            return 44;
        }
        k = k + 1;
    }
    pm_nw = nw;
    return 0;
}

// Committer, merged block: transaction k's record (header k at mem) gives
// its status, gas and logs (px_rdone), its sender from the header when
// still due (need, snd: node/import.tl imp_px_need, imp_senders), its
// logs bloom in pm_rb.
@span(mem, memn, env, 8, need, PM_TXMAX, snd, 2097152) fn pm_tx(mem: u64, memn: u64, k: u64, env: u64, need: u64, snd: u64) -> u64 {
    if k >= PM_TXMAX {
        exit(70);
    }
    let ho = PM_PXHDR * k;
    if ho > memn || memn - ho < PM_PXHDR {
        exit(70);
    }
    let h = mem + ho;
    if load8(need + k) == 1 {
        ev_move(snd + 32 * k, h + 32, 20);
        store8(need + k, 0);
    }
    let ro = load64(h + 8);
    let rl = load64(h + 16);
    if ro > memn || memn - ro < rl {
        exit(70);
    }
    imp_px_mt = 0;
    imp_px_rep = wadd(imp_px_rep, 1);
    pm_rv = 0;
    let rce = pm_shg() + PM_RCO + PM_RCE * k;
    if load64(rce + 8) != 0 {
        pm_rv = rce;
        pm_nrc = wadd(pm_nrc, 1);
    }
    imp_px_rb = 0;
    if load8(h + 54) == 1 {
        let left = memn - ro;
        if left >= wadd(rl, 256) {
            imp_px_rb = wadd(mem, wadd(ro, rl));
        }
    }
    return px_rdone(mem_sl(mem, memn, ro, rl), rl, env);
}

// Committer, after a merged block's transactions: the merged keys written
// to the node (IF_OK), or, when the build stopped at transaction cut < n,
// the records it kept replayed in order instead, each read checked. In
// root mode (pm_rm) worker 0's receipts root and the block's bloom (into
// bl, 256 bytes) once it gives them whole for every transaction, else the
// workers' receipts of the kept ones put in the receipts trie here.
@span(mem, memn, env, 8, bl, 256) fn pm_end(mem: u64, memn: u64, cut: u64, n: u64, env: u64, bl: u64) -> u64 {
    let t0 = pm_clk();
    if t0 >= pm_t1 {
        pm_lus = wadd(pm_lus, t0 - pm_t1);
    }
    let r = IF_OK;
    if cut < n {
        pm_ncut = wadd(pm_ncut, 1);
        let k = 0;
        while k < cut && k < PM_TXMAX fuel PM_TXMAX {
            let ho = PM_PXHDR * k;
            if ho > memn || memn - ho < PM_PXHDR {
                exit(70);
            }
            let h = mem + ho;
            let ro = load64(h + 8);
            let rl = load64(h + 16);
            if ro > memn || memn - ro < rl {
                exit(70);
            }
            exec_par_full(1);
            let rc = exec_par_commit(mem_sl(mem, memn, ro, rl), rl, env);
            exec_par_full(0);
            if rc != IF_OK {
                return IF_UNAVAILABLE;
            }
            k = k + 1;
        }
    } else {
        r = pm_apply();
    }
    if pm_rm == 1 {
        pm_rm = 0;
        let c = pm_shg();
        if cut >= n && pm_rwait() == 1 {
            ev_move(bl, c + PM_RR + 48, 256);
            ev_move(bufaddr(pm_rroot), c + PM_RR + 16, 32);
            pm_rok = 1;
            pm_nrr = wadd(pm_nrr, 1);
        } else {
            pm_rput(mem, memn, cut, bl);
        }
    }
    let t1 = pm_clk();
    if t1 >= t0 {
        pm_aus = wadd(pm_aus, t1 - t0);
    }
    return r;
}

// The committer's clock for the merge timers: thread CPU time with
// TL_PAR_TIME=2 (handler_par_tail.tl px_now), else the monotonic clock.
fn pm_clk() -> u64 {
    if px_tim != 0 {
        return px_now();
    }
    return imp_now_us();
}

// Committer (node/import.tl imp_receipt_put): 1 in root mode, where the
// receipt is worker 0's (nothing to put in the trie, no bloom to add).
fn pm_rskip() -> u64 {
    if pm_rm != 1 {
        return 0;
    }
    pm_rv = 0;
    imp_px_rb = 0;
    imp_px_rt = 0;
    return 1;
}

// Committer, after the receipts trie's root (node/import.tl): worker 0's
// root in its place when pm_end took it.
@span(out32, 32) fn pm_rtake(out32: u64) -> u64 {
    if pm_rok == 1 {
        ev_move(out32, bufaddr(pm_rroot), 32);
    }
    pm_rok = 0;
    return 0;
}

// Committer: 1 once worker 0 gave this block's receipts root whole (its
// word at PM_RR holds pm_g), 0 when it did not, or not within PM_WAIT_US.
fn pm_rwait() -> u64 {
    let c = pm_shg();
    let t0 = imp_now_us();
    let i = 0;
    while load64(c + PM_RR) != pm_g fuel 18446744073709551615 {
        i = wadd(i, 1);
        if (i & 63) == 0 && imp_now_us() > wadd(t0, PM_WAIT_US) {
            return 0;
        }
        nd_yield();
    }
    if load64(c + PM_RR + 8) == 1 {
        return 1;
    }
    return 0;
}

// Committer, merged block of n transactions (headers at mem), after
// pm_plan1: 1 when every receipt is one the workers encoded for this
// generation (pm_wrcpt: its length, its type from pm_ty, its cumulative gas
// the sum of the records' gas in block order, its record's bloom there).
@span(mem, memn) fn pm_rplan(mem: u64, memn: u64, n: u64) -> u64 {
    let c = pm_shg();
    let cum = 0;
    let k = 0;
    while k < n && k < PM_TXMAX fuel PM_TXMAX {
        let ho = PM_PXHDR * k;
        if ho > memn || memn - ho < PM_PXHDR {
            exit(70);
        }
        let h = mem + ho;
        let e = c + PM_RCO + PM_RCE * k;
        let rof = load64(h + 8);
        let rl = load64(h + 16);
        if load8(h + 54) != 1 || rl < 32 || rof > memn || memn - rof < rl {
            return 0;
        }
        cum = wadd(cum, load64(mem_sl(mem, memn, rof, rl) + 16));
        let ro = load64(e);
        let el = load64(e + 8);
        if el < 2 || load64(e + 16) != cum || load64(e + 24) / 512 != pm_g || ro > memn || memn - ro < el {
            return 0;
        }
        k = k + 1;
    }
    return 1;
}

// Committer, root mode left (a cut build, or worker 0's root missing): the
// receipts of transactions [0, cut) the workers encoded (pm_rplan checked
// them) into the receipts trie, keys rlp(k) as imp_receipt_put's, and
// their records' blooms into bl.
@span(mem, memn, bl, 256) fn pm_rput(mem: u64, memn: u64, cut: u64, bl: u64) -> u64 {
    let c = pm_shg();
    let k = 0;
    while k < cut && k < PM_TXMAX fuel PM_TXMAX {
        pm_rone(mem, memn, c, k);
        pm_bor(mem, memn, k, bl);
        k = k + 1;
    }
    return 0;
}

// Transaction k's receipt (its receipts table entry in c) into the trie.
@span(mem, memn, c, PM_SHB) fn pm_rone(mem: u64, memn: u64, c: u64, k: u64) -> u64 {
    if k >= PM_TXMAX {
        exit(70);
    }
    let e = c + PM_RCO + PM_RCE * k;
    let ro = load64(e);
    let rl = load64(e + 8);
    if rl < 2 || ro > memn || memn - ro < rl {
        exit(70);
    }
    let kb = bufaddr(pm_t);
    let kl = pm_rlpu(kb, 128, k);
    if kl > 9 {
        exit(70);
    }
    let q = mem_sl(mem, memn, ro, rl);
    if (load64(e + 24) & 511) < 256 {
        return trie_put(kb, kl, q, rl);
    }
    let vl = wsub(rl, 1);
    return trie_put(kb, kl, mem_sl(q, rl, 1, vl), vl);
}

// Transaction k's record's logs bloom (after its record, header k at mem)
// or'd into bl.
@span(mem, memn, bl, 256) fn pm_bor(mem: u64, memn: u64, k: u64, bl: u64) -> u64 {
    let ho = PM_PXHDR * k;
    if k >= PM_TXMAX || ho > memn || memn - ho < PM_PXHDR {
        exit(70);
    }
    let h = mem + ho;
    let rof = load64(h + 8);
    let rl = load64(h + 16);
    if rof > memn || memn - rof < rl {
        exit(70);
    }
    let b = mem_sl(mem, memn, wadd(rof, rl), 256);
    let i = 0;
    while i <= 248 fuel 32 {
        store64(bl + i, load64(bl + i) | load64(b + i));
        i = i + 8;
    }
    return 0;
}

// Worker 0, its done word published (node/import.tl imp_px_child_aff),
// warm build gen of n transactions (headers at mem): once every worker's
// done word is in, the receipts root of the receipts they encoded
// (pm_wrcpt) and the block's logs bloom into the control page at PM_RR for
// the committer (pm_end), then its generation; its whole word 0 when a
// worker refused or did not come in, or a receipt is not there.
@span(mem, memn) fn pm_wroot(mem: u64, memn: u64, w: u64, nw: u64, n: u64, gen: u64) -> u64 {
    if pm_sh == 0 || w != 0 || nw == 0 || nw > PM_MAXW || n == 0 || n > PM_TXMAX {
        return 0;
    }
    let c = pm_shg();
    if load64(c + PM_RCO + 24) / 512 != gen {
        return 0;                    // no types for this build (not a warm one)
    }
    let ok = pm_wroot1(mem, memn, c, nw, n, gen);
    store64(c + PM_RR + 8, ok);
    store64(c + PM_RR, gen);         // last: the committer takes it (pm_rwait)
    return 0;
}

@span(mem, memn, c, PM_SHB) fn pm_wroot1(mem: u64, memn: u64, c: u64, nw: u64, n: u64, gen: u64) -> u64 {
    let t0 = imp_now_us();
    let v = 0;
    let i = 0;
    while v < nw && v < PM_MAXW fuel 18446744073709551615 {
        if load64(c + 2048 + 16 * v) == gen {
            if load64(c + 2048 + 16 * v + 8) != 0 {
                return 0;
            }
            v = v + 1;
        } else {
            i = wadd(i, 1);
            if (i & 63) == 0 && imp_now_us() > wadd(t0, PM_WAIT_US) {
                return 0;
            }
            nd_yield();
        }
    }
    let bl = c + PM_RR + 48;
    let j = 0;
    while j <= 248 fuel 32 {
        store64(bl + j, 0);
        j = j + 8;
    }
    let cum = 0;
    let k = 0;
    while k < n && k < PM_TXMAX fuel PM_TXMAX {
        let ho = PM_PXHDR * k;
        if ho > memn || memn - ho < PM_PXHDR {
            exit(70);
        }
        let h = mem + ho;
        let e = c + PM_RCO + PM_RCE * k;
        let rof = load64(h + 8);
        let rl = load64(h + 16);
        let ro = load64(e);
        let el = load64(e + 8);
        if load64(h) != 1 || load8(h + 54) != 1 || rl < 32 || rof > memn || memn - rof < rl || wsub(memn - rof, rl) < 256 {
            return 0;
        }
        cum = wadd(cum, load64(mem_sl(mem, memn, rof, rl) + 16));
        if el < 2 || load64(e + 16) != cum || load64(e + 24) / 512 != gen || ro > memn || memn - ro < el {
            return 0;
        }
        pm_bor(mem, memn, k, bl);
        k = k + 1;
    }
    trie_begin();
    k = 0;
    while k < n && k < PM_TXMAX fuel PM_TXMAX {
        pm_rone(mem, memn, c, k);
        k = k + 1;
    }
    trie_root(c + PM_RR + 16);
    return 1;
}

// Committer, posting warm build g (node/import.tl imp_wm_hand):
// transaction k's receipt type (dec_txl_rtype; 256: no type byte) in its
// receipts table entry, tagged with the build's merge generation, for the
// workers' receipts (pm_wrcpt) and worker 0's root (pm_wroot).
fn pm_ty(k: u64, ty: u64, g: u64) -> u64 {
    if pm_sh == 0 || k >= PM_TXMAX {
        return 0;
    }
    store64(pm_shg() + PM_RCO + PM_RCE * k + 24, wadd(wmul(imp_pm_gen(g, 0), 512), ty & 511));
    return 0;
}

// Prefetch stage s for list entry j of table tb (nl entries): a slot
// write's cell (0) or record (1) in the committer's state (state_sprefetch),
// the account record found at stage 0 (px_hint_find) kept at 360.
@span(tb, PM_TB) fn pm_apf(tb: u64, nl: u64, j: u64, s: u64) -> u64 {
    if j >= nl || j >= PM_EMAX {
        return 0;
    }
    let e = pm_ent(tb, PM_TB, PM_EO, load64(tb + PM_LS + 8 * j) & (PM_EMAX - 1));
    if load64(e) == PX_W_SLOT {
        if s == 0 {
            store64(e + 360, px_hint_find(e + 8, 0));   // the account record, for stage 1 too
        }
        state_sprefetch(load64(e + 360), e + 32, s);
    }
    return 0;
}

const PM_PFD = 8;                // pm_apply prefetches this many writes ahead (cells twice as far)

fn pm_apply() -> u64 {
    let w = 0;
    while w < pm_nw && w < PM_MAXW fuel PM_MAXW {
        let tb = pm_wt(w);
        let nl = load64(tb + 32);
        let j = 0;
        while j < nl && j < PM_EMAX fuel PM_EMAX {
            pm_apf(tb, nl, wadd(j, 2 * PM_PFD), 0);
            pm_apf(tb, nl, wadd(j, PM_PFD), 1);
            let e = pm_ent(tb, PM_TB, PM_EO, load64(tb + PM_LS + 8 * j) & (PM_EMAX - 1));
            let s = IF_OK;
            if load64(e) == PX_W_SLOT {
                if (load64(e + 224) & PM_F_HS) != 0 {
                    state_hslot_offer(e + 32, e + 328);
                    pm_nhs = wadd(pm_nhs, 1);
                }
                s = tp_if_sstore(e + 8, e + 32, e + 64);
            } else if load64(e) == PX_W_ACCT {
                s = tp_if_set_account(e + 8, load64(e + 272), e + 64, e + 280);
            }
            if s != IF_OK {
                return IF_UNAVAILABLE;
            }
            pm_nkeys = wadd(pm_nkeys, 1);
            j = j + 1;
        }
        w = w + 1;
    }
    px_dirty = 1;
    return IF_OK;
}


// ---- receipts (pm_wrcpt) ----------------------------------------------------

// The RLP of v as an integer item at p (room bytes): its length (0: no room).
@span(p, room) fn pm_rlpu(p: u64, room: u64, v: u64) -> u64 {
    if room < 9 {
        return 0;
    }
    if v == 0 {
        store8(p, 128);
        return 1;
    }
    if v < 128 {
        store8(p, v);
        return 1;
    }
    let nb = 0;
    let x = v;
    while x != 0 && nb < 8 fuel 8 {
        nb = nb + 1;
        x = x >> 8;
    }
    store8(p, 128 + nb);
    let i = 0;
    let sh = wmul(8, wsub(nb, 1));
    while i < nb && i < 8 fuel 8 {
        store8(p + 1 + i, (v >> (sh & 63)) & 255);
        sh = wsub(sh, 8);
        i = i + 1;
    }
    return 1 + nb;
}

// Receipt of record rec (n bytes; its logs bloom at bl, 256 bytes) with
// cumulative gas cum, encoded at p (room bytes) after its type byte ty
// (0 when not known yet): the bytes used, the type byte's included (0: no
// room).
@span(rec, n, bl, 256, p, room) fn pm_renc(rec: u64, n: u64, bl: u64, p: u64, room: u64, cum: u64, ty: u64) -> u64 {
    if rec >= PX_RMAX || n >= PX_NMAX || n < 32 {
        exit(70);
    }
    let lo = load64(rec + 24);
    if lo > n || n - lo < 8 {
        exit(70);
    }
    let ll = load64(rec + lo);
    let left = n - lo;
    if left < 8 || ll > left - 8 {
        exit(70);
    }
    let lg = ll;
    if ll == 0 {
        lg = 1;                      // the empty log list
    }
    if room < 300 || room - 300 < lg {
        return 0;
    }
    // the items after the list header: status, cumulative gas, bloom, logs
    let t = bufaddr(pm_t);
    let sl = 1;
    let cl = pm_rlpu(t, 128, cum);
    let pl = sl + cl + 259 + lg;
    let hl = 1;
    if pl >= 56 {
        hl = 3;                      // 0xf9 and two length bytes: pl < 65536 (room checked below)
        if pl >= 65536 {
            return 0;
        }
    }
    let used = 1 + hl + pl;
    if used > room {
        return 0;
    }
    store8(p, ty & 255);
    let o = 1;
    if pl < 56 {
        store8(p + 1, 192 + pl);
    } else {
        store8(p + 1, 249);
        store8(p + 2, (pl >> 8) & 255);
        store8(p + 3, pl & 255);
    }
    o = 1 + hl;
    if load64(rec + 8) == 1 {
        store8(p + o, 1);
    } else {
        store8(p + o, 128);
    }
    o = o + 1;
    ev_move(p + o, t, cl);
    o = o + cl;
    store8(p + o, 185);              // the bloom: a 256-byte string
    store8(p + o + 1, 1);
    store8(p + o + 2, 0);
    ev_move(p + o + 3, bl, 256);
    o = o + 259;
    if ll == 0 {
        store8(p + o, 192);
    } else {
        ev_move(p + o, rec + lo + 8, ll);
    }
    return used;
}

// Worker w, every worker's records in (pm_wmerge): its transactions'
// receipts (headers at mem; its region's free bytes from offset ro, room
// bytes), each one's offset, length and cumulative gas in the receipts
// table. A transaction whose record or bloom is not there stops it: the
// committer then encodes that one and every later one itself.
@span(mem, memn) fn pm_wrcpt(mem: u64, memn: u64, w: u64, n: u64, ro: u64, room: u64, gen: u64) -> u64 {
    let c = pm_shg();
    let cum = 0;
    let pos = 0;
    let stop = 0;
    let k = 0;
    while k < n && k < PM_TXMAX fuel PM_TXMAX {
        let ho = PM_PXHDR * k;
        if ho > memn || memn - ho < PM_PXHDR {
            exit(70);
        }
        let h = mem + ho;
        let rco = PM_RCO + PM_RCE * k;
        let own = 0;
        if (load64(h + 64) & 255) == w + 1 {
            own = 1;
            store64(c + rco + 8, 0);
        }
        if load64(h) != 1 || load8(h + 54) != 1 {
            stop = 1;                    // this and every later one the committer's
        }
        if stop == 0 {
            let rof = load64(h + 8);
            let rl = load64(h + 16);
            if rof > memn || memn - rof < rl {
                exit(70);
            }
            let rleft = memn - rof;
            if rl < 32 || rleft < rl || rleft - rl < 256 {
                exit(70);
            }
            let rec = mem_sl(mem, memn, rof, rl);
            cum = wadd(cum, load64(rec + 16));
            if own == 1 {
                if pos > room {
                    exit(70);
                }
                let rm = room - pos;
                let bl = mem_sl(mem, memn, wadd(rof, rl), 256);
                let dst = mem_sl(mem, memn, wadd(ro, pos), rm);
                let tw = load64(c + rco + 24);
                let ty = 0;
                if tw / 512 == gen && (tw & 511) < 256 {
                    ty = tw & 511;               // its type byte (pm_ty)
                }
                let u = pm_renc(rec, rl, bl, dst, rm, cum, ty);
                if u == 0 {
                    stop = 1;
                } else {
                    store64(c + rco, wadd(ro, pos));
                    store64(c + rco + 16, cum);
                    store64(c + rco + 8, u);
                    pos = wadd(pos, (u + 7) / 8 * 8);
                }
            }
        }
        k = k + 1;
    }
    return 0;
}

// The summary's merge counters (node/import.tl imp_px_summary).
fn pm_summary() -> u64 {
    if pm_sh == 0 {
        return 0;
    }
    let s = bufaddr(pm_lbl);
    imp_px_put(mem_sl(s, 128, 0, 11), 11);
    put_num(pm_nblk);
    imp_px_put(mem_sl(s, 128, 11, 9), 9);
    put_num(pm_nfall);
    imp_px_put(mem_sl(s, 128, 20, 8), 8);
    put_num(pm_why);
    imp_px_put(mem_sl(s, 128, 20, 1), 1);
    put_num(pm_wa);
    imp_px_put(mem_sl(s, 128, 20, 1), 1);
    put_num(pm_wm);
    imp_px_put(mem_sl(s, 128, 28, 8), 8);
    put_num(pm_ncut);
    imp_px_put(mem_sl(s, 128, 36, 12), 12);
    put_num(pm_wus);
    imp_px_put(mem_sl(s, 128, 48, 12), 12);
    put_num(pm_pus);
    imp_px_put(mem_sl(s, 128, 60, 12), 12);
    put_num(pm_lus);
    imp_px_put(mem_sl(s, 128, 72, 13), 13);
    put_num(pm_aus);
    imp_px_put(mem_sl(s, 128, 85, 9), 9);
    put_num(pm_nkeys);
    imp_px_put(mem_sl(bufaddr(pm_lbl2), 32, 0, 9), 9);
    put_num(pm_nrc);
    imp_px_put(mem_sl(bufaddr(pm_lbl2), 32, 9, 7), 7);
    put_num(pm_nhs);
    imp_px_put(mem_sl(bufaddr(pm_lbl2), 32, 16, 10), 10);
    put_num(pm_nrr);
    return 0;
}
