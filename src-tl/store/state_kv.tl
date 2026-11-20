// state_kv.tl: persistent node state, state.tl over kv.tl with trie_db.tl
// for the state root. Prefix stkv_ (and the iface-style state_open). Build
// after store/kv_rng.tl, store/simdisk.tl, store/kv.tl, store/tdb_kv.tl,
// store/trie_db.tl and store/state.tl; links instead of
// drivers/state_kv_stub.tl.
//
// Tables (trie_db.tl's formats for 1-4; kv keys are a table byte and 0..64
// key bytes, values <= 1024 B):
//   1 HashedAccounts  key keccak(addr) (32) -> nonce (8, big-endian) |
//                     balance 32 | storage root 32 | code hash 32 (104 B),
//                     then the TIP-1108 config commitment 32 when it is
//                     non-zero (136 B; state.tl ST_A_CC, the leaf's
//                     extension item)
//   2 HashedStorages  key keccak(addr) | keccak(slot) (64, kv_putk) ->
//                     value 32 (non-zero; a zero slot is deleted)
//   3 AccountsTrie    trie_db.tl's branch nodes (td_stage)
//   4 StoragesTrie    trie_db.tl's branch nodes (td_stage)
//   5 Code            key code hash, value len (8, LE) | code[0..120)
//   6 CodeChunks      key keccak(code hash || be64(i)), i >= 1: code bytes
//                     [120 + 1024 (i - 1), ...), at most 1024 each
//   7 Preimages       key keccak(x) (32) -> x: the address (20 B) of a
//                     hashed address, the slot (32 B) of a hashed slot
//                     (written once per record, never deleted), so open
//                     rebuilds state.tl's address- and slot-keyed caches
//   9 Meta            key 0: block number (8, LE) | state root 32
//
// Root (st_persist_root, state.tl's state_root in persisted mode): one pass
// over the block's journal lists each changed account once (ST_A_PSEQ
// stamps the pass) and, per account, its changed slots (ST_A_DSL /
// ST_S_DNEXT). Each changed account with changed slots, or wiped by
// state_destroy this block, gets its storage root from td_trie_root over
// table 2 / 4 and the sorted overlay of its slots (a wiped account's stored
// storage is ignored and only its non-zero slots go in); the others keep
// their committed storage root (ST_A_SROOT, loaded from table 1). Then the
// account trie (tables 1 / 3) with the changed accounts' leaves (a missing
// account deletes its leaf). trie_db reuses every stored branch hash
// outside the changed prefixes, so the cost follows the block's changes,
// not the state's size; the walk's node updates stay pending.
//
// Commit (st_persist_block, from state_commit while the journal still
// lists every record the block changed; a record whose writes were all
// reverted is back to its pre-block value and its entries are gone):
// recompute the root if any write came after the last one; stage
// td_wipe for every wiped account (deletes its stored slots and storage
// trie nodes), the changed accounts (put or delete) with their address
// preimage the first time, the changed slots (put non-zero, delete zero;
// a wiped account's zero slots are already gone) with their slot preimage
// the first time, td_stage (the walk's node deletes, then puts), the code
// entries created since the last commit (st_cnew), then Meta with the
// root; all of it is ONE kv_commit(block), so a block (leaves and trie
// nodes) is durable atomically or not at all. Checkpoints follow kv's
// policy (when the log is full).
//
// Open: state_open() runs kv_open() (recovery), resets state.tl, walks
// tables 1 (+7), 5 (+6) and 2 (+7) with kv_seek / kv_next into state.tl's
// tables, then takes the root from the stored trie (td_trie_root with an
// empty prefix set) and checks that it equals the root stored in Meta and
// (unless stkv_noverify = 1) td_full_root: the root from scratch over the
// stored leaves, every stored storage root right and every stored branch
// node rebuilt from the leaves and equal, no orphans. Returns 0, kv_open's
// error (2 corrupt tree, 3 lost acknowledged commit, 4 damaged commit), or
// 4 root mismatch (stored trie vs Meta), 5 bad account / slot record or
// missing preimage, 6 slot of a missing account, 7 bad code record, 8
// td_full_root disagrees (leaves, storage roots or stored nodes), 9 a slab
// of state.tl is full. Until state_open succeeds commits stay memory-only
// (st_pmode = 0, state.tl's in-memory tries).
//
// stkv_canary (DST only, 0 in production) injects bugs the crash DST must
// catch: 1 a block is split into two kv commits, 2 zero slots are not
// deleted, 3 new code is not persisted, 4 a destroyed account's stored
// storage is not wiped.

