// state_disk3_stx.tl: STATE_FILES=disk3's stager (prefix d3x_), on with
// TL_D3_STX=1 at the store's open beside r3's roots with forked workers
// (TL_D3_R3=1, TL_D3_R3_W >= 1; docs/engine/disk3.md section 11). A process
// forked at the store's open owns datadir v2 from then on: it stages each
// committed block's writes, finalizes them with the root and the storage
// roots the validator hands it (store/v2_wal.tl v2_finalize_given: the WAL
// record, its sync, a delta layer, r3's bucket records, the forked merges
// and their adoption), so the validator's thread does none of v2's
// staging, layers, union, WAL, records or merges. The validator becomes a
// forked reader of v2 (node/state_disk2_rd.tl's sd2r_*, over a reader slot
// reserved before the fork) at a view V that may lag the record table:
//
//   handing    a sealed slot that disk3 keeps (state_disk3_r3.tl d3s_keep:
//              r3's last close was at it, no destroy) is built at its keep
//              into an entry of a shared byte ring: its writes as the
//              staging calls d3_stage_path would make (account deletes and
//              puts, new codes by their place in the shared code cache,
//              slots with their hashed keys), r3's storage roots and bucket
//              records of that close, its block and root. Its commit
//              publishes the entry (kept slots are a chain from the head,
//              so their entries follow the published ones in commit order;
//              popped kept slots are cut off the ring's end). A slot
//              finalized from staging (state_disk3_r3.tl d3s_fin) is built
//              and published at its commit.
//   stager     takes entries in order: v2_abort, the staging calls, the
//              side table's write horizon (store/v3_pf.tl, shared now),
//              v2g_buckets, started = the entry's epoch, v2_finalize_given,
//              then the store's root and block, done = the epoch, taken.
//   reads      the validator's misses read v2 at its view through sd2r_*;
//              the table never evicts an entry stamped after V (store/
//              v3_rt.tl v3t_evict_lim), so a key not in the table last
//              changed at or before V. The view moves on after the
//              stager's adoptions (d3x_tick), and to the committed head
//              (d3x_sync: every entry taken, then the view) before a read
//              that must see the head itself: a destroy committed (its
//              account's slots that were never read change in the store),
//              the stored-storage checks (has_storage) and r3's rebuild of
//              an undone wipe.
//   the mempool process (node/state_disk3_rd.tl) pins epoch E, waits until
//              done >= E before it takes a view, and a miss holds when
//              started is still E after the read (in place of
//              v3t_rd_miss_ok's store epoch).
//
// r3's epoch restarts do not run while the stager runs (they would fork
// workers that read the validator's summaries, which no longer follow the
// store); a restart past r3's memory budget is forked by the stager instead
// (d3x_r3_request, d3x_r3_fork; docs/engine/r3_bound.md). After an adoption that loaded a trie at a new depth
// no bucket records are handed (v2 rebuilds those buckets). The ring's
// pages under the oldest entry not taken are given back between blocks
// (d3x_reclaim). Exits: 76 the
// stager failed or died (its own code when it set one), 95 an entry that
// does not fit the ring.
//
// Checked.

const D3X_CB = 4096;               // the control page (shared)
const D3X_RN = 1024;               // ring entries
const D3X_RE = 32;                 // an entry: start @0 | bytes @8 | block @16 | epoch @24
const D3X_RB = 32768;              // D3X_RN * D3X_RE
const D3X_CRB = 36864;             // D3X_CB + D3X_RB
const D3X_AB = 1073741824;         // the byte ring (NORESERVE; its taken pages given back, d3x_reclaim)
const D3X_HB = 128;                // an entry's header: block @0 | epoch @8 | ops @16 | op bytes @24 | srs bytes @32 | records bytes @40 | flags @48 | root @64 | xe's ws range @96, @104
const D3X_FXE = 1;                 // flags: an xe block (node/state_disk3_xe.tl): the stager stages its ws range itself
const D3X_OB = 192;                // an op's scratch
const D3X_OPDEL = 1;               // kind @0 | bytes @8 | addr @16 | hk @40
const D3X_OPPUT = 2;               //   | nonce @72 | balance @80 | code hash @112 | cc @144
const D3X_OPCODE = 3;              // kind | bytes | hash @16 | offset @48 | length @56 (in the shared code cache)
const D3X_OPSLOT = 4;              // kind | bytes | addr @16 | hk @40 | slot @72 | hs @104 | value @136
const D3X_SRB = 75497472;          // state_disk3_r3.tl's d3s_srs
// control words
const D3X_PUT = 0;                 // entries published (validator)
const D3X_TAKEN = 8;               // entries finalized (stager)
const D3X_STARTED = 16;            // the epoch the stager is finalizing (stager)
const D3X_DONE = 24;               // the epoch it finalized last (stager)
const D3X_ERR = 32;                // its exit code when it failed (stager)
const D3X_LOADS = 40;              // v2g_stat(11) after its last finalization (stager)
const D3X_DBLK = 48;               // the store's block (stager)
const D3X_SPID = 56;               // the stager's pid (validator)
const D3X_DROOT = 64;              // the store's root, 32 bytes (stager)
const D3X_NS = 128;                // ns the stager spent finalizing (stager)
const D3X_NREC = 136;              // records handed (stager)
const D3X_HMAX = 144;              // the ring's write end, published before each write (validator)
const D3X_CUTLO = 152;             // the lowest position a cut moved the head back to since d3x_kid_arm (validator)
// r3 restarted under the stager (docs/engine/r3_bound.md): the validator
// asks with REQ (and ARG, FL), the stager forks the workers and answers
// with P (the first entry not in its pages) and ACK = REQ
const D3X_R3REQ = 160;             // restarts asked (validator)
const D3X_R3ARG = 168;             // workers (validator)
const D3X_R3FL = 176;              // their flush_ops (validator)
const D3X_R3P = 184;               // the first entry the new workers' pages lack (stager)
const D3X_R3ACK = 192;             // restarts done (stager)
const D3X_WDN = 208;               // r3 workers the stager reaped with a nonzero status
const D3X_WDPID = 216;             // the last of them
const D3X_WDST = 224;              // its wait status
const D3X_TREAP = 232;             // the last r3 fork's phases (us): the old workers reaped
const D3X_TREL = 240;              //   their reader slots released
const D3X_TSET = 248;              //   the layers settled (a merge in flight adopted, one more merge)
const D3X_TFORK = 256;             //   new slots reserved and the workers forked
const D3X_R3HOLD = 264;            // P + 1 while a fork's catch-up is pending (the ring keeps [P, put)), else 0
const D3X_R3LD = 280;              // v2g_stat(11) at the last fork (the tries' depths its workers see)
const D3X_R3GO = 272;              // the request the validator switched to (its new workers start)
const D3X_NPID = 512;              // the last fork's worker pids, 16 words
const D3X_NSLOT = 640;             // their reader slots, 16 words
const D3X_VSLOT = 768;             // the validator's open-time reader slots, for the stager to release, 16 words
const D3X_R3UNR = 200;             // old workers still unreaped at a fork, summed (stager; tests want 0)

var d3x_on: u64;                   // 1: the stager owns the store (validator, mempool process); 2 in the stager
var d3x_key: [u8; 16] = "TL_D3_STX=";
// TL_D3X_SLOW (tests): the stager sleeps this many ms before each entry it
// takes, so entries wait in the ring when r3 restarts (a catch-up streams
// them)
var d3x_k_slow: [u8; 16] = "TL_D3X_SLOW=";
var d3x_slow: u64;
var d3x_c: u64;                    // D3X_CRB, shared
var d3x_ar: u64;                   // D3X_AB, shared
var d3x_pid: u64;                  // the stager
var d3x_slot: u64;                 // the validator's v2 reader slot (v2e_reserve's id + 1)
var d3x_head: u64;                 // the ring's next byte (absolute)
var d3x_alloc: u64;                // entries built (published ones and the kept chain's)
var d3x_put: u64;                  // entries published (the validator's copy)
var d3x_kq: [u64; 1040];           // per kept slot: its entry
var d3x_v: u64;                    // the validator's view: every block up to this epoch
var d3x_vadopt: u64;               // the stager's adoptions at the view
var d3x_norec: u64;                // 1: no bucket records (a trie's depth changed since r3 started)
var d3x_loads0: u64;               // v2g_stat(11) at the fork
var d3x_hroot: [u8; 32];           // the committed head's root
var d3x_hblk: u64;                 // its block
var d3x_ob: [u8; 192];             // an op being built or applied
var d3x_hd: [u8; 128];             // an entry's header
var d3x_ab: [u8; 112];
var d3x_sv: [u8; 32];
var d3x_bk: [u8; 296];
var d3x_ro: [u8; 512];             // the stager: regions r3's forked workers map read-only
var d3x_ron: u64;
// TL_D3X_RO (default 1): the store's shared maps read-only in r3's forked
// workers; 0 leaves them writable
var d3x_k_ro: [u8; 16] = "TL_D3X_RO=";
var d3x_ro_on: u64;
// counters
var d3x_n_built: u64;
var d3x_n_kpub: u64;               // entries published from a keep
var d3x_n_fpub: u64;               // entries published from staging
var d3x_n_cut: u64;                // kept entries cut (pops)
var d3x_n_drain: u64;
var d3x_n_adv: u64;
var d3x_n_waits: u64;              // ring waits
var d3x_n_bytes: u64;
// The ring's pages given back (d3x_reclaim): the bytes of every entry the
// stager took are dead, so the shared pages below the oldest entry still
// needed are removed (madvise MADV_REMOVE: shmem pages freed, reading back
// as zeros) once TL_D3X_PUNCH bytes (default 64 MiB; 0 off) passed, and
// a window of D3X_POPW ahead of the head is kept present (up to D3X_POPC
// more a pass; the first window at the open, before anything forks), so
// the block path's entry writes fault no page (a first-touch fault zeroes
// the page inside the seal: about half of d3x_build in a profile of
// verified blocks on a 4-core host). Without it the ring is resident whole
// after its first lap, and shared memory counts against the memory cgroup.
const D3X_PG = 4096;
var d3x_pz: u64;                   // ring bytes below this (absolute) given back
var d3x_pa: u64;                   // present up to here (absolute)
var d3x_punch: u64;                // TL_D3X_PUNCH: bytes given back at once at least
var d3x_pcan: u64;                 // TL_D3X_PCAN (tests): 1 gives back up to the head (the canary)
var d3x_n_punched: u64;            // bytes given back
var d3x_lastn: u64;                // the last entry built's bytes (the window covers two)
var d3x_kpunch: [u8; 16] = "TL_D3X_PUNCH=";
var d3x_kpcan: [u8; 16] = "TL_D3X_PCAN=";
var d3x_lim: u64;                  // the write end published last (D3X_HMAX's value)
var d3x_ca: u64;                   // d3x_build: the account entry checked last (0: none)
var d3x_cx: u64;                   // and whether it exists at the current position
var d3x_oh: [u8; 72];              // and its slot ops' first 72 bytes
var d3x_m_on: [u8; 40] = "state_disk3: stager on, pid ";
var d3x_m_err: [u8; 48] = "\nstate_disk3: the stager failed, code ";
var d3x_m_big: [u8; 56] = "\nstate_disk3: a block does not fit the stager's ring\n";

