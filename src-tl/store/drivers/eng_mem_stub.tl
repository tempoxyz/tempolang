// eng_mem_stub.tl: TEST-ONLY stand-in for src-tl/store/eng.tl (the disk
// engine, thread 528f4af6). DELETE THIS FILE when eng.tl lands: datadir.tl,
// node/store_load.tl and the datadir tool call eng_* only, so linking the
// real eng.tl (and its kv.tl/trie_db deps) in its place is the whole switch.
//
// It is NOT a store: every table lives in memory (open-addressing hash
// tables) and the whole state is rewritten to one flat file at <path> on
// eng_bulk_finish and eng_commit (write <path>.tmp, fsync, rename). Sizes
// are for tests (a few hundred thousand slots); the root is recomputed from
// scratch with store/state_root.tl (O(state)) on every commit.
//
// API (eng.tl's, as announced by 528f4af6):
//   eng_open(path, ram_budget_mib) -> 0 ok | 2 corrupt/missing | 5 incomplete
//       import (a <path>.bulk marker from an unfinished bulk load)
//   eng_close()
//   eng_bulk_begin(path, expected_entries)   fresh empty store; writes the
//       <path>.bulk marker, removed by eng_bulk_finish
//   eng_bulk_account(addr20, nonce, bal32, codehash32, cc32_or_0)
//   eng_bulk_slot(addr20, slot32, val32)     any order, zero values skipped,
//       equal keys keep the numerically larger value (Rust import's rule;
//       asked of 528f4af6 for eng.tl's bulk dedupe)
//   eng_bulk_code(hash32, ptr, len)
//   eng_bulk_progress(out8) -> slot entries fed so far
//   eng_bulk_finish(root_out32) -> 0 (meta: eng_set_meta before it)
//   eng_account(addr20, dst104) -> 1 found (dst = nonce 8 BE | balance 32 |
//       code hash 32 | commitment 32, zero when none) | 0 absent
//   eng_slot(addr20, slot32, out32) -> 1 | 0 (out zeroed)
//   eng_slots_iter(addr20) -> n; eng_next(key_out32, val_out32) -> 1 | 0:
//       the account's non-zero slots, raw slot keys, in keccak(slot) order
//   eng_meta(dst) -> len  (the last committed meta)
//   eng_set_meta(ptr, len <= 256): staged, lands atomically with the next
//       eng_commit or eng_bulk_finish
//   eng_put_slot / eng_put_account / eng_del_account (staged; zero value =
//       delete; del removes the account and all of its storage)
//   eng_root_pending(out32); eng_commit(block) -> 0; eng_root(out32)
// eng_set_meta and eng_del_account's storage wipe are confirmed by 528f4af6.
// Extensions datadir needs that eng.tl's announced API lacks (names are
// proposals, not yet confirmed):
//   eng_accounts_iter() -> n; eng_next_account(addr_out20, dst104) -> 1 | 0
//   eng_code(hash32, dst, cap) -> len | ENG_NONE (absent)
//   eng_put_code(hash32, ptr, len)              staged with the next commit
// Not modelled: flock, rc 3/4, rollback of staged writes, RAM budget.
// Build after rt.tl, crypto/keccak*.tl, rlp.tl, store/mpt.tl,
// store/state_root.tl.

@legacy;

const ENG_NONE = 18446744073709551615;
const ES_ACAP = 1048576;     // account entries (power of two)
const ES_AE = 144;           // flag 8 | addr 24 | nonce 8 | bal 32 | ch 32 | cc 32 | head 8
const ES_SE = 104;           // flag 8 | addr 24 | slot 32 | val 32 | next 8
const ES_CCAP = 65536;
const ES_CE = 56;            // flag 8 | hash 32 | len 8 | ptr 8
const ES_SCAP_MIN = 262144;
const ES_SCAP_MAX = 67108864;
const ES_META_CAP = 256;

