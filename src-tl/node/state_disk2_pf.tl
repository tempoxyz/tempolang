// state_disk2_pf.tl: the expiring-nonce ring read ahead for
// STATE_FILES=disk2 (prefix sd2p_). Every transaction's expiring nonce reads
// the nonce precompile's ring_ptr, ring[ptr] and seen[ring[ptr]], then
// writes ring[ptr] and moves ptr up by one. On a store the precompile has
// filled before (the imported datadir's ring), ring[ptr] and the seen slot
// it names are stored, and each is a slot miss that reads the store on the
// node's thread (v2_slot: the delta layers, the index, a page). ptr moves by
// one per transaction, so those slots are known ahead: a reader process,
// forked once when the store opens (sd2p_start) with its own reader slot
// (node/state_disk2_rd.tl), reads ring[lo .. lo + SD2P_W) and their seen
// slots into a shared table by raw slot key when the node asks for window
// lo, and the node's misses on the nonce owner take their values from it.
// (A child forked per window cost the node more in page-table copies and
// copy-on-write faults than it saved.)
//
// A value read ahead is the store's for a key the node has not written
// since the last time its tables were emptied (the open, or an eviction:
// node/state_disk2_ev.tl): a key it wrote since is in its tables, so it is
// no miss. Such a key holds one value in every view since then, and the
// reader moves its view to the node's newest before each window, so its
// view is one. An eviction moves sd2p_epoch, and a table read ahead for an
// older epoch is not used.
//
// Two sides of SD2P_N tables: SD2P_N readers fill the side the node does
// not read, reader r the window's entries k with k % n == r (one reader read
// too slowly to keep up with the node), and the node switches once every
// reader marked its table done (header word 0 = 2) for the epoch it asked
// with. The node asks for the next window (the one right after) when ptr
// comes within SD2P_M of the read window's end and no request is out; until
// then the other side still answers for the window before.

// 1 in a check build: every value taken from a table is read from the store
// too, and a difference halts (exit 76)
const SD2P_CHECK = 0;
const SD2P_W = 32768;               // ring entries a window holds
const SD2P_M = 16384;               // margin left when the next window is asked for
const SD2P_N = 4;                   // readers: reader r reads the entries k with k % n == r
const SD2P_CAP = 32768;             // cells per table (a power of two)
const SD2P_E = 72;                  // raw key 32, value 32, used 8
const SD2P_HDR = 64;                // state, epoch, lo, hi, entries, fill ms
const SD2P_TB = 2359360;            // SD2P_HDR + SD2P_CAP * SD2P_E
const SD2P_B = 18874880;            // two sides of SD2P_N tables
const SD2P_CTL = 18874880;          // then the request: seq, side, lo, readers
const SD2P_MB = 18878976;           // SD2P_B + 4096

var sd2p_ready: u64;
var sd2p_mem: u64;
var sd2p_cur: u64;                  // the side the node reads (0, 1; 2 none)
var sd2p_pid: u64;                  // the readers started (0 none)
var sd2p_req: u64;                  // 1: a request is out
var sd2p_seq: u64;
var sd2p_epoch: u64;
var sd2p_lo: u64;                   // the window the node reads: ring [lo, hi)
var sd2p_hi: u64;
var sd2p_hits: u64;
var sd2p_miss: u64;                 // the nonce owner's slot misses
var sd2p_noptr: u64;                // misses with ring_ptr not in the tables
var sd2p_notab: u64;                // misses with no table to read
var sd2p_nokey: u64;                // misses whose key the table lacks
var sd2p_out: u64;                  // of those, with ptr outside the window
var sd2p_fms: u64;                  // the reader's fill time, every window
var sd2p_forks: u64;                // windows asked for
var sd2p_ts: [u8; 16];
var sd2p_tc: [u8; 16];
var sd2p_addr: [u8; 32];            // the nonce precompile, zero padded
var sd2p_key: [u8; 64];
var sd2p_raw: [u8; 32];
var sd2p_val: [u8; 32];

