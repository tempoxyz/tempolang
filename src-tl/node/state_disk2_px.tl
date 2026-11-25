// state_disk2_px.tl: STATE_FILES=disk2's store reads shared by TL_PAR's
// workers with the builder (prefix sd2x_). A worker (node/vpx.tl, a forked
// reader: node/state_disk2_rd.tl) that reads an account or a slot from the
// store puts what it read in its own table here, a shared mapping made at
// open; the node, missing the same key in its tables (st_back ST_BK_ACCT /
// ST_BK_SLOT), takes it from there instead of reading the store again. So a
// record the builder replays (node/import.tl imp_px_exec) no longer costs it
// the store reads of the keys it writes: the worker paid them.
//
// Why a worker's read is the node's: a forked reader's tables hold every
// key a block wrote since the open (copied at the fork, or replayed from
// the mirror), and its store view holds every commit before that, so it
// asks the store only for a key no block since wrote, and gets its value at
// the last block it committed (ST_BK_FINAL, replayed). The node asks the
// store only for a key its own tables lack, which no block since its last
// commit wrote either (an open block's writes, kept overlays and the
// commits since are in its tables; it empties them only at a commit,
// sd2e_evict). So both read a key's value at their last commit, and an
// entry is taken only when it was put at the node's last commit: each is
// tagged with its writer's last committed block + 1 (sd2x_head).
//
// A table has one writer (worker w, imp_px_role w + 1) and the node reads
// it. An entry is written tag 0 first, then its fields, then its tag (x86
// TSO: a reader that sees the tag sees the fields); the writer reuses only
// an entry of another tag, or of the same key (the same value: a key read
// twice at one commit). The reader reads the tag, the key and value, then
// the tag again, and takes the entry when both tags are its own.
//
// Checked: the table keeps the span v2wd_shm maps.

const SD2X_W = 16;               // tables, one per worker (state_disk2.tl SD2_WSLOTS)
const SD2X_N = 32768;            // entries a table (a power of 2)
const SD2X_E = 256;              // entry: 0 tag, 8 kind, 16 rc, 24 address (32), 56 slot (32), 88 value (136)
const SD2X_PROBE = 8;
const SD2X_HDR = 4096;           // word w: 1 once worker w put an entry
const SD2X_TB = 134221824;       // SD2X_HDR + SD2X_W * SD2X_N * SD2X_E
const SD2X_ACCT = 1;
const SD2X_SLOT = 2;

var sd2x_tab: u64;               // 0, or the shared mapping (open, before anything forks)
var sd2x_head: u64;              // this process's last committed block + 1 (ST_BK_FINAL)
var sd2x_hits: u64;
var sd2x_misses: u64;
var sd2x_puts: u64;
var sd2x_lbl: [u8; 192] = "state_disk2: shared reads hits/misses/puts, pops/kept/staged, seal roots/imports/here/forks/wait_ms/dropped ahead-calls/posts/refused/ring-head ";
var sd2x_zk: [u8; 32];           // an account's key has no slot

// TL_SD2X_CHK=1: every entry the node takes is checked against the store
// (exit 89 when it differs).
var sd2x_chk: u64;
var sd2x_ck: [u8; 16] = "TL_SD2X_CHK=";
var sd2x_cb: [u8; 136];

// The tables, at open (node/state_disk2.tl sb_store_load).
fn sd2x_init() -> u64 {
    if sd2x_tab == 0 {
        sd2x_tab = v2wd_shm(SD2X_TB);
    }
    return 0;
}

var sd2x_m_bad: [u8; 48] = "\nstate_disk2: a shared read differs\n";

fn sd2x_bad() -> u64 {
    let i = 0;
    while i < 48 && sd2x_m_bad[i] != 0 fuel 48 {
        put(sd2x_m_bad[i]);
        i = i + 1;
    }
    flush();
    exit(89);
    return 0;
}

// TL_SD2X_CHK: the value taken (n bytes at v) is the store's (sd2x_cb).
@span(v, n) fn sd2x_same(v: u64, n: u64) -> u64 {
    if n > 136 || mem_eq(v, mpt_sl(bufaddr(sd2x_cb), 136, 0, n), n) == 0 {
        sd2x_bad();
    }
    return 0;
}

// A commit (ST_BK_FINAL of block b): entries of the commit before are stale.
fn sd2x_final(b: u64) -> u64 {
    sd2x_head = wadd(b, 1);
    if sd2x_tab != 0 && imp_px_role == 0 && sd2r_is() == 0 && (b & 63) == 0 && wadd(sd2x_hits, sd2x_misses) != 0 {
        let i = 0;
        while i < 192 && sd2x_lbl[i] != 0 fuel 192 {
            put(sd2x_lbl[i]);
            i = i + 1;
        }
        put_num(sd2x_hits);
        put(47);
        put_num(sd2x_misses);
        put(47);
        put_num(sd2x_puts);
        // kept-layer pops and finalizations kept / from staging (store/v2_wal.tl)
        put(32);
        put_num(v2u_stat(2));
        put(47);
        put_num(v2u_stat(1));
        put(47);
        put_num(sd2_commits);
        // TL_V2_SEAL2: roots by the sealer, imports, roots made here,
        // sealers forked, ms waited; ring notes dropped
        put(32);
        put_num(sl2_stat(0));
        put(47);
        put_num(sl2_stat(1));
        put(47);
        put_num(sl2_stat(2));
        put(47);
        put_num(sl2_stat(3));
        put(47);
        put_num(sl2_stat(4) / 1000000);
        put(47);
        put_num(v2r_sl_stat(0));
        // export bytes and import ms
        put(47);
        put_num(sl2_stat(5));
        put(47);
        put_num(sl2_stat(7) / 1000000);
        put(32);
        put_num(sd2_ahcalls);
        put(47);
        put_num(sd2_posts);
        put(47);
        put_num(sd2_pfail);
        put(47);
        put_num(v2r_rg_head());
        put(47);
        put_num(v2r_rgh0);
        put(10);
    }
    return 0;
}

