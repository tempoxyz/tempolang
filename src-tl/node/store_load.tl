// store_load.tl: the node's start-up load of a tempolang datadir v1 store
// (D/tempolang/state.kv, Store Format 2; design DATADIR.md, thread a2afb516)
// into the genesis state. The node input (scripts/harness/tl-datadir
// node-input) is an "L" line sized from the store's meta, the current
// genesis file's lines (after a regenesis the new genesis's: block 0's
// header and its alloc-only root) and "F <state.kv>"; node/state_full.tl's
// prestate_load_file sends a file that is no state-bloat dump here, after
// prestate_bloat_begin sealed the alloc and kept its root.
//
// The store holds the whole state Rust's datadir holds (init's alloc, the
// bloat, regenesis's synced accounts), so it OVERRIDES the alloc: every
// store account gets the store's fields and exactly the store's slots
// (prestate_bloat_account drops the alloc's, prestate_bloat_slot adds the
// store's), and alloc accounts the store lacks are removed
// (prestate_bloat_prune). After a regenesis whose genesis differs from
// init's beyond the synced accounts, block 0 keeps the new genesis's root
// and block 1 runs on the store's state (state_full.tl's sf_parent_root
// alias), whose root is the store's full root.
//
// It walks the store through the disk engine's API (store/eng.tl, prefix
// eng_), slot trie keys hashed SB_KB at a time with keccak256_many, and gives each
// account's slot count (st_load_count) so st_compact can build the tries
// with st_par_w workers.
//
//   sb_store_load(path) -> 0, or SB_E_STORE (the store does not open),
//       SB_E_CODE (an account's code is missing or past SB_CODE_CAP), or
//       state_full.tl's SB_E_FULL / SB_E_SEALED / SB_E_ACCT
//   sb_store_config(path): sizes the state from the store's meta through
//       prestate_config, as node-input's L line does (drivers and tests;
//       before anything maps the state)
//   sb_store_root(path, dst32) -> 1: the store's full root, 0 when it does
//       not open
//   sb_store_accounts() / sb_store_slots(): what the last load gave
//   sb_store_ms_open() / sb_store_ms_iter(): its milliseconds in eng_open
//       and in the engine's slot iterators (eng_slots_iter), of the load
// Gap: mpt_mem.tl's MM_POOL default is 8 GiB (the L line raises it).
// Build after node/state_full.tl (and its deps), crypto/keccak.tl and the
// engine.

@legacy;

// The loaders over node/state_full.tl's tables (they replace its alloc).
// A datadir v1 store (Store Format 2) holds the whole genesis state: the alloc init wrote, the imported bloat, the
// accounts regenesis synced. So it REPLACES the alloc of the node input
// (the current genesis file's, whose root block 0's header keeps) instead
// of merging with it: after prestate_bloat_begin,
//   prestate_bloat_account(addr20, nonce, bal32, ch32, cc32)
//                            gives addr20 the store's fields (an alloc
//                            account or a new one) and drops every slot the
//                            alloc gave it, so prestate_bloat_slot then adds
//                            exactly the store's (over a zero, the greater
//                            is the store's); 0, SB_E_FULL, SB_E_SEALED
//   prestate_bloat_code(ch32, ptr, len)
//                            the code of hash ch32; 0, SB_E_FULL, SB_E_SEALED
//   prestate_bloat_prune()   once all accounts are given: every alloc
//                            account no prestate_bloat_account named is
//                            removed with its slots; the accounts removed
// A dropped slot keeps its record with value zero (the trie build skips
// zeros; the tables have no unlink that keeps their probe chains).
var sf_bl_mark: u64;          // bit per account record: named by the store

fn sf_bl_wipe(a: u64) -> u64 {
    let s = load64(a + ST_A_SLOTS);
    while s != 0 fuel 1099511627776 {
        st_zero32(s + ST_S_VAL);
        s = load64(s + ST_S_NEXT);
    }
    return 0;
}

