// state_disk2_pf.tl: the expiring-nonce ring read ahead for
// STATE_FILES=disk2 (prefix sd2p_). Every transaction's expiring nonce reads
// the nonce precompile's ring_ptr, ring[ptr] and seen[ring[ptr]], then
// writes ring[ptr] and moves ptr up by one. On a store the precompile has
// filled before (the imported datadir's ring), ring[ptr] and the seen slot
// it names are stored, and each is a slot miss that reads the store on the
// node's thread (v2_slot: the delta layers, the index, a page). ptr moves by
// one per transaction, so those slots are known ahead: a child forked from
// the node reads ring[ptr .. ptr + SD2P_W) and their seen slots as a reader
// of the store (a reader slot, node/state_disk2_rd.tl), into a shared table
// by raw slot key, and the node's misses on the nonce owner take their
// values from it.
//
// A value read ahead is the store's for a key the node has not written
// since the last time its tables were emptied (the open, or an eviction:
// node/state_disk2_ev.tl): a key it wrote since is in its tables, so it is
// no miss. Such a key holds one value in every view since then, and the
// child's view (the node's newest, after its fork) is one. An eviction
// moves sd2p_epoch, and a table read ahead before it is not used.
//
// Two tables: a child fills the one the node does not read; the node
// switches once the child marks it done (header word 0 = 2) for the epoch
// it was forked at. A new child is forked when ptr comes within SD2P_M of
// the read window's end and no child runs.

// 1 in a check build: every value taken from a table is read from the store
// too, and a difference halts (exit 76)
const SD2P_CHECK = 0;
const SD2P_W = 8192;                // ring entries a child reads ahead
const SD2P_M = 4096;                // margin left when the next child starts
const SD2P_CAP = 32768;             // cells per table (a power of two)
const SD2P_E = 72;                  // raw key 32, value 32, used 8
const SD2P_HDR = 64;                // state, epoch, lo, hi, entries
const SD2P_TB = 2359360;            // SD2P_HDR + SD2P_CAP * SD2P_E
const SD2P_B = 4718720;             // two tables

var sd2p_ready: u64;
var sd2p_mem: u64;
var sd2p_cur: u64;                  // the table the node reads (0, 1; 2 none)
var sd2p_pid: u64;                  // the running child, 0 none
var sd2p_slot: u64;                 // its reader slot
var sd2p_epoch: u64;
var sd2p_lo: u64;                   // the window the node reads: ring [lo, hi)
var sd2p_hi: u64;
var sd2p_hits: u64;
var sd2p_forks: u64;
var sd2p_addr: [u8; 32];            // the nonce precompile, zero padded
var sd2p_key: [u8; 64];
var sd2p_raw: [u8; 32];
var sd2p_val: [u8; 32];

@once fn sd2p_init() -> u64 {
    if sd2p_ready == 1 {
        return 0;
    }
    sd2p_ready = 1;
    sd2p_mem = nd_shm(SD2P_B);
    sd2p_cur = 2;
    // 0x4e4f4e4345, then zeros: node/handler.tl hd_a_nonce
    sd2p_addr[0] = 0x4e;
    sd2p_addr[1] = 0x4f;
    sd2p_addr[2] = 0x4e;
    sd2p_addr[3] = 0x43;
    sd2p_addr[4] = 0x45;
    return 0;
}

fn sd2p_tab(t: u64) -> u64 {
    return sd2p_mem + t * SD2P_TB;
}

fn sd2p_cell(t: u64, i: u64) -> u64 {
    return sd2p_tab(t) + SD2P_HDR + (i & (SD2P_CAP - 1)) * SD2P_E;
}

// The cell of raw key k in table t: its own, or the empty one where it goes.
fn sd2p_find(t: u64, k: u64) -> u64 {
    let i = load64(k + 8);
    let n = 0;
    while n < SD2P_CAP fuel 32768 {
        let c = sd2p_cell(t, i);
        if load64(c + 64) == 0 {
            return c;
        }
        if load64(c) == load64(k) && load64(c + 8) == load64(k + 8) && load64(c + 16) == load64(k + 16) && load64(c + 24) == load64(k + 24) {
            return c;
        }
        i = (i & (SD2P_CAP - 1)) + 1;
        n = n + 1;
    }
    return 0;
}

