// state_disk2_pipe.tl: STATE_FILES=disk2's store side of the pipelined
// node (prefix sd2p_; the pp_st_* interface of the W3 design: block N + 1
// executes over N's state while N's root is made in the sealer process,
// node/sealer2.tl). On with TL_PIPE=1, read once at the store's open
// (state_disk2.tl sb_store_load); off, pp_st_defer refuses every block and
// the caller roots as before.
//
//   pp_st_defer(block)   node/state_disk2.tl: with block open (state.tl's
//                        st_in_block, st_number == block), where build mode
//                        would ask for its root, before ovl_seal: its
//                        listed records staged and kept as the store's
//                        waiting layer (store/v2_wal.tl v2_keep_defer), the
//                        sealer asked for its root; 0, or nonzero when it
//                        is not deferred (nothing changed: root it with
//                        state_root as before)
//   pp_st_ready(block)   1 when pp_st_attach(block) would not wait for the
//                        sealer (its root exported, or the sealer is gone
//                        and the node roots it itself), else 0
//   pp_st_attach(block, out32)
//                        the waiting layer given the sealer's root
//                        (v2_keep_attach), waiting for it while the sealer
//                        works; refused or lost, rooted here over the kept
//                        chain below it (v2_root_waiting) and attached the
//                        same way. The root at out32: 0, or 9 when block is
//                        not the deferred one or its layer was dropped
//                        before its root was known
//   pp_st_drop(block)    node/state_disk2.tl: block's kept layer (and any
//                        kept above it) popped, its records listed again
//
// The store needs the root of the waiting layer before it roots anything
// else, finalizes it, or drops every kept layer (a finalization from
// staging): state_disk2.tl calls sd2p_settle there, which attaches it
// (waiting for the sealer), so a root asked for out of turn is slower,
// never wrong, and pp_st_attach later returns the root it kept.
//
// Checked.

const SD2P_WAIT = 30000000000;    // ns a root wait gives a live sealer before it is lost

var sd2p_on: u64;                 // 1: TL_PIPE=1 at the store's open
var sd2p_arm: u64;                // 1: the next keep (sealer2.tl sl2_keep) is pp_st_defer's
var sd2p_blk: u64;                // the deferred block + 1 (0: none)
var sd2p_have: u64;               // 1: its root is at sd2p_root
var sd2p_root: [u8; 32];
var sd2p_posted: u64;             // 1: its root was asked of the sealer (ring entry sd2p_i, half sd2p_h)
var sd2p_i: u64;
var sd2p_h: u64;
var sd2p_key: [u8; 16] = "TL_PIPE=";
// counters
var sd2p_defers: u64;
var sd2p_sealed: u64;             // roots attached from the sealer's export
var sd2p_selfs: u64;              // roots made here instead
var sd2p_settles: u64;            // attached early (a root, a finalization)
var sd2p_drops: u64;
var sd2p_waitns: u64;             // ns pp_st_attach waited for the sealer
var sd2p_waits: u64;              // attaches that waited

// 1 when the environment holds TL_PIPE=1.
fn sd2p_env() -> u64 {
    let n = v2r_env_read();
    if n > V2R_ENVB {
        return 0;
    }
    let i = 0;
    let prev = 0;
    while i < n && i < V2R_ENVB fuel 131073 {
        if prev == 0 && wadd(i, 9) <= n && i < V2R_ENVB - 9 {
            let ok = 1;
            let k = 0;
            while k < 8 && ok == 1 fuel 9 {
                if v2r_envb[i + k] != sd2p_key[k] {
                    ok = 0;
                }
                k = k + 1;
            }
            if ok == 1 && v2r_envb[i + 8] == '1' && (wadd(i, 9) == n || v2r_envb[i + 9] == 0) {
                return 1;
            }
        }
        prev = v2r_envb[i];
        i = i + 1;
    }
    return 0;
}

// At the store's open, before sealer2.tl's sl2_open: the switch read, any
// sealer of the store before stopped, nothing deferred.
fn sd2p_open() -> u64 {
    sd2p_on = sd2p_env();
    sl2_stop();
    sd2p_arm = 0;
    sd2p_blk = 0;
    sd2p_have = 0;
    sd2p_posted = 0;
    return 0;
}

