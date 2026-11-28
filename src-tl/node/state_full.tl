// Full node state from genesis (stateful node; validator and devnet
// follower path): the state_* hooks of node/iface.tl kept across blocks,
// with no A/S prestate or W witness lines after genesis. The tables,
// journal and incremental state root are tl-store's state.tl (st_*: hashed
// account / slot / code tables, one undo journal per block, mpt_mem tries
// updated from dirty records); this file adds what the node needs on top:
//
//   genesis   prestate_account / prestate_slot lines before the first block
//             (the genesis alloc of node/genesis.sh, block 0's A/S lines)
//             load the state with st_load_*; the next prestate_reset (the
//             B line of block 1) seals it. Later A/S lines and every W line
//             are ignored: the state is the node's own. state.tl's
//             bk_state_begin_block compares the parent root the import passes
//             (the parent header's state root) with the current root, so
//             block 1 checks the genesis root and every block checks that
//             its parent was applied exactly.
//   exists    bk_state_exists / bk_state_has_storage (EIP-161, EIP-7610) over the
//             account table and the account's slot list.
//   overlays  candidate blocks for the voter, on different parents, that
//             can be executed, kept and discarded without touching the
//             committed state:
//               ovl_head(d32)      digest of the committed head (genesis)
//               ovl_open(d32)      position the state at parent d32 (the
//                                  committed head or a sealed overlay);
//                                  then bk_state_begin_block / exec / state_root
//               ovl_seal(d32)      keep the open block as overlay d32
//               ovl_drop(d32)      discard overlay d32 and its descendants;
//                                  ovl_drop(0) discards the open block
//               ovl_commit(d32)    make overlay d32 (and its ancestors) the
//                                  committed state; forks of it are dropped,
//                                  its descendants stay, and the records of
//                                  the overlays left move to the front of
//                                  the pool (sf_compact), so a validator
//                                  that always holds some never runs out
//               ovl_home()         drop the open block and position the
//                                  state at the committed head (readers of
//                                  the committed state between candidates)
//               ovl_has(d32)       1 when overlay d32 is kept
//               ovl_nth(i)         the digest of overlay slot i (0: free),
//                                  i < ovl_max()
//               ovl_on()           1 (the other state files' stubs: 0)
//             A sealed overlay holds, per account / slot record its block
//             changed, the value before and after (from the block's journal,
//             first record = before). The state is always positioned on one
//             path from the committed head: switching to another candidate
//             writes the before values back down to the common ancestor and
//             the after values up the new branch, marking each record dirty,
//             so state_root follows (tries are canonical: the root depends
//             only on the current values). Cost is proportional to the
//             records the switched blocks touched, not to the state size.
//   history  the committed blocks' records (value before and after, as an
//             overlay holds them) for the last blocks, in a ring, so the
//             state can be positioned at an older block and back
//             (sfh_goto / sfh_home: node/rpc_proof_full.tl's eth_getProof at
//             an older block). bk_state_commit files the journal's records
//             under the block (the first of a stack of blocks to the last),
//             ovl_commit each committed overlay's. A block whose records
//             the ring overwrote, or whose chain down to the target has a
//             gap, cannot be positioned at (sfh_goto answers 1).
// Build note: tl-store's state.tl is linked with its bk_state_begin_block
// renamed st_begin_one and its bk_state_commit st_commit_one (sources.sh
// stages the copy), since this file's bk_state_begin_block stacks blocks and
// its bk_state_commit files the history. sources.sh also generates
// sf_exec_full(), which sets tl-exec's na_full_state when the exec seam
// has it (the EIP-2935 write is skipped for a code-less history contract
// only on a full state).
// Memory mode only (state.tl's st_pmode 0): ovl_seal ends the block with
// bk_state_commit, whose persistence hook must be the no-op.
// Build (sources.sh STATE_FILES): store mpt_mem.tl, state.tl,
// drivers/state_kv_stub.tl, then this file.

const SF_NONE = 18446744073709551615;
const SF_OV_MAX = 1024;
const SF_REC = 240;           // kind, rec, before (nonce, exists, balance 32, code hash 32, commitment 32), after (same)
const SF_SIDE = 112;          // one side of a record
const SF_POOL = 4294967296;   // record pool bytes (mmap, touched as used)
const SF_PREC = 17895697;     // records the pool holds: SF_POOL / SF_REC
const SF_SET = 8388608;       // capture set cells (>= 2 * journal cap)
const SF_SETB = 67108864;     // its bytes, of keys and of epochs: 8 * SF_SET

var sf_ready: u64;
var sf_gen: u64;              // 1 until the genesis alloc is sealed
var sf_gen_n: u64;            // accounts loaded from it
var sf_tmp: [u8; 256];
@range(140737488355328) var sf_pool: u64;
var sf_pn: u64;               // records used
var sf_ov_live: [u8; SF_OV_MAX];
var sf_ov_par: [u64; SF_OV_MAX];
var sf_ov_rs: [u64; SF_OV_MAX];
var sf_ov_rn: [u64; SF_OV_MAX];
var sf_ov_dig: [u8; 32768];   // 32 per overlay (32 * SF_OV_MAX)
@range(SF_OV_MAX - 1) var sf_path: [u64; SF_OV_MAX];
@range(SF_OV_MAX) var sf_depth: u64;
@range(SF_OV_MAX - 1) var sf_tp: [u64; SF_OV_MAX];
var sf_open: u64;
var sf_open_par: u64;
var sf_head: [u8; 32];
var sf_set_key: u64;          // capture set: record pointers
var sf_set_ep: u64;           // capture set: epoch of each cell
var sf_epoch: u64;
var sf_applied: u64;          // records written by switches (stats)
var sf_cm: [u64; SF_OV_MAX];  // sf_compact's marks
var sf_cgen: u64;
var sf_canary: u64;           // tests only: 1 seal loses a record, 2 drop leaves the dropped writes applied
var sf_blk_first: u64;        // number of the first block of the open stack
var sf_ov_num: [u64; SF_OV_MAX];   // an overlay's block number
var sf_ov_first: [u64; SF_OV_MAX]; // and the first block its records cover
// Where the tries are (sf_tpos): a block's state_root leaves them holding
// the tables' values exactly (no dirty record), and ovl_seal keeps that
// position as the overlay's slot + 2 (1: the committed head, once
// ovl_commit made that overlay the head; 0: unknown), with st_tgen
// (store/state.tl: bumped whenever a trie changes). Positioning writes
// records back and forth (vt_rewind's ovl_home, then node_finalized's
// ovl_commit), marking each dirty; when the state is positioned at sf_tpos
// again with no trie change since, every table record holds the value its
// trie leaf has, so sf_tclean drops the marks and keeps the root instead
// of inserting and hashing each record again (the next block's parent root
// check, bk_state_begin_block, then costs nothing).
var sf_tpos: u64;
var sf_tgen: u64;
var sf_n_tclean: u64;         // positionings that kept the root (stats)

// Record i of the pool; past SF_POOL halts (92) like the filing that fills it.
@total @span(return, SF_REC) fn sf_rec(i: u64) -> u64 {
    if sf_pool == 0 || i >= SF_PREC {
        exit(92);
        return bufaddr(sfh_zrec);
    }
    return sf_pool + SF_REC * i;
}

// ---- store/state.tl (the store lane's, @legacy; not checked yet) ----
// This file reaches state.tl's records, journal and dirty lists, and the
// state.tl functions that are not checked, only through these @trusted
// leaves; everything else here is checked.

