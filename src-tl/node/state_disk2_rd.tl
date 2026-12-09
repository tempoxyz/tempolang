// state_disk2_rd.tl: STATE_FILES=disk2's forked readers (prefix sd2r_),
// docs/DISK_NODE.md 9.5, 9.6. A process forked from the node that reads
// the store and never writes it (the split mempool process, TL_SPLITVAL:
// node/spv.tl sets st_fork_rd 3 in it). node/state_disk2.tl switches it
// to reader mode at its first st_back: it lists nothing, plans no
// root-ahead, and reads the store through the functions below. The node
// reserves its reader slot at open (sd2_rslot, when TL_SPLITVAL=1), so its
// pins hold the pages and the delta layers it is forked with; the reader
// takes the slot and moves its view to the node's newest one
// (store/v2_merge.tl v2e_advance) at its start and at every adoption after
// (a merge the node took over), so the node can free what older views
// held. A read that met a page freed under a race reads again after an
// advance. The view lags the node's by up to a merge: the reader's
// tables hold every key a block wrote since the open (their copy at the
// fork, or a write set the mirror stream replays), so the store is asked
// only for keys no block wrote since, which every view since the open
// holds. Exit 98: no slot, or a read that met a freed page SD2R_TRIES
// times in a row.
//
// Checked: the store reads keep the spans store/v2.tl declares.

@deterministic;

// sd2r_hold: whether sd2r_begin keeps the view (a machine).
enum Sd2rHold {
    Free,
    Held,
}

const SD2R_TRIES = 8;

// This process is the owner, or a forked reader.
machine Sd2rRole {
    Owner, Reader;
    * -> Owner;
    * -> Reader;
}
var sd2r_on: Sd2rRole;                 // 1: this process is a reader
var sd2r_hold: Sd2rHold;               // 1: sd2r_begin keeps the view (a check over several scans that must see one view: node/state_disk3_hot.tl d3h_tokchk); a failed read still moves it (sd2r_retry)
var sd2r_again: u64;              // reads run again after an advance
var sd2r_slot_id: u64;            // the reader slot it holds (v2e_reserve's id + 1)
var sd2r_adopt: u64;              // the node's adoptions at its last advance
// The view moved, or is the one it was forked with (sd2r_keep).
machine Sd2rHeld {
    Moved, Forked;
    * -> Moved;
    * -> Forked;
}
var sd2r_held: Sd2rHeld;               // 1: the view is the one it was forked with (sd2r_keep)
var sd2r_n_keep: u64;             // claims that kept the inherited view
var sd2r_n_unhold: u64;           // and later moved on from it
// counters: advances, ns in them, and of them those a read made (sd2r_begin)
var sd2r_n_adv: u64;
var sd2r_ns_adv: u64;
var sd2r_n_radv: u64;
var sd2r_ns_radv: u64;

@total fn sd2r_is() -> u64 {
    return sd2r_on == Sd2rRole.Reader;
}

@total fn sd2r_agains() -> u64 {
    return sd2r_again;
}

// The view moved to the node's newest: exit 98 when it cannot be.
fn sd2r_advance() -> u64 {
    let t0 = r3s_now();
    sd2r_sxt0 = 0;
    sd2r_adopt = v2e_adoptions();
    if v2e_advance(sd2r_slot_id) != 0 {
        exit(98);
    }
    sd2r_n_adv = wadd(sd2r_n_adv, 1);
    sd2r_ns_adv = wadd(sd2r_ns_adv, wsub(r3s_now(), t0));
    return 0;
}

// The adoptions the view has not followed yet (0: it is current).
fn sd2r_behind() -> u64 {
    if sd2r_on != Sd2rRole.Reader {
        return 0;
    }
    return wsub(v2e_adoptions(), sd2r_adopt);
}

// This process becomes a reader over the slot the node reserved for it.
fn sd2r_start(slot: u64) -> u64 {
    sd2r_on = Sd2rRole.Reader;
    v2_rd_on();
    v2_rd_index_only();
    if slot == 0 || v2e_hold(slot) == 0 {
        exit(98);
    }
    sd2r_slot_id = slot;
    return sd2r_advance();
}

// This process becomes a reader over the slot the node reserved for it,
// keeping the view it was forked with: the node's own reader view (its
// sd2r_* view, as node/state_disk3_stx.tl's validator reads datadir v2),
// whose generation and oldest layer v2e_reserve pinned for the slot
// before the fork, so nothing that view reads is freed while the slot is
// held. Its parsed index, its layers and their union are the node's,
// copied by the fork: the claim loads nothing and searches the union, as
// the node does. 1 kept; 0 when the node was not a reader with a current
// union (the caller takes sd2r_start's newest view instead). The view
// moves on only after sd2r_unhold (a read that needs a newer one).
fn sd2r_keep(slot: u64) -> u64 {
    if sd2r_on != Sd2rRole.Reader || slot == 0 || v2e_rgen != v2_gen || v2lu_is_fresh() == 0 {
        return 0;
    }
    if v2e_hold(slot) == 0 {
        // the slot holds no pin (the node did not reserve it): nothing was
        // taken, so the caller takes the newest view as before
        return 0;
    }
    sd2r_slot_id = slot;
    sd2r_held = Sd2rHeld.Forked;
    sd2r_n_keep = wadd(sd2r_n_keep, 1);
    return 1;
}

