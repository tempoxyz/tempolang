// state_disk3_ndb.tl: the Nonce precompile's storage in its own database
// under STATE_FILES=disk3 (TL_D3_NDB, default 1 under TL_D3_STX=1; docs/engine/ndb.md),
// prefix d3n_: store/ndb.tl's table, store/ndb_log.tl's WAL and checkpoint,
// src-tl/tests/ndb_root.tl's root worker, r3's external owner (store/r3.tl
// r3_config_xown mode 2) and v2's external storage root (store/v2.tl
// v2_xown_*), wired into the store's open, the stager, the miss paths and
// the merge child.
//
// - Open (sb_store_load, d3s_start between v2_given_settle and r3's
//   start): the table loaded from the checkpoint the superblock names and
//   the WAL replayed to v2's block, or, the first time, copied from v2's
//   pages of the owner and checkpointed at once; the root worker forked
//   over it, its root checked against v2's NonceManager storage root
//   (exit 4 on any difference: a checkpoint of another block, a WAL behind
//   v2); r3 told the owner is external, so its writes go to the worker.
// - The stager (d3x_apply, d3e_stx_stage): every staged slot of the owner
//   goes to the table at the entry's epoch and into the block's NDB record
//   (d3n_slot), never to v2; a destroy wipes it (d3n_del); before v2's
//   finalization the record is appended and synced (d3n_finish) with the
//   storage root r3 exported for the block, and v2 stages the account with
//   that root (v2_xown_stage).
// - Misses: the owner's (d3_slot) from the table's newest value; a forked
//   reader's (node/state_disk3_rd.tl d3r_cslot) at its epoch (a version
//   gone: it pins newer). The d3h tables are not opened.
// - The merge child (store/v2_merge.tl's seam ndb_ck_merge): every
//   TL_NDB_CK-th generation (default 8), or when the WAL's live records pass
//   half its ring, the table as of the merge's block into the checkpoint
//   slot the generation names, then the superblock's NDB fields
//   (v2_sb_ndb_set) before the flip; the stager moves the WAL's live start
//   to it after the adoption.
// Stops (through d3_rc and the stager's d3x_rc, with a line saying why): a
// restart whose checkpoint, WAL or root disagrees with v2 ("ndb refused at
// open"), TL_D3_NDB=1 without r3 or the stager, a table past its keys or a
// WAL write that failed or found no room ("ndb WAL failed").

@deterministic;

// units (docs/ARCHITECTURE.md, "Domain units by default")
unitless r3x_close "bn: store/r3.tl's close number as its seam passes it, a plain count";
unitless r3x_root "bn: store/r3.tl's close number as its seam passes it, a plain count";
unitless ndb_dump_epoch "store/ndb.tl's own epoch counter (its applied writes), neither a block nor a record-table epoch";

machine D3Ndb {
    Off, On;
    * -> Off;
    * -> On;
}
var d3n_mode: D3Ndb;
var d3n_k: [u8; 16] = "TL_D3_NDB=";
var d3n_kck: [u8; 16] = "TL_NDB_CK=";
var d3n_kkc: [u8; 16] = "TL_NDB_KCELLS=";
var d3n_m_kc: [u8; 48] = "state_disk3: bad TL_NDB_KCELLS: ";
var d3n_hk: [u8; 32];               // keccak of the precompile's address
var d3n_root: [u8; 32];
var d3n_r2: [u8; 32];
var d3n_hs: [u8; 32];
var d3n_v: [u8; 32];
var d3n_ck: u64;                    // checkpoint every d3n_ck generations
var d3n_can: u64;                   // tests: 1 a checkpoint names its block plus one
var d3n_eoff: u64;                  // the table's epoch of the record table's epoch 0 (d3n_open)
var d3n_ep: u64;                    // the stager's entry: its epoch
var d3n_dirty: u64;                 // its owner ops, plus 1 per wipe (counted)
var d3n_wiped: u64;                 // flags of its record (1: wiped first)
var d3n_m_on: [u8; 48] = "state_disk3: ndb on, keys ";
var d3n_m_open: [u8; 48] = "state_disk3: ndb refused at open: ";
// gen, its block, the WAL records replayed, the block they reached, v2's
var d3n_m_ld: [u8; 48] = "state_disk3: ndb loaded checkpoint ";
var d3n_m_wal: [u8; 48] = "state_disk3: ndb WAL failed: ";
var d3n_m_req: [u8; 96] = "state_disk3: TL_D3_NDB=1 needs r3 (TL_D3_R3=1, workers) and the stager (TL_D3_STX=1)";

