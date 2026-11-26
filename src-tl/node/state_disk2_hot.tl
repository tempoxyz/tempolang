// state_disk2_hot.tl: the expiring-nonce precompile's slots resident for
// STATE_FILES=disk2 (prefix sd2h_). Every transaction with an expiring
// nonce reads the precompile's ring[ptr], seen[ring[ptr]] and seen[new
// hash]; none is in the record tables the first time, so each was a store
// read (store/v2.tl v2_slot: the delta layers, the index, a page and its
// decode) on the node's thread, ~34 us a transaction between execution and
// selection (docs/REAL_STATE.md, "Build bench to load"). The ring is
// bounded by its capacity and the seen set by the ring, so the owner's
// slots are few enough to hold: at the first miss on the owner, every one
// of its slots in the store's view is loaded into a hash table by hashed
// slot (v2h_build), and every later miss on the owner is answered from it,
// a present slot with its value and any other as absent, with no store
// read and no keccak (the record holds its hashed slot).
//
// Why it is right: the table is the store's view when it was built. A key
// a block wrote since is in the record tables (the tables never drop a
// record between evictions), so it is never a miss; every other key holds
// in the store the value it had when the table was built (only this node
// writes the store). An eviction (node/state_disk2_ev.tl) empties the
// tables, so the table goes with them and is built again at the next miss.
// The same holds in a forked reader (the split mempool process: its tables
// hold every key a committed block wrote, node/state_disk2_rd.tl), which
// builds its own table (the mapping is wiped on fork, so a fork starts
// with an empty table and copies none of its page tables). Other forks of the node (TL_PAR workers, the
// speculative builder) do not use it. A check build (SD2H_CHECK 1) reads
// every answer from the store too and halts (exit 75) on a difference.

const SD2H_CHECK = 0;
const SD2H_ANY = 0;                 // 1 (tests): every owner, the table built again when the owner changes
const SD2H_TB0 = 67108864;          // table bytes at first (1M 64-byte cells)
const SD2H_B = 1073741824;          // the mapping: 16M cells, untouched past the bytes in use

var sd2h_mem: u64;                  // the table (private, wiped on fork), 0 before sd2h_init
var sd2h_pid: u64;                  // the process that mapped it
var sd2h_st: u64;                   // 0 not built, 1 built, 2 not held (too many slots, or a bad page)
var sd2h_tb: u64;                   // table bytes in use: the slots fill at most a quarter of its cells
var sd2h_n: u64;
var sd2h_hits: u64;
var sd2h_builds: u64;
var sd2h_ms: u64;
var sd2h_cmp: [u8; 32];
var sd2h_hk: [u8; 32];
var sd2h_fk: u64;              // the owner the table holds

@trusted("raw syscall: madvise(MADV_WIPEONFORK) of the SD2H_B-byte private anonymous mapping sd2h_mem names (mpt_block made it): a fork sees it zero and copies no page table of it") fn sd2h_wof() -> u64 {
    if sd2h_mem != 0 {
        syscall6(28, sd2h_mem, SD2H_B, 18, 0, 0, 0);
    }
    return 0;
}

@trusted("raw syscall: madvise(MADV_DONTNEED) of the SD2H_B-byte private anonymous mapping sd2h_mem names (mpt_block made it), which then reads as zeros") fn sd2h_zero() -> u64 {
    if sd2h_mem != 0 {
        syscall6(28, sd2h_mem, SD2H_B, 4, 0, 0, 0);
    }
    return 0;
}

// The table's mapping, made when the store opens (node/state_disk2.tl
// sb_store_load): the paths that execute blocks map nothing.
fn sd2h_init() -> u64 {
    if sd2h_mem == 0 {
        sd2h_mem = mpt_block(SD2H_B, 1);
        sd2h_wof();
    }
    sd2h_pid = sd2h_me();
    sd2h_st = 0;
    return 0;
}

@trusted("sd2h_mem is 0 (halts) or the SD2H_B-byte mapping mpt_block made (sd2h_init): returned with that span") @span(return, SD2H_B) fn sd2h_tab() -> u64 {
    if sd2h_mem == 0 {
        exit(75);
    }
    return sd2h_mem;
}

@total fn sd2h_me() -> u64 {
    return syscall6(39, 0, 0, 0, 0, 0, 0);
}

// The table bytes in use, SD2H_TB0 to SD2H_B.
@total fn sd2h_bytes() -> u64 {
    if sd2h_tb < SD2H_TB0 || sd2h_tb > SD2H_B {
        sd2h_tb = SD2H_TB0;
    }
    return sd2h_tb;
}

// An empty table in this process: 1, or 0 (not held) without a mapping.
fn sd2h_map() -> u64 {
    if sd2h_mem == 0 {
        sd2h_st = 2;
        sd2h_n = 0;
        sd2h_why(1);
        return 0;
    }
    sd2h_zero();
    sd2h_pid = sd2h_me();
    return 1;
}

