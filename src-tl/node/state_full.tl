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
const SF_SET = 8388608;       // capture set cells (>= 2 * journal cap)

var sf_ready: u64;
var sf_gen: u64;              // 1 until the genesis alloc is sealed
var sf_gen_n: u64;            // accounts loaded from it
var sf_tmp: u64;
@range(140737488355328) var sf_pool: u64;
var sf_pn: u64;               // records used
var sf_ov_live: [u8; SF_OV_MAX];
var sf_ov_par: [u64; SF_OV_MAX];
var sf_ov_rs: [u64; SF_OV_MAX];
var sf_ov_rn: [u64; SF_OV_MAX];
var sf_ov_dig: u64;           // 32 per overlay
var sf_path: [u64; SF_OV_MAX];
var sf_depth: u64;
var sf_tp: [u64; SF_OV_MAX];
var sf_open: u64;
var sf_open_par: u64;
var sf_head: u64;             // 32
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
    if sf_pool == 0 || i >= SF_POOL / SF_REC {
        exit(92);
        return bufaddr(sfh_zrec);
    }
    return sf_pool + SF_REC * i;
}

@once fn sf_init() -> u64 {
    if sf_ready == 1 {
        return 0;
    }
    st_init();
    sf_tmp = arena_alloc(256);
    sf_pool = nd_mmap(SF_POOL);
    sf_ov_dig = arena_alloc(32 * SF_OV_MAX);
    sf_head = arena_alloc(32);
    st_zero32(sf_head);
    sf_set_key = mmap(8 * SF_SET);
    sf_set_ep = mmap(8 * SF_SET);
    // only the committer's bk_state_commit and ovl_seal touch the capture
    // set: the TL_PAR workers' forks leave it out, so its pages stay
    // writable (no copy-on-write fault per random cell)
    mm_fork_add(sf_set_key, 8 * SF_SET);
    mm_fork_add(sf_set_ep, 8 * SF_SET);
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
        bk_state_abort();
    }
    if sf_gen == 1 && sf_gen_n > 0 {
        let t0 = sf_ms();
        st_load_done(0);
        sf_gen = 0;
        sf_al_seal();
        sf_bl_seal = wsub(sf_ms(), t0);
    }
    return 0;
}

fn prestate_account(addr20: u64, bal32: u64, nonce: Nonce, code: u64, code_len: u64) -> u64 {
    sf_init();
    if sf_gen == 0 {
        return 0;
    }
    let hk = sf_tmp;
    let ch = sf_tmp + 32;
    st_keccak256(addr20, 20, hk);
    st_keccak256(code, code_len, ch);
    if code_len > 0 {
        let d = st_load_code(ch, code_len);
        if d == 0 {
            exit(90);
        }
        rlp_copy(d, code, code_len);
    }
    if st_load_acct(addr20, hk, nonce, bal32, ch) == 0 {
        exit(90);
    }
    sf_gen_n = sf_gen_n + 1;
    return 0;
}

fn prestate_slot(addr20: u64, key32: u64, val32: u64) -> u64 {
    sf_init();
    if sf_gen == 0 {
        return 0;
    }
    let a = st_aget(addr20);
    if a == 0 {
        st_keccak256(addr20, 20, sf_tmp);
        a = st_load_acct(addr20, sf_tmp, 0, sf_tmp + 64, st_kempty);
        st_zero32(a + ST_A_BAL);
        sf_gen_n = sf_gen_n + 1;
    }
    st_keccak256(key32, 32, sf_tmp + 32);
    if st_load_slot(a, key32, sf_tmp + 32, val32) == 0 {
        exit(90);
    }
    return 0;
}

fn witness_node(p: u64, n: u64) -> u64 {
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
        return st_begin_one(number, parent_root32);
    }
    if parent_root32 != 0 {
        state_root(sf_tmp + 128);
        if st_eq(sf_tmp + 128, parent_root32, 32) == 0 {
            return IF_INVALID;
        }
    }
    st_number = number;
    sf_stacked = sf_stacked + 1;
    return IF_OK;
}

// ---- existence ----

fn bk_state_exists(addr20: u64) -> u64 {
    let a = st_aget(addr20);
    if a == 0 {
        return 0;
    }
    return load64(a + ST_A_EXISTS);
}

fn bk_state_has_storage(addr20: u64) -> u64 {
    let a = st_aget(addr20);
    if a == 0 || load64(a + ST_A_EXISTS) == 0 {
        return 0;
    }
    let s = load64(a + ST_A_SLOTS);
    while s != 0 fuel 1099511627776 {
        if st_is_zero32(s + ST_S_VAL) == 0 {
            return 1;
        }
        s = load64(s + ST_S_NEXT);
    }
    return 0;
}

// ---- overlays ----

fn sf_find(d32: u64) -> u64 {
    let i = 0;
    while i < SF_OV_MAX fuel SF_OV_MAX {
        if sf_ov_live[i] == 1 && st_eq(sf_ov_dig + 32 * i, d32, 32) == 1 {
            return i;
        }
        i = i + 1;
    }
    return SF_NONE;
}