@trusted("e is a store/state.tl account record: a nonzero st_aget, st_amk or st_load_acct result (ST_FULL is 0), the record word of a kind-1 journal record or overlay record, or a slot record's ST_S_ACCT; ST_A_SIZE bytes of st_aslab's mapping, never unmapped") @span(return, ST_A_SIZE) fn sfa(e: u64) -> u64 { return e; }
@trusted("e is a store/state.tl slot record: a nonzero st_smk, st_snew, st_load_slot or table cell result (ST_FULL is 0), a nonzero ST_A_SLOTS or ST_S_NEXT link, or the record word of a kind-2 journal record or overlay record; ST_S_SIZE bytes of st_sslab's mapping, never unmapped") @span(return, ST_S_SIZE) fn sfs(e: u64) -> u64 { return e; }
@trusted("store/state.tl's journal record j: ST_J_REC bytes of st_j's mapping (ST_J_CAP records, never unmapped); halts unless j < st_jn <= ST_J_CAP") @span(return, ST_J_REC) fn sfj(j: u64) -> u64 {
    if j >= st_jn || j >= ST_J_CAP {
        exit(93);
    }
    return st_j + ST_J_REC * j;
}
@trusted("e is a nonzero st_cent result: a store/state.tl code entry, ST_C_SIZE bytes of its code entry slab, never unmapped") @span(return, ST_C_SIZE) fn sfc(e: u64) -> u64 { return e; }
@trusted("ec is a code entry (sfc): word 32 points at its code, the word 40 bytes st_cnew_ent or st_load_code reserved for it in the code byte slab; halts unless len is word 40") @span(ec, ST_C_SIZE, return, len) fn sf_cdata(ec: u64, len: u64) -> u64 {
    if load64(ec + 40) != len {
        exit(93);
    }
    return load64(ec + 32);
}
@trusted("store/state.tl's st_init (@legacy, not checked yet)") fn sfx_init() -> u64 { return st_init(); }
@trusted("store/state.tl's st_aget of the 20 bytes at addr20 (@legacy, not checked yet): 0 or the account record") fn sfx_aget(addr20: u64) -> u64 { return st_aget(addr20); }
@trusted("store/state.tl's st_amk of the 20 bytes at addr20 (@legacy, not checked yet): the account record, 0 when the slab is full") fn sfx_amk(addr20: u64) -> u64 { return st_amk(addr20); }
@trusted("store/state.tl's st_smk of account record a and the 32 bytes at slot32 (@legacy, not checked yet): the slot record, 0 when the slab is full") fn sfx_smk(a: u64, slot32: u64) -> u64 { return st_smk(a, slot32); }
@trusted("store/state.tl's st_skey and st_sfind (@legacy, not checked yet): the slot table cell of account record a and the 32 bytes at key32, made when absent; the record it holds (0: none) stored at the 8-byte span out") @span(out, 8) fn sfx_scell(a: u64, key32: u64, out: u64) -> u64 {
    let c = st_sfind(st_skey(a, key32), 1);
    store64(out, load64(c));
    return c;
}
@trusted("store/state.tl's st_snew of account record a, the 32 bytes at key32 and sfx_scell's cell c (@legacy, not checked yet): the new slot record, 0 when the slab is full") fn sfx_snew(a: u64, key32: u64, c: u64) -> u64 { return st_snew(a, key32, c); }
@trusted("store/state.tl's st_probe of the code table (st_ctab's st_ccap words) for the 32 bytes at ch32 (@legacy, not checked yet): its cell index, for st_cent") fn sfx_cprobe(ch32: u64) -> u64 { return st_probe(st_ctab, st_ccap, ch32, 32); }
@trusted("store/state.tl's st_cnew_ent of the 32 bytes at ch32, len and cell h (@legacy, not checked yet), its len code bytes copied from src: 0 when the code slabs are full") @span(ch32, 32, src, len) fn sfx_cnew(ch32: u64, len: u64, h: u64, src: u64) -> u64 {
    let e = st_cnew_ent(ch32, len, h);
    if e != ST_FULL {
        rlp_copy(load64(e + 32), src, len);
    }
    return e;
}
@trusted("store/state.tl's st_dirty_a of account record a (@legacy, not checked yet)") fn sfx_dirty_a(a: u64) -> u64 { return st_dirty_a(a); }
@trusted("store/state.tl's st_dirty_s of slot record s (@legacy, not checked yet)") fn sfx_dirty_s(s: u64) -> u64 { return st_dirty_s(s); }
@trusted("store/state.tl's st_jacct of account record a (@legacy, not checked yet)") fn sfx_jacct(a: u64) -> u64 { return st_jacct(a); }
@trusted("store/state.tl's st_jslot of slot record s (@legacy, not checked yet)") fn sfx_jslot(s: u64) -> u64 { return st_jslot(s); }
@trusted("store/state.tl's bk_state_begin_block, linked as st_begin_one (@legacy, not checked yet): parent_root32 is 0 or 32 bytes") fn sfx_begin(number: u64, parent_root32: u64) -> u64 { return st_begin_one(number, parent_root32); }
@trusted("store/state.tl's state_root into the 32 bytes at out32 (@legacy, not checked yet)") @span(out32, 32) fn sfx_root(out32: u64) -> u64 { return state_root(out32); }
@trusted("store/state.tl's bk_state_commit, linked as st_commit_one (@legacy, not checked yet)") fn sfx_commit() -> u64 { return st_commit_one(); }
@trusted("store/state.tl's bk_state_abort (@legacy, not checked yet)") fn sfx_abort() -> u64 { return bk_state_abort(); }
@trusted("store/state.tl's st_eq of n bytes at a and b (@legacy, not checked yet); the callers pass 32-byte digests and roots, n <= 112") fn sfx_eq(a: u64, b: u64, n: u64) -> u64 { return st_eq(a, b, n); }
@trusted("store/state.tl's st_load_acct of the 20 bytes at addr20 and the 32 bytes at hkey32, bal32 and ch32 (@legacy, not checked yet): the record, 0 when the slab is full") fn sfx_load_acct(addr20: u64, hkey32: u64, nonce: u64, bal32: u64, ch32: u64) -> u64 { return st_load_acct(addr20, hkey32, nonce, bal32, ch32); }
@trusted("store/state.tl's st_load_slot of account record a and the 32 bytes at slot32, hslot32 and val32 (@legacy, not checked yet): the record, 0 when the slab is full") fn sfx_load_slot(a: u64, slot32: u64, hslot32: u64, val32: u64) -> u64 { return st_load_slot(a, slot32, hslot32, val32); }
@trusted("store/state.tl's st_load_code for the 32 bytes at ch32 and len (@legacy, not checked yet), the len bytes at code copied to its entry: 0 when full") @span(ch32, 32, code, len) fn sfx_load_code(ch32: u64, len: u64, code: u64) -> u64 {
    let d = st_load_code(ch32, len);
    if d != 0 {
        rlp_copy(d, code, len);
    }
    return d;
}
@trusted("store/state.tl's st_load_done (@legacy, not checked yet)") fn sfx_load_done(number: u64) -> u64 { return st_load_done(number); }
@trusted("the store backend's st_back (drivers/state_kv_stub.tl, node/state_disk.tl or node/state_disk2.tl; @legacy in the disk builds, not checked yet)") fn sfx_back(op: u64, x: u64, y: u64, z: u64) -> u64 { return st_back(op, x, y, z); }
@trusted("store/state.tl's st_ahead over the base mapping of cap bytes (@legacy, not checked yet)") fn sfx_ahead(base: u64, cap: u64, off: u64, pc: u64) -> u64 { return st_ahead(base, cap, off, pc); }
@trusted("store/state.tl's st_pop_tabs (@legacy, not checked yet)") fn sfx_pop_tabs() -> u64 { return st_pop_tabs(); }
@trusted("the build's sb_store_load of the NUL-terminated path (node/store_load_stub.tl, node/store_load.tl, node/state_disk.tl or node/state_disk2.tl; @legacy in most, not checked yet)") fn sfx_store_load(path: u64) -> u64 { return sb_store_load(path); }
@trusted("store/state.tl's dirty lists: st_da and st_ds hold st_dan and st_dsn record pointers (st_dirty_a, st_dirty_s: account and slot records), whose ST_A_DIRTY and ST_S_DIRTY marks are cleared; then both lists are empty") fn state_dirty_drop() -> u64 {
    let i = 0;
    while i < st_dan fuel 1099511627776 {
        store64(load64(st_da + 8 * i) + ST_A_DIRTY, 0);
        i = i + 1;
    }
    st_dan = 0;
    i = 0;
    while i < st_dsn fuel 1099511627776 {
        store64(load64(st_ds + 8 * i) + ST_S_DIRTY, 0);
        i = i + 1;
    }
    st_dsn = 0;
    return 0;
}

@once fn sf_init() -> u64 {
    if sf_ready == 1 {
        return 0;
    }
    sfx_init();
    sf_pool = nd_mmap(SF_POOL);
    sf_set_key = nd_mmap(SF_SETB);
    sf_set_ep = nd_mmap(SF_SETB);
    // only the committer's bk_state_commit and ovl_seal touch the capture
    // set: the TL_PAR workers' forks leave it out, so its pages stay
    // writable (no copy-on-write fault per random cell)
    mm_fork_add(sf_set_key, SF_SETB);
    mm_fork_add(sf_set_ep, SF_SETB);
    sf_gen = 1;
    sf_ready = 1;
    return 0;
}

// ---- genesis (and the prestate hooks the import drivers call) ----

fn prestate_reset() -> u64 {
    sf_init();
    if st_in_block == 1 && sf_open == 0 {
        // a block the driver neither committed nor aborted (an unavailable
        // seam after bk_state_begin_block): drop it so the next can open
        sfx_abort();
    }
    if sf_gen == 1 && sf_gen_n > 0 {
        let t0 = sf_ms();
        sfx_load_done(0);
        sf_gen = 0;
        sf_al_seal();
        sf_bl_seal = wsub(sf_ms(), t0);
    }
    return 0;
}

@span(addr20, 20, bal32, 32, code, code_len) fn prestate_account(addr20: u64, bal32: u64, nonce: Nonce, code: u64, code_len: u64) -> u64 {
    sf_init();
    if sf_gen == 0 {
        return 0;
    }
    let hk = bufaddr(sf_tmp);
    let ch = hk + 32;
    st_keccak256(addr20, 20, hk);
    st_keccak256(code, code_len, ch);
    if code_len > 0 && sfx_load_code(ch, code_len, code) == 0 {
        exit(90);
    }
    if sfx_load_acct(addr20, hk, nonce, bal32, ch) == 0 {
        exit(90);
    }
    sf_gen_n = wadd(sf_gen_n, 1);
    return 0;
}

@span(addr20, 20, key32, 32, val32, 32) fn prestate_slot(addr20: u64, key32: u64, val32: u64) -> u64 {
    sf_init();
    if sf_gen == 0 {
        return 0;
    }
    let t = bufaddr(sf_tmp);
    let a = sfx_aget(addr20);
    if a == 0 {
        st_keccak256(addr20, 20, t);
        let n = sfx_load_acct(addr20, t, 0, t + 64, st_kempty);
        if n == 0 {
            exit(90);
        }
        st_zero32(sfa(n) + ST_A_BAL);
        sf_gen_n = wadd(sf_gen_n, 1);
        a = n;
    }
    st_keccak256(key32, 32, t + 32);
    if sfx_load_slot(a, key32, t + 32, val32) == 0 {
        exit(90);
    }
    return 0;
}

@total fn witness_node(p: u64, n: u64) -> u64 {
    return 0;
}

// ---- stacked blocks ----
// The voter applies a candidate's unfinalized ancestors and then the
// candidate itself, each with bk_state_begin_block ... state_root, with no
// commit in between, and then bk_state_abort (all of them) or bk_state_commit
// (all of them). The first bk_state_begin_block since the last commit or abort
// opens the journal (tl-store's, st_begin_one); a later one stacks on it:
// it checks the parent root against the root of everything applied so far
// and keeps the journal, so state_root covers the committed state plus
// every pending block, state_revert works per tx inside the top block and
// bk_state_abort / bk_state_commit take every pending block.

var sf_stacked: u64;          // blocks stacked on an open one (stats)

fn bk_state_begin_block(number: u64, parent_root32_in: u64) -> u64 {
    sf_init();
    sf_exec_full();
    // block 1 over a state-bloat dump: block 0's header root names the
    // bloated state (sf_parent_root, "state-bloat dump" below)
    let parent_root32 = sf_parent_root(number, parent_root32_in);
    if st_in_block == 0 {
        sf_blk_first = number;
        return sfx_begin(number, parent_root32);
    }
    if parent_root32 != 0 {
        let t = bufaddr(sf_tmp) + 128;
        sfx_root(t);
        if sfx_eq(t, parent_root32, 32) == 0 {
            return IF_INVALID;
        }
    }
    st_number = number;
    sf_stacked = wadd(sf_stacked, 1);
    return IF_OK;
}

// ---- existence ----

fn bk_state_exists(addr20: u64) -> u64 {
    let a = sfx_aget(addr20);
    if a == 0 {
        return 0;
    }
    let e = sfa(a);
    return load64(e + ST_A_EXISTS);
}

fn bk_state_has_storage(addr20: u64) -> u64 {
    let a0 = sfx_aget(addr20);
    if a0 == 0 {
        return 0;
    }
    let a = sfa(a0);
    if load64(a + ST_A_EXISTS) == 0 {
        return 0;
    }
    if st_fetch == 1 && load64(a + ST_A_PSEQ) == 0 {
        sfx_back(ST_BK_LOADALL, a, 0, 0);
    }
    let s = load64(a + ST_A_SLOTS);
    let n = 0;
    while s != 0 && n < 1099511627776 fuel 1099511627776 {
        let r = sfs(s);
        if st_is_zero32(r + ST_S_VAL) == 0 {
            return 1;
        }
        s = load64(r + ST_S_NEXT);
        n = n + 1;
    }
    return 0;
}

// ---- overlays ----

fn sf_find(d32: u64) -> u64 {
    let i = 0;
    while i < SF_OV_MAX fuel SF_OV_MAX {
        if sf_ov_live[i] == 1 && sfx_eq(bufaddr(sf_ov_dig) + 32 * i, d32, 32) == 1 {
            return i;
        }
        i = i + 1;
    }
    return SF_NONE;
}

