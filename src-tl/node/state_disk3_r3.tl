// state_disk3_r3.tl: STATE_FILES=disk3's roots through W2's streaming root
// engine (store/r3.tl, docs/engine/r3.md) instead of v2_root_pending, prefix
// d3s_ (docs/engine/disk3.md section 4). Off by default (TL_D3_R3=1 turns it on); with TL_D3_R3=0
// every wrapper below is the store/v3_rt.tl call it wraps and
// node/state_disk3.tl roots through v2 (with its kept layers) as before.
//
// r3 holds one state; this file keeps it equal to the record table's state
// at r3's POSITION (d3s_p: the overlay slots from the committed head to
// d3s_top, the open block included), and moves that position to the
// node's current one (d3_top) before every write it streams and every root:
//   - a write in the open block (the d3s_aput / d3s_sput / d3s_akill
//     wrappers) streams the key's new visible value at once (hashed keys
//     from the table's caches: v3t_ahk, v3t_shs; an account as r3_acct of
//     its fields, an absent one as r3_delacct; a destroy as r3_delacct),
//     so the workers apply and hash while the block executes;
//   - a move (ovl_open on another parent, a seal and a new block, home):
//     d3s_sync streams the visible value at the new position of every key
//     the slots off the common prefix wrote, accounts first (a wipe in the
//     new slots as r3_delacct then r3_acct), then slots; tries are
//     canonical, so the order of keys does not matter;
//   - a revert (d3s_revert), an abort (d3s_abort): the keys the undone
//     writes named (the journal's records from the checkpoint, the open
//     slot's lists) are captured before the table forgets them and streamed
//     at their restored values after;
//   - a drop (d3s_drop) of a slot on the current path positions the table
//     at its parent first, so the sync sees the dropped slots' lists; a
//     commit (d3s_commit1) of r3's bottom slot only shortens d3s_p (its
//     writes are the store's now, the state is the same), another fork's
//     syncs to it first;
//   - a wipe undone (a destroy's slot dropped or reverted): r3 forgot the
//     account's storage at the wipe, so the account is rebuilt: r3_delacct,
//     r3_acct, every committed slot from the store (v2_slots_iter, by hashed
//     key) when no visible wipe hides them, then every slot of the account
//     the current path wrote, at its visible value (d3s_rebuild).
// d3_close's root is then "close and wait" (d3s_root). r3's workers fork at
// store open over store/v3_r3p.tl, the provider over the store as it was
// then, each on a reader epoch reserved here; every TL_D3_R3_EPOCH
// finalizations (default 256) r3 restarts on the store as it is, so the
// pinned pages and delta layers go back to the store (docs/engine/r3.md:
// no eviction or rebase yet). Finalization still stages into v2 and roots
// there (v2's summaries are what the provider and every reopen read), and
// that root must equal r3's root of the same slot (d3s_fin: exit 73).
// Knobs: TL_D3_R3 (0, the default: v2's roots; 1: r3), TL_D3_R3_W (workers, 0: inline in this process;
// default 4), TL_D3_R3_FLUSH (writes per worker between hash-ahead passes,
// default 4096; 0: hash only at the close), TL_D3_R3_EPOCH.
// Exits: 74 an r3 call failed (a worker died or halted), 73 a root r3 gave
// differs from v2's for the same finalized block, 95 the capture is full.

const D3S_CAP = 16777216;          // captured entries (an abort's or a revert's)
const D3S_SLOT = 9223372036854775808; // bit 63: a slot entry
const D3S_RB = 4611686018427387904;   // bit 62: an account to rebuild
const D3S_E = 4611686018427387903;    // the entry