// 1 when the pipeline is on and this process is the node.
fn sd2p_active() -> u64 {
    if sd2p_on == 1 && sl2_c != 0 && v2r_getpid() == sd2_pid {
        return 1;
    }
    return 0;
}

// pp_st_defer's checks before it stages anything: 1 when block may be kept
// before its root (the pipeline on, no layer waiting, a sealer holding what
// the node holds, forked now if needed), else 0.
fn sd2p_can() -> u64 {
    if sd2p_active() == 0 || v2_keep_waiting() == 1 || sd2p_arm == 1 {
        return 0;
    }
    return sl2_ready();
}

// Around pp_st_defer's keep (state_disk2.tl sd2_keep_staged): sl2_keep
// keeps the batch before its root when armed.
@total fn sd2p_arm_keep() -> u64 {
    sd2p_arm = 1;
    return 0;
}

@total fn sd2p_disarm() -> u64 {
    sd2p_arm = 0;
    return 0;
}

// sealer2.tl sl2_keep while armed: block's staged batch kept as the waiting
// layer and its root asked of the sealer (kind 5: the layer's id). 0, or
// v2_keep_defer's code (nothing kept).
fn sd2p_keep(block: u64) -> u64 {
    sd2p_arm = 0;
    let rc = v2_keep_defer(block);
    if rc != 0 {
        return rc;
    }
    let n = v2l_count();
    if n == 0 {
        exit(V2R_HALT);
    }
    let id = v2l_id(n - 1);
    sd2p_blk = wadd(block, 1);
    sd2p_have = 0;
    sd2p_posted = 0;
    sd2p_h = 1 - (sd2p_h % 2);
    let i = sl2_cg(0);
    if sl2_put(5, block, sd2p_h, id) == 1 {
        sd2p_posted = 1;
        sd2p_i = i;
        // the sealer keeps it too (sl2_do_kept)
        sl2_k = v2u_stat(0);
    } else {
        sl2_stale = 1;
    }
    sd2p_defers = wadd(sd2p_defers, 1);
    return 0;
}

// The sealer's answer to entry i: its export's bytes, or 0 when it is gone
// (or past SD2P_WAIT).
fn sd2p_wait(i: u64) -> u64 {
    let t0 = v2r_ns();
    let it = 0;
    let waited = 0;
    while sl2_cg(16) != wadd(i, 1) && it < 1099511627776 fuel 1099511627776 {
        it = it + 1;
        waited = 1;
        if it % 256 == 0 {
            if v2l_alive(sl2_pid) == 0 || wsub(v2r_ns(), t0) > SD2P_WAIT {
                return 0;
            }
            if it > 4096 {
                v2wd_nap(20);
            }
        }
    }
    if waited == 1 {
        sd2p_waits = wadd(sd2p_waits, 1);
        sd2p_waitns = wadd(sd2p_waitns, wsub(v2r_ns(), t0));
    }
    return sl2_cg(24);
}

// The waiting layer (the deferred block's) given its root now: the
// sealer's export, else one made here (the sealer then stopped: its tries
// are not the node's any more). Halts when neither attaches: a layer with
// no root would be finalized from staging later with a root nobody made.
fn sd2p_attach_now() -> u64 {
    if sd2p_blk == 0 || v2_keep_waiting() == 0 {
        return 0;
    }
    let block = sd2p_blk - 1;
    let r = bufaddr(sd2p_root);
    let ok = 0;
    if sd2p_posted == 1 && sl2_pid != 0 {
        let n = sd2p_wait(sd2p_i);
        if n != 0 && v2_seg_root(sd2p_h, r) == 0 && v2_keep_attach(block, sd2p_h) == 0 {
            ok = 1;
            sd2p_sealed = wadd(sd2p_sealed, 1);
        }
    }
    if ok == 0 {
        // refused or lost: no sealer writes a half from now on
        sl2_stop();
        sl2_stale = 1;
        let h = 1 - (sd2p_h % 2);
        if v2_root_waiting(block, h, r) != 0 || v2_keep_attach(block, h) != 0 {
            exit(V2R_HALT);
        }
        sd2p_selfs = wadd(sd2p_selfs, 1);
    }
    sd2p_posted = 0;
    sd2p_have = 1;
    return 0;
}