// keccak(be32(v) || be32(slot)) to out (a mapping key of an integer).
fn sd2p_int_key(v: u64, slot: u64, out: u64) -> u64 {
    let b = bufaddr(sd2p_key);
    let i = 0;
    while i < 64 fuel 64 {
        store8(b + i, 0);
        i = i + 1;
    }
    let j = 0;
    while j < 8 fuel 8 {
        store8(b + 31 - j, (v >> (8 * j)) & 255);
        store8(b + 63 - j, (slot >> (8 * j)) & 255);
        j = j + 1;
    }
    st_keccak256(b, 64, out);
    return 0;
}

// keccak(k32 || be32(slot)) to out (a mapping key of a 32-byte word).
fn sd2p_word_key(k: u64, slot: u64, out: u64) -> u64 {
    let b = bufaddr(sd2p_key);
    let i = 0;
    while i < 32 fuel 32 {
        store8(b + i, load8(k + i));
        store8(b + 32 + i, 0);
        i = i + 1;
    }
    let j = 0;
    while j < 8 fuel 8 {
        store8(b + 63 - j, (slot >> (8 * j)) & 255);
        j = j + 1;
    }
    st_keccak256(b, 64, out);
    return 0;
}

fn sd2p_put(t: u64, k: u64, v: u64) -> u64 {
    let c = sd2p_find(t, k);
    if c == 0 {
        return 0;
    }
    st_cp32(c, k);
    st_cp32(c + 32, v);
    store64(c + 64, 1);
    store64(sd2p_tab(t) + 32, load64(sd2p_tab(t) + 32) + 1);
    return 0;
}

// The child: ring [lo, lo + SD2P_W) and the seen slot each names, into
// table t, as a reader of the store over its slot.
fn sd2p_child(t: u64, lo: u64, slot: u64) -> u64 {
    sd2r_start(slot);
    let tb = sd2p_tab(t);
    let a = bufaddr(sd2p_addr);
    let raw = bufaddr(sd2p_raw);
    let val = bufaddr(sd2p_val);
    let k = 0;
    while k < SD2P_W fuel 8192 {
        sd2p_int_key(lo + k, 2, raw);
        sd2r_slot(a, raw, val);
        sd2p_put(t, raw, val);
        if st_is_zero32(val) == 0 {
            sd2p_word_key(val, 1, raw);
            sd2r_slot(a, raw, val);
            sd2p_put(t, raw, val);
        }
        k = k + 1;
    }
    store64(tb, 2);
    syscall6(231, 0, 0, 0, 0, 0, 0);
    return 0;
}

// The child done (or gone): its table becomes the node's, its slot freed.
fn sd2p_reap() -> u64 {
    if sd2p_pid == 0 {
        return 0;
    }
    let t = 0;
    if sd2p_cur == 0 {
        t = 1;
    }
    let done = load64(sd2p_tab(t));
    let r = syscall6(61, sd2p_pid, 0, 1, 0, 0, 0);
    if done != 2 && r == 0 {
        return 0;
    }
    if done == 2 && load64(sd2p_tab(t) + 8) == sd2p_epoch {
        sd2p_cur = t;
        sd2p_lo = load64(sd2p_tab(t) + 16);
        sd2p_hi = load64(sd2p_tab(t) + 24);
    }
    if r == 0 {
        syscall6(61, sd2p_pid, 0, 0, 0, 0, 0);
    }
    v2e_release(sd2p_slot);
    sd2p_pid = 0;
    sd2p_slot = 0;
    if sd2p_forks % 16 == 0 {
        sd2p_log();
    }
    return 0;
}

var sd2p_m0: [u8; 48] = "state_disk2: ring read ahead hits ";
var sd2p_m1: [u8; 16] = " forks ";