var d3s_on: u64;
var d3s_up: u64;                   // 1: r3 runs and roots
var d3s_nw: u64;
var d3s_inl: u64;
var d3s_flush: u64;
var d3s_epoch: u64;
var d3s_fins: u64;                 // finalizations since r3 (re)started
var d3s_bn: u64;                   // r3's next close
var d3s_top: u64;                  // r3's position: its top slot (V3T_NONE: the head)
var d3s_p: [u64; 1040];            // the path to it, oldest first
@range(1041) var d3s_np: u64;
var d3s_c: [u64; 1040];            // the current path (d3s_sync's scratch)
@range(1041) var d3s_nc: u64;
var d3s_cap: [u64; 16777216];
@range(16777217) var d3s_ncap: u64;
var d3s_b: [u8; 112];
var d3s_v: [u8; 32];
var d3s_k: [u8; 32];
var d3s_hs: [u8; 32];
var d3s_rt: [u8; 32];
var d3s_k_on: [u8; 16] = "TL_D3_R3=";
var d3s_k_w: [u8; 16] = "TL_D3_R3_W=";
var d3s_k_fl: [u8; 16] = "TL_D3_R3_FLUSH=";
var d3s_k_ep: [u8; 16] = "TL_D3_R3_EPOCH=";
var d3s_m_on: [u8; 40] = "state_disk3: r3 roots, workers ";
var d3s_m_err: [u8; 40] = "\nstate_disk3: r3 failed, error ";
var d3s_m_fin: [u8; 64] = "\nstate_disk3: r3's root differs from v2's at block ";
// counters
var d3s_n_roots: u64;
var d3s_n_live: u64;
var d3s_n_sync: u64;
var d3s_n_skeys: u64;
var d3s_n_rebuild: u64;
var d3s_n_restart: u64;
var d3s_n_fin: u64;
var d3s_ns: u64;

// The number after key (kn bytes, its '=' included) in the environment
// d3_env_read left in d3_envb (n bytes), else def.
@span(key, 16) fn d3s_env(key: u64, kn: u64, n: u64, def: u64) -> u64 {
    if n > D3_ENVB || kn > 16 || kn == 0 {
        return def;
    }
    let i = 0;
    let prev = 0;
    while i < n && i < D3_ENVB fuel 131073 {
        if prev == 0 {
            let k = 0;
            let ok = 1;
            while k < kn && k < 16 && ok == 1 fuel 16 {
                let q = i + k;
                if q >= n || q >= D3_ENVB || d3_envb[q] != load8(key + k) {
                    ok = 0;
                }
                k = k + 1;
            }
            if ok == 1 {
                let v = 0;
                let got = 0;
                let q2 = i + kn;
                let it = 0;
                while it < 10 fuel 10 {
                    it = it + 1;
                    if q2 >= n || q2 >= D3_ENVB || v > 100000000 {
                        break;
                    }
                    let c = d3_envb[q2];
                    if c < '0' || c > '9' {
                        break;
                    }
                    v = v * 10 + (c - '0');
                    got = 1;
                    q2 = q2 + 1;
                }
                if got == 1 {
                    return v;
                }
                return def;
            }
        }
        prev = d3_envb[i];
        i = i + 1;
    }
    return def;
}

@total fn d3s_fail(e: u64) -> u64 {
    flush();
    d3_say(bufaddr(d3s_m_err), 40);
    put_num(e);
    put(10);
    flush();
    exit(74);
    return 0;
}

// The workers' reader epochs reserved (they fork with the store as it is),
// r3's position the committed head: what r3 needs before its workers fork.
fn d3s_pins() -> u64 {
    v2_abort();
    let r = d3s_nw;
    let inl = 0;
    if r == 0 {
        r = 1;
        inl = 1;
    }
    d3s_inl = inl;
    let w = 0;
    while w < 16 fuel 16 {
        v3p_slot[w] = 0;
        if inl == 0 && w < r {
            v3p_slot[w] = v2e_reserve();
        }
        w = w + 1;
    }
    d3s_np = 0;
    d3s_top = V3T_NONE;
    d3s_fins = 0;
    return r;
}

// r3 started at store open (r3_start: its mapping and the JIT keccak).
fn d3s_go() -> u64 {
    let r = d3s_pins();
    if r3_start(r, d3s_inl, d3s_flush) != 0 {
        return d3s_fail(R3_E_DEAD);
    }
    d3s_up = 1;
    return 0;
}

// r3 restarted between blocks (the block path: r3_respawn allocates nothing).
fn d3s_regp() -> u64 {
    let r = d3s_pins();
    if r3_respawn(r, d3s_inl, d3s_flush) != 0 {
        return d3s_fail(R3_E_DEAD);
    }
    d3s_up = 1;
    return 0;
}

fn d3s_stop() -> u64 {
    r3_stop();
    let w = 0;
    while w < 16 fuel 16 {
        if v3p_slot[w] != 0 {
            v2e_release(v3p_slot[w]);
            v3p_slot[w] = 0;
        }
        w = w + 1;
    }
    return 0;
}

