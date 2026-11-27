// state_disk.tl: STATE_FILES=disk (design /home/hand/design/STATE_DISK.md,
// thread a2afb516). The node's state lives in a tempolang datadir v1 store
// (store/eng.tl over kv.tl and trie_db.tl on a file, Store Format 2) and
// tl-store's tables (store/state.tl) are a cache over it, kept by
// node/state_full.tl exactly as in STATE_FILES=full: journal, overlays for
// unfinalized blocks, older-block records.
//
// It links in place of node/store_load.tl: the node input's F line of a v1
// store comes here (sb_store_load) after prestate_bloat_begin kept the
// alloc-only root (block 0's header). Nothing is walked: the tables are
// dropped (the store is the state, alloc included), the store is opened
// and state.tl switches to persisted mode (st_pmode 1: no in-memory tries)
// with st_fetch 1, so every miss asks st_back here:
//
//   ST_BK_ACCT     an account record from eng_account (absent ones too, as
//                  a negative cache); one whose storage root is empty, or
//                  that the store lacks, is complete (every slot it has is
//                  in the tables)
//   ST_BK_SLOT     a new slot record's value from eng_slot
//   ST_BK_LOADALL  every stored slot of an account (destroy, has_storage):
//                  the RAM scans are exact after it
//   ST_BK_CODE     a code entry from eng_code
//   ST_BK_DIRTY_A / ST_BK_DIRTY_S / ST_BK_NEWCODE
//                  list what changed since the last eng commit (once each)
//   ST_BK_FINAL    the state as it stands is final (state_full.tl's
//                  bk_state_commit, and ovl_commit at its committed
//                  overlay): stage everything listed, eng_commit(block)
//
// The root (state.tl's st_persist_root) stages every listed record at its
// current value over the last commit (eng_abort first, so the batch is the
// state as the tables stand: a record a fork or a revert put back stages
// its stored value, which changes nothing) and asks eng_root_pending. So
// any position of the overlays gives its own root, and only final blocks
// reach the store.
//
// Per-record fields (persisted-mode fields state_kv.tl uses, unused here):
//   account  ST_A_PSEQ  1: complete (all stored slots in the tables)
//            ST_A_DSL   1: destroyed since the last commit (sticky: staged
//                       as delete + the account and all its slots)
//            ST_A_PRE   1: the account exists in the store
//            ST_A_SRNEW 1: listed
//   slot     ST_S_PSEQ  1: listed
//
// Only the process that opened the store commits (sdk_pid): forked children
// (TL_PAR block workers, proposal children) read the store and stage roots
// in their own memory, and their ST_BK_FINAL does nothing.
// A reader: the split mempool process (TL_SPLITVAL over a disk store,
// node/spv.tl; st_fork_rd 3 there) reads the store and never writes it. At
// its first st_back it stops listing and switches the engine to reader mode (store/eng.tl eng_reader_on: the newest durable
// superblock's tree in its own small pool, a read that crosses a page the
// owner reused since runs again over the newer superblock, every write
// refused), and lists nothing after. Why a superblock newer or older than
// its view gives the right value: a key a block wrote since the store
// opened is in the owner's tables (they never evict), so in the reader's
// copy of them or in a write set it replays (the mirror stream); a key
// missing there was not written since the open, and every superblock since
// holds the value it had then. sb_store_load checkpoints at open, so no
// superblock older than the open (a log replayed over it) is ever read.
// Pre-Cancun destroys could wipe a stored account's slots without a record
// each; the node runs Osaka (EIP-6780), where none can.
// Gaps: no eviction (the cache keeps every record a block touched); the
// staged batch caps (store/eng.tl: 65,536 accounts, 131,072 slot writes,
// 4,096 codes / 16 MiB per batch) bound the changes between two commits
// (exit 99 past them); TL_VPX persistent workers must stay off: they keep
// a stale view across the owner's commits.
// Exits: 94 a list is full, 95 a table is full, 96 a code past
// SDK_CODE_CAP, 90 + rc % 10 an engine call failed.


const SDK_LCAP = 4194304;           // listed accounts / slots between commits
const SDK_CCAP = 65536;             // new code entries between commits
const SDK_CODE_CAP = 16777216;      // one code read
const SDK_RAM_MIB = 4096;           // the engine's RAM budget: kv's page pool
                                    // is half of it (2 GiB, 524,288 pages),
                                    // its dirty budget half the pool