// --- the shared regions ---------------------------------------------------------------

const D3X_POPW = 67108864;
const D3X_POPC = 16777216;
fn d3x_cr(off: u64) -> u64 {
    if d3x_c == 0 || off > D3X_CB - 8 {
        exit(95);
    }
    return pf_r64(d3x_c, D3X_CRB, off);
}

fn d3x_cw(off: u64, v: u64) -> u64 {
    if d3x_c == 0 || off > D3X_CB - 8 {
        exit(95);
    }
    return pf_w64(d3x_c, D3X_CRB, off, v);
}

@span(return, D3X_CRB) fn d3x_cbase() -> u64 {
    if d3x_c == 0 {
        exit(95);
    }
    return mpt_sl(d3x_c, D3X_CRB, 0, D3X_CRB);
}

@span(return, 8) fn d3x_cwp(off: u64) -> u64 {
    if d3x_c == 0 || off > D3X_CB - 8 {
        exit(95);
    }
    return mpt_sl(d3x_c, D3X_CRB, off, 8);
}

@span(return, 32) fn d3x_croot() -> u64 {
    if d3x_c == 0 {
        exit(95);
    }
    return mpt_sl(d3x_c, D3X_CRB, D3X_DROOT, 32);
}

// Entry q's word w (0 start, 1 bytes, 2 block, 3 epoch).
fn d3x_er(q: u64, w: u64) -> u64 {
    if d3x_c == 0 {
        exit(95);
    }
    return pf_r64(d3x_c, D3X_CRB, D3X_CB + (q % D3X_RN) * D3X_RE + 8 * (w % 4));
}

fn d3x_ew(q: u64, w: u64, v: u64) -> u64 {
    if d3x_c == 0 {
        exit(95);
    }
    return pf_w64(d3x_c, D3X_CRB, D3X_CB + (q % D3X_RN) * D3X_RE + 8 * (w % 4), v);
}

// n bytes of src (a span of sn bytes) from si into buf (a span of cap
// bytes) at o, as rlp_copy_from: by crypto/x86_jit.tl's rep movsb
// (xj_copy) from 4 KiB on (r3's bucket records, megabytes an entry).
@span(buf, cap, src, sn) fn d3x_copy(buf: u64, cap: u64, o: u64, src: u64, sn: u64, si: u64, n: u64) -> u64 {
    if n < 4096 || xj_cpf == 0 {
        return rlp_copy_from(buf, cap, o, src, sn, si, n);
    }
    return xj_copy(mpt_sl(buf, cap, o, n), mpt_sl(src, sn, si, n), n);
}

// n bytes of src (a span of sn bytes) from si into the ring at absolute
// position pos (it wraps).
@span(src, sn) fn d3x_put_at(pos: u64, src: u64, sn: u64, si: u64, n: u64) -> u64 {
    if d3x_ar == 0 || n > D3X_AB {
        exit(95);
    }
    let p = pos % D3X_AB;
    let a = n;
    if a > D3X_AB - p {
        a = D3X_AB - p;
    }
    d3x_copy(d3x_ar, D3X_AB, p, src, sn, si, a);
    if a < n {
        if d3x_ar == 0 {
            exit(95);
        }
        d3x_copy(d3x_ar, D3X_AB, 0, src, sn, wadd(si, a), n - a);
    }
    return 0;
}

// n bytes of the ring at absolute position pos into dst (a span of dn
// bytes) at di.
@span(dst, dn) fn d3x_get_at(pos: u64, dst: u64, dn: u64, di: u64, n: u64) -> u64 {
    if d3x_ar == 0 || n > D3X_AB {
        exit(95);
    }
    let p = pos % D3X_AB;
    let a = n;
    if a > D3X_AB - p {
        a = D3X_AB - p;
    }
    rlp_copy_from(dst, dn, di, d3x_ar, D3X_AB, p, a);
    if a < n {
        rlp_copy_from(dst, dn, wadd(di, a), d3x_ar, D3X_AB, 0, n - a);
    }
    return 0;
}

// madvise(2) MADV_REMOVE (punch: 1) or MADV_POPULATE_WRITE (0) of the
// ring's absolute bytes [a, b), at most one ring long (it wraps).
fn d3x_span(a: u64, b: u64, punch: u64) -> u64 {
    if d3x_ar == 0 || b <= a {
        return 0;
    }
    let n = wsub(b, a);
    if n > D3X_AB {
        return 0;
    }
    let o = a % D3X_AB;
    if n <= D3X_AB - o {
        return d3x_madv(mpt_sl(d3x_ar, D3X_AB, o, n), n, punch);
    }
    let n1 = D3X_AB - o;
    let n2 = wsub(n, n1);
    d3x_madv(mpt_sl(d3x_ar, D3X_AB, o, n1), n1, punch);
    return d3x_madv(mpt_sl(d3x_ar, D3X_AB, 0, n2), n2, punch);
}

@span(p, n) fn d3x_madv(p: u64, n: u64, punch: u64) -> u64 {
    if punch == 1 {
        d3_punch(p, n);
        d3x_n_punched = wadd(d3x_n_punched, n);
        return 0;
    }
    return r3s_populate(p, n);
}

// Between blocks (d3x_tick), in the validator: the window ahead of the
// head present, and the pages of entries the stager took given back. Not
// while a build child is armed: it may still copy entries of its path
// that committed and were taken since its arm (node/state_disk3_kid.tl).
// The bytes below the oldest entry not taken (d3x_tail) are dead: the
// stager reads only entries from D3X_TAKEN on, the validator only the
// entries it built and has not published, a build child only its arm's.
// The floor keeps the window ahead: positions below head + D3X_POPW - D3X_AB
// share the window's pages.
fn d3x_reclaim() -> u64 {
    if d3x_on != 1 || d3x_ar == 0 {
        return 0;
    }
    // the window: D3X_POPW, or two of the last entry's size when that is
    // more (an entry of a ~16k-transaction block is past 16 MiB), at most a
    // quarter of the ring; each pass fills at most D3X_POPC or that much
    let win = D3X_POPW;
    let big = wmul(d3x_lastn, 2);
    if big > D3X_AB / 4 {
        big = D3X_AB / 4;
    }
    if big > win {
        win = big;
    }
    let chunk = D3X_POPC;
    if big > chunk {
        chunk = big;
    }
    let want = wadd(d3x_head, win);
    if d3x_pa < wadd(d3x_head, win / 2) {
        let from = d3x_pa;
        if from < d3x_head {
            from = d3x_head;
        }
        let to = want;
        if to > wadd(from, chunk) {
            to = wadd(from, chunk);
        }
        d3x_span(from, to, 0);
        d3x_pa = to;
    }
    if d3x_punch == 0 || d3c_armed == 1 {
        return 0;
    }
    let hi = d3x_tail(d3x_head);
    if d3x_pcan == 1 {
        hi = d3x_head;
    }
    hi = wsub(hi, hi % D3X_PG);
    let lo = d3x_pz;
    if want > D3X_AB && lo < wsub(want, D3X_AB) {
        lo = wsub(want, D3X_AB);
    }
    if lo % D3X_PG != 0 {
        lo = wadd(lo, wsub(D3X_PG, lo % D3X_PG));
    }
    if hi <= lo || wsub(hi, lo) < d3x_punch {
        return 0;
    }
    d3x_span(lo, hi, 1);
    d3x_pz = hi;
    return 0;
}