// The block -> (epoch, WAL seq and offset after it, root) of the last
// D3N_BR records the stager logged: the merge child's checkpoint reads its
// block's (the child inherits them at its fork).
const D3N_BR = 1024;
var d3n_bb: [u64; 1024];
var d3n_be: [u64; 1024];
var d3n_bs: [u64; 1024];
var d3n_bo: [u64; 1024];
var d3n_bsm: [u64; 1024];          // the WAL record's checksum (its successor's chain)
var d3n_br: [u8; 32768];            // D3N_BR roots

@total fn d3n_on() -> u64 {
    if d3n_mode == D3Ndb.On {
        return 1;
    }
    return 0;
}

// 1 when addr20 is the Nonce precompile and NDB holds its storage.
@span(addr20, 20) fn d3n_is(addr20: u64) -> u64 {
    if d3n_mode != D3Ndb.On {
        return 0;
    }
    return pf_cmp20(addr20, bufaddr(d3h_naddr));
}

// 1 when hk (a hashed owner) is the precompile's and NDB holds its storage.
@span(hk, 32) fn d3n_ishk(hk: u64) -> u64 {
    if d3n_mode != D3Ndb.On {
        return 0;
    }
    if pf_cmp(hk, bufaddr(d3n_hk)) == 1 {
        return 1;
    }
    return 0;
}

fn d3n_say(m: u64, n: u64, v: u64) -> u64 {
    flush();
    d3_say(m, n);
    put_num(v);
    put(10);
    flush();
    return 0;
}

// TL_D3_NDB's default: 1 where NDB runs, under the stager (TL_D3_STX=1)
// with r3 and its workers (TL_D3_R3 and TL_D3_R3_W not 0); else 0, so a
// store without them opens as before. TL_D3_NDB=0 keeps it off.
fn d3n_dflt() -> u64 {
    if d3_env_num(bufaddr(d3x_key), 10, 0, 0) != 1 {
        return 0;
    }
    if d3_env_num(bufaddr(d3s_k_on), 9, 1, 0) != 1 {
        return 0;
    }
    if d3_env_num(bufaddr(d3s_k_w), 11, 1, 0) == 0 {
        return 0;
    }
    return 1;
}

// sb_store_load's first step: TL_D3_NDB read (default d3n_dflt), the owner
// armed in v2 (its open then takes the superblock's flag) and the table
// mapped (before any fork).
// The table's cell count TL_NDB_KCELLS names (in 1024s) as a shift down
// from the full 16384, or 99 when it is not a power of two in 64..16384.
@total fn d3n_ksh(kc: u64) -> u64 {
    if kc == 16384 { return 0; }
    if kc == 8192 { return 1; }
    if kc == 4096 { return 2; }
    if kc == 2048 { return 3; }
    if kc == 1024 { return 4; }
    if kc == 512 { return 5; }
    if kc == 256 { return 6; }
    if kc == 128 { return 7; }
    if kc == 64 { return 8; }
    return 99;
}

fn d3n_env() -> u64 {
    d3n_mode = D3Ndb.Off;
    if d3_env_num(bufaddr(d3n_k), 10, d3n_dflt(), 0) != 1 {
        return 0;
    }
    d3n_mode = D3Ndb.On;
    // TL_NDB_KCELLS: the table's cells in use, in units of 1,024, a power
    // of two from 64 to 16,384 (the default: every cell, store/ndb.tl
    // NDB_NC); a test's network of small nodes sets it low, so the scans
    // of every cell (checkpoints, rebuilds) touch only that much memory
    let kc = d3_env_num(bufaddr(d3n_kkc), 14, 16384, 64);
    let sh = d3n_ksh(kc);
    if sh > 8 || ndb_cells(sh) != 0 {
        d3n_say(bufaddr(d3n_m_kc), 48, kc);
        return 1;
    }
    d3n_ck = d3_env_num(bufaddr(d3n_kck), 10, 8, 1);
    d3n_can = d3t_ndb_can();
    st_keccak256(bufaddr(d3h_naddr), 20, bufaddr(d3n_hk));
    v2_xown_arm(bufaddr(d3n_hk));
    return ndb_init();
}

// The precompile's storage root in v2's account record (its finalized
// one): into out32. 0, or 1 when the account is absent (the empty root).
@span(out32, 32) fn d3n_v2root(out32: u64) -> u64 {
    let a = mpt_sl(bufaddr(d3n_acct), 136, 0, 136);
    if v2_account(bufaddr(d3h_naddr), a) != 1 {
        rlp_copy_from(out32, 32, 0, bufaddr(v2_eroot), 32, 0, 32);
        return 1;
    }
    rlp_copy_from(out32, 32, 0, a, 136, 72, 32);
    return 0;
}
var d3n_acct: [u8; 136];

// A refused open: its message, then why (the caller stops the store).
fn d3n_refuse(why: u64) -> u64 {
    d3n_say(bufaddr(d3n_m_open), 48, why);
    return why;
}