const SDK_DIRTY = 131072;           // kv's dirty-page budget: a quarter of
                                    // the pool (512 MiB of pages), so a
                                    // checkpoint writes at most that much
                                    // between two blocks (kv's default, half
                                    // the pool, held block p99 at ~3.2 s
                                    // with 6 front workers; docs/REAL_STATE.md)
const SDK_SNAP = 67108864;          // a packed snapshot of sdk_stage's inputs
const SB_E_STORE = 13;            // as node/store_load.tl: the store does not open

var sdk_ready: u64;
var sdk_pid: u64;
var sdk_la: u64;                    // listed account records
@capacity(SDK_LCAP, fatal) var sdk_lan: u64;
var sdk_ls: u64;                    // listed slot records
@capacity(SDK_LCAP, fatal) var sdk_lsn: u64;
var sdk_lc: u64;                    // new code entries
@capacity(SDK_CCAP, fatal) var sdk_lcn: u64;
var sdk_buf: u64;                   // eng_account record (136) + scratch
var sdk_k: u64;                     // eng_next key
var sdk_v: u64;                     // eng_next value
var sdk_cbuf: u64;
var sdk_ms_open: u64;
var sdk_commits: u64;
var sdk_ts: u64;
var sdk_meta: u64;
// The root reuse: st_persist_root stages every listed record and roots that
// batch (eng caches the root and its trie nodes); sdk_final commits the
// state as it stands. When every input sdk_stage reads is byte for byte
// what it was when the batch was rooted (same lists, same values), staging
// again would build the same batch and the same root, so sdk_final commits
// the rooted batch as it is. sdk_snap holds those inputs packed
// (sdk_pack) as rooted, sdk_snapn their length (0: none, stage again);
// sdk_cmp is sdk_final's packing to compare against.
var sdk_snap: u64;
var sdk_cmp: u64;
var sdk_snapn: u64;
var sdk_snapa: u64;
var sdk_snaps: u64;
var sdk_reused: u64;
var sdk_rd: u64;                    // 1: this process is a reader (sdk_reader)
var sdk_wm: u64;                    // 1: a reader's entries arrived (store/warm.tl)
// 1 (a check build only): every entry used is read from the store as well
// and compared, exit 61 on a difference
const SDK_WCK = 0;
const SDK_RD_PAGES = 131072;        // a reader's kv pool: 512 MiB of pages

fn sdk_ms() -> u64 {
    syscall6(228, 1, sdk_ts, 0, 0, 0, 0);
    return load64(sdk_ts) * 1000 + load64(sdk_ts + 8) / 1000000;
}

@once fn sdk_init() -> u64 {
    if sdk_ready == 1 {
        return 0;
    }
    eng_config_dirty(SDK_DIRTY);
    eng_config_defer(1);
    eng_config_prefetch(128);
    sdk_la = mmap(8 * SDK_LCAP);
    sdk_ls = mmap(8 * SDK_LCAP);
    sdk_lc = mmap(8 * SDK_CCAP);
    sdk_buf = mmap(4096);
    sdk_k = sdk_buf + 1024;
    sdk_v = sdk_buf + 1088;
    sdk_ts = sdk_buf + 1216;
    sdk_meta = sdk_buf + 2048;
    sdk_cbuf = mmap(SDK_CODE_CAP);
    sdk_snap = mmap(SDK_SNAP);
    sdk_cmp = mmap(SDK_SNAP);
    sdk_ready = 1;
    return 0;
}

// A failed engine call: the node cannot go on with a state it cannot keep.
@total fn sdk_die(code: u64) -> u64 {
    exit(code);
    return 0;
}

fn sdk_be64(p: u64) -> u64 {
    let v = 0;
    let i = 0;
    while i < 8 fuel 8 {
        v = (v << 8) | load8(p + i);
        i = i + 1;
    }
    return v;
}

fn sdk_list_a(a: u64) -> u64 {
    if load64(a + ST_A_SRNEW) == 0 && sdk_rd == 0 {
        sdk_mark();
        if sdk_lan == SDK_LCAP {
            sdk_die(94);
        }
        store64(a + ST_A_SRNEW, 1);
        store64(sdk_la + 8 * sdk_lan, a);
        sdk_lan = sdk_lan + 1;
    }
    return 0;
}