// "state_disk2: ring read ahead hits <h> forks <f>"
fn sd2p_log() -> u64 {
    let i = 0;
    while i < 48 && sd2p_m0[i] != 0 fuel 48 {
        put(sd2p_m0[i]);
        i = i + 1;
    }
    put_num(sd2p_hits);
    i = 0;
    while i < 16 && sd2p_m1[i] != 0 fuel 16 {
        put(sd2p_m1[i]);
        i = i + 1;
    }
    put_num(sd2p_forks);
    put(10);
    return 0;
}

// A child forked for ring [lo, lo + SD2P_W) into the table the node does
// not read.
fn sd2p_fork(lo: u64) -> u64 {
    let t = 0;
    if sd2p_cur == 0 {
        t = 1;
    }
    let slot = v2e_reserve();
    if slot == 0 {
        return 0;
    }
    let tb = sd2p_tab(t);
    let i = 0;
    while i < SD2P_TB fuel 4194304 {
        store64(tb + i, 0);
        i = i + 8;
    }
    store64(tb, 1);
    store64(tb + 8, sd2p_epoch);
    store64(tb + 16, lo);
    store64(tb + 24, lo + SD2P_W);
    let pid = nd_fork();
    if pid == 0 {
        sd2p_child(t, lo, slot);
    }
    if pid > 18446744073709547520 {
        v2e_release(slot);
        return 0;
    }
    sd2p_pid = pid;
    sd2p_slot = slot;
    sd2p_forks = sd2p_forks + 1;
    return 0;
}

// The ring pointer as the node's tables hold it, or SD2P_NONE.
const SD2P_NONE = 18446744073709551615;

fn sd2p_ptr(a: u64) -> u64 {
    let raw = bufaddr(sd2p_raw);
    st_zero32(raw);
    store8(raw + 31, 3);
    let e = load64(st_sfind(st_skey(a, raw), 0));
    if e == 0 {
        return SD2P_NONE;
    }
    if load64(e + ST_S_VAL) != 0 || load64(e + ST_S_VAL + 8) != 0 || load64(e + ST_S_VAL + 16) != 0 {
        return SD2P_NONE;
    }
    return sd2_be64(e + ST_S_VAL + 24);
}

// ST_BK_SLOT on account record a, slot record e: 1 when e's value came from
// a table read ahead, else 0 (the store is asked). Starts the next child.
fn sd2p_hint(a: u64, e: u64) -> u64 {
    if sd2r_is() == 1 || syscall6(39, 0, 0, 0, 0, 0, 0) != sd2_pid {
        return 0;
    }
    if load64(a) != 0x45434e4f4e || load64(a + 8) != 0 || load64(a + 16) != 0 {
        return 0;
    }
    sd2p_init();
    if sd2p_mem == 0 {
        return 0;
    }
    sd2p_reap();
    let p = sd2p_ptr(a);
    if p != SD2P_NONE && sd2p_pid == 0 && (sd2p_cur == 2 || p + SD2P_M >= sd2p_hi || p < sd2p_lo) {
        sd2p_fork(p);
    }
    if sd2p_cur == 2 || load64(sd2p_tab(sd2p_cur) + 8) != sd2p_epoch {
        return 0;
    }
    let c = sd2p_find(sd2p_cur, e + ST_S_RAW);
    if c == 0 || load64(c + 64) == 0 {
        return 0;
    }
    st_cp32(e + ST_S_VAL, c + 32);
    sd2p_hits = sd2p_hits + 1;
    if SD2P_CHECK == 1 {
        let v = bufaddr(sd2p_val);
        sd2r_slot(a + ST_A_ADDR, e + ST_S_RAW, v);
        if st_eq(v, e + ST_S_VAL, 32) == 0 {
            exit(76);
        }
    }
    return 1;
}

// The tables were emptied (node/state_disk2_ev.tl): what was read ahead is
// not used.
fn sd2p_drop() -> u64 {
    sd2p_epoch = sd2p_epoch + 1;
    sd2p_cur = 2;
    return 0;
}

fn sd2p_stat(i: u64) -> u64 {
    if i == 0 {
        return sd2p_hits;
    }
    return sd2p_forks;
}
@legacy;