fn prestate_bloat_account(addr20: u64, nonce: u64, bal32: u64, ch32: u64, cc32: u64) -> u64 {
    if sf_gen == 0 || sf_al_on == 0 {
        return SB_E_SEALED;
    }
    if sf_bl_mark == 0 {
        sf_bl_mark = mmap(st_cfg_acc / 8 + 16);
    }
    let a = st_aget(addr20);
    if a != 0 {
        sf_bl_wipe(a);
    }
    st_keccak256(addr20, 20, bufaddr(sf_tmp));
    a = st_load_acct(addr20, bufaddr(sf_tmp), nonce, bal32, ch32);
    if a == ST_FULL {
        return SB_E_FULL;
    }
    st_load_cc(a, cc32);
    st_bit_set(sf_bl_mark, (a - st_aslab) / ST_A_SIZE);
    return 0;
}

fn prestate_bloat_code(ch32: u64, ptr: u64, len: u64) -> u64 {
    if sf_gen == 0 || sf_al_on == 0 {
        return SB_E_SEALED;
    }
    let d = st_load_code(ch32, len);
    if d == 0 {
        return SB_E_FULL;
    }
    rlp_copy(d, ptr, len);
    return 0;
}

fn prestate_bloat_prune() -> u64 {
    if sf_gen == 0 || sf_al_on == 0 {
        return 0;
    }
    if sf_bl_mark == 0 {
        sf_bl_mark = mmap(st_cfg_acc / 8 + 16);
    }
    let n = 0;
    let i = 0;
    while i < st_an fuel 1099511627776 {
        let a = st_aslab + ST_A_SIZE * i;
        if load64(a + ST_A_EXISTS) == 1 && ((load64(sf_bl_mark + 8 * (i >> 6)) >> (i & 63)) & 1) == 0 {
            sf_bl_wipe(a);
            store64(a + ST_A_EXISTS, 0);
            n = n + 1;
        }
        i = i + 1;
    }
    return n;
}

const SB_CODE_CAP = 16777216;
// the engine kv page pool while loading: the walk is sequential
const SB_STORE_RAM_MIB = 1024;
const SB_KB = 256;
const SB_E_STORE = 13;
const SB_E_CODE = 14;

var sb_ready: u64;
var sb_code: u64;
var sb_addr: u64;
var sb_acc: u64;
var sb_empty: u64;
var sb_nacc: u64;
var sb_nslots: u64;
var sb_meta: u64;
var sb_keys: u64;
var sb_vals: u64;
var sb_hout: u64;
var sb_ksrc: u64;
var sb_klen: u64;
var sb_kdst: u64;
var sb_ms_open: u64;
var sb_ms_iter: u64;
var sb_ts: u64;

fn sb_ms() -> u64 {
    syscall6(228, 1, sb_ts, 0, 0, 0, 0);
    return load64(sb_ts) * 1000 + load64(sb_ts + 8) / 1000000;
}

fn sb_init() -> u64 {
    if sb_ready == 1 {
        return 0;
    }
    sb_code = mmap(SB_CODE_CAP);
    sb_addr = arena_alloc(32);
    sb_acc = arena_alloc(160);
    sb_empty = arena_alloc(32);
    sb_meta = arena_alloc(512);
    sb_keys = mmap(SB_KB * 32);
    sb_vals = mmap(SB_KB * 32);
    sb_hout = mmap(SB_KB * 32);
    sb_ksrc = mmap(SB_KB * 8);
    sb_klen = mmap(SB_KB * 8);
    sb_kdst = mmap(SB_KB * 8);
    sb_ts = arena_alloc(16);
    st_keccak256(sb_code, 0, sb_empty);
    sb_ready = 1;
    return 0;
}

fn sb_be64(p: u64) -> u64 {
    let v = 0;
    let i = 0;
    while i < 8 fuel 8 {
        v = (v << 8) | load8(p + i);
        i = i + 1;
    }
    return v;
}

// 1 when the code hash at h means no code (zero or keccak of nothing).
fn sb_is_empty_code(h: u64) -> u64 {
    let z = 1;
    let e = 1;
    let i = 0;
    while i < 32 fuel 32 {
        if load8(h + i) != 0 {
            z = 0;
        }
        if load8(h + i) != load8(sb_empty + i) {
            e = 0;
        }
        i = i + 1;
    }
    return z | e;
}