const STKV_T_ACCT = 1;
const STKV_T_STOR = 2;
const STKV_T_CODE = 5;
const STKV_T_CHUNK = 6;
const STKV_T_PRE = 7;
const STKV_T_META = 9;
const STKV_AVAL = 104;
const STKV_AVAL_CC = 136;   // with a config commitment
const STKV_C0 = 120;
const STKV_FUEL = 1099511627776;

var stkv_ready: u64;
var stkv_on: u64;
var stkv_pass: u64;
var stkv_canary: u64;
var stkv_noverify: u64;
var stkv_buf: u64;      // 2048 scratch
var stkv_zero: u64;     // 64 zero bytes (the Meta key, seek starts)
var stkv_croot: u64;    // committed root (32)
var stkv_map: u64;      // keccak(addr) -> account record, at open
var stkv_mcap: u64;
var stkv_ov: u64;       // overlay entries (key 32 | vlen | vaddr | value)
var stkv_ovq: u64;
var stkv_ovend: u64;
var stkv_ovp: u64;      // overlay pointers, one td_trie_root call
var stkv_al: u64;       // changed accounts of the last pass
var stkv_an: u64;
var stkv_fresh: u64;    // the last pass covers the current journal
var stkv_n_commits: u64;
var stkv_n_puts: u64;
var stkv_n_dels: u64;
var stkv_n_wipes: u64;
var stkv_n_roots: u64;
var stkv_n_code_lost: u64;
var stkv_open_accts: u64;
var stkv_open_slots: u64;
var stkv_open_codes: u64;

fn stkv_min(a: u64, b: u64) -> u64 {
    if a < b {
        return a;
    }
    return b;
}

// Every allocation of state_kv.tl (after st_init, which sizes the slabs).
fn stkv_init() -> u64 {
    if stkv_ready == 1 {
        return 0;
    }
    td_init();
    stkv_buf = arena_alloc(2048);
    stkv_zero = st_zalloc(64);
    stkv_croot = arena_alloc(32);
    st_cp32(stkv_croot, mpt_eroot);
    stkv_mcap = st_acap;
    stkv_map = mmap(8 * stkv_mcap);
    let na = stkv_min(ST_J_CAP, st_cfg_acc);
    let ns = stkv_min(ST_J_CAP, st_cfg_slots);
    let bytes = 160 * na + 88 * ns + 64;
    stkv_ov = mmap(bytes);
    stkv_ovend = stkv_ov + bytes;
    stkv_ovp = mmap(8 * ST_J_CAP + 8);
    stkv_al = mmap(8 * ST_J_CAP + 8);
    stkv_ready = 1;
    return 0;
}

fn stkv_put(t: u64, k: u64, kl: u64, v: u64, n: u64) -> u64 {
    kv_putk(t, k, kl, v, n);
    stkv_n_puts = stkv_n_puts + 1;
    return 0;
}

fn stkv_del(t: u64, k: u64, kl: u64) -> u64 {
    kv_delk(t, k, kl);
    stkv_n_dels = stkv_n_dels + 1;
    return 0;
}

fn stkv_be8(p: u64) -> u64 {
    let v = 0;
    let i = 0;
    while i < 8 fuel 8 {
        v = (v << 8) | load8(p + i);
        i = i + 1;
    }
    return v;
}

// --- root ---------------------------------------------------------------------

// An overlay entry: key 32 | vlen | value address, the value after it.
fn stkv_ent(k: u64, v: u64, vl: u64) -> u64 {
    let e = stkv_ovq;
    stkv_ovq = stkv_ovq + 48 + ((vl + 7) / 8) * 8;
    if stkv_ovq > stkv_ovend {
        exit(87);
    }
    st_cp32(e, k);
    store64(e + 32, vl);
    store64(e + 40, e + 48);
    rlp_copy(e + 48, v, vl);
    return e;
}