// Writes one side (0 before, 1 after) of record r back to its table record.
@span(r, SF_REC) @pre(side <= 1) fn sf_put(r: u64, side: u64) -> u64 {
    let e = load64(r + 8);
    let v = r + 16 + SF_SIDE * side;
    if load64(r) == 1 {
        store64(e + ST_A_NONCE, load64(v));
        store64(e + ST_A_EXISTS, load64(v + 8));
        st_cp32(e + ST_A_BAL, v + 16);
        st_cp32(e + ST_A_CH, v + 48);
        st_cp32(e + ST_A_CC, v + 80);
        st_dirty_a(e);
    } else {
        st_cp32(e + ST_S_VAL, v + 16);
        st_dirty_s(e);
    }
    sf_applied = sf_applied + 1;
    return 0;
}

fn sf_unapply(i: u64) -> u64 {
    let k = sf_ov_rn[i];
    while k > 0 fuel 1099511627776 {
        k = k - 1;
        sf_put(sf_rec(sf_ov_rs[i] + k), 0);
    }
    return 0;
}

fn sf_apply(i: u64) -> u64 {
    let k = 0;
    while k < sf_ov_rn[i] fuel 1099511627776 {
        sf_put(sf_rec(sf_ov_rs[i] + k), 1);
        k = k + 1;
    }
    return 0;
}

// Positions the state at overlay x (SF_NONE: the committed head).
fn sf_position(x: u64) -> u64 {
    let n = 0;
    let c = x;
    while c != SF_NONE fuel SF_OV_MAX {
        n = n + 1;
        c = sf_ov_par[c];
    }
    c = x;
    let k = n;
    while c != SF_NONE fuel SF_OV_MAX {
        k = k - 1;
        sf_tp[k] = c;
        c = sf_ov_par[c];
    }
    let p = 0;
    while p < n && p < sf_depth && sf_path[p] == sf_tp[p] fuel SF_OV_MAX {
        p = p + 1;
    }
    while sf_depth > p fuel SF_OV_MAX {
        sf_depth = sf_depth - 1;
        sf_unapply(sf_path[sf_depth]);
    }
    while sf_depth < n fuel SF_OV_MAX {
        sf_apply(sf_tp[sf_depth]);
        sf_path[sf_depth] = sf_tp[sf_depth];
        sf_depth = sf_depth + 1;
    }
    let want = 1;
    if x != SF_NONE {
        want = x + 2;
    }
    if sf_tpos == want && sf_tgen == st_tgen && st_in_block == 0 && st_pmode == 0 {
        sf_tclean();
    }
    return 0;
}

// The tables are at sf_tpos and the tries unchanged since: every dirty
// record holds its trie leaf's value, so the marks go and the root stays.
fn sf_tclean() -> u64 {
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
    st_root_ok = 1;
    sf_n_tclean = sf_n_tclean + 1;
    return 0;
}

// After overlay slots were freed: a freed sf_tpos is unknown again.
@total fn sf_tfreed() -> u64 {
    if sf_tpos >= 2 && sf_ov_live[sf_tpos - 2] != 1 {
        sf_tpos = 0;
    }
    return 0;
}

fn ovl_head(d32: u64) -> u64 {
    sf_init();
    st_cp32(sf_head, d32);
    return IF_OK;
}

