// state_disk2.tl: STATE_FILES=disk2, the node over datadir v2
// (store/v2.tl; docs/DISK_NODE.md, milestone M1). The binding is
// node/state_disk.tl's, one for one, over v2's engine API instead of
// eng.tl's: tl-store's tables (store/state.tl) are a cache over the store,
// kept by node/state_full.tl as in STATE_FILES=full, and every miss asks
// st_back here:
//
//   ST_BK_ACCT     an account record from v2_account (absent ones too, as
//                  a negative cache); one whose storage root is empty, or
//                  that the store lacks, is complete
//   ST_BK_SLOT     a new slot record's value from v2_slot
//   ST_BK_LOADALL  every stored slot of an account being destroyed (or,
//                  with slot preimages, checked for storage), by raw key:
//                  the delta layers keep every slot's raw key, the pages
//                  only on a datadir with slot preimages. Without them a
//                  destroy of an account with a slot on the pages (one no
//                  layer or record overrides) halts (exit 97) rather than
//                  guess; a storage check (EIP-7610) never loads: it is
//                  answered from the store (bk_state_has_storage below),
//                  so an account of the pipeline's waiting layer (its
//                  storage root unknown until the attach) needs no raw
//                  keys either. Post-Cancun SELFDESTRUCT destroys only
//                  accounts created in the same transaction, and EIP-161
//                  deletes only empty accounts, so a live chain does not
//                  reach the halt.
//   ST_BK_CODE     a code entry from v2_code
//   ST_BK_DIRTY_A / ST_BK_DIRTY_S / ST_BK_NEWCODE
//                  list what changed since the last commit (once each)
//   ST_BK_FINAL    the state as it stands is final: stage everything
//                  listed, v2_commit(block)
//
// The seam (docs/DISK_NODE.md 9): a block's writes are staged (sd2_stage:
// v2_put_*), rooted (v2_root_pending), finalized (store/v2_wal.tl
// v2_finalize, M2: a logical WAL record fdatasynced, then a delta layer;
// the merger writes the layers into pages every 32 blocks) or dropped
// (v2_abort). The store opens through v2w_open, which replays the WAL. The root reuse, the abort marks and the per-record fields
// are state_disk.tl's (see its header). Only the process that opened the
// store commits (sd2_pid); a forked reader (node/state_disk2_rd.tl) only
// reads. Exits: 94 a list is full, 95 a table is full, 96 a code past
// SD2_CODE_CAP, 97 a destroy that needs slot preimages, 86 an eviction with pins (state_disk2_ev.tl) found a record
// not where it must be, 98 a reader's
// read kept meeting reused pages, 90 + rc % 10 an engine call failed, 87
// the pipeline's root of a block and the store's differ.

const SD2_LCAP = 4194304;           // listed accounts / slots between commits
const SD2_CCAP = 65536;             // new code entries between commits
const SD2_CODE_CAP = 16777216;      // one code read
const SD2_SNAP = 67108864;          // a packed snapshot of sd2_stage's inputs
const SB_E_STORE = 13;            // as node/store_load.tl: the store does not open

var sd2_ready: u64;
var sd2_pid: u64;
var sd2_la: u64;                    // listed account records
@capacity(SD2_LCAP, fatal) var sd2_lan: u64;
var sd2_ls: u64;                    // listed slot records
@capacity(SD2_LCAP, fatal) var sd2_lsn: u64;
var sd2_lc: u64;                    // new code entries
@capacity(SD2_CCAP, fatal) var sd2_lcn: u64;
var sd2_buf: u64;                   // v2_account record (136) + scratch
var sd2_k: u64;                     // v2_next key
var sd2_v: u64;                     // v2_next value
var sd2_cbuf: u64;
var sd2_ms_open: u64;
var sd2_commits: u64;
var sd2_ts: u64;
var sd2_meta: u64;
// The root reuse: st_persist_root stages every listed record and roots that
// batch (eng caches the root and its trie nodes); sd2_final commits the
// state as it stands. When every input sd2_stage reads is byte for byte
// what it was when the batch was rooted (same lists, same values), staging
// again would build the same batch and the same root, so sd2_final commits
// the rooted batch as it is. sd2_snap holds those inputs packed
// (sd2_pack) as rooted, sd2_snapn their length (0: none, stage again);
// sd2_cmp is sd2_final's packing to compare against.
var sd2_snap: u64;
var sd2_cmp: u64;
var sd2_snapn: u64;
var sd2_snapa: u64;
var sd2_snaps: u64;
var sd2_reused: u64;
var sd2_snapc: u64;                 // codes listed when the batch was rooted
// One root per block (node/state_disk2_kept.tl, docs/DISK_NODE.md 4.1):
// the records the last sd2_stage staged, with 1 when the record was first
// listed inside the open block (sd2_sta, sd2_sts: ptr | in-block), and
// sd2_fin_inb 1 once a block was finalized while open (bk_state_commit's
// order: nothing to keep after it).
var sd2_sta: u64;
@capacity(SD2_LCAP, fatal) var sd2_stan: u64;
var sd2_sts: u64;
@capacity(SD2_LCAP, fatal) var sd2_stsn: u64;
var sd2_fin_inb: u64;
var sd2_kfast: u64;
var sd2_kfall: u64;
var sd2_spk: [u8; 16] = "TL_SPLITVAL=";
var sd2_rslot: u64;                 // the split mempool reader's slot (v2e_reserve's id + 1)
var sd2_radopt: u64;

fn sd2_ms() -> u64 {
    syscall6(228, 1, sd2_ts, 0, 0, 0, 0);
    return load64(sd2_ts) * 1000 + load64(sd2_ts + 8) / 1000000;
}

var sd2_hz0: u64;                   // keccak(32 zero bytes): the hashed slot of slot 0
var sd2_hsb: [u8; 32];              // the hashed slot of the slot v2_next gave (v2_next_hs)

