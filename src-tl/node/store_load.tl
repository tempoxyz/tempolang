// store_load.tl: the node's start-up load of a tempolang datadir v1 store
// (D/tempolang/state.kv, Store Format 2; design DATADIR.md, thread a2afb516).
// node-input ends with 'F <path>'; val_glue's F handler (thread bd6a828f)
// reads the first 8 bytes and, when they are not "TEMPOSB\0" (a raw dump),
// calls sb_store_load(path) in-process (never as text lines: val_glue's
// input loop has fuel 1e8 and a 1 GiB bloat is 22.8M entries). It walks
// the store through the disk engine's API (store/eng.tl, prefix eng_; until
// it lands the TEST-ONLY store/drivers/eng_mem_stub.tl) straight into the
// state tables with snap.tl's fast path: st_load_acct (+ st_load_cc for the
// config commitment, st_load_code for code), slot trie keys hashed SB_KB at
// a time with keccak256_many, st_load_slot, and st_load_count per account
// so st_compact can build the tries with st_par_w workers. It joins the
// genesis-alloc load of node/state_full.tl (sf_gen / sf_gen_n), so
// prestate_reset seals it with st_load_done exactly as for A/S lines.
//
//   sb_store_config(path): sizes the state tables from the store's meta
//       (st_config: accounts, slots with headroom); must run BEFORE
//       anything initialises the state (sf_init / st_init are @once)
//   sb_store_load(path) -> accounts loaded; exits 91 when the store does
//       not open (rc in the message), 90 when a state table is full, 92 for
//       an account whose code the store lacks
//   sb_store_root(dst32): the store's full (alloc + bloat) root, for block
//       1's parent-root check (val_glue's block-0 parent-root alias)
//   sb_store_slots() -> slots loaded by the last sb_store_load
// Gap: mpt_mem.tl's MM_POOL is a fixed 8 GiB (exit 80 when exhausted):
// enough for a 1 GiB bloat, not for 10 GiB+.
// Build after node/state_full.tl (and its deps), crypto/keccak.tl and the
// engine.

@legacy;

const SB_CODE_CAP = 16777216;
const SB_STORE_RAM_MIB = 2048;
const SB_KB = 256;

var sb_ready: u64;
var sb_code: u64;
var sb_addr: u64;
var sb_acc: u64;
var sb_hk: u64;
var sb_empty: u64;
var sb_nslots: u64;
var sb_meta: u64;
var sb_keys: u64;
var sb_vals: u64;
var sb_hout: u64;
var sb_ksrc: u64;
var sb_klen: u64;
var sb_kdst: u64;
var sb_msg: [u8; 48] = "store_load: store open failed, rc  \n";

fn sb_init() -> u64 {
    if sb_ready == 1 {
        return 0;
    }
    sb_code = mmap(SB_CODE_CAP);
    sb_addr = arena_alloc(32);
    sb_acc = arena_alloc(128);
    sb_hk = arena_alloc(32);
    sb_empty = arena_alloc(32);
    sb_meta = arena_alloc(512);
    sb_keys = mmap(SB_KB * 32);
    sb_vals = mmap(SB_KB * 32);
    sb_hout = mmap(SB_KB * 32);
    sb_ksrc = mmap(SB_KB * 8);
    sb_klen = mmap(SB_KB * 8);
    sb_kdst = mmap(SB_KB * 8);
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

fn sb_z32(p: u64) -> u64 {
    if (load64(p) | load64(p + 8) | load64(p + 16) | load64(p + 24)) == 0 {
        return 1;
    }
    return 0;
}

fn sb_open(path: u64) -> u64 {
    let rc = eng_open(path, SB_STORE_RAM_MIB);
    if rc != 0 {
        store8(bufaddr(sb_msg) + 34, '0' + rc % 10);
        syscall6(1, 2, bufaddr(sb_msg), 36, 0, 0, 0);
        exit(91);
    }
    return 0;
}

// datadir.tl's meta: genesis accounts at 88, dump entries at 56, genesis
// slots at 96 (u64 BE).
fn sb_store_config(path: u64) -> u64 {
    sb_init();
    sb_open(path);
    let n = eng_meta(sb_meta);
    let acc = 0;
    let slots = 0;
    if n >= 104 {
        acc = sb_be64(sb_meta + 88);
        slots = sb_be64(sb_meta + 56) + sb_be64(sb_meta + 96);
    }
    eng_close();
    st_config(acc + acc / 4 + 4194304, slots + slots / 4 + 16777216, 262144, 0);
    return 0;
}

fn sb_flush_slots(a: u64, m: u64) -> u64 {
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
        if st_load_slot(a, sb_keys + 32 * q, sb_hout + 32 * q, sb_vals + 32 * q) == 0 {
            exit(90);
        }
        q = q + 1;
    }
    return m;
}

fn sb_store_load(path: u64) -> u64 {
    sb_init();
    sf_init();
    sb_nslots = 0;
    if sf_gen == 0 {
        return 0;
    }
    sb_open(path);
    let n = 0;
    eng_accounts_iter();
    while eng_next_account(sb_addr, sb_acc) == 1 fuel 4294967296 {
        let ch = sb_acc + 40;
        if sb_is_empty_code(ch) == 1 {
            ch = st_kempty;
        } else {
            let cl = eng_code(ch, sb_code, SB_CODE_CAP);
            if cl == ENG_NONE {
                exit(92);
            }
            let d = st_load_code(ch, cl);
            if d == 0 {
                exit(90);
            }
            rlp_copy(d, sb_code, cl);
        }
        st_keccak256(sb_addr, 20, sb_hk);
        let a = st_load_acct(sb_addr, sb_hk, sb_be64(sb_acc), sb_acc + 8, ch);
        if a == 0 {
            exit(90);
        }
        if sb_z32(sb_acc + 72) == 0 {
            st_load_cc(a, sb_acc + 72);
        }
        n = n + 1;
        let k = eng_slots_iter(sb_addr);
        let m = 0;
        let got = 0;
        while eng_next(sb_keys + 32 * m, sb_vals + 32 * m) == 1 fuel 4294967296 {
            m = m + 1;
            if m == SB_KB {
                got = got + sb_flush_slots(a, m);
                m = 0;
            }
        }
        if m > 0 {
            got = got + sb_flush_slots(a, m);
        }
        if got != k {
            exit(93);
        }
        if st_par_w > 1 {
            st_load_count(a, got);
        }
        sb_nslots = sb_nslots + got;
    }
    sf_gen_n = sf_gen_n + n;
    return n;
}

fn sb_store_root(dst: u64) -> u64 {
    return eng_root(dst);
}

fn sb_store_slots() -> u64 {
    return sb_nslots;
}