// At store open (sb_store_load): r3 on only with TL_D3_R3=1 (off by default:
// on the bench box at f024a759 it cost 17% cold tx/s at 10 GiB, docs/engine/disk3.md 4).
fn d3s_start() -> u64 {
    if d3s_up == 1 || d3_store == 0 {
        return 0;
    }
    let n = d3_env_read();
    d3s_on = d3s_env(bufaddr(d3s_k_on), 9, n, 0);
    if d3s_on != 1 {
        return 0;
    }
    d3s_nw = d3s_env(bufaddr(d3s_k_w), 11, n, 4);
    if d3s_nw > R3_WMAX {
        d3s_nw = R3_WMAX;
    }
    d3s_flush = d3s_env(bufaddr(d3s_k_fl), 15, n, 4096);
    d3s_epoch = d3s_env(bufaddr(d3s_k_ep), 15, n, 256);
    d3s_go();
    d3_say(bufaddr(d3s_m_on), 40);
    put_num(d3s_nw);
    put(10);
    return 0;
}

// --- streaming -------------------------------------------------------------------

// Account entry e at its visible state: r3_acct of its fields, or
// r3_delacct when it does not exist.
fn d3s_acct_e(e: u64) -> u64 {
    let b = bufaddr(d3s_b);
    v3t_aget(e, b);
    let hk = v3t_ahk(e);
    if v3t_r(b, 112, 0) == 0 {
        return r3_delacct(hk);
    }
    return r3_acct(hk, v3t_r(b, 112, 8), mpt_sl(b, 112, 16, 32), mpt_sl(b, 112, 48, 32), mpt_sl(b, 112, 80, 32));
}

// Slot entry s at its visible value, when its account exists (an absent
// account's storage went with its r3_delacct).
fn d3s_slot_e(s: u64) -> u64 {
    let a = v3t_sacct(s);
    if v3t_aexists(a) == 0 {
        return 0;
    }
    let v = bufaddr(d3s_v);
    v3t_sget(s, v);
    return r3_slot(v3t_ahk(a), v3t_shs(s), v);
}

// Account entry e rebuilt at its visible state (a wipe r3 applied was
// undone): gone, then made again with its storage.
fn d3s_rebuild(e: u64) -> u64 {
    d3s_n_rebuild = wadd(d3s_n_rebuild, 1);
    let hk = v3t_ahk(e);
    r3_delacct(hk);
    if v3t_aexists(e) == 0 {
        return 0;
    }
    d3s_acct_e(e);
    if v3t_awipe(e) == 0 {
        // the store's slots (the finalized ones), by hashed key
        v2_slots_iter(v3t_aaddr(e));
        let k = bufaddr(d3s_k);
        let v = bufaddr(d3s_v);
        let hs = bufaddr(d3s_hs);
        let it = 0;
        while it < 4294967296 && v2_next(k, v) == 1 fuel 4294967296 {
            v2_next_hs(hs);
            r3_slot(hk, hs, v);
            it = it + 1;
        }
    }
    // and every slot of it the current path wrote, at its visible value
    let ep = v3t_stamp_new();
    let c = d3_top();
    let n = 0;
    while c < D3_OV && n < D3_OV fuel D3_OV {
        let u = v3t_ov_slist(c);
        let k2 = 0;
        while u != 0 && k2 < V3T_SVMAX fuel V3T_SVMAX {
            let s = v3t_sv_ent(u);
            if v3t_sacct(s) == e && v3t_stamp(2, s, ep) == 1 {
                d3s_slot_e(s);
            }
            u = v3t_sv_next(u);
            k2 = k2 + 1;
        }
        c = v3t_par(c);
        n = n + 1;
    }
    return 0;
}

// 1 when account entry e has a wipe in slots d3s_p[k ..] (old 1) or
// d3s_c[k ..] (old 0).
fn d3s_wiped(e: u64, k: u64, old: u64) -> u64 {
    let n = d3s_nc;
    if old == 1 {
        n = d3s_np;
    }
    let i = k;
    while i < n && i < D3_OV fuel D3_OV {
        let x = d3s_c[i];
        if old == 1 {
            x = d3s_p[i];
        }
        if v3t_awipe_in(e, x) != 0 {
            return 1;
        }
        i = i + 1;
    }
    return 0;
}

// Account entry e at the current position after a move whose paths share
// their first k slots.
fn d3s_acct_sync(e: u64, k: u64) -> u64 {
    if d3s_wiped(e, k, 1) == 1 {
        return d3s_rebuild(e);
    }
    if d3s_wiped(e, k, 0) == 1 && v3t_aexists(e) == 1 {
        // destroyed and made again on the new slots: its storage starts
        // empty there
        r3_delacct(v3t_ahk(e));
    }
    return d3s_acct_e(e);
}

