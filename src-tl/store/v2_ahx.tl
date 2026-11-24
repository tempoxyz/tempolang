// v2_ahx.tl: root-ahead's planner process (store/v2_root.tl v2r_ahx,
// docs/DISK_NODE.md 9.7), in the builds that hold store/v2_merge.tl's
// reader slots: the planner's loop and the node's forks of it.
//
// Checked.

// In the planner forked from the node over reader slot slot (held): the
// node's workers are its own until it syncs.
fn v2r_x_planner(slot: u64) -> u64 {
    v2r_ahx = 2;
    v2r_xborrow = 1;
    v2r_xslot = slot;
    v2r_owner = v2r_getpid();
    v2r_ahpid = v2r_owner;
    v2r_xview = 0;
    v2r_xvseq = 0;
    v2r_xgen = v2_gen;
    v2r_ahepok = 0;
    return 0;
}

// The planner: the published view's layers (n, fin finalized) as its own,
// as store/v2_delta.tl's v2l_view_set takes them, but a view that only
// adds layers above the ones held adds them to the union, so a block
// costs its own layer rather than a rebuild of every live one's. 0, or 1.
fn v2r_x_view_set(n: u64, fin: u64) -> u64 {
    if n > V2L_LCAP || fin > n {
        return 1;
    }
    let m = v2l_n;
    let same = 1;
    if m > n || v2lu_stale == 1 {
        same = 0;
    }
    let l = 0;
    while l < m && l < V2L_LCAP && same == 1 fuel V2L_LCAP {
        if v2l_id(l) != v2l_cr(V2L_IDS + 8 * l) {
            same = 0;
        }
        l = l + 1;
    }
    if same == 0 {
        return v2l_view_set(n, fin);
    }
    let k = m;
    while k < n && k < V2L_LCAP fuel V2L_LCAP {
        v2l_set_id(k, v2l_cr(V2L_IDS + 8 * k));
        k = k + 1;
    }
    v2l_n = n;
    v2l_fin = fin;
    v2l_off = 0;
    v2l_it_on = 0;
    v2l_ai_on = 0;
    let j = m;
    while j < n && j < V2L_LCAP fuel V2L_LCAP {
        v2lu_add(j);
        j = j + 1;
    }
    v2r_xw(168, wadd(v2r_xg(168), 1));
    return 0;
}

// The planner's view moved to the node's newest, as store/v2_merge.tl's
// v2e_advance moves a reader's, within the generation it was forked at
// (it never loads another's index): its oldest layer and generation
// pinned, then the view's layers taken. 0, or 1 when the published view is
// another generation's or none was taken in V2E_TRIES tries.
fn v2r_x_advance(slot: u64) -> u64 {
    if slot == 0 || slot > V2E_SLOTS {
        return 1;
    }
    let i = slot - 1;
    let me = v2l_getpid();
    let t = 0;
    while t < V2E_TRIES fuel V2E_TRIES {
        t = t + 1;
        let s1 = v2l_view_seq();
        if (s1 & 1) == 0 {
            let g = v2l_view_word(1);
            if g != v2r_xgen {
                return 1;
            }
            let n = v2l_view_word(2);
            let fin = v2l_view_word(3);
            let o = v2l_view_word(6);
            v2l_pin_set(i, wadd(o, 1), me);
            pf_w64(v2e_sp(i), 16, 0, wadd(g, 1));
            if v2r_x_view_set(n, fin) == 0 && v2l_view_seq() == s1 {
                return 0;
            }
        } else {
            v2wd_nap(50);
        }
    }
    return 1;
}

// The planner: a pass the node put (entry e, index idx), planned when its
// view is the node's of that pass and no sync waits on it.
// The planner: a pass not planned, for reason why (0 a sync waits on it,
// 1 another generation, 2 no view taken, 3 its view is not the pass's).
fn v2r_x_skipped(why: u64) -> u64 {
    v2r_xskip = wadd(v2r_xskip, 1);
    v2r_xw(104, v2r_xskip);
    if why < 4 {
        v2r_xw(112 + 8 * why, wadd(v2r_xg(112 + 8 * why), 1));
    }
    return 0;
}

@span(e, V2R_XE) fn v2r_x_pass(e: u64, idx: u64) -> u64 {
    let ask = v2r_xg(16);
    if ask != 0 && ask != v2r_xg(24) && idx < ask {
        // the node waits for its root: what is left is the root's
        return v2r_x_skipped(0);
    }
    if wsub(v2r_xg(0), idx) > V2R_XLAG && v2r_xcoal < V2R_XCOAL {
        // more notes and passes are queued behind it: a later pass plans
        // these notes with them
        v2r_xcoal = v2r_xcoal + 1;
        v2r_xw(176, wadd(v2r_xg(176), 1));
        return 0;
    }
    v2r_xcoal = 0;
    v2r_xep[0] = pf_r64(e, V2R_XE, 16);
    v2r_xep[1] = pf_r64(e, V2R_XE, 24);
    v2r_xep[2] = pf_r64(e, V2R_XE, 32);
    v2r_xep[3] = pf_r64(e, V2R_XE, 40);
    let seq = pf_r64(e, V2R_XE, 48);
    v2r_xview = 0;
    if v2r_xep[0] != v2r_xgen {
        // another generation: its index is not the one forked (the node
        // forks another planner)
        return v2r_x_skipped(1);
    }
    if v2r_xvseq != seq {
        v2r_xw(144, wadd(v2r_xg(144), 1));
        if v2r_x_advance(v2r_xslot) != 0 {
            v2r_xvseq = 0;
            return v2r_x_skipped(2);
        }
        v2r_xvseq = v2l_view_seq();
    }
    if v2r_xvseq != seq || v2_gen != v2r_xgen {
        return v2r_x_skipped(3);
    }
    v2r_xview = 1;
    v2r_xw(96, wadd(v2r_xg(96), 1));
    v2r_ah_go();
    v2r_xw(160, v2r_ahns);
    return 0;
}