// Writes one side (0 before, 1 after) of record r back to its table record.
@span(r, SF_REC) @pre(side <= 1) fn sf_put(r: u64, side: u64) -> u64 {
    let v = r + 16 + SF_SIDE * side;
    if load64(r) == 1 {
        let e = sfa(load64(r + 8));
        store64(e + ST_A_NONCE, load64(v));
        store64(e + ST_A_EXISTS, load64(v + 8));
        st_cp32(e + ST_A_BAL, v + 16);
        st_cp32(e + ST_A_CH, v + 48);
        st_cp32(e + ST_A_CC, v + 80);
        sfx_dirty_a(e);
    } else {
        let s = sfs(load64(r + 8));
        st_cp32(s + ST_S_VAL, v + 16);
        sfx_dirty_s(s);
    }
    sf_applied = wadd(sf_applied, 1);
    return 0;
}

@pre(i < SF_OV_MAX) fn sf_unapply(i: u64) -> u64 {
    let k = sf_ov_rn[i];
    let rs = sf_ov_rs[i];
    let j = 0;
    while k > 0 && j < SF_PREC fuel SF_PREC {
        k = k - 1;
        sf_put(sf_rec(wadd(rs, k)), 0);
        j = j + 1;
    }
    return 0;
}

@pre(i < SF_OV_MAX) fn sf_apply(i: u64) -> u64 {
    let n = sf_ov_rn[i];
    let rs = sf_ov_rs[i];
    let k = 0;
    while k < n && k < SF_PREC fuel SF_PREC {
        sf_put(sf_rec(wadd(rs, k)), 1);
        k = k + 1;
    }
    return 0;
}

// Positions the state at overlay x (SF_NONE: the committed head).
fn sf_position(x: u64) -> u64 {
    let n = 0;
    let c = x;
    while c < SF_OV_MAX && n < SF_OV_MAX fuel SF_OV_MAX {
        n = n + 1;
        c = sf_ov_par[c];
    }
    c = x;
    let k = n;
    while c < SF_OV_MAX && k > 0 fuel SF_OV_MAX {
        k = k - 1;
        sf_tp[k] = c;
        c = sf_ov_par[c];
    }
    let p = 0;
    while p < n && p < sf_depth && sf_path[p] == sf_tp[p] fuel SF_OV_MAX {
        p = p + 1;
    }
    sf_tat();
    let g = 0;
    while sf_depth > p && g < SF_OV_MAX fuel SF_OV_MAX {
        sf_depth = sf_depth - 1; sf_unapply(sf_path[sf_depth]); sf_tat();
        g = g + 1;
    }
    g = 0;
    while sf_depth < n && g < SF_OV_MAX fuel SF_OV_MAX {
        let d = sf_depth;
        if d >= SF_OV_MAX {
            exit(95);
        }
        sf_apply(sf_tp[d]); sf_path[d] = sf_tp[d];
        sf_depth = d + 1; sf_tat();
        g = g + 1;
    }
    return 0;
}

// Each position sf_position passes through (the committed head, or the
// overlay at the end of sf_path[0..sf_depth)): when it is sf_tpos and the
// tries are unchanged since, sf_tclean drops the marks there, so only the
// records written after it stay dirty (the tries at an ancestor of the
// target leave the next root just the overlays above it to insert).
fn sf_tat() -> u64 {
    let at = 1;
    if sf_depth > 0 { at = sf_path[sf_depth - 1] + 2; }
    if sf_tpos == at && sf_tgen == st_tgen && st_in_block == 0 && st_pmode == 0 { sf_tclean(); }
    return 0;
}

// The tables are at sf_tpos and the tries unchanged since: every dirty
// record holds its trie leaf's value, so the marks go and the root stays.
fn sf_tclean() -> u64 {
    state_dirty_drop();
    st_root_ok = 1;
    sf_n_tclean = wadd(sf_n_tclean, 1);
    return 0;
}

// After overlay slots were freed: a freed sf_tpos is unknown again.
@total fn sf_tfreed() -> u64 {
    if sf_tpos >= 2 && sf_ov_live[sf_tpos - 2] != 1 {
        sf_tpos = 0;
    }
    return 0;
}

@span(d32, 32) fn ovl_head(d32: u64) -> u64 {
    sf_init();
    st_cp32(bufaddr(sf_head), d32);
    return IF_OK;
}

fn ovl_open(d32: u64) -> u64 {
    sf_init();
    if sf_gen == 1 && sf_gen_n > 0 {
        sfx_load_done(0);
        sf_gen = 0;
    }
    if st_in_block == 1 {
        sfx_abort();
    }
    sf_open = 0;
    let x = SF_NONE;
    if d32 != 0 && sfx_eq(d32, bufaddr(sf_head), 32) == 0 {
        x = sf_find(d32);
        if x == SF_NONE {
            return IF_INVALID;
        }
    }
    sf_position(x);
    sf_open = 1;
    sf_open_par = x;
    return IF_OK;
}

// A new capture-set epoch for n journal entries: its cells are the first
// power of two at least twice n (at least 4096, at most SF_SET), so a
// block touches a few MB of the table rather than faulting in and missing
// on all of it.
@range(SF_SET - 1) var sf_set_m: u64;
fn sf_set_epoch(n: u64) -> u64 {
    sf_epoch = wadd(sf_epoch, 1);
    let m = 4096;
    let i = 0;
    while m < SF_SET && m / 2 < n && i < 64 fuel 64 {
        m = m * 2;
        i = i + 1;
    }
    if m > SF_SET {
        m = SF_SET;
    }
    sf_set_m = m - 1;
    return 0;
}

// 1 when record pointer e is new to the capture set this epoch.
fn sf_set_add(e: u64) -> u64 {
    if sf_set_key == 0 || sf_set_ep == 0 {
        exit(91);
    }
    let m = sf_set_m;
    let h = (wmul(e >> 3, 0x9E3779B97F4A7C15) >> 40) & m;
    let n = 0;
    while n <= m fuel SF_SET {
        let q = 8 * h;
        if load64(sf_set_ep + q) != sf_epoch {
            store64(sf_set_ep + q, sf_epoch);
            store64(sf_set_key + q, e);
            return 1;
        }
        if load64(sf_set_key + q) == e {
            return 0;
        }
        h = (h + 1) & m;
        n = n + 1;
    }
    exit(91);
    return 0;
}

// Record r (SF_REC bytes: an overlay's or the history ring's) from journal
// record j: its kind, table record, the value before (the journal entry:
// the record's first this epoch) and after (the table's now). 1 when they
// differ, so the caller keeps it.
@span(r, SF_REC) fn sf_cap(r: u64, j: u64) -> u64 {
    let jr = sfj(j);
    let kind = load64(jr);
    let e0 = load64(jr + 8);
    store64(r, kind);
    store64(r + 8, e0);
    if kind == 1 {
        let e = sfa(e0);
        store64(r + 16, load64(jr + 16));
        store64(r + 24, load64(jr + 24) & 1);
        st_cp32(r + 32, jr + 32);
        st_cp32(r + 64, jr + 64);
        st_cp32(r + 96, jr + 96);
        store64(r + 128, load64(e + ST_A_NONCE));
        store64(r + 136, load64(e + ST_A_EXISTS));
        st_cp32(r + 144, e + ST_A_BAL);
        st_cp32(r + 176, e + ST_A_CH);
        st_cp32(r + 208, e + ST_A_CC);
        if sfx_eq(r + 16, r + 128, SF_SIDE) == 1 {
            return 0;
        }
        return 1;
    }
    let s = sfs(e0);
    st_cp32(r + 32, jr + 32);
    st_cp32(r + 144, s + ST_S_VAL);
    if sfx_eq(r + 32, r + 144, 32) == 1 {
        return 0;
    }
    return 1;
}

// The digest of overlay x, or the committed head's when x is no slot.
@span(return, 32) fn sf_dig(x: u64) -> u64 {
    if x < SF_OV_MAX {
        return bufaddr(sf_ov_dig) + 32 * x;
    }
    return bufaddr(sf_head);
}

@span(d32, 32) fn ovl_seal(d32: u64) -> u64 {
    sf_init();
    if sf_open == 0 || st_in_block == 0 || sf_find(d32) != SF_NONE {
        return IF_INVALID;
    }
    let slot = 0;
    while slot < SF_OV_MAX && sf_ov_live[slot] == 1 fuel SF_OV_MAX {
        slot = slot + 1;
    }
    if slot >= SF_OV_MAX || sf_depth >= SF_OV_MAX {
        return IF_INVALID;
    }
    // the tries hold the block's post-state when its root was the last
    // thing computed (see sf_tpos)
    let tok = 0;
    if st_root_ok == 1 && st_dan == 0 && st_dsn == 0 && st_pmode == 0 {
        tok = 1;
    }
    sf_set_epoch(st_jn);
    let rs = sf_pn;
    let j = 0;
    while j < st_jn fuel 1099511627776 {
        // sf_rec halts (92) past the pool
        if sf_set_add(load64(sfj(j) + 8)) == 1 && sf_cap(sf_rec(sf_pn), j) == 1 {
            sf_pn = wadd(sf_pn, 1);
        }
        j = j + 1;
    }
    if sf_canary == 1 && sf_pn > rs {
        sf_pn = sf_pn - 1;
    }
    sfx_commit();
    sf_ov_live[slot] = 1;
    sf_ov_num[slot] = st_number;
    sf_ov_first[slot] = sf_blk_first;
    sf_ov_par[slot] = sf_open_par;
    sf_ov_rs[slot] = rs;
    sf_ov_rn[slot] = wsub(sf_pn, rs);
    st_cp32(bufaddr(sf_ov_dig) + 32 * slot, d32);
    let d = sf_depth;
    if d >= SF_OV_MAX {
        exit(95);
    }
    sf_path[d] = slot;
    sf_depth = d + 1;
    sf_open = 0;
    // without a root the tries stay where they were (sf_tpos, still live)
    if tok == 1 { sf_tpos = slot + 2; sf_tgen = st_tgen; }
    if sf_ml != 0 {
        let pd = sf_dig(sf_open_par);
        if sf_mlbuf == 0 {
            sf_mlbad = 1;
            return IF_OK;
        }
        let wn = ovl_dump(d32, sf_mlbuf, SF_MLBUF);
        if wn == SF_WS_NONE {
            sf_mlbad = 1;
        } else {
            sf_ml_op(1, d32, pd, st_number, sf_mlbuf, wn);
        }
    }
    return IF_OK;
}

// 1 when overlay i is x or descends from it.
fn sf_under(i: u64, x: u64) -> u64 {
    let c = i;
    let n = 0;
    while c < SF_OV_MAX && n < SF_OV_MAX fuel SF_OV_MAX {
        if c == x {
            return 1;
        }
        c = sf_ov_par[c];
        n = n + 1;
    }
    return 0;
}

@total fn sf_gc() -> u64 {
    let i = 0;
    while i < SF_OV_MAX fuel SF_OV_MAX {
        if sf_ov_live[i] == 1 {
            return 0;
        }
        i = i + 1;
    }
    sf_pn = 0;
    return 0;
}