// --- the validator: the stager's state ------------------------------------------------

// The stager gone or failed: the node stops with its code (the one it set,
// else its exit status, else 76).
// r3 failed under the stager (state_disk3_r3.tl d3s_fail): the stager's
// state and each worker's words, on the error line: " stager running" or
// " stager exit C" (255: a signal or not this process's child), " err E"
// (its own code), " dead N" (workers it reaped with a nonzero status) and the
// last one's " pid P exit C" or " pid P signal S", then per worker
// " wW pid P gone G alive A" (alive: kill(P, 0) found it).
var d3x_m_st: [u8; 16] = " stager ";
var d3x_m_run: [u8; 8] = "running";
var d3x_m_ex: [u8; 8] = "exit ";
var d3x_m_er: [u8; 8] = " err ";
var d3x_m_w: [u8; 8] = " w";
var d3x_m_dd: [u8; 8] = " dead ";
var d3x_m_sg: [u8; 8] = " signal ";
var d3x_m_pid: [u8; 8] = " pid ";
var d3x_m_gone: [u8; 8] = " gone ";
var d3x_m_al: [u8; 8] = " alive ";

fn d3x_diag() -> u64 {
    if d3x_on != 1 || d3x_pid == 0 {
        return 0;
    }
    d3_say(bufaddr(d3x_m_st), 16);
    let st = v2wd_wait(d3x_pid, 1);
    if st == V2WD_RUN {
        d3_say(bufaddr(d3x_m_run), 8);
    } else {
        d3_say(bufaddr(d3x_m_ex), 8);
        put_num(st);
    }
    d3_say(bufaddr(d3x_m_er), 8);
    put_num(d3x_cr(D3X_ERR));
    d3_say(bufaddr(d3x_m_dd), 8);
    put_num(d3x_cr(D3X_WDN));
    if d3x_cr(D3X_WDN) != 0 {
        let ds = d3x_cr(D3X_WDST);
        d3_say(bufaddr(d3x_m_pid), 8);
        put_num(d3x_cr(D3X_WDPID));
        if (ds & 127) == 0 {
            d3_say(bufaddr(d3x_m_ex), 8);
            put_num((ds >> 8) & 255);
        } else {
            d3_say(bufaddr(d3x_m_sg), 8);
            put_num(ds & 127);
        }
    }
    let w = 0;
    while w < d3s_nw && w < 16 fuel 16 {
        let pid = r3_shr(1024 * w + R3_C_PID);
        d3_say(bufaddr(d3x_m_w), 8);
        put_num(w);
        d3_say(bufaddr(d3x_m_pid), 8);
        put_num(pid);
        d3_say(bufaddr(d3x_m_gone), 8);
        put_num(r3_shr(1024 * w + R3_C_GONE));
        d3_say(bufaddr(d3x_m_al), 8);
        let a = 0;
        if pid != 0 && r3s_kill(pid, 0) == 0 {
            a = 1;
        }
        put_num(a);
        w = w + 1;
    }
    return 0;
}

// The stager's phases of the last r3 fork (us): 0 reap, 1 release,
// 2 settle, 3 fork.
fn d3x_tphase(i: u64) -> u64 {
    if i == 0 {
        return d3x_cr(D3X_TREAP);
    }
    if i == 1 {
        return d3x_cr(D3X_TREL);
    }
    if i == 2 {
        return d3x_cr(D3X_TSET);
    }
    return d3x_cr(D3X_TFORK);
}

fn d3x_dead(st: u64) -> u64 {
    let e = d3x_cr(D3X_ERR);
    if e == 0 && st != V2WD_RUN {
        e = st;
    }
    flush();
    d3_say(bufaddr(d3x_m_err), 48);
    put_num(e);
    put(10);
    flush();
    if e == 0 || e > 255 {
        e = 76;
    }
    exit(e);
    return 0;
}

fn d3x_check() -> u64 {
    let st = v2wd_wait(d3x_pid, 1);
    if st != V2WD_RUN {
        return d3x_dead(st);
    }
    if d3x_cr(D3X_ERR) != 0 {
        // it set its code and is on its way out: its status
        return d3x_dead(v2wd_wait(d3x_pid, 0));
    }
    return 0;
}

// One wait for the stager to take an entry (1 ms at most).
fn d3x_wait1() -> u64 {
    let t = d3x_cr(D3X_TAKEN);
    if t >= d3x_put {
        return 0;
    }
    d3x_check();
    r3s_wait(d3x_cwp(D3X_TAKEN), t, 1000000);
    d3x_n_waits = wadd(d3x_n_waits, 1);
    return 0;
}

// Every published entry finalized.
fn d3x_drain() -> u64 {
    if d3x_on != 1 {
        return 0;
    }
    d3x_n_drain = wadd(d3x_n_drain, 1);
    let it = 0;
    while d3x_cr(D3X_TAKEN) < d3x_put && it < 1000000000 fuel 1000000000 {
        d3x_wait1();
        it = it + 1;
    }
    d3x_check();
    return 0;
}

// The view moved to the stager's newest (every block up to its done epoch
// at least): the table may evict what changed up to it.
fn d3x_advance() -> u64 {
    if d3x_on != 1 {
        return 0;
    }
    let d = d3x_cr(D3X_DONE);
    d3x_vadopt = v2e_adoptions();
    sd2r_advance();
    d3x_v = d;
    v3t_evict_lim(v3t_own(D3_O_EVLIM), wadd(d, 1));
    d3x_n_adv = wadd(d3x_n_adv, 1);
    return 0;
}

// The view at the committed head (every entry finalized first).
fn d3x_sync() -> u64 {
    if d3x_on != 1 {
        return 0;
    }
    d3x_drain();
    return d3x_advance();
}

// Between blocks (state_disk3.tl d3_idle): the view moved on after an
// adoption (its pages and index changed: a merge folded the layers it
// holds) or every 64 commits.
fn d3x_tick() -> u64 {
    if d3x_on != 1 {
        return 0;
    }
    d3x_check();
    d3x_reclaim();
    if v2e_adoptions() != d3x_vadopt || wsub(v3t_epoch, d3x_v) >= 64 {
        return d3x_advance();
    }
    return 0;
}

// A trie's depth moved since r3 started (state_disk3_r3.tl d3s_post): 1
// when it did (r3 is not restarted: no records from now on).
fn d3x_depth_moved() -> u64 {
    if d3x_on != 1 {
        return 0;
    }
    if d3x_cr(D3X_LOADS) != d3x_loads0 {
        d3x_norec = 1;
        return 1;
    }
    return 0;
}

// The committed head's root and block, as the store will hold them.
@span(out32, 32) fn d3x_head_root(out32: u64) -> u64 {
    return v3t_cp32(out32, 32, 0, bufaddr(d3x_hroot), 32, 0);
}

fn d3x_head_block() -> u64 {
    return d3x_hblk;
}

// The store's own root (every entry finalized first): tests.
@span(out32, 32) fn d3x_store_root(out32: u64) -> u64 {
    d3x_drain();
    return v3t_cp32(out32, 32, 0, d3x_croot(), 32, 0);
}

// --- the validator: building and publishing entries ------------------------------------

// The oldest byte still needed: the oldest unfinalized entry's start, or
// from (the entry being built) when none.
// The oldest entry the ring still needs: the stager's next one, or a
// pending r3 fork's P (its catch-up reads [P, put)).
fn d3x_low() -> u64 {
    let t = d3x_cr(D3X_TAKEN);
    let h = d3x_cr(D3X_R3HOLD);
    if h != 0 && wsub(h, 1) < t {
        return wsub(h, 1);
    }
    return t;
}

fn d3x_tail(from: u64) -> u64 {
    let t = d3x_low();
    if t < d3x_alloc {
        return d3x_er(t, 0);
    }
    return from;
}

// Room for n more bytes at the ring's head for an entry started at from:
// waits while the stager frees some; 95 when it cannot (the block and the
// kept chain fill the ring).
fn d3x_room(from: u64, n: u64) -> u64 {
    let it = 0;
    while it < 1000000000 fuel 1000000000 {
        let used = wsub(wadd(d3x_head, n), d3x_tail(from));
        if used <= D3X_AB {
            return 0;
        }
        if d3x_cr(D3X_TAKEN) >= d3x_put {
            flush();
            d3_say(bufaddr(d3x_m_big), 56);
            flush();
            exit(95);
        }
        d3x_wait1();
        it = it + 1;
    }
    exit(95);
    return 0;
}

// n bytes of src appended to the entry started at from.
@span(src, sn) fn d3x_app(from: u64, src: u64, sn: u64, si: u64, n: u64) -> u64 {
    d3x_room(from, n);
    // a forked build child copying a kept entry checks this after its copy
    // (node/state_disk3_kid.tl, d3x_ring_ok)
    d3x_lim = wadd(d3x_head, n);
    d3x_cw(D3X_HMAX, d3x_lim);
    d3x_put_at(d3x_head, src, sn, si, n);
    d3x_head = wadd(d3x_head, n);
    return 0;
}