// The accounts (then the slots) the slots d3s_p[k ..] and d3s_c[k ..]
// wrote, streamed at the current position, every key once.
fn d3s_stream(k: u64) -> u64 {
    let ep = v3t_stamp_new();
    let side = 0;
    while side < 2 fuel 2 {
        let n = d3s_np;
        if side == 1 {
            n = d3s_nc;
        }
        let i = k;
        while i < n && i < D3_OV fuel D3_OV {
            let x = d3s_p[i];
            if side == 1 {
                x = d3s_c[i];
            }
            let v = v3t_ov_alist(x);
            let j = 0;
            while v != 0 && j < V3T_AVMAX fuel V3T_AVMAX {
                let e = v3t_av_ent(v);
                if v3t_stamp(1, e, ep) == 1 {
                    d3s_acct_sync(e, k);
                    d3s_n_skeys = wadd(d3s_n_skeys, 1);
                }
                v = v3t_av_next(v);
                j = j + 1;
            }
            i = i + 1;
        }
        side = side + 1;
    }
    let ep2 = v3t_stamp_new();
    side = 0;
    while side < 2 fuel 2 {
        let n2 = d3s_np;
        if side == 1 {
            n2 = d3s_nc;
        }
        let i2 = k;
        while i2 < n2 && i2 < D3_OV fuel D3_OV {
            let x2 = d3s_p[i2];
            if side == 1 {
                x2 = d3s_c[i2];
            }
            let u = v3t_ov_slist(x2);
            let j2 = 0;
            while u != 0 && j2 < V3T_SVMAX fuel V3T_SVMAX {
                let s = v3t_sv_ent(u);
                if v3t_stamp(2, s, ep2) == 1 {
                    d3s_slot_e(s);
                    d3s_n_skeys = wadd(d3s_n_skeys, 1);
                }
                u = v3t_sv_next(u);
                j2 = j2 + 1;
            }
            i2 = i2 + 1;
        }
        side = side + 1;
    }
    return 0;
}

// r3's position moved to the current one (d3_top), streaming what differs.
fn d3s_sync() -> u64 {
    if d3s_up == 0 {
        return 0;
    }
    let top = d3_top();
    if top == d3s_top {
        return 0;
    }
    // r3's rings have one producer: a forked copy of the node halts (93)
    d3_owner();
    d3s_n_sync = wadd(d3s_n_sync, 1);
    // the current path, oldest first: its length, then filled from the top
    let n = 0;
    let c = top;
    while c < D3_OV && n < D3_OV fuel D3_OV {
        n = n + 1;
        c = v3t_par(c);
    }
    let i = n;
    c = top;
    while c < D3_OV && i > 0 && i <= D3_OV fuel D3_OV {
        i = i - 1;
        d3s_c[i] = c;
        c = v3t_par(c);
    }
    d3s_nc = n;
    let k = 0;
    while k < d3s_np && k < n && k < D3_OV && d3s_p[k] == d3s_c[k] fuel D3_OV {
        k = k + 1;
    }
    d3s_stream(k);
    i = 0;
    while i < n && i < D3_OV fuel D3_OV {
        d3s_p[i] = d3s_c[i];
        i = i + 1;
    }
    d3s_np = n;
    d3s_top = top;
    return 0;
}

// 1 when a write in the open block streams on its own (r3 is at the current
// position); else r3 was synced, which streamed the write with the rest.
fn d3s_live() -> u64 {
    if d3s_up == 0 {
        return 0;
    }
    if d3s_top != d3_top() {
        d3s_sync();
        return 0;
    }
    d3s_n_live = wadd(d3s_n_live, 1);
    return 1;
}

// --- the record table's writes and moves, wrapped -----------------------------------

@span(bal, 32, ch, 32, cc, 32) fn d3s_aput(e: u64, exists: u64, nonce: u64, bal: u64, ch: u64, cc: u64) -> u64 {
    let rc = v3t_aput(e, exists, nonce, bal, ch, cc);
    if d3s_live() == 1 {
        d3s_acct_e(e);
    }
    return rc;
}

@span(val, 32) fn d3s_sput(s: u64, val: u64) -> u64 {
    let rc = v3t_sput(s, val);
    if d3s_live() == 1 {
        d3s_slot_e(s);
    }
    return rc;
}