// A refused root compare (refusals 21 and 40): the table's root, the v2
// root it was held to, the slots the first open copied out of v2 (0 on a
// checkpoint's load) and the table's live keys, on one line before the
// refusal's own.
var d3n_m_rt: [u8; 48] = "state_disk3: ndb roots: table 0x";
var d3n_m_rv: [u8; 16] = " v2 0x";
var d3n_m_rc: [u8; 16] = " copied ";
var d3n_m_rl: [u8; 16] = " live ";
var d3n_cp: u64;
var d3n_m_be: [u8; 48] = "state_disk3: ndb root worker's base: ";
@span(t32, 32, v32, 32) fn d3n_roots(t32: u64, v32: u64) -> u64 {
    flush();
    d3_say(bufaddr(d3n_m_rt), 48);
    put_hex(t32, 32);
    d3_say(bufaddr(d3n_m_rv), 16);
    put_hex(v32, 32);
    d3_say(bufaddr(d3n_m_rc), 16);
    put_num(d3n_cp);
    d3_say(bufaddr(d3n_m_rl), 16);
    put_num(ndb_live());
    put(10);
    flush();
    return 0;
}

// The store's open (d3s_start, after v2_given_settle, before r3 starts):
// the table, its WAL position and the root worker. path: the state file's.
// 0, or why it refused (d3n_refuse; the caller stops the store).
@span(path, 4096) fn d3n_open(path: u64) -> u64 {
    if d3n_mode != D3Ndb.On {
        return 0;
    }
    if d3s_on != 1 || d3s_nw == 0 || d3_env_num(bufaddr(d3x_key), 10, 0, 0) != 1 {
        flush();
        d3_say(bufaddr(d3n_m_req), 96);
        put(10);
        flush();
        return 77;
    }
    if ndb_mapped() == 0 || ndbw_open(path) != 0 || ndbf_open(path, 1) != 0 || ndbf_open(path, 2) != 0 {
        return d3n_refuse(1);
    }
    let blk = v2_block();
    d3n_v2root(bufaddr(d3n_root));
    if v2_xown_on() == 1 {
        // the superblock names a checkpoint: load it, replay the WAL to v2's block
        let gen = v2_sb_ndb(0);
        let cb = v2_sb_ndb(1);
        v2_sb_ndb_root(bufaddr(d3n_r2));
        let rc = ndbc_load(1 + (gen & 1), gen, cb, bufaddr(d3n_r2), 0);
        if rc != 0 {
            return d3n_refuse(10 + rc);
        }
        let nr = ndbw_replay(ndbc_wseq, ndbc_woff, ndbc_wsum, blk);
        flush();
        d3_say(bufaddr(d3n_m_ld), 48);
        put_num(gen);
        put(32);
        put_num(cb);
        put(32);
        put_num(nr);
        put(32);
        put_num(ndb_block());
        put(32);
        put_num(blk);
        put(10);
        flush();
        if ndb_block() != blk {
            return d3n_refuse(20);
        }
        ndb_root_of(bufaddr(d3n_r2));
        if pf_cmp(bufaddr(d3n_r2), bufaddr(d3n_root)) != 1 {
            d3n_roots(bufaddr(d3n_r2), bufaddr(d3n_root));
            return d3n_refuse(21);
        }
        ndb_mig_set(0);
        ndb_tok_set(0);
        d3n_eoff = wadd(ndb_epoch(), 1);
        d3n_xdirty = D3nXDirty.Clean;
        d3n_tok_pend = D3nTokPend.Pending;
        if ndr_init() != NdrErr.Ok || ndr_start_async(ndb_t, ndb_nc(), bufaddr(d3n_root), 1) != NdrErr.Ok {
            return d3n_refuse(41);
        }
    } else {
        // First open with NDB: defer the v2 -> ndb copy and initial checkpoint
        // to the stager (d3n_mig_run) so open returns in milliseconds. While
        // ndb_mig() == 1, v2 still holds all NONCE slots untouched and serves
        // any read misses; the stager finishes migration before committing any
        // block to v2, and ndr_wmain builds the base trie once signaled.
        d3n_mig_blk = blk;
        ndb_mig_set(1);
        ndb_tok_set(0);
        d3n_eoff = 1;
        d3n_xdirty = D3nXDirty.Clean;
        d3n_tok_pend = D3nTokPend.Pending;
        if ndr_init() != NdrErr.Ok || ndr_start_async(ndb_t, ndb_nc(), bufaddr(d3n_root), 0) != NdrErr.Ok {
            return d3n_refuse(41);
        }
    }
    r3_config_xown(2, bufaddr(d3n_hk));
    d3n_say(bufaddr(d3n_m_on), 48, ndb_live());
    return 0;
}

enum D3nTokPend { Idle = 0, Pending = 1 }
enum D3nXDirty { Clean = 0, Dirty = 1 }
var d3n_mig_blk: u64;
var d3n_tok_pend: D3nTokPend;
var d3n_xdirty: D3nXDirty;