var es_ready: u64;
var es_at: u64;
var es_st: u64;
var es_scap: u64;
var es_ct: u64;
var es_an: u64;
var es_sn: u64;
var es_cn: u64;
var es_meta: u64;
var es_meta_len: u64;
var es_smeta: u64;          // staged by eng_set_meta, lands with the next commit/finish
var es_smeta_len: u64;
var es_smeta_set: u64;
var es_root: u64;
var es_block: u64;
var es_tmp: u64;
var es_fed: u64;
var es_path: [u8; 4200];
var es_tpath: [u8; 4200];
var es_mpath: [u8; 4200];
var es_it: u64;      // iterator: entry pointers (8 each)
var es_ik: u64;      // iterator: hashed keys (32 each)
var es_itn: u64;
var es_iti: u64;
var es_itcap: u64;
var es_it2: u64;     // the sort's second buffers (es_it_room)
var es_ik2: u64;
var es_cnt: u64;     // bucket counts (65537 words)
var es_linked: u64;  // 1: the per-account slot lists (a + 136, e + 96) are current
var es_orphans: u64; // live slots of no live account seen by es_link
var es_bh: u64;      // es_big_sroot: hashed keys and entries, then by bucket
var es_bp: u64;
var es_bh2: u64;
var es_bp2: u64;
var es_bcap: u64;
var es_brefs: u64;   // 256 + 16 child references (32 each)
var es_bnode: u64;   // one branch node's encoding
var es_magic: [u8; 16] = "ESTUB001ESTUBEND";

fn es_init() -> u64 {
    if es_ready == 1 {
        return 0;
    }
    sr_init();
    es_at = mmap(ES_ACAP * ES_AE);
    es_ct = mmap(ES_CCAP * ES_CE);
    es_meta = arena_alloc(ES_META_CAP);
    es_smeta = arena_alloc(ES_META_CAP);
    es_root = arena_alloc(32);
    es_tmp = arena_alloc(512);
    es_itcap = 0;
    es_cnt = mmap(65537 * 8);
    es_brefs = mmap(272 * 32);
    es_bnode = mmap(1024);
    es_ready = 1;
    return 0;
}

fn es_cp(d: u64, s: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 4294967296 {
        store8(d + i, load8(s + i));
        i = i + 1;
    }
    return 0;
}

fn es_zero(d: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 4294967296 {
        store8(d + i, 0);
        i = i + 1;
    }
    return 0;
}