fn ovl_drop(d32: u64) -> u64 {
    sf_init();
    if d32 == 0 {
        if st_in_block == 1 {
            sfx_abort();
        }
        sf_open = 0;
        return IF_OK;
    }
    let x = sf_find(d32);
    if x >= SF_OV_MAX || st_in_block == 1 {
        return IF_INVALID;
    }
    let p = 0;
    while p < sf_depth && sf_path[p] != x fuel SF_OV_MAX {
        p = p + 1;
    }
    let n = 0;
    while sf_depth > p && n < SF_OV_MAX fuel SF_OV_MAX {
        sf_depth = sf_depth - 1;
        if sf_canary != 2 {
            sf_unapply(sf_path[sf_depth]);
        }
        n = n + 1;
    }
    let i = 0;
    while i < SF_OV_MAX fuel SF_OV_MAX {
        if sf_ov_live[i] == 1 && sf_under(i, x) == 1 {
            sf_ov_live[i] = 2;
        }
        i = i + 1;
    }
    i = 0;
    while i < SF_OV_MAX fuel SF_OV_MAX {
        if sf_ov_live[i] == 2 {
            sf_ov_live[i] = 0;
        }
        i = i + 1;
    }
    sf_gc();
    sf_tfreed();
    if sf_ml != 0 {
        // overlay x's digest (d32's bytes) stays in its freed slot
        let d = sf_dig(x);
        sf_ml_op(3, d, d, 0, 0, 0);
    }
    return IF_OK;
}

fn ovl_commit(d32: u64) -> u64 {
    sf_init();
    let x = sf_find(d32);
    if x >= SF_OV_MAX || st_in_block == 1 {
        return IF_INVALID;
    }
    sf_position(x);
    if st_fetch == 1 {
        // the disk store (node/state_disk.tl): the path is final
        sfx_back(ST_BK_FINAL, sf_ov_num[x], 0, 0);
    }
    // the mempool process's stream: each overlay on the committed path,
    // oldest first, as a commit's write set (op 5)
    if sf_m2on() == 1 {
        let g = 0;
        while g < sf_depth fuel SF_OV_MAX {
            if sf_mlbuf != 0 {
                sf_m2_ovl(sf_path[g], sf_mlbuf, SF_MLBUF);
            }
            g = g + 1;
        }
    }
    let h = 0;
    while h < sf_depth fuel SF_OV_MAX {
        let o = sf_path[h];
        sfh_file(sf_ov_first[o], sf_ov_num[o], o);
        h = h + 1;
    }
    // live: 1 kept, 2 on the committed path, 3 a fork (dropped)
    let i = 0;
    while i < SF_OV_MAX fuel SF_OV_MAX {
        if sf_ov_live[i] == 1 {
            if sf_under(x, i) == 1 {
                sf_ov_live[i] = 2;
            } else if sf_under(i, x) == 0 {
                sf_ov_live[i] = 3;
            }
        }
        i = i + 1;
    }
    i = 0;
    while i < SF_OV_MAX fuel SF_OV_MAX {
        let par = sf_ov_par[i];
        if sf_ov_live[i] == 1 && par < SF_OV_MAX {
            if sf_ov_live[par] == 2 {
                sf_ov_par[i] = SF_NONE;
            }
        }
        i = i + 1;
    }
    i = 0;
    while i < SF_OV_MAX fuel SF_OV_MAX {
        if sf_ov_live[i] > 1 {
            sf_ov_live[i] = 0;
        }
        i = i + 1;
    }
    sf_depth = 0;
    // overlay x's digest (d32's bytes) stays in its freed slot
    let d = sf_dig(x);
    st_cp32(bufaddr(sf_head), d);
    // the tries at the committed overlay are at the head now; at the old
    // head, or at a freed overlay, they are not
    if sf_tpos == x + 2 {
        sf_tpos = 1;
    } else if sf_tpos == 1 {
        sf_tpos = 0;
    }
    sf_tfreed();
    sf_gc();
    sf_compact();
    if sf_ml != 0 {
        sf_ml_op(2, d, d, 0, 0, 0);
    }
    if st_fetch == 1 { sfx_back(ST_BK_IDLE, 0, 0, 0); }
    return IF_OK;
}

// ovl_commit ends with ST_BK_IDLE on a disk store (st_fetch 1), as
// store/state.tl's st_commit_one does: the commit is over, and
// STATE_FILES=disk2 may empty the tables there (node/state_disk2_ev.tl).

// Moves the live overlays' records to the front of the pool, in pool order
// (each moves down, so a forward word copy is safe), and frees the rest.
fn sf_compact() -> u64 {
    sf_cgen = wadd(sf_cgen, 1);
    let to = 0;
    let r = 0;
    while r < SF_OV_MAX fuel SF_OV_MAX {
        r = r + 1;
        let m = SF_NONE;
        let i = 0;
        while i < SF_OV_MAX fuel SF_OV_MAX {
            if sf_ov_live[i] == 1 && sf_cm[i] != sf_cgen && (m >= SF_OV_MAX || sf_ov_rs[i] < sf_ov_rs[m]) {
                m = i;
            }
            i = i + 1;
        }
        if m >= SF_OV_MAX {
            break;
        }
        sf_cm[m] = sf_cgen;
        let rn = sf_ov_rn[m];
        let from = sf_ov_rs[m];
        if from != to {
            let k = 0;
            while k < rn && k < SF_PREC fuel SF_PREC {
                mem_copy(sf_rec(wadd(to, k)), sf_rec(wadd(from, k)), SF_REC);
                k = k + 1;
            }
            sf_ov_rs[m] = to;
        }
        to = wadd(to, rn);
    }
    sf_pn = to;
    return 0;
}

@total fn ovl_on() -> u64 { return 1; }

fn ovl_has(d32: u64) -> u64 {
    sf_init();
    if sf_find(d32) == SF_NONE {
        return 0;
    }
    return 1;
}

// Renames sealed overlay old32 to new32, its digest only, never its records
// (node/pipe_st_sf.tl pp_st_rename): 1 when renamed, 0 when old32 is no
// overlay or new32 is one already.
@span(new32, 32) fn ovl_rename(old32: u64, new32: u64) -> u64 {
    let x = sf_find(old32);
    if x >= SF_OV_MAX || sf_find(new32) != SF_NONE {
        return 0;
    }
    st_cp32(bufaddr(sf_ov_dig) + 32 * x, new32);
    return 1;
}

@total fn ovl_max() -> u64 { return SF_OV_MAX; }

@total fn ovl_nth(i: u64) -> u64 {
    if i >= SF_OV_MAX || sf_ov_live[i] != 1 {
        return 0;
    }
    return wadd(bufaddr(sf_ov_dig), 32 * i);
}

fn ovl_home() -> u64 {
    sf_init();
    if sf_gen == 1 && sf_gen_n > 0 {
        sfx_load_done(0);
        sf_gen = 0;
    }
    if st_in_block == 1 {
        sfx_abort();
    }
    sf_open = 0;
    sf_position(SF_NONE);
    return IF_OK;
}

// ---- history ----

const SFH_POOL = 1073741824;   // record ring bytes (mmap, touched as used)
const SFH_N = 8192;            // blocks indexed by number % SFH_N (> node/rpc_proof.tl's window)
const SFH_CAP = 4473924;       // records the ring holds: SFH_POOL / SF_REC

@range(140737488355328) var sfh_pool: u64;
var sfh_zrec: [u8; 240];       // sfh_rec's record if the ring is unmapped (nd_mmap halts first)
var sfh_cap: u64;              // records the ring holds
var sfh_w: u64;                // records filed so far
var sfh_num: [u64; SFH_N];      // number + 1 of the block filed in the cell, 0 none
var sfh_from: [u64; SFH_N];     // the number below the first block its records cover
var sfh_rs: [u64; SFH_N];       // its first record (in sfh_w's count)
var sfh_rn: [u64; SFH_N];
var sfh_top: u64;              // number + 1 of the last block filed
@range(SFH_N - 1) var sfh_chain: [u64; SFH_N];    // sfh_goto's cells, newest first
@capacity(SFH_N, full) var sfh_cn: u64;
var sfh_pos: u64;              // 1 while positioned at an older block
var sfh_blocks: u64;           // blocks filed (stats)
var sfh_pc: u64;               // store/state.tl st_ahead's chunk of the ring (TL_NOCOW)

// Record i of the ring (mapped on first use: sfh_init).
@total @span(return, SF_REC) fn sfh_rec(i: u64) -> u64 {
    sfh_init();
    if sfh_pool == 0 {
        return bufaddr(sfh_zrec);
    }
    return sfh_pool + SF_REC * (i % SFH_CAP);
}

@total @once fn sfh_init() -> u64 {
    if sfh_pool == 0 {
        sfh_pool = nd_mmap(SFH_POOL);
        sfh_cap = SFH_CAP;
    }
    return 0;
}

// A new block number n: forget filed blocks at or above it (a block filed
// again after a reorg, or a gap) so a chain never crosses them.
fn sfh_open(first: u64, n: u64) -> u64 {
    sfh_init();
    if sfh_top > first {
        // a chain never crosses a forgotten block: more than the ring's
        // cells to forget halts, as the loop's fuel did
        let cnt = sfh_top - first;
        if cnt > SFH_N {
            exit(94);
        }
        let k = 0;
        while k < cnt fuel SFH_N {
            let m = wadd(first, k);
            if sfh_num[m % SFH_N] == wadd(m, 1) {
                sfh_num[m % SFH_N] = 0;
            }
            k = k + 1;
        }
    }
    let c = n % SFH_N;
    sfh_num[c] = 0;
    sfh_rs[c] = sfh_w;
    sfh_rn[c] = 0;
    sfh_from[c] = SF_NONE;
    if first > 0 {
        sfh_from[c] = first - 1;
    }
    return c;
}

fn sfh_close(n: u64) -> u64 {
    sfh_num[n % SFH_N] = wadd(n, 1);
    sfh_top = wadd(n, 1);
    sfh_blocks = wadd(sfh_blocks, 1);
    return 0;
}


// Files blocks first..n from overlay o's records (before, after).
@pre(o < SF_OV_MAX) fn sfh_file(first: u64, n: u64, o: u64) -> u64 {
    sfh_open(first, n);
    let k = sf_ov_rn[o];
    let rs = sf_ov_rs[o];
    let i = 0;
    while i < k && i < SF_PREC fuel SF_PREC {
        sfh_pc = sfx_ahead(sfh_pool, SFH_POOL, SF_REC * (sfh_w % SFH_CAP) + SF_REC - 8, sfh_pc);
        mem_copy(sfh_rec(sfh_w), sf_rec(wadd(rs, i)), SF_REC);
        sfh_w = wadd(sfh_w, 1);
        i = i + 1;
    }
    sfh_rn[n % SFH_N] = k;
    return sfh_close(n);
}