// Runs in the stager (d3x_child) before the first block commits to v2, or on
// the first idle tick: copies NONCE slots from v2 into ndb_t, writes the
// initial checkpoint, flips the superblock, and wakes ndr_wmain.
// Returns 0 on success, nonzero on error.
fn d3n_mig_run() -> u64 {
    if d3n_mode != D3Ndb.On || ndb_mig() == 0 {
        return 0;
    }
    if ndb_clear() != 0 {
        return d3n_refuse(32);
    }
    ndb_mig_set(1);
    ndb_tok_set(0);
    let it = 0;
    let bad = 0;
    let t = v2_slots_iter(bufaddr(d3h_naddr));
    while it < 4294967296 && bad == 0 && v2_next(t, bufaddr(d3n_r2), bufaddr(d3n_v)) == 1 fuel 4294967296 {
        v2_next_hs(bufaddr(d3n_hs));
        if v3t_zero(bufaddr(d3n_v)) == 0 && ndb_put(bufaddr(d3n_hs), bufaddr(d3n_v), 0) != 0 {
            bad = 1;
        }
        it = it + 1;
    }
    v2_slots_end(t);
    d3n_cp = it;
    if bad == 1 {
        return d3n_refuse(33);
    }
    ndb_publish(0, d3n_mig_blk, bufaddr(d3n_root));
    ndbw_at(0, 0, 0, 0);
    ndbw_chain(0);
    if ndbc_write(2, 1, d3n_mig_blk, 0, bufaddr(d3n_root), 0, 0, 0) != 0 {
        return d3n_refuse(30);
    }
    v2_xown_now();
    v2_sb_ndb_set(1, d3n_mig_blk, bufaddr(d3n_root), 0, 0);
    if v2_sb_write_now() != 0 {
        return d3n_refuse(31);
    }
    xo_fence();
    ndb_mig_set(0);
    ndr_signal_ready();
    return 0;
}

// Stager idle background step: finish initial migration or clean-ring token
// check. Returns 0 nothing to do, 1 did work, 2 error.
fn d3n_bg_step() -> u64 {
    if d3n_mode != D3Ndb.On {
        return 0;
    }
    if ndb_mig() != 0 {
        if d3n_mig_run() != 0 {
            return 2;
        }
        return 1;
    }
    if d3n_tok_pend == D3nTokPend.Pending {
        d3n_tokchk();
        d3n_tok_pend = D3nTokPend.Idle;
        return 1;
    }
    return 0;
}

// Wait for an in-flight background migration before reading ndb_t directly
// (only needed on rare undone-wipe reseed/rebuild paths).
fn d3n_mig_wait() -> u64 {
    if ndb_h == 0 {
        return 0;
    }
    let it = 0;
    while ndb_mig() != 0 && it < 600000 fuel 600000 {
        r3s_wait(mpt_sl(ndb_h, NDB_HQ, NDB_H_MIG, 8), 1, 1000000);
        it = it + 1;
    }
    return 0;
}

// The root worker's base (src-tl/tests/ndb_root.tl's seam): cell i of the table
// as it is at the open.
@span(hs32, 32, v32, 32) fn ndb_base_at(i: u64, hs32: u64, v32: u64) -> u64 {
    if ndb_cell_at(i, NDB_NOW, hs32, v32) == 1 {
        return 1;
    }
    return 0;
}

// r3's external owner (store/r3.tl's seam): its writes, closes, wipes and
// roots are the root worker's.
@span(slot32, 32, val32, 32) fn r3x_put(slot32: u64, val32: u64) -> u64 {
    d3n_xdirty = D3nXDirty.Dirty;
    if ndr_put(slot32, val32) != NdrErr.Ok {
        return 1;
    }
    return 0;
}

// The root worker gone (r3's producer asks while it waits on its workers):
// a worker waiting in ndr_root on a worker that died finds only a zombie,
// which this process, its parent, alone reaps; ndr_dead posts the death,
// so that wait fails too.
@total fn r3x_dead() -> u64 {
    if d3n_mode != D3Ndb.On {
        return 0;
    }
    return ndr_dead();
}

fn r3x_close(bn: u64) -> u64 {
    if ndr_close(bn) != NdrErr.Ok {
        return 1;
    }
    if d3n_xdirty == D3nXDirty.Clean {
        ndr_mark_clean(bn);
    }
    return 0;
}

fn r3x_wipe() -> u64 {
    d3n_xdirty = D3nXDirty.Dirty;
    if ndr_wipe() != NdrErr.Ok {
        return 1;
    }
    return 0;
}

@span(out32, 32) fn r3x_root(bn: u64, out32: u64) -> u64 {
    if ndr_fast_root(bn, out32) == 1 {
        return 0;
    }
    if ndr_root(bn, out32) != NdrErr.Ok {
        return 1;
    }
    return 0;
}