// Room for an n-byte op at the ring's head of the entry started at from,
// to be written there in place: its offset in the ring, or D3X_AB when it
// would wrap (the caller appends it with d3x_app). The write end is
// published D3X_RSV bytes ahead at a time rather than before each op (a
// later end only makes d3x_ring_ok's check stricter).
const D3X_RSV = 65536;
fn d3x_rsv(from: u64, n: u64) -> u64 {
    if d3x_ar == 0 || n > D3X_RSV {
        exit(95);
    }
    let p = d3x_head % D3X_AB;
    if p > D3X_AB - n {
        return D3X_AB;
    }
    if wadd(d3x_head, n) > d3x_lim {
        d3x_room(from, D3X_RSV);
        d3x_lim = wadd(d3x_head, D3X_RSV);
        d3x_cw(D3X_HMAX, d3x_lim);
    }
    return p;
}

// The op in d3x_ob (its bytes at 8) appended.
fn d3x_app_op(from: u64) -> u64 {
    let n = pf_r64(bufaddr(d3x_ob), D3X_OB, 8);
    if n > D3X_OB {
        exit(95);
    }
    let p = d3x_rsv(from, n);
    if p >= D3X_AB || d3x_ar == 0 {
        return d3x_app(from, bufaddr(d3x_ob), D3X_OB, 0, n);
    }
    rlp_copy_from(d3x_ar, D3X_AB, p, bufaddr(d3x_ob), D3X_OB, 0, n);
    d3x_head = wadd(d3x_head, n);
    return 0;
}

fn d3x_op(kind: u64, n: u64) -> u64 {
    let o = bufaddr(d3x_ob);
    pf_zero(o, D3X_OB);
    pf_w64(o, D3X_OB, 0, kind);
    pf_w64(o, D3X_OB, 8, n);
    return 0;
}

// Account entry e's staging calls (state_disk3.tl d3_stage_a): a wipe as a
// delete (a put after it when it exists again), else a put; its new code
// with it. The ops made.
fn d3x_stage_a(from: u64, e: u64, ep: u64) -> u64 {
    let o = bufaddr(d3x_ob);
    let b = bufaddr(d3x_ab);
    v3t_aget(e, b);
    let ex = v3t_r(b, 112, 0);
    let n = 0;
    if v3t_awipe(e) != 0 || (ex == 0 && v3t_r(v3t_a(e), V3T_AE, 80) == 1) {
        d3x_op(D3X_OPDEL, 72);
        rlp_copy_from(o, D3X_OB, 16, v3t_aaddr(e), 20, 0, 20);
        rlp_copy_from(o, D3X_OB, 40, v3t_ahk(e), 32, 0, 32);
        d3x_app_op(from);
        n = 1;
    }
    if ex == 0 {
        return n;
    }
    d3x_op(D3X_OPPUT, 176);
    rlp_copy_from(o, D3X_OB, 16, v3t_aaddr(e), 20, 0, 20);
    rlp_copy_from(o, D3X_OB, 40, v3t_ahk(e), 32, 0, 32);
    pf_w64(o, D3X_OB, 72, v3t_r(b, 112, 8));
    rlp_copy_from(o, D3X_OB, 80, b, 112, 16, 32);
    rlp_copy_from(o, D3X_OB, 112, b, 112, 48, 32);
    rlp_copy_from(o, D3X_OB, 144, b, 112, 80, 32);
    d3x_app_op(from);
    n = n + 1;
    let c = d3_cfind(mpt_sl(b, 112, 48, 32));
    if c != 0 {
        let ce = d3_ce(c);
        if (v3t_r(ce, D3_CE, 48) & 1) == 0 && v3t_r(ce, D3_CE, 56) != ep {
            v3t_w(ce, D3_CE, 56, ep);
            d3x_op(D3X_OPCODE, 64);
            rlp_copy_from(o, D3X_OB, 16, ce, D3_CE, 0, 32);
            pf_w64(o, D3X_OB, 48, v3t_r(ce, D3_CE, 32));
            pf_w64(o, D3X_OB, 56, v3t_r(ce, D3_CE, 40));
            d3x_app_op(from);
            n = n + 1;
        }
    }
    return n;
}

// Slot entry s's staging call (d3_stage_s) when its account exists: 1, or
// 0. u is s's version in sealed slot x (x's slot list), at the current
// position x: written in place at the ring's head, its value u's own when
// u is s's newest version, x is on and nothing is wiped (what v3t_sget
// reads then), else v3t_sget's.
fn d3x_stage_s(from: u64, s: u64, u: u64, x: u64, xon: u64) -> u64 {
    let a = v3t_sacct(s);
    if a != d3x_ca {
        d3x_ca = a;
        d3x_cx = v3t_aexists(a);
        if d3x_cx != 0 {
            // the op's first 72 bytes, the same for each of a's slots
            let oh = bufaddr(d3x_oh);
            let hk = v3t_ahk(a);
            let ae = v3t_a(a);
            pf_w64(oh, 72, 0, D3X_OPSLOT);
            pf_w64(oh, 72, 8, 168);
            pf_w64(oh, 72, 16, pf_r64(ae, V3T_AE, 24));
            pf_w64(oh, 72, 24, pf_r64(ae, V3T_AE, 32));
            pf_w64(oh, 72, 32, pf_r64(ae, V3T_AE, 40) & 0xFFFFFFFF);
            v3t_cp32(oh, 72, 40, hk, 32, 0);
        }
    }
    if d3x_cx == 0 {
        return 0;
    }
    let p = d3x_rsv(from, 168);
    let sp = v3t_s(s);
    if (pf_r64(sp, V3T_SE, 0) & 4) == 0 {
        v3t_shs(s);
    }
    let q = v3t_sv(u);
    let own = 0;
    if xon == 1 && v3t_nwipe == 0 && pf_r64(sp, V3T_SE, 8) == u && pf_r64(q, V3T_SV, 16) == x {
        own = 1;
    }
    if p >= D3X_AB || d3x_ar == 0 {
        return d3x_stage_s0(from, s);
    }
    v3t_cp32(d3x_ar, D3X_AB, p, bufaddr(d3x_oh), 72, 0);
    v3t_cp32(d3x_ar, D3X_AB, p + 32, bufaddr(d3x_oh), 72, 32);
    pf_w64(d3x_ar, D3X_AB, p + 64, pf_r64(bufaddr(d3x_oh), 72, 64));
    v3t_cp32(d3x_ar, D3X_AB, p + 72, sp, V3T_SE, 64);
    v3t_cp32(d3x_ar, D3X_AB, p + 104, sp, V3T_SE, 96);
    if own == 1 {
        // v3t_sget's read mark, then the value
        pf_w64(sp, V3T_SE, 0, pf_r64(sp, V3T_SE, 0) | 2);
        v3t_cp32(d3x_ar, D3X_AB, p + 136, q, V3T_SV, 40);
    } else {
        v3t_sget(s, mpt_sl(d3x_ar, D3X_AB, p + 136, 32));
    }
    d3x_head = wadd(d3x_head, 168);
    return 1;
}

// d3x_stage_s through d3x_ob (an op that wraps the ring).
fn d3x_stage_s0(from: u64, s: u64) -> u64 {
    let a = v3t_sacct(s);
    if v3t_aexists(a) == 0 {
        return 0;
    }
    let o = bufaddr(d3x_ob);
    d3x_op(D3X_OPSLOT, 168);
    rlp_copy_from(o, D3X_OB, 16, v3t_aaddr(a), 20, 0, 20);
    rlp_copy_from(o, D3X_OB, 40, v3t_ahk(a), 32, 0, 32);
    rlp_copy_from(o, D3X_OB, 72, v3t_sslot32(s), 32, 0, 32);
    rlp_copy_from(o, D3X_OB, 104, v3t_shs(s), 32, 0, 32);
    v3t_sget(s, mpt_sl(o, D3X_OB, 136, 32));
    d3x_app_op(from);
    return 1;
}

// r3's bucket records of close bn appended to the entry started at from,
// in d3s_bk_copy's order (worker by worker), straight from r3's shared area
// where each worker's are one run of R3_BKE-byte records: one copy, where
// d3s_bk_copy into the records' arena and then into the ring made two, a
// record at a time (an entry of a 13k-transaction block is ~13 MB, mostly
// these). Their bytes, or 0 (none, gone, or more than V2F_PCAP).
fn d3x_bk_app(from: u64, bn: u64) -> u64 {
    let n = r3_bk_n(bn);
    if n == R3_SR_NONE || n == 0 || n > V2F_PCAP {
        return 0;
    }
    let w = 0;
    while w < r3_r && w < R3_WMAX fuel 16 {
        if r3_shr(r3_boff(w, bn & 1)) > R3_BKCAP {
            return 0;
        }
        w = w + 1;
    }
    let at = d3x_head;
    let got = 0;
    w = 0;
    while w < r3_r && w < R3_WMAX fuel 16 {
        let bo = r3_boff(w, bn & 1);
        let k = r3_shr(bo);
        if k > 0 {
            d3x_app(from, r3_sh(), R3_SHB, wadd(bo, 64), wmul(k, R3_BKE));
            got = wadd(got, k);
        }
        w = w + 1;
    }
    if v3p_canary == 5 && got > 0 {
        // d3s_bk_copy's canary: the first record's leaf count off by one
        let c = bufaddr(d3x_sv);
        d3x_get_at(wadd(at, 124), c, 32, 0, 1);
        store8(c, load8(c) ^ 1);
        d3x_put_at(wadd(at, 124), c, 32, 0, 1);
    }
    return wmul(got, R3_BKE);
}