// datadir.tl's meta: dump entries at 56, genesis accounts at 88, genesis
// slots at 96 (u64 BE). The same sizes as tl-datadir's L line.
fn sb_store_config(path: u64) -> u64 {
    sb_init();
    if eng_open(path, SB_STORE_RAM_MIB) != 0 {
        return SB_E_STORE;
    }
    let n = eng_meta(sb_meta);
    let acc = 0;
    let slots = 0;
    if n >= 104 {
        acc = sb_be64(sb_meta + 88);
        slots = sb_be64(sb_meta + 56) + sb_be64(sb_meta + 96);
    }
    eng_close();
    let sl = slots + slots / 4 + 16777216;
    prestate_config(acc + acc / 4 + 4194304, sl, 262144, 0, 8589934592 + 512 * sl);
    return 0;
}

fn sb_flush_slots(m: u64) -> u64 {
    let q = 0;
    while q < m fuel SB_KB {
        store64(sb_ksrc + 8 * q, sb_keys + 32 * q);
        store64(sb_klen + 8 * q, 32);
        store64(sb_kdst + 8 * q, sb_hout + 32 * q);
        q = q + 1;
    }
    keccak256_many(m, sb_ksrc, sb_klen, sb_kdst);
    q = 0;
    while q < m fuel SB_KB {
        let e = prestate_bloat_slot(sb_addr, sb_keys + 32 * q, sb_hout + 32 * q, sb_vals + 32 * q);
        if e != 0 {
            return e;
        }
        q = q + 1;
    }
    return 0;
}

// One account of the store with its code and slots; 0 or an SB_E_ code.
fn sb_load_account() -> u64 {
    let ch = sb_acc + 40;
    if sb_is_empty_code(ch) == 1 {
        ch = st_kempty;
    } else {
        // eng_code: len + 1, 0 when absent (nothing copied past the cap)
        let cl = eng_code(ch, sb_code, SB_CODE_CAP);
        if cl == 0 || cl > SB_CODE_CAP + 1 {
            return SB_E_CODE;
        }
        let ec = prestate_bloat_code(ch, sb_code, cl - 1);
        if ec != 0 {
            return ec;
        }
    }
    // eng_next_account's record: nonce u64 +0, balance +8, code hash +40,
    // storage root +72, config commitment +104
    let e = prestate_bloat_account(sb_addr, load64(sb_acc), sb_acc + 8, ch, sb_acc + 104);
    if e != 0 {
        return e;
    }
    let t0 = sb_ms();
    eng_slots_iter(sb_addr);
    sb_ms_iter = sb_ms_iter + (sb_ms() - t0);
    let m = 0;
    let got = 0;
    while eng_next(sb_keys + 32 * m, sb_vals + 32 * m) == 1 fuel 4294967296 {
        m = m + 1;
        if m == SB_KB {
            e = sb_flush_slots(m);
            if e != 0 {
                return e;
            }
            got = got + m;
            m = 0;
        }
    }
    if m > 0 {
        e = sb_flush_slots(m);
        if e != 0 {
            return e;
        }
        got = got + m;
    }
    if st_par_w > 1 {
        st_load_count(st_aget(sb_addr), got);
    }
    sb_nslots = sb_nslots + got;
    return 0;
}

fn sb_store_load(path: u64) -> u64 {
    sb_init();
    sb_nacc = 0;
    sb_nslots = 0;
    sb_ms_iter = 0;
    let t0 = sb_ms();
    if eng_open(path, SB_STORE_RAM_MIB) != 0 {
        return SB_E_STORE;
    }
    sb_ms_open = sb_ms() - t0;
    let err = 0;
    eng_accounts_iter();
    while err == 0 && eng_next_account(sb_addr, sb_acc) == 1 fuel 4294967296 {
        err = sb_load_account();
        sb_nacc = sb_nacc + 1;
    }
    eng_close();
    if err != 0 {
        return err;
    }
    prestate_bloat_prune();
    return 0;
}

fn sb_store_root(path: u64, dst: u64) -> u64 {
    if eng_open(path, SB_STORE_RAM_MIB) != 0 {
        return 0;
    }
    eng_root(dst);
    eng_close();
    return 1;
}

fn sb_store_accounts() -> u64 {
    return sb_nacc;
}

fn sb_store_slots() -> u64 {
    return sb_nslots;
}

fn sb_store_ms_open() -> u64 {
    return sb_ms_open;
}

fn sb_store_ms_iter() -> u64 {
    return sb_ms_iter;
}