fn stkv_mark(a: u64) -> u64 {
    if load64(a + ST_A_PSEQ) != stkv_pass {
        store64(a + ST_A_PSEQ, stkv_pass);
        store64(a + ST_A_DSL, 0);
        store64(stkv_al + 8 * stkv_an, a);
        stkv_an = stkv_an + 1;
    }
    return 0;
}

// The account trie leaf of record a (storage root ST_A_SRNEW) to buf[off..]
// of the span buf[0..cap).
fn stkv_acct_leaf(a: u64, buf: u64, cap: u64, off: u64) -> u64 {
    // the payload in stkv_buf[1536..2048)
    let pay = stkv_buf + 1536;
    let p = pay;
    p = p + rlp_put_u64_s(stkv_buf, 2048, p - stkv_buf, load64(a + ST_A_NONCE));
    p = p + rlp_put_uint_be_s(stkv_buf, 2048, p - stkv_buf, a + ST_A_BAL, 32);
    p = p + rlp_put_bytes_s(stkv_buf, 2048, p - stkv_buf, a + ST_A_SRNEW, 32);
    p = p + rlp_put_bytes_s(stkv_buf, 2048, p - stkv_buf, a + ST_A_CH, 32);
    p = p + st_put_ext(p, a + ST_A_CC);
    return mpt_wrap_s(buf, cap, off, pay, p - pay);
}

// state.tl's root hook in persisted mode (see the header).
fn st_persist_root(out32: u64) -> u64 {
    td_begin();
    stkv_pass = stkv_pass + 1;
    stkv_n_roots = stkv_n_roots + 1;
    stkv_an = 0;
    stkv_ovq = stkv_ov;
    let j = 0;
    while j < st_jn fuel STKV_FUEL {
        let r = st_j + ST_J_REC * j;
        let e = load64(r + 8);
        if load64(r) == 1 {
            stkv_mark(e);
        } else if load64(e + ST_S_PSEQ) != stkv_pass {
            store64(e + ST_S_PSEQ, stkv_pass);
            let a = load64(e + ST_S_ACCT);
            stkv_mark(a);
            store64(e + ST_S_DNEXT, load64(a + ST_A_DSL));
            store64(a + ST_A_DSL, e);
        }
        j = j + 1;
    }
    let v = stkv_buf + 1024;
    let i = 0;
    while i < stkv_an fuel STKV_FUEL {
        let a = load64(stkv_al + 8 * i);
        let wiped = load64(a + ST_A_WIPED);
        if load64(a + ST_A_EXISTS) == 0 {
            st_cp32(a + ST_A_SRNEW, mpt_eroot);
        } else if wiped == 1 || load64(a + ST_A_DSL) != 0 {
            let n = 0;
            let s = load64(a + ST_A_DSL);
            while s != 0 fuel STKV_FUEL {
                let w = rlp_put_uint_be_s(stkv_buf, 1536, 1024, s + ST_S_VAL, 32);
                if w == 1 && load8(v) == 0x80 {
                    w = 0;
                }
                if w != 0 || wiped == 0 {
                    store64(stkv_ovp + 8 * n, stkv_ent(s + ST_S_HSLOT, v, w));
                    n = n + 1;
                }
                s = load64(s + ST_S_DNEXT);
            }
            n = td_sort(stkv_ovp, n);
            td_trie_root(4, 2, a + ST_A_HKEY, stkv_ovp, n, wiped, a + ST_A_SRNEW);
        } else {
            st_cp32(a + ST_A_SRNEW, a + ST_A_SROOT);
        }
        i = i + 1;
    }
    if stkv_an == 0 {
        st_cp32(out32, stkv_croot);
    } else {
        i = 0;
        while i < stkv_an fuel STKV_FUEL {
            let a = load64(stkv_al + 8 * i);
            let l = 0;
            if load64(a + ST_A_EXISTS) == 1 {
                l = stkv_acct_leaf(a, stkv_buf, 1536, 1024);
            }
            store64(stkv_ovp + 8 * i, stkv_ent(a + ST_A_HKEY, v, l));
            i = i + 1;
        }
        let n = td_sort(stkv_ovp, stkv_an);
        td_trie_root(3, 1, 0, stkv_ovp, n, 0, out32);
    }
    stkv_fresh = 1;
    return 0;
}