fn sdk_list_s(s: u64) -> u64 {
    if load64(s + ST_S_PSEQ) == 0 && sdk_rd == 0 {
        sdk_mark();
        if sdk_lsn == SDK_LCAP {
            sdk_die(94);
        }
        store64(s + ST_S_PSEQ, 1);
        store64(sdk_ls + 8 * sdk_lsn, s);
        sdk_lsn = sdk_lsn + 1;
    }
    return 0;
}

// The account record of addr20 from the store (st_tmp holds its table key
// and h its table cell, from st_aget / st_amk).
fn sdk_acct(addr20: u64, h: u64) -> u64 {
    sdk_init();
    let e = st_anew(h);
    if e == ST_FULL {
        sdk_die(95);
    }
    st_keccak256(addr20, 20, e + ST_A_HKEY);
    let b = sdk_buf;
    // the split mempool process's reads (store/warm.tl): answered from its
    // entries when it read the account first, noted when this is it
    let w = 0;
    if sdk_wm == 1 {
        w = wm_acct(addr20, b, kv_block);
        if SDK_WCK == 1 && w != 0 && (2 - eng_account(addr20, b + 1024) != w || (w == 1 && mem_eq(b, b + 1024, 136) == 0)) {
            sdk_die(61);
        }
    }
    if w == 0 {
        w = 2 - eng_account(addr20, b);
        if sdk_rd == 1 {
            wm_note_acct(addr20, b, 2 - w, kv_block);
        }
    }
    if w == 1 {
        // nonce @0, balance @8, code hash @40, storage root @72, cc @104
        store64(e + ST_A_EXISTS, 1);
        store64(e + ST_A_NONCE, load64(b));
        st_cp32(e + ST_A_BAL, b + 8);
        if st_is_zero32(b + 40) == 0 {
            st_cp32(e + ST_A_CH, b + 40);
        }
        st_cp32(e + ST_A_CC, b + 104);
        store64(e + ST_A_PRE, 1);
        if st_eq(b + 72, mpt_eroot, 32) == 1 {
            store64(e + ST_A_PSEQ, 1);
        }
    } else {
        store64(e + ST_A_PSEQ, 1);
    }
    return e;
}

// Every stored slot of account record a into the tables (records already
// there keep their values); a is complete after it. wipe: it is being
// destroyed (sticky until the next commit).
fn sdk_loadall(a: u64, wipe: u64) -> u64 {
    if wipe == 1 {
        store64(a + ST_A_DSL, 1);
        sdk_list_a(a);
    }
    if load64(a + ST_A_PSEQ) == 1 {
        return 0;
    }
    store64(a + ST_A_PSEQ, 1);
    if load64(a + ST_A_PRE) == 0 {
        return 0;
    }
    eng_slots_iter(a + ST_A_ADDR);
    while eng_next(sdk_k, sdk_v) == 1 fuel 4294967296 {
        let k = st_skey(a, sdk_k);
        let c = st_sfind(k, 1);
        if load64(c) == 0 {
            let e = st_snew(a, sdk_k, c);
            if e == ST_FULL {
                sdk_die(95);
            }
            st_keccak256(sdk_k, 32, e + ST_S_HSLOT);
            st_cp32(e + ST_S_VAL, sdk_v);
        }
    }
    return 0;
}

fn sdk_code(ch32: u64, h: u64) -> u64 {
    sdk_init();
    let n = eng_code(ch32, sdk_cbuf, SDK_CODE_CAP);
    if n == 0 {
        return 0;
    }
    if n > SDK_CODE_CAP + 1 {
        sdk_die(96);
    }
    let e = st_cnew_ent(ch32, n - 1, h);
    if e == ST_FULL {
        sdk_die(95);
    }
    rlp_copy(load64(e + 32), sdk_cbuf, n - 1);
    return e;
}

var sdk_m_rc: [u8; 28] = "state_disk: engine call    ";

// rc of engine call tag (1 del_account, 2 put_account, 3 put_slot,
// 4 root_pending, 5 put_code, 6 commit, 7 reader_on): a message and exit
// 90 + rc % 10.
@total fn sdk_rc2(rc: u64, tag: u64) -> u64 {
    if rc != 0 {
        flush();
        let i = 0;
        while i < 27 fuel 27 {
            put(load8(bufaddr(sdk_m_rc) + i));
            i = i + 1;
        }
        put_num(tag);
        put(' ');
        put('r');
        put('c');
        put(' ');
        put_num(rc);
        put(10);
        flush();
        sdk_die(90 + rc % 10);
    }
    return 0;
}