// A kept view given up before the view moves on: from here the reader
// keeps no union (store/v2_delta.tl v2l_rd_scan), so the move takes only
// the layers' ids and merges nothing into the copied union (each merge
// rewrites the union's arrays, every page of them copied on write in a
// forked child).
fn sd2r_unhold() -> u64 {
    if sd2r_held == Sd2rHeld.Forked {
        sd2r_held = Sd2rHeld.Moved;
        sd2r_n_unhold = wadd(sd2r_n_unhold, 1);
        v2l_rd_scan();
    }
    return 0;
}

// 1 while the view is the kept one.
@total fn sd2r_kept() -> u64 {
    return sd2r_held == Sd2rHeld.Forked;
}

// Claims that kept their view (0) and of them those that moved on (1).
@total fn sd2r_kstat(i: u64) -> u64 {
    if i == 0 {
        return sd2r_n_keep;
    }
    return sd2r_n_unhold;
}

// Before a read (or an iteration) that may meet a freed page; a reader
// moves its view on once the node adopted a merge since its last move. A
// kept view stays (its pins hold its pages and layers; it moves on after
// sd2r_unhold, or in sd2r_retry should a page still read freed).
fn sd2r_begin() -> u64 {
    if sd2r_on == Sd2rRole.Reader {
        if sd2r_hold == Sd2rHold.Free && v2e_adoptions() != sd2r_adopt && sd2r_held == Sd2rHeld.Moved && sd2r_ready() == 1 {
            let n0 = sd2r_ns_adv;
            sd2r_advance();
            sd2r_n_radv = wadd(sd2r_n_radv, 1);
            sd2r_ns_radv = wadd(sd2r_ns_radv, wsub(sd2r_ns_adv, n0));
        }
        v2_rd_clear();
    }
    return 0;
}

// 1 when a read may move the view on now (store/v2.tl's shared index: the
// owner handled the newest generation, it is off, or SD2R_SXW ns passed
// since the first read that waited); 0 keeps the view, pinned, a while.
const SD2R_SXW = 5000000000;
var sd2r_sxt0: u64;
fn sd2r_ready() -> u64 {
    if v2sx_view_ready() == 1 {
        sd2r_sxt0 = 0;
        return 1;
    }
    let now = r3s_now();
    if sd2r_sxt0 == 0 {
        sd2r_sxt0 = now;
        return 0;
    }
    if wsub(now, sd2r_sxt0) > SD2R_SXW {
        sd2r_sxt0 = 0;
        return 1;
    }
    return 0;
}

// Counters: 0 advances, 1 their us, 2 those a read made, 3 their us.
@total fn sd2r_stat(i: u64) -> u64 {
    if i == 0 {
        return sd2r_n_adv;
    }
    if i == 1 {
        return sd2r_ns_adv / 1000;
    }
    if i == 2 {
        return sd2r_n_radv;
    }
    return sd2r_ns_radv / 1000;
}

// After it, the t-th try (from 0): 1 when it met a freed page and must run
// again (after an advance), else 0; exit 98 past SD2R_TRIES.
fn sd2r_retry(t: u64) -> u64 {
    if sd2r_on == Sd2rRole.Owner || v2_rd_bad() == 0 {
        return 0;
    }
    if t >= SD2R_TRIES - 1 {
        exit(98);
    }
    sd2r_again = wadd(sd2r_again, 1);
    sd2r_unhold();
    sd2r_advance();
    v2_rd_clear();
    return 1;
}

@span(addr, 20, dst, 136) fn sd2r_account(addr: u64, dst: u64) -> u64 {
    let t = 0;
    while t < SD2R_TRIES fuel SD2R_TRIES {
        sd2r_begin();
        let r = v2_account(addr, dst);
        if sd2r_retry(t) == 0 {
            return r;
        }
        t = t + 1;
    }
    exit(98);
    return 0;
}

@span(addr, 20, slot, 32, out, 32) fn sd2r_slot(addr: u64, slot: u64, out: u64) -> u64 {
    let t = 0;
    while t < SD2R_TRIES fuel SD2R_TRIES {
        sd2r_begin();
        let r = v2_slot(addr, slot, out);
        if sd2r_retry(t) == 0 {
            return r;
        }
        t = t + 1;
    }
    exit(98);
    return 0;
}

@span(hash, 32, dst, cap) fn sd2r_code(hash: CodeHash, dst: u64, cap: u64) -> u64 {
    let t = 0;
    while t < SD2R_TRIES fuel SD2R_TRIES {
        sd2r_begin();
        let r = v2_code(hash, dst, cap);
        if sd2r_retry(t) == 0 {
            return r;
        }
        t = t + 1;
    }
    exit(98);
    return 0;
}