// state_disk2.tl, before a root, a finalization of the waiting layer or a
// drop of every kept layer: the waiting layer attached first.
fn sd2p_settle() -> u64 {
    if sd2p_active() == 0 || v2_keep_waiting() == 0 {
        return 0;
    }
    sd2p_settles = wadd(sd2p_settles, 1);
    return sd2p_attach_now();
}

// state_disk2.tl pp_st_drop: block's layer popped (or gone already).
@total fn sd2p_dropped(block: u64) -> u64 {
    if sd2p_blk == wadd(block, 1) {
        sd2p_blk = 0;
        sd2p_have = 0;
        sd2p_posted = 0;
        sd2p_drops = wadd(sd2p_drops, 1);
    }
    return 0;
}

// 1 when the deferred block's root is known and is the 32 bytes at r.
@span(r, 32) fn sd2p_root_is(r: u64) -> u64 {
    if sd2p_blk == 0 || sd2p_have == 0 {
        return 0;
    }
    if v2_eq32(r, bufaddr(sd2p_root)) == 1 {
        return 1;
    }
    return 0;
}

@total fn sd2p_have_root() -> u64 {
    return sd2p_have;
}

// The deferred block + 1 (0: none), for state_disk2.tl.
@total fn sd2p_block() -> u64 {
    return sd2p_blk;
}

@total fn pp_st_on() -> u64 {
    return sd2p_on;
}

fn pp_st_ready(block: u64) -> u64 {
    if sd2p_blk != wadd(block, 1) {
        return 0;
    }
    if sd2p_have == 1 || sd2p_posted == 0 || sl2_pid == 0 {
        return 1;
    }
    if sl2_cg(16) == wadd(sd2p_i, 1) || v2l_alive(sl2_pid) == 0 {
        return 1;
    }
    return 0;
}

@span(out32, 32) fn pp_st_attach(block: u64, out32: u64) -> u64 {
    if sd2p_active() == 0 || sd2p_blk != wadd(block, 1) {
        return 9;
    }
    if sd2p_have == 0 {
        if v2_keep_waiting() == 0 || v2_keep_waiting_block() != block {
            // dropped before its root was known (a reopen)
            return 9;
        }
        sd2p_attach_now();
    }
    rlp_copy_from(out32, 32, 0, bufaddr(sd2p_root), 32, 0, 32);
    sd2p_line(block);
    return 0;
}

// Counters: 0 blocks deferred, 1 roots from the sealer, 2 roots made here,
// 3 attached early, 4 dropped, 5 attaches that waited, 6 ns they waited.
@total fn sd2p_stat(i: u64) -> u64 {
    if i == 0 {
        return sd2p_defers;
    }
    if i == 1 {
        return sd2p_sealed;
    }
    if i == 2 {
        return sd2p_selfs;
    }
    if i == 3 {
        return sd2p_settles;
    }
    if i == 4 {
        return sd2p_drops;
    }
    if i == 5 {
        return sd2p_waits;
    }
    return sd2p_waitns;
}

// The node's line after each pp_st_attach (running totals):
//   PS <block> <deferred> <sealer roots> <roots made here> <attached early>
//      <dropped> <attaches that waited> <us waited> <finalized from a kept
//      layer> <kept layers dropped> <re-keeps> <root-ahead rounds>
// so a pipelined run's log shows whose roots it attached, how long the node
// waited for them, that finalizations came from kept layers, and that the
// node planned no root-ahead (its roots are the sealer's, sealer2.tl).
fn sd2p_line(block: u64) -> u64 {
    put('P');
    put('S');
    put(' ');
    put_num(block);
    let i = 0;
    while i < 6 fuel 6 {
        put(' ');
        put_num(sd2p_stat(i));
        i = i + 1;
    }
    put(' ');
    put_num(sd2p_waitns / 1000);
    put(' ');
    put_num(sd2_kfast);
    put(' ');
    put_num(sd2_kfall);
    put(' ');
    put_num(sd2_rekeeps);
    put(' ');
    put_num(v2r_ahrounds);
    put(10);
    return 0;
}