// Every input sdk_stage reads, packed in list order at dst (SDK_SNAP
// bytes): per listed account its EXISTS, NONCE, BAL, CH, CC (112 bytes)
// and DSL, PRE; per listed slot its value and its account's EXISTS and DSL.
// Its length, or 0 when nothing is listed, it does not fit, or an account
// is destroyed (sdk_stage then also reads that account's slot list).
fn sdk_pack(dst: u64) -> u64 {
    let n = 128 * sdk_lan + 48 * sdk_lsn;
    if n == 0 || n > SDK_SNAP {
        return 0;
    }
    let o = 0;
    let i = 0;
    while i < sdk_lan fuel SDK_LCAP {
        let a = load64(sdk_la + 8 * i);
        if load64(a + ST_A_DSL) != 0 {
            return 0;
        }
        let w = 0;
        while w < 112 fuel 14 {
            store64(dst + o + w, load64(a + ST_A_EXISTS + w));
            w = w + 8;
        }
        store64(dst + o + 112, load64(a + ST_A_DSL));
        store64(dst + o + 120, load64(a + ST_A_PRE));
        o = o + 128;
        i = i + 1;
    }
    i = 0;
    while i < sdk_lsn fuel SDK_LCAP {
        let s = load64(sdk_ls + 8 * i);
        let a = load64(s + ST_S_ACCT);
        st_cp32(dst + o, s + ST_S_VAL);
        store64(dst + o + 32, load64(a + ST_A_EXISTS));
        store64(dst + o + 40, load64(a + ST_A_DSL));
        o = o + 48;
        i = i + 1;
    }
    return n;
}

// Every listed record at its current value, over the last commit.
fn sdk_stage() -> u64 {
    eng_abort();
    let i = 0;
    while i < sdk_lan fuel 1099511627776 {
        let a = load64(sdk_la + 8 * i);
        let addr = a + ST_A_ADDR;
        let ex = load64(a + ST_A_EXISTS);
        if load64(a + ST_A_DSL) == 1 {
            sdk_rc2(eng_del_account(addr), 1);
            if ex == 1 {
                sdk_rc2(eng_put_account(addr, load64(a + ST_A_NONCE), a + ST_A_BAL, a + ST_A_CH, a + ST_A_CC), 2);
                let s = load64(a + ST_A_SLOTS);
                while s != 0 fuel 1099511627776 {
                    if st_is_zero32(s + ST_S_VAL) == 0 {
                        sdk_rc2(eng_put_slot(addr, s + ST_S_RAW, s + ST_S_VAL), 3);
                    }
                    s = load64(s + ST_S_NEXT);
                }
            }
        } else if ex == 1 {
            sdk_rc2(eng_put_account(addr, load64(a + ST_A_NONCE), a + ST_A_BAL, a + ST_A_CH, a + ST_A_CC), 2);
        } else if load64(a + ST_A_PRE) == 1 {
            sdk_rc2(eng_del_account(addr), 1);
        }
        i = i + 1;
    }
    i = 0;
    while i < sdk_lsn fuel 1099511627776 {
        let s = load64(sdk_ls + 8 * i);
        let a = load64(s + ST_S_ACCT);
        if load64(a + ST_A_DSL) == 0 && load64(a + ST_A_EXISTS) == 1 {
            sdk_rc2(eng_put_slot(a + ST_A_ADDR, s + ST_S_RAW, s + ST_S_VAL), 3);
        }
        i = i + 1;
    }
    return 0;
}

// state.tl's persisted-mode root: the tables' state as they stand.
fn st_persist_root(out32: u64) -> u64 {
    sdk_init();
    sdk_snapn = 0;
    if sdk_lan == 0 && sdk_lsn == 0 {
        eng_root(out32);
        return 0;
    }
    sdk_stage();
    sdk_rc2(eng_root_pending(out32), 4);
    sdk_snapn = sdk_pack(sdk_snap);
    sdk_snapa = sdk_lan;
    sdk_snaps = sdk_lsn;
    return 0;
}

// The lists' lengths when the open block began, for st_persist_abort:
// taken by the block's first listing (sdk_mark, while state.tl's
// st_in_block is 1), so every record listed after the mark was listed
// inside that block; sdk_mark_ok 1 from then until the block ends (kept,
// aborted) or a commit empties the lists.
var sdk_mark_a: u64;
var sdk_mark_s: u64;
var sdk_mark_ok: u64;