// Before r3 restarts (d3s_pins, d3s_xrestart: r3 then stands on the
// committed head and the next sync streams the path again): every slot of
// the owner the path r3 stood on wrote, sent to the root worker at its
// committed value, so the worker stands on the committed head too (a
// restart that meets a new position re-streams only the new path's keys).
fn d3n_rebase() -> u64 {
    if d3n_mode != D3Ndb.On {
        return 0;
    }
    let v = bufaddr(d3n_v);
    // a destroy of the owner on the path emptied the worker's trie: it is
    // rebuilt from the table (the stager's, every entry it took; the
    // entries after them stream again: d3s_xcatch)
    let i0 = 0;
    while i0 < d3s_np && i0 < D3_OV fuel D3_OV {
        let ua = v3t_ov_alist(d3s_p[i0]);
        let k = 0;
        while ua != 0 && k < V3T_AVMAX fuel V3T_AVMAX {
            let e = v3t_av_ent(ua);
            if v3t_awipe(e) != 0 && pf_cmp(v3t_ahk(e), bufaddr(d3n_hk)) == 1 {
                return d3n_reseed();
            }
            ua = v3t_av_next(ua);
            k = k + 1;
        }
        i0 = i0 + 1;
    }
    let i = 0;
    while i < d3s_np && i < D3_OV fuel D3_OV {
        let u = v3t_ov_slist(d3s_p[i]);
        let j = 0;
        while u != 0 && j < V3T_SVMAX fuel V3T_SVMAX {
            let s = v3t_sv_ent(u);
            let a = v3t_sacct(s);
            if pf_cmp(v3t_ahk(a), bufaddr(d3n_hk)) == 1 {
                v3t_scommitted(s, v);
                if ndr_put(v3t_shs(s), v) != NdrErr.Ok {
                    return 1;
                }
            }
            u = v3t_sv_next(u);
            j = j + 1;
        }
        i = i + 1;
    }
    return 0;
}

// The root worker's trie emptied and every nonzero cell of the table (at
// its newest) sent to it. 0, or 1 when the worker refused one.
fn d3n_reseed() -> u64 {
    d3n_mig_wait();
    if ndr_wipe() != NdrErr.Ok {
        return 1;
    }
    let hs = bufaddr(d3n_hs);
    let v = bufaddr(d3n_v);
    let i = 0;
    let nc = ndb_nc();
    while i < nc && i < NDB_NC fuel 16777216 {
        if ndb_cell_at(i, NDB_NOW, hs, v) == 1 && v3t_zero(v) == 0 {
            if ndr_put(hs, v) != NdrErr.Ok {
                return 1;
            }
        }
        i = i + 1;
    }
    d3n_n_reseed = wadd(d3n_n_reseed, 1);
    return 0;
}
var d3n_n_reseed: u64;              // d3n_reseed runs (an undone destroy of the owner at an r3 restart)

// After the stager's open: NDB needs it (its writes are the stager's). 0,
// or 77 (the caller stops the store).
fn d3n_check() -> u64 {
    if d3n_mode == D3Ndb.On && d3x_on != D3xRole.Leader {
        flush();
        d3_say(bufaddr(d3n_m_req), 96);
        put(10);
        flush();
        return 77;
    }
    return 0;
}


// An undone wipe's rebuild (node/state_disk3_r3.tl d3s_rebuild,
// node/state_disk3_xe.tl d3e_rebuild) of the owner: its finalized slots
// streamed from the table (the stager's at the committed head: the caller
// synced it), not from v2's pages, which no longer hold them.
@span(hk, 32) fn d3n_rebuild(p: R3Prod, hk: u64) -> u64 {
    d3n_mig_wait();
    let hs = bufaddr(d3n_hs);
    let v = bufaddr(d3n_v);
    let i = 0;
    let nc = ndb_nc();
    while i < nc && i < NDB_NC fuel 16777216 {
        if ndb_cell_at(i, NDB_NOW, hs, v) == 1 {
            d3s_r3slot(p, hk, hs, v);
        }
        i = i + 1;
    }
    return 0;
}


// --- the dump for xe's arenas, and x3's clean-ring token -------------------------

// store/ndb_r3.tl's dump seams, in the relay: the table's applied epoch;
// the ring pointer (slot 3's value) at epoch e (all ones: its version
// gone); ring index i's tuple at e into t (0 i + 1 | 32 h = ring[i] | 64
// seen[h]): 0, or 2 when a version it needs is gone.
@total fn ndb_dump_epoch() -> u64 {
    return ndb_epoch();
}