fn st_persist_abort() -> u64 {
    if stkv_on == 0 {
        return 0;
    }
    td_begin();
    stkv_fresh = 0;
    st_cp32(st_root, stkv_croot);
    st_root_ok = 1;
    return 0;
}

// --- commit ---------------------------------------------------------------------

// Key of code chunk i of code hash ch, to dst.
fn stkv_ckey(ch: u64, i: u64, dst: u64) -> u64 {
    let k = stkv_buf + 512;
    st_cp32(k, ch);
    let b = 0;
    while b < 8 fuel 8 {
        store8(k + 32 + b, (i >> (56 - 8 * b)) & 255);
        b = b + 1;
    }
    st_keccak256(k, 40, dst);
    return dst;
}

fn stkv_code(ce: u64) -> u64 {
    let c = load64(ce + 32);
    let len = load64(ce + 40);
    let b = stkv_buf;
    store64(b, len);
    let n0 = len;
    if n0 > STKV_C0 {
        n0 = STKV_C0;
    }
    rlp_copy(b + 8, c, n0);
    stkv_put(STKV_T_CODE, ce, 32, b, 8 + n0);
    let off = STKV_C0;
    let i = 1;
    while off < len fuel STKV_FUEL {
        let n = len - off;
        if n > KV_VMAX {
            n = KV_VMAX;
        }
        stkv_put(STKV_T_CHUNK, stkv_ckey(ce, i, stkv_buf + 640), 32, c + off, n);
        off = off + n;
        i = i + 1;
    }
    return 0;
}

// Stage account a's leaf (or its delete) and its changed slots.
fn stkv_stage_acct(a: u64) -> u64 {
    if load64(a + ST_A_EXISTS) == 0 {
        return stkv_del(STKV_T_ACCT, a + ST_A_HKEY, 32);
    }
    let b = stkv_buf;
    rlp_wr_be_s(stkv_buf, 2048, 0, load64(a + ST_A_NONCE), 8);
    st_cp32(b + 8, a + ST_A_BAL);
    st_cp32(b + 40, a + ST_A_SRNEW);
    st_cp32(b + 72, a + ST_A_CH);
    if st_is_zero32(a + ST_A_CC) == 1 {
        stkv_put(STKV_T_ACCT, a + ST_A_HKEY, 32, b, STKV_AVAL);
    } else {
        st_cp32(b + 104, a + ST_A_CC);
        stkv_put(STKV_T_ACCT, a + ST_A_HKEY, 32, b, STKV_AVAL_CC);
    }
    if load64(a + ST_A_PRE) == 0 {
        stkv_put(STKV_T_PRE, a + ST_A_HKEY, 32, a + ST_A_ADDR, 20);
        store64(a + ST_A_PRE, 1);
    }
    let wiped = load64(a + ST_A_WIPED);
    let k = stkv_buf + 256;
    st_cp32(k, a + ST_A_HKEY);
    let s = load64(a + ST_A_DSL);
    while s != 0 fuel STKV_FUEL {
        st_cp32(k + 32, s + ST_S_HSLOT);
        if st_is_zero32(s + ST_S_VAL) == 0 {
            stkv_put(STKV_T_STOR, k, 64, s + ST_S_VAL, 32);
            if load64(s + ST_S_PRE) == 0 {
                stkv_put(STKV_T_PRE, s + ST_S_HSLOT, 32, s + ST_S_RAW, 32);
                store64(s + ST_S_PRE, 1);
            }
        } else if wiped == 0 && stkv_canary != 2 {
            stkv_del(STKV_T_STOR, k, 64);
        }
        s = load64(s + ST_S_DNEXT);
    }
    return 0;
}