@total fn sdk_mark() -> u64 {
    if st_in_block == 1 && sdk_mark_ok == 0 {
        sdk_mark_a = sdk_lan;
        sdk_mark_s = sdk_lsn;
        sdk_mark_ok = 1;
    }
    return 0;
}

@total fn st_persist_block() -> u64 {
    sdk_mark_ok = 0;
    return 0;
}

// The open block was aborted (state.tl bk_state_abort, after state_revert
// put every record it wrote back). A record the lists took after the mark
// was not listed when the block began, so it was not written since the
// last commit: its value is the store's, and the revert put that value
// back. It leaves the lists (a destroy it saw, DSL, goes with it), so an
// aborted execution (the RPC pool's admission runs one per transaction,
// node/rpc_pool.tl pl_exec) neither stages those records again nor makes
// sdk_final miss the root the build already staged (sdk_snap).
fn st_persist_abort() -> u64 {
    if sdk_mark_ok == 1 && sdk_lan >= sdk_mark_a && sdk_lsn >= sdk_mark_s {
        let i = sdk_mark_a;
        while i < sdk_lan fuel SDK_LCAP {
            store64(load64(sdk_la + 8 * i) + ST_A_SRNEW, 0);
            store64(load64(sdk_la + 8 * i) + ST_A_DSL, 0);
            i = i + 1;
        }
        sdk_lan = sdk_mark_a;
        i = sdk_mark_s;
        while i < sdk_lsn fuel SDK_LCAP {
            store64(load64(sdk_ls + 8 * i) + ST_S_PSEQ, 0);
            i = i + 1;
        }
        sdk_lsn = sdk_mark_s;
    }
    sdk_mark_ok = 0;
    return 0;
}

fn sdk_final(block: u64) -> u64 {
    if syscall6(39, 0, 0, 0, 0, 0, 0) != sdk_pid {
        return 0;
    }
    if sdk_lan == 0 && sdk_lsn == 0 && sdk_lcn == 0 {
        return 0;
    }
    let same = 0;
    if sdk_snapn != 0 && sdk_snapa == sdk_lan && sdk_snaps == sdk_lsn {
        if sdk_pack(sdk_cmp) == sdk_snapn && mem_eq(sdk_snap, sdk_cmp, sdk_snapn) == 1 {
            same = 1;
        }
    }
    sdk_snapn = 0;
    if same == 0 {
        sdk_stage();
    } else {
        sdk_reused = sdk_reused + 1;
    }
    let i = 0;
    while i < sdk_lcn fuel SDK_CCAP {
        let e = load64(sdk_lc + 8 * i);
        sdk_rc2(eng_put_code(e, load64(e + 32), load64(e + 40)), 5);
        i = i + 1;
    }
    sdk_rc2(eng_commit(block), 6);
    sdk_commits = sdk_commits + 1;
    if sdk_wm == 1 && (sdk_commits & 63) == 0 {
        sdk_wm_line();
    }
    i = 0;
    while i < sdk_lan fuel 1099511627776 {
        let a = load64(sdk_la + 8 * i);
        store64(a + ST_A_SRNEW, 0);
        store64(a + ST_A_DSL, 0);
        store64(a + ST_A_PRE, load64(a + ST_A_EXISTS));
        i = i + 1;
    }
    i = 0;
    while i < sdk_lsn fuel 1099511627776 {
        store64(load64(sdk_ls + 8 * i) + ST_S_PSEQ, 0);
        i = i + 1;
    }
    sdk_lan = 0;
    sdk_lsn = 0;
    sdk_lcn = 0;
    sdk_mark_ok = 0;
    return 0;
}

// Every 64th commit with a reader's entries on: "state_disk warm <taken>
// <misses answered> <too new>" (store/warm.tl's counters).
var sdk_m_wm: [u8; 16] = "state_disk warm ";
@total fn sdk_wm_line() -> u64 {
    let i = 0;
    while i < 16 fuel 16 {
        put(load8(bufaddr(sdk_m_wm) + i));
        i = i + 1;
    }
    put_num(wm_n_put);
    put(' ');
    put_num(wm_n_hit);
    put(' ');
    put_num(wm_n_late);
    put(10);
    flush();
    return 0;
}