var d3n_draw: [u8; 32];
var d3n_dhk: [u8; 32];
var d3n_dv: [u8; 32];
fn ndb_dump_ptr(e: u64) -> u64 {
    let raw = bufaddr(d3n_draw);
    v3t_z32(raw, 32, 0);
    d3h_put64be(mpt_sl(raw, 32, 24, 8), 3);
    st_keccak256(raw, 32, bufaddr(d3n_dhk));
    if ndb_get_at(bufaddr(d3n_dhk), e, bufaddr(d3n_dv)) >= 2 {
        return 18446744073709551615;
    }
    let p = d3h_be64(bufaddr(d3n_dv));
    if p >= D3H_CAP {
        return 0;
    }
    return p;
}

@span(t, 96) fn ndb_dump_one(i0: u64, e: u64, t: u64) -> u64 {
    let i = i0 % D3H_CAP;
    pf_zero(t, 96);
    pf_w64(t, 96, 0, wadd(i, 1));
    let raw = bufaddr(d3n_draw);
    let hk = bufaddr(d3n_dhk);
    let h = mpt_sl(t, 96, 32, 32);
    d3h_rslot(i, raw);
    st_keccak256(raw, 32, hk);
    if ndb_get_at(hk, e, h) >= 2 {
        return 2;
    }
    if v3t_zero(h) == 1 {
        return 0;
    }
    d3h_sslot(h, raw);
    st_keccak256(raw, 32, hk);
    if ndb_get_at(hk, e, mpt_sl(t, 96, 64, 32)) >= 2 {
        return 2;
    }
    return 0;
}

// x3's clean-ring token under NDB (xe/xe_nst_d3.tl xn_gnm; the d3h
// builder's check, node/state_disk3_hot.tl d3h_tokchk, over the table): at
// the open, every nonzero slot of the precompile is a ring slot, the seen
// slot of a hash the ring holds, or the pointer (counted: the ring's
// nonzero slots, their hashes' nonzero seen slots and the pointer equal
// the table's nonzero keys). 2D nonces, or a seen entry no ring slot
// holds, leave it unminted (their slots then go to the table one by one).
machine D3nTok {
    No, Held;
    * -> No;
    * -> Held;
}
var d3n_tok: D3nTok;
var d3n_m_tok: [u8; 48] = "state_disk3: ndb clean-ring token ";

fn d3n_tokchk() -> u64 {
    d3n_tok = D3nTok.No;
    let raw = bufaddr(d3n_draw);
    let hk = bufaddr(d3n_dhk);
    let v = bufaddr(d3n_dv);
    let h = bufaddr(d3n_v);
    let c = 0;
    let i = 0;
    while i < D3H_CAP fuel D3H_CAP {
        d3h_rslot(i, raw);
        st_keccak256(raw, 32, hk);
        ndb_get(hk, h);
        if v3t_zero(h) == 0 {
            c = wadd(c, 1);
            d3h_sslot(h, raw);
            st_keccak256(raw, 32, hk);
            ndb_get(hk, v);
            if v3t_zero(v) == 0 {
                c = wadd(c, 1);
            }
        }
        i = i + 1;
    }
    v3t_z32(raw, 32, 0);
    d3h_put64be(mpt_sl(raw, 32, 24, 8), 3);
    st_keccak256(raw, 32, hk);
    ndb_get(hk, v);
    if v3t_zero(v) == 0 {
        c = wadd(c, 1);
    }
    if c == ndb_nonzero() {
        d3n_tok = D3nTok.Held;
        ndb_tok_set(1);
    }
    d3n_say(bufaddr(d3n_m_tok), 48, c);
    return 0;
}

// 1 once the clean-ring token was minted (checked in background by the stager).
@total fn d3n_tokh() -> u64 {
    if d3n_mode == D3Ndb.On && (d3n_tok == D3nTok.Held || ndb_tok() == 1) {
        return 1;
    }
    return 0;
}

// --- the stager ------------------------------------------------------------------

// An entry begins (d3x_apply, before its ops): its epoch.
fn d3n_begin(ep: u64) -> u64 {
    if d3n_mode != D3Ndb.On {
        return 0;
    }
    d3n_ep = wadd(ep, d3n_eoff);
    d3n_dirty = 0;
    d3n_wiped = 0;
    ndbw_begin();
    // the WAL's live records start at the newest durable checkpoint's
    ndbw_at(ndbw_stat(0), ndbw_stat(1), v2_sb_ndb(3), v2_sb_ndb(4));
    return 0;
}

// A staged slot (the stager's ops, xe's ring): the owner's to the table
// and the block's record, any other to v2.
@span(addr, 20, hk, 32, slot, 32, hs, 32, val, 32) fn d3n_slot(addr: u64, hk: u64, slot: u64, hs: u64, val: u64) -> u64 {
    if d3n_ishk(hk) == 0 {
        return v2_put_slot_hh(addr, hk, slot, hs, val);
    }
    let rc = ndb_put(hs, val, d3n_ep);
    if rc != 0 {
        d3n_say(bufaddr(d3n_m_wal), 48, rc);
        return 70 + rc;
    }
    if ndbw_op(hs, val) != 0 {
        d3n_say(bufaddr(d3n_m_wal), 48, 3);
        return 73;
    }
    d3n_dirty = wadd(d3n_dirty, 1);
    return 0;
}