@span(ch, 32) fn d3s_akill(e: u64, ch: u64) -> u64 {
    let rc = v3t_akill(e, ch);
    if d3s_live() == 1 {
        d3s_acct_e(e);
    }
    return rc;
}

fn d3s_push(w: u64) -> u64 {
    if d3s_ncap >= D3S_CAP {
        return d3_die(95);
    }
    d3s_cap[d3s_ncap] = w;
    d3s_ncap = d3s_ncap + 1;
    return 0;
}

// Account entry e captured (to rebuild when slot x wiped it).
fn d3s_push_a(e: u64, x: u64) -> u64 {
    let w = e & D3S_E;
    if v3t_awipe_in(e, x) != 0 {
        w = w | D3S_RB;
    }
    return d3s_push(w);
}

// The captured entries streamed at the current position: accounts first.
fn d3s_flush_cap() -> u64 {
    let n = d3s_ncap;
    let ep = v3t_stamp_new();
    let i = 0;
    while i < n && i < D3S_CAP fuel D3S_CAP {
        let w = d3s_cap[i];
        if (w & D3S_SLOT) == 0 && v3t_stamp(1, w & D3S_E, ep) == 1 {
            if (w & D3S_RB) != 0 {
                d3s_rebuild(w & D3S_E);
            } else {
                d3s_acct_e(w & D3S_E);
            }
        }
        i = i + 1;
    }
    let ep2 = v3t_stamp_new();
    i = 0;
    while i < n && i < D3S_CAP fuel D3S_CAP {
        let w2 = d3s_cap[i];
        if (w2 & D3S_SLOT) != 0 && v3t_stamp(2, w2 & D3S_E, ep2) == 1 {
            d3s_slot_e(w2 & D3S_E);
        }
        i = i + 1;
    }
    d3s_ncap = 0;
    return 0;
}

// state_revert's v3t_revert: the journal's records from cp name the keys
// the undone writes touched; each is streamed at its restored value.
fn d3s_revert(cp: u64) -> u64 {
    if d3s_up == 0 || cp > v3t_jn {
        return v3t_revert(cp);
    }
    d3s_sync();
    let o = v3t_open_slot();
    d3s_ncap = 0;
    let i = cp;
    let n = v3t_jn;
    while i < n && i < V3T_JMAX fuel V3T_JMAX {
        let jr = v3t_j(i);
        let kind = v3t_r(jr, V3T_JE, 0);
        let v = v3t_r(jr, V3T_JE, 8);
        if kind == 1 || kind == 3 {
            d3s_push_a(v3t_av_ent(v), o);
        } else if kind == 2 || kind == 4 {
            d3s_push((v3t_sv_ent(v) & D3S_E) | D3S_SLOT);
        }
        i = i + 1;
    }
    let rc = v3t_revert(cp);
    d3s_flush_cap();
    return rc;
}

// The open slot's list of writes captured (before it is freed).
fn d3s_cap_slot(x: u64) -> u64 {
    let v = v3t_ov_alist(x);
    let j = 0;
    while v != 0 && j < V3T_AVMAX fuel V3T_AVMAX {
        d3s_push_a(v3t_av_ent(v), x);
        v = v3t_av_next(v);
        j = j + 1;
    }
    let u = v3t_ov_slist(x);
    let j2 = 0;
    while u != 0 && j2 < V3T_SVMAX fuel V3T_SVMAX {
        d3s_push((v3t_sv_ent(u) & D3S_E) | D3S_SLOT);
        u = v3t_sv_next(u);
        j2 = j2 + 1;
    }
    return 0;
}

// bk_state_abort's v3t_abort: the open block's keys back to the tip's
// values.
fn d3s_abort() -> u64 {
    let o = v3t_open_slot();
    if d3s_up == 0 || o >= D3_OV {
        return v3t_abort();
    }
    d3s_sync();
    d3s_ncap = 0;
    d3s_cap_slot(o);
    let rc = v3t_abort();
    if d3s_np > 0 && d3s_p[d3s_np - 1] == o {
        d3s_np = d3s_np - 1;
    }
    d3s_top = V3T_NONE;
    if d3s_np > 0 {
        d3s_top = d3s_p[d3s_np - 1];
    }
    d3s_flush_cap();
    return rc;
}