// Files the open journal (every block since the last commit) as ovl_seal
// reads it: per table record its first journal entry (before) and its
// current value (after), unchanged ones left out.
fn sfh_file_journal() -> u64 {
    let n = st_number;
    let c = n % SFH_N;
    sfh_open(sf_blk_first, n);
    sf_set_epoch(st_jn);
    let j = 0;
    while j < st_jn fuel 1099511627776 {
        if sf_set_add(load64(sfj(j) + 8)) == 1 {
            sfh_pc = sfx_ahead(sfh_pool, SFH_POOL, SF_REC * (sfh_w % SFH_CAP) + SF_REC - 8, sfh_pc);
            if sf_cap(sfh_rec(sfh_w), j) == 1 {
                sfh_w = wadd(sfh_w, 1);
                sfh_rn[c] = wadd(sfh_rn[c], 1);
            }
        }
        j = j + 1;
    }
    return sfh_close(n);
}

// STATE_FILES=disk (node/state_disk.tl): the last block committed into the
// node's store, whose state the tables then stand on (0: a fresh store, or
// memory mode). A restart anchors at it (val_glue.tl's vg_store_replay).
fn sf_store_block() -> u64 {
    if st_fetch == 0 {
        return 0;
    }
    return sfx_back(ST_BK_BLOCK, 0, 0, 0);
}

fn bk_state_commit() -> u64 {
    sf_init();
    if st_in_block == 1 && sf_gen == 0 && if_nohist == 0 {
        sfh_file_journal();      // only node/rpc_proof_full.tl reads it
    }
    if st_in_block == 1 && ((sf_ml != 0 && sf_mlc == 1) || sf_m2 != 0) {
        sf_ml_commit();
    }
    sf_tpos = 0;
    if st_fetch == 1 && st_in_block == 1 {
        // the disk store (node/state_disk.tl): the block is final
        sfx_back(ST_BK_FINAL, st_number, 0, 0);
    }
    return sfx_commit();
}

// Positions the committed state at block b (its tables and, after
// state_root, its tries): 0 done, 1 unavailable (a block open, an overlay
// positioned, b not below the last filed block, or a block between them
// overwritten or never filed). sfh_home() goes back.
@must fn sfh_goto(b: u64) -> u64 {
    sf_init();
    if sfh_top == 0 || sfh_pos == 1 || st_in_block == 1 || sf_depth != 0 || b >= sfh_top - 1 {
        return 1;
    }
    let cur = sfh_top - 1;
    sfh_cn = 0;
    let cn = 0;
    while cn < SFH_N fuel SFH_N {
        if cur == SF_NONE || cur <= b {
            break;
        }
        let c = cur % SFH_N;
        let num = sfh_num[c];
        let rs = sfh_rs[c];
        if num == 0 || num - 1 != cur || sfh_rn[c] > sfh_cap || rs > sfh_w || sfh_w - rs > sfh_cap {
            return 1;
        }
        sfh_chain[cn] = c;
        cn = cn + 1;
        cur = sfh_from[c];
    }
    if cur != b {
        return 1;
    }
    sfh_cn = cn;
    let i = 0;
    while i < cn fuel SFH_N {
        sfh_apply(sfh_chain[i], 0);
        i = i + 1;
    }
    sfh_pos = 1;
    return 0;
}

// Puts cell c's records back: side 0 their before values, newest first
// (sfh_goto); side 1 their after values, oldest first (sfh_home).
@pre(c < SFH_N) fn sfh_apply(c: u64, side: u64) -> u64 {
    let n = sfh_rn[c];
    let rs = sfh_rs[c];
    let j = 0;
    if side == 1 {
        while j < n && j < SFH_CAP fuel SFH_CAP {
            sf_put(sfh_rec(wadd(rs, j)), 1);
            j = j + 1;
        }
        return 0;
    }
    let k = n;
    while k > 0 && j < SFH_CAP fuel SFH_CAP {
        k = k - 1;
        sf_put(sfh_rec(wadd(rs, k)), 0);
        j = j + 1;
    }
    return 0;
}

fn sfh_home() -> u64 {
    if sfh_pos == 0 {
        return 0;
    }
    let i = sfh_cn;
    let j = 0;
    while i > 0 && j < SFH_N fuel SFH_N {
        i = i - 1;
        sfh_apply(sfh_chain[i], 1);
        j = j + 1;
    }
    sfh_pos = 0;
    return 0;
}

// The oldest block sfh_goto can reach now (the last filed one when none
// below it), or SF_NONE before any block was filed.
@total fn sfh_oldest() -> u64 {
    if sfh_top == 0 {
        return SF_NONE;
    }
    let cur = sfh_top - 1;
    let n = 0;
    while n < SFH_N fuel SFH_N {
        if cur == SF_NONE {
            return 0;
        }
        let c = cur % SFH_N;
        let num = sfh_num[c];
        let rs = sfh_rs[c];
        if num == 0 || num - 1 != cur || sfh_rn[c] > sfh_cap || rs > sfh_w || sfh_w - rs > sfh_cap {
            return cur;
        }
        n = n + 1;
        cur = sfh_from[c];
    }
    return cur;
}


// ---- write sets ----
// A sealed overlay's records as keys and after values, so another process
// with the same state at the overlay's parent (the validator that forked a
// speculative build, node/propose.tl pr_fork) seals the same overlay
// without executing the block: ovl_dump writes them, ovl_load applies them
// to the open block. Record: kind 1 account: 8 kind, 24 address, 8 nonce,
// 8 exists, 32 balance, 32 code hash, 32 commitment (144); kind 2 slot: 8
// kind, 24 address, 32 slot, 32 value (96). A changed code hash is not
// carried (the code itself would be): ovl_dump answers SF_WS_NONE for it.
const SF_WS_A = 144;
const SF_WS_S = 96;
const SF_WS_C = 48;              // kind 3 (code; node/fpx.tl's mirror only): its header
const SF_WS_NONE = 18446744073709551615;
// 1: ovl_dump carries a changed code hash without its code, for a reader
// that never runs code (drivers/node_build.tl's pipelined selector).
var sf_ws_code: u64;

// Overlay d32's write set at out (cap bytes): its length, SF_WS_NONE when it
// does not fit or carries a code change.
@span(out, cap) fn ovl_dump(d32: u64, out: u64, cap: u64) -> u64 {
    sf_init();
    let i = sf_find(d32);
    if i >= SF_OV_MAX {
        return SF_WS_NONE;
    }
    let n = sf_ov_rn[i];
    let rs = sf_ov_rs[i];
    let w = 0;
    let k = 0;
    while k < n && k < SF_PREC fuel SF_PREC {
        let r = sf_rec(wadd(rs, k));
        if load64(r) == 1 {
            if w > cap || cap - w < SF_WS_A || (sf_ws_code == 0 && sfx_eq(r + 64, r + 176, 32) == 0) {
                return SF_WS_NONE;
            }
            w = w + sf_ws_acct(mem_sl(out, cap, w, SF_WS_A), r);
        } else {
            if w > cap || cap - w < SF_WS_S {
                return SF_WS_NONE;
            }
            w = w + sf_ws_slot(mem_sl(out, cap, w, SF_WS_S), load64(r + 8), r + 144);
        }
        k = k + 1;
    }
    return w;
}

// A write set's account record at p from overlay record r's after values.
@span(p, SF_WS_A, r, SF_REC) fn sf_ws_acct(p: u64, r: u64) -> u64 {
    let e = sfa(load64(r + 8));
    store64(p, 1);
    store64(p + 8, 0);
    store64(p + 16, 0);
    store64(p + 24, 0);
    rlp_copy(p + 8, e + ST_A_ADDR, 20);
    store64(p + 32, load64(r + 128));
    store64(p + 40, load64(r + 136));
    st_cp32(p + 48, r + 144);
    st_cp32(p + 80, r + 176);
    st_cp32(p + 112, r + 208);
    return SF_WS_A;
}

// A write set's slot record at p: slot record s0's address and slot, the
// value at v32.
@span(p, SF_WS_S, v32, 32) fn sf_ws_slot(p: u64, s0: u64, v32: u64) -> u64 {
    let s = sfs(s0);
    let a = sfa(load64(s + ST_S_ACCT));
    store64(p, 2);
    store64(p + 8, 0);
    store64(p + 16, 0);
    store64(p + 24, 0);
    rlp_copy(p + 8, a + ST_A_ADDR, 20);
    st_cp32(p + 32, s + ST_S_RAW);
    st_cp32(p + 64, v32);
    return SF_WS_S;
}

// Applies a write set (ovl_dump's, n bytes at p) to the open block,
// journaled as execution would: IF_OK, IF_INVALID on a bad record or a
// full slab (the caller drops the open block).
@span(p, n) fn ovl_load(p: u64, n: u64) -> u64 {
    sf_init();
    if sf_open == 0 {
        return IF_INVALID;
    }
    return ovl_ws_apply(p, n);
}

// A write set applied to the open block, positioned at the committed head
// or an overlay (node/fpx.tl's workers replay the follower's commits so).
@span(p, n) fn ovl_ws_apply(p: u64, n: u64) -> u64 {
    sf_init();
    if st_in_block == 0 {
        return IF_INVALID;
    }
    let w = 0;
    let it = 0;
    while w < n && it < 1099511627776 fuel 1099511627776 {
        it = it + 1;
        let room = n - w;
        if room < 8 {
            return IF_INVALID;
        }
        let kind = load64(mem_sl(p, n, w, 8));
        if kind == 1 && room >= SF_WS_A {
            let q = mem_sl(p, n, w, SF_WS_A);
            let a0 = sfx_amk(q + 8);
            if a0 == ST_FULL {
                return IF_INVALID;
            }
            let a = sfa(a0);
            sfx_jacct(a);
            store64(a + ST_A_NONCE, load64(q + 32));
            store64(a + ST_A_EXISTS, load64(q + 40));
            st_cp32(a + ST_A_BAL, q + 48);
            st_cp32(a + ST_A_CH, q + 80);
            st_cp32(a + ST_A_CC, q + 112);
            sfx_dirty_a(a);
            w = wadd(w, SF_WS_A);
        } else if kind == 2 && room >= SF_WS_S {
            let q2 = mem_sl(p, n, w, SF_WS_S);
            let sa = sfx_amk(q2 + 8);
            if sa == ST_FULL {
                return IF_INVALID;
            }
            let s0 = sfx_smk(sa, q2 + 32);
            if s0 == ST_FULL {
                return IF_INVALID;
            }
            let s = sfs(s0);
            sfx_jslot(s);
            st_cp32(s + ST_S_VAL, q2 + 64);
            sfx_dirty_s(s);
            w = wadd(w, SF_WS_S);
        } else if kind == 3 && room >= SF_WS_C {
            let q3 = mem_sl(p, n, w, SF_WS_C);
            let len = load64(q3 + 40);
            if len > n {
                return IF_INVALID;
            }
            let n8 = (len + 7) / 8 * 8;
            if n8 > room - SF_WS_C {
                return IF_INVALID;
            }
            let h = sfx_cprobe(q3 + 8);
            if st_cent(h) == 0 && sfx_cnew(q3 + 8, len, h, mem_sl(p, n, w + SF_WS_C, len)) == ST_FULL {
                return IF_INVALID;
            }
            w = wadd(w, SF_WS_C + n8);
        } else {
            return IF_INVALID;
        }
    }
    return IF_OK;
}