// A staged destroy: the owner's storage wiped in the table too.
@span(addr, 20, hk, 32) fn d3n_del(addr: u64, hk: u64) -> u64 {
    if d3n_ishk(hk) == 1 {
        let rc = ndb_wipe(d3n_ep);
        if rc != 0 {
            return 70 + rc;
        }
        d3n_wiped = 1;
        d3n_dirty = wadd(d3n_dirty, 1);
    }
    return v2_del_account_h(addr, hk);
}

// Before v2's finalization of block (srs: r3's storage roots for it, srn
// bytes): the block's record appended and synced, the table's block
// published, the cells it makes due removed (ndb_reap), and v2 told the
// account's storage root when the block changed it. 0, or nonzero on a
// failed or refused WAL write (the caller stops the store).
@span(srs, srn) fn d3n_finish(block: u64, srs: u64, srn: u64) -> u64 {
    if d3n_mode != D3Ndb.On {
        return 0;
    }
    ndb_root_of(bufaddr(d3n_root));
    // r3's record of the owner for this block (exists 1, or 0: destroyed and
    // not made again), when the block changed it
    let ex = 2;
    let k = 0;
    let n = srn / V2G_SRE;
    while k < n && k < V2G_SRCAP fuel V2G_SRCAP {
        let o = wmul(k, V2G_SRE);
        if wadd(o, 72) <= srn && pf_cmp(mpt_sl(srs, srn, o, 32), bufaddr(d3n_hk)) == 1 {
            rlp_copy_from(bufaddr(d3n_root), 32, 0, srs, srn, wadd(o, 32), 32);
            ex = pf_r64(srs, srn, wadd(o, 64));
        }
        k = k + 1;
    }
    if ex == 0 {
        rlp_copy_from(bufaddr(d3n_root), 32, 0, bufaddr(v2_eroot), 32, 0, 32);
    }
    let rc = ndbw_log(block, d3n_ep, d3n_wiped, bufaddr(d3n_root));
    if rc != 0 {
        d3n_say(bufaddr(d3n_m_wal), 48, rc);
        return 74 + rc;
    }
    let pr = ndb_publish(d3n_ep, block, bufaddr(d3n_root));
    if pr != 0 {
        d3n_say(bufaddr(d3n_m_wal), 48, 70 + pr);
        return 70 + pr;
    }
    // the cells zeroed NDB_R epochs ago removed (readers that old are refused)
    let rr = ndb_reap(d3n_ep);
    if rr != 0 {
        d3n_say(bufaddr(d3n_m_wal), 48, 70 + rr);
        return 70 + rr;
    }
    let i = block & (D3N_BR - 1);
    d3n_bb[i] = block;
    d3n_be[i] = d3n_ep;
    d3n_bs[i] = ndbw_stat(0);
    d3n_bo[i] = ndbw_stat(1);
    d3n_bsm[i] = ndbw_stat(3);
    rlp_copy_from(bufaddr(d3n_br), 32768, 32 * i, bufaddr(d3n_root), 32, 0, 32);
    if ex == 1 {
        return v2_xown_stage(bufaddr(d3h_naddr), bufaddr(d3n_hk), bufaddr(d3n_root));
    }
    return 0;
}

// --- the merge child ---------------------------------------------------------------