// ovl_drop's v3t_drop: a position under x moves to x's parent first (as
// v3t_drop would), so r3 follows while x's slots still list their writes.
fn d3s_drop(x: u64) -> u64 {
    if d3s_up == 1 && x < D3_OV && v3t_state(x) == 2 && v3t_open_slot() == V3T_NONE {
        let t = v3t_tip_slot();
        if t < D3_OV && v3t_under(t, x) == 1 {
            v3t_position(v3t_par(x));
        }
        d3s_sync();
    }
    return v3t_drop(x);
}

// d3_commit1's v3t_commit1 (the table positioned at x): r3's bottom slot
// becomes the head (nothing changes for r3); another fork's position is
// synced to x first.
fn d3s_commit1(x: u64) -> u64 {
    if d3s_up == 0 {
        return v3t_commit1(x);
    }
    if d3s_np == 0 || d3s_p[0] != x {
        d3s_sync();
    }
    let rc = v3t_commit1(x);
    if rc == 0 && d3s_np > 0 && d3s_p[0] == x {
        let n = d3s_np;
        let i = 1;
        while i < n && i < D3_OV fuel D3_OV {
            d3s_p[i - 1] = d3s_p[i];
            i = i + 1;
        }
        d3s_np = n - 1;
        if d3s_np == 0 {
            d3s_top = V3T_NONE;
        }
    }
    d3s_fins = wadd(d3s_fins, 1);
    return rc;
}

// --- roots ----------------------------------------------------------------------------

// d3_close with r3 on: the state at the current position, closed and rooted.
@span(out32, 32) fn d3s_root(out32: u64) -> u64 {
    d3_owner();
    if d3s_inl == 0 && d3s_epoch > 0 && d3s_fins >= d3s_epoch {
        // rebase on the store: the workers' pinned views go back
        d3s_stop();
        d3s_regp();
        d3s_n_restart = wadd(d3s_n_restart, 1);
    }
    d3s_sync();
    let t0 = r3s_now();
    r3_close(d3s_bn);
    let e = r3_root(d3s_bn, out32);
    d3s_bn = wadd(d3s_bn, 1);
    if e != 0 {
        return d3s_fail(e);
    }
    d3s_ns = wadd(d3s_ns, wsub(r3s_now(), t0));
    d3s_n_roots = wadd(d3s_n_roots, 1);
    return 0;
}

// After d3_commit1 finalized slot x from staging: v2's root of it must be
// the one r3 gave when x was sealed.
fn d3s_fin(x: u64) -> u64 {
    if d3s_up == 0 || x >= D3_OV || d3_oroot_ok[x] != 1 {
        return 0;
    }
    let r = bufaddr(d3s_rt);
    v2_root(r);
    if v3t_eq32(r, 32, 0, d3_orootp(x), 32, 0) != 1 {
        flush();
        d3_say(bufaddr(d3s_m_fin), 64);
        put_num(d3_onum[x]);
        put(10);
        flush();
        exit(73);
    }
    d3s_n_fin = wadd(d3s_n_fin, 1);
    return 0;
}

// "r3 roots= live= syncs= synced= rebuilt= restarts= finchecked= rootns="
// (tests: tests/node/state_disk3/run.sh reads it).
var d3s_words: [u8; 96] = "r3 roots=| live=| syncs=| synced=| rebuilt=| restarts=| finchecked=| rootns=|";

fn d3s_report() -> u64 {
    let k = 0;
    let i = 0;
    while k < 8 fuel 8 {
        while i < 96 && d3s_words[i] != '|' fuel 96 {
            put(d3s_words[i]);
            i = i + 1;
        }
        if i < 96 {
            i = i + 1;
        }
        put_num(d3s_stat(k + 1));
        k = k + 1;
    }
    put(10);
    flush();
    return 0;
}

// Counters: 0 r3 on, 1 roots, 2 writes streamed live, 3 moves synced, 4
// keys streamed by moves, 5 accounts rebuilt, 6 restarts, 7 finalizations
// checked against v2, 8 ns from close to root.
@total fn d3s_stat(i: u64) -> u64 {
    if i == 0 {
        return d3s_up;
    }
    if i == 1 {
        return d3s_n_roots;
    }
    if i == 2 {
        return d3s_n_live;
    }
    if i == 3 {
        return d3s_n_sync;
    }
    if i == 4 {
        return d3s_n_skeys;
    }
    if i == 5 {
        return d3s_n_rebuild;
    }
    if i == 6 {
        return d3s_n_restart;
    }
    if i == 7 {
        return d3s_n_fin;
    }
    return d3s_ns;
}