// exec/par_ahead.tl's long-lived workers, after replaying the committer's
// writes over their own state: the open block kept without filing its
// history, and the dirty marks dropped, so they never fill (a worker never
// asks for a root, so its tries may lag its tables). 0 (the other state
// files' stubs: 1, no workers).
// v 1 while a TL_PARX worker replays the committer's log (exec/par_ahead.tl
// pax_follow): store/state.tl st_nojr, no journal and no dirty marks.
@total fn state_nojr(v: u64) -> u64 { st_nojr = v; return 0; }

fn state_par_settle() -> u64 {
    sf_init();
    if st_in_block == 1 {
        sfx_commit();
    }
    return state_dirty_drop();
}

// A node/fpx.tl pool worker, once after its fork (state.tl st_pop_tabs).
fn state_pool_prefault() -> u64 {
    sf_init();
    return sfx_pop_tabs();
}

// The pipelined builder's executor under deferred sealing (node/import.tl
// imp_b_defer) never asks for a root: after each block its dirty marks go
// (state_dirty_drop, above), so they never fill (its tries lag its tables,
// as a TL_PARX worker's).

// ---- mirror (node/vpx.tl) ----
// While sf_ml is set (the validator's verifier, with persistent TL_PAR
// workers), ovl_seal, ovl_commit and ovl_drop append what they did to a
// shared ring the workers replay over their own copies of the state, so
// each stays on the verifier's overlays and committed head without forking
// again. Entry: its length u64, op u64 (1 seal, 2 commit, 3 drop), digest
// 32, parent digest 32, number u64, then a seal's write set (ovl_dump's).
// Byte p (a monotonic position) is at sf_ml + p % sf_mlcap; the shared
// word at sf_mlw holds the length logged, worker w's at sf_mla + 8 w the
// length it replayed. sf_mlbad = 1 once an operation could not be logged
// (a code change, or no room left): the workers no longer follow.
const SF_MLE = 88;
const SF_MLBUF = 268435456;   // the write set's scratch (mmap, touched as used)
var sf_ml: u64;
var sf_mlcap: u64;
var sf_mlw: u64;
var sf_mla: u64;
var sf_mln: u64;
var sf_mlbad: u64;
var sf_mlbuf: u64;
var sf_mlh: [u8; 88];         // an entry's header (SF_MLE bytes)

// The scratch logging needs (once, before ovl_mirror starts it).
fn ovl_mirror_init() -> u64 {
    sf_init();
    if sf_mlbuf == 0 {
        sf_mlbuf = nd_mmap(SF_MLBUF);
    }
    return 0;
}

// Starts (base != 0, after ovl_mirror_init) or stops logging: ring base of
// cap bytes, the shared length word w, the workers' words a, nw workers.
@total fn ovl_mirror(base: u64, cap: u64, w: u64, a: u64, nw: u64) -> u64 {
    if base != 0 && sf_mlbuf == 0 {
        return 0;
    }
    sf_ml = base;
    sf_mlcap = cap;
    sf_mlw = w;
    sf_mla = a;
    sf_mln = nw;
    sf_mlbad = 0;
    if base == 0 {
        sf_mlc = 0;
    }
    return 0;
}

@total fn ovl_mirror_bad() -> u64 { return sf_mlbad; }

// node/fpx.tl (the follower's persistent TL_PAR workers): on 1, every
// bk_state_commit of this process (never a child forked later) also logs the
// block's write set as op 5, number and records as ovl_dump's; a code or
// destroy in it cannot be carried (sf_mlbad).
var sf_mlc: u64;
var sf_mlpid: u64;
@span(d32, 32, par32, 32) fn ovl_mirror_op(op: u64, d32: u64, par32: u64, num: u64, src: u64, wn: u64) -> u64 {
    return sf_ml_op(op, d32, par32, num, src, wn);
}
fn ovl_mirror_commits(on: u64) -> u64 {
    sf_mlc = on;
    sf_mlpid = nd_getpid();
    return 0;
}

// A changed code hash's code as a write set record at sf_mlbuf + w (kind
// 3: 8 kind, 32 code hash, 8 length, the code padded to 8), ahead of its
// account's record, so a contract deployed in the block reaches the
// workers' code tables (ovl_ws_apply); the new w, sf_mlbad when the code is
// not in the table or does not fit. The empty code needs no record.
// out is the write set's scratch (cap bytes).
@span(ch32, 32, out, cap) fn sf_ml_code(ch32: u64, out: u64, cap: u64, w: u64) -> u64 {
    if sfx_eq(ch32, st_kempty, 32) == 1 {
        return w;
    }
    let e0 = st_cent(sfx_cprobe(ch32));
    if e0 == 0 {
        sf_mlbad = 1;
        return w;
    }
    let e = sfc(e0);
    let len = load64(e + 40);
    if len > cap || w > cap {
        sf_mlbad = 1;
        return w;
    }
    let room = cap - w;
    if room < SF_WS_C {
        sf_mlbad = 1;
        return w;
    }
    let n8 = (len + 7) / 8 * 8;
    if n8 > room - SF_WS_C {
        sf_mlbad = 1;
        return w;
    }
    let p = mem_sl(out, cap, w, SF_WS_C);
    store64(p, 3);
    st_cp32(p + 8, ch32);
    store64(p + 40, len);
    if n8 >= 8 {
        store64(mem_sl(out, cap, w + SF_WS_C + n8 - 8, 8), 0);
    }
    rlp_copy(mem_sl(out, cap, w + SF_WS_C, len), sf_cdata(e, len), len);
    return w + SF_WS_C + n8;
}

// The open block's write set from its journal (each record's first entry
// holds its value before the block), changed values only, as op 5; a
// changed code hash carries its code (sf_ml_code).
fn sf_ml_commit() -> u64 {
    let r1 = 0;
    if sf_ml != 0 && sf_mlc == 1 && sf_mlbad == 0 && nd_getpid() == sf_mlpid {
        r1 = 1;
    }
    let r2 = sf_m2on();
    // a block committed while an overlay is open is not the finalized
    // chain's: the mempool process cannot follow it
    if r2 == 1 && sf_open == 1 {
        sf_m2bad = 1;
        sf_m2why = 5;
        r2 = 0;
    }
    // (both streams start only after ovl_mirror_init mapped sf_mlbuf)
    if (r1 == 0 && r2 == 0) || sf_mlbuf == 0 {
        return 0;
    }
    // sf_mlbad marks a write set that cannot be carried, for both streams
    let bad0 = sf_mlbad;
    sf_mlbad = 0;
    sf_ml_commit1(sf_mlbuf, SF_MLBUF);
    if sf_mlbad == 1 {
        if r2 == 1 {
            sf_m2bad = 1;
            sf_m2why = 2;
        }
        if r1 == 0 {
            sf_mlbad = bad0;
        }
        return 0;
    }
    if r1 == 0 {
        sf_mlbad = bad0;
    }
    if r1 == 1 {
        sf_ml_put1(5, bufaddr(sf_head), bufaddr(sf_head), st_number, sf_mlbuf, sf_mlcw);
    }
    if r2 == 1 {
        sf_m2_op(5, bufaddr(sf_head), bufaddr(sf_head), st_number, sf_mlbuf, sf_mlcw);
    }
    return 0;
}

var sf_mlcw: u64;             // sf_ml_commit1's write set length
@span(out, cap) fn sf_ml_commit1(out: u64, cap: u64) -> u64 {
    sf_set_epoch(st_jn);
    let w = 0;
    let j = 0;
    while j < st_jn fuel 1099511627776 {
        let jr = sfj(j);
        let e0 = load64(jr + 8);
        if sf_set_add(e0) == 1 {
            if load64(jr) == 1 {
                let e = sfa(e0);
                if ((load64(jr + 24) >> 1) & 1) != (load64(e + ST_A_WIPED) & 1) {
                    sf_mlbad = 1;
                    return 0;
                }
                let chg = 0;
                if sfx_eq(jr + 64, e + ST_A_CH, 32) == 0 {
                    chg = 1;
                    w = sf_ml_code(e + ST_A_CH, out, cap, w);
                    if sf_mlbad == 1 {
                        return 0;
                    }
                }
                let same = 0;
                if chg == 0 && load64(jr + 16) == load64(e + ST_A_NONCE) && (load64(jr + 24) & 1) == load64(e + ST_A_EXISTS) {
                    if sfx_eq(jr + 32, e + ST_A_BAL, 32) == 1 && sfx_eq(jr + 96, e + ST_A_CC, 32) == 1 {
                        same = 1;
                    }
                }
                if same == 0 {
                    if w > cap || cap - w < SF_WS_A {
                        sf_mlbad = 1;
                        return 0;
                    }
                    let p = mem_sl(out, cap, w, SF_WS_A);
                    store64(p, 1);
                    store64(p + 8, 0);
                    store64(p + 16, 0);
                    store64(p + 24, 0);
                    rlp_copy(p + 8, e + ST_A_ADDR, 20);
                    store64(p + 32, load64(e + ST_A_NONCE));
                    store64(p + 40, load64(e + ST_A_EXISTS));
                    st_cp32(p + 48, e + ST_A_BAL);
                    st_cp32(p + 80, e + ST_A_CH);
                    st_cp32(p + 112, e + ST_A_CC);
                    w = wadd(w, SF_WS_A);
                }
            } else {
                let s = sfs(e0);
                if sfx_eq(jr + 32, s + ST_S_VAL, 32) == 0 {
                    if w > cap || cap - w < SF_WS_S {
                        sf_mlbad = 1;
                        return 0;
                    }
                    w = wadd(w, sf_ws_slot(mem_sl(out, cap, w, SF_WS_S), s, s + ST_S_VAL));
                }
            }
        }
        j = j + 1;
    }
    sf_mlcw = w;
    return 0;
}

// n bytes at src into a ring of cap bytes at base, at position p.
@trusted("base maps cap bytes (the ring ovl_mirror or ovl_mirror2 was given: node/vpx.tl's, node/fpx.tl's or node/spv.tl's shared mapping, never unmapped while set) and src maps n bytes (the caller's header or write set); halts unless 0 < cap and n <= cap, so both copies stay in the ring") fn sf_ring_put(base: u64, cap: u64, p: u64, src: u64, n: u64) -> u64 {
    if cap == 0 || n > cap {
        exit(93);
    }
    let o = p % cap;
    let a = n;
    if o + a > cap {
        a = cap - o;
    }
    mem_copy(base + o, src, a);
    if a < n {
        mem_copy(base, src + a, n - a);
    }
    return 0;
}