// The cache lines of slot entry i (kind 1) or slot version i (kind 2)
// asked for (none for 0): d3x_build's walk. Budget: today's static bound.
@insns(59)
fn d3x_pf(i: u64, kind: u64) -> u64 {
    if i == 0 {
        return 0;
    }
    if kind == 1 {
        let p = v3t_s(i);
        prefetch(p);
        prefetch(wadd(p, 64));
        prefetch(wadd(p, 127));
        return 0;
    }
    let q = v3t_sv(i);
    prefetch(q);
    prefetch(wadd(q, 71));
    return 0;
}

// Sealed slot x's entry built (not published) at the ring's head, from its
// own writes at the current position's values (d3_stage_path(x, its
// parent)), r3's storage roots of close bn already in d3s_srs (srn bytes)
// and its bucket records (none when rec is 0), with root: its number.
@span(root, 32) fn d3x_build(x: u64, bn: u64, srn: u64, rec: u64, root: u64) -> u64 {
    if x >= D3_OV || srn > D3X_SRB {
        exit(95);
    }
    let q = d3x_alloc;
    if wsub(q, d3x_low()) >= D3X_RN - 1 {
        // a full entry table: the oldest ones taken first
        let it = 0;
        while wsub(q, d3x_low()) >= D3X_RN - 1 && it < 1000000000 fuel 1000000000 {
            if d3x_cr(D3X_TAKEN) >= d3x_put {
                exit(95);
            }
            d3x_wait1();
            it = it + 1;
        }
    }
    let from = d3x_head;
    let h = bufaddr(d3x_hd);
    pf_zero(h, D3X_HB);
    d3x_app(from, h, D3X_HB, 0, D3X_HB);
    let ep = v3t_stamp_new();
    let ow = v3t_own(D3_O_STAMP);
    d3x_ca = 0;
    let nops = 0;
    let v = v3t_ov_alist(x);
    let k = 0;
    while v != 0 && k < V3T_AVMAX fuel V3T_AVMAX {
        let e = v3t_av_ent(v);
        if v3t_stamp(ow, 1, e, ep) == 1 {
            nops = wadd(nops, d3x_stage_a(from, e, ep));
        }
        v = v3t_av_next(v);
        k = k + 1;
    }
    // the slot list is a chain through the versions: each step asks for
    // the version two ahead and the entry one ahead before this one's work
    let xon = 0;
    if x < V3T_OV {
        xon = v3t_on[x];
    }
    let u = v3t_ov_slist(x);
    let s = 0;
    let un = 0;
    if u != 0 {
        s = v3t_sv_ent(u);
        un = v3t_sv_next(u);
        d3x_pf(un, 2);
    }
    let k2 = 0;
    while u != 0 && k2 < V3T_SVMAX fuel V3T_SVMAX {
        let s2 = 0;
        let un2 = 0;
        if un != 0 {
            s2 = v3t_sv_ent(un);
            un2 = v3t_sv_next(un);
            d3x_pf(s2, 1);
            d3x_pf(un2, 2);
        }
        if v3t_stamp(ow, 2, s, ep) == 1 {
            nops = wadd(nops, d3x_stage_s(from, s, u, x, xon));
        }
        u = un;
        s = s2;
        un = un2;
        k2 = k2 + 1;
    }
    let opb = wsub(d3x_head, wadd(from, D3X_HB));
    if srn > 0 {
        d3x_app(from, mpt_sl(bufaddr(d3s_srs), 75497472, 0, srn), srn, 0, srn);
    }
    // r3's bucket records of the close, straight from r3's area
    let bkn = 0;
    if rec == 1 && d3x_norec == 0 {
        let got = d3x_bk_app(from, bn);
        if got > 0 {
            d3s_n_bk = wadd(d3s_n_bk, got / D3S_BKE);
        }
        bkn = got;
    }
    if bkn == 0 {
        d3s_n_bkx = wadd(d3s_n_bkx, 1);
    }
    pf_w64(h, D3X_HB, 0, d3_onum[x]);
    pf_w64(h, D3X_HB, 16, nops);
    pf_w64(h, D3X_HB, 24, opb);
    pf_w64(h, D3X_HB, 32, srn);
    pf_w64(h, D3X_HB, 40, bkn);
    rlp_copy_from(h, D3X_HB, 64, root, 32, 0, 32);
    d3x_put_at(from, h, D3X_HB, 0, D3X_HB);
    d3x_ew(q, 0, from);
    d3x_ew(q, 1, wsub(d3x_head, from));
    d3x_ew(q, 2, d3_onum[x]);
    d3x_alloc = wadd(q, 1);
    d3x_n_built = wadd(d3x_n_built, 1);
    d3x_n_bytes = wadd(d3x_n_bytes, wsub(d3x_head, from));
    d3x_lastn = wsub(d3x_head, from);
    return q;
}

// An xe block's entry built (not published) at the ring's head
// (node/state_disk3_xe.tl d3_commit): no ops, its ws range [off, off + n)
// in the header for the stager to stage from xe's ring and key table
// itself, then r3's storage roots (srn bytes) and bucket records (bkn) of
// its close, its number and root.
@span(srs, srn, bk, bkn, root, 32) fn d3x_build_xe(num: u64, off: u64, n: u64, srs: u64, srn: u64, bk: u64, bkn: u64, root: u64) -> u64 {
    if srn > D3X_SRB || bkn > D3S_BKA {
        exit(95);
    }
    let q = d3x_alloc;
    let it = 0;
    while wsub(q, d3x_low()) >= D3X_RN - 1 && it < 1000000000 fuel 1000000000 {
        if d3x_cr(D3X_TAKEN) >= d3x_put {
            exit(95);
        }
        d3x_wait1();
        it = it + 1;
    }
    let from = d3x_head;
    let h = bufaddr(d3x_hd);
    pf_zero(h, D3X_HB);
    d3x_app(from, h, D3X_HB, 0, D3X_HB);
    if srn > 0 {
        d3x_app(from, srs, srn, 0, srn);
    }
    if bkn > 0 {
        d3x_app(from, bk, bkn, 0, bkn);
        d3s_n_bk = wadd(d3s_n_bk, bkn / D3S_BKE);
    } else {
        d3s_n_bkx = wadd(d3s_n_bkx, 1);
    }
    pf_w64(h, D3X_HB, 0, num);
    pf_w64(h, D3X_HB, 32, srn);
    pf_w64(h, D3X_HB, 40, bkn);
    pf_w64(h, D3X_HB, 48, D3X_FXE);
    rlp_copy_from(h, D3X_HB, 64, root, 32, 0, 32);
    pf_w64(h, D3X_HB, 96, off);
    pf_w64(h, D3X_HB, 104, n);
    d3x_put_at(from, h, D3X_HB, 0, D3X_HB);
    d3x_ew(q, 0, from);
    d3x_ew(q, 1, wsub(d3x_head, from));
    d3x_ew(q, 2, num);
    d3x_alloc = wadd(q, 1);
    d3x_n_built = wadd(d3x_n_built, 1);
    d3x_n_bytes = wadd(d3x_n_bytes, wsub(d3x_head, from));
    d3x_lastn = wsub(d3x_head, from);
    return q;
}

// Entry q published for the commit that makes epoch ep (the oldest built
// one not published: kept slots commit in their chain's order), slot x the
// head after it (root at its root).
@span(root, 32) fn d3x_publish(q: u64, ep: u64, root: u64) -> u64 {
    if q != d3x_put || q >= d3x_alloc {
        exit(95);
    }
    let h = bufaddr(d3x_hd);
    pf_w64(h, 8, 0, ep);
    d3x_put_at(wadd(d3x_er(q, 0), 8), h, 8, 0, 8);
    d3x_ew(q, 3, ep);
    d3x_hblk = d3x_er(q, 2);
    v3t_cp32(bufaddr(d3x_hroot), 32, 0, root, 32, 0);
    d3x_put = wadd(q, 1);
    d3x_cw(D3X_PUT, d3x_put);
    r3s_wake(d3x_cwp(D3X_PUT));
    return 0;
}

// Built entries from q on dropped (popped kept slots: the chain's top, so
// the ring's end).
fn d3x_cut(q: u64) -> u64 {
    if q < d3x_put || q >= d3x_alloc {
        return 0;
    }
    d3x_n_cut = wadd(d3x_n_cut, wsub(d3x_alloc, q));
    // published before the head moves back (node/state_disk3_kid.tl, d3x_ring_ok;
    // each verifier workers' hand its own: node/state_disk3_par.tl d3w_cut)
    let at = d3x_er(q, 0);
    if at < d3x_cr(D3X_CUTLO) {
        d3x_cw(D3X_CUTLO, at);
    }
    d3w_cut(at);
    d3x_head = at;
    d3x_alloc = q;
    return 0;
}

// --- the forked build child's view of kept entries (node/state_disk3_kid.tl) ---------------