// state.tl's commit hook: the block's net changes as one kv commit.
fn st_persist_block() -> u64 {
    if stkv_on == 0 {
        return 0;
    }
    if st_root_ok == 0 || stkv_fresh == 0 {
        st_persist_root(st_root);
        st_root_ok = 1;
    }
    let i = 0;
    while i < stkv_an fuel STKV_FUEL {
        let a = load64(stkv_al + 8 * i);
        if load64(a + ST_A_WIPED) == 1 && stkv_canary != 4 {
            td_wipe(a + ST_A_HKEY);
            stkv_n_wipes = stkv_n_wipes + 1;
        }
        i = i + 1;
    }
    let half = stkv_an / 2;
    i = 0;
    while i < stkv_an fuel STKV_FUEL {
        if stkv_canary == 1 && i == half && i > 0 {
            kv_commit(st_number);
        }
        stkv_stage_acct(load64(stkv_al + 8 * i));
        i = i + 1;
    }
    td_stage();
    if stkv_canary != 3 {
        i = 0;
        while i < st_cnewn fuel STKV_FUEL {
            stkv_code(load64(st_cnew + 8 * i));
            i = i + 1;
        }
        if st_cnewn == ST_CN_CAP {
            stkv_n_code_lost = stkv_n_code_lost + 1;
        }
    }
    let mb = stkv_buf + 768;
    store64(mb, st_number);
    st_cp32(mb + 8, st_root);
    stkv_put(STKV_T_META, stkv_zero, 32, mb, 40);
    kv_commit(st_number);
    stkv_n_commits = stkv_n_commits + 1;
    i = 0;
    while i < stkv_an fuel STKV_FUEL {
        let a = load64(stkv_al + 8 * i);
        st_cp32(a + ST_A_SROOT, a + ST_A_SRNEW);
        i = i + 1;
    }
    st_cp32(stkv_croot, st_root);
    stkv_fresh = 0;
    return 0;
}

// --- open -------------------------------------------------------------------

fn stkv_map_probe(hk: u64) -> u64 {
    let m = stkv_mcap - 1;
    let h = st_hidx(hk, 32) & m;
    let n = 0;
    while n < stkv_mcap fuel STKV_FUEL {
        let e = load64(stkv_map + 8 * h);
        if e == 0 {
            return h;
        }
        if st_eq(e + ST_A_HKEY, hk, 32) == 1 {
            return h;
        }
        h = (h + 1) & m;
        n = n + 1;
    }
    exit(84);
    return 0;
}

fn stkv_map_build() -> u64 {
    let i = 0;
    while i < st_an fuel STKV_FUEL {
        let a = st_aslab + ST_A_SIZE * i;
        store64(stkv_map + 8 * stkv_map_probe(a + ST_A_HKEY), a);
        i = i + 1;
    }
    return 0;
}

fn stkv_map_clear() -> u64 {
    let i = 0;
    while i < st_an fuel STKV_FUEL {
        st_unlink(stkv_map, stkv_mcap, st_aslab + ST_A_SIZE * i, ST_A_HKEY, 32);
        i = i + 1;
    }
    return 0;
}

fn stkv_load_codes() -> u64 {
    let key = stkv_buf + 128;
    let b = stkv_buf;
    if kv_seek(STKV_T_CODE, stkv_zero) == 0 {
        return 0;
    }
    while 1 == 1 fuel STKV_FUEL {
        kv_cur_key(key);
        let vl = kv_cur_val(b);
        let len = load64(b);
        let n0 = len;
        if n0 > STKV_C0 {
            n0 = STKV_C0;
        }
        if vl < 8 || vl != 8 + n0 {
            return 7;
        }
        let c = st_load_code(key, len);
        if c == 0 {
            return 9;
        }
        rlp_copy(c, b + 8, n0);
        let off = STKV_C0;
        let i = 1;
        while off < len fuel STKV_FUEL {
            let n = len - off;
            if n > KV_VMAX {
                n = KV_VMAX;
            }
            if kv_get(STKV_T_CHUNK, stkv_ckey(key, i, stkv_buf + 640), c + off) != n + 1 {
                return 7;
            }
            off = off + n;
            i = i + 1;
        }
        stkv_open_codes = stkv_open_codes + 1;
        if kv_next() == 0 {
            return 0;
        }
    }
    return 0;
}