// The split mempool process's first st_back: it reads, never commits, so
// it lists nothing from here on (the lists it was forked with stay as
// they are, unused), and the engine reads the newest durable superblock.
@total fn sdk_reader() -> u64 {
    sdk_rd = 1;
    sdk_rc2(eng_reader_on(SDK_RD_PAGES), 7);
    return 0;
}

// state.tl's hook (ST_BK_*).
fn st_back(op: u64, x: u64, y: u64, z: u64) -> u64 {
    if st_fork_rd == 3 && sdk_rd == 0 {
        sdk_reader();
    }
    if op == ST_BK_ACCT {
        return sdk_acct(x, y);
    }
    if op == ST_BK_SLOT {
        if load64(x + ST_A_PRE) == 1 {
            let w = 0;
            if sdk_wm == 1 {
                w = wm_slot(x + ST_A_ADDR, y + ST_S_RAW, y + ST_S_VAL, kv_block);
                if SDK_WCK == 1 && w != 0 {
                    eng_slot(x + ST_A_ADDR, y + ST_S_RAW, sdk_buf + 2048);
                    if mem_eq(y + ST_S_VAL, sdk_buf + 2048, 32) == 0 {
                        sdk_die(61);
                    }
                }
            }
            if w == 0 {
                eng_slot(x + ST_A_ADDR, y + ST_S_RAW, y + ST_S_VAL);
                if sdk_rd == 1 {
                    wm_note_slot(x + ST_A_ADDR, y + ST_S_RAW, y + ST_S_VAL, kv_block);
                }
            }
        }
        return 0;
    }
    if op == ST_BK_WARM {
        // a reader takes its entries (x: where their address goes), the
        // owner keeps a reader's (y, z) for its own misses
        if x != 0 {
            return wm_take(x);
        }
        sdk_wm = 1;
        return wm_put(y, z);
    }
    if op == ST_BK_LOADALL {
        return sdk_loadall(x, y);
    }
    if op == ST_BK_CODE {
        return sdk_code(x, y);
    }
    if op == ST_BK_DIRTY_A {
        return sdk_list_a(x);
    }
    if op == ST_BK_DIRTY_S {
        return sdk_list_s(x);
    }
    if op == ST_BK_NEWCODE {
        if sdk_rd == 1 {
            return 0;
        }
        if sdk_lcn == SDK_CCAP {
            sdk_die(94);
        }
        store64(sdk_lc + 8 * sdk_lcn, x);
        sdk_lcn = sdk_lcn + 1;
        return 0;
    }
    if op == ST_BK_FINAL {
        return sdk_final(x);
    }
    if op == ST_BK_BLOCK {
        return eng_block();
    }
    return z;
}

// The node input's F line of a v1 store: the store is the state. 0, or
// SB_E_STORE when it does not open.
fn sb_store_load(path: u64) -> u64 {
    sdk_init();
    let t0 = sdk_ms();
    st_tab_reset();
    if eng_open(path, SDK_RAM_MIB) != 0 {
        return SB_E_STORE;
    }
    // a checkpoint, so the durable superblock holds every block the store
    // has (kv_open replayed its log over an older one): a forked reader
    // (sdk_reader) never reads a superblock older than this open
    eng_kv_ckpt();
    st_fork_rd = 1;
    sdk_ms_open = sdk_ms() - t0;
    sdk_pid = syscall6(39, 0, 0, 0, 0, 0, 0);
    sdk_lan = 0;
    sdk_lsn = 0;
    sdk_lcn = 0;
    st_pmode = 1;
    st_fetch = 1;
    // "state file ok <entries>": the store's dump entries (datadir.tl meta)
    let n = eng_meta(sdk_meta);
    if n >= 64 {
        sf_bl_n = sdk_be64(sdk_meta + 56);
    }
    return 0;
}

// The store's block (eng_block): 0 at a fresh datadir, else the last block
// a node committed into it.
@total fn sdk_store_block() -> u64 {
    if st_fetch == 0 {
        return 0;
    }
    return eng_block();
}

fn sb_store_root(path: u64, dst: u64) -> u64 {
    if eng_open(path, SDK_RAM_MIB) != 0 {
        return 0;
    }
    eng_root(dst);
    eng_close();
    return 1;
}

@total fn sb_store_accounts() -> u64 {
    return 0;
}

@total fn sb_store_slots() -> u64 {
    return 0;
}

@total fn sb_store_ms_open() -> u64 {
    return sdk_ms_open;
}

@total fn sb_store_ms_iter() -> u64 {
    return sdk_commits;
}
@legacy;