@span(return, SD2X_TB) fn sd2x_tb() -> u64 {
    if sd2x_tab == 0 {
        exit(V2_HALT);
    }
    return sd2x_tab;
}

// Entry i of table w.
@span(return, SD2X_E) fn sd2x_ent(w: u64, i: u64) -> u64 {
    if w >= SD2X_W || i >= SD2X_N {
        exit(V2_HALT);
    }
    return mpt_sl(sd2x_tb(), SD2X_TB, SD2X_HDR + (w * SD2X_N + i) * SD2X_E, SD2X_E);
}

// The key's first entry (slot: 0 for an account).
@span(addr, 20, slot, 32) fn sd2x_hash(kind: u64, addr: u64, slot: u64) -> u64 {
    let h = wmul(pf_r64(addr, 20, 0) ^ wmul(pf_r64(addr, 20, 8), 11400714819323198485), 14029467366897019727);
    if kind == SD2X_SLOT {
        h = wmul(h ^ pf_r64(slot, 32, 0) ^ wmul(pf_r64(slot, 32, 24), 1609587929392839161), 11400714819323198485);
    }
    return (h >> 17) & (SD2X_N - 1);
}

// 1 when entry e holds the key.
@span(e, SD2X_E, addr, 20, slot, 32) fn sd2x_is(e: u64, kind: u64, addr: u64, slot: u64) -> u64 {
    if pf_r64(e, SD2X_E, 8) != kind || mem_eq(mpt_sl(e, SD2X_E, 24, 20), addr, 20) == 0 {
        return 0;
    }
    if kind == SD2X_SLOT && mem_eq(mpt_sl(e, SD2X_E, 56, 32), slot, 32) == 0 {
        return 0;
    }
    return 1;
}

// Worker w: the store's answer rc for the key, value its vlen bytes.
@span(addr, 20, slot, 32, val, vlen) fn sd2x_put(w: u64, kind: u64, addr: u64, slot: u64, rc: u64, val: u64, vlen: u64) -> u64 {
    if sd2x_tab == 0 || w >= SD2X_W || sd2x_head == 0 || vlen > 136 {
        return 0;
    }
    let tag = sd2x_head;
    let i0 = sd2x_hash(kind, addr, slot);
    let p = 0;
    while p < SD2X_PROBE fuel SD2X_PROBE {
        let e = sd2x_ent(w, (i0 + p) & (SD2X_N - 1));
        let t = pf_r64(e, SD2X_E, 0);
        if t == tag && sd2x_is(e, kind, addr, slot) == 1 {
            return 0;
        }
        if t != tag {
            pf_w64(e, SD2X_E, 0, 0);
            pf_w64(e, SD2X_E, 8, kind);
            pf_w64(e, SD2X_E, 16, rc);
            mem_copy(mpt_sl(e, SD2X_E, 24, 20), addr, 20);
            if kind == SD2X_SLOT {
                mem_copy(mpt_sl(e, SD2X_E, 56, 32), slot, 32);
            }
            mem_copy(mpt_sl(e, SD2X_E, 88, vlen), val, vlen);
            pf_w64(e, SD2X_E, 0, tag);
            pf_w64(sd2x_tb(), SD2X_TB, w * 8, 1);
            sd2x_puts = wadd(sd2x_puts, 1);
            return 0;
        }
        p = p + 1;
    }
    return 0;
}

// The node: the key's entry put at its own last commit, its value copied to
// out (vlen bytes): rc + 1, else 0 (read the store).
@span(addr, 20, slot, 32, out, vlen) fn sd2x_get(kind: u64, addr: u64, slot: u64, out: u64, vlen: u64) -> u64 {
    if sd2x_tab == 0 || sd2x_head == 0 || vlen > 136 {
        return 0;
    }
    let tag = sd2x_head;
    let i0 = sd2x_hash(kind, addr, slot);
    let w = 0;
    while w < SD2X_W fuel SD2X_W {
        if pf_r64(sd2x_tb(), SD2X_TB, w * 8) == 1 {
            let p = 0;
            while p < SD2X_PROBE fuel SD2X_PROBE {
                let e = sd2x_ent(w, (i0 + p) & (SD2X_N - 1));
                if pf_r64(e, SD2X_E, 0) == tag && sd2x_is(e, kind, addr, slot) == 1 {
                    let rc = pf_r64(e, SD2X_E, 16);
                    mem_copy(out, mpt_sl(e, SD2X_E, 88, vlen), vlen);
                    if pf_r64(e, SD2X_E, 0) == tag && sd2x_is(e, kind, addr, slot) == 1 {
                        sd2x_hits = wadd(sd2x_hits, 1);
                        return wadd(rc, 1);
                    }
                }
                p = p + 1;
            }
        }
        w = w + 1;
    }
    sd2x_misses = wadd(sd2x_misses, 1);
    return 0;
}

@total fn sd2x_stat(i: u64) -> u64 {
    if i == 0 {
        return sd2x_hits;
    }
    if i == 1 {
        return sd2x_misses;
    }
    return sd2x_puts;
}