// A ring's shared word: its length logged, or a reader's length replayed.
@trusted("w is a shared word ovl_mirror or ovl_mirror2 was given (the length word or a reader's word: 8 bytes of node/vpx.tl's, node/fpx.tl's or node/spv.tl's shared control mapping, never unmapped while set)") fn sf_shw(w: u64) -> u64 { return load64(w); }
@trusted("w is the ring's length word ovl_mirror or ovl_mirror2 was given (8 bytes of node/vpx.tl's, node/fpx.tl's or node/spv.tl's shared control mapping, never unmapped while set)") fn sf_shw_set(w: u64, v: u64) -> u64 { store64(w, v); return 0; }

// Logs an operation with wn payload bytes at src; 1 logged.
@span(d32, 32, par32, 32) fn sf_ml_op(op: u64, d32: u64, par32: u64, num: u64, src: u64, wn: u64) -> u64 {
    if sf_ml == 0 {
        return 0;
    }
    return sf_ml_put1(op, d32, par32, num, src, wn);
}

@span(d32, 32, par32, 32) fn sf_ml_put1(op: u64, d32: u64, par32: u64, num: u64, src: u64, wn: u64) -> u64 {
    if sf_mlbad == 1 {
        return 0;
    }
    let w = sf_shw(sf_mlw);
    let lo = w;
    let i = 0;
    while i < sf_mln && i < 64 fuel 64 {
        let x = sf_shw(wadd(sf_mla, 8 * i));
        if x < lo {
            lo = x;
        }
        i = i + 1;
    }
    let len = wadd(SF_MLE, wn);
    if wadd(wsub(w, lo), len) > sf_mlcap {
        sf_mlbad = 1;                // the workers are that far behind
        return 0;
    }
    let h = bufaddr(sf_mlh);
    store64(h, len);
    store64(h + 8, op);
    st_cp32(h + 16, d32);
    st_cp32(h + 48, par32);
    store64(h + 80, num);
    sf_ring_put(sf_ml, sf_mlcap, w, h, SF_MLE);
    if wn > 0 {
        sf_ring_put(sf_ml, sf_mlcap, wadd(w, SF_MLE), src, wn);
    }
    sf_shw_set(sf_mlw, wadd(w, len));
    return 1;
}

// ---- the mempool process's stream (node/val_rpc.tl spv_*, TL_SPLITVAL) ----
// The same seal, commit and drop entries as the mirror's, every
// bk_state_commit's write set as op 5 (as node/fpx.tl's), and what
// ovl_mirror2_op adds (spv's committed blocks), to one more ring with one
// reader: the mempool process, which replays them over its own copy of the
// state as a TL_PAR worker does, so its RPC and pool read the committed
// head the validator has. Logged by process sf_m2pid only (never a child
// it forks). sf_m2bad = 1 once an entry could not be logged (a code
// change, or the reader that far behind): the reader is forked again.
var sf_m2: u64;
var sf_m2cap: u64;
var sf_m2w: u64;
var sf_m2a: u64;
var sf_m2bad: u64;
var sf_m2pid: u64;
var sf_m2n: u64;              // entries logged
var sf_m2why: u64;            // which check set sf_m2bad
@total fn ovl_mirror2(base: u64, cap: u64, w: u64, a: u64) -> u64 {
    if base != 0 && sf_mlbuf == 0 {
        return 0;
    }
    sf_m2 = base;
    sf_m2cap = cap;
    sf_m2w = w;
    sf_m2a = a;
    sf_m2bad = 0;
    sf_m2pid = nd_getpid();
    return 0;
}

@total fn ovl_mirror2_bad() -> u64 { return sf_m2bad + 2 * sf_m2why; }
@total fn ovl_mirror2_n() -> u64 { return sf_m2n; }

@total fn sf_m2on() -> u64 {
    if sf_m2 == 0 || sf_m2bad == 1 {
        return 0;
    }
    if nd_getpid() != sf_m2pid {
        return 0;
    }
    return 1;
}

@span(d32, 32, par32, 32) fn ovl_mirror2_op(op: u64, d32: u64, par32: u64, num: u64, src: u64, wn: u64) -> u64 {
    if sf_m2on() == 0 {
        return 0;
    }
    return sf_m2_op(op, d32, par32, num, src, wn);
}

// Overlay o's records (their values after its block) as a commit's write
// set on the stream, with any code its accounts changed to (sf_ml_code).
@pre(o < SF_OV_MAX) @span(out, cap) fn sf_m2_ovl(o: u64, out: u64, cap: u64) -> u64 {
    let bad0 = sf_mlbad;
    sf_mlbad = 0;
    let w = 0;
    let n = sf_ov_rn[o];
    let rs = sf_ov_rs[o];
    let k = 0;
    while k < n && k < SF_PREC fuel SF_PREC {
        let r = sf_rec(wadd(rs, k));
        if load64(r) == 1 {
            if sfx_eq(r + 64, r + 176, 32) == 0 {
                w = sf_ml_code(r + 176, out, cap, w);
            }
            if sf_mlbad == 1 || w > cap || cap - w < SF_WS_A {
                sf_mlbad = 1;
                break;
            }
            w = w + sf_ws_acct(mem_sl(out, cap, w, SF_WS_A), r);
        } else {
            if w > cap || cap - w < SF_WS_S {
                sf_mlbad = 1;
                break;
            }
            w = w + sf_ws_slot(mem_sl(out, cap, w, SF_WS_S), load64(r + 8), r + 144);
        }
        k = k + 1;
    }
    let bad = sf_mlbad;
    sf_mlbad = bad0;
    if bad == 1 {
        sf_m2bad = 1;
        sf_m2why = 4;
        return 0;
    }
    let d = sf_dig(o);
    return sf_m2_op(5, d, d, sf_ov_num[o], out, w);
}


@span(d32, 32, par32, 32) fn sf_m2_op(op: u64, d32: u64, par32: u64, num: u64, src: u64, wn: u64) -> u64 {
    if sf_m2bad == 1 {
        return 0;
    }
    let w = sf_shw(sf_m2w);
    let lo = sf_shw(sf_m2a);
    let len = wadd(SF_MLE, wadd(wn, 7) & 18446744073709551608);
    if wadd(wsub(w, lo), len) > sf_m2cap {
        sf_m2bad = 1;
        sf_m2why = 3;
        return 0;
    }
    let h = bufaddr(sf_mlh);
    store64(h, len);
    store64(h + 8, op);
    st_cp32(h + 16, d32);
    st_cp32(h + 48, par32);
    store64(h + 80, num);
    sf_ring_put(sf_m2, sf_m2cap, w, h, SF_MLE);
    if wn > 0 {
        sf_ring_put(sf_m2, sf_m2cap, wadd(w, SF_MLE), src, wn);
    }
    sf_shw_set(sf_m2w, wadd(w, len));
    sf_m2n = wadd(sf_m2n, 1);
    return 1;
}

// Stats for reports.
@total fn sf_stats_records() -> u64 { return sf_pn; }
@total fn sf_stats_applied() -> u64 { return sf_applied; }
// ---- state-bloat dump (node input "F <path>": node/val_glue.tl) ----------
// Genesis semantics, as the Rust reference (tempo init-from-binary-dump,
// crates/state-bloat/src/import.rs) and zempo (src/sync/bloat/import.zig):
// the dump's slots go into the genesis state before block 1, but the
// genesis header stays. Block 0 keeps the alloc-only state root (its header,
// hash and the E line's synthesized block 0 are the genesis file's), and
// block 1 is built and verified on the bloated state (alloc + dump).
//
// So block 1's parent root (block 0's header root) differs from the root
// of the state it executes on. The alias makes that explicit: the first
// prestate_bloat_begin seals the alloc and keeps its root (sf_al_from, the
// root block 0's header carries); the seal of the genesis load
// (prestate_reset) keeps the bloated root (sf_al_to). state_begin_block
// then reads a parent root equal to sf_al_from, for block 1 only, as
// sf_al_to (sf_parent_root): every parent root check (the import's, the
// voter's stacked blocks, the proposer's and verifier's paths all go
// through state_begin_block) compares the in-memory state with the bloated
// root there and with the plain parent root everywhere else. Without a
// dump the alias is off and nothing changes. state_genesis_root gives the
// root block 0's header must carry (node/val_glue.tl vg_gen_synth).
//
// Loader entry points (also for other genesis state formats, e.g.
// node/store_load.tl), between the genesis A/S lines and the first block:
//   prestate_bloat_begin()   0, or 1 when the genesis load is sealed already;
//                            once: seals the alloc, keeps its root
//   prestate_bloat_slot(addr20, key32, hkey32, val32)
//                            the slot key32 (keccak hkey32) of genesis account
//                            addr20 merged with the alloc: a slot the alloc
//                            (or an earlier dump entry) also sets keeps the
//                            greater value (big-endian, as the reference's
//                            ETL merge, which keeps the last of entries
//                            sorted by (key, value) across its 200 MiB
//                            spill files, as in every harness dump; within
//                            one buffer, a dump under ~100 MB, reth-etl's
//                            unstable sort leaves the winner undefined,
//                            which zempo and this follow as greater). 0 ok; SB_E_ACCT when
//                            addr20 is no genesis account (the reference's
//                            "state bloat references account ... that is
//                            missing from genesis"); SB_E_FULL when the slot
//                            slab is full (size it with the node input's L
//                            line). A zero value is skipped, as the
//                            reference's import skips it
// prestate_account / prestate_slot (above) overwrite instead.
const SB_E_OPEN = 1;
const SB_E_READ = 2;
const SB_E_TRUNC = 3;
const SB_E_MAGIC = 4;
const SB_E_VERSION = 5;
const SB_E_FLAGS = 6;
const SB_E_EMPTYBLK = 7;
const SB_E_EMPTY = 8;
const SB_E_ACCT = 9;
const SB_E_FULL = 10;
const SB_E_SEALED = 11;
const SB_E_FORMAT = 12;     // not a state-bloat dump (node/val_glue.tl dispatch)
var sf_al_on: u64;            // 1: a dump was loaded, the alias is on
var sf_al_sealed: u64;        // 1: sf_al_to set
var sf_al_from: [u8; 32];     // the alloc-only root (block 0's header)
var sf_al_to: [u8; 32];       // the bloated root (block 1's parent state)
var sf_bl_n: u64;             // dump entries read (stats)

// parent_root32 as the state block number must start from (the alias).
fn sf_parent_root(number: u64, parent_root32: u64) -> u64 {
    if parent_root32 != 0 && number == 1 && sf_al_sealed == 1 && sfx_eq(parent_root32, bufaddr(sf_al_from), 32) == 1 {
        return bufaddr(sf_al_to);
    }
    return parent_root32;
}

// The state root block 0's header carries: the alloc-only root when a dump
// was loaded, else the state's.
@span(out32, 32) fn state_genesis_root(out32: u64) -> u64 {
    if sf_al_on == 1 {
        st_cp32(out32, bufaddr(sf_al_from));
        return IF_OK;
    }
    return sfx_root(out32);
}

// Keeps the bloated root once the genesis load is sealed (prestate_reset).
var sf_bl_seal: u64;          // ms the genesis load's seal took (stats)
fn sf_al_seal() -> u64 {
    if sf_al_on == 1 && sf_al_sealed == 0 {
        sfx_root(bufaddr(sf_al_to));
        sf_al_sealed = 1;
    }
    return 0;
}