// The table built for owner hk in this process: 1, or 0 when it is not held.
@span(hk, 32) fn sd2h_build(hk: u64) -> u64 {
    if sd2h_map() == 0 {
        return 0;
    }
    let t0 = sd2e_now();
    let n = V2_NONE;
    let t = 0;
    let again = 1;
    while again == 1 && t < 16 fuel 16 {
        sd2r_begin();
        let tb = sd2h_bytes();
        n = v2h_build(hk, mpt_sl(sd2h_tab(), SD2H_B, 0, tb), tb, tb / 256);
        again = sd2r_retry(t & 7);
        if again == 0 && n == V2_NONE && v2h_n > tb / 256 && tb < SD2H_B {
            // more slots than a quarter of the cells: twice the cells
            sd2h_tb = wadd(tb, tb);
            again = 1;
        }
        if again == 1 && sd2h_map() == 0 {
            // a reader met a reused page, or the table grows: build again
            // from an empty table
            return 0;
        }
        t = t + 1;
    }
    sd2h_ms = wadd(sd2h_ms, wsub(sd2e_now(), t0));
    if n == V2_NONE || again == 1 {
        sd2h_zero();
        sd2h_st = 2;
        sd2h_n = v2h_n;
        sd2h_why(2 + again);
        return 0;
    }
    sd2h_n = n;
    sd2h_st = 1;
    sd2h_builds = wadd(sd2h_builds, 1);
    sd2h_log();
    return 1;
}

// ST_BK_SLOT on account record a, new slot record e (its hashed slot set):
// 1 when e's value came from the table, else 0 (the store is asked).
@span(a, ST_A_SIZE, e, ST_S_SIZE) fn sd2h_hint(a: u64, e: u64) -> u64 {
    if SD2H_ANY == 0 && (pf_r64(a, ST_A_SIZE, 0) != 0x45434e4f4e || pf_r64(a, ST_A_SIZE, 8) != 0 || pf_r64(a, ST_A_SIZE, 16) != 0) {
        return 0;
    }
    if sd2r_is() == 0 && sd2h_me() != sd2_pid {
        if sd2h_fk == 0 {
            // once: a fork that is neither the store's owner nor a reader
            sd2h_fk = 1;
            sd2h_n = sd2h_me();
            sd2h_why(4);
        }
        return 0;
    }
    let hk = mpt_sl(a, ST_A_SIZE, ST_A_HKEY, 32);
    if SD2H_ANY == 1 && sd2h_st != 0 && v2_eq32(hk, bufaddr(sd2h_hk)) == 0 {
        sd2h_st = 0;
    }
    if sd2h_st == 2 {
        return 0;
    }
    if sd2h_st == 0 || sd2h_pid != sd2h_me() {
        v2_cp32(bufaddr(sd2h_hk), hk);
        if sd2h_build(hk) == 0 {
            return 0;
        }
    }
    let tb = sd2h_bytes();
    v2h_get(mpt_sl(sd2h_tab(), SD2H_B, 0, tb), tb, mpt_sl(e, ST_S_SIZE, ST_S_HSLOT, 32), mpt_sl(e, ST_S_SIZE, ST_S_VAL, 32));
    sd2h_hits = wadd(sd2h_hits, 1);
    if SD2H_CHECK == 1 {
        let v = bufaddr(sd2h_cmp);
        sd2r_slot(mpt_sl(a, ST_A_SIZE, ST_A_ADDR, 20), mpt_sl(e, ST_S_SIZE, ST_S_RAW, 32), v);
        if v2_eq32(v, mpt_sl(e, ST_S_SIZE, ST_S_VAL, 32)) == 0 {
            exit(75);
        }
    }
    return 1;
}

// The record tables were emptied (node/state_disk2_ev.tl): the table goes.
fn sd2h_drop() -> u64 {
    if sd2h_pid == sd2h_me() {
        sd2h_zero();
    }
    if sd2h_st == 1 {
        sd2h_st = 0;
    }
    return 0;
}
var sd2h_m3: [u8; 16] = " build ms ";
var sd2h_w0: [u8; 48] = "state_disk2: nonce slots not resident, reason ";
var sd2h_w1: [u8; 16] = " slots ";

// The table is not held: reason r (1 no mapping, 2 too many slots or a bad
// page, 3 a reader's retries ran out), the slots read and the build's ms.
fn sd2h_why(r: u64) -> u64 {
    let i = 0;
    while i < 48 && sd2h_w0[i] != 0 fuel 48 {
        put(sd2h_w0[i]);
        i = i + 1;
    }
    put_num(r);
    i = 0;
    while i < 16 && sd2h_w1[i] != 0 fuel 16 {
        put(sd2h_w1[i]);
        i = i + 1;
    }
    put_num(sd2h_n);
    i = 0;
    while i < 16 && sd2h_m3[i] != 0 fuel 16 {
        put(sd2h_m3[i]);
        i = i + 1;
    }
    put_num(sd2h_ms);
    put(10);
    flush();
    return 0;
}

var sd2h_m0: [u8; 48] = "state_disk2: nonce slots resident ";
var sd2h_m1: [u8; 16] = " builds ";
var sd2h_m2: [u8; 16] = " hits ";

// "state_disk2: nonce slots resident <n> builds <b> hits <h> build ms <ms>"
fn sd2h_log() -> u64 {
    let i = 0;
    while i < 48 && sd2h_m0[i] != 0 fuel 48 {
        put(sd2h_m0[i]);
        i = i + 1;
    }
    put_num(sd2h_n);
    i = 0;
    while i < 16 && sd2h_m1[i] != 0 fuel 16 {
        put(sd2h_m1[i]);
        i = i + 1;
    }
    put_num(sd2h_builds);
    i = 0;
    while i < 16 && sd2h_m2[i] != 0 fuel 16 {
        put(sd2h_m2[i]);
        i = i + 1;
    }
    put_num(sd2h_hits);
    i = 0;
    while i < 16 && sd2h_m3[i] != 0 fuel 16 {
        put(sd2h_m3[i]);
        i = i + 1;
    }
    put_num(sd2h_ms);
    put(10);
    flush();
    return 0;
}