@once fn sd2p_init() -> u64 {
    if sd2p_ready == 1 {
        return 0;
    }
    sd2p_ready = 1;
    sd2p_mem = nd_shm(SD2P_MB);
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

// Reader r's share of window lo (side side, n readers) into its table.
fn sd2p_fill(side: u64, lo: u64, r: u64, n: u64) -> u64 {
    if r >= SD2P_N || n == 0 || n > SD2P_N || side > 1 {
        return 0;
    }
    let tb = sd2p_tab(side * SD2P_N + r);
    let i = SD2P_HDR;
    while i < SD2P_TB fuel 4194304 {
        store64(tb + i, 0);
        i = i + 8;
    }
    store64(tb + 32, 0);
    // its own clock buffer: sd2p_ts is the poll's timespec
    let ts0 = bufaddr(sd2p_tc);
    syscall6(228, 1, ts0, 0, 0, 0, 0);
    let t0 = load64(ts0) * 1000 + load64(ts0 + 8) / 1000000;
    sd2r_advance();
    let a = bufaddr(sd2p_addr);
    let raw = bufaddr(sd2p_raw);
    let val = bufaddr(sd2p_val);
    let t = side * SD2P_N + r;
    let k = r;
    while k < SD2P_W fuel 32768 {
        sd2p_int_key(lo + k, 2, raw);
        sd2r_slot(a, raw, val);
        sd2p_put(t, raw, val);
        if st_is_zero32(val) == 0 {
            sd2p_word_key(val, 1, raw);
            sd2r_slot(a, raw, val);
            sd2p_put(t, raw, val);
        }
        k = k + n;
    }
    syscall6(228, 1, ts0, 0, 0, 0, 0);
    store64(tb + 40, load64(ts0) * 1000 + load64(ts0 + 8) / 1000000 - t0);
    store64(tb, 2);
    return 0;
}

// Reader r: serves requests until the node is gone.
fn sd2p_serve(slot: u64, node: u64, r: u64) -> u64 {
    sd2r_start(slot);
    let ctl = sd2p_mem + SD2P_CTL;
    let seen = load64(ctl);
    let ts = bufaddr(sd2p_ts);
    store64(ts, 0);
    store64(ts + 8, 200000);
    while 1 fuel 18446744073709551615 {
        let q = load64(ctl);
        if q != seen {
            seen = q;
            sd2p_fill(load64(ctl + 8), load64(ctl + 16), r, load64(ctl + 24));
        } else {
            if syscall6(110, 0, 0, 0, 0, 0, 0) != node {
                syscall6(231, 0, 0, 0, 0, 0, 0);
            }
            syscall6(35, ts, 0, 0, 0, 0, 0);
        }
    }
    return 0;
}

// The readers forked (sb_store_load, the node's process, once the store is
// open), one per free reader slot, up to SD2P_N.
fn sd2p_start() -> u64 {
    if sd2p_mem == 0 || sd2p_pid != 0 {
        return 0;
    }
    let node = syscall6(39, 0, 0, 0, 0, 0, 0);
    let r = 0;
    while r < SD2P_N fuel 4 {
        let slot = v2e_reserve();
        if slot == 0 {
            break;
        }
        let pid = nd_fork();
        if pid == 0 {
            sd2p_serve(slot, node, r);
            syscall6(231, 0, 0, 0, 0, 0, 0);
        }
        if pid > 18446744073709547520 {
            v2e_release(slot);
            break;
        }
        r = r + 1;
    }
    sd2p_pid = r;
    store64(sd2p_mem + SD2P_CTL + 24, r);
    return 0;
}

// 1 when side's tables are all done for the current epoch.
fn sd2p_side_ok(side: u64) -> u64 {
    if side > 1 || sd2p_pid == 0 {
        return 0;
    }
    let r = 0;
    while r < sd2p_pid && r < SD2P_N fuel 4 {
        let tb = sd2p_tab(side * SD2P_N + r);
        if load64(tb) != 2 || load64(tb + 8) != sd2p_epoch {
            return 0;
        }
        r = r + 1;
    }
    return 1;
}

// The request done: its side becomes the node's.
fn sd2p_reap() -> u64 {
    if sd2p_req == 0 {
        return 0;
    }
    let side = load64(sd2p_mem + SD2P_CTL + 8);
    let r = 0;
    while r < sd2p_pid && r < SD2P_N fuel 4 {
        if load64(sd2p_tab(side * SD2P_N + r)) != 2 {
            return 0;
        }
        r = r + 1;
    }
    let mx = 0;
    r = 0;
    while r < sd2p_pid && r < SD2P_N fuel 4 {
        let f = load64(sd2p_tab(side * SD2P_N + r) + 40);
        if f > mx {
            mx = f;
        }
        r = r + 1;
    }
    sd2p_fms = sd2p_fms + mx;
    if sd2p_side_ok(side) == 1 {
        sd2p_cur = side;
        sd2p_lo = load64(sd2p_tab(side * SD2P_N) + 16);
        sd2p_hi = load64(sd2p_tab(side * SD2P_N) + 24);
    }
    sd2p_req = 0;
    if sd2p_forks % 4 == 0 {
        sd2p_log();
    }
    return 0;
}

// Window [lo, lo + SD2P_W) asked for, into the side the node does not read.
fn sd2p_ask(lo: u64) -> u64 {
    let side = 0;
    if sd2p_cur == 0 {
        side = 1;
    }
    let r = 0;
    while r < sd2p_pid && r < SD2P_N fuel 4 {
        let tb = sd2p_tab(side * SD2P_N + r);
        store64(tb, 1);
        store64(tb + 8, sd2p_epoch);
        store64(tb + 16, lo);
        store64(tb + 24, lo + SD2P_W);
        r = r + 1;
    }
    let ctl = sd2p_mem + SD2P_CTL;
    store64(ctl + 8, side);
    store64(ctl + 16, lo);
    sd2p_seq = sd2p_seq + 1;
    store64(ctl, sd2p_seq);
    sd2p_req = 1;
    sd2p_forks = sd2p_forks + 1;
    return 0;
}

// The cell of raw key k in side's tables, or 0.
fn sd2p_look(side: u64, k: u64) -> u64 {
    let r = 0;
    while r < sd2p_pid && r < SD2P_N fuel 4 {
        let c = sd2p_find(side * SD2P_N + r, k);
        if c != 0 && load64(c + 64) != 0 {
            return c;
        }
        r = r + 1;
    }
    return 0;
}

var sd2p_m0: [u8; 48] = "state_disk2: ring read ahead hits ";
var sd2p_m1: [u8; 16] = " windows ";
var sd2p_m2: [u8; 16] = " misses ";

// "state_disk2: ring read ahead hits <h> windows <w> misses <m> <no ptr>
// <no table> <no key> <ptr outside> <fill ms>"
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
    i = 0;
    while i < 16 && sd2p_m2[i] != 0 fuel 16 {
        put(sd2p_m2[i]);
        i = i + 1;
    }
    put_num(sd2p_miss);
    put(32);
    put_num(sd2p_noptr);
    put(32);
    put_num(sd2p_notab);
    put(32);
    put_num(sd2p_nokey);
    put(32);
    put_num(sd2p_out);
    put(32);
    put_num(sd2p_fms);
    put(10);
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
    sd2p_miss = sd2p_miss + 1;
    if sd2p_mem == 0 {
        return 0;
    }
    if sd2p_pid == 0 {
        return 0;
    }
    sd2p_reap();
    let p = sd2p_ptr(a);
    if p != SD2P_NONE && sd2p_req == 0 {
        if sd2p_cur == 2 || p < sd2p_lo || p >= sd2p_hi {
            sd2p_ask(p);
        } else if p + SD2P_M >= sd2p_hi {
            // the next window, right after this one
            sd2p_ask(sd2p_hi);
        }
    }
    if p == SD2P_NONE {
        sd2p_noptr = sd2p_noptr + 1;
    }
    if sd2p_cur == 2 || sd2p_side_ok(sd2p_cur) == 0 {
        sd2p_notab = sd2p_notab + 1;
        return 0;
    }
    let c = sd2p_look(sd2p_cur, e + ST_S_RAW);
    if c == 0 && sd2p_req == 0 && sd2p_side_ok(1 - sd2p_cur) == 1 {
        // the window before (its side is not being filled)
        c = sd2p_look(1 - sd2p_cur, e + ST_S_RAW);
    }
    if c == 0 {
        sd2p_nokey = sd2p_nokey + 1;
        if p != SD2P_NONE && (p < sd2p_lo || p >= sd2p_hi) {
            sd2p_out = sd2p_out + 1;
        }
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