// Kept slot x's entry (built at its keep, not published: x is pending) into
// out: its ops' first byte (absolute), their bytes and their count. 0, or 1
// when x has none (no stager, or x was not built: the caller exports it).
@span(out, 24) fn d3x_kentry(x: u64, out: u64) -> u64 {
    if d3x_on != 1 || x >= D3_OV {
        return 1;
    }
    let q = d3x_kq[x];
    if q < d3x_put || q >= d3x_alloc || d3x_er(q, 2) != d3_onum[x] {
        return 1;
    }
    let h = bufaddr(d3x_hd);
    let pos = d3x_er(q, 0);
    d3x_get_at(pos, h, D3X_HB, 0, D3X_HB);
    pf_w64(out, 24, 0, wadd(pos, D3X_HB));
    pf_w64(out, 24, 8, pf_r64(h, D3X_HB, 24));
    pf_w64(out, 24, 16, pf_r64(h, D3X_HB, 16));
    return 0;
}

// At a build child's arm, before its entries are read: no cut since.
fn d3x_kid_arm() -> u64 {
    if d3x_on != 1 || d3x_c == 0 {
        return 0;
    }
    return d3x_cw(D3X_CUTLO, 18446744073709551615);
}

// The lowest position a cut moved the head back to since the last arm
// (18446744073709551615: none; 0 with no stager).
fn d3x_cutlo() -> u64 {
    if d3x_on != 1 || d3x_c == 0 {
        return 0;
    }
    return d3x_cr(D3X_CUTLO);
}

// In a forked build child, after copying the ring's bytes [smin, emax)
// (absolute positions) of entries handed at its arm: 1 when none of them
// can have been written since. A byte is rewritten only after a cut moves
// the head back to or below it (the cut's position published before the
// head moves, the lowest since the arm) or once the head passes it by the
// ring's size (the write end published before each write, d3x_app), so a
// copy made before both words were read is the entries' when no cut went
// below emax and the write end is within a ring of smin. Entries above the
// child's (another fork's kept slots, popped) do not stop it.
fn d3x_ring_ok(smin: u64, emax: u64) -> u64 {
    if d3x_c == 0 {
        return 0;
    }
    if d3x_cr(D3X_CUTLO) < emax {
        return 0;
    }
    if d3x_cr(D3X_HMAX) > wadd(smin, D3X_AB) {
        return 0;
    }
    return 1;
}

// TL_D3C_CAN=3 (tests): a cut to position 0 published with nothing cut, so
// a build child copying entries meets a moved ring.
fn d3x_kid_bump() -> u64 {
    if d3x_on != 1 || d3x_c == 0 {
        return 0;
    }
    return d3x_cw(D3X_CUTLO, 0);
}

// --- r3 restarted under the stager ----------------------------------------------------

// The validator: the stager asked to fork nw workers (flush_ops fl) over
// its own store, not waited for: the request's number (d3x_r3_acked says
// when it answered; D3X_R3P is then the first entry their pages lack).
fn d3x_r3_post(nw: u64, fl: u64) -> u64 {
    let n = wadd(d3x_cr(D3X_R3ACK), 1);
    d3x_cw(D3X_R3ARG, nw);
    d3x_cw(D3X_R3FL, fl);
    d3x_cw(D3X_R3REQ, n);
    r3s_wake(d3x_cwp(D3X_PUT));
    return n;
}

// 1 once the stager answered request n (its workers forked, waiting).
fn d3x_r3_acked(n: u64) -> u64 {
    d3x_check();
    if d3x_cr(D3X_R3ACK) == n {
        return 1;
    }
    return 0;
}

// The validator's side of a switch: worker w's pid and reader slot from
// the stager's answer.
fn d3x_npid(w: u64) -> u64 {
    return d3x_cr(D3X_NPID + 8 * (w & 15));
}

fn d3x_nslot(w: u64) -> u64 {
    return d3x_cr(D3X_NSLOT + 8 * (w & 15));
}

fn d3x_vslot_set(w: u64, s: u64) -> u64 {
    return d3x_cw(D3X_VSLOT + 8 * (w & 15), s);
}

// The new workers start (request n's): the stager reaps the old ones and
// releases their slots when it sees it.
fn d3x_r3_go(n: u64) -> u64 {
    // bucket records again: the new workers learned every trie's depth at
    // the fork, so only a load after it stops them (d3x_depth_moved)
    d3x_loads0 = d3x_cr(D3X_R3LD);
    d3x_norec = 0;
    d3x_cw(D3X_R3HOLD, 0);
    d3x_cw(D3X_R3GO, n);
    r3s_wake(d3x_cwp(D3X_R3GO));
    r3s_wake(d3x_cwp(D3X_PUT));
    return 0;
}


// The read-only table for r3's workers: every shared, writable map the
// store made before the stager forked, but r3's own region and v2's reader
// pins (the delta control page, the epoch table), which a worker's hold
// writes. A region not mapped here is left out.
fn d3x_ro_add(a: u64, n: u64) -> u64 {
    if a == 0 || n == 0 || d3x_ron >= 32 {
        return 0;
    }
    pf_w64(bufaddr(d3x_ro), 512, wmul(d3x_ron, 16), a);
    pf_w64(bufaddr(d3x_ro), 512, wadd(wmul(d3x_ron, 16), 8), n);
    d3x_ron = wadd(d3x_ron, 1);
    return 0;
}

fn d3x_ro_fill() -> u64 {
    d3x_ron = 0;
    d3x_ro_add(v3t_aslab, V3T_ASLAB);
    d3x_ro_add(v3t_sslab, V3T_SSLAB);
    d3x_ro_add(v3t_avslab, V3T_AVSLAB);
    d3x_ro_add(v3t_svslab, V3T_SVSLAB);
    d3x_ro_add(v3t_jslab, V3T_JSLAB);
    d3x_ro_add(v3t_aix, V3T_AIXB);
    d3x_ro_add(v3t_six, V3T_SIXB);
    d3x_ro_add(v3t_hdr, V3T_HDB);
    d3x_ro_add(d3_cix, D3_CIXB);
    d3x_ro_add(d3_cent, D3_CEB);
    d3x_ro_add(d3_cb, D3_CBYTES);
    d3x_ro_add(d3h_mem, D3H_M);
    d3x_ro_add(d3hf_mem, D3HF_M);
    d3x_ro_add(d3x_c, D3X_CRB);
    d3x_ro_add(d3x_ar, D3X_AB);
    d3x_ro_add(v2l_ar, V2L_ARB);
    d3x_ro_add(v2l_tab, V2L_TB);
    d3x_ro_add(v2g_xb, V2G_XB);
    d3x_ro_add(v2k_buf, V2K_XB);
    d3x_ro_add(v2r_sj, V2R_JB);
    d3x_ro_add(v2r_sl, V2R_LB);
    d3x_ro_add(v2r_srf, V2R_RB);
    d3x_ro_add(v2r_so, V2R_OB);
    d3x_ro_add(v2r_sh, V2R_HB);
    d3x_ro_add(v2r_xj, V2R_JB);
    d3x_ro_add(v2r_xl, V2R_LB);
    d3x_ro_add(v2r_xrf, V2R_RB);
    d3x_ro_add(v2r_xo, V2R_OB);
    d3x_ro_add(v2r_xh, V2R_HB);
    d3x_ro_add(v3p_side, V3P_SB);
    d3x_ro_add(v3p_lw, V3P_LWB);
    d3x_ro_add(v3p_lwo, V3P_LOB);
    return d3x_ron;
}

// The stager, for d3x_r3_fork: every finalized layer merged into the pages
// and adopted, so no layer is left (the new workers' provider reads the
// pages alone). A merge in flight (forked by v2m_after) is waited for and
// adopted first: a second merge beside it would take the same free pages
// (the free list at its fork) and flip the same superblock. Then one merge
// of every layer left, forked and adopted as the stager's own merges are
// (in-line on the simulated device). 0, or the stager fails.
fn d3x_r3_settle() -> u64 {
    d3x_rc(v2m_poll(1), 9);
    if v2l_fcount() != 0 {
        if v2wd_can_fork() == 0 {
            d3x_rc(v2m_merge(), 9);
        } else {
            d3x_rc(v2m_start(), 9);
            d3x_rc(v2m_poll(1), 9);
        }
    }
    if v2l_fcount() != 0 {
        return d3x_fail(97);
    }
    return 0;
}

