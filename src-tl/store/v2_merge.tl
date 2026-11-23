// v2_merge.tl: datadir v2's merger (docs/DISK_NODE.md 7, M2), prefix v2m_.
// The delta layers (store/v2_delta.tl), collapsed into one staged batch
// (a key written in many blocks is written once), become pages copy-on-write
// as store/v2.tl's commit makes them; then the pages are fsynced and the
// superblock flips to the new index, naming the WAL position after the
// last merged block (store/v2_wal.tl). Typed by the Merge session, so a
// flip before the pages' sync or a merge applied twice does not compile.
//
// The tries were promoted, deepened or dropped when each block was applied
// (v2_wal.tl v2b_apply), so the merge writes pages, TT pages, index chunks
// and the meta chain only. Its root over the pages and the collapsed batch
// must be the newest layer's: a merge that would make another state halts.

session Merge {
    -> Planned by v2m_plan;
    Planned -> Written by v2m_write;
    Planned -> by v2m_cancel;
    Written -> Synced by v2m_sync;
    Synced -> Flipped by v2m_flip;
    Flipped -> by v2m_done;
}

var v2m_rc: u64;
var v2m_merges: u64;
var v2m_root: [u8; 32];
var v2m_tmp: [u8; 136];

// Every layer staged as one batch over the pages (the overlay off), and
// its root checked against the committed one.
fn v2m_plan() -> Planned {
    if v2_isopen == 0 {
        v2m_rc = 12;
        return 0;
    }
    if v2_nsa != 0 || v2_nss != 0 || v2_ncs != 0 {
        v2m_rc = 6;
        return 0;
    }
    v2l_off = 1;
    let n = v2l_count();
    let l = 0;
    while l < n && l < V2L_LCAP fuel V2L_LCAP {
        let na = v2l_na(l);
        let a = 0;
        while a < na && a < V2_SACAP fuel V2_SACAP {
            let e = v2l_ae(l, a);
            let op = pf_r64(e, V2L_AE, 208);
            let addr = mpt_sl(e, V2L_AE, 176, 20);
            if (op & V2_OP_WIPE) != 0 {
                if v2_del_account(addr) != 0 {
                    v2m_rc = 9;
                    return 0;
                }
            }
            if (op & V2_OP_PUT) != 0 {
                let o = bufaddr(v2m_tmp);
                v2_ar_out(mpt_sl(e, V2L_AE, 0, PF_AR), o);
                if v2_put_account(addr, load64(o), mpt_sl(o, 136, 8, 32), mpt_sl(o, 136, 40, 32), mpt_sl(o, 136, 104, 32)) != 0 {
                    v2m_rc = 9;
                    return 0;
                }
            } else if v2_sa_get(addr) == V2_NONE {
                v2m_rc = 9;
                return 0;
            }
            a = a + 1;
        }
        let ns = v2l_ns(l);
        let s = 0;
        while s < ns && s < V2_SSCAP fuel V2_SSCAP {
            let r = v2l_se(l, s);
            let ai = v2_sa_find(r);
            if ai == V2_NONE {
                return v2_halt(V2_HALT + 22);
            }
            if v2_put_slot_h(ai, mpt_sl(r, V2_SSE, 32, 32), mpt_sl(r, V2_SSE, 96, 32), mpt_sl(r, V2_SSE, 64, 32)) != 0 {
                v2m_rc = 9;
                return 0;
            }
            s = s + 1;
        }
        let nc = v2l_nc(l);
        let c = 0;
        while c < nc && c < V2_CSCAP fuel V2_CSCAP {
            let ce = v2l_ce(l, c);
            let len = pf_r64(ce, V2L_CE, 32);
            if v2_put_code(ce, v2l_at(pf_r64(ce, V2L_CE, 40), len), len) != 0 {
                v2m_rc = 9;
                return 0;
            }
            c = c + 1;
        }
        l = l + 1;
    }
    let rc = v2_root_pending(bufaddr(v2m_root));
    if rc != 0 {
        v2m_rc = rc;
        return 0;
    }
    if v2_eq32(bufaddr(v2m_root), bufaddr(v2_root_c)) == 0 {
        // the layers do not make the committed state: never write it
        flush();
        return v2_halt(V2_HALT + 23);
    }
    return 1;
}

fn v2m_cancel(p: Planned) -> u64 {
    v2_abort();
    v2l_off = 0;
    return 0;
}

// The batch as pages, TT pages, index chunks and the meta chain (not yet
// durable).
fn v2m_write(p: Planned) -> Written {
    let rc = v2_commit_data(0);
    if rc != 0 {
        v2m_rc = rc;
        return 0;
    }
    v2_meta_build();
    v2_meta_write();
    return 1;
}

fn v2m_sync(w: Written) -> Synced {
    if v2_canary != 1 && v2w_canary != 4 {
        if v2d_sync() != 0 {
            return v2_halt(78);
        }
    }
    return 1;
}

// The other superblock, naming the new index and the WAL after the merged
// blocks, durable.
fn v2m_flip(s: Synced) -> Flipped {
    if v2w_canary != 3 {
        v2_wal_lw = v2w_pos;
        v2_wal_seq = v2w_seq;
    }
    let g = wadd(v2_gen, 1);
    v2_sb_write(g);
    if v2d_sync() != 0 {
        return v2_halt(78);
    }
    v2_gen = g;
    return 1;
}

// The pages the old superblock named free, the batch and the layers gone.
fn v2m_done(f: Flipped) -> u64 {
    v2_free_pending();
    v2_nbkt = 0;
    v2_pending = 0;
    v2_abort();
    v2l_reset();
    v2m_merges = wadd(v2m_merges, 1);
    return 0;
}

// Every layer merged into pages: 0, 6 (writes staged), 9, 12, or a
// commit's code.
fn v2m_merge() -> u64 {
    if v2l_count() == 0 {
        return 0;
    }
    let p = v2m_plan();
    if p == 0 {
        v2_abort();
        v2l_off = 0;
        return v2m_rc;
    }
    let w = v2m_write(p);
    if w == 0 {
        v2_abort();
        v2l_off = 0;
        return v2m_rc;
    }
    let s = v2m_sync(w);
    if s == 0 {
        return 2;
    }
    let f = v2m_flip(s);
    if f == 0 {
        return 2;
    }
    return v2m_done(f);
}