// store/v2_merge.tl's seams in a merge of block m. A forked merge child
// calls ndb_ck_start at its start: the checkpoint of block m when one is
// due (v2's generation the merge flips to a multiple of d3n_ck, or the
// WAL's live records past half the ring), written while the table is
// within NDB_R epochs of m. Every flip calls ndb_ck_merge: an in-line
// merge (the stager's own, the table still: nothing writes it meanwhile)
// writes the due checkpoint there; then the superblock is told of the one
// written. 0 (none due, or none made because the table moved under the
// scan: the superblock keeps the last one), or 1 when its write failed
// (the merge fails, the superblock is not flipped).
machine D3nCk {
    No, Tried;
    * -> No;
    * -> Tried;
}
var d3n_cktry: D3nCk;               // this merge's checkpoint decided (ndb_ck_start ran)
var d3n_ckfail: D3nCk;              // Tried: its write failed
var d3n_ckb: u64;                   // its checkpoint: its block + 1 (0: none)
var d3n_ckg: u64;
var d3n_n_ck: u64;                  // checkpoints written (stats)
fn ndb_ck_start(m: u64) -> u64 {
    d3n_ckb = 0;
    d3n_cktry = D3nCk.Tried;
    d3n_ckfail = D3nCk.No;
    if d3n_mode != D3Ndb.On {
        return 0;
    }
    let i = m & (D3N_BR - 1);
    if d3n_bb[i] != m {
        return 0;
    }
    let gen = wadd(v2_sb_ndb(0), 1);
    let used = wsub(ndbw_stat(1), v2_sb_ndb(4));
    if ndbw_stat(1) < v2_sb_ndb(4) {
        used = ndbw_ringb();
    }
    let ck = d3n_ck;
    if ck == 0 {
        ck = 1;
    }
    if (wadd(v2_gen, 1) % ck) != 0 && used < ndbw_ringb() / 2 {
        return 0;
    }
    let r = mpt_sl(bufaddr(d3n_br), 32768, 32 * i, 32);
    let named = m;
    if d3n_can == 1 {
        named = wadd(m, 1);
    }
    // reaps wait while the scan runs (store/ndb.tl ndb_scan_set); one that
    // moved cells anyway fails it (2: no checkpoint this generation)
    ndb_scan_set(r3s_now());
    let rc = ndbc_write(1 + (gen & 1), gen, named, d3n_be[i], r, d3n_bs[i], d3n_bo[i], d3n_bsm[i]);
    ndb_scan_set(0);
    if rc == 0 {
        d3n_ckb = wadd(m, 1);
        d3n_ckg = gen;
        d3n_n_ck = wadd(d3n_n_ck, 1);
    } else if rc == 1 {
        d3n_ckfail = D3nCk.Tried;
    }
    return 0;
}

fn ndb_ck_merge(m: u64) -> u64 {
    if d3n_mode != D3Ndb.On {
        return 0;
    }
    if d3n_cktry != D3nCk.Tried {
        // an in-line merge: its checkpoint here
        ndb_ck_start(m);
    }
    d3n_cktry = D3nCk.No;
    if d3n_ckfail == D3nCk.Tried {
        d3n_ckfail = D3nCk.No;
        return 1;
    }
    if d3n_ckb != wadd(m, 1) {
        return 0;
    }
    let i = m & (D3N_BR - 1);
    if d3n_bb[i] != m {
        return 0;
    }
    v2_sb_ndb_set(d3n_ckg, m, mpt_sl(bufaddr(d3n_br), 32768, 32 * i, 32), d3n_bs[i], d3n_bo[i]);
    return 0;
}

// --- the misses ----------------------------------------------------------------------

// whether d3n_hkb holds the last miss's hashed key
machine D3nHk {
    No, Yes;
    * -> No;
    * -> Yes;
}
var d3n_hkv: D3nHk;
var d3n_hkb: [u8; 32];
var d3n_raw: [u8; 32];
var d3n_n_miss: u64;

// The owner's miss of slot32 (d3_slot): its finalized value into out32,
// the hashed key kept for the fill (d3n_hk_of).
@span(slot32, 32, out32, 32) fn d3n_miss(slot32: u64, out32: u64) -> u64 {
    let hk = bufaddr(d3n_hkb);
    if st_hk_take(slot32, hk) == 0 {
        st_keccak256(slot32, 32, hk);
    }
    rlp_copy_from(bufaddr(d3n_raw), 32, 0, slot32, 32, 0, 32);
    d3n_hkv = D3nHk.Yes;
    d3n_n_miss = wadd(d3n_n_miss, 1);
    if ndb_mig() != 0 {
        v2_slot(bufaddr(d3h_naddr), slot32, out32);
        return 0;
    }
    ndb_get(hk, out32);
    return 0;
}

// 1 when the last miss's hashed key is slot32's (the fill caches it).
@span(slot32, 32) fn d3n_hk_of(slot32: u64) -> u64 {
    if d3n_hkv == D3nHk.Yes && pf_cmp(slot32, bufaddr(d3n_raw)) == 1 {
        return 1;
    }
    return 0;
}

@span(return, 32) fn d3n_hkbuf() -> u64 {
    return bufaddr(d3n_hkb);
}

// A forked reader's miss of the owner's slot32 at epoch ev: 1 with its
// value in out32, 2 when the version it needs is gone (pin newer).
@span(slot32, 32, out32, 32) fn d3n_rd(slot32: u64, out32: u64, ev: u64) -> u64 {
    if ndb_mig() != 0 {
        v2_slot(bufaddr(d3h_naddr), slot32, out32);
        return 1;
    }
    let hk = bufaddr(d3n_hkb);
    st_keccak256(slot32, 32, hk);
    let r = ndb_get_at(hk, wadd(ev, d3n_eoff), out32);
    if r == 2 {
        return 2;
    }
    return 1;
}

// The owner's has_storage: 1 when its finalized storage holds a nonzero
// value.
fn d3n_stored() -> u64 {
    if ndb_nonzero() > 0 {
        return 1;
    }
    return 0;
}