fn es_eq(a: u64, b: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 4294967296 {
        if load8(a + i) != load8(b + i) {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

fn es_iszero(a: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 4294967296 {
        if load8(a + i) != 0 {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

// memcmp sign: 0 equal, 1 a < b, 2 a > b
fn es_cmp(a: u64, b: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 4294967296 {
        let x = load8(a + i);
        let y = load8(b + i);
        if x < y {
            return 1;
        }
        if x > y {
            return 2;
        }
        i = i + 1;
    }
    return 0;
}

fn es_hash(p: u64, n: u64) -> u64 {
    let h = 14695981039346656037;
    let i = 0;
    while i < n fuel 4294967296 {
        h = wmul(h ^ load8(p + i), 1099511628211);
        i = i + 1;
    }
    return h ^ (h >> 29);
}

// dst = path (nul-terminated) + suffix: 0 none | 1 ".tmp" | 2 ".bulk"
fn es_setpath(dst: u64, path: u64, suffix: u64) -> u64 {
    let i = 0;
    while i < 4095 && load8(path + i) != 0 fuel 4096 {
        store8(dst + i, load8(path + i));
        i = i + 1;
    }
    if suffix == 1 {
        store8(dst + i, '.');
        store8(dst + i + 1, 't');
        store8(dst + i + 2, 'm');
        store8(dst + i + 3, 'p');
        i = i + 4;
    }
    if suffix == 2 {
        store8(dst + i, '.');
        store8(dst + i + 1, 'b');
        store8(dst + i + 2, 'u');
        store8(dst + i + 3, 'l');
        store8(dst + i + 4, 'k');
        i = i + 5;
    }
    store8(dst + i, 0);
    return 0;
}

fn es_paths(path: u64) -> u64 {
    es_setpath(bufaddr(es_path), path, 0);
    es_setpath(bufaddr(es_tpath), path, 1);
    es_setpath(bufaddr(es_mpath), path, 2);
    return 0;
}

fn es_alloc_slots(expected: u64) -> u64 {
    let cap = ES_SCAP_MIN;
    while cap < expected * 2 && cap < ES_SCAP_MAX fuel 64 {
        cap = cap * 2;
    }
    if es_st != 0 {
        syscall6(11, es_st, es_scap * ES_SE, 0, 0, 0, 0);
    }
    es_st = mmap(cap * ES_SE);
    es_scap = cap;
    es_sn = 0;
    return 0;
}

fn es_reset(expected: u64) -> u64 {
    es_linked = 0;
    es_zero(es_at, ES_ACAP * ES_AE);
    es_zero(es_ct, ES_CCAP * ES_CE);
    es_an = 0;
    es_cn = 0;
    es_alloc_slots(expected);
    es_meta_len = 0;
    es_smeta_set = 0;
    es_zero(es_root, 32);
    es_block = 0;
    es_fed = 0;
    return 0;
}

// The account entry of addr (live or dead), creating a dead one when
// create = 1; 0 when absent and create = 0.
fn es_afind(addr: u64, create: u64) -> u64 {
    let m = ES_ACAP - 1;
    let i = es_hash(addr, 20) & m;
    let k = 0;
    while k < ES_ACAP fuel 1048577 {
        let e = es_at + i * ES_AE;
        if load64(e) == 0 {
            if create == 0 {
                return 0;
            }
            if es_an * 4 >= ES_ACAP * 3 {
                exit(60);
            }
            store64(e, 2);
            es_cp(e + 8, addr, 20);
            es_an = es_an + 1;
            es_linked = 0;
            return e;
        }
        if es_eq(e + 8, addr, 20) == 1 {
            return e;
        }
        i = (i + 1) & m;
        k = k + 1;
    }
    exit(60);
    return 0;
}

fn es_sfind(addr: u64, slot: u64, create: u64) -> u64 {
    let m = es_scap - 1;
    let i = (es_hash(addr, 20) ^ es_hash(slot, 32)) & m;
    let k = 0;
    while k < es_scap fuel 67108865 {
        let e = es_st + i * ES_SE;
        if load64(e) == 0 {
            if create == 0 {
                return 0;
            }
            if es_sn * 4 >= es_scap * 3 {
                exit(61);
            }
            store64(e, 2);
            es_cp(e + 8, addr, 20);
            es_cp(e + 32, slot, 32);
            es_sn = es_sn + 1;
            es_linked = 0;
            return e;
        }
        if es_eq(e + 32, slot, 32) == 1 && es_eq(e + 8, addr, 20) == 1 {
            return e;
        }
        i = (i + 1) & m;
        k = k + 1;
    }
    exit(61);
    return 0;
}

fn es_cfind(hash: u64, create: u64) -> u64 {
    let m = ES_CCAP - 1;
    let i = es_hash(hash, 32) & m;
    let k = 0;
    while k < ES_CCAP fuel 65537 {
        let e = es_ct + i * ES_CE;
        if load64(e) == 0 {
            if create == 0 {
                return 0;
            }
            if es_cn * 4 >= ES_CCAP * 3 {
                exit(62);
            }
            store64(e, 2);
            es_cp(e + 8, hash, 32);
            es_cn = es_cn + 1;
            return e;
        }
        if es_eq(e + 8, hash, 32) == 1 {
            return e;
        }
        i = (i + 1) & m;
        k = k + 1;
    }
    exit(62);
    return 0;
}

fn es_set_account(addr: u64, nonce: u64, bal: u64, ch: u64, cc: u64) -> u64 {
    let e = es_afind(addr, 1);
    store64(e, 1);
    store64(e + 32, nonce);
    es_cp(e + 40, bal, 32);
    es_cp(e + 72, ch, 32);
    if cc == 0 {
        es_zero(e + 104, 32);
    } else {
        es_cp(e + 104, cc, 32);
    }
    return 0;
}

fn es_set_slot(addr: u64, slot: u64, val: u64) -> u64 {
    if es_iszero(val, 32) == 1 {
        let d = es_sfind(addr, slot, 0);
        if d != 0 {
            store64(d, 2);
        }
        return 0;
    }
    let e = es_sfind(addr, slot, 1);
    store64(e, 1);
    es_cp(e + 64, val, 32);
    return 0;
}

fn es_set_code(hash: u64, ptr: u64, len: u64) -> u64 {
    let e = es_cfind(hash, 1);
    if load64(e) == 1 {
        return 0;
    }
    let p = 0;
    if len > 0 {
        p = mmap(len);
        es_cp(p, ptr, len);
    }
    store64(e, 1);
    store64(e + 40, len);
    store64(e + 48, p);
    return 0;
}

// ---- root (store/state_root.tl over every live account) ----

// The per-account slot lists: account a's first live slot entry at
// a + 136 (index + 1), each entry's next at e + 96; kept until a new
// account or slot entry appears (entries never move). Live slots whose
// account is not live are left out and counted in es_orphans.
fn es_link() -> u64 {
    if es_linked == 1 {
        return 0;
    }
    let i = 0;
    while i < ES_ACAP fuel 1048577 {
        store64(es_at + i * ES_AE + 136, 0);
        i = i + 1;
    }
    es_orphans = 0;
    i = 0;
    while i < es_scap fuel 67108865 {
        let e = es_st + i * ES_SE;
        if load64(e) == 1 {
            let a = es_afind(e + 8, 0);
            if a == 0 || load64(a) != 1 {
                es_orphans = es_orphans + 1;
            } else {
                store64(e + 96, load64(a + 136));
                store64(a + 136, i + 1);
            }
        }
        i = i + 1;
    }
    es_linked = 1;
    return 0;
}

fn es_list_count(a: u64) -> u64 {
    let n = 0;
    let s = load64(a + 136);
    while s != 0 fuel 67108865 {
        let e = es_st + (s - 1) * ES_SE;
        if load64(e) == 1 {
            n = n + 1;
        }
        s = load64(e + 96);
    }
    return n;
}

fn es_big_room(n: u64) -> u64 {
    if n > es_bcap {
        if es_bcap != 0 {
            syscall6(11, es_bh, es_bcap * 32, 0, 0, 0, 0);
            syscall6(11, es_bp, es_bcap * 8, 0, 0, 0, 0);
            syscall6(11, es_bh2, es_bcap * 32, 0, 0, 0, 0);
            syscall6(11, es_bp2, es_bcap * 8, 0, 0, 0, 0);
        }
        es_bh = mmap(n * 32);
        es_bp = mmap(n * 8);
        es_bh2 = mmap(n * 32);
        es_bp2 = mmap(n * 8);
        es_bcap = n;
    }
    return 0;
}

// A branch node of 16 hashed children (refs at r, 32 each) and no value:
// its hash at out.
fn es_branch16(r: u64, out: u64) -> u64 {
    store8(es_bnode, 0xf9);
    store8(es_bnode + 1, 0x02);
    store8(es_bnode + 2, 0x11);
    let j = 0;
    while j < 16 fuel 16 {
        store8(es_bnode + 3 + 33 * j, 0xa0);
        es_cp(es_bnode + 4 + 33 * j, r + 32 * j, 32);
        j = j + 1;
    }
    store8(es_bnode + 531, 0x80);
    st_keccak256(es_bnode, 532, out);
    return 0;
}

// The storage root of account a with n live slots, for tries past mpt.tl's
// MPT_CAP leaves: one mpt.tl trie per first byte of the hashed key (31-byte
// suffixes), then the two branch levels above them. Exact when all 256
// first bytes occur (then both levels are full branches and every subtrie
// root is hashed): exit 65 otherwise (never with uniform hashes at this
// size).
fn es_big_sroot(a: u64, n: u64, out: u64) -> u64 {
    es_big_room(n);
    es_zero(es_cnt, 257 * 8);
    let j = 0;
    let s = load64(a + 136);
    while s != 0 fuel 67108865 {
        let e = es_st + (s - 1) * ES_SE;
        if load64(e) == 1 {
            st_keccak256(e + 32, 32, es_bh + 32 * j);
            store64(es_bp + 8 * j, e);
            let b = load8(es_bh + 32 * j);
            store64(es_cnt + 8 * (b + 1), load64(es_cnt + 8 * (b + 1)) + 1);
            j = j + 1;
        }
        s = load64(e + 96);
    }
    let b = 0;
    while b < 256 fuel 256 {
        if load64(es_cnt + 8 * (b + 1)) == 0 {
            exit(65);
        }
        store64(es_cnt + 8 * (b + 1), load64(es_cnt + 8 * (b + 1)) + load64(es_cnt + 8 * b));
        b = b + 1;
    }
    j = 0;
    while j < n fuel 67108865 {
        let b2 = load8(es_bh + 32 * j);
        let d = load64(es_cnt + 8 * b2);
        store64(es_cnt + 8 * b2, d + 1);
        es_cp(es_bh2 + 32 * d, es_bh + 32 * j, 32);
        store64(es_bp2 + 8 * d, load64(es_bp + 8 * j));
        j = j + 1;
    }
    // es_cnt[b] is now bucket b's end
    let v = es_tmp + 256;
    let lo = 0;
    b = 0;
    while b < 256 fuel 256 {
        let hi = load64(es_cnt + 8 * b);
        let m = mpt_mark();
        j = lo;
        while j < hi fuel 67108865 {
            let e = load64(es_bp2 + 8 * j);
            let w = rlp_put_uint_be_s(es_tmp, 512, 256, e + 64, 32);
            if !(w == 1 && load8(v) == 0x80) {
                mpt_put(es_bh2 + 32 * j + 1, 31, v, w);
            }
            j = j + 1;
        }
        mpt_root(m, es_brefs + 32 * b);
        mpt_truncate(m);
        lo = hi;
        b = b + 1;
    }
    let h = 0;
    while h < 16 fuel 16 {
        es_branch16(es_brefs + 32 * 16 * h, es_brefs + 32 * (256 + h));
        h = h + 1;
    }
    es_branch16(es_brefs + 32 * 256, out);
    return 0;
}

const ES_BIG = 1048576;

fn es_compute_root(out: u64) -> u64 {
    es_link();
    if es_orphans != 0 {
        exit(63);
    }
    sr_begin();
    let i = 0;
    while i < ES_ACAP fuel 1048577 {
        let a = es_at + i * ES_AE;
        if load64(a) == 1 {
            let n = es_list_count(a);
            let sroot = es_tmp + 384;
            if n > ES_BIG {
                es_big_sroot(a, n, sroot);
            }
            sr_account(a + 8, load64(a + 32), a + 40, a + 72);
            if es_iszero(a + 104, 32) == 0 {
                sr_account_ext(a + 104);
            }
            if n > ES_BIG {
                sr_storage_root(sroot);
            } else {
                let s = load64(a + 136);
                while s != 0 fuel 67108865 {
                    let e = es_st + (s - 1) * ES_SE;
                    if load64(e) == 1 {
                        sr_slot(e + 32, e + 64);
                    }
                    s = load64(e + 96);
                }
            }
        }
        i = i + 1;
    }
    sr_root(out);
    return 0;
}

// ---- the flat file ----
// "ESTUB001" | block 8 | root 32 | meta_len 8 | meta | nA 8 | nS 8 | nC 8 |
// accounts (addr 20 | nonce 8 | bal 32 | ch 32 | cc 32) | slots (addr 20 |
// slot 32 | val 32) | codes (hash 32 | len 8 | bytes) | "ESTUBEND"

fn es_wr(fd: u64, p: u64, n: u64) -> u64 {
    let k = 0;
    while k < n fuel 4294967296 {
        let r = syscall6(1, fd, p + k, n - k, 0, 0, 0);
        if slt(r, 1) == 1 {
            exit(64);
        }
        k = k + r;
    }
    return 0;
}

fn es_save() -> u64 {
    let live_a = 0;
    let live_s = 0;
    let live_c = 0;
    let cbytes = 0;
    let i = 0;
    while i < ES_ACAP fuel 1048577 {
        if load64(es_at + i * ES_AE) == 1 {
            live_a = live_a + 1;
        }
        i = i + 1;
    }
    i = 0;
    while i < es_scap fuel 67108865 {
        if load64(es_st + i * ES_SE) == 1 {
            live_s = live_s + 1;
        }
        i = i + 1;
    }
    i = 0;
    while i < ES_CCAP fuel 65537 {
        let c = es_ct + i * ES_CE;
        if load64(c) == 1 {
            live_c = live_c + 1;
            cbytes = cbytes + 40 + load64(c + 40);
        }
        i = i + 1;
    }
    let size = 8 + 8 + 32 + 8 + es_meta_len + 24 + live_a * 124 + live_s * 84 + cbytes + 8;
    let b = mmap(size);
    let o = 0;
    es_cp(b, bufaddr(es_magic), 8);
    store64(b + 8, es_block);
    es_cp(b + 16, es_root, 32);
    store64(b + 48, es_meta_len);
    es_cp(b + 56, es_meta, es_meta_len);
    o = 56 + es_meta_len;
    store64(b + o, live_a);
    store64(b + o + 8, live_s);
    store64(b + o + 16, live_c);
    o = o + 24;
    i = 0;
    while i < ES_ACAP fuel 1048577 {
        let a = es_at + i * ES_AE;
        if load64(a) == 1 {
            es_cp(b + o, a + 8, 20);
            store64(b + o + 20, load64(a + 32));
            es_cp(b + o + 28, a + 40, 96);
            o = o + 124;
        }
        i = i + 1;
    }
    i = 0;
    while i < es_scap fuel 67108865 {
        let e = es_st + i * ES_SE;
        if load64(e) == 1 {
            es_cp(b + o, e + 8, 20);
            es_cp(b + o + 20, e + 32, 64);
            o = o + 84;
        }
        i = i + 1;
    }
    i = 0;
    while i < ES_CCAP fuel 65537 {
        let c = es_ct + i * ES_CE;
        if load64(c) == 1 {
            es_cp(b + o, c + 8, 32);
            store64(b + o + 32, load64(c + 40));
            es_cp(b + o + 40, load64(c + 48), load64(c + 40));
            o = o + 40 + load64(c + 40);
        }
        i = i + 1;
    }
    es_cp(b + o, bufaddr(es_magic) + 8, 8);
    o = o + 8;
    if o != size {
        exit(65);
    }
    let fd = syscall6(2, bufaddr(es_tpath), 577, 420, 0, 0, 0);
    if slt(fd, 0) == 1 {
        exit(64);
    }
    es_wr(fd, b, size);
    syscall6(74, fd, 0, 0, 0, 0, 0);
    syscall6(3, fd, 0, 0, 0, 0, 0);
    if syscall6(82, bufaddr(es_tpath), bufaddr(es_path), 0, 0, 0, 0) != 0 {
        exit(64);
    }
    syscall6(11, b, size, 0, 0, 0, 0);
    return 0;
}

// 0 ok, 2 missing or corrupt
fn es_load() -> u64 {
    let fd = syscall6(2, bufaddr(es_path), 0, 0, 0, 0, 0);
    if slt(fd, 0) == 1 {
        return 2;
    }
    syscall6(5, fd, es_tmp, 0, 0, 0, 0);
    let size = load64(es_tmp + 48);
    if size < 88 {
        syscall6(3, fd, 0, 0, 0, 0, 0);
        return 2;
    }
    let b = mmap(size);
    let k = 0;
    while k < size fuel 4294967296 {
        let r = syscall6(0, fd, b + k, size - k, 0, 0, 0);
        if slt(r, 1) == 1 {
            syscall6(3, fd, 0, 0, 0, 0, 0);
            return 2;
        }
        k = k + r;
    }
    syscall6(3, fd, 0, 0, 0, 0, 0);
    if es_eq(b, bufaddr(es_magic), 8) == 0 {
        return 2;
    }
    if es_eq(b + size - 8, bufaddr(es_magic) + 8, 8) == 0 {
        return 2;
    }
    let ml = load64(b + 48);
    if ml > ES_META_CAP {
        return 2;
    }
    if 56 + ml + 24 > size {
        return 2;
    }
    let o = 56 + ml;
    let na = load64(b + o);
    let ns = load64(b + o + 8);
    let nc = load64(b + o + 16);
    if na > ES_ACAP || ns > ES_SCAP_MAX || nc > ES_CCAP {
        return 2;
    }
    es_reset(ns);
    es_block = load64(b + 8);
    es_cp(es_root, b + 16, 32);
    es_meta_len = ml;
    es_cp(es_meta, b + 56, ml);
    o = o + 24;
    if o + na * 124 + ns * 84 + 8 > size {
        return 2;
    }
    let i = 0;
    while i < na fuel 1048577 {
        es_set_account(b + o, load64(b + o + 20), b + o + 28, b + o + 60, b + o + 92);
        o = o + 124;
        i = i + 1;
    }
    i = 0;
    while i < ns fuel 67108865 {
        es_set_slot(b + o, b + o + 20, b + o + 52);
        o = o + 84;
        i = i + 1;
    }
    i = 0;
    while i < nc fuel 65537 {
        if o + 40 > size - 8 {
            return 2;
        }
        let l = load64(b + o + 32);
        if o + 40 + l > size - 8 {
            return 2;
        }
        es_set_code(b + o, b + o + 40, l);
        o = o + 40 + l;
        i = i + 1;
    }
    if o + 8 != size {
        return 2;
    }
    syscall6(11, b, size, 0, 0, 0, 0);
    return 0;
}

// ---- API ----

fn eng_open(path: u64, ram_budget_mib: u64) -> u64 {
    es_init();
    es_paths(path);
    let m = syscall6(2, bufaddr(es_mpath), 0, 0, 0, 0, 0);
    if slt(m, 0) == 0 {
        syscall6(3, m, 0, 0, 0, 0, 0);
        return 5;
    }
    return es_load();
}

fn eng_close() -> u64 {
    return 0;
}

fn eng_bulk_begin(path: u64, expected: u64) -> u64 {
    es_init();
    es_paths(path);
    let m = syscall6(2, bufaddr(es_mpath), 577, 420, 0, 0, 0);
    if slt(m, 0) == 1 {
        exit(64);
    }
    syscall6(74, m, 0, 0, 0, 0, 0);
    syscall6(3, m, 0, 0, 0, 0, 0);
    es_reset(expected);
    return 0;
}

fn eng_bulk_account(addr: u64, nonce: u64, bal: u64, ch: u64, cc: u64) -> u64 {
    return es_set_account(addr, nonce, bal, ch, cc);
}

fn eng_bulk_slot(addr: u64, slot: u64, val: u64) -> u64 {
    es_fed = es_fed + 1;
    if es_iszero(val, 32) == 1 {
        return 0;
    }
    // equal keys: the numerically larger value wins (reth ETL merge order)
    let e = es_sfind(addr, slot, 0);
    if e != 0 {
        if load64(e) == 1 && es_cmp(val, e + 64, 32) != 2 {
            return 0;
        }
    }
    return es_set_slot(addr, slot, val);
}

fn eng_bulk_code(hash: u64, ptr: u64, len: u64) -> u64 {
    return es_set_code(hash, ptr, len);
}

fn eng_bulk_progress(out: u64) -> u64 {
    if out != 0 {
        store64(out, es_fed);
    }
    return es_fed;
}

fn eng_set_meta(ptr: u64, len: u64) -> u64 {
    if len > ES_META_CAP {
        exit(67);
    }
    es_cp(es_smeta, ptr, len);
    es_smeta_len = len;
    es_smeta_set = 1;
    return 0;
}

fn es_land_meta() -> u64 {
    if es_smeta_set == 1 {
        es_cp(es_meta, es_smeta, es_smeta_len);
        es_meta_len = es_smeta_len;
        es_smeta_set = 0;
    }
    return 0;
}

fn eng_bulk_finish(root_out: u64) -> u64 {
    es_land_meta();
    es_compute_root(es_root);
    es_block = 0;
    es_save();
    syscall6(87, bufaddr(es_mpath), 0, 0, 0, 0, 0);
    es_cp(root_out, es_root, 32);
    return 0;
}

fn eng_account(addr: u64, dst: u64) -> u64 {
    let e = es_afind(addr, 0);
    if e == 0 {
        return 0;
    }
    if load64(e) != 1 {
        return 0;
    }
    let n = load64(e + 32);
    let i = 0;
    while i < 8 fuel 8 {
        store8(dst + i, (n >> (56 - 8 * i)) & 255);
        i = i + 1;
    }
    es_cp(dst + 8, e + 40, 96);
    return 1;
}

fn eng_slot(addr: u64, slot: u64, out: u64) -> u64 {
    let e = es_sfind(addr, slot, 0);
    if e == 0 {
        es_zero(out, 32);
        return 0;
    }
    if load64(e) != 1 {
        es_zero(out, 32);
        return 0;
    }
    es_cp(out, e + 64, 32);
    return 1;
}

fn es_it_room(n: u64) -> u64 {
    if n > es_itcap {
        let c = 1024;
        while c < n fuel 64 {
            c = c * 2;
        }
        es_it = mmap(c * 8);
        es_ik = mmap(c * 32);
        es_it2 = mmap(c * 8);
        es_ik2 = mmap(c * 32);
        es_itcap = c;
    }
    return 0;
}

// es_it / es_ik (n entries) by hashed key: a counting sort on its first two
// bytes, then an insertion sort (which only moves entries within a bucket).
fn es_sort_it(n: u64) -> u64 {
    if n > 64 {
        es_zero(es_cnt, 65537 * 8);
        let j = 0;
        while j < n fuel 67108865 {
            let b = load8(es_ik + 32 * j) * 256 + load8(es_ik + 32 * j + 1);
            store64(es_cnt + 8 * (b + 1), load64(es_cnt + 8 * (b + 1)) + 1);
            j = j + 1;
        }
        let b = 0;
        while b < 65536 fuel 65536 {
            store64(es_cnt + 8 * (b + 1), load64(es_cnt + 8 * (b + 1)) + load64(es_cnt + 8 * b));
            b = b + 1;
        }
        j = 0;
        while j < n fuel 67108865 {
            let k = load8(es_ik + 32 * j) * 256 + load8(es_ik + 32 * j + 1);
            let d = load64(es_cnt + 8 * k);
            store64(es_cnt + 8 * k, d + 1);
            store64(es_it2 + 8 * d, load64(es_it + 8 * j));
            es_cp(es_ik2 + 32 * d, es_ik + 32 * j, 32);
            j = j + 1;
        }
        let t = es_it;
        es_it = es_it2;
        es_it2 = t;
        t = es_ik;
        es_ik = es_ik2;
        es_ik2 = t;
    }
    let j = 1;
    while j < n fuel 67108865 {
        let p = load64(es_it + j * 8);
        es_cp(es_tmp, es_ik + j * 32, 32);
        let q = j;
        while q >= 1 fuel 67108865 {
            if es_cmp(es_ik + (q - 1) * 32, es_tmp, 32) != 2 {
                break;
            }
            store64(es_it + q * 8, load64(es_it + (q - 1) * 8));
            es_cp(es_ik + q * 32, es_ik + (q - 1) * 32, 32);
            q = q - 1;
        }
        store64(es_it + q * 8, p);
        es_cp(es_ik + q * 32, es_tmp, 32);
        j = j + 1;
    }
    return 0;
}

// The account's live slots through its list (es_link), in hashed-key order.
fn eng_slots_iter(addr: u64) -> u64 {
    es_link();
    let a = es_afind(addr, 0);
    let n = 0;
    if a != 0 && load64(a) == 1 {
        n = es_list_count(a);
    }
    es_it_room(n + 1);
    let k = 0;
    if n > 0 {
        let s = load64(a + 136);
        while s != 0 && k < n fuel 67108865 {
            let e = es_st + (s - 1) * ES_SE;
            if load64(e) == 1 {
                store64(es_it + k * 8, e);
                st_keccak256(e + 32, 32, es_ik + k * 32);
                k = k + 1;
            }
            s = load64(e + 96);
        }
    }
    es_sort_it(n);
    es_itn = n;
    es_iti = 0;
    return n;
}

fn eng_next(key_out: u64, val_out: u64) -> u64 {
    if es_iti >= es_itn {
        return 0;
    }
    let e = load64(es_it + es_iti * 8);
    es_iti = es_iti + 1;
    es_cp(key_out, e + 32, 32);
    es_cp(val_out, e + 64, 32);
    return 1;
}

fn eng_meta(dst: u64) -> u64 {
    es_cp(dst, es_meta, es_meta_len);
    return es_meta_len;
}

fn eng_put_slot(addr: u64, slot: u64, val: u64) -> u64 {
    return es_set_slot(addr, slot, val);
}

fn eng_put_account(addr: u64, nonce: u64, bal: u64, ch: u64, cc: u64) -> u64 {
    return es_set_account(addr, nonce, bal, ch, cc);
}

fn eng_del_account(addr: u64) -> u64 {
    let e = es_afind(addr, 0);
    if e != 0 {
        store64(e, 2);
    }
    let i = 0;
    while i < es_scap fuel 67108865 {
        let s = es_st + i * ES_SE;
        if load64(s) == 1 && es_eq(s + 8, addr, 20) == 1 {
            store64(s, 2);
        }
        i = i + 1;
    }
    return 0;
}

fn eng_root_pending(out: u64) -> u64 {
    return es_compute_root(out);
}

fn eng_commit(block: u64) -> u64 {
    es_land_meta();
    es_compute_root(es_root);
    es_block = block;
    es_save();
    return 0;
}

fn eng_root(out: u64) -> u64 {
    es_cp(out, es_root, 32);
    return 0;
}

// ---- extensions (proposed to eng.tl) ----

var es_ai: u64;

fn eng_accounts_iter() -> u64 {
    es_ai = 0;
    let n = 0;
    let i = 0;
    while i < ES_ACAP fuel 1048577 {
        if load64(es_at + i * ES_AE) == 1 {
            n = n + 1;
        }
        i = i + 1;
    }
    return n;
}

fn eng_next_account(addr_out: u64, dst: u64) -> u64 {
    let i = es_ai;
    while i < ES_ACAP fuel 1048577 {
        let a = es_at + i * ES_AE;
        i = i + 1;
        if load64(a) == 1 {
            es_ai = i;
            es_cp(addr_out, a + 8, 20);
            eng_account(a + 8, dst);
            return 1;
        }
    }
    es_ai = i;
    return 0;
}

fn eng_code(hash: u64, dst: u64, cap: u64) -> u64 {
    let e = es_cfind(hash, 0);
    if e == 0 {
        return ENG_NONE;
    }
    if load64(e) != 1 {
        return ENG_NONE;
    }
    let l = load64(e + 40);
    if l > cap {
        exit(66);
    }
    es_cp(dst, load64(e + 48), l);
    return l;
}

fn eng_put_code(hash: u64, ptr: u64, len: u64) -> u64 {
    return es_set_code(hash, ptr, len);
}