fn ovl_open(d32: u64) -> u64 {
    sf_init();
    if sf_gen == 1 && sf_gen_n > 0 {
        st_load_done(0);
        sf_gen = 0;
    }
    if st_in_block == 1 {
        bk_state_abort();
    }
    sf_open = 0;
    let x = SF_NONE;
    if d32 != 0 && st_eq(d32, sf_head, 32) == 0 {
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
var sf_set_m: u64;
fn sf_set_epoch(n: u64) -> u64 {
    sf_epoch = sf_epoch + 1;
    let m = 4096;
    while m < 2 * n && m < SF_SET fuel 64 {
        m = m * 2;
    }
    sf_set_m = m - 1;
    return 0;
}

// 1 when record pointer e is new to the capture set this epoch.
fn sf_set_add(e: u64) -> u64 {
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

fn ovl_seal(d32: u64) -> u64 {
    sf_init();
    if sf_open == 0 || st_in_block == 0 || sf_find(d32) != SF_NONE {
        return IF_INVALID;
    }
    let slot = 0;
    while slot < SF_OV_MAX && sf_ov_live[slot] == 1 fuel SF_OV_MAX {
        slot = slot + 1;
    }
    if slot == SF_OV_MAX {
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
        let jr = st_j + ST_J_REC * j;
        let e = load64(jr + 8);
        if sf_set_add(e) == 1 {
            if SF_REC * (sf_pn + 1) > SF_POOL {
                exit(92);
            }
            let r = sf_rec(sf_pn);
            let kind = load64(jr);
            store64(r, kind);
            store64(r + 8, e);
            if kind == 1 {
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
                if st_eq(r + 16, r + 128, SF_SIDE) == 0 {
                    sf_pn = sf_pn + 1;
                }
            } else {
                st_cp32(r + 32, jr + 32);
                st_cp32(r + 144, e + ST_S_VAL);
                if st_eq(r + 32, r + 144, 32) == 0 {
                    sf_pn = sf_pn + 1;
                }
            }
        }
        j = j + 1;
    }
    if sf_canary == 1 && sf_pn > rs {
        sf_pn = sf_pn - 1;
    }
    st_commit_one();
    sf_ov_live[slot] = 1;
    sf_ov_num[slot] = st_number;
    sf_ov_first[slot] = sf_blk_first;
    sf_ov_par[slot] = sf_open_par;
    sf_ov_rs[slot] = rs;
    sf_ov_rn[slot] = sf_pn - rs;
    st_cp32(sf_ov_dig + 32 * slot, d32);
    sf_path[sf_depth] = slot;
    sf_depth = sf_depth + 1;
    sf_open = 0;
    sf_tpos = 0;
    if tok == 1 {
        sf_tpos = slot + 2;
        sf_tgen = st_tgen;
    }
    if sf_ml != 0 {
        let pd = sf_head;
        if sf_open_par != SF_NONE {
            pd = sf_ov_dig + 32 * sf_open_par;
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
    while c != SF_NONE fuel SF_OV_MAX {
        if c == x {
            return 1;
        }
        c = sf_ov_par[c];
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
            bk_state_abort();
        }
        sf_open = 0;
        return IF_OK;
    }
    let x = sf_find(d32);
    if x == SF_NONE || st_in_block == 1 {
        return IF_INVALID;
    }
    let p = 0;
    while p < sf_depth && sf_path[p] != x fuel SF_OV_MAX {
        p = p + 1;
    }
    while sf_depth > p fuel SF_OV_MAX {
        sf_depth = sf_depth - 1;
        if sf_canary != 2 {
            sf_unapply(sf_path[sf_depth]);
        }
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
        sf_ml_op(3, d32, d32, 0, 0, 0);
    }
    return IF_OK;
}

fn ovl_commit(d32: u64) -> u64 {
    sf_init();
    let x = sf_find(d32);
    if x == SF_NONE || st_in_block == 1 {
        return IF_INVALID;
    }
    sf_position(x);
    // the mempool process's stream: each overlay on the committed path,
    // oldest first, as a commit's write set (op 5)
    if sf_m2on() == 1 {
        let g = 0;
        while g < sf_depth fuel SF_OV_MAX {
            sf_m2_ovl(sf_path[g]);
            g = g + 1;
        }
    }
    let h = 0;
    while h < sf_depth fuel SF_OV_MAX {
        let o = sf_path[h];
        sfh_file(sf_ov_first[o], sf_ov_num[o], sf_rec(sf_ov_rs[o]), sf_ov_rn[o]);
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
        if sf_ov_live[i] == 1 && sf_ov_par[i] != SF_NONE {
            if sf_ov_live[sf_ov_par[i]] == 2 {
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
    st_cp32(sf_head, d32);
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
        sf_ml_op(2, d32, d32, 0, 0, 0);
    }
    return IF_OK;
}

// Moves the live overlays' records to the front of the pool, in pool order
// (each moves down, so a forward word copy is safe), and frees the rest.
fn sf_compact() -> u64 {
    sf_cgen = sf_cgen + 1;
    let to = 0;
    let r = 0;
    while r < SF_OV_MAX fuel SF_OV_MAX {
        r = r + 1;
        let m = SF_NONE;
        let i = 0;
        while i < SF_OV_MAX fuel SF_OV_MAX {
            if sf_ov_live[i] == 1 && sf_cm[i] != sf_cgen && (m == SF_NONE || sf_ov_rs[i] < sf_ov_rs[m]) {
                m = i;
            }
            i = i + 1;
        }
        if m == SF_NONE {
            break;
        }
        sf_cm[m] = sf_cgen;
        if sf_ov_rs[m] != to {
            let d = sf_rec(to);
            let s = sf_rec(sf_ov_rs[m]);
            let w = 0;
            let nb = SF_REC * sf_ov_rn[m];
            while w < nb fuel 1099511627776 {
                store64(d + w, load64(s + w));
                w = w + 8;
            }
            sf_ov_rs[m] = to;
        }
        to = to + sf_ov_rn[m];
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

@total fn ovl_max() -> u64 { return SF_OV_MAX; }

fn ovl_nth(i: u64) -> u64 {
    sf_init();
    if i >= SF_OV_MAX || sf_ov_live[i] != 1 {
        return 0;
    }
    return sf_ov_dig + 32 * i;
}

fn ovl_home() -> u64 {
    sf_init();
    if sf_gen == 1 && sf_gen_n > 0 {
        st_load_done(0);
        sf_gen = 0;
    }
    if st_in_block == 1 {
        bk_state_abort();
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
        let m = first;
        while m < sfh_top fuel SFH_N {
            if sfh_num[m % SFH_N] == m + 1 {
                sfh_num[m % SFH_N] = 0;
            }
            m = m + 1;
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

fn sfh_close(c: u64, n: u64) -> u64 {
    sfh_num[c] = n + 1;
    sfh_top = n + 1;
    sfh_blocks = wadd(sfh_blocks, 1);
    return 0;
}

// Files blocks first..n from k records at r (an overlay's: before, after).
fn sfh_file(first: u64, n: u64, r: u64, k: u64) -> u64 {
    let c = sfh_open(first, n);
    let i = 0;
    while i < k fuel 1099511627776 {
        sfh_pc = st_ahead(sfh_pool, SFH_POOL, SF_REC * (sfh_w % sfh_cap) + SF_REC - 8, sfh_pc);
        let d = sfh_rec(sfh_w);
        let s = r + SF_REC * i;
        let w = 0;
        while w < SF_REC fuel SF_REC {
            store64(d + w, load64(s + w));
            w = w + 8;
        }
        sfh_w = sfh_w + 1;
        i = i + 1;
    }
    sfh_rn[c] = k;
    return sfh_close(c, n);
}

// Files the open journal (every block since the last commit) as ovl_seal
// reads it: per table record its first journal entry (before) and its
// current value (after), unchanged ones left out.
fn sfh_file_journal() -> u64 {
    let c = sfh_open(sf_blk_first, st_number);
    sf_set_epoch(st_jn);
    let j = 0;
    while j < st_jn fuel 1099511627776 {
        let jr = st_j + ST_J_REC * j;
        let e = load64(jr + 8);
        if sf_set_add(e) == 1 {
            sfh_pc = st_ahead(sfh_pool, SFH_POOL, SF_REC * (sfh_w % sfh_cap) + SF_REC - 8, sfh_pc);
            let r = sfh_rec(sfh_w);
            let kind = load64(jr);
            store64(r, kind);
            store64(r + 8, e);
            let keep = 0;
            if kind == 1 {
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
                keep = 1 - st_eq(r + 16, r + 128, SF_SIDE);
            } else {
                st_cp32(r + 32, jr + 32);
                st_cp32(r + 144, e + ST_S_VAL);
                keep = 1 - st_eq(r + 32, r + 144, 32);
            }
            if keep == 1 {
                sfh_w = sfh_w + 1;
                sfh_rn[c] = sfh_rn[c] + 1;
            }
        }
        j = j + 1;
    }
    return sfh_close(c, st_number);
}

fn bk_state_commit() -> u64 {
    sf_init();
    if st_in_block == 1 && sf_gen == 0 {
        sfh_file_journal();
    }
    if st_in_block == 1 && ((sf_ml != 0 && sf_mlc == 1) || sf_m2 != 0) {
        sf_ml_commit();
    }
    sf_tpos = 0;
    return st_commit_one();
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
fn ovl_dump(d32: u64, out: u64, cap: u64) -> u64 {
    sf_init();
    let i = sf_find(d32);
    if i == SF_NONE {
        return SF_WS_NONE;
    }
    let w = 0;
    let k = 0;
    while k < sf_ov_rn[i] fuel 1099511627776 {
        let r = sf_rec(sf_ov_rs[i] + k);
        let e = load64(r + 8);
        if load64(r) == 1 {
            if w + SF_WS_A > cap || (sf_ws_code == 0 && st_eq(r + 64, r + 176, 32) == 0) {
                return SF_WS_NONE;
            }
            let p = out + w;
            store64(p, 1);
            st_zero(p + 8, 24);
            rlp_copy(p + 8, e + ST_A_ADDR, 20);
            store64(p + 32, load64(r + 128));
            store64(p + 40, load64(r + 136));
            st_cp32(p + 48, r + 144);
            st_cp32(p + 80, r + 176);
            st_cp32(p + 112, r + 208);
            w = w + SF_WS_A;
        } else {
            if w + SF_WS_S > cap {
                return SF_WS_NONE;
            }
            let p = out + w;
            store64(p, 2);
            st_zero(p + 8, 24);
            rlp_copy(p + 8, load64(e + ST_S_ACCT) + ST_A_ADDR, 20);
            st_cp32(p + 32, e + ST_S_RAW);
            st_cp32(p + 64, r + 144);
            w = w + SF_WS_S;
        }
        k = k + 1;
    }
    return w;
}

// Applies a write set (ovl_dump's, n bytes at p) to the open block,
// journaled as execution would: IF_OK, IF_INVALID on a bad record or a
// full slab (the caller drops the open block).
fn ovl_load(p: u64, n: u64) -> u64 {
    sf_init();
    if sf_open == 0 {
        return IF_INVALID;
    }
    return ovl_ws_apply(p, n);
}

// A write set applied to the open block, positioned at the committed head
// or an overlay (node/fpx.tl's workers replay the follower's commits so).
fn ovl_ws_apply(p: u64, n: u64) -> u64 {
    sf_init();
    if st_in_block == 0 {
        return IF_INVALID;
    }
    let w = 0;
    while w < n fuel 1099511627776 {
        let q = p + w;
        let kind = load64(q);
        if kind == 1 && w + SF_WS_A <= n {
            let a = st_amk(q + 8);
            if a == ST_FULL {
                return IF_INVALID;
            }
            st_jacct(a);
            store64(a + ST_A_NONCE, load64(q + 32));
            store64(a + ST_A_EXISTS, load64(q + 40));
            st_cp32(a + ST_A_BAL, q + 48);
            st_cp32(a + ST_A_CH, q + 80);
            st_cp32(a + ST_A_CC, q + 112);
            st_dirty_a(a);
            w = w + SF_WS_A;
        } else if kind == 2 && w + SF_WS_S <= n {
            let a = st_amk(q + 8);
            if a == ST_FULL {
                return IF_INVALID;
            }
            let s = st_smk(a, q + 32);
            if s == ST_FULL {
                return IF_INVALID;
            }
            st_jslot(s);
            st_cp32(s + ST_S_VAL, q + 64);
            st_dirty_s(s);
            w = w + SF_WS_S;
        } else if kind == 3 && w + SF_WS_C <= n && load64(q + 40) <= n && (load64(q + 40) + 7) / 8 * 8 <= n - w - SF_WS_C {
            let len = load64(q + 40);
            let h = st_probe(st_ctab, st_ccap, q + 8, 32);
            if st_cent(h) == 0 {
                let e = st_cnew_ent(q + 8, len, h);
                if e == ST_FULL {
                    return IF_INVALID;
                }
                rlp_copy(load64(e + 32), q + SF_WS_C, len);
            }
            w = w + SF_WS_C + (len + 7) / 8 * 8;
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
fn state_par_settle() -> u64 {
    sf_init();
    if st_in_block == 1 {
        st_commit_one();
    }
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

// A node/fpx.tl pool worker, once after its fork (state.tl st_pop_tabs).
fn state_pool_prefault() -> u64 {
    sf_init();
    return st_pop_tabs();
}

// The pipelined builder's executor under deferred sealing (node/import.tl
// imp_b_defer) never asks for a root: after each block its dirty marks go,
// so they never fill (its tries lag its tables, as a TL_PARX worker's).
fn state_dirty_drop() -> u64 {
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
var sf_mlh: u64;              // an entry's header (SF_MLE bytes)

// The scratch logging needs (once, before ovl_mirror starts it).
fn ovl_mirror_init() -> u64 {
    sf_init();
    if sf_mlbuf == 0 {
        sf_mlbuf = mmap(SF_MLBUF);
        sf_mlh = arena_alloc(SF_MLE);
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
fn ovl_mirror_op(op: u64, d32: u64, par32: u64, num: u64, src: u64, wn: u64) -> u64 {
    return sf_ml_op(op, d32, par32, num, src, wn);
}
fn ovl_mirror_commits(on: u64) -> u64 {
    sf_mlc = on;
    sf_mlpid = syscall6(39, 0, 0, 0, 0, 0, 0);
    return 0;
}

// A changed code hash's code as a write set record at sf_mlbuf + w (kind
// 3: 8 kind, 32 code hash, 8 length, the code padded to 8), ahead of its
// account's record, so a contract deployed in the block reaches the
// workers' code tables (ovl_ws_apply); the new w, sf_mlbad when the code is
// not in the table or does not fit. The empty code needs no record.
fn sf_ml_code(ch32: u64, w: u64) -> u64 {
    if st_eq(ch32, st_kempty, 32) == 1 {
        return w;
    }
    let e = st_cent(st_probe(st_ctab, st_ccap, ch32, 32));
    if e == 0 {
        sf_mlbad = 1;
        return w;
    }
    let len = load64(e + 40);
    let n8 = (len + 7) / 8 * 8;
    if len > SF_MLBUF || w + SF_WS_C + n8 > SF_MLBUF {
        sf_mlbad = 1;
        return w;
    }
    let p = sf_mlbuf + w;
    store64(p, 3);
    st_cp32(p + 8, ch32);
    store64(p + 40, len);
    if n8 > 0 {
        store64(p + SF_WS_C + n8 - 8, 0);
    }
    rlp_copy(p + SF_WS_C, load64(e + 32), len);
    return w + SF_WS_C + n8;
}

// The open block's write set from its journal (each record's first entry
// holds its value before the block), changed values only, as op 5; a
// changed code hash carries its code (sf_ml_code).
fn sf_ml_commit() -> u64 {
    let r1 = 0;
    if sf_ml != 0 && sf_mlc == 1 && sf_mlbad == 0 && syscall6(39, 0, 0, 0, 0, 0, 0) == sf_mlpid {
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
    if r1 == 0 && r2 == 0 {
        return 0;
    }
    // sf_mlbad marks a write set that cannot be carried, for both streams
    let bad0 = sf_mlbad;
    sf_mlbad = 0;
    sf_ml_commit1();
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
        sf_ml_put1(5, sf_head, sf_head, st_number, sf_mlbuf, sf_mlcw);
    }
    if r2 == 1 {
        sf_m2_op(5, sf_head, sf_head, st_number, sf_mlbuf, sf_mlcw);
    }
    return 0;
}

var sf_mlcw: u64;             // sf_ml_commit1's write set length
fn sf_ml_commit1() -> u64 {
    sf_set_epoch(st_jn);
    let w = 0;
    let j = 0;
    while j < st_jn fuel 1099511627776 {
        let jr = st_j + ST_J_REC * j;
        let e = load64(jr + 8);
        if sf_set_add(e) == 1 {
            if load64(jr) == 1 {
                if ((load64(jr + 24) >> 1) & 1) != (load64(e + ST_A_WIPED) & 1) {
                    sf_mlbad = 1;
                    return 0;
                }
                let chg = 0;
                if st_eq(jr + 64, e + ST_A_CH, 32) == 0 {
                    chg = 1;
                    w = sf_ml_code(e + ST_A_CH, w);
                    if sf_mlbad == 1 {
                        return 0;
                    }
                }
                let same = 0;
                if chg == 0 && load64(jr + 16) == load64(e + ST_A_NONCE) && (load64(jr + 24) & 1) == load64(e + ST_A_EXISTS) {
                    if st_eq(jr + 32, e + ST_A_BAL, 32) == 1 && st_eq(jr + 96, e + ST_A_CC, 32) == 1 {
                        same = 1;
                    }
                }
                if same == 0 {
                    if w + SF_WS_A > SF_MLBUF {
                        sf_mlbad = 1;
                        return 0;
                    }
                    let p = sf_mlbuf + w;
                    store64(p, 1);
                    st_zero(p + 8, 24);
                    rlp_copy(p + 8, e + ST_A_ADDR, 20);
                    store64(p + 32, load64(e + ST_A_NONCE));
                    store64(p + 40, load64(e + ST_A_EXISTS));
                    st_cp32(p + 48, e + ST_A_BAL);
                    st_cp32(p + 80, e + ST_A_CH);
                    st_cp32(p + 112, e + ST_A_CC);
                    w = w + SF_WS_A;
                }
            } else if st_eq(jr + 32, e + ST_S_VAL, 32) == 0 {
                if w + SF_WS_S > SF_MLBUF {
                    sf_mlbad = 1;
                    return 0;
                }
                let p = sf_mlbuf + w;
                store64(p, 2);
                st_zero(p + 8, 24);
                rlp_copy(p + 8, load64(e + ST_S_ACCT) + ST_A_ADDR, 20);
                st_cp32(p + 32, e + ST_S_RAW);
                st_cp32(p + 64, e + ST_S_VAL);
                w = w + SF_WS_S;
            }
        }
        j = j + 1;
    }
    sf_mlcw = w;
    return 0;
}

// n bytes at src into the ring at position p.
fn sf_ml_put(p: u64, src: u64, n: u64) -> u64 {
    let o = p % sf_mlcap;
    let a = n;
    if o + a > sf_mlcap {
        a = sf_mlcap - o;
    }
    mem_copy(sf_ml + o, src, a);
    if a < n {
        mem_copy(sf_ml, src + a, n - a);
    }
    return 0;
}

// Logs an operation with wn payload bytes at src; 1 logged.
fn sf_ml_op(op: u64, d32: u64, par32: u64, num: u64, src: u64, wn: u64) -> u64 {
    if sf_ml == 0 {
        return 0;
    }
    return sf_ml_put1(op, d32, par32, num, src, wn);
}

fn sf_ml_put1(op: u64, d32: u64, par32: u64, num: u64, src: u64, wn: u64) -> u64 {
    if sf_mlbad == 1 {
        return 0;
    }
    let w = load64(sf_mlw);
    let lo = w;
    let i = 0;
    while i < sf_mln fuel 64 {
        let x = load64(sf_mla + 8 * i);
        if x < lo {
            lo = x;
        }
        i = i + 1;
    }
    let len = SF_MLE + wn;
    if w - lo + len > sf_mlcap {
        sf_mlbad = 1;                // the workers are that far behind
        return 0;
    }
    store64(sf_mlh, len);
    store64(sf_mlh + 8, op);
    st_cp32(sf_mlh + 16, d32);
    st_cp32(sf_mlh + 48, par32);
    store64(sf_mlh + 80, num);
    sf_ml_put(w, sf_mlh, SF_MLE);
    if wn > 0 {
        sf_ml_put(w + SF_MLE, src, wn);
    }
    store64(sf_mlw, w + len);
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
    if syscall6(39, 0, 0, 0, 0, 0, 0) != sf_m2pid {
        return 0;
    }
    return 1;
}

fn ovl_mirror2_op(op: u64, d32: u64, par32: u64, num: u64, src: u64, wn: u64) -> u64 {
    if sf_m2on() == 0 {
        return 0;
    }
    return sf_m2_op(op, d32, par32, num, src, wn);
}

// Overlay o's records (their values after its block) as a commit's write
// set on the stream, with any code its accounts changed to (sf_ml_code).
fn sf_m2_ovl(o: u64) -> u64 {
    let bad0 = sf_mlbad;
    sf_mlbad = 0;
    let w = 0;
    let k = 0;
    while k < sf_ov_rn[o] fuel 1099511627776 {
        let r = sf_rec(sf_ov_rs[o] + k);
        let e = load64(r + 8);
        if load64(r) == 1 {
            if st_eq(r + 64, r + 176, 32) == 0 {
                w = sf_ml_code(r + 176, w);
            }
            if sf_mlbad == 1 || w + SF_WS_A > SF_MLBUF {
                sf_mlbad = 1;
                break;
            }
            let p = sf_mlbuf + w;
            store64(p, 1);
            st_zero(p + 8, 24);
            rlp_copy(p + 8, e + ST_A_ADDR, 20);
            store64(p + 32, load64(r + 128));
            store64(p + 40, load64(r + 136));
            st_cp32(p + 48, r + 144);
            st_cp32(p + 80, r + 176);
            st_cp32(p + 112, r + 208);
            w = w + SF_WS_A;
        } else {
            if w + SF_WS_S > SF_MLBUF {
                sf_mlbad = 1;
                break;
            }
            let p = sf_mlbuf + w;
            store64(p, 2);
            st_zero(p + 8, 24);
            rlp_copy(p + 8, load64(e + ST_S_ACCT) + ST_A_ADDR, 20);
            st_cp32(p + 32, e + ST_S_RAW);
            st_cp32(p + 64, r + 144);
            w = w + SF_WS_S;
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
    let d = sf_ov_dig + 32 * o;
    return sf_m2_op(5, d, d, sf_ov_num[o], sf_mlbuf, w);
}

fn sf_m2_put(p: u64, src: u64, n: u64) -> u64 {
    let o = p % sf_m2cap;
    let a = n;
    if o + a > sf_m2cap {
        a = sf_m2cap - o;
    }
    mem_copy(sf_m2 + o, src, a);
    if a < n {
        mem_copy(sf_m2, src + a, n - a);
    }
    return 0;
}

fn sf_m2_op(op: u64, d32: u64, par32: u64, num: u64, src: u64, wn: u64) -> u64 {
    if sf_m2bad == 1 {
        return 0;
    }
    let w = load64(sf_m2w);
    let lo = load64(sf_m2a);
    let len = SF_MLE + ((wn + 7) & 18446744073709551608);
    if w - lo + len > sf_m2cap {
        sf_m2bad = 1;
            sf_m2why = 3;
        return 0;
    }
    store64(sf_mlh, len);
    store64(sf_mlh + 8, op);
    st_cp32(sf_mlh + 16, d32);
    st_cp32(sf_mlh + 48, par32);
    store64(sf_mlh + 80, num);
    sf_m2_put(w, sf_mlh, SF_MLE);
    if wn > 0 {
        sf_m2_put(w + SF_MLE, src, wn);
    }
    store64(sf_m2w, w + len);
    sf_m2n = sf_m2n + 1;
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
var sf_al_from: u64;          // 32: the alloc-only root (block 0's header)
var sf_al_to: u64;            // 32: the bloated root (block 1's parent state)
var sf_bl_n: u64;             // dump entries read (stats)
var sf_bl_merged: u64;        // of which on a slot already set

// parent_root32 as the state block number must start from (the alias).
fn sf_parent_root(number: u64, parent_root32: u64) -> u64 {
    if parent_root32 != 0 && number == 1 && sf_al_sealed == 1 && st_eq(parent_root32, sf_al_from, 32) == 1 {
        return sf_al_to;
    }
    return parent_root32;
}

// The state root block 0's header carries: the alloc-only root when a dump
// was loaded, else the state's.
fn state_genesis_root(out32: u64) -> u64 {
    if sf_al_on == 1 {
        st_cp32(out32, sf_al_from);
        return IF_OK;
    }
    return state_root(out32);
}

// Keeps the bloated root once the genesis load is sealed (prestate_reset).
var sf_bl_seal: u64;          // ms the genesis load's seal took (stats)
fn sf_al_seal() -> u64 {
    if sf_al_on == 1 && sf_al_sealed == 0 {
        state_root(sf_al_to);
        sf_al_sealed = 1;
    }
    return 0;
}

// CLOCK_MONOTONIC in ms.
fn sf_ms() -> u64 {
    let ts = sf_tmp + 64;
    syscall6(228, 1, ts, 0, 0, 0, 0);
    return load64(ts) * 1000 + load64(ts + 8) / 1000000;
}

fn prestate_bloat_begin() -> u64 {
    sf_init();
    if sf_gen == 0 {
        return 1;
    }
    if sf_al_on == 0 {
        if sf_al_from == 0 {
            sf_al_from = arena_alloc(32);
            sf_al_to = arena_alloc(32);
        }
        // the alloc-only root: the tries over the alloc (small); the seal
        // of the whole load rebuilds them over alloc + dump
        st_load_done(0);
        state_root(sf_al_from);
        sf_al_on = 1;
    }
    return 0;
}

// 1 when big-endian a > b (32 bytes).
fn sf_gt32(a: u64, b: u64) -> u64 {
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

fn sf_bl_slot_rec(a: u64, key32: u64, hkey32: u64, val32: u64) -> u64 {
    let k = st_skey(a, key32);
    let c = st_sfind(k, 1);
    let e = load64(c);
    if e != 0 {
        sf_bl_merged = sf_bl_merged + 1;
        if sf_gt32(val32, e + ST_S_VAL) == 1 {
            st_cp32(e + ST_S_VAL, val32);
        }
        return 0;
    }
    e = st_snew(a, key32, c);
    if e == ST_FULL {
        return SB_E_FULL;
    }
    st_cp32(e + ST_S_HSLOT, hkey32);
    st_cp32(e + ST_S_VAL, val32);
    return 0;
}

fn prestate_bloat_slot(addr20: u64, key32: u64, hkey32: u64, val32: u64) -> u64 {
    if sf_gen == 0 {
        return SB_E_SEALED;
    }
    let a = st_aget(addr20);
    if a == 0 || load64(a + ST_A_EXISTS) == 0 {
        return SB_E_ACCT;
    }
    sf_bl_n = sf_bl_n + 1;
    if st_is_zero32(val32) == 1 {
        return 0;
    }
    return sf_bl_slot_rec(a, key32, hkey32, val32);
}
// node/store_load.tl's loaders. A datadir v1 store (Store Format 2) holds
// the whole genesis state: the alloc init wrote, the imported bloat, the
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
    st_keccak256(addr20, 20, sf_tmp);
    a = st_load_acct(addr20, sf_tmp, nonce, bal32, ch32);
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

// The dump reader: n bytes from fd into p, as many as there are; the bytes
// read, or SF_NONE on a read error.
fn sf_bl_read(fd: u64, p: u64, n: u64) -> u64 {
    let got = 0;
    while got < n fuel 1099511627776 {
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
        got = got + r;
    }
    return got;
}

fn sf_be64(p: u64) -> u64 {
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
fn prestate_bloat_file(path: u64) -> u64 {
    if prestate_bloat_begin() != 0 {
        return SB_E_SEALED;
    }
    let fd = syscall6(2, path, 0, 0, 0, 0, 0);
    if slt(fd, 0) == 1 {
        return SB_E_OPEN;
    }
    let buf = mmap(64 * SF_BL_CHUNK + 64);
    let src = mmap(24 * SF_BL_CHUNK);
    let lens = src + 8 * SF_BL_CHUNK;
    let dst = lens + 8 * SF_BL_CHUNK;
    let hk = mmap(32 * SF_BL_CHUNK);
    let h = buf + 64 * SF_BL_CHUNK;
    let err = 0;
    let blocks = 0;
    while err == 0 fuel 1099511627776 {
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
        if st_eq(h, bufaddr(sf_bl_magic), 8) == 0 {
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
        blocks = blocks + 1;
        let a = st_aget(h + 12);
        if a == 0 || load64(a + ST_A_EXISTS) == 0 {
            err = SB_E_ACCT;
            break;
        }
        let left = pairs;
        while left > 0 && err == 0 fuel 1099511627776 {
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
                if st_is_zero32(buf + 64 * q + 32) == 0 {
                    let r = sf_bl_slot_rec(a, buf + 64 * q, hk + 32 * q, buf + 64 * q + 32);
                    if r != 0 {
                        err = r;
                        break;
                    }
                }
                q = q + 1;
            }
            sf_bl_n = sf_bl_n + m;
            left = left - m;
        }
    }
    syscall6(3, fd, 0, 0, 0, 0, 0);
    syscall6(11, buf, 64 * SF_BL_CHUNK + 64, 0, 0, 0, 0);
    syscall6(11, src, 24 * SF_BL_CHUNK, 0, 0, 0, 0);
    syscall6(11, hk, 32 * SF_BL_CHUNK, 0, 0, 0, 0);
    return err;
}

// Sizing for a state dump (node/val_glue.tl, before the first genesis
// line): the state tables and the trie node pool grow with the dump's
// entries. bytes: the dump files' total size (64 bytes an entry and less
// headers, so at most bytes / 64 slots). Explicit sizes (the node input's
// L line, prestate_config) win; 0 keeps a default.
const SF_BL_POOL_SLOT = 512;      // trie pool bytes reserved per slot (virtual)
var sf_cfg_set: u64;
fn prestate_config(accounts: u64, slots: u64, codes: u64, code_bytes: u64, pool: u64) -> u64 {
    st_config(accounts, slots, codes, code_bytes);
    if pool != 0 {
        mm_set_pool(pool);
    }
    sf_cfg_set = 1;
    return 0;
}
fn prestate_bloat_presize(bytes: u64) -> u64 {
    if sf_cfg_set == 1 || bytes == 0 {
        return 0;
    }
    let slots = 16777216 + bytes / 64 + bytes / 640;
    let pool = 8589934592 + SF_BL_POOL_SLOT * (bytes / 64);
    st_config(0, slots, 0, 0);
    mm_set_pool(pool);
    return 0;
}

// The size of the file at path (NUL-terminated), 0 when there is none.
fn sf_file_size(path: u64) -> u64 {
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
    let fd = syscall6(2, path, 0, 0, 0, 0, 0);
    if slt(fd, 0) == 1 {
        return SB_E_OPEN;
    }
    let m = mmap(16);
    let g = sf_bl_read(fd, m, 8);
    syscall6(3, fd, 0, 0, 0, 0, 0);
    let dump = 0;
    if g == 8 && st_eq(m, bufaddr(sf_bl_magic), 8) == 1 {
        dump = 1;
    }
    syscall6(11, m, 16, 0, 0, 0, 0);
    if dump == 1 {
        return prestate_bloat_file(path);
    }
    if prestate_bloat_begin() != 0 {
        return SB_E_SEALED;
    }
    return sb_store_load(path);
}

@total fn sf_bl_entries() -> u64 { return sf_bl_n; }
@total fn sf_bl_merges() -> u64 { return sf_bl_merged; }
@total fn sf_bl_slots() -> u64 { return st_sn; }
@total fn sf_bl_root() -> u64 {
    if sf_al_sealed == 0 {
        return 0;
    }
    return sf_al_to;
}
@total fn sf_bl_seal_ms() -> u64 { return sf_bl_seal; }
@total fn sf_bl_root0() -> u64 { return sf_al_from; }

@legacy;