// The stager, at entry q (every entry before it finalized): r3's next
// workers forked over its store while the validator's current ones go on
// rooting. Every layer is merged into the pages (d3x_r3_settle), new
// reader slots reserved, the workers forked, each waiting for the
// validator's switch (D3X_R3GO) before it touches r3's rings; their pids
// and slots, P = q and the ring's hold on [P, put) published, then ACK.
// The current workers' pids and slots are kept: d3x_r3_old reaps and
// releases them after the switch (they stop on the validator's STOP).
fn d3x_r3_fork(q: u64) -> u64 {
    let req = d3x_cr(D3X_R3REQ);
    let nw = d3x_cr(D3X_R3ARG);
    let fl = d3x_cr(D3X_R3FL);
    let t0 = r3s_now();
    if nw < 1 || nw > 16 {
        return d3x_fail(97);
    }
    // an earlier set's leftovers first (a switch this loop has not handled)
    d3x_r3_old();
    let w = 0;
    while w < 16 fuel 16 {
        d3x_opid[w] = r3_pid[w];
        r3_pid[w] = 0;
        d3x_oslot[w] = v3p_slot[w];
        v3p_slot[w] = 0;
        w = w + 1;
    }
    d3x_ogo = req;
    let t1 = r3s_now();
    let t2 = t1;
    d3x_r3_settle();
    let t3 = r3s_now();
    w = 0;
    while w < 16 fuel 16 {
        d3x_cw(D3X_NPID + 8 * w, 0);
        d3x_cw(D3X_NSLOT + 8 * w, 0);
        w = w + 1;
    }
    w = 0;
    while w < nw && w < 16 fuel 16 {
        let ns = v2e_reserve_gen();
        if ns == 0 {
            return d3x_fail(97);
        }
        v3p_slot[w] = ns;
        d3x_cw(D3X_NSLOT + 8 * w, ns);
        w = w + 1;
    }
    let ron = 0;
    if d3x_ro_on == 1 {
        ron = d3x_ro_fill();
    }
    if d3s_xcan == 3 {
        // the canary: r3's own region read-only too, so every worker
        // faults at its first write (the validator must name the signal)
        d3x_ro_add(r3_sh(), R3_SHB);
        ron = d3x_ron;
    }
    d3x_cw(D3X_R3HOLD, wadd(q, 1));
    d3x_cw(D3X_R3LD, v2g_stat(11));
    if r3_fork_workers(nw, fl, bufaddr(d3x_ro), ron, d3x_cwp(D3X_R3GO), req) != 0 {
        return d3x_fail(97);
    }
    w = 0;
    while w < nw && w < 16 fuel 16 {
        d3x_cw(D3X_NPID + 8 * w, r3_pid[w]);
        w = w + 1;
    }
    let t4 = r3s_now();
    d3x_cw(D3X_TREAP, wsub(t1, t0) / 1000);
    d3x_cw(D3X_TREL, wsub(t2, t1) / 1000);
    d3x_cw(D3X_TSET, wsub(t3, t2) / 1000);
    d3x_cw(D3X_TFORK, wsub(t4, t3) / 1000);
    d3x_cw(D3X_R3P, q);
    d3x_cw(D3X_R3ACK, req);
    r3s_wake(d3x_cwp(D3X_R3ACK));
    return 0;
}

var d3x_opid: [u64; 16];            // the stager: the workers a fork replaces, until the switch
var d3x_oslot: [u64; 16];           // their reader slots
var d3x_ogo: u64;                   // the request that replaces them (0: none pending)

// The stager, once the validator switched to the newest workers (or before
// another fork): the ones they replaced reaped (each stopped on the
// validator's STOP, or was killed; 10 s at most, the rest counted in
// D3X_R3UNR) and their reader slots released, with the validator's own
// open-time ones it named (D3X_VSLOT). Between a fork and its switch, the
// old workers that exit are reaped as they go (a dead one must vanish for
// the validator's r3_wdead).
fn d3x_r3_old() -> u64 {
    if d3x_ogo == 0 {
        return 0;
    }
    if d3x_cr(D3X_R3GO) < d3x_ogo {
        let w = 0;
        while w < 16 fuel 16 {
            let pid = d3x_opid[w];
            if pid != 0 && r3s_reap(pid, 1) == pid {
                d3x_opid[w] = 0;
            }
            w = w + 1;
        }
        return 0;
    }
    let t = 0;
    let left = 1;
    while left > 0 && t < 10000 fuel 10000 {
        left = 0;
        let x = 0;
        while x < 16 fuel 16 {
            let pid = d3x_opid[x];
            if pid != 0 {
                if r3s_reap(pid, 1) == pid {
                    d3x_opid[x] = 0;
                } else {
                    left = wadd(left, 1);
                }
            }
            x = x + 1;
        }
        if left > 0 {
            r3s_wait(d3x_cwp(D3X_R3ACK), d3x_cr(D3X_R3ACK), 1000000);
        }
        t = t + 1;
    }
    d3x_cw(D3X_R3UNR, wadd(d3x_cr(D3X_R3UNR), left));
    let w = 0;
    while w < 16 fuel 16 {
        d3x_opid[w] = 0;
        if d3x_oslot[w] != 0 {
            v2e_release(d3x_oslot[w]);
            d3x_oslot[w] = 0;
        }
        let vs = d3x_cr(D3X_VSLOT + 8 * w);
        if vs != 0 {
            v2e_release(vs);
            d3x_cw(D3X_VSLOT + 8 * w, 0);
        }
        w = w + 1;
    }
    d3x_ogo = 0;
    return 0;
}

// --- the stager -------------------------------------------------------------------------

fn d3x_fail(code: u64) -> u64 {
    d3x_cw(D3X_ERR, code);
    r3s_wake(d3x_cwp(D3X_TAKEN));
    flush();
    r3s_exit(code);
    return 0;
}

fn d3x_rc(rc: u64, tag: u64) -> u64 {
    if rc != 0 {
        d3x_cw(D3X_ERR, 90 + rc % 10);
        r3s_wake(d3x_cwp(D3X_TAKEN));
        d3_rc(rc, tag);
    }
    return 0;
}

// Entry q staged and finalized.
fn d3x_apply(q: u64) -> u64 {
    let t0 = r3s_now();
    let pos = d3x_er(q, 0);
    let h = bufaddr(d3x_hd);
    d3x_get_at(pos, h, D3X_HB, 0, D3X_HB);
    let block = pf_r64(h, D3X_HB, 0);
    let ep = pf_r64(h, D3X_HB, 8);
    let nops = pf_r64(h, D3X_HB, 16);
    let opb = pf_r64(h, D3X_HB, 24);
    let srn = pf_r64(h, D3X_HB, 32);
    let bkn = pf_r64(h, D3X_HB, 40);
    if srn > D3X_SRB || bkn > D3S_BKA {
        return d3x_fail(95);
    }
    v2_abort();
    let o = bufaddr(d3x_ob);
    let p = wadd(pos, D3X_HB);
    let i = 0;
    while i < nops && i < 4294967296 fuel 4294967296 {
        d3x_get_at(p, o, D3X_OB, 0, 16);
        let kind = pf_r64(o, D3X_OB, 0);
        let n = pf_r64(o, D3X_OB, 8);
        if n < 16 || n > D3X_OB {
            return d3x_fail(95);
        }
        d3x_get_at(wadd(p, 16), o, D3X_OB, 16, n - 16);
        if kind == D3X_OPDEL {
            d3x_rc(v2_del_account_h(mpt_sl(o, D3X_OB, 16, 20), mpt_sl(o, D3X_OB, 40, 32)), 1);
        } else if kind == D3X_OPPUT {
            d3x_rc(v2_put_account_h(mpt_sl(o, D3X_OB, 16, 20), mpt_sl(o, D3X_OB, 40, 32), pf_r64(o, D3X_OB, 72), mpt_sl(o, D3X_OB, 80, 32), mpt_sl(o, D3X_OB, 112, 32), mpt_sl(o, D3X_OB, 144, 32)), 2);
        } else if kind == D3X_OPCODE {
            let cl = pf_r64(o, D3X_OB, 56);
            d3x_rc(v2_put_code(mpt_sl(o, D3X_OB, 16, 32), d3_cbytes(pf_r64(o, D3X_OB, 48), cl), cl), 5);
        } else if kind == D3X_OPSLOT {
            d3x_rc(v2_put_slot_hh(mpt_sl(o, D3X_OB, 16, 20), mpt_sl(o, D3X_OB, 40, 32), mpt_sl(o, D3X_OB, 72, 32), mpt_sl(o, D3X_OB, 104, 32), mpt_sl(o, D3X_OB, 136, 32)), 3);
        } else {
            return d3x_fail(95);
        }
        p = wadd(p, n);
        i = i + 1;
    }
    if wsub(p, wadd(pos, D3X_HB)) != opb {
        return d3x_fail(95);
    }
    if (pf_r64(h, D3X_HB, 48) & D3X_FXE) != 0 {
        // an xe block: its writes from xe's ring and key table
        // (node/state_disk3_xe.tl)
        d3x_rc(d3e_stx_stage(pf_r64(h, D3X_HB, 96), pf_r64(h, D3X_HB, 104)), 8);
    }
    let srs = mpt_sl(bufaddr(d3s_srs), 75497472, 0, 75497472);
    if srn > 0 {
        d3x_get_at(p, mpt_sl(srs, 75497472, 0, srn), srn, 0, srn);
        p = wadd(p, srn);
    }
    if bkn > 0 {
        d3x_get_at(p, d3s_bkat(0, bkn), bkn, 0, bkn);
        if v2g_buckets(block, d3s_bkat(0, bkn), bkn) != 0 {
            v2g_buckets(block, bufaddr(d3x_sv), 0);
        }
        d3x_cw(D3X_NREC, wadd(d3x_cr(D3X_NREC), bkn / D3S_BKE));
    } else {
        v2g_buckets(block, bufaddr(d3x_sv), 0);
    }
    // the admission side table's write horizon (store/v3_pf.tl)
    v3p_note_staged();
    d3x_cw(D3X_STARTED, ep);
    let rc = v2_finalize_given(block, mpt_sl(h, D3X_HB, 64, 32), mpt_sl(srs, 75497472, 0, srn), srn);
    if rc == 19 {
        d3x_cw(D3X_ERR, 73);
        d3s_agree(rc, block);
    }
    d3x_rc(rc, 6);
    v2_root(d3x_croot());
    d3x_cw(D3X_DBLK, v2_block());
    d3x_cw(D3X_LOADS, v2g_stat(11));
    d3x_cw(D3X_DONE, ep);
    d3x_cw(D3X_NS, wadd(d3x_cr(D3X_NS), wsub(r3s_now(), t0)));
    return 0;
}