@once fn sd2_init() -> u64 {
    if sd2_ready == 1 {
        return 0;
    }
    sd2_hz0 = arena_alloc(64);
    st_zero(sd2_hz0, 64);
    st_keccak256(sd2_hz0 + 32, 32, sd2_hz0);
    sd2_la = mmap(8 * SD2_LCAP);
    sd2_ls = mmap(8 * SD2_LCAP);
    sd2_lc = mmap(8 * SD2_CCAP);
    sd2_buf = mmap(4096);
    sd2_k = sd2_buf + 1024;
    sd2_v = sd2_buf + 1088;
    sd2_ts = sd2_buf + 1216;
    sd2_meta = sd2_buf + 2048;
    sd2_cbuf = mmap(SD2_CODE_CAP);
    sd2_snap = mmap(SD2_SNAP);
    sd2_cmp = mmap(SD2_SNAP);
    sd2_sta = mmap(16 * SD2_LCAP);
    sd2_sts = mmap(16 * SD2_LCAP);
    sd2k_init();
    sd2_ready = 1;
    return 0;
}

// A failed engine call: the node cannot go on with a state it cannot keep.
var sd2_m_pre: [u8; 64] = "\nstate_disk2: a destroy needs slot preimages\n";

@total fn sd2_die(code: u64) -> u64 {
    if code == 97 {
        let i = 0;
        while i < 64 && sd2_m_pre[i] != 0 fuel 64 {
            put(sd2_m_pre[i]);
            i = i + 1;
        }
    }
    flush();
    exit(code);
    return 0;
}

fn sd2_be64(p: u64) -> u64 {
    let v = 0;
    let i = 0;
    while i < 8 fuel 8 {
        v = (v << 8) | load8(p + i);
        i = i + 1;
    }
    return v;
}

fn sd2_list_a(a: u64) -> u64 {
    if load64(a + ST_A_SRNEW) == 0 && sd2r_is() == 0 {
        sd2_mark();
        if sd2_lan == SD2_LCAP {
            sd2_die(94);
        }
        store64(a + ST_A_SRNEW, 1);
        store64(sd2_la + 8 * sd2_lan, a);
        sd2_lan = sd2_lan + 1;
    }
    return 0;
}

fn sd2_list_s(s: u64) -> u64 {
    if load64(s + ST_S_PSEQ) == 0 && sd2r_is() == 0 {
        sd2_mark();
        if sd2_lsn == SD2_LCAP {
            sd2_die(94);
        }
        store64(s + ST_S_PSEQ, 1);
        store64(sd2_ls + 8 * sd2_lsn, s);
        sd2_lsn = sd2_lsn + 1;
    }
    return 0;
}