// CLOCK_MONOTONIC in ms.
fn sf_ms() -> u64 {
    let ts = bufaddr(sf_tmp) + 64;
    syscall6(228, 1, ts, 0, 0, 0, 0);
    return wadd(wmul(load64(ts), 1000), load64(ts + 8) / 1000000);
}

fn prestate_bloat_begin() -> u64 {
    sf_init();
    if sf_gen == 0 {
        return 1;
    }
    if sf_al_on == 0 {
        // the alloc-only root: the tries over the alloc (small); the seal
        // of the whole load rebuilds them over alloc + dump
        sfx_load_done(0);
        sfx_root(bufaddr(sf_al_from));
        sf_al_on = 1;
    }
    return 0;
}

// 1 when big-endian a > b (32 bytes).
@span(a, 32, b, 32) fn sf_gt32(a: u64, b: u64) -> u64 {
    let i = 0;
    while i < 32 fuel 32 {
        let x = load8(a + i);
        let y = load8(b + i);
        if x != y {
            if x > y {
                return 1;
            }
            return 0;
        }
        i = i + 1;
    }
    return 0;
}

@span(key32, 32, hkey32, 32, val32, 32) fn sf_bl_slot_rec(a: u64, key32: u64, hkey32: u64, val32: u64) -> u64 {
    let cell = bufaddr(sf_tmp) + 192;
    let c = sfx_scell(a, key32, cell);
    let e0 = load64(cell);
    if e0 != 0 {
        let e = sfs(e0);
        if sf_gt32(val32, e + ST_S_VAL) == 1 {
            st_cp32(e + ST_S_VAL, val32);
        }
        return 0;
    }
    let n = sfx_snew(a, key32, c);
    if n == ST_FULL {
        return SB_E_FULL;
    }
    let f = sfs(n);
    st_cp32(f + ST_S_HSLOT, hkey32);
    st_cp32(f + ST_S_VAL, val32);
    return 0;
}

@span(key32, 32, hkey32, 32, val32, 32) fn prestate_bloat_slot(addr20: u64, key32: u64, hkey32: u64, val32: u64) -> u64 {
    if sf_gen == 0 {
        return SB_E_SEALED;
    }
    let a0 = sfx_aget(addr20);
    if a0 == 0 {
        return SB_E_ACCT;
    }
    let a = sfa(a0);
    if load64(a + ST_A_EXISTS) == 0 {
        return SB_E_ACCT;
    }
    sf_bl_n = wadd(sf_bl_n, 1);
    if st_is_zero32(val32) == 1 {
        return 0;
    }
    return sf_bl_slot_rec(a, key32, hkey32, val32);
}

// The dump reader: n bytes from fd into p, as many as there are; the bytes
// read, or SF_NONE on a read error.
@span(p, n) fn sf_bl_read(fd: u64, p: u64, n: u64) -> u64 {
    let got = 0;
    let it = 0;
    while got < n && it < 1099511627776 fuel 1099511627776 {
        it = it + 1;
        let r = syscall6(0, fd, p + got, n - got, 0, 0, 0);
        if r == wsub(0, 4) {
            continue;
        }
        if slt(r, 0) == 1 {
            return SF_NONE;
        }
        if r == 0 {
            break;
        }
        // read(2) returns at most what it was asked for
        if r > n - got {
            return SF_NONE;
        }
        got = got + r;
    }
    return got;
}

@span(p, 8) fn sf_be64(p: u64) -> u64 {
    let v = 0;
    let i = 0;
    while i < 8 fuel 8 {
        v = (v << 8) | load8(p + i);
        i = i + 1;
    }
    return v;
}

const SF_BL_CHUNK = 65536;    // pairs per read (4 MiB)
var sf_bl_magic: [u8; 8] = "TEMPOSB";

// Loads the state-bloat dump v1 at path (NUL-terminated) into the genesis
// state: blocks of a 40-byte header ("TEMPOSB\0", version u16 BE = 1,
// flags u16 = 0, account 20 bytes, pairs u64 BE > 0) and pairs x (slot 32,
// value 32 BE); at least one block. Rejects what the reference rejects
// (zempo src/sync/bloat/dump.zig): a short header or pair (SB_E_TRUNC), bad
// magic, version or flags, a block of 0 pairs, an empty file; then an
// account that is no genesis account. 0, or an SB_E_ code; on an error the
// caller stops the node (the state is partly loaded).
@trusted("open(2) of the NUL-terminated path at path, read-only: the kernel reads the string and writes nothing") fn sf_open_ro(path: u64) -> u64 { return syscall6(2, path, 0, 0, 0, 0, 0); }

fn prestate_bloat_file(path: u64) -> u64 {
    if prestate_bloat_begin() != 0 {
        return SB_E_SEALED;
    }
    let fd = sf_open_ro(path);
    if slt(fd, 0) == 1 {
        return SB_E_OPEN;
    }
    let buf = nd_mmap(64 * SF_BL_CHUNK + 64);
    let src = nd_mmap(24 * SF_BL_CHUNK);
    let lens = src + 8 * SF_BL_CHUNK;
    let dst = lens + 8 * SF_BL_CHUNK;
    let hk = nd_mmap(32 * SF_BL_CHUNK);
    let h = buf + 64 * SF_BL_CHUNK;
    let err = 0;
    let blocks = 0;
    let it = 0;
    while err == 0 && it < 1099511627776 fuel 1099511627776 {
        it = it + 1;
        let g = sf_bl_read(fd, h, 40);
        if g == SF_NONE {
            err = SB_E_READ;
            break;
        }
        if g == 0 {
            if blocks == 0 {
                err = SB_E_EMPTY;
            }
            break;
        }
        if g < 40 {
            err = SB_E_TRUNC;
            break;
        }
        if mem_eq(h, bufaddr(sf_bl_magic), 8) == 0 {
            err = SB_E_MAGIC;
            break;
        }
        if load8(h + 8) != 0 || load8(h + 9) != 1 {
            err = SB_E_VERSION;
            break;
        }
        if load8(h + 10) != 0 || load8(h + 11) != 0 {
            err = SB_E_FLAGS;
            break;
        }
        let pairs = sf_be64(h + 32);
        if pairs == 0 {
            err = SB_E_EMPTYBLK;
            break;
        }
        blocks = wadd(blocks, 1);
        let a0 = sfx_aget(h + 12);
        if a0 == 0 {
            err = SB_E_ACCT;
            break;
        }
        let a = sfa(a0);
        if load64(a + ST_A_EXISTS) == 0 {
            err = SB_E_ACCT;
            break;
        }
        let left = pairs;
        let it2 = 0;
        while left > 0 && err == 0 && it2 < 1099511627776 fuel 1099511627776 {
            it2 = it2 + 1;
            let m = left;
            if m > SF_BL_CHUNK {
                m = SF_BL_CHUNK;
            }
            let got = sf_bl_read(fd, buf, 64 * m);
            if got == SF_NONE {
                err = SB_E_READ;
                break;
            }
            if got != 64 * m {
                err = SB_E_TRUNC;
                break;
            }
            let q = 0;
            while q < m fuel SF_BL_CHUNK {
                store64(src + 8 * q, buf + 64 * q);
                store64(lens + 8 * q, 32);
                store64(dst + 8 * q, hk + 32 * q);
                q = q + 1;
            }
            keccak256_many(m, src, lens, dst);
            q = 0;
            while q < m fuel SF_BL_CHUNK {
                // zero values are skipped, as the reference's import does
                let v = buf + 64 * q;
                if st_is_zero32(v + 32) == 0 {
                    let r = sf_bl_slot_rec(a, v, hk + 32 * q, v + 32);
                    if r != 0 {
                        err = r;
                        break;
                    }
                }
                q = q + 1;
            }
            sf_bl_n = wadd(sf_bl_n, m);
            left = wsub(left, m);
        }
    }
    syscall6(3, fd, 0, 0, 0, 0, 0);
    // the buffers (8 MB, once per process) stay mapped
    return err;
}

// Sizing for a state dump (node/val_glue.tl, before the first genesis
// line): the state tables and the trie node pool grow with the dump's
// entries. bytes: the dump files' total size (64 bytes an entry and less
// headers, so at most bytes / 64 slots). Explicit sizes (the node input's
// L line, prestate_config) win; 0 keeps a default.
const SF_BL_POOL_SLOT = 512;      // trie pool bytes reserved per slot (virtual)
var sf_cfg_set: u64;
@total fn prestate_config(accounts: u64, slots: u64, codes: u64, code_bytes: u64, pool: u64) -> u64 {
    st_config(accounts, slots, codes, code_bytes);
    if pool != 0 {
        mm_set_pool(pool);
    }
    sf_cfg_set = 1;
    return 0;
}
@total fn prestate_bloat_presize(bytes: u64) -> u64 {
    if sf_cfg_set == 1 || bytes == 0 {
        return 0;
    }
    if bytes > 1152921504606846976 { exit(99); }   // state files' bytes, far below 2^60
    let slots = 16777216 + bytes / 64 + bytes / 640;
    let pool = 8589934592 + SF_BL_POOL_SLOT * (bytes / 64);
    st_config(0, slots, 0, 0);
    mm_set_pool(pool);
    return 0;
}

// The size of the file at path (NUL-terminated), 0 when there is none.
@trusted("stat(2) of the NUL-terminated path at path into a 256-byte mapping (struct stat is 144 bytes, st_size at 48), unmapped after") fn sf_file_size(path: u64) -> u64 {
    let stb = mmap(256);
    let r = syscall6(4, path, stb, 0, 0, 0, 0);
    let n = 0;
    if slt(r, 0) == 0 {
        n = load64(stb + 48);
    }
    syscall6(11, stb, 256, 0, 0, 0, 0);
    return n;
}

// A genesis state file (the node input's F line): a state-bloat dump v1
// (magic "TEMPOSB\0", prestate_bloat_file), else node/store_load.tl's
// format (sb_store_load: 0 ok, else its own error code, SB_E_FORMAT from
// the stub when the build has no store_load.tl). Either way block 0 keeps
// the alloc-only root (the alias above). 0, or the error.
fn prestate_load_file(path: u64) -> u64 {
    let fd = sf_open_ro(path);
    if slt(fd, 0) == 1 {
        return SB_E_OPEN;
    }
    let m = bufaddr(sf_tmp) + 200;
    let g = sf_bl_read(fd, m, 8);
    syscall6(3, fd, 0, 0, 0, 0, 0);
    if g == 8 && mem_eq(m, bufaddr(sf_bl_magic), 8) == 1 {
        return prestate_bloat_file(path);
    }
    if prestate_bloat_begin() != 0 {
        return SB_E_SEALED;
    }
    return sfx_store_load(path);
}

@total fn sf_bl_root() -> u64 {
    if sf_al_sealed == 0 {
        return 0;
    }
    return bufaddr(sf_al_to);
}