// The stager's loop (it never returns: it dies with the node).
fn d3x_child(ppid: u64) -> u64 {
    v2wd_pdeath(ppid);
    d3x_on = 2;
    v2l_set_owner(r3s_getpid());
    // the pids in r3_pid are the validator's workers, not this process's
    // children: once they exit their pids can be a child of the stager's
    // own (a merge), whose status r3_reap_forked would take; the reader
    // slots in v3p_slot are the validator's too (it names them at a fork)
    let w = 0;
    while w < 16 fuel 16 {
        r3_pid[w] = 0;
        v3p_slot[w] = 0;
        w = w + 1;
    }
    let q = d3x_cr(D3X_TAKEN);
    let it = 0;
    while it < 18446744073709551615 fuel 18446744073709551615 {
        r3_reap_forked();
        d3x_cw(D3X_WDN, r3_reaped(0));
        d3x_cw(D3X_WDPID, r3_reaped(1));
        d3x_cw(D3X_WDST, r3_reaped(2));
        if d3x_slow > 0 && q < d3x_cr(D3X_PUT) {
            r3s_wait(d3x_cwp(D3X_ERR), d3x_cr(D3X_ERR), wmul(d3x_slow, 1000000));
        }
        if d3x_cr(D3X_R3REQ) > d3x_cr(D3X_R3ACK) {
            d3x_r3_fork(q);
        }
        d3x_r3_old();
        let p = d3x_cr(D3X_PUT);
        if q < p {
            d3x_apply(q);
            q = wadd(q, 1);
            d3x_cw(D3X_TAKEN, q);
            r3s_wake(d3x_cwp(D3X_TAKEN));
        } else {
            r3s_wait(d3x_cwp(D3X_PUT), p, 100000000);
        }
        it = it + 1;
    }
    r3s_exit(0);
    return 0;
}

// --- the store's open ---------------------------------------------------------------------

// At the end of sb_store_load (r3 started, every reader slot the node
// needs reserved, nothing in flight): the stager forked when TL_D3_STX=1
// and r3 roots with forked workers. The validator then reads v2 as a
// forked reader.
fn d3x_open() -> u64 {
    d3x_on = 0;
    if d3_env_num(bufaddr(d3x_key), 10, 0, 0) != 1 || d3s_up != 1 || d3s_inl != 0 || d3_store != 1 {
        return 0;
    }
    d3x_slow = d3_env_num(bufaddr(d3x_k_slow), 12, 0, 0);
    d3x_ro_on = d3_env_num(bufaddr(d3x_k_ro), 10, 1, 0);
    if d3x_slow > 1000 {
        d3x_slow = 1000;
    }
    if d3x_c == 0 {
        d3x_c = r3s_shm(D3X_CRB);
    }
    if d3x_ar == 0 {
        d3x_ar = r3s_shm(D3X_AB);
    }
    let slot = v2e_reserve();
    if slot == 0 {
        return 0;
    }
    d3x_slot = slot;
    v2_root(bufaddr(d3x_hroot));
    d3x_hblk = v2_block();
    pf_zero(d3x_cbase(), D3X_CRB);
    d3x_cw(D3X_CUTLO, 18446744073709551615);
    let ep = v3t_epoch;
    d3x_cw(D3X_STARTED, ep);
    d3x_cw(D3X_DONE, ep);
    d3x_cw(D3X_DBLK, d3x_hblk);
    v2_root(d3x_croot());
    d3x_loads0 = v2g_stat(11);
    d3x_cw(D3X_LOADS, d3x_loads0);
    d3x_head = 0;
    d3x_alloc = 0;
    d3x_put = 0;
    d3x_norec = 0;
    d3x_pz = 0;
    d3x_pa = 0;
    // the ring's first window present before anything forks (d3x_reclaim
    // keeps it ahead of the head from then on)
    if d3x_ar != 0 {
        v3t_populate(d3x_ar, D3X_AB, 0, D3X_POPW);
        d3x_pa = D3X_POPW;
    }
    d3x_punch = d3_env_num(bufaddr(d3x_kpunch), 13, 67108864, 0);
    d3x_pcan = d3_env_num(bufaddr(d3x_kpcan), 12, 0, 0);
    flush();
    let me = d3_getpid();
    let pid = r3s_fork();
    if pid == 0 {
        d3x_child(me);
        r3s_exit(0);
    }
    if pid >= 9223372036854775808 {
        v2e_release(slot);
        d3x_slot = 0;
        return 0;
    }
    d3x_pid = pid;
    d3x_cw(D3X_SPID, pid);
    // the store's shared regions are the stager's to write from here on
    v2l_set_owner(pid);
    d3x_on = 1;
    sd2r_start(slot);
    d3x_v = ep;
    d3x_vadopt = v2e_adoptions();
    v3t_evict_lim(v3t_own(D3_O_EVLIM), wadd(ep, 1));
    d3_say(bufaddr(d3x_m_on), 40);
    put_num(pid);
    put(10);
    return 0;
}

// The mempool process (node/state_disk3_rd.tl d3r_pin): epoch ev's block
// finalized by the stager before a view of the store is taken.
fn d3x_pin_wait(ev: u64) -> u64 {
    if d3x_on != 1 {
        return 0;
    }
    let it = 0;
    while d3x_cr(D3X_DONE) < ev && it < 100000000 fuel 100000000 {
        v2wd_nap(20);
        it = it + 1;
    }
    if d3x_cr(D3X_DONE) < ev {
        exit(98);
    }
    return 0;
}

// The stager's epochs for a reader whose view lags the table
// (node/state_disk3_rd.tl TL_D3R_LAG): the last it finalized (a view taken
// after reading it holds every block up to it) and the one it is
// finalizing (a view taken before reading it holds none past it).
fn d3x_done() -> u64 {
    return d3x_cr(D3X_DONE);
}

fn d3x_started() -> u64 {
    return d3x_cr(D3X_STARTED);
}

// The mempool process: a read of the store at the view taken for epoch ev
// holds when the stager has not started a later block (its view is ev's).
fn d3x_miss_ok(ev: u64) -> u64 {
    if d3x_cr(D3X_STARTED) != ev {
        return 0;
    }
    return 1;
}

// Counters: 0 on, 1 built, 2 published from a keep, 3 from staging, 4 cut,
// 5 drains, 6 advances, 7 ring waits, 8 bytes, 9 stager ms finalizing, 10
// records the stager handed, 11 entries taken, 12 r3 restarts it forked, 13
// records their catch-ups streamed, 14 old workers left unreaped at a fork,
// 15 ring bytes given back, 16 ring bytes not taken yet (the head past the
// oldest entry still needed).
fn d3x_stat(i: u64) -> u64 {
    if i == 0 {
        return d3x_on;
    }
    if d3x_c == 0 {
        return 0;
    }
    if i == 1 {
        return d3x_n_built;
    }
    if i == 2 {
        return d3x_n_kpub;
    }
    if i == 3 {
        return d3x_n_fpub;
    }
    if i == 4 {
        return d3x_n_cut;
    }
    if i == 5 {
        return d3x_n_drain;
    }
    if i == 6 {
        return d3x_n_adv;
    }
    if i == 7 {
        return d3x_n_waits;
    }
    if i == 8 {
        return d3x_n_bytes;
    }
    if i == 9 {
        return d3x_cr(D3X_NS) / 1000000;
    }
    if i == 10 {
        return d3x_cr(D3X_NREC);
    }
    if i == 12 {
        return d3s_n_xrest;
    }
    if i == 13 {
        return d3s_n_xcatch;
    }
    if i == 14 {
        return d3x_cr(D3X_R3UNR);
    }
    if i == 15 {
        return d3x_n_punched;
    }
    if i == 16 {
        return wsub(d3x_head, d3x_tail(d3x_head));
    }
    return d3x_cr(D3X_TAKEN);
}

// "stx built= kpub= fpub= cut= drains= advances= waits= bytes= stms= rec=
// taken= xrest= xcat= unreaped= punched=" (tests: tests/node/state_disk3/run.sh reads it; state_disk3_r3.tl
// d3s_report prints it after r3's line).
var d3x_words: [u8; 144] = "stx built=| kpub=| fpub=| cut=| drains=| advances=| waits=| bytes=| stms=| rec=| taken=| xrest=| xcat=| unreaped=| punched=|";

fn d3x_report() -> u64 {
    if d3x_on != 1 {
        return 0;
    }
    let k = 0;
    let i = 0;
    while k < 15 fuel 15 {
        while i < 144 && d3x_words[i] != '|' fuel 144 {
            put(d3x_words[i]);
            i = i + 1;
        }
        if i < 144 {
            i = i + 1;
        }
        put_num(d3x_stat(k + 1));
        k = k + 1;
    }
    put(10);
    flush();
    return 0;
}