// The account record of addr20 from the store (st_tmp holds its table key
// and h its table cell, from st_aget / st_amk).
fn sd2_acct(addr20: u64, h: u64) -> u64 {
    sd2_init();
    let e = st_anew(h);
    if e == ST_FULL {
        sd2_die(95);
    }
    st_keccak256(addr20, 20, e + ST_A_HKEY);
    let b = sd2_buf;
    if sd2r_account(addr20, b) == 1 {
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
fn sd2_loadall(a: u64, wipe: u64) -> u64 {
    if wipe == 1 {
        store64(a + ST_A_DSL, 1);
        sd2_list_a(a);
    }
    if load64(a + ST_A_PSEQ) == 1 {
        return 0;
    }
    store64(a + ST_A_PSEQ, 1);
    if load64(a + ST_A_PRE) == 0 {
        return 0;
    }
    // without preimages a slot on the pages comes with a zero raw key: one
    // whose hashed slot is not keccak(0) has none (sd2_nokey)
    let pre = v2_flags & 1;
    let nokey = 0;
    // a reader runs the iteration again when it met a reused page: the
    // records it made before it are right
    let t = 0;
    let again = 1;
    while again == 1 && t < 8 fuel 8 {
        sd2r_begin();
        v2_slots_iter(a + ST_A_ADDR);
        while v2_next(sd2_k, sd2_v) == 1 fuel 4294967296 {
            v2_next_hs(bufaddr(sd2_hsb));
            if pre == 0 && st_is_zero32(sd2_k) == 1 && st_eq(bufaddr(sd2_hsb), sd2_hz0, 32) == 0 {
                // a stored value with no raw key: no record for it, unless
                // the tables hold the slot already (by its hashed slot)
                if sd2_hasrec(a, bufaddr(sd2_hsb)) == 0 {
                    nokey = 1;
                }
                continue;
            }
            let k = st_skey(a, sd2_k);
            let c = st_sfind(k, 1);
            if load64(c) == 0 {
                let e = st_snew(a, sd2_k, c);
                if e == ST_FULL {
                    sd2_die(95);
                }
                st_keccak256(sd2_k, 32, e + ST_S_HSLOT);
                st_cp32(e + ST_S_VAL, sd2_v);
            }
        }
        again = sd2r_retry(t);
        t = t + 1;
    }
    if nokey == 1 {
        // the store holds a slot of it this process cannot name (a storage
        // check never comes here without preimages: bk_state_has_storage)
        sd2_die(97);
    }
    return 0;
}

// EIP-7610's storage check (state_full.tl's walk is linked as
// sf_has_storage_tab: src-tl/node/sources.sh). An account whose stored
// slots are not all records, on a datadir without slot preimages, is
// answered from the store instead of loading them (which needs raw keys): a
// record holding a value, else a stored value (through every delta layer)
// whose hashed slot no record of it holds (a record holds the value now:
// zero, since none holds one). Elsewhere the walk as before.
fn bk_state_has_storage(addr20: u64) -> u64 {
    let a = st_aget(addr20);
    if a == 0 || load64(a + ST_A_EXISTS) == 0 {
        return 0;
    }
    if st_fetch == 0 || load64(a + ST_A_PSEQ) != 0 || load64(a + ST_A_PRE) == 0 || (v2_flags & 1) != 0 {
        return sf_has_storage_tab(addr20);
    }
    if sd2_anyval(a) == 1 {
        return 1;
    }
    let t = 0;
    let again = 1;
    let found = 0;
    while again == 1 && t < 8 fuel 8 {
        found = 0;
        sd2r_begin();
        v2_slots_iter(a + ST_A_ADDR);
        while v2_next(sd2_k, sd2_v) == 1 fuel 4294967296 {
            v2_next_hs(bufaddr(sd2_hsb));
            if st_is_zero32(sd2_v) == 0 && sd2_hasrec(a, bufaddr(sd2_hsb)) == 0 {
                found = 1;
                break;
            }
        }
        again = sd2r_retry(t);
        t = t + 1;
    }
    sd2_hs_store = sd2_hs_store + 1;
    return found;
}
var sd2_hs_store: u64;              // storage checks answered from the store

// 1 when account record a has a slot record whose hashed slot is hs.
fn sd2_hasrec(a: u64, hs: u64) -> u64 {
    let s = load64(a + ST_A_SLOTS);
    while s != 0 fuel 1099511627776 {
        if st_eq(s + ST_S_HSLOT, hs, 32) == 1 {
            return 1;
        }
        s = load64(s + ST_S_NEXT);
    }
    return 0;
}

// 1 when a slot record of account record a holds a nonzero value.
fn sd2_anyval(a: u64) -> u64 {
    let s = load64(a + ST_A_SLOTS);
    while s != 0 fuel 1099511627776 {
        if st_is_zero32(s + ST_S_VAL) == 0 {
            return 1;
        }
        s = load64(s + ST_S_NEXT);
    }
    return 0;
}

fn sd2_code(ch32: u64, h: u64) -> u64 {
    sd2_init();
    let n = sd2r_code(ch32, sd2_cbuf, SD2_CODE_CAP);
    if n == 0 {
        return 0;
    }
    if n > SD2_CODE_CAP + 1 {
        sd2_die(96);
    }
    let e = st_cnew_ent(ch32, n - 1, h);
    if e == ST_FULL {
        sd2_die(95);
    }
    rlp_copy(load64(e + 32), sd2_cbuf, n - 1);
    return e;
}

var sd2_m_rc: [u8; 28] = "state_disk: engine call    ";

// rc of engine call tag (1 del_account, 2 put_account, 3 put_slot,
// 4 root_pending, 5 put_code, 6 commit): a message and exit 90 + rc % 10.
@total fn sd2_rc2(rc: u64, tag: u64) -> u64 {
    if rc != 0 {
        flush();
        let i = 0;
        while i < 27 fuel 27 {
            put(load8(bufaddr(sd2_m_rc) + i));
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
        sd2_die(90 + rc % 10);
    }
    return 0;
}

// Every input sd2_stage reads, packed in list order at dst (SD2_SNAP
// bytes): per listed account its EXISTS, NONCE, BAL, CH, CC (112 bytes)
// and DSL, PRE; per listed slot its value and its account's EXISTS and DSL.
// Its length, or 0 when nothing is listed, it does not fit, or an account
// is destroyed (sd2_stage then also reads that account's slot list).
fn sd2_pack(dst: u64) -> u64 {
    let n = 128 * sd2_lan + 48 * sd2_lsn;
    if n == 0 || n > SD2_SNAP {
        return 0;
    }
    let o = 0;
    let i = 0;
    while i < sd2_lan fuel SD2_LCAP {
        let a = load64(sd2_la + 8 * i);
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
    while i < sd2_lsn fuel SD2_LCAP {
        let s = load64(sd2_ls + 8 * i);
        let a = load64(s + ST_S_ACCT);
        st_cp32(dst + o, s + ST_S_VAL);
        store64(dst + o + 32, load64(a + ST_A_EXISTS));
        store64(dst + o + 40, load64(a + ST_A_DSL));
        o = o + 48;
        i = i + 1;
    }
    return n;
}

// The staged record r (accounts: sd2_sta, slots: sd2_sts) at list index i.
fn sd2_st_a(a: u64, i: u64) -> u64 {
    let inb = 0;
    if sd2_mark_ok == 1 && i >= sd2_mark_a {
        inb = 1;
    }
    if sd2_stan == SD2_LCAP {
        sd2_die(94);
    }
    store64(sd2_sta + 16 * sd2_stan, a);
    store64(sd2_sta + 16 * sd2_stan + 8, inb);
    sd2_stan = sd2_stan + 1;
    return 0;
}

fn sd2_st_s(s: u64, i: u64) -> u64 {
    let inb = 0;
    if sd2_mark_ok == 1 && i >= sd2_mark_s {
        inb = 1;
    }
    if sd2_stsn == SD2_LCAP {
        sd2_die(94);
    }
    store64(sd2_sts + 16 * sd2_stsn, s);
    store64(sd2_sts + 16 * sd2_stsn + 8, inb);
    sd2_stsn = sd2_stsn + 1;
    return 0;
}

// Every listed record at its current value, over the last commit and the
// kept layers (a record that holds the kept layers' value is not staged).
fn sd2_stage() -> u64 {
    // the records hold keccak(addr) (ST_A_HKEY) and keccak(slot)
    // (ST_S_HSLOT): staged with them, not hashed again
    v2_abort();
    sd2_stan = 0;
    sd2_stsn = 0;
    let i = 0;
    while i < sd2_lan fuel 1099511627776 {
        let a = load64(sd2_la + 8 * i);
        let addr = a + ST_A_ADDR;
        let ex = load64(a + ST_A_EXISTS);
        if load64(a + ST_A_DSL) == 0 && sd2k_skip(a, 1) == 1 {
            // as the kept layers have it
        } else if load64(a + ST_A_DSL) == 1 {
            sd2_st_a(a, i);
            sd2_rc2(v2_del_account_h(addr, a + ST_A_HKEY), 1);
            if ex == 1 {
                sd2_rc2(v2_put_account_h(addr, a + ST_A_HKEY, load64(a + ST_A_NONCE), a + ST_A_BAL, a + ST_A_CH, a + ST_A_CC), 2);
                let s = load64(a + ST_A_SLOTS);
                while s != 0 fuel 1099511627776 {
                    if st_is_zero32(s + ST_S_VAL) == 0 {
                        sd2_rc2(v2_put_slot_hh(addr, a + ST_A_HKEY, s + ST_S_RAW, s + ST_S_HSLOT, s + ST_S_VAL), 3);
                    }
                    s = load64(s + ST_S_NEXT);
                }
            }
        } else if ex == 1 {
            sd2_st_a(a, i);
            sd2_rc2(v2_put_account_h(addr, a + ST_A_HKEY, load64(a + ST_A_NONCE), a + ST_A_BAL, a + ST_A_CH, a + ST_A_CC), 2);
        } else if load64(a + ST_A_PRE) == 1 {
            sd2_st_a(a, i);
            sd2_rc2(v2_del_account_h(addr, a + ST_A_HKEY), 1);
        } else {
            // created and gone since: nothing to stage, but its PRE goes with
            // a kept batch
            sd2_st_a(a, i);
        }
        i = i + 1;
    }
    i = 0;
    while i < sd2_lsn fuel 1099511627776 {
        let s = load64(sd2_ls + 8 * i);
        let a = load64(s + ST_S_ACCT);
        if load64(a + ST_A_DSL) == 0 && load64(a + ST_A_EXISTS) == 1 && sd2k_skip(s, 2) == 0 {
            sd2_st_s(s, i);
            sd2_rc2(v2_put_slot_hh(a + ST_A_ADDR, a + ST_A_HKEY, s + ST_S_RAW, s + ST_S_HSLOT, s + ST_S_VAL), 3);
        }
        i = i + 1;
    }
    return 0;
}

// The listed codes staged (they go with the batch, kept or finalized).
fn sd2_stage_codes() -> u64 {
    let i = 0;
    while i < sd2_lcn fuel SD2_CCAP {
        let e = load64(sd2_lc + 8 * i);
        sd2_rc2(v2_put_code(e, load64(e + 32), load64(e + 40)), 5);
        i = i + 1;
    }
    return 0;
}

// state.tl's persisted-mode root: the tables' state as they stand.
fn sd2_persist_root(out32: u64) -> u64 {
    sd2_init();
    // a layer kept before its root (node/state_disk2_pipe.tl) gets it
    // first: every root below is over the kept layers' roots
    sd2p_settle();
    sd2_snapn = 0;
    if sd2_lan == 0 && sd2_lsn == 0 {
        v2_abort();
        v2_unfin_root(out32);
        return 0;
    }
    sd2_stage();
    if sd2_stan == 0 && sd2_stsn == 0 && sd2_lcn == 0 {
        // every listed record holds the kept layers' value
        v2_abort();
        v2_unfin_root(out32);
        return 0;
    }
    sd2_stage_codes();
    sd2_rc2(sl2_root(out32, st_number), 4);
    sd2_snapn = sd2_pack(sd2_snap);
    sd2_snapa = sd2_lan;
    sd2_snaps = sd2_lsn;
    sd2_snapc = sd2_lcn;
    // a root between blocks (a block's check of its parent, after an
    // overlay switch) is kept too when nothing is kept (the chain recovers
    // after a block that could not be kept): the next block then stages
    // only its own writes over it, and a finalization of that state finds
    // it. Over kept layers such a state is another fork's or the
    // finalized head's (the proposer's rewind after sealing): keeping it
    // would bury the kept blocks under a layer that undoes them, and their
    // finalizations would drop every layer and root again
    if st_in_block == 0 && sd2_snapn != 0 && (sd2_stan > 0 || sd2_stsn > 0) && sd2k_count() == 0 && syscall6(39, 0, 0, 0, 0, 0, 0) == sd2_pid {
        sd2_keep_staged(st_number);
    }
    return 0;
}

// The lists emptied after a batch was kept or finalized: every account's
// PRE is whether it exists in that new base.
fn sd2_lists_done() -> u64 {
    let i = 0;
    while i < sd2_lan fuel 1099511627776 {
        let a = load64(sd2_la + 8 * i);
        store64(a + ST_A_SRNEW, 0);
        store64(a + ST_A_DSL, 0);
        store64(a + ST_A_PRE, load64(a + ST_A_EXISTS));
        i = i + 1;
    }
    i = 0;
    while i < sd2_lsn fuel 1099511627776 {
        store64(load64(sd2_ls + 8 * i) + ST_S_PSEQ, 0);
        i = i + 1;
    }
    sd2_lan = 0;
    sd2_lsn = 0;
    sd2_lcn = 0;
    sd2_snapn = 0;
    sd2_mark_ok = 0;
    return 0;
}

// The sealed block's rooted batch kept (node/state_disk2_kept.tl) when its
// root is the last thing computed over the lists as they stand; a block that
// wrote nothing keeps an empty batch. Otherwise its records stay listed and
// go with the next root.
fn sd2_keep() -> u64 {
    if sd2k_count() >= SD2K_LMAX {
        return 0;
    }
    if sd2_lan == 0 && sd2_lsn == 0 && sd2_lcn == 0 {
        v2_abort();
        sd2_stan = 0;
        sd2_stsn = 0;
        sd2_rc2(v2_root_pending(sd2_buf + 512), 4);
    } else {
        if sd2_snapn == 0 || sd2_snapa != sd2_lan || sd2_snaps != sd2_lsn || sd2_snapc != sd2_lcn {
            return 0;
        }
        if sd2_pack(sd2_cmp) != sd2_snapn || mem_eq(sd2_snap, sd2_cmp, sd2_snapn) != 1 {
            return 0;
        }
    }
    return sd2_keep_staged(st_number);
}

// The rooted staged batch (sd2_stage's records, the listed codes) kept as
// block's layer, the lists emptied; on a refusal the records stay listed
// and the batch stays staged.
fn sd2_keep_staged(block: u64) -> u64 {
    sd2k_begin();
    let i = 0;
    while i < sd2_stan fuel SD2_LCAP {
        if sd2k_add(load64(sd2_sta + 16 * i), 1, load64(sd2_sta + 16 * i + 8)) != 0 {
            return 0;
        }
        i = i + 1;
    }
    i = 0;
    while i < sd2_stsn fuel SD2_LCAP {
        if sd2k_add(load64(sd2_sts + 16 * i), 2, load64(sd2_sts + 16 * i + 8)) != 0 {
            return 0;
        }
        i = i + 1;
    }
    i = 0;
    while i < sd2_lcn fuel SD2_CCAP {
        if sd2k_code(load64(sd2_lc + 8 * i)) != 0 {
            return 0;
        }
        i = i + 1;
    }
    if sd2k_commit(block) != 0 {
        // not kept (a wipe, no room): the records stay listed, and the
        // rooted batch stays staged for the finalization to reuse
        return 0;
    }
    sd2_lists_done();
    return 0;
}

// Every kept layer dropped, newest first: its batch undone in the engine,
// each account's PRE as it was before it, every record and code it staged
// listed again (the base no longer holds them).
fn sd2_kdrop() -> u64 {
    let it = 0;
    while sd2k_count() > 0 && it < SD2K_LMAX fuel SD2K_LMAX {
        it = it + 1;
        sd2_kdrop1();
    }
    sd2_snapn = 0;
    return 0;
}

// The top kept layer dropped, as sd2_kdrop drops each.
fn sd2_kdrop1() -> u64 {
    if sd2k_count() > 0 {
        sd2_rc2(v2_unfin_pop(), 7);
        let n = sd2k_top_n();
        let j = 0;
        while j < n fuel SD2_LCAP {
            let p = sd2k_top_ptr(j);
            if sd2k_top_kind(j) == 1 {
                store64(p + ST_A_PRE, sd2k_top_pre(j));
                sd2_list_a(p);
            } else {
                sd2_list_s(p);
            }
            j = j + 1;
        }
        let c = sd2k_top_cn();
        j = 0;
        while j < c fuel SD2_CCAP {
            if sd2_lcn == SD2_CCAP {
                sd2_die(94);
            }
            store64(sd2_lc + 8 * sd2_lcn, sd2k_top_code(j));
            sd2_lcn = sd2_lcn + 1;
            j = j + 1;
        }
        sd2k_drop_top();
        sd2_kfall = sd2_kfall + 1;
    }
    return 0;
}

// Block final with its state the bottom kept layer's: made durable from
// that layer, no root (v2_finalize_kept). 1 when it was, else 0.
fn sd2_final_kept(block: u64) -> u64 {
    // the bottom layer's own block number does not matter: the checks
    // prove the state, and it is finalized as block
    if sd2k_count() == 0 || st_in_block == 1 || sd2_lcn != 0 {
        return 0;
    }
    if sd2k_chk_layers() == 0 {
        return 0;
    }
    let i = 0;
    while i < sd2_lan fuel 1099511627776 {
        if sd2k_chk_listed(load64(sd2_la + 8 * i), 1) == 0 {
            return 0;
        }
        i = i + 1;
    }
    i = 0;
    while i < sd2_lsn fuel 1099511627776 {
        if sd2k_chk_listed(load64(sd2_ls + 8 * i), 2) == 0 {
            return 0;
        }
        i = i + 1;
    }
    sd2_rc2(v2_finalize_kept(block), 6);
    sd2k_drop_bottom();
    sd2_lists_prune();
    sd2_commits = sd2_commits + 1;
    sd2_kfast = sd2_kfast + 1;
    sd2_snapn = 0;
    return 1;
}

// After a finalization from the bottom kept layer: every listed record was
// in a kept layer and held its value with only the bottom one applied, so
// one that no layer left holds is at its committed value now, and is listed
// no more (as sd2_lists_done leaves it). Otherwise the next finalization
// would find it listed in no layer, its value unknown to the kept layers,
// and drop them all; and every root would stage it again. A destroyed
// account and its slots stay listed.
fn sd2_lists_prune() -> u64 {
    let i = 0;
    let k = 0;
    while i < sd2_lan fuel 1099511627776 {
        let a = load64(sd2_la + 8 * i);
        if load64(a + ST_A_DSL) == 0 && sd2k_top(a) == SD2K_NONE {
            store64(a + ST_A_SRNEW, 0);
            store64(a + ST_A_PRE, load64(a + ST_A_EXISTS));
        } else {
            store64(sd2_la + 8 * k, a);
            k = k + 1;
        }
        i = i + 1;
    }
    if k > SD2_LCAP {
        sd2_die(94);
    }
    sd2_lan = k;
    i = 0;
    k = 0;
    while i < sd2_lsn fuel 1099511627776 {
        let s = load64(sd2_ls + 8 * i);
        if load64(load64(s + ST_S_ACCT) + ST_A_DSL) == 0 && sd2k_top(s) == SD2K_NONE {
            store64(s + ST_S_PSEQ, 0);
        } else {
            store64(sd2_ls + 8 * k, s);
            k = k + 1;
        }
        i = i + 1;
    }
    if k > SD2_LCAP {
        sd2_die(94);
    }
    sd2_lsn = k;
    sd2_mark_ok = 0;
    return 0;
}

// The lists' lengths when the open block began, for st_persist_abort:
// taken by the block's first listing (sd2_mark, while state.tl's
// st_in_block is 1), so every record listed after the mark was listed
// inside that block; sd2_mark_ok 1 from then until the block ends (kept,
// aborted) or a commit empties the lists.
var sd2_mark_a: u64;
var sd2_mark_s: u64;
var sd2_mark_ok: u64;

@total fn sd2_mark() -> u64 {
    if st_in_block == 1 && sd2_mark_ok == 0 {
        sd2_mark_a = sd2_lan;
        sd2_mark_s = sd2_lsn;
        sd2_mark_ok = 1;
    }
    return 0;
}

// The open block's state as it stands is kept (state.tl st_commit_one: an
// overlay sealed, or a block committed after its finalization).
fn sd2_persist_block() -> u64 {
    if sd2_fin_inb == 1 {
        sd2_fin_inb = 0;
    } else if sd2_pp_open != 0 && sd2_pp_open == st_number + 1 {
        // kept already, before its root (pp_st_defer); what it wrote since
        // stays listed
    } else if st_in_block == 1 && sd2_ready == 1 && syscall6(39, 0, 0, 0, 0, 0, 0) == sd2_pid {
        sd2_keep();
    }
    sd2_pp_open = 0;
    sd2_mark_ok = 0;
    return 0;
}

// The open block was aborted (state.tl bk_state_abort, after state_revert
// put every record it wrote back). A record the lists took after the mark
// was not listed when the block began, so it was not written since the
// last commit: its value is the store's, and the revert put that value
// back. It leaves the lists (a destroy it saw, DSL, goes with it), so an
// aborted execution (the RPC pool's admission runs one per transaction,
// node/rpc_pool.tl pl_exec) neither stages those records again nor makes
// sd2_final miss the root the build already staged (sd2_snap).
fn sd2_persist_abort() -> u64 {
    if sd2_mark_ok == 1 && sd2_lan >= sd2_mark_a && sd2_lsn >= sd2_mark_s {
        let i = sd2_mark_a;
        while i < sd2_lan fuel SD2_LCAP {
            store64(load64(sd2_la + 8 * i) + ST_A_SRNEW, 0);
            store64(load64(sd2_la + 8 * i) + ST_A_DSL, 0);
            i = i + 1;
        }
        sd2_lan = sd2_mark_a;
        i = sd2_mark_s;
        while i < sd2_lsn fuel SD2_LCAP {
            store64(load64(sd2_ls + 8 * i) + ST_S_PSEQ, 0);
            i = i + 1;
        }
        sd2_lsn = sd2_mark_s;
    }
    sd2_mark_ok = 0;
    if sd2_pp_open != 0 && sd2_pp_open == st_number + 1 {
        // the block pp_st_defer kept is gone: its layer too, its records
        // listed again at the values the revert left
        pp_st_drop(st_number);
    }
    sd2_pp_open = 0;
    return 0;
}

fn sd2_final(block: u64) -> u64 {
    if syscall6(39, 0, 0, 0, 0, 0, 0) != sd2_pid {
        return 0;
    }
    if st_in_block == 1 {
        sd2_fin_inb = 1;
    }
    // a reader slot no process took within 8 adoptions is given back
    if sd2_rslot != 0 && v2l_pin_pid(sd2_rslot - 1) == 0 && v2e_adoptions() > wadd(sd2_radopt, 8) {
        v2e_release(sd2_rslot);
        sd2_rslot = 0;
    }
    // a layer kept before its root is finalized only once it has it, and
    // dropping every kept layer needs it too: the pipeline then returns
    // the root it got (node/state_disk2_pipe.tl)
    if v2_keep_waiting() == 1 && sd2k_count() == 1 {
        sd2p_settle();
    }
    if sd2_final_kept(block) == 1 {
        return 0;
    }
    // the pipeline's pending block, the top kept layer, is kept again once
    // this block is final (sd2_rekeep)
    let rk = 0;
    let rkb = 0;
    let rkf = 0;
    let rkn = 0;
    let rkc = 0;
    let rkcn = 0;
    if sd2k_count() > 0 {
        sd2p_settle();
        if sd2p_block() != 0 && sd2p_have_root() == 1 && sd2k_top_block() == sd2p_block() - 1 && v2_unfin_block(v2_unfin() - 1) == sd2p_block() - 1 {
            rk = 1;
            rkb = sd2p_block() - 1;
            rkf = sd2k_top_first();
            rkn = sd2k_top_n();
            rkc = sd2k_top_cfirst();
            rkcn = sd2k_top_cn();
        }
        sd2_kdrop();
    }
    if sd2_lan == 0 && sd2_lsn == 0 && sd2_lcn == 0 {
        if rk == 1 {
            sd2_rekeep(rkb, rkf, rkn, rkc, rkcn);
        }
        return 0;
    }
    let same = 0;
    if sd2_snapn != 0 && sd2_snapa == sd2_lan && sd2_snaps == sd2_lsn {
        if sd2_pack(sd2_cmp) == sd2_snapn && mem_eq(sd2_snap, sd2_cmp, sd2_snapn) == 1 {
            same = 1;
        }
    }
    if same == 1 && sd2_snapc != sd2_lcn {
        same = 0;
    }
    sd2_snapn = 0;
    if same == 0 {
        sd2_stage();
        sd2_stage_codes();
    } else {
        sd2_reused = sd2_reused + 1;
    }
    sd2_rc2(v2_finalize(block), 6);
    sd2_commits = sd2_commits + 1;
    sd2_lists_done();
    if rk == 1 {
        sd2_rekeep(rkb, rkf, rkn, rkc, rkcn);
    }
    return 0;
}

// After a finalization from staging dropped every kept layer, the pending
// block's (node/state_disk2_pipe.tl, its root known) kept again over the
// new commit from its entries (n from first: each record's value after
// the block) and codes (cn from cfirst), which sd2k_drop_top left in
// place: otherwise the next block's batch would hold this one's writes
// too, and this block's finalization would drop the layers above it again,
// and so on for every block after. Its root is made here and must be the
// one the pipeline gave out (exit 87 otherwise: one of them is wrong); the
// records are listed again at their values now. Nothing is kept when the
// batch has a wipe or there is no room (its records stay listed).
fn sd2_rekeep(block: u64, first: u64, n: u64, cfirst: u64, cn: u64) -> u64 {
    v2_abort();
    let j = 0;
    while j < n fuel SD2_LCAP {
        let e = sd2k_ep(first + j);
        let p = load64(e);
        let w = e + 32;
        if load64(e + 8) == 1 {
            if load64(w) == 1 {
                sd2_rc2(v2_put_account_h(p + ST_A_ADDR, p + ST_A_HKEY, load64(w + 8), w + 16, w + 48, w + 80), 2);
            } else if load64(p + ST_A_PRE) == 1 {
                sd2_rc2(v2_del_account_h(p + ST_A_ADDR, p + ST_A_HKEY), 1);
            }
        } else {
            let a = load64(p + ST_S_ACCT);
            sd2_rc2(v2_put_slot_hh(a + ST_A_ADDR, a + ST_A_HKEY, p + ST_S_RAW, p + ST_S_HSLOT, w), 3);
        }
        j = j + 1;
    }
    j = 0;
    while j < cn fuel SD2_CCAP {
        let c = sd2k_cdr(cfirst + j);
        sd2_rc2(v2_put_code(c, load64(c + 32), load64(c + 40)), 5);
        j = j + 1;
    }
    sd2_rc2(v2_root_pending(sd2_buf + 512), 4);
    if sd2p_root_is(sd2_buf + 512) == 0 {
        sd2_die(87);
    }
    sd2k_begin();
    j = 0;
    while j < n fuel SD2_LCAP {
        if sd2k_readd(first + j) != 0 {
            v2_abort();
            return 0;
        }
        j = j + 1;
    }
    j = 0;
    while j < cn fuel SD2_CCAP {
        if sd2k_code(sd2k_cdr(cfirst + j)) != 0 {
            v2_abort();
            return 0;
        }
        j = j + 1;
    }
    let m0 = sd2k_count();
    sd2k_commit(block);
    if sd2k_count() == m0 {
        v2_abort();
        return 0;
    }
    // listed at their values now (the base holds the block's); an
    // account's PRE is whether it exists with the block applied
    j = 0;
    while j < n fuel SD2_LCAP {
        let e2 = sd2k_ep(sd2k_top_first() + j);
        let p2 = load64(e2);
        if load64(e2 + 8) == 1 {
            sd2_list_a(p2);
            store64(p2 + ST_A_PRE, load64(e2 + 32));
        } else {
            sd2_list_s(p2);
        }
        j = j + 1;
    }
    sd2_snapn = 0;
    sd2_rekeeps = sd2_rekeeps + 1;
    return 0;
}
var sd2_rekeeps: u64;

// Root-ahead (store/v2_root.tl, docs/DISK_NODE.md 4.3): every SD2_AHEAD
// slot writes, the slots written since the last pass, of live accounts,
// are noted at their current value (a destroyed account's owner is rooted whole) and the
// buckets whose notes changed are planned for the root workers while the
// block goes on executing. Values may be mid-transaction: the root reuses
// an ahead bucket only when its staged leaves are byte for byte the ones
// planned, over the same base. The notes are dropped whenever the lists
// were emptied or cut back since the last pass.
// A pass notes only the slot records written since the last one (state.tl
// stores the value before it lists the write, and lists every write), so
// a block costs one note per write rather than a rescan of every listed
// slot per pass; the first pass after the notes were dropped (or past the
// touched list's room) notes every listed slot.
const SD2_AHEAD = 256;
const SD2_AHT = 65536;              // writes remembered between passes
var sd2_ah_seen: u64;
var sd2_ah_tl: [u64; 65536];
@capacity(SD2_AHT, drop) var sd2_ah_tn: u64;
var sd2_ah_full: u64;               // 1: the next pass notes every listed slot

fn sd2_ah_one(s: u64) -> u64 {
    let a = load64(s + ST_S_ACCT);
    if load64(a + ST_A_DSL) == 0 && load64(a + ST_A_EXISTS) == 1 && sd2k_skip(s, 2) == 0 {
        v2r_ah_note(s, a + ST_A_ADDR, s + ST_S_RAW, s + ST_S_VAL);
    }
    return 0;
}

fn sd2_ahead(s: u64) -> u64 {
    if sd2r_is() == 1 {
        // a reader's root workers are the node's
        return 0;
    }
    if sd2_lsn < sd2_ah_seen {
        v2r_ah_clear();
        sd2_ah_full = 1;
        sd2_ah_tn = 0;
    }
    sd2_ah_seen = sd2_lsn;
    if st_in_block == 0 {
        // positioning (ovl_home, an overlay switch: sf_unapply and
        // sf_apply write every record back): no root of that state is due,
        // and once a block's batch was kept the lists start empty, so each
        // record would be noted again; the block's first pass catches up
        sd2_ah_full = 1;
        sd2_ah_tn = 0;
        return 0;
    }
    if sd2_ah_tn < SD2_AHT {
        sd2_ah_tl[sd2_ah_tn] = s;
        sd2_ah_tn = sd2_ah_tn + 1;
    } else {
        sd2_ah_full = 1;
    }
    if sd2_ah_tn < SD2_AHEAD && sd2_ah_full == 0 {
        return 0;
    }
    if sd2_ah_full == 1 {
        let i = 0;
        while i < sd2_lsn fuel SD2_LCAP {
            sd2_ah_one(load64(sd2_ls + 8 * i));
            i = i + 1;
        }
    } else {
        let j = 0;
        while j < sd2_ah_tn && j < SD2_AHT fuel SD2_AHT {
            sd2_ah_one(sd2_ah_tl[j]);
            j = j + 1;
        }
    }
    sd2_ah_full = 0;
    sd2_ah_tn = 0;
    v2r_ah_go();
    return 0;
}

// --- the pipelined node (node/state_disk2_pipe.tl, TL_PIPE=1) ------------------
// pp_st_defer keeps the open block's batch before its root: every listed
// record staged (sd2_stage), and kept as sd2_keep_staged keeps a rooted
// batch, the store's keep being v2_keep_defer's (sealer2.tl sl2_keep while
// armed); the lists empty after, so the next block (begun after ovl_seal,
// or stacked) lists only its own writes. The kept-layer binding takes each
// record's value before the block from the open block's journal, so the
// block must still be open. ovl_seal then keeps nothing more for it
// (st_persist_block), and an abort of it drops the layer (st_persist_abort).
var sd2_pp_open: u64;               // the open block's number + 1 when pp_st_defer kept it

@trusted("the pipelined store interface (node/pipe.tl) over this file's staging and kept layers (@legacy, not checked yet): the open block block's writes kept as the waiting layer and published to the sealer; 0 when deferred, else nonzero with nothing kept") fn pp_st_defer(block: u64) -> u64 {
    if sd2_ready == 0 || st_in_block == 0 || st_number != block || sd2r_is() == 1 {
        return 1;
    }
    if syscall6(39, 0, 0, 0, 0, 0, 0) != sd2_pid || sd2_fin_inb == 1 || sd2_pp_open != 0 {
        return 1;
    }
    if sd2k_count() >= SD2K_LMAX {
        return 2;
    }
    if sd2p_can() == 0 {
        return 3;
    }
    sd2_snapn = 0;
    sd2_stage();
    sd2_stage_codes();
    let m0 = sd2k_count();
    sd2p_arm_keep();
    sd2_keep_staged(block);
    sd2p_disarm();
    if sd2k_count() == m0 {
        // not kept (a wipe, no room): the records stay listed, as before
        v2_abort();
        return 4;
    }
    sd2_pp_open = block + 1;
    return 0;
}

// Block's kept layer dropped, with every kept layer above it (a pending
// block given up: the propose path's drop of its provisional overlay), its
// records and codes listed again; nothing when no kept layer is block's
// (its layers went with a finalization from staging, or a reopen).
@trusted("the pipelined store interface (node/pipe.tl) over this file's kept layers (@legacy, not checked yet): block's kept layer and every one above it dropped, their records listed again; 0, or 1 outside the store's process") fn pp_st_drop(block: u64) -> u64 {
    if sd2_ready == 0 || syscall6(39, 0, 0, 0, 0, 0, 0) != sd2_pid {
        return 1;
    }
    let found = 0;
    let i = 0;
    while i < v2_unfin() && i < SD2K_LMAX fuel SD2K_LMAX {
        if v2_unfin_block(i) == block {
            found = 1;
        }
        i = i + 1;
    }
    let it = 0;
    while found == 1 && sd2k_count() > 0 && it < SD2K_LMAX fuel SD2K_LMAX {
        it = it + 1;
        let top = v2_unfin_block(v2_unfin() - 1);
        sd2_kdrop1();
        if top == block {
            found = 0;
        }
    }
    sd2_snapn = 0;
    if sd2_pp_open == block + 1 && st_in_block == 1 && st_number == block {
        sd2_pp_open = 0;
    }
    sd2p_dropped(block);
    return 0;
}

// state.tl's hook (ST_BK_*).
fn sd2_back(op: u64, x: u64, y: u64, z: u64) -> u64 {
    if st_fork_rd == 3 && sd2r_is() == 0 {
        // the split mempool process (node/spv.tl): a reader from here on
        // (node/state_disk2_rd.tl), over the slot reserved at open
        sd2r_start(sd2_rslot);
    }
    if op == ST_BK_ACCT {
        return sd2_acct(x, y);
    }
    if op == ST_BK_SLOT {
        // the expiring-nonce precompile's ring and seen set, resident
        // (node/state_disk2_hot.tl)
        if load64(x + ST_A_PRE) == 1 && sd2h_hint(x, y) == 0 {
            sd2r_slot(x + ST_A_ADDR, y + ST_S_RAW, y + ST_S_VAL);
        }
        return 0;
    }
    if op == ST_BK_LOADALL {
        return sd2_loadall(x, y);
    }
    if op == ST_BK_CODE {
        return sd2_code(x, y);
    }
    if op == ST_BK_DIRTY_A {
        return sd2_list_a(x);
    }
    if op == ST_BK_DIRTY_S {
        sd2_list_s(x);
        return sd2_ahead(x);
    }
    if op == ST_BK_NEWCODE {
        if sd2r_is() == 1 {
            return 0;
        }
        if sd2_lcn == SD2_CCAP {
            sd2_die(94);
        }
        store64(sd2_lc + 8 * sd2_lcn, x);
        sd2_lcn = sd2_lcn + 1;
        return 0;
    }
    if op == ST_BK_FINAL {
        return sd2_final(x);
    }
    if op == ST_BK_BLOCK {
        return v2_block();
    }
    if op == ST_BK_IDLE {
        return sd2e_idle();
    }
    return z;
}

var sd2_path: [u8; 4096];
var sd2_pwk: [u8; 16] = "TL_V2_PREWRITE=";

// v2_open of the NUL-terminated path (within 4096 bytes): 0, or its code.
fn sd2_open(path: u64) -> u64 {
    let i = 0;
    while i < 4095 fuel 4095 {
        let c = load8(path + i);
        sd2_path[i] = c;
        if c == 0 {
            return v2w_open(bufaddr(sd2_path));
        }
        i = i + 1;
    }
    return 7;
}

// The node input's F line of a v2 store: the store is the state. 0, or
// SB_E_STORE when it does not open.
fn sb_store_load(path: u64) -> u64 {
    sd2_init();
    let t0 = sd2_ms();
    st_tab_reset();
    sd2h_init();
    // a fresh WAL pre-written (store/v2_wal.tl v2w_prewrite)
    v2w_prewrite = imp_env(bufaddr(sd2_pwk), 15, 0);
    // the eviction's pin bitmaps and copy areas (node/state_disk2_ev.tl),
    // mapped once here: nothing a block runs allocates
    sd2e_pinit();
    if sd2_open(path) != 0 {
        return SB_E_STORE;
    }
    sd2_ms_open = sd2_ms() - t0;
    sd2_pid = syscall6(39, 0, 0, 0, 0, 0, 0);
    sd2_lan = 0;
    sd2_lsn = 0;
    sd2_lcn = 0;
    sd2k_reset();
    sd2_fin_inb = 0;
    st_pmode = 1;
    st_fetch = 1;
    // forked readers (TL_SPLITVAL's mempool process) read it:
    // node/state_disk2_rd.tl. Its slot is reserved now, so its pins hold
    // what it is forked with (released if it never takes it)
    st_fork_rd = 1;
    sd2_pp_open = 0;
    sd2p_open();
    sd2_rslot = sl2_open();
    if imp_env(bufaddr(sd2_spk), 12, 0) == 1 {
        sd2_rslot = v2e_reserve();
        sd2_radopt = v2e_adoptions();
    }
    // "state file ok <entries>": the store's dump entries (datadir.tl meta)
    let n = v2_meta(sd2_meta);
    if n >= 64 {
        sf_bl_n = sd2_be64(sd2_meta + 56);
    }
    sd2h_open();
    return 0;
}

// The store's block (eng_block): 0 at a fresh datadir, else the last block
// a node committed into it.
@total fn sd2_store_block() -> u64 {
    if st_fetch == 0 {
        return 0;
    }
    return v2_block();
}

fn sb_store_root(path: u64, dst: u64) -> u64 {
    if sd2_open(path) != 0 {
        return 0;
    }
    v2_root(dst);
    v2w_drop();
    return 1;
}

@total fn sb_store_accounts() -> u64 {
    return 0;
}

@total fn sb_store_slots() -> u64 {
    return 0;
}

@total fn sb_store_ms_open() -> u64 {
    return sd2_ms_open;
}

@total fn sb_store_ms_iter() -> u64 {
    return sd2_commits;
}
@legacy;