fn stkv_load_accts() -> u64 {
    let key = stkv_buf + 128;
    let b = stkv_buf + 1024;
    let pre = stkv_buf + 256;
    if kv_seek(STKV_T_ACCT, stkv_zero) == 0 {
        return 0;
    }
    while 1 == 1 fuel STKV_FUEL {
        if kv_cur_key(key) != 32 {
            return 5;
        }
        let vl = kv_cur_val(b);
        if vl != STKV_AVAL && (vl != STKV_AVAL_CC || st_is_zero32(b + 104) == 1) {
            return 5;
        }
        if kv_get(STKV_T_PRE, key, pre) != 21 {
            return 5;
        }
        let e = st_load_acct(pre, key, stkv_be8(b), b + 8, b + 72);
        if e == ST_FULL {
            return 9;
        }
        st_cp32(e + ST_A_SROOT, b + 40);
        if vl == STKV_AVAL_CC {
            st_load_cc(e, b + 104);
        }
        store64(e + ST_A_PRE, 1);
        stkv_open_accts = stkv_open_accts + 1;
        if kv_next() == 0 {
            return 0;
        }
    }
    return 0;
}

fn stkv_load_slots() -> u64 {
    let key = stkv_buf + 128;
    let b = stkv_buf;
    let pre = stkv_buf + 256;
    if kv_seekk(STKV_T_STOR, stkv_zero, 0) == 0 {
        return 0;
    }
    while 1 == 1 fuel STKV_FUEL {
        if kv_cur_key(key) != 64 || kv_cur_val(b) != 32 {
            return 5;
        }
        let a = load64(stkv_map + 8 * stkv_map_probe(key));
        if a == 0 {
            return 6;
        }
        if kv_get(STKV_T_PRE, key + 32, pre) != 33 {
            return 5;
        }
        let e = st_load_slot(a, pre, key + 32, b);
        if e == ST_FULL {
            return 9;
        }
        store64(e + ST_S_PRE, 1);
        stkv_open_slots = stkv_open_slots + 1;
        if kv_next() == 0 {
            return 0;
        }
    }
    return 0;
}

// Recover the store and rebuild state.tl from it (see the header).
fn state_open() -> u64 {
    st_init();
    stkv_init();
    st_tab_reset();
    stkv_on = 0;
    stkv_fresh = 0;
    stkv_open_accts = 0;
    stkv_open_slots = 0;
    stkv_open_codes = 0;
    td_begin();
    let rc = kv_open();
    if rc != 0 {
        return rc;
    }
    rc = stkv_load_accts();
    if rc != 0 {
        return rc;
    }
    rc = stkv_load_codes();
    if rc != 0 {
        return rc;
    }
    stkv_map_build();
    rc = stkv_load_slots();
    stkv_map_clear();
    if rc != 0 {
        return rc;
    }
    let number = 0;
    let mv = stkv_buf + 768;
    let have = kv_get(STKV_T_META, stkv_zero, mv);
    if have == 41 {
        number = load64(mv);
    } else if have != 0 || stkv_open_accts != 0 {
        return 4;
    }
    st_pmode = 1;
    st_load_done(number);
    // the root from the stored trie (no changes)
    td_begin();
    td_trie_root(3, 1, 0, stkv_ovp, 0, 0, stkv_croot);
    td_begin();
    if have == 41 {
        if st_eq(stkv_croot, mv + 8, 32) == 0 {
            st_pmode = 0;
            return 4;
        }
    }
    if stkv_noverify == 0 {
        let full = stkv_buf + 896;
        td_full_root(full);
        if st_eq(full, stkv_croot, 32) == 0 || td_fbad != 0 || td_vbad != 0 {
            st_pmode = 0;
            return 8;
        }
    }
    st_cp32(st_root, stkv_croot);
    st_root_ok = 1;
    stkv_on = 1;
    return 0;
}
@legacy;

// The disk store's hook (st_fetch stays 0 here, so state.tl never calls it).
fn st_back(op: u64, x: u64, y: u64, z: u64) -> u64 {
    exit(88);
    return 0;
}