// The planner: the entries put since, in order, and a sync answered once
// it took every entry the sync asks for. 1 when it took any, else 0.
fn v2r_x_take() -> u64 {
    let put = v2r_xg(0);
    let taken = v2r_xg(8);
    let n = 0;
    while taken < put && n < 4096 fuel 4096 {
        let e = v2r_xp(taken);
        let kind = pf_r64(e, V2R_XE, 0);
        if kind == 1 {
            v2r_ah_note(pf_r64(e, V2R_XE, 8), mpt_sl(e, V2R_XE, 16, 20), mpt_sl(e, V2R_XE, 48, 32), mpt_sl(e, V2R_XE, 80, 32));
        } else if kind == 2 {
            v2r_x_pass(e, taken);
        } else if kind == 3 {
            v2r_ah_clear();
        }
        taken = wadd(taken, 1);
        n = n + 1;
        if n % 64 == 0 {
            v2r_xw(8, taken);
        }
    }
    v2r_xw(8, taken);
    let ask = v2r_xg(16);
    if ask != 0 && ask != v2r_xg(24) && wadd(taken, 1) >= ask {
        v2r_ah_wait();
        v2r_xw(32, v2r_ahep[0]);
        v2r_xw(40, v2r_ahep[1]);
        v2r_xw(48, v2r_ahep[2]);
        v2r_xw(56, v2r_ahep[3]);
        let ok = 0;
        if v2r_ahepok == 1 && v2r_xview == 1 {
            ok = 1;
        }
        v2r_xw(64, ok);
        v2r_xw(24, ask);
    }
    if n > 0 {
        return 1;
    }
    return 0;
}

// The node, after it kept or finalized a block (its own process): a
// planner forked when none runs over what the node holds now. Its index is the one forked, so it
// plans no pass of another superblock generation (an adopted merge); a
// trie made since (a finalization from staging) it never plans, as tries
// get ids never reused (its jobs' keys are another trie's); so either
// forks another, as do workers started again. Only once the node's
// workers run (it borrows them).
fn v2r_x_tick() -> u64 {
    if v2r_ahx != 1 || v2r_live <= 1 || v2r_live > V2R_WMAX {
        return 0;
    }
    if v2r_getpid() != v2r_ahpid {
        // a forked copy of the node forks none
        return 0;
    }
    if v2r_xpid != 0 && v2r_xg(80) == 0 && v2r_xfgen == v2_gen && v2r_xftm == v2_ntr && v2r_xffk == v2r_forks {
        if v2l_alive(v2r_xpid) == 1 {
            return 0;
        }
    }
    v2r_x_stop();
    v2r_x_reset();
    let slot = v2e_reserve();
    if slot == 0 {
        return 0;
    }
    let me = v2r_getpid();
    let pid = v2r_fork();
    if pid == 0 && v2r_ms[0] == 0 {
        v2r_x_serve(me, slot);
    }
    if pid == 0 {
        v2e_release(slot);
        return 0;
    }
    v2r_xpid = pid;
    v2r_xslotn = slot;
    v2r_xfgen = v2_gen;
    v2r_xftm = v2_ntr;
    v2r_xffk = v2r_forks;
    v2r_xforks = wadd(v2r_xforks, 1);
    v2r_x_started(pid);
    return 1;
}

// The node: its planner stopped and reaped, its slot given back.
fn v2r_x_stop() -> u64 {
    if v2r_xpid != 0 {
        v2r_reap(v2r_xpid);
        v2r_xpid = 0;
    }
    if v2r_xslotn != 0 {
        v2e_release(v2r_xslotn);
        v2r_xslotn = 0;
    }
    if v2r_ahx == 1 {
        v2r_x_started(0);
    }
    return 0;
}

// The planner process over reader slot slot (never returns): it dies with
// the node.
fn v2r_x_serve(ppid: u64, slot: u64) -> u64 {
    v2r_pdeath(ppid);
    if v2e_hold(slot) == 0 {
        v2r_exit(98);
    }
    v2r_x_planner(slot);
    let idle = 0;
    let it = 0;
    while it < 18446744073709551615 fuel 18446744073709551615 {
        it = it + 1;
        if v2r_x_take() == 1 {
            idle = 0;
        } else {
            if idle < 1024 {
                idle = idle + 1;
            }
            if idle > 64 {
                if v2l_alive(ppid) == 0 {
                    v2r_exit(0);
                }
                v2wd_nap(50);
            }
        }
    }
    v2r_exit(0);
    return 0;
}

