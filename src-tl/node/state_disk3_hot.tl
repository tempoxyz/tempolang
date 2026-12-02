// state_disk3_hot.tl: the expiring-nonce precompile's ring and seen set as
// STATE_FILES=disk3's miss answer (prefix d3h_; docs/engine/disk3.md 9),
// over store/v2.tl's generic v2q_* tables, the store half of
// node/state_disk2_hot.tl (29247689) unchanged. Every transaction with an
// expiring nonce reads, under the Nonce precompile 0x4e4f4e4345 00..,
// seen[new hash], the ring slot at the pointer ring[ptr] and
// seen[ring[ptr]]: slots the record table has not held since the ring last
// came round (3,000,000 of them from T11), so store reads on the node's
// thread. Held here: ring[i] for every i below the capacity (by index) and
// seen[h] for every hash h in the ring (an open-addressing table of hashed
// slots naming value entries), read in two passes over the owner's pages
// (v2q_scan) by a builder forked at open over a v2 reader slot
// (node/state_disk2_rd.tl, finalized layers only) while the node runs;
// misses go to the store until it is adopted.
//
// The answer of a record-table MISS on the owner (node/state_disk3.tl
// d3_slot, before v2_slot), never a read of the state: a miss is a key no
// pending block wrote, whose answer must be the finalized value, and these
// tables hold the finalized values of
//   - every slot the seen table names (its value);
//   - ring[i], for i the pointer (predicted one past the last ring slot
//     answered, else the pointer slot as the position sees it);
//   - seen[ring[i]] of the ring slot just answered when the seen table
//     does not name it: zero (seen[h] is nonzero only while h is in the
//     ring, and the table names every nonzero one);
//   - seen[h] of a new hash h, a slot the seen table does not name that
//     the handler noted as a seen slot (node/handler.tl hd_seen_note, the
//     slots selection and the expiring-nonce mark hash): zero, likewise;
// anything else (2D nonces) goes to the store.
// The table's version chains, overlays and journal hold every pending
// write of those slots as they hold any slot's; the answer becomes the
// entry's committed value as any fill does.
//
// Sync: a committed value leaves the record table only at an eviction, so
// before each one (d3_idle) the ring slots committed since the last sync
// (the committed pointer then to the committed pointer now) and the seen
// slots of the hashes they held and hold are written into the tables from
// the entries' committed values; a key written since is resident until
// then (only eviction drops entries, and a version is never evicted). A
// ring that may have come round (as many slot entries on the owner as the
// ring holds) is read again after the eviction (in this process, its kept
// layers popped first). A committed destroy of the precompile (no chain
// makes one; the differential workload does) drops the tables (off 12). Only the store's owner process answers: the split
// mempool process and the builder read the store; the mempool process
// answers a noted seen slot from these tables under a generation word
// this file's owner publishes (node/state_disk3_rds.tl).
//
// The clean-ring token (d3h_tok, d3h_gtok; docs/engine/disk3.md 9): the
// "absent" answers for a seen slot the table does not name (d3h_answer1's
// noted slots; the readers' d3rs_try) assume (P): every live seen entry
// belongs to a hash some ring slot holds. Those answers are only given for
// keys derived as seen keys: a noted slot is keccak(h . 1) computed from a
// replay hash h by its noter (node/handler.tl hd_seen_note, admission,
// x3's candidates), never a slot read by its value alone, so a 2D nonce's
// slot (S_nonces at slot 0: keccak(key . keccak(addr . 0)), a separate key
// family under the same owner) is never noted and always goes to the
// store (tests/node/state_disk3/run.sh's S_nonces case and its canary). A state that holds (P) passes it to every
// descendant (xe/xe_x3.tl's argument at x3_gclean), but a genesis or a
// datadir may not hold it (a seen entry no slot holds). The builder checks
// it, off L, at the finalized view it reads (d3h_tokchk): every live slot
// of the precompile is a ring slot, the seen slot of a hash the ring holds,
// or the pointer, and nothing else (a 2D nonce counts as something else: a
// chain that uses them gets no token). Only with the token do the tables
// answer absent; without it those slots go to the store. Sticky in the
// owner once adopted (its descendants hold (P) too). xe's x3 takes it as
// its clean-genesis token over disk3 (xe/xe_nst_d3.tl xn_gnm).
// TL_D3H_TOKCAN=1 (tests): the token minted without the check (the canary).
//
// The genesis token (d3h_gtok, d3h_gen_anchor): the precompile writes a
// seen entry only in check_and_mark, which writes ring[ptr] := h and
// seen[h] together and zeroes seen[old] only when it evicts old from the
// slot it overwrites; 2D nonces (S_nonces) are a separate key family that
// never writes seen or ring. So after genesis every seen entry is paired
// with a ring entry, and (P) holds for every state descending from a
// genesis that holds no storage under the precompile. The validator tells
// the backend the block-0 hash it anchored to (node/val_glue.tl
// vg_anchor0, the hash its chain's blocks commit to, not a file); the
// token is minted when that hash is a genesis pinned here as holding no
// such storage (D3H_GCLEAN: read from tests/store/vectors' genesis files,
// whose state roots tests/store/vectors/state_roots.txt pins and the
// chains' block 0 commits to; tests/node/state_disk3/gclean.py checks the
// list against them). Any other genesis gets no genesis token (only the
// builder's check can mint one there).
//
// Exits: 75 a table accessor outside the mapping.

@deterministic;

// The clean-ring tokens (d3h_tok: the builder's check; d3h_gtok: the
// anchored genesis), each a machine: held or not.
enum D3hTok {
    No,
    Held,
}

// The process a d3h_build runs in (d3h_inbld): the token's check runs in
// the builder child only.
enum D3hRole {
    Owner,
    Builder,
}

const D3H_CAP = 3000000;            // ring capacity (T11; 300,000 before, within it)
// Before T11 the precompile's pointer wraps at 300,000 (node/pc_lg_nonce.tl
// check_and_mark, its pre_t11 slot), from T11 at D3H_CAP. The tables hold
// every index below D3H_CAP either way (a pre-T11 ring's indices from
// 300,000 on stay zero in the store); what differs is where the pointer
// wraps, which the sync's walk and its lap rule follow. They tell the two
// apart from the committed pointer itself (d3h_fwd): one block moves it by
// fewer than 300,000 marks (each mark is a transaction of at least 21,000
// gas), so a block that takes it from below 300,000 to a smaller value
// wrapped there, and one at or past 300,000 is a T11 ring.
const D3H_CAP0 = 300000;
const D3H_QB = 201326592;           // seen table: 4,194,304 cells of V2Q_E (48)
const D3H_RB = 96000000;            // ring values: D3H_CAP * 32
const D3H_SB = 96000000;            // seen values: D3H_CAP entries * 32
const D3H_FB = 24000000;            // free seen entries: D3H_CAP * 8
const D3H_B = 417326592;            // all four
const D3H_M = 417330688;            // and a 4096-byte header (the builder's words)
const D3H_MA = 417370112;           // and from the next page boundary, D3HB_O (never punched: d3h_zero's madvise rounds D3H_M up to it), the builder's sync's D3HB_M
const D3HB_O = 417333248;
const D3H_QMAX = 3565158;           // 85% of the cells: past this the set is not held
const D3H_TQB = 402653184;          // the token check's table: 8,388,608 cells of V2Q_E (48), in the builder only
const D3H_TRB = 192000000;          // its values: the ring's, then the keys it does not name (2 * D3H_RB)
const D3H_TOKTRIES = 4;             // the check's tries when the view moved under it

var d3h_mem: u64;                   // the mapping (shared with the builder), 0 before d3h_init
var d3h_pid: u64;                   // the process that answers from it
// 1 in d3h_pid's process, without a getpid per answer: once getpid has
// matched, a flag in the record table's private page (store/v3_rt.tl
// v3t_here: zero in every child forked after it was set) says so. A process
// without the flag asks getpid. d3h_pid's assignments clear nothing: they
// run in the process that already answers.
const D3H_HERE = 2;
fn d3h_me() -> u64 {
    if v3t_here(D3H_HERE) == 1 {
        return 1;
    }
    if d3_getpid() != d3h_pid {
        return 0;
    }
    v3t_here_set(D3H_HERE);
    return 1;
}
var d3h_st: u64;                    // 0 not built, 1 held, 2 not held, 3 a builder is reading it
var d3h_cpid: u64;
var d3h_slot: u64;                  // the builder's v2 reader slot
var d3h_polls: u64;
var d3h_wst: [u8; 16];
var d3h_p0: u64;                    // the committed ring pointer at the last build or sync
// The committed pointer's advance since d3h_p0, at full width (every
// commit's, d3h_track); 1 in d3h_wrap0 when one of those wrapped at the
// pre-T11 capacity; 1 in d3h_small while the ring is a pre-T11 one (it
// wrapped there and no pointer at or past it was seen since).
var d3h_adv: u64;
var d3h_wrap0: u64;
var d3h_small: u64;
var d3h_cap0: u64;                  // D3H_CAP0 (tests: TL_D3H_CAP0, a smaller pre-T11 capacity)
var d3h_nlap: u64;                  // syncs that walked a pre-T11 ring whole (it came round)
var d3h_ndrift: u64;                // syncs whose walk would not end at the pointer: rebuilt
var d3h_nq: u64;
var d3h_nj: u64;
var d3h_nf: u64;
var d3h_exp: u64;                   // the ring slot predicted next
var d3h_ev: u64;                    // 1: d3h_eraw is ring[d3h_exp]'s slot
var d3h_sv: u64;                    // 1: d3h_sraw is seen[the ring slot just answered]'s slot
var d3h_hr: u64;                    // answers: ring, seen, absent seen; to the store
var d3h_hs: u64;
var d3h_ha: u64;
var d3h_hn: u64;                    // of them: a new hash's, noted (d3h_noted)
var d3h_fall: u64;
var d3h_n_rhint: u64;              // ring misses answered at an offered index (d3h_ring_at)
var d3h_ms: Millis;
var d3h_syncs: u64;
var d3h_why: u64;
var d3h_naddr: [u8; 32] = "NONCE";
var d3h_ohk: [u8; 32];
var d3h_kb: [u8; 64];
var d3h_raw: [u8; 32];
var d3h_hk: [u8; 32];
var d3h_eraw: [u8; 32];
var d3h_sraw: [u8; 32];
var d3h_old: [u8; 32];
var d3h_w: [u8; 32];
var d3h_v: [u8; 32];
var d3h_hkv: u64;                   // 1: d3h_hk is keccak of d3h_raw2, the slot d3h_answer was last asked
var d3h_raw2: [u8; 32];
var d3h_tok: D3hTok;                   // 1: the clean-ring token held (sticky in the owner; the builder's at hdr 48)
var d3h_gtok: D3hTok;                  // 1: the anchored genesis is one pinned clean (d3h_gen_anchor; not reset by d3h_init)
// The genesis block hashes pinned as holding no storage under the
// precompile: presto (mainnet) and moderato (testnet).
var d3h_gc0: [u8; 64] = "49d7ec7085e77bf5a403d0fcb4cfc42a4084a89dfff60477579c5e09c9e03c54";
var d3h_gc1: [u8; 64] = "ba49153e6f3996a340f3fe3d69e7c0826b717ae672cb115cf0527cada0b78e9e";
var d3h_gcan: u64;                  // 1 (the test builds' canary TL_D3H_GCAN, tests/d3_canary.tl d3t_h_env): the genesis token for any genesis
var d3h_tokcan: u64;                // 1 (the test builds' canary TL_D3H_TOKCAN, tests/d3_canary.tl d3t_h_env): the token without the check
var d3h_tokun: u64;                 // the check's live slots outside the ring and its seen set (the builder's at hdr 56)
var d3h_inbld: D3hRole;
// The check's table and its values: mapped at d3h_init (before any fork,
// outside the run phase), touched only by the builder, which punches them
// after its check; d3h_tokfree punches them again at a build's start, at
// an adoption and at an off, so a builder that died mid-check leaves
// nothing resident.
var d3h_tqm: u64;
var d3h_trv: u64;                 // 1 in the builder child (the check runs there only)
var d3h_check: u64;                 // 1 (tests, TL_D3H_CHECK=1): every answer read from the store too; a difference halts (75); 2 in the test builds also a canary (tests/d3_canary.tl d3t_h_noted)
var d3h_cmp: [u8; 32];
var d3h_m7: [u8; 48] = "state_disk3: nonce answer differs, path ";

// The tables' pages freed (state_disk3.tl d3_punch): they read as zeros in
// every process that maps them.
fn d3h_zero() -> u64 {
    if d3h_mem != 0 {
        d3_punch(d3h_tab(), D3H_M);
    }
    return 0;
}

// exit_group(2) of the builder (no memory argument; checked: tl0c/safety.tl
// sf_sys_ok).
@halts("halt primitive: stops the process") fn d3h_exit(code: u64) -> ! {
    syscall6(231, code, 0, 0, 0, 0, 0);
    return 0;
}

// the world seam: thin syscall wrappers a simulation world replaces
world state_disk3_hot_os { spawn: d3h_nice, d3h_wait; }

@total fn d3h_nice() -> u64 {
    syscall6(141, 0, 0, 10, 0, 0, 0);
    return 0;
}

// wait4(pid, d3h_wst, WNOHANG when nohang, 0) on the builder this process
// forked, into its own 16-byte status buffer, retried on EINTR up to
// 1,048,576 times (then -EINTR).
@total fn d3h_wait(pid: u64, nohang: u64) -> u64 {
    let r = syscall6(61, pid, bufaddr(d3h_wst), nohang, 0, 0, 0);
    let t = 0;
    while r == wsub(0, 4) && t < 1048576 fuel 1048576 {
        r = syscall6(61, pid, bufaddr(d3h_wst), nohang, 0, 0, 0);
        t = t + 1;
    }
    return r;
}

// CLOCK_MONOTONIC in milliseconds (store/r3_sys.tl r3s_clock).
fn d3h_now() -> u64 {
    return r3s_clock(1) / 1000000;
}

@span(return, D3H_MA) fn d3h_tab() -> u64 {
    if d3h_mem == 0 {
        exit(75);
    }
    return d3h_mem;
}

@span(return, D3H_QB) fn d3h_q() -> u64 {
    return mpt_sl(d3h_tab(), D3H_M, 0, D3H_QB);
}

@span(return, D3H_RB) fn d3h_ring() -> u64 {
    return mpt_sl(d3h_tab(), D3H_M, D3H_QB, D3H_RB);
}

@span(return, D3H_SB) fn d3h_svals() -> u64 {
    return mpt_sl(d3h_tab(), D3H_M, D3H_QB + D3H_RB, D3H_SB);
}

@span(return, D3H_FB) fn d3h_free() -> u64 {
    return mpt_sl(d3h_tab(), D3H_M, D3H_QB + D3H_RB + D3H_SB, D3H_FB);
}

@span(return, 64) fn d3h_hdr() -> u64 {
    return mpt_sl(d3h_tab(), D3H_M, D3H_B, 64);
}

@span(return, 32) fn d3h_rv(i: u64) -> u64 {
    if i >= D3H_CAP {
        exit(75);
    }
    return mpt_sl(d3h_ring(), D3H_RB, 32 * i, 32);
}

@span(return, 32) fn d3h_svv(j: u64) -> u64 {
    if j >= D3H_CAP {
        exit(75);
    }
    return mpt_sl(d3h_svals(), D3H_SB, 32 * j, 32);
}

@total @span(p, 8) fn d3h_put64be(p: u64, v: u64) -> u64 {
    let i = 0;
    while i < 8 fuel 8 {
        store8(p + i, (v >> (8 * (7 - i))) & 255);
        i = i + 1;
    }
    return 0;
}

// The low word of big-endian 32-byte p.
@total @span(p, 32) fn d3h_be64(p: u64) -> u64 {
    let v = 0;
    let i = 24;
    while i < 32 fuel 8 {
        v = (v << 8) | load8(p + i);
        i = i + 1;
    }
    return v;
}

// ring[i]'s raw slot: keccak(i . 2).
@span(out, 32) fn d3h_rslot(i: u64, out: u64) -> u64 {
    let b = bufaddr(d3h_kb);
    pf_zero(b, 64);
    d3h_put64be(mpt_sl(b, 64, 24, 8), i);
    d3h_put64be(mpt_sl(b, 64, 56, 8), 2);
    st_keccak256(b, 64, out);
    return 0;
}

// seen[h]'s raw slot: keccak(h . 1).
@span(h, 32, out, 32) fn d3h_sslot(h: u64, out: u64) -> u64 {
    let b = bufaddr(d3h_kb);
    pf_zero(b, 64);
    v3t_cp32(b, 64, 0, h, 32, 0);
    d3h_put64be(mpt_sl(b, 64, 56, 8), 1);
    st_keccak256(b, 64, out);
    return 0;
}

// The mapping, before anything forks (sb_store_load).
fn d3h_init() -> u64 {
    if d3h_mem == 0 {
        d3h_mem = nd_shm(D3H_MA);
    }
    if d3hf_mem == 0 {
        d3hf_mem = nd_shm(D3HF_M);
    }
    if d3h_tqm == 0 {
        d3h_tqm = nd_shm(D3H_TQB);
    }
    if d3h_trv == 0 {
        d3h_trv = nd_shm(D3H_TRB);
    }
    // the builder's sync (TL_D3H_BSYNC=1, default 0: the owner's walk):
    // its words past the tables' (d3hb_tab)
    d3hb_mem = d3h_mem;
    d3hb_on = d3_env_num(bufaddr(d3hb_k_on), 13, 0, 0);
    d3hb_lag = d3_env_num(bufaddr(d3hb_k_lag), 11, 16, 0);
    d3h_tok = D3hTok.No;
    d3h_tokun = 0;
    d3h_pid = d3_getpid();
    d3h_st = 0;
    if d3h_cap0 == 0 || d3h_cap0 > D3H_CAP0 {
        d3h_cap0 = D3H_CAP0;
    }
    // the forked readers' words (node/state_disk3_rds.tl)
    return d3rs_init();
}

// 1 when the clean-ring token is held (the builder's check or the
// anchored genesis).
@total fn d3h_tokh() -> u64 {
    if d3h_tok == D3hTok.Held || d3h_gtok == D3hTok.Held {
        return 1;
    }
    return 0;
}

@total fn d3h_nib(c: u64) -> u64 {
    if c >= 48 && c <= 57 {
        return c - 48;
    }
    if c >= 97 && c <= 102 {
        return c - 87;
    }
    return 16;
}

// 1 when the 32 bytes at b are the 64 lowercase hex digits at hx.
@total @span(b, 32, hx, 64) fn d3h_hexeq(b: u64, hx: u64) -> u64 {
    let i = 0;
    while i < 32 fuel 32 {
        let hi = d3h_nib(load8(hx + 2 * i));
        let lo = d3h_nib(load8(hx + 2 * i + 1));
        if hi > 15 || lo > 15 || load8(b + i) != hi * 16 + lo {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

// The validator anchored to genesis hash gen32 (node/state_disk3.tl
// state_gen_anchored): the genesis token when it is pinned clean.
@span(gen32, 32) fn d3h_gen_anchor(gen32: u64) -> u64 {
    if d3h_gcan == 1 || d3h_hexeq(gen32, bufaddr(d3h_gc0)) == 1 || d3h_hexeq(gen32, bufaddr(d3h_gc1)) == 1 {
        d3h_gtok = D3hTok.Held;
        d3rs_repub();
    }
    if d3h_gtok == D3hTok.Held {
        return 1;
    }
    return 0;
}

// The token check's pages given back (a builder that died mid-check).
fn d3h_tokfree() -> u64 {
    if d3h_tqm != 0 {
        d3_punch(mpt_sl(d3h_tqm, D3H_TQB, 0, D3H_TQB), D3H_TQB);
    }
    if d3h_trv != 0 {
        d3_punch(mpt_sl(d3h_trv, D3H_TRB, 0, D3H_TRB), D3H_TRB);
    }
    return 0;
}

fn d3h_off(why: u64) -> u64 {
    // the builder's sync stopped first: the tables are the owner's to
    // drop from here (never handed back: d3hb_acq), its reader slot given
    // back, and no slot kept resident for them
    d3h_boff0();
    d3h_tokfree();
    d3rs_unheld();
    d3h_st = 2;
    d3h_why = why;
    d3hf_stop();
    d3h_zero();
    d3rs_repub();
    d3h_log(0);
    return 0;
}
unitless d3h_off "turns the hot lane off and returns 0; off is the verb, not an offset";

// Owner hk's slots the seen table names, from the store, into vals.
@span(oh, 32, vals, vb) fn d3h_scan(oh: u64, vals: u64, vb: u64) -> u64 {
    return d3h_scant(oh, d3h_q(), D3H_QB, vals, vb);
}

// Owner hk's slots table tab names, from the store, into vals (v2q_nun as
// the last try counted it).
@span(oh, 32, tab, tb, vals, vb) fn d3h_scant(oh: u64, tab: u64, tb: u64, vals: u64, vb: u64) -> u64 {
    let t = 0;
    while t < SD2R_TRIES fuel SD2R_TRIES {
        sd2r_begin();
        v2q_nun = 0;
        let n = v2q_scan(oh, tab, tb, vals, vb);
        if sd2r_retry(t) == 0 {
            return n;
        }
        t = t + 1;
    }
    return V2_NONE;
}

// The token's check (the builder, after its tables: they are not touched).
// At one view (the reader's view held across both scans; a failed read moves
// it, and the try runs again, D3H_TOKTRIES times): every ring index's slot
// read, then every slot of the precompile that is not a ring slot, the seen
// slot of a hash the ring holds or the pointer collected with its value in
// that view (store/v2.tl v2q_un: a key a later layer zeroed reads zero) and
// those with a nonzero value counted. 1 when none, else 0. Its two buffers
// are freed after (d3_punch).
fn d3h_tokchk(oh: u64) -> u64 {
    d3h_tokun = 0;
    if d3h_tokcan == 1 {
        return 1;
    }
    if d3h_tqm == 0 || d3h_trv == 0 {
        return 0;
    }
    let t = mpt_sl(d3h_tqm, D3H_TQB, 0, D3H_TQB);
    let rv = mpt_sl(d3h_trv, D3H_TRB, 0, D3H_TRB);
    let ok = 0;
    let stop = 0;
    let tr = 0;
    while tr < D3H_TOKTRIES fuel D3H_TOKTRIES {
        tr = tr + 1;
        if stop == 0 {
            // one view across its two scans: begin keeps it; only a failed
            // read (sd2r_retry) moves it, which the counts below see
            sd2r_hold = Sd2rHold.Held;
            let a0 = wadd(sd2r_agains(), sd2r_n_radv);
            let r = d3h_tokchk1(oh, t, rv);
            sd2r_hold = Sd2rHold.Free;
            let moved = 0;
            if wadd(sd2r_agains(), sd2r_n_radv) != a0 {
                moved = 1;
            }
            if r == 1 && moved == 0 {
                ok = 1;              // clean, and the view never moved
                stop = 1;
            } else if r == 2 && moved == 0 {
                stop = 1;            // refused at one view: no token
            } else {
                // the view moved or a read failed: again, from empty pages
                d3_punch(t, D3H_TQB);
                d3_punch(rv, D3H_TRB);
            }
        }
    }
    d3_punch(t, D3H_TQB);
    d3_punch(rv, D3H_TRB);
    return ok;
}

// One try: 1 clean, 2 not (d3h_tokun live slots outside), 0 a read failed.
// rv holds the ring's values at [0, D3H_CAP) and the unnamed keys' values
// at [D3H_CAP, 2 D3H_CAP) (store/v2.tl v2q_un).
@span(t, D3H_TQB, rv, D3H_TRB) fn d3h_tokchk1(oh: u64, t: u64, rv: u64) -> u64 {
    let raw = bufaddr(d3h_raw);
    let hk = bufaddr(d3h_hk);
    let i = 0;
    while i < D3H_CAP fuel D3H_CAP {
        d3h_rslot(i, raw);
        st_keccak256(raw, 32, hk);
        if v2q_put(t, D3H_TQB, hk, i) == 0 {
            return 0;
        }
        i = i + 1;
    }
    v2q_xon = V2qUn.Skip;
    if d3h_scant(oh, t, D3H_TQB, rv, D3H_RB) == V2_NONE {
        return 0;
    }
    // the seen slots of the hashes the ring holds, and the pointer: named
    // (an index past rv: no value kept)
    i = 0;
    while i < D3H_CAP fuel D3H_CAP {
        let h = mpt_sl(rv, D3H_TRB, 32 * i, 32);
        if v3t_zero(h) == 0 {
            d3h_sslot(h, raw);
            st_keccak256(raw, 32, hk);
            if v2q_put(t, D3H_TQB, hk, V2_NONE - 1) == 0 {
                return 0;
            }
        }
        i = i + 1;
    }
    v3t_z32(raw, 32, 0);
    d3h_put64be(mpt_sl(raw, 32, 24, 8), 3);
    st_keccak256(raw, 32, hk);
    if v2q_put(t, D3H_TQB, hk, V2_NONE - 1) == 0 {
        return 0;
    }
    // every other key, put when first met, its value in the view kept (rv's
    // upper half is zero: punched before every try, and scan 1 writes the
    // ring's half only)
    v2q_xon = V2qUn.Collect;
    v2q_x0 = D3H_CAP;
    v2q_xn = 0;
    v2q_xmax = D3H_CAP;
    let n = d3h_scant(oh, t, D3H_TQB, rv, D3H_TRB);
    v2q_xon = V2qUn.Skip;
    if n == V2_NONE {
        return 0;
    }
    // a backstop (both scans read one held view, so it should not fire): a
    // key scan 2 met that is the seen slot of a hash the ring holds as scan 2
    // read it is the ring's, not outside it (a block writes ring[ptr] and
    // seen[h] in one layer)
    i = 0;
    while i < D3H_CAP fuel D3H_CAP {
        let h2 = mpt_sl(rv, D3H_TRB, 32 * i, 32);
        if v3t_zero(h2) == 0 {
            d3h_sslot(h2, raw);
            st_keccak256(raw, 32, hk);
            let j = v2q_get(t, D3H_TQB, hk);
            if j != V2_NONE && j >= D3H_CAP && j < wadd(D3H_CAP, v2q_xn) && j < 2 * D3H_CAP {
                v3t_z32(mpt_sl(rv, D3H_TRB, 32 * j, 32), 32, 0);
            }
        }
        i = i + 1;
    }
    let un = v2q_nun;
    let x = 0;
    while x < v2q_xn && x < D3H_CAP fuel D3H_CAP {
        if v3t_zero(mpt_sl(rv, D3H_TRB, 32 * (D3H_CAP + x), 32)) == 0 {
            un = wadd(un, 1);
        }
        x = x + 1;
    }
    d3h_tokun = un;
    if un != 0 {
        return 2;
    }
    return 1;
}

// The tables read from the store (node/state_disk2_hot.tl's sd2h_build):
// every ring slot by index, then the seen slot of every hash the ring
// holds. 1 held, else 0 (not held: d3h_off).
fn d3h_build() -> u64 {
    if d3h_mem == 0 || v2_isopen == 0 {
        d3h_st = 2;
        return 0;
    }
    let t0 = d3h_now();
    d3h_ev = 0;
    d3h_sv = 0;
    let oh = bufaddr(d3h_ohk);
    st_keccak256(bufaddr(d3h_naddr), 20, oh);
    let raw = bufaddr(d3h_raw);
    let hk = bufaddr(d3h_hk);
    let i = 0;
    while i < D3H_CAP fuel D3H_CAP {
        d3h_rslot(i, raw);
        st_keccak256(raw, 32, hk);
        if v2q_put(d3h_q(), D3H_QB, hk, i) == 0 {
            return d3h_off(2);
        }
        i = i + 1;
    }
    let nr = d3h_scan(oh, d3h_ring(), D3H_RB);
    if nr == V2_NONE {
        return d3h_off(3);
    }
    pf_zero(d3h_q(), D3H_QB);
    d3h_nq = 0;
    d3h_nj = 0;
    d3h_nf = 0;
    i = 0;
    while i < D3H_CAP fuel D3H_CAP {
        let h = d3h_rv(i);
        if v3t_zero(h) == 0 {
            d3h_sslot(h, raw);
            st_keccak256(raw, 32, hk);
            if v2q_get(d3h_q(), D3H_QB, hk) == V2_NONE {
                if d3h_nq >= D3H_QMAX || d3h_nj >= D3H_CAP || v2q_put(d3h_q(), D3H_QB, hk, d3h_nj) == 0 {
                    return d3h_off(4);
                }
                d3h_nj = wadd(d3h_nj, 1);
                d3h_nq = wadd(d3h_nq, 1);
            }
        }
        i = i + 1;
    }
    let ns = d3h_scan(oh, d3h_svals(), D3H_SB);
    if ns == V2_NONE {
        return d3h_off(5);
    }
    // the clean-ring token: checked in the builder only (an owner's
    // rebuild keeps what it holds: the token is sticky)
    if d3h_inbld == D3hRole.Builder {
        pf_w64(d3h_hdr(), 64, 48, d3h_tokchk(oh));
        pf_w64(d3h_hdr(), 64, 56, d3h_tokun);
    }
    d3h_exp = d3h_p0;
    d3h_st = 1;
    d3h_ms = wadd(d3h_ms, wsub(d3h_now(), t0));
    pf_w64(d3h_hdr(), 64, 32, nr);
    pf_w64(d3h_hdr(), 64, 40, d3h_ms);
    // held for the readers (in the owner only: a rebuild; the builder's
    // tables at their adoption)
    d3rs_held();
    return 1;
}

// The ring pointer (slot 3) as the store holds it, or D3H_CAP.
fn d3h_ptr_store() -> u64 {
    let w = bufaddr(d3h_w);
    v3t_z32(w, 32, 0);
    d3h_put64be(mpt_sl(w, 32, 24, 8), 3);
    let v = bufaddr(d3h_old);
    v3t_z32(v, 32, 0);
    sd2r_slot(bufaddr(d3h_naddr), w, v);
    let p = d3h_be64(v);
    if p >= D3H_CAP {
        return D3H_CAP;
    }
    return p;
}

// In the builder: the tables read over the reserved slot, its status in
// the header (1 held, 2 not), then exit.
fn d3h_child(slot: u64, ppid: u64) -> ! {
    // it dies with the node (store/v2_wal_file.tl v2wd_pdeath)
    v2wd_pdeath(ppid);
    d3h_nice();
    d3h_inbld = D3hRole.Builder;
    v2e_finonly = 1;
    sd2r_start(slot);
    let h = d3h_hdr();
    if d3h_build() == 1 {
        pf_w64(h, 64, 8, d3h_nq);
        pf_w64(h, 64, 16, d3h_nj);
        pf_w64(h, 64, 24, d3h_nf);
        // TL_D3H_BSYNC=1: the tables' counts for the sync that follows
        // (d3hb_serve; its holder's words)
        d3hb_child0();
        pf_w64(h, 64, 0, 1);
        // its reader slot is the node's again from here (d3h_adopt
        // releases it): the feeder reads no store; with TL_D3H_BSYNC=1 it
        // keeps it, and syncs the tables from the store (d3hb_serve)
        d3hf_feed();
    } else {
        pf_w64(h, 64, 0, 2);
    }
    d3h_exit(0);
    return 0;
}

fn d3h_start() -> u64 {
    let p = d3h_ptr_store();
    let slot = v2e_reserve();
    if p >= D3H_CAP || slot == 0 {
        if slot != 0 {
            v2e_release(slot);
        }
        return d3h_off(8);
    }
    d3h_p0 = p;
    d3h_track0();
    d3rs_unheld();
    d3h_zero();
    d3h_tokfree();
    d3rs_repub();
    // the sync's ring empty, nothing synced (d3hb_*): the builder takes
    // the gap to the committed pointer (d3h_track0) as its first request
    d3hb_start0();
    flush();
    let me = d3_getpid();
    let pid = nd_fork();
    if pid == 0 {
        d3h_child(slot, me);
        d3h_exit(0);
    }
    if pid >= 9223372036854775808 {
        v2e_release(slot);
        return d3h_off(9);
    }
    d3h_cpid = pid;
    d3h_slot = slot;
    d3h_pid = d3_getpid();
    d3h_st = 3;
    return 0;
}

fn d3h_adopt() -> u64 {
    let h = d3h_hdr();
    if d3hb_on != 1 {
        v2e_release(d3h_slot);
        d3h_slot = 0;
    }
    // the check's pages, whatever the builder left (it punches them itself)
    d3h_tokfree();
    if pf_r64(h, 64, 0) != 1 {
        return d3h_off(10);
    }
    d3h_nq = pf_r64(h, 64, 8);
    d3h_nj = pf_r64(h, 64, 16);
    d3h_nf = pf_r64(h, 64, 24);
    d3h_ms = pf_r64(h, 64, 40);
    if pf_r64(h, 64, 48) == 1 {
        d3h_tok = D3hTok.Held;
    }
    d3h_tokun = pf_r64(h, 64, 56);
    d3h_exp = d3h_p0;
    d3h_ev = 0;
    d3h_sv = 0;
    if d3hb_on == 1 {
        // built: the builder syncs from here, and the tables answer once
        // it synced past every eviction made without the limit (d3hb_r)
        d3h_st = 4;
        d3hb_r = v3t_epoch;
        d3h_log(pf_r64(h, 64, 32));
        return 1;
    }
    d3h_st = 1;
    d3rs_held();
    d3h_log(pf_r64(h, 64, 32));
    return 1;
}

// The builder's tables adopted once it is done (wait 1: wait for it). Its
// status word is written after the tables; a builder that built them stays
// on as the feeder (d3hf_feed), so done is the word, not its exit; one
// that died without a status leaves the tables off (d3h_adopt).
fn d3h_poll(wait: u64) -> u64 {
    if d3h_st != 3 {
        return 0;
    }
    let s = pf_r64(d3h_hdr(), 64, 0);
    if s == 0 && wait == 0 {
        d3h_polls = wadd(d3h_polls, 1);
        if (d3h_polls & 4095) != 0 || d3h_wait(d3h_cpid, 1) != d3h_cpid {
            return 0;
        }
        return d3h_adopt();
    }
    let n = 0;
    while s == 0 && n < 600000 fuel 600000 {
        if d3h_wait(d3h_cpid, 1) == d3h_cpid {
            return d3h_adopt();
        }
        v2wd_nap(1000);
        s = pf_r64(d3h_hdr(), 64, 0);
        n = n + 1;
    }
    let r = d3h_adopt();
    // TL_D3H_BSYNC=1: and synced (each wait a few ms at most)
    let k = 0;
    while d3h_st == 4 && k < 60000 fuel 60000 {
        d3h_bpub1();
        if d3h_st == 4 {
            v2wd_nap(1000);
        }
        k = k + 1;
    }
    return r;
}

// At open: the builder forked when the store holds the owner's slots.
fn d3h_open() -> u64 {
    if d3h_mem == 0 || d3h_st == 3 {
        d3h_st = 2;
        return 0;
    }
    if d3_xe_on() == 1 {
        // xe's cold tier (node/state_disk3_xe.tl): xe holds the ring and
        // seen slots it writes in its arenas and keeps their entries
        // xe-owned, so a sync would take their stale committed values and a
        // forked reader's seen answer (state_disk3_rds.tl) would skip the
        // xe-owned miss rule: off, before the builder forks
        return d3h_off(13);
    }
    let oh = bufaddr(d3h_ohk);
    st_keccak256(bufaddr(d3h_naddr), 20, oh);
    let k1 = v2_k8(oh);
    let pos = v2x_find(V2Idx.Fs, k1, 0);
    if pos == V2X_NONE {
        pos = v2x_next(V2Idx.Fs, V2X_NONE);
    } else if v2x_k1(v2x_at(V2Idx.Fs, pos)) != k1 {
        pos = v2x_next(V2Idx.Fs, pos);
    }
    if pos == V2X_NONE || v2x_k1(v2x_at(V2Idx.Fs, pos)) != k1 {
        return d3h_off(6);
    }
    return d3h_start();
}

// 1 when addr20 is the Nonce precompile's.
@total @span(addr20, 20) fn d3h_is_owner(addr20: u64) -> u64 {
    if load64(addr20) != 0x45434e4f4e || load64(addr20 + 8) != 0 || pf_r32(addr20, 20, 16) != 0 {
        return 0;
    }
    return 1;
}

// Check mode (TL_D3H_CHECK): an index offered with a ring slot
// (hd_ringh) is the one whose raw slot it is, else halts (75); a wrong one
// would answer another slot's value, which a check of values alone misses
// when both hold the same hash (zero in a ring that has not come round).
var d3h_mrh: [u8; 48] = "state_disk3: ring hint differs ";
@span(raw, 32) fn d3h_hint_chk(raw: u64, i: u64) -> u64 {
    let x = bufaddr(d3h_cmp);
    d3h_rslot(i, x);
    return d3h_same(x, raw, bufaddr(d3h_mrh), wadd(i, 1));
}

// The ring index of raw slot raw, when it is ring[the predicted pointer]
// or ring[the pointer as the position sees it]; else D3H_CAP. A pointer
// the feeder's window covers (d3hf_covers: ring[p] was made resident
// between blocks) answers D3H_CAP at once: this miss is not ring[p], and
// no keccak is spent finding that out.
@span(raw, 32) fn d3h_ring_at(raw: u64) -> u64 {
    // the fast lane's own pointer for the slot it is looking up
    // (node/handler_ft.tl hd_ftn_mark: raw is hd_ringk, which it hashed
    // from hd_ringh - 1): within a block the pointer has moved past the
    // one the record table holds and the feeder's window
    // (and xe's ring fill, xe/xe_nst_d3.tl xn_ring_rd, the same way). The
    // index is taken as offered: check mode hashes it again
    if hd_ringh != 0 && hd_ringh <= D3H_CAP && v3t_eq32(raw, 32, 0, bufaddr(hd_ringk), 32, 0) == 1 {
        if d3h_check != 0 {
            d3h_hint_chk(raw, hd_ringh - 1);
        }
        d3h_n_rhint = wadd(d3h_n_rhint, 1);
        d3h_ev = 0;
        return hd_ringh - 1;
    }
    let er = bufaddr(d3h_eraw);
    if d3h_ev == 1 && v3t_eq32(raw, 32, 0, er, 32, 0) == 1 {
        return d3h_exp;
    }
    let w = bufaddr(d3h_w);
    v3t_z32(w, 32, 0);
    d3h_put64be(mpt_sl(w, 32, 24, 8), 3);
    let ep = v3t_sfind(bufaddr(d3h_naddr), w);
    let p = D3H_CAP;
    if ep != 0 {
        let v = bufaddr(d3h_v);
        v3t_sget(ep, v);
        p = d3h_be64(v);
        if p >= D3H_CAP {
            p = D3H_CAP;
        }
    }
    if p < D3H_CAP && d3hf_covers(p) == 1 {
        // the window's slots are resident, so this miss is no ring slot
        // in it, but it may be one past it: xe's ring fill (xe/xe_x3.tl
        // x3_ring_need) reads a whole block's ring slots ahead, well past
        // the feeder's window. Predicted: the next index after the last one
        // answered when that lies past the window, else the window's end
        // (one keccak, as an uncovered pointer's prediction costs; a miss
        // that is no ring slot then compares with it above, no keccak)
        let e = d3h_exp;
        if e >= D3H_CAP || d3hf_covers(e) == 1 {
            e = wadd(d3hf_cs, d3hf_cn);
            if e >= D3H_CAP {
                e = wsub(e, D3H_CAP);
            }
        }
        if d3h_ev == 1 && e == d3h_exp {
            return D3H_CAP;             // compared above
        }
        d3h_exp = e;
        d3h_rslot(e, er);
        d3h_ev = 1;
        if v3t_eq32(raw, 32, 0, er, 32, 0) == 1 {
            return e;
        }
        return D3H_CAP;
    }
    if d3h_ev == 0 {
        d3h_rslot(d3h_exp, er);
        d3h_ev = 1;
        if v3t_eq32(raw, 32, 0, er, 32, 0) == 1 {
            return d3h_exp;
        }
    }
    if p >= D3H_CAP || p == d3h_exp {
        return D3H_CAP;
    }
    d3h_exp = p;
    d3h_rslot(p, er);
    if v3t_eq32(raw, 32, 0, er, 32, 0) == 1 {
        return p;
    }
    return D3H_CAP;
}

// A record-table miss of (addr20, slot32): 1 with its finalized value in
// out32 when the tables answer it, else 0 (the store's).
@span(addr20, 20, slot32, 32, out32, 32) fn d3h_answer(addr20: u64, slot32: u64, out32: u64) -> u64 {
    let r = d3h_answer1(addr20, slot32, out32);
    if r != 0 && d3h_check != 0 {
        let v = bufaddr(d3h_cmp);
        v3t_z32(v, 32, 0);
        v2_slot(addr20, slot32, v);
        if v3t_eq32(v, 32, 0, out32, 32, 0) == 0 {
            d3h_puts(bufaddr(d3h_m7), 48);
            put_num(r);
            put(32);
            put_num(d3h_be64(out32));
            put(32);
            put_num(d3h_be64(v));
            put(10);
            flush();
            exit(75);
        }
    }
    if r == 0 {
        return 0;
    }
    return 1;
}

// 1 when slot32 is the seen slot the handler noted at its entry
// (node/handler.tl hd_seen_note; zero entries never match), else 0. The
// test builds' canary (tests/d3_canary.tl d3t_h_noted) takes every slot
// as noted, which the check must catch.
@span(slot32, 32) fn d3h_noted(slot32: u64) -> u64 {
    if d3t_h_noted() == 1 {
        return 1;
    }
    if v3t_zero(slot32) == 1 {
        return 0;
    }
    let k = mpt_sl(bufaddr(hd_snk), 2097152, 32 * (load64(slot32 + 24) & 65535), 32);
    return v3t_eq32(slot32, 32, 0, k, 32, 0);
}

// Check mode (TL_D3H_CHECK): a hinted hashed key (d3h_answer1) is
// st_keccak256 of the slot's bytes, else halts (75). The canary
// (the test builds', tests/d3_canary.tl d3t_h_hk) corrupts each first, which the
// check must catch.
var d3h_mhk: [u8; 48] = "state_disk3: hinted key differs";
@span(slot32, 32, hk, 32) fn d3h_hk_chk(slot32: u64, hk: u64) -> u64 {
    d3t_h_hk(hk);
    let x = bufaddr(d3h_cmp);
    st_keccak256(slot32, 32, x);
    return d3h_same(x, hk, bufaddr(d3h_mhk), 0);
}

// Check mode: x and y the same 32 bytes, else message m (48 bytes) and,
// when n is not 0, the number n - 1, and a halt (75). The checks of a
// hashed key (d3h_hk_chk) and of an offered ring index (d3h_hint_chk).
@span(x, 32, y, 32, m, 48) fn d3h_same(x: u64, y: u64, m: u64, n: u64) -> u64 {
    if v3t_eq32(x, 32, 0, y, 32, 0) == 0 {
        d3h_puts(m, 48);
        if n != 0 {
            put_num(n - 1);
        }
        put(10);
        flush();
        exit(75);
    }
    return 0;
}

// d3h_answer's: 0 not answered, else the path (1 seen, 2 absent seen, 3 ring).
@span(addr20, 20, slot32, 32, out32, 32) fn d3h_answer1(addr20: u64, slot32: u64, out32: u64) -> u64 {
    d3h_hkv = 0;
    if d3h_st == 3 && d3h_me() == 1 {
        d3h_poll(0);
    }
    if d3h_st != 1 || d3h_is_owner(addr20) == 0 || st_fork_rd == 3 || d3h_me() == 0 {
        return 0;
    }
    // TL_D3H_BSYNC=1: the builder writes the tables meanwhile, its
    // generation odd while it does (d3hb_serve): an answer read while it was
    // odd or moved is the store's (a racing probe is memory safe, as the
    // forked readers' are: bounded, span checked)
    let gb = d3hb_gen();
    if (gb & 1) == 1 {
        d3hb_nbr = wadd(d3hb_nbr, 1);
        return 0;
    }
    let r = d3h_answer2(slot32, out32, gb);
    if r != 0 && d3hb_gen() != gb {
        d3h_sv = 0;
        d3h_ev = 0;
        d3hb_nbr = wadd(d3hb_nbr, 1);
        return 0;
    }
    return r;
}

// d3h_answer1's lookups, the builder's generation gb when they began.
@span(slot32, 32, out32, 32) fn d3h_answer2(slot32: u64, out32: u64, gb: u64) -> u64 {
    let hk = bufaddr(d3h_hk);
    // the hashed key selection's hint carries (store/mpt.tl st_hk_take)
    if st_hk_take(slot32, hk) == 0 {
        st_keccak256(slot32, 32, hk);
    } else if d3h_check != 0 {
        d3h_hk_chk(slot32, hk);
    }
    // the fill caches it, whoever answers (d3h_hk_of)
    v3t_cp32(bufaddr(d3h_raw2), 32, 0, slot32, 32, 0);
    d3h_hkv = 1;
    let j = v2q_get(d3h_q(), D3H_QB, hk);
    if j != V2_NONE && j < D3H_CAP {
        v3t_cp32(out32, 32, 0, d3h_svv(j), 32, 0);
        d3h_hs = wadd(d3h_hs, 1);
        return 1;
    }
    if d3h_sv == 1 && d3hb_svg == gb && v3t_eq32(slot32, 32, 0, bufaddr(d3h_sraw), 32, 0) == 1 {
        v3t_z32(out32, 32, 0);
        d3h_ha = wadd(d3h_ha, 1);
        return 2;
    }
    if d3h_tokh() == 1 && d3h_noted(slot32) == 1 {
        v3t_z32(out32, 32, 0);
        d3h_ha = wadd(d3h_ha, 1);
        d3h_hn = wadd(d3h_hn, 1);
        return 2;
    }
    let i = d3h_ring_at(slot32);
    if i >= D3H_CAP {
        d3h_fall = wadd(d3h_fall, 1);
        return 0;
    }
    let h = d3h_rv(i);
    v3t_cp32(out32, 32, 0, h, 32, 0);
    d3h_sv = 0;
    if v3t_zero(h) == 0 {
        d3h_sslot(h, bufaddr(d3h_sraw));
        d3h_sv = 1;
        d3hb_svg = gb;
    }
    d3h_exp = i + 1;
    if d3h_exp >= D3H_CAP || (d3h_small == 1 && d3h_exp >= d3h_cap0) {
        d3h_exp = 0;
    }
    d3h_ev = 0;
    d3h_hr = wadd(d3h_hr, 1);
    return 3;
}

// seen[hs] := v in the tables: 1, or 0 when the set no longer fits;
// under the readers' generation (node/state_disk3_rds.tl).
@span(hs, 32, v, 32) fn d3h_seen_set(hs: u64, v: u64) -> u64 {
    d3rs_lock();
    let r = d3h_seen_set1(hs, v);
    d3rs_unlock();
    return r;
}

@span(hs, 32, v, 32) fn d3h_seen_set1(hs: u64, v: u64) -> u64 {
    let j = v2q_get(d3h_q(), D3H_QB, hs);
    if v3t_zero(v) == 1 {
        if j != V2_NONE && j < D3H_CAP {
            v2q_del(d3h_q(), D3H_QB, hs);
            v3t_z32(d3h_svv(j), 32, 0);
            if d3h_nf < D3H_CAP {
                pf_w64(d3h_free(), D3H_FB, 8 * d3h_nf, j);
                d3h_nf = wadd(d3h_nf, 1);
            }
            if d3h_nq > 0 {
                d3h_nq = d3h_nq - 1;
            }
        }
        return 1;
    }
    if j == V2_NONE {
        if d3h_nq >= D3H_QMAX {
            return 0;
        }
        if d3h_nf > 0 && d3h_nf <= D3H_CAP {
            d3h_nf = d3h_nf - 1;
            j = pf_r64(d3h_free(), D3H_FB, 8 * d3h_nf);
        } else if d3h_nj < D3H_CAP {
            j = d3h_nj;
            d3h_nj = wadd(d3h_nj, 1);
        } else {
            return 0;
        }
        if j >= D3H_CAP || v2q_put(d3h_q(), D3H_QB, hs, j) == 0 {
            return 0;
        }
        d3h_nq = wadd(d3h_nq, 1);
    }
    v3t_cp32(d3h_svv(j), 32, 0, v, 32, 0);
    return 1;
}

// seen[h]'s committed value, when the record table holds its entry, into
// the tables (an entry it does not hold was not written since the last
// sync: the tables have it). 1, or 0 when the set no longer fits.
@span(h, 32) fn d3h_sync_seen(h: u64) -> u64 {
    if v3t_zero(h) == 1 {
        return 1;
    }
    let raw = bufaddr(d3h_raw);
    d3h_sslot(h, raw);
    let e = v3t_sfind(bufaddr(d3h_naddr), raw);
    if e == 0 {
        return 1;
    }
    let v = bufaddr(d3h_v);
    v3t_scommitted(e, v);
    return d3h_seen_set(v3t_shs(e), v);
}

// ring[i] from its entry's committed value, and the seen slots of the hash
// it held and the one it holds.
fn d3h_sync_one(i: u64) -> u64 {
    if d3h_prof == 2 {
        return d3h_sync_one_p(i);
    }
    let raw = bufaddr(d3h_raw);
    d3h_rslot(i, raw);
    let e = v3t_sfind(bufaddr(d3h_naddr), raw);
    if e == 0 {
        return 1;
    }
    let old = bufaddr(d3h_old);
    v3t_cp32(old, 32, 0, d3h_rv(i), 32, 0);
    v3t_scommitted(e, d3h_rv(i));
    if d3h_sync_seen(old) == 0 {
        return 0;
    }
    v3t_cp32(old, 32, 0, d3h_rv(i), 32, 0);
    return d3h_sync_seen(old);
}

// TL_D3H_PROF=1: d3h_sync_one timed by part (ns into d3h_pt[0..6]: ring
// slot keccak, ring find, ring committed read, seen slot keccak, seen find,
// seen committed read, seen set), printed after each sync that walked
// 10,000 indices or more (d3h_prof_line). Same results as d3h_sync_one.
var d3h_k_prof: [u8; 16] = "TL_D3H_PROF=";
var d3h_prof: u64;                 // 1 + TL_D3H_PROF (0: not read yet; read at the first sync, d3h_prof_read): 2 on
var d3h_pt: [u64; 8];
var d3h_pn: [u64; 4];              // indices walked, ring entries found, seen lookups, seen entries found
fn d3h_prof_read() -> u64 {
    if d3h_prof == 0 {
        d3h_prof = wadd(d3s_env(bufaddr(d3h_k_prof), 12, d3_env_read(), 0), 1);
    }
    return 0;
}

fn d3h_sync_one_p(i: u64) -> u64 {
    d3h_pn[0] = wadd(d3h_pn[0], 1);
    let raw = bufaddr(d3h_raw);
    let t0 = r3s_now();
    d3h_rslot(i, raw);
    let t1 = r3s_now();
    let e = v3t_sfind(bufaddr(d3h_naddr), raw);
    let t2 = r3s_now();
    d3h_pt[0] = wadd(d3h_pt[0], wsub(t1, t0));
    d3h_pt[1] = wadd(d3h_pt[1], wsub(t2, t1));
    if e == 0 {
        return 1;
    }
    d3h_pn[1] = wadd(d3h_pn[1], 1);
    let old = bufaddr(d3h_old);
    v3t_cp32(old, 32, 0, d3h_rv(i), 32, 0);
    v3t_scommitted(e, d3h_rv(i));
    d3h_pt[2] = wadd(d3h_pt[2], wsub(r3s_now(), t2));
    if d3h_sync_seen_p(old) == 0 {
        return 0;
    }
    v3t_cp32(old, 32, 0, d3h_rv(i), 32, 0);
    return d3h_sync_seen_p(old);
}

@span(h, 32) fn d3h_sync_seen_p(h: u64) -> u64 {
    if v3t_zero(h) == 1 {
        return 1;
    }
    d3h_pn[2] = wadd(d3h_pn[2], 1);
    let raw = bufaddr(d3h_raw);
    let t0 = r3s_now();
    d3h_sslot(h, raw);
    let t1 = r3s_now();
    let e = v3t_sfind(bufaddr(d3h_naddr), raw);
    let t2 = r3s_now();
    d3h_pt[3] = wadd(d3h_pt[3], wsub(t1, t0));
    d3h_pt[4] = wadd(d3h_pt[4], wsub(t2, t1));
    if e == 0 {
        return 1;
    }
    d3h_pn[3] = wadd(d3h_pn[3], 1);
    let v = bufaddr(d3h_v);
    v3t_scommitted(e, v);
    let t3 = r3s_now();
    let r = d3h_seen_set(v3t_shs(e), v);
    let t4 = r3s_now();
    d3h_pt[5] = wadd(d3h_pt[5], wsub(t3, t2));
    d3h_pt[6] = wadd(d3h_pt[6], wsub(t4, t3));
    return r;
}

// "state_disk3: nonce sync prof n= ring= seenq= seen= us rk= rf= rc= sk= sf= sc= set=":
// one sync's counts and its parts in us (then zeroed).
var d3h_m_pf: [u8; 48] = "state_disk3: nonce sync prof n=";
var d3h_m_pf0: [u8; 8] = " ring=";
var d3h_m_pf1: [u8; 8] = " seenq=";
var d3h_m_pf2: [u8; 8] = " seen=";
var d3h_m_pf3: [u8; 8] = " us rk=";
var d3h_m_pf4: [u8; 8] = " rf=";
var d3h_m_pf5: [u8; 8] = " rc=";
var d3h_m_pf6: [u8; 8] = " sk=";
var d3h_m_pf7: [u8; 8] = " sf=";
var d3h_m_pf8: [u8; 8] = " sc=";
var d3h_m_pf9: [u8; 8] = " set=";
fn d3h_prof_line() -> u64 {
    if d3h_prof != 2 || d3h_pn[0] < 10000 {
        d3h_pn[0] = 0;
        return 0;
    }
    d3h_puts(bufaddr(d3h_m_pf), 48);
    put_num(d3h_pn[0]);
    d3h_puts(bufaddr(d3h_m_pf0), 8);
    put_num(d3h_pn[1]);
    d3h_puts(bufaddr(d3h_m_pf1), 8);
    put_num(d3h_pn[2]);
    d3h_puts(bufaddr(d3h_m_pf2), 8);
    put_num(d3h_pn[3]);
    d3h_puts(bufaddr(d3h_m_pf3), 8);
    put_num(d3h_pt[0] / 1000);
    d3h_puts(bufaddr(d3h_m_pf4), 8);
    put_num(d3h_pt[1] / 1000);
    d3h_puts(bufaddr(d3h_m_pf5), 8);
    put_num(d3h_pt[2] / 1000);
    d3h_puts(bufaddr(d3h_m_pf6), 8);
    put_num(d3h_pt[3] / 1000);
    d3h_puts(bufaddr(d3h_m_pf7), 8);
    put_num(d3h_pt[4] / 1000);
    d3h_puts(bufaddr(d3h_m_pf8), 8);
    put_num(d3h_pt[5] / 1000);
    d3h_puts(bufaddr(d3h_m_pf9), 8);
    put_num(d3h_pt[6] / 1000);
    put(10);
    flush();
    let z = 0;
    while z < 8 fuel 8 {
        d3h_pt[z] = 0;
        if z < 4 {
            d3h_pn[z] = 0;
        }
        z = z + 1;
    }
    return 0;
}

// Before an eviction (between blocks, node/state_disk3.tl d3_idle): what
// commits wrote to the ring and the seen set since the last build or sync,
// into the tables.
// The sync window (docs/engine/disk3_states.md machine 21): d3h_sync opens
// it (the readers' generation odd while the tables are held), the eviction
// runs inside it (node/state_disk3.tl d3_evict_sy, a use), and
// d3h_after_evict closes it (rebuilding the tables when the sync dropped
// them). A sync left open, or closed twice, does not compile.
session D3Sync {
    -> SyOpen by d3h_sync;
    SyOpen -> by d3h_after_evict;
}

// One line a drop at a sync (each costs a rebuild after the eviction):
// "state_disk3: nonce tables dropped at sync: slots S adv A p0 P cap C ahead H ptr Q"
var d3h_m_dr: [u8; 64] = "state_disk3: nonce tables dropped at sync: slots ";
var d3h_m_dr1: [u8; 8] = " adv ";
var d3h_m_dr2: [u8; 8] = " p0 ";
var d3h_m_dr3: [u8; 8] = " cap ";
var d3h_m_dr4: [u8; 8] = " ahead ";
var d3h_m_dr5: [u8; 8] = " ptr ";
var d3h_dr: [u64; 8];              // the last drop's words, [6] 1 until printed
fn d3h_drop_line() -> u64 {
    if d3h_dr[6] != 1 {
        return 0;
    }
    d3h_dr[6] = 0;
    d3h_puts(bufaddr(d3h_m_dr), 64);
    put_num(d3h_dr[0]);
    d3h_puts(bufaddr(d3h_m_dr1), 8);
    put_num(d3h_dr[1]);
    d3h_puts(bufaddr(d3h_m_dr2), 8);
    put_num(d3h_dr[2]);
    d3h_puts(bufaddr(d3h_m_dr3), 8);
    put_num(d3h_dr[3]);
    d3h_puts(bufaddr(d3h_m_dr4), 8);
    put_num(d3h_dr[4]);
    d3h_puts(bufaddr(d3h_m_dr5), 8);
    put_num(d3h_dr[5]);
    put(10);
    flush();
    return 0;
}

// "state_disk3: nonce sync waited U us for the builder" (over 10 ms)
var d3h_m_wt: [u8; 48] = "state_disk3: nonce sync waited ";
var d3h_m_wt1: [u8; 32] = " us for the builder";
fn d3h_wait_line(ns: u64) -> u64 {
    if ns < 10000000 {
        return 0;
    }
    d3h_puts(bufaddr(d3h_m_wt), 48);
    put_num(ns / 1000);
    d3h_puts(bufaddr(d3h_m_wt1), 32);
    put(10);
    flush();
    return 0;
}

fn d3h_sync() -> SyOpen {
    d3h_sync0();
    return 1;
}

fn d3h_sync0() -> u64 {
    if d3hb_on == 1 {
        // the builder syncs the tables (d3hb_*): no walk here
        return d3h_bsync0();
    }
    if d3h_st == 3 && d3h_pid == d3_getpid() {
        // the builder's tables are needed now: wait for it
        let tw = r3s_now();
        d3h_poll(1);
        d3h_wait_line(wsub(r3s_now(), tw));
    }
    if d3h_st != 1 || d3h_pid != d3_getpid() {
        return 0;
    }
    d3h_prof_read();
    // the readers' generation odd from here until after the eviction that
    // follows (d3h_after_evict; node/state_disk3_rds.tl)
    d3rs_lock();
    d3h_ev = 0;
    d3h_sv = 0;
    let a = v3t_afind(bufaddr(d3h_naddr));
    if a == 0 {
        return 0;
    }
    let w = bufaddr(d3h_w);
    v3t_z32(w, 32, 0);
    d3h_put64be(mpt_sl(w, 32, 24, 8), 3);
    let ep = v3t_sfind(bufaddr(d3h_naddr), w);
    if ep == 0 {
        return 0;
    }
    let v = bufaddr(d3h_v);
    v3t_scommitted(ep, v);
    let p1 = d3h_be64(v);
    if p1 >= D3H_CAP {
        return d3h_off(11);
    }
    // where the pointer wraps: the pre-T11 capacity when it wrapped there
    // since the last sync (a T11 wrap as well would be past a lap of it)
    let cap = D3H_CAP;
    if d3h_wrap0 == 1 {
        cap = d3h_cap0;
    }
    // the advance (d3h_adv, from the pointer's committed moves) bounds a
    // lap; the owner's slot-entry count is no sign of one (a ring slot and a
    // seen slot an index pass the capacity at half a lap)
    if d3h_adv >= D3H_CAP || d3h_p0 >= cap || d3h_ahead(cap) != p1 {
        // the ring may have come round since (or a walk would not end at
        // the pointer): read it all again after the eviction
        if d3h_adv < D3H_CAP && d3h_p0 < cap && d3h_ahead(cap) != p1 {
            d3h_ndrift = wadd(d3h_ndrift, 1);
        }
        d3h_dr[0] = v3t_anslots(a);
        d3h_dr[1] = d3h_adv;
        d3h_dr[2] = d3h_p0;
        d3h_dr[3] = cap;
        d3h_dr[4] = d3h_ahead(cap);
        d3h_dr[5] = p1;
        d3h_dr[6] = 1;
        d3h_st = 0;
        d3rs_unheld();
        return 0;
    }
    let t0 = d3h_now();
    let i = d3h_p0;
    let n = 0;
    let all = 0;
    if d3h_lap(cap) == 1 {
        // a pre-T11 ring came round since the last sync: any index of it
        // may have been written since, so every one is synced
        all = 1;
        d3h_nlap = wadd(d3h_nlap, 1);
    }
    while (all == 1 || i != p1) && n < cap && n < D3H_CAP fuel D3H_CAP {
        if d3h_sync_one(i) == 0 {
            return d3h_off(7);
        }
        i = wadd(i, 1);
        if i >= cap {
            i = 0;
        }
        n = n + 1;
    }
    d3h_prof_line();
    d3h_adv = 0;
    d3h_wrap0 = 0;
    d3h_p0 = p1;
    d3h_exp = p1;
    d3h_syncs = wadd(d3h_syncs, 1);
    d3h_ms = wadd(d3h_ms, wsub(d3h_now(), t0));
    if d3_mib < 64 {
        // tests' tiny budgets: a line at every sync
        d3h_log(n);
    }
    return 0;
}

// The pointer's advance from a to b over one block (or the gap a build
// starts with): from below the pre-T11 capacity to a smaller value it
// wrapped there (d3h_wrap0, d3h_small); a pointer at or past that
// capacity is a T11 ring's (d3h_small 0). See D3H_CAP0.
fn d3h_fwd(a: u64, b: u64) -> u64 {
    if b >= a {
        if b >= d3h_cap0 {
            d3h_small = 0;
        }
        return wsub(b, a);
    }
    if a >= d3h_cap0 {
        d3h_small = 0;
        return wadd(wsub(D3H_CAP, a), b);
    }
    d3h_wrap0 = 1;
    d3h_small = 1;
    return wadd(wsub(d3h_cap0, a), b);
}

// 1 when the advance since the last sync is a lap of a ring of capacity cap.
fn d3h_lap(cap: u64) -> u64 {
    if d3h_adv >= cap {
        return 1;
    }
    return 0;
}

// Where a walk from d3h_p0 over the advance ends, the ring wrapping at cap.
fn d3h_ahead(cap: u64) -> u64 {
    if cap == 0 {
        return D3H_CAP;
    }
    let e = wadd(d3h_p0, d3h_adv % cap);
    if e >= cap {
        e = wsub(e, cap);
    }
    return e;
}

// The pointer slot's (slot 3) entry, or 0 when the record table holds none.
fn d3h_ptr_ent() -> u64 {
    let w = bufaddr(d3h_w);
    v3t_z32(w, 32, 0);
    d3h_put64be(mpt_sl(w, 32, 24, 8), 3);
    return v3t_sfind(bufaddr(d3h_naddr), w);
}

// At a build (d3h_p0 the store's pointer): the advance starts at the gap to
// the committed pointer the record table holds (none: 0).
fn d3h_track0() -> u64 {
    d3h_adv = 0;
    d3h_wrap0 = 0;
    let ep = d3h_ptr_ent();
    if ep == 0 {
        return 0;
    }
    let v = bufaddr(d3h_v);
    v3t_scommitted(ep, v);
    let pc = d3h_be64(v);
    if pc >= D3H_CAP || d3h_p0 >= D3H_CAP {
        d3h_adv = D3H_CAP;
        return 0;
    }
    d3h_adv = d3h_fwd(d3h_p0, pc);
    return 0;
}

// A commit of the slot the table is positioned at (d3h_commit, before
// v3t_commit1): its move of the pointer added to the advance. A slot that
// wrote the pointer holds its entry (an eviction drops no version), so no
// entry is no move.
fn d3h_track() -> u64 {
    let ep = d3h_ptr_ent();
    if ep == 0 {
        return 0;
    }
    let v = bufaddr(d3h_v);
    v3t_scommitted(ep, v);
    let a = d3h_be64(v);
    v3t_sget(ep, v);
    let b = d3h_be64(v);
    if a >= D3H_CAP || b >= D3H_CAP {
        d3h_adv = D3H_CAP;
        return 0;
    }
    d3h_adv = wadd(d3h_adv, d3h_fwd(a, b));
    d3h_ntrack = wadd(d3h_ntrack, 1);
    if d3t_hlap(d3h_ntrack) == 1 {
        // tests (TL_D3T_HLAP): a lap of the T11 ring counted here, so the
        // next sync must drop the tables on the advance alone
        d3h_adv = wadd(d3h_adv, D3H_CAP);
    }
    return 0;
}

var d3h_ntrack: u64;               // commits that moved the pointer (d3h_track)

// "state_disk3: nonce tables rebuilt in U us" (d3h_after_evict)
var d3h_m_rb: [u8; 48] = "state_disk3: nonce tables rebuilt in ";
var d3h_m_rb1: [u8; 8] = " us";
fn d3h_rb_line(ns: u64) -> u64 {
    d3h_puts(bufaddr(d3h_m_rb), 48);
    put_num(ns / 1000);
    d3h_puts(bufaddr(d3h_m_rb1), 8);
    put(10);
    flush();
    return 0;
}

// Before a rebuild over the finalized store: v2's unfinalized (kept)
// layers popped, which d3h_build's scan (v2q_scan) would read, only when v2
// holds any (v2_unfin). Under the stager it holds none: d3s_keep1's leader
// branch builds the stager's entry and returns before v2_keep_given, so the
// kept chain lives in the stager's ring as unpublished entries
// (node/state_disk3_stx.tl), and d3_kpop_to's leader branch would only cut
// those entries (d3x_cut) for the pipeline to build again: nothing the
// rebuild reads. The test builds check that invariant there and hold the
// canary that skips a pop that is needed (tests/d3_canary.tl d3t_h_kpop).
fn d3h_kpop() -> u64 {
    let u = v2_unfin();
    if d3t_h_kpop(u) == 1 {
        return 0;
    }
    if u > 0 {
        return d3_kpop_to(0);
    }
    return 0;
}

// After an eviction: a ring that may have come round is read again, here,
// over the finalized store (the kept layers popped first, d3h_kpop).
fn d3h_after_evict(s: SyOpen) -> u64 {
    if d3hb_on == 1 {
        // the builder's sync: what the limit held (the headroom line)
        d3h_bpeak();
    }
    if d3hb_on != 1 && d3h_st == 0 && d3h_mem != 0 && d3h_pid == d3_getpid() {
        d3h_kpop();
        let p = d3h_ptr_store();
        if p >= D3H_CAP {
            return d3h_off(1);
        }
        d3h_p0 = p;
        d3h_track0();
        d3h_zero();
        d3rs_repub();
        let tb = r3s_now();
        d3h_build();
        d3h_rb_line(wsub(r3s_now(), tb));
        d3h_log(0);
    }
    // the sync's generation even again (when held)
    d3rs_unlock();
    d3h_drop_line();
    return 0;
}

// A commit of overlay slot x (node/state_disk3.tl d3_commit1, before
// v3t_commit1): a destroy of the precompile in it would empty the store's
// slots of it under the tables, so they are dropped (no chain destroys a
// precompile; a workload may).
fn d3h_commit(s: FinStaged, x: u64) -> FinHot {
    d3h_commit0(x);
    return s;
}

fn d3h_commit0(x: u64) -> u64 {
    if d3h_st == 0 || d3h_st == 2 || d3h_me() == 0 {
        return 0;
    }
    d3h_track();
    if v3t_ov_wipes(x) == 0 {
        return 0;
    }
    let a = v3t_afind(bufaddr(d3h_naddr));
    if a != 0 && v3t_awipe_in(a, x) != 0 {
        if d3h_st == 3 {
            d3h_poll(1);
        }
        return d3h_off(12);
    }
    return 0;
}

// d3h_answer's hashed key of slot32, for the fill to cache (v3t_sfill_h):
// 1 when it computed one for this slot.
@span(slot32, 32) fn d3h_hk_of(slot32: u64) -> u64 {
    if d3h_hkv == 0 || v3t_eq32(slot32, 32, 0, bufaddr(d3h_raw2), 32, 0) == 0 {
        return 0;
    }
    return 1;
}

@span(return, 32) fn d3h_hkbuf() -> u64 {
    return mpt_sl(bufaddr(d3h_hk), 32, 0, 32);
}

// --- the feeder: ring and seen entries resident ahead of the pointer ---------
//
// Every expiring-nonce transaction reads ring[ptr] and seen[ring[ptr]]:
// slots the record table dropped since the ring last came round, so two
// misses each answered here (a keccak of the slot to find it, a v2q probe,
// the fill) on the validator's thread. Instead the builder, once its
// tables are adopted, stays on as the FEEDER: between blocks the node asks
// it (one request at a time, through a mapping of its own) for the next
// window of ring indices from the pointer, and it writes, per index i, the
// tuple (i + 1, ring[i]'s raw slot and its keccak, the hash h the table
// held, seen[h]'s raw slot and its keccak): pure functions of i and of the
// h it stores beside them. At the next block's end (d3_idle, after any
// eviction) the node inserts from that buffer, for every index from the
// pointer on, ring[i]'s entry with the table's value and seen[h]'s entry
// with the seen table's value when h is still what the table holds (each
// only when the record table has no entry: then the table's value is the
// finalized one, as for d3h_answer's misses), their hashed keys cached. The
// node writes the request words, the feeder the tuples and the done word,
// and the node reads a buffer only once the feeder said it is done and
// before it asks again (the next request takes the other buffer): one
// writer per word. The feeder's reads of the table may race the node's
// syncs; its h is stored with the hashes it computed from it and compared
// with the table's at insertion, so a torn or old read only skips a seen
// entry. TL_D3H_CHECK=1 recomputes every hash and reads every value from
// the store too (75 on a difference). TL_D3H_FEED=0: no feeder; 9 in the
// test builds: the canary (tests/d3_canary.tl d3t_h_feed).
const D3HF_N = 65536;               // ring indices one request covers at most
const D3HF_TE = 192;                // 0 i + 1 | 32 ring raw | 64 its keccak | 96 h | 128 seen raw | 160 its keccak
const D3HF_BB = 12582912;           // a buffer: D3HF_N * D3HF_TE
const D3HF_M = 31465472;            // a 4096-byte header and two buffers, then the dump channel (D3HD_O)
// header: 0 request number (node) | 8 its first ring index | 16 its count |
// 24 stop (node) | 64 the last request done (feeder)

var d3hf_mem: u64;
var d3hf_on: u64;                   // the node uses the feeder unless 0 (TL_D3H_FEED, default 1; 9 in the test builds also a canary, tests/d3_canary.tl d3t_h_feed)
var d3hf_seq: u64;                  // the node's last request
var d3hf_p: u64;                    // its first index and count
var d3hf_n: u64;
var d3hf_prev: u64;                 // the pointer at the last request
var d3hf_cs: u64;                   // the window inserted: from cs, cn indices
var d3hf_cn: u64;
var d3hf_nr: u64;                   // entries inserted: ring, seen
var d3hf_ns: u64;
var d3hf_nx: u64;                   // tuples refused (index or hash changed)
var d3hf_nb: u64;                   // buffers adopted
// What the last adoption left resident (d3hf_adopt): every ring index from
// d3hf_rcs on, d3hf_rcn of them, with what the seen table named; it still
// is while no entry was evicted, no sync changed the tables and no wipe
// scan ran since (d3hf_rmark), so the next adoption starts past it.
var d3hf_rcs: u64;
var d3hf_rcn: u64;
var d3hf_rmk: u64;
// TL_D3HF_KEEP=1 (default 0): the window stays resident across evictions
// and syncs by the lap rule below; 0: any eviction, sync or wipe scan ends
// it (each adoption then probes the whole window again)
var d3hf_keep: u64;
var d3hf_rst: u64;                  // the slot hand's steps when the window's oldest referenced bit was set
var d3hf_rshw: u64;                 // and the slot slab's high-water mark then
var d3hf_nk: u64;                   // indices adoptions skipped as resident
var d3hf_wr: [u64; 16];             // a group's home cells: ring slots, seen slots
var d3hf_ws: [u64; 16];
var d3hf_t1: [u8; 32];
var d3hf_t2: [u8; 32];
var d3hf_m: [u8; 48] = "state_disk3: nonce feeder differs at";

@span(return, D3HF_M) fn d3hf_tab() -> u64 {
    if d3hf_mem == 0 {
        exit(75);
    }
    return d3hf_mem;
}

@span(return, 128) fn d3hf_hdr() -> u64 {
    return mpt_sl(d3hf_tab(), D3HF_M, 0, 128);
}

@span(return, D3HF_TE) fn d3hf_t(b: u64, j: u64) -> u64 {
    if b > 1 || j >= D3HF_N {
        exit(75);
    }
    return mpt_sl(d3hf_tab(), D3HF_M, 4096 + b * D3HF_BB + j * D3HF_TE, D3HF_TE);
}

// The feeder told to exit (d3h_off).
fn d3hf_stop() -> u64 {
    if d3hf_mem != 0 && d3hf_on != 0 {
        pf_w64(d3hf_hdr(), 128, 24, 1);
    }
    d3hf_cn = 0;
    return 0;
}

// 1 when ring index p is in the window the last adoption made resident.
@total fn d3hf_covers(p: u64) -> u64 {
    if d3hf_cn == 0 || p >= D3H_CAP || d3hf_cs >= D3H_CAP {
        return 0;
    }
    let k = wsub(wadd(p, D3H_CAP), d3hf_cs);
    if k >= D3H_CAP {
        k = wsub(k, D3H_CAP);
    }
    if k < d3hf_cn {
        return 1;
    }
    return 0;
}

// In the feeder: request b's n tuples from ring index p on.
fn d3hf_fill(b: u64, p: u64, n: u64) -> u64 {
    let i = p;
    let j = 0;
    while j < n && j < D3HF_N && i < D3H_CAP fuel D3HF_N {
        let t = d3hf_t(b, j);
        let rr = mpt_sl(t, D3HF_TE, 32, 32);
        d3h_rslot(i, rr);
        st_keccak256(rr, 32, mpt_sl(t, D3HF_TE, 64, 32));
        // the test builds' canary: a hashed key off by a bit
        d3t_h_feed(t, i);
        let h = mpt_sl(t, D3HF_TE, 96, 32);
        v3t_cp32(h, 32, 0, d3h_rv(i), 32, 0);
        if v3t_zero(h) == 1 {
            v3t_z32(t, D3HF_TE, 128);
            v3t_z32(t, D3HF_TE, 160);
        } else {
            let sr = mpt_sl(t, D3HF_TE, 128, 32);
            d3h_sslot(h, sr);
            st_keccak256(sr, 32, mpt_sl(t, D3HF_TE, 160, 32));
        }
        pf_w64(t, D3HF_TE, 0, i + 1);
        i = i + 1;
        if i >= D3H_CAP {
            i = 0;
        }
        j = j + 1;
    }
    return 0;
}

// The feeder's loop (the builder's process, once its tables were adopted):
// each new request filled, then its number published; it exits when told
// to, and dies with the node (v2wd_pdeath).
fn d3hf_feed() -> u64 {
    if d3hf_mem == 0 {
        return 0;
    }
    let h = d3hf_hdr();
    let done = pf_r64(h, 128, 64);
    let dd = pf_r64(d3hd_hdr(), 128, 64);
    let it = 0;
    while it < 4611686018427387904 fuel 4611686018427387904 {
        if pf_r64(h, 128, 24) != 0 {
            return 0;
        }
        let s = pf_r64(h, 128, 0);
        let d2 = d3hd_serve(dd);
        // TL_D3H_BSYNC=1: a chunk of the sync between requests
        let sy = d3hb_serve();
        if s != 0 && s != done {
            d3hf_fill(s & 1, pf_r64(h, 128, 8), pf_r64(h, 128, 16));
            done = s;
            pf_w64(h, 128, 64, s);
        } else if d2 == dd && sy == 0 {
            v2wd_nap(1000);
        }
        dd = d2;
        it = it + 1;
    }
    return 0;
}

// --- the dump: every ring index's hash and seen value, for xe's arenas ---------
//
// xe's x3 cache holds the ring and the seen set exact once every ring slot
// is held in its epoch (xe/xe_x4.tl x4_covered: then x3_ring_need reads
// nothing on the validator's thread). Over disk3 the whole ring is 3M slots
// and their hashes' seen entries, so the node does not read it; the FEEDER
// does instead (xe/xe_x3r.tl), from these tables, a window of indices a
// request: per index i the tuple (i + 1, h = ring[i], seen[h]), the seen
// value from the seen table (zero when it names no entry for h: d3h's
// invariant, seen[h] is nonzero only while the table names it). The channel
// lives in the feeder's mapping past its two buffers (D3HD_O): a header,
// then one buffer, one request at a time (the node writes the request
// words, the feeder the tuples, the answer words and the done word last).
//
// What the answer is. The feeder reads the readers' words
// (node/state_disk3_rds.tl, d3rs_hd) first: the generation g0 (even and
// nonzero), held 1, S (the table's epoch) and P (the committed ring pointer
// the tables hold); then the tuples; then the generation again. Only when
// it is g0 does it answer 1 with S and P: the tables did not change while
// it read them, so every tuple is C(ring[i]) and C(seen[ring[i]]) of the
// still tables C, the committed values at S (d3rs's argument (1)), with P
// their ring pointer. Else it answers 2 (not still: ask again). The node
// takes from them only what the commits after S cannot have changed
// (xe/xe_x3r.tl: no slot in P .. its pointer, no hash that has a cell).
// Racing reads are memory safe as the readers' are (bounded probes, span
// checked; an entry index is checked below D3H_CAP).
//
// header (at D3HD_O): 0 request number (node) | 8 its first index | 16 its
// count | 64 the last request done (feeder) | 72 its answer (1 still, 2
// not) | 80 S | 88 P | 96 tuples written.
const D3HD_O = 25169920;            // the dump channel in the feeder's mapping
const D3HD_N = 65536;               // indices one request covers at most
const D3HD_TE = 96;                 // 0 i + 1 | 32 h | 64 seen[h]
const D3HD_BB = 6291456;            // the buffer: D3HD_N * D3HD_TE

var d3hd_seq: u64;                  // the node's last request (0: none)
var d3hd_nreq: u64;                 // requests made, answers not still
var d3hd_nns: u64;
var d3hd_hk: [u8; 32];              // the feeder's: a seen slot's keccak
var d3hd_sr: [u8; 32];              // and the seen slot

@span(return, 128) fn d3hd_hdr() -> u64 {
    return mpt_sl(d3hf_tab(), D3HF_M, D3HD_O, 128);
}

// Tuple j of the dump's buffer (j below D3HD_N: its callers bound it).
@span(return, D3HD_TE) fn d3hd_t(j: u64) -> u64 {
    return mpt_sl(d3hf_tab(), D3HF_M, D3HD_O + 4096 + (j % D3HD_N) * D3HD_TE, D3HD_TE);
}

// In the feeder: n tuples from ring index i0 on, and the answer words.
fn d3hd_fill(i0: u64, n: u64) -> u64 {
    let w = d3rs_hd();
    let hd = d3hd_hdr();
    let g0 = pf_r64(w, 64, 0);
    let held = pf_r64(w, 64, 8);
    let s0 = pf_r64(w, 64, 16);
    let p0 = pf_r64(w, 64, 24);
    if d3hb_on == 1 {
        // the builder's sync: the epoch and pointer it synced through
        // (this process writes the tables, so they are still while it
        // fills; the owner's writes move g0)
        s0 = d3hb_rd(144);
        p0 = d3hb_rd(152);
    }
    if g0 == 0 || (g0 & 1) == 1 || held != 1 || i0 >= D3H_CAP {
        pf_w64(hd, 128, 96, 0);
        pf_w64(hd, 128, 72, 2);
        return 0;
    }
    let hk = bufaddr(d3hd_hk);
    let sr = bufaddr(d3hd_sr);
    let i = i0;
    let j = 0;
    while j < n && j < D3HD_N fuel D3HD_N {
        let t = d3hd_t(j);
        pf_w64(t, D3HD_TE, 0, i + 1);
        let h = mpt_sl(t, D3HD_TE, 32, 32);
        v3t_cp32(h, 32, 0, d3h_rv(i), 32, 0);
        v3t_z32(t, D3HD_TE, 64);
        if v3t_zero(h) == 0 {
            d3h_sslot(h, sr);
            st_keccak256(sr, 32, hk);
            let e = v2q_get(d3h_q(), D3H_QB, hk);
            if e != V2_NONE && e < D3H_CAP {
                v3t_cp32(t, D3HD_TE, 64, d3h_svv(e), 32, 0);
            }
        }
        i = i + 1;
        if i >= D3H_CAP {
            i = 0;
        }
        j = j + 1;
    }
    pf_w64(hd, 128, 80, s0);
    pf_w64(hd, 128, 88, p0);
    pf_w64(hd, 128, 96, j);
    if pf_r64(w, 64, 0) != g0 {
        pf_w64(hd, 128, 72, 2);
        return 0;
    }
    pf_w64(hd, 128, 72, 1);
    return 0;
}

// In the feeder's loop: a new dump request served, then its number
// published (after the tuples and the answer). The last one done, or done.
fn d3hd_serve(done: u64) -> u64 {
    let hd = d3hd_hdr();
    let s = pf_r64(hd, 128, 0);
    if s == 0 || s == done {
        return done;
    }
    d3hd_fill(pf_r64(hd, 128, 8), pf_r64(hd, 128, 16));
    pf_w64(hd, 128, 64, s);
    return s;
}

// The node (the store's owner, tables held, the feeder on): request n
// tuples from ring index i0 on. 1 when asked, 0 when it cannot be (not
// held, a pre-T11 ring, a request still out).
fn d3hd_req(i0: u64, n: u64) -> u64 {
    if d3h_st == 3 && d3h_me() == 1 {
        d3h_poll(0);
    }
    if d3hf_mem == 0 || d3h_st != 1 || d3h_me() == 0 || st_fork_rd == 3 || d3h_small == 1 {
        return 0;
    }
    if i0 >= D3H_CAP || n == 0 || n > D3HD_N {
        return 0;
    }
    let hd = d3hd_hdr();
    if d3hd_seq != 0 && pf_r64(hd, 128, 64) != d3hd_seq {
        return 0;
    }
    pf_w64(hd, 128, 8, i0);
    pf_w64(hd, 128, 16, n);
    d3hd_seq = wadd(d3hd_seq, 1);
    d3hd_nreq = wadd(d3hd_nreq, 1);
    pf_w64(hd, 128, 0, d3hd_seq);
    return 1;
}

// The node: the last request's answer: 0 not done yet (or none out), 1
// done and still (tuples d3hd_t(0 .. d3hd_cnt() - 1), d3hd_ptr() their
// P), 2 done but not still, or the tables not held since (ask again).
fn d3hd_get() -> u64 {
    if d3hf_mem == 0 || d3hd_seq == 0 {
        return 0;
    }
    let hd = d3hd_hdr();
    if pf_r64(hd, 128, 64) != d3hd_seq {
        return 0;
    }
    if d3h_st != 1 || pf_r64(hd, 128, 72) != 1 {
        d3hd_nns = wadd(d3hd_nns, 1);
        return 2;
    }
    return 1;
}

fn d3hd_cnt() -> u64 {
    return pf_r64(d3hd_hdr(), 128, 96);
}

fn d3hd_ptr() -> u64 {
    return pf_r64(d3hd_hdr(), 128, 88);
}

fn d3hf_poll() -> u64 {
    if d3h_st == 3 && d3h_pid == d3_getpid() {
        d3h_poll(0);
    }
    return 0;
}

// The pointer as the position sees it (D3H_CAP: not resident).
fn d3hf_ptr() -> u64 {
    let w = bufaddr(d3h_w);
    v3t_z32(w, 32, 0);
    d3h_put64be(mpt_sl(w, 32, 24, 8), 3);
    let ep = v3t_sfind(bufaddr(d3h_naddr), w);
    if ep == 0 {
        return D3H_CAP;
    }
    let v = bufaddr(d3h_v);
    v3t_sget(ep, v);
    let p = d3h_be64(v);
    if p >= D3H_CAP {
        return D3H_CAP;
    }
    return p;
}

// Check mode: the tuple's hash of raw (at off) recomputed, and the value
// val the store's.
@span(t, D3HF_TE, val, 32) fn d3hf_check(t: u64, off: u64, val: u64) -> u64 {
    if d3h_check != 1 || off > 160 {
        return 0;
    }
    let x = bufaddr(d3hf_t1);
    st_keccak256(mpt_sl(t, D3HF_TE, off, 32), 32, x);
    let y = bufaddr(d3hf_t2);
    v3t_z32(y, 32, 0);
    v2_slot(bufaddr(d3h_naddr), mpt_sl(t, D3HF_TE, off, 32), y);
    if v3t_eq32(x, 32, 0, t, D3HF_TE, off + 32) == 0 || v3t_eq32(y, 32, 0, val, 32, 0) == 0 {
        d3h_puts(bufaddr(d3hf_m), 48);
        put(32);
        put_num(off);
        put(10);
        flush();
        exit(75);
    }
    return 0;
}

// The table changes under which a resident window may not stay resident:
// evictions, the tables' syncs and wipe scans so far (0 never matches: the
// first adoption has nothing to keep).
//
// TL_D3HF_KEEP=1: wipe scans only. An adoption sets the
// referenced bit of every window entry it probes or inserts (v3t_sref; a
// fill sets it too), and CLOCK eviction drops an entry only at the slot
// hand's second pass over it after that, a whole lap of the slab (v3t_shw
// steps, which only grows) later at least. So no window entry was evicted
// while the hand moved fewer than the high-water mark's steps since the
// oldest bit was set (d3hf_rst, d3hf_rshw); past half of that the next
// adoption probes the whole window again, setting every bit anew. A sync
// writes only the ring indices committed since the last one (behind the
// pointer, the window starts at it) and the seen slots of the hashes they
// held and hold, which no index ahead of the pointer holds (a hash is in
// the ring once while seen names it), so it changes nothing an adoption
// inserted. Nothing here is needed for the answers' values: a window index
// wrongly taken as resident only sends its miss to the store
// (node/state_disk3.tl d3_slot), as before the feeder.
fn d3hf_rmark() -> u64 {
    if d3hf_keep == 0 {
        return wadd(wadd(wadd(v3t_stat(4), v3t_stat(5)), wadd(v3t_stat(6), d3h_syncs)), 1);
    }
    return wadd(v3t_stat(6), 1);
}

// 1 while the window's referenced bits still hold it resident (the lap
// rule above), with half a lap to spare.
fn d3hf_lap_ok() -> u64 {
    if d3hf_keep == 0 {
        return 1;
    }
    let shw = v3t_stat(20);
    if shw < d3hf_rshw {
        return 0;
    }
    if wsub(v3t_stat(19), d3hf_rst) >= d3hf_rshw / 2 {
        return 0;
    }
    return 1;
}

// Indices from p on the last adoption left resident (0 when it may not
// hold any more).
fn d3hf_kept(p: u64) -> u64 {
    if d3hf_rcn == 0 || d3hf_rmk != d3hf_rmark() || p >= D3H_CAP || d3hf_rcs >= D3H_CAP || d3hf_lap_ok() == 0 {
        return 0;
    }
    let d = wsub(wadd(p, D3H_CAP), d3hf_rcs);
    if d >= D3H_CAP {
        d = wsub(d, D3H_CAP);
    }
    if d > d3hf_rcn {
        return 0;
    }
    return d3hf_rcn - d;
}

// Tuples j0 .. j0 + m of buffer b warmed: the home buckets of their ring and
// seen slots (the other bucket too when a home spilled), then the entries
// they name (store/v3_rt.tl v3t_shome,
// v3t_swent), so the group's index misses overlap.
fn d3hf_warm(b: u64, j0: u64, m: u64) -> u64 {
    let own = bufaddr(d3h_naddr);
    let g = 0;
    while g < 16 fuel 16 {
        if g >= m || wadd(j0, g) >= D3HF_N {
            break;
        }
        let t = d3hf_t(b, wadd(j0, g));
        d3hf_wr[g] = v3t_shome(own, mpt_sl(t, D3HF_TE, 32, 32));
        d3hf_ws[g] = 0;
        if v3t_zero(mpt_sl(t, D3HF_TE, 96, 32)) == 0 {
            d3hf_ws[g] = v3t_shome(own, mpt_sl(t, D3HF_TE, 128, 32));
        }
        g = g + 1;
    }
    let q = 0;
    while q < 16 fuel 16 {
        if q >= g {
            break;
        }
        v3t_swent(d3hf_wr[q]);
        v3t_swent(d3hf_ws[q]);
        q = q + 1;
    }
    return 0;
}

// Buffer b (request d3hf_p, d3hf_n): every index from the pointer p on
// made resident; the window covered from p is what was (d3hf_covers).
// Indices the last adoption left resident are skipped (d3hf_kept): probing
// them again finds every entry it would insert.
fn d3hf_adopt(b: u64, p: u64) -> u64 {
    let kept = d3hf_kept(p);
    d3hf_rcn = 0;
    let own = bufaddr(d3h_naddr);
    let a = d3_acct(own);
    if d3_scold(a) != 1 {
        return 0;
    }
    let k = wsub(wadd(p, D3H_CAP), d3hf_p);
    if k >= D3H_CAP {
        k = wsub(k, D3H_CAP);
    }
    if k >= d3hf_n || wadd(v3t_stat(1), wadd(wmul(d3hf_n, 2), 4096)) >= v3t_smax() {
        return 0;
    }
    d3hf_nb = wadd(d3hf_nb, 1);
    if d3_mib < 64 && (d3hf_nb & 63) == 1 {
        // tests' small budgets: a line now and then (the last one counts)
        d3h_log(0);
    }
    let ok = 1;
    d3hf_cs = p;
    d3hf_cn = 0;
    let j = k;
    let i = p;
    if kept == 0 || kept >= D3H_CAP {
        // every index probed below: every referenced bit set from here
        d3hf_rst = v3t_stat(19);
        d3hf_rshw = v3t_stat(20);
    }
    if kept > 0 && kept < D3H_CAP {
        // the start of the window is resident already
        d3hf_cn = kept;
        d3hf_nk = wadd(d3hf_nk, kept);
        j = wadd(k, kept);
        i = wadd(p, kept) % D3H_CAP;
    }
    let wj = j;
    while j < d3hf_n && j < D3HF_N fuel D3HF_N {
        if j == wj {
            d3hf_warm(b, j, wsub(d3hf_n, j));
            wj = wadd(j, 16);
        }
        let t = d3hf_t(b, j);
        if pf_r64(t, D3HF_TE, 0) != i + 1 {
            d3hf_nx = wadd(d3hf_nx, 1);
            ok = 0;
        } else {
            // the tables' values copied first, then the builder's
            // generation read again (TL_D3H_BSYNC=1: it writes them
            // meanwhile, odd while it does; 0 and still without it): a
            // tuple whose values may be torn is inserted from neither
            let gb = d3hb_gen();
            let rv = bufaddr(d3hb_t1);
            v3t_cp32(rv, 32, 0, d3h_rv(i), 32, 0);
            let sv = bufaddr(d3hb_t2);
            let named = 0;
            if v3t_zero(rv) == 0 && v3t_eq32(rv, 32, 0, t, D3HF_TE, 96) == 1 {
                let q = v2q_get(d3h_q(), D3H_QB, mpt_sl(t, D3HF_TE, 160, 32));
                if q != V2_NONE && q < D3H_CAP {
                    v3t_cp32(sv, 32, 0, d3h_svv(q), 32, 0);
                    named = 1;
                }
            }
            if (gb & 1) == 1 || d3hb_gen() != gb {
                d3hf_nx = wadd(d3hf_nx, 1);
                d3hb_nbr = wadd(d3hb_nbr, 1);
                ok = 0;
            } else {
                let rr = mpt_sl(t, D3HF_TE, 32, 32);
                let fr = v3t_sfind(own, rr);
                if fr == 0 {
                    d3hf_check(t, 32, rv);
                    v3t_sfill_h(v3t_own(D3Site.Feed), a, own, rr, rv, mpt_sl(t, D3HF_TE, 64, 32));
                    d3hf_nr = wadd(d3hf_nr, 1);
                } else if d3hf_keep == 1 {
                    v3t_sref(fr);
                }
                if v3t_zero(rv) == 0 {
                    if v3t_eq32(rv, 32, 0, t, D3HF_TE, 96) == 0 {
                        d3hf_nx = wadd(d3hf_nx, 1);
                    } else {
                        let sr = mpt_sl(t, D3HF_TE, 128, 32);
                        let fs = v3t_sfind(own, sr);
                        if fs != 0 && d3hf_keep == 1 {
                            v3t_sref(fs);
                        }
                        if fs == 0 && named == 1 {
                            d3hf_check(t, 128, sv);
                            v3t_sfill_h(v3t_own(D3Site.Feed), a, own, sr, sv, mpt_sl(t, D3HF_TE, 160, 32));
                            d3hf_ns = wadd(d3hf_ns, 1);
                        }
                    }
                }
                if ok == 1 {
                    d3hf_cn = wadd(d3hf_cn, 1);
                }
            }
        }
        i = i + 1;
        if i >= D3H_CAP {
            i = 0;
        }
        j = j + 1;
    }
    d3hf_rcs = d3hf_cs;
    d3hf_rcn = d3hf_cn;
    d3hf_rmk = d3hf_rmark();
    return 0;
}

// Between blocks (node/state_disk3.tl d3_idle, after any eviction), in the
// owner: the done buffer's entries inserted, and the next window asked
// for: from the pointer, three times the last block's advance and 1,024
// more (at most D3HF_N).
fn d3hf_step(e: IdEvicted) -> u64 {
    let t0 = r3s_now();
    let rc = d3hf_step0();
    d3_lt(4, t0);
    return rc;
}

fn d3hf_step0() -> u64 {
    d3hf_cn = 0;
    // a builder that finished while no miss polled it, adopted here (a
    // table that holds the owner's slots never asks d3h_answer again)
    d3hf_poll();
    if d3hf_on == 0 || d3hf_mem == 0 || d3h_st != 1 || d3h_pid != d3_getpid() || st_fork_rd == 3 {
        return 0;
    }
    let p = d3hf_ptr();
    if p >= D3H_CAP {
        return 0;
    }
    let h = d3hf_hdr();
    let done = pf_r64(h, 128, 64);
    if d3hf_seq != 0 && done != d3hf_seq {
        // the feeder is still on the last request
        return 0;
    }
    if d3hf_seq != 0 {
        d3hf_adopt(d3hf_seq & 1, p);
    }
    let adv = wsub(wadd(p, D3H_CAP), d3hf_prev);
    if adv >= D3H_CAP {
        adv = wsub(adv, D3H_CAP);
    }
    if d3hf_seq == 0 {
        adv = 0;
    }
    let n = wadd(wmul(adv, 3), 1024);
    if n > D3HF_N {
        n = D3HF_N;
    }
    d3hf_prev = p;
    d3hf_p = p;
    d3hf_n = n;
    d3hf_seq = wadd(d3hf_seq, 1);
    pf_w64(h, 128, 8, p);
    pf_w64(h, 128, 16, n);
    pf_w64(h, 128, 0, d3hf_seq);
    return 0;
}

// --- the builder's sync (TL_D3H_BSYNC=1) -------------------------------------
//
// Before each eviction the owner's sync (d3h_sync0) walks every ring index
// the committed pointer moved since the last one: per index a keccak, the
// ring slot's entry, then the seen slots of the hash it held and holds
// (each a keccak, a find, a committed read and the seen table's write), on
// the validator's thread. At 150k tx/s that is ~32k ring and ~64k seen
// indices a block, ~6 us each: 100-200 ms of every block. With
// TL_D3H_BSYNC=1 (default 0) the builder does it instead, as it stays on
// after its build (the feeder's process, d3hf_feed), from the store:
//
//   - the owner publishes every block's pointer move as a request (d3h_bpub,
//     between blocks, before the eviction): its first index a, its count n
//     (n at least the capacity: every index once, a pre-T11 ring that came
//     round), where it wraps and its epoch (v3t_epoch, at least every
//     commit's in it) into a ring of D3HB_RN requests; Q, the epoch through
//     which every commit's move is published; F, the epoch through which
//     the store finalized (v3t_epoch, or with the stager d3x_done);
//   - the builder takes the oldest request once F reaches its epoch e, its
//     v2 reader slot's view moved on after reading F (so the view holds
//     every block through e: finalized layers only, v2e_finonly), and for
//     each of its indices i reads ring[i] from the store into the ring
//     table and the seen slots of the hash the table held and the one it
//     holds (d3hb_one); after the request, S := e (with none left, S := Q);
//   - the owner keeps every slot entry of the Nonce precompile whose
//     committed value changed after S resident (store/v3_rt.tl
//     v3t_evict_olim: limit S + 1), so a miss is of a key that last changed
//     at an epoch c <= S, and the tables hold its value at c.
// Why the tables hold it: the requests are taken in order, each index's
// read at a view at least as new as every request's before it, and every
// commit that changed a ring or seen slot moved the pointer over that ring
// index (check_and_mark writes ring[ptr], seen[new] and seen[old] together;
// a destroy drops the tables, d3h_commit). For x = ring[i] whose last
// change c <= S, the request of c was taken at a view >= c, and no later
// one before S names i: the table holds its value at c. A seen slot changes
// only as the hash a ring index held (zeroed) or holds (set): the request
// of that index's write reads it at a view >= c, the "old" hash being the
// table's (the value an earlier, older or equal view read: when a view
// already held the overwrite, its read already cleared the older hash and
// set the newer one). A view newer than S only gives keys that changed
// after S their newer values, and those are resident. Reading the store
// needs no entry resident: the build, a rebuild and every request hold the
// same rule whatever was evicted.
//
// One writer at a time: the tables, and the holder's words below (tail,
// done, S, P and the seen table's counts), belong to the builder except
// while the owner holds them: the owner sets its word LW odd, fences, and
// waits until the builder's BB is even (d3hb_acq); the builder sets BB odd,
// fences, and takes a chunk (at most D3HB_C indices) only while LW is
// even (d3hb_serve): Dekker's handshake (x86 TSO: fence_sl orders the store
// before the load), so they never write at once. The owner takes them for
// its fallback walk (below), a rebuild after a lap, and an off.
// Readers of the tables while the builder writes: the owner's own answers
// and feeder insertions (d3h_answer1, d3hf_adopt) and the forked readers
// (node/state_disk3_rds.tl d3rs_try) read GB, the builder's generation
// (odd while it writes, the builder its one writer), before and after:
// odd or moved, the store answers. The owner's own writes move the
// readers' generation as before (d3rs_lock), and the eviction still runs
// inside its odd window.
//
// The lag bound: before an eviction, when v3t_epoch - S exceeds TL_D3H_LAG
// (blocks, default 16), the owner walks the oldest requests itself until it
// does not (d3h_bfall: today's walk, d3h_sync_one, from the record table's
// committed values: the limit kept every change since S resident),
// "state_disk3: nonce sync fallback: lag L blocks, walking K indices on L"
// once an episode. A T11 lap (an advance of the capacity) or a walk that
// would not end at the pointer: the owner holds the tables, rebuilds them
// inline from the store (d3h_brebuild, as without the builder: seconds at
// 75 GiB), drops the requests published so far (the build read them) and
// publishes the gap from the store's pointer to the committed one as the
// next request. At open the builder builds, then syncs from the gap at the
// fork on; the owner applies the limit from its adoption (state 4) and
// answers once S reaches the adoption's epoch (every eviction made without
// the limit came before it: d3hb_r).
//
// The words (d3hb_tab: D3HB_M bytes from the page boundary past the
// tables' D3H_M in their mapping, made at d3h_init before anything forks;
// never punched): a 4096-byte header, then the ring.
//   the owner: 0 head (requests published) | 8 Q | 16 F | 24 LW
//   the builder: 64 BB | 72 GB | 80 failed (1 the seen set no longer fits,
//     2 a request it cannot read) | 88 chunks | 96 indices synced | 104
//     unused | 112 its view's moves
//   the holder: 128 tail (requests taken) | 136 done (indices of the tail
//     request synced) | 144 S | 152 P (the pointer the tables hold) | 160
//     the seen table's count | 168 its next entry | 176 its free entries
//   a request (at 4096 + 32 k): 0 a | 8 n | 16 where it wraps | 24 its epoch
// Check mode (TL_D3H_CHECK=1): every answer the store's as before, and every
// request the builder says it synced checked by the owner (d3h_bchk).
// Canaries (test builds, tests/d3_canary.tl): TL_D3T_HBSKIP=N the builder
// skips ring index N - 1, TL_D3T_HBAHEAD=1 it publishes S one ahead of what
// it synced; tests/node/state_disk3/run.sh catches both (TL_D3H_CHECK=1).
const D3HB_RN = 1024;               // requests the ring holds
const D3HB_RE = 32;                 // a request's bytes
const D3HB_M = 36864;               // the header and D3HB_RN requests
const D3HB_C = 256;                 // ring indices a chunk syncs at most

var d3hb_mem: u64;                  // d3h_mem once mapped (d3h_init): the words are past the tables'
var d3hb_on: u64;                   // TL_D3H_BSYNC (default 0; 1 the builder syncs)
var d3hb_lag: u64;                  // TL_D3H_LAG (default 16 blocks)
var d3hb_k_on: [u8; 16] = "TL_D3H_BSYNC=";
var d3hb_k_lag: [u8; 16] = "TL_D3H_LAG=";
var d3hb_head: u64;                 // the owner: requests published
var d3hb_lw: u64;                   // the owner: its LW
var d3hb_bb: u64;                   // the builder: its BB
var d3hb_gbc: u64;                  // the builder: its GB
var d3hb_vf: u64;                   // the builder: its view holds every block through this epoch
var d3hb_r: u64;                    // the owner: its adoption's epoch (state 4 answers once S reaches it)
var d3hb_svg: u64;                  // the owner: GB when d3h_sv was set
var d3hb_ni: u64;                   // the builder: indices taken (the canary's count)
var d3hb_nbr: u64;                  // the owner: reads refused (GB odd or moved)
var d3hb_nacq: u64;                 // the owner: holds taken
var d3hb_nfb: u64;                  // fallback episodes
var d3hb_nfw: u64;                  // indices the fallbacks walked
var d3hb_fbl: u64;                  // the sync count at the last fallback
var d3hb_pko: u64;                  // the most slot entries one eviction pass kept for the limit
var d3hb_pks: u64;                  // the most Nonce slot entries resident at a sync
var d3hb_t1: [u8; 32];
var d3hb_t2: [u8; 32];
var d3hb_nv: [u8; 32];
var d3hb_hs: [u8; 32];
var d3hb_hs2: [u8; 32];
var d3hb_vo: [u8; 32];
var d3hb_vn: [u8; 32];

// (in the tables' mapping, past the page d3h_zero's punch of D3H_M bytes
// ends in)
@span(return, D3HB_M) fn d3hb_tab() -> u64 {
    return mpt_sl(d3h_tab(), D3H_MA, D3HB_O, D3HB_M);
}

@span(return, 4096) fn d3hb_hdr() -> u64 {
    return mpt_sl(d3hb_tab(), D3HB_M, 0, 4096);
}

// Request k (modulo the ring).
@span(return, D3HB_RE) fn d3hb_req(k: u64) -> u64 {
    return mpt_sl(d3hb_tab(), D3HB_M, 4096 + (k % D3HB_RN) * D3HB_RE, D3HB_RE);
}

fn d3hb_rd(o: u64) -> u64 {
    return pf_r64(d3hb_hdr(), 4096, o);
}

fn d3hb_wr(o: u64, v: u64) -> u64 {
    return pf_w64(d3hb_hdr(), 4096, o, v);
}

// GB (0 without the mapping: never moves).
fn d3hb_gen() -> u64 {
    if d3hb_mem == 0 {
        return 0;
    }
    return pf_r64(d3hb_hdr(), 4096, 72);
}

// The owner at d3h_start (before the fork): nothing published or synced.
fn d3hb_start0() -> u64 {
    if d3hb_on != 1 || d3hb_mem == 0 {
        return 0;
    }
    d3hb_head = 0;
    d3hb_wr(0, 0);
    d3hb_wr(8, 0);
    d3hb_wr(80, 0);
    d3hb_wr(128, 0);
    d3hb_wr(136, 0);
    d3hb_wr(144, 0);
    d3hb_wr(152, d3h_p0);
    return 0;
}

// The builder, its tables built (d3h_child): their counts for the sync.
fn d3hb_child0() -> u64 {
    if d3hb_on != 1 || d3hb_mem == 0 {
        return 0;
    }
    d3hb_wr(160, d3h_nq);
    d3hb_wr(168, d3h_nj);
    d3hb_wr(176, d3h_nf);
    d3hb_bb = d3hb_rd(64);
    d3hb_gbc = d3hb_rd(72);
    d3h_prof_read();
    return 0;
}

// The owner holds the tables: 1, or 0 when the builder died inside a chunk
// (they may be torn). Held until d3hb_rel; held already: 1.
fn d3hb_acq() -> u64 {
    if d3hb_on != 1 || d3hb_mem == 0 || d3rs_own() == 0 {
        return 1;
    }
    if (d3hb_lw & 1) == 1 {
        return 1;
    }
    d3hb_lw = wadd(d3hb_lw, 1);
    d3hb_wr(24, d3hb_lw);
    fence_sl();
    let it = 0;
    let dead = 0;
    while (d3hb_rd(64) & 1) == 1 && dead == 0 && it < 50000000 fuel 50000000 {
        if (it & 4095) == 4095 && d3h_cpid != 0 && d3h_wait(d3h_cpid, 1) == d3h_cpid {
            dead = 1;
        }
        pause();
        it = it + 1;
    }
    d3hb_nacq = wadd(d3hb_nacq, 1);
    if (d3hb_rd(64) & 1) == 1 {
        return 0;
    }
    // the seen table's counts as the builder left them
    d3h_nq = d3hb_rd(160);
    d3h_nj = d3hb_rd(168);
    d3h_nf = d3hb_rd(176);
    return 1;
}

// The tables the builder's again (the counts first).
fn d3hb_rel() -> u64 {
    if d3hb_mem == 0 || (d3hb_lw & 1) == 0 {
        return 0;
    }
    d3hb_wr(160, d3h_nq);
    d3hb_wr(168, d3h_nj);
    d3hb_wr(176, d3h_nf);
    d3hb_lw = wadd(d3hb_lw, 1);
    d3hb_wr(24, d3hb_lw);
    return 0;
}

// At d3h_off, in the owner: the tables held for good, no limit, and the
// builder's reader slot given back (unless it is still building on it).
fn d3h_boff0() -> u64 {
    if d3hb_on != 1 || d3hb_mem == 0 || d3rs_own() == 0 {
        return 0;
    }
    d3hb_acq();
    v3t_evict_olim(v3t_own(D3Site.Evict), 0, 0);
    if d3h_slot != 0 && d3h_st != 3 {
        v2e_release(d3h_slot);
        d3h_slot = 0;
    }
    return 0;
}

// Between blocks (node/state_disk3.tl d3_idle, before the eviction), in the
// owner: the block's pointer move published (d3h_bpub1).
fn d3h_bpub() -> u64 {
    if d3hb_on != 1 || d3h_mem == 0 || d3hb_mem == 0 || st_fork_rd == 3 || d3h_me() == 0 {
        return 0;
    }
    if d3h_st == 3 {
        d3h_poll(0);
    }
    return d3h_bpub1();
}

// The moves since the last request published as one (unless the ring is
// full: then they wait, one request later), then Q and F; a lap or a walk
// that would not end at the pointer rebuilds the tables (d3h_brebuild); a
// builder whose seen set no longer fits turns them off; state 4 answers
// from here once S reached its adoption's epoch.
fn d3h_bpub1() -> u64 {
    if d3hb_on != 1 || d3hb_mem == 0 {
        return 0;
    }
    if d3h_st != 1 && d3h_st != 3 && d3h_st != 4 {
        return 0;
    }
    if d3hb_rd(80) != 0 {
        return d3h_off(7);
    }
    let cap = D3H_CAP;
    if d3h_wrap0 == 1 {
        cap = d3h_cap0;
    }
    // the committed pointer, when its entry is resident (none: no move
    // since the limit let it go, or one during the build, which applies
    // none: the advance alone)
    let ep = d3h_ptr_ent();
    let p1 = D3H_CAP;
    if ep != 0 {
        let v = bufaddr(d3h_v);
        v3t_scommitted(ep, v);
        p1 = d3h_be64(v);
    }
    let bad = 0;
    if d3h_adv >= D3H_CAP || d3h_p0 >= cap {
        bad = 1;
    }
    if ep != 0 && (p1 >= D3H_CAP || d3h_ahead(cap) != p1) {
        bad = 1;
    }
    if bad == 1 {
        if d3h_st != 1 {
            return d3h_off(1);
        }
        return d3h_brebuild(cap, p1);
    }
    d3hb_push(cap);
    let f = v3t_epoch;
    if d3x_on == D3xRole.Leader {
        f = d3x_done();
    }
    d3hb_wr(16, f);
    if d3h_st == 4 && d3hb_rd(144) >= d3hb_r {
        d3h_bheld();
    }
    return 0;
}

// The advance since the last request published as the next one (the ring
// has room), then Q: 1, or 0 when the ring is full.
fn d3hb_push(cap: u64) -> u64 {
    if d3h_adv > 0 {
        if wsub(d3hb_head, d3hb_rd(128)) >= D3HB_RN {
            return 0;
        }
        let q = d3hb_req(d3hb_head);
        pf_w64(q, D3HB_RE, 0, d3h_p0);
        pf_w64(q, D3HB_RE, 8, d3h_adv);
        pf_w64(q, D3HB_RE, 16, cap);
        pf_w64(q, D3HB_RE, 24, v3t_epoch);
        d3hb_head = wadd(d3hb_head, 1);
        d3hb_wr(0, d3hb_head);
        d3h_p0 = d3h_ahead(cap);
        d3h_adv = 0;
        d3h_wrap0 = 0;
    }
    d3hb_wr(8, v3t_epoch);
    return 1;
}

// State 4 to 1: the tables answer (S reached the adoption's epoch).
fn d3h_bheld() -> u64 {
    d3h_st = 1;
    d3h_ev = 0;
    d3h_sv = 0;
    d3h_exp = d3h_p0;
    d3rs_held();
    d3h_log(0);
    return 0;
}

// A lap or a walk that would not end at the pointer (d3h_bpub1, state 1):
// the tables held, rebuilt here over the finalized store as without the
// builder (d3h_after_evict), the requests so far dropped (the build read
// them) and the gap from the store's pointer published as the next one.
fn d3h_brebuild(cap: u64, p1: u64) -> u64 {
    let a = v3t_afind(bufaddr(d3h_naddr));
    if d3h_adv < D3H_CAP && d3h_p0 < cap && d3h_ahead(cap) != p1 {
        d3h_ndrift = wadd(d3h_ndrift, 1);
    }
    d3h_dr[0] = 0;
    if a != 0 {
        d3h_dr[0] = v3t_anslots(a);
    }
    d3h_dr[1] = d3h_adv;
    d3h_dr[2] = d3h_p0;
    d3h_dr[3] = cap;
    d3h_dr[4] = d3h_ahead(cap);
    d3h_dr[5] = p1;
    d3h_dr[6] = 1;
    if d3hb_acq() == 0 {
        return d3h_off(14);
    }
    d3h_st = 0;
    d3rs_unheld();
    d3h_kpop();
    let p = d3h_ptr_store();
    if p >= D3H_CAP {
        return d3h_off(1);
    }
    d3h_p0 = p;
    d3h_track0();
    d3h_zero();
    d3rs_repub();
    let tb = r3s_now();
    d3h_build();
    d3h_rb_line(wsub(r3s_now(), tb));
    d3h_log(0);
    if d3h_st == 1 {
        d3hb_wr(136, 0);
        d3hb_wr(128, d3hb_head);
        d3hb_ck = d3hb_head;
        let c2 = D3H_CAP;
        if d3h_wrap0 == 1 {
            c2 = d3h_cap0;
        }
        d3hb_push(c2);
        d3hb_rel();
    }
    d3h_drop_line();
    return 0;
}

// Before an eviction (d3h_sync0), in the owner: the limit at S + 1 (state 1
// and 4), the eviction inside the readers' odd window (state 1), and the
// owner's own walk first when the builder lags past TL_D3H_LAG.
fn d3h_bsync0() -> u64 {
    if d3h_mem == 0 || d3hb_mem == 0 || d3h_pid != d3_getpid() {
        return 0;
    }
    if d3h_st == 3 {
        // as without the builder's sync, the first eviction waits for the
        // build: while it builds, its reader slot pins the layers of the
        // view it took, and a node that runs on fills the delta ring
        // (store/v2_wal.tl v2l_append, V2_HALT + 21)
        let tw = r3s_now();
        d3h_poll(1);
        d3h_wait_line(wsub(r3s_now(), tw));
    }
    let a = v3t_afind(bufaddr(d3h_naddr));
    if d3h_st != 1 && d3h_st != 4 {
        v3t_evict_olim(v3t_own(D3Site.Evict), 0, 0);
        return 0;
    }
    if a != 0 && v3t_anslots(a) > d3hb_pks {
        d3hb_pks = v3t_anslots(a);
    }
    if d3h_st == 1 {
        // the readers' generation odd from here until after the eviction
        // (d3h_after_evict; node/state_disk3_rds.tl)
        d3rs_lock();
        d3h_ev = 0;
        d3h_sv = 0;
        let s = d3hb_rd(144);
        if v3t_epoch > s && wsub(v3t_epoch, s) > d3hb_lag {
            if d3h_bfall() == 0 {
                return 0;
            }
        }
        // check mode: what the builder says it synced, checked
        if d3h_bchk() == 0 {
            return 0;
        }
        d3h_syncs = wadd(d3h_syncs, 1);
    }
    v3t_evict_olim(v3t_own(D3Site.Evict), a, wadd(d3hb_rd(144), 1));
    if d3h_st == 1 && d3_mib < 64 {
        // tests' tiny budgets: a line at every sync
        d3h_log(0);
    }
    return 0;
}

// The lag past TL_D3H_LAG: the owner holds the tables and walks the oldest
// requests (d3h_sync_one, the record table's committed values) until it is
// not. 1, or 0 when the tables went off.
var d3hb_m_fb: [u8; 48] = "state_disk3: nonce sync fallback: lag ";
var d3hb_m_fb1: [u8; 32] = " blocks, walking ";
var d3hb_m_fb2: [u8; 16] = " indices on L";
fn d3h_bfall() -> u64 {
    if d3hb_acq() == 0 {
        return d3h_off(14);
    }
    d3h_prof_read();
    let tail = d3hb_rd(128);
    let dn = d3hb_rd(136);
    let s = d3hb_rd(144);
    let pp = d3hb_rd(152);
    let lag0 = wsub(v3t_epoch, s);
    let k = 0;
    let it = 0;
    while tail != d3hb_head && v3t_epoch > s && wsub(v3t_epoch, s) > d3hb_lag && it < D3HB_RN fuel D3HB_RN {
        let q = d3hb_req(tail);
        let a = pf_r64(q, D3HB_RE, 0);
        let n = pf_r64(q, D3HB_RE, 8);
        let cap = pf_r64(q, D3HB_RE, 16);
        let e = pf_r64(q, D3HB_RE, 24);
        if cap == 0 || cap > D3H_CAP || a >= cap {
            return d3h_off(15);
        }
        let m = n;
        let all = 0;
        if m >= cap {
            m = cap;
            all = 1;
        }
        let j = dn;
        while j < m fuel D3H_CAP {
            let i = j;
            if all == 0 {
                i = wadd(a, j) % cap;
            }
            if d3h_sync_one(i) == 0 {
                return d3h_off(7);
            }
            j = j + 1;
            k = wadd(k, 1);
        }
        pp = wadd(a, n) % cap;
        tail = wadd(tail, 1);
        dn = 0;
        s = e;
        it = it + 1;
    }
    if tail == d3hb_head && d3h_adv == 0 && d3hb_rd(8) > s {
        s = d3hb_rd(8);
    }
    d3hb_wr(152, pp);
    d3hb_wr(136, dn);
    d3hb_wr(128, tail);
    d3hb_wr(144, s);
    d3h_prof_line();
    d3hb_nfw = wadd(d3hb_nfw, k);
    if d3hb_nfb == 0 || wadd(d3hb_fbl, 1) != d3h_syncs {
        // a new episode (the last sync walked nothing): one line
        d3hb_nfb = wadd(d3hb_nfb, 1);
        d3h_puts(bufaddr(d3hb_m_fb), 48);
        put_num(lag0);
        d3h_puts(bufaddr(d3hb_m_fb1), 32);
        put_num(k);
        d3h_puts(bufaddr(d3hb_m_fb2), 16);
        put(10);
        flush();
    }
    d3hb_fbl = d3h_syncs;
    d3hb_rel();
    return 1;
}

// Check mode (TL_D3H_CHECK=1) with the builder's sync, before an eviction
// (d3h_bsync0, the owner holding the tables): every request published
// whose epoch is at most S, once, each index's ring value as the tables
// hold it against the committed one (the record table's entry, else the
// store's), and the seen value of the hash it holds likewise, unless that
// key changed after S (its entry's stamp above S: the limit holds it and a
// later request has it). The limit lets go of exactly those claims, so a
// builder that skipped an index or published S ahead of what it synced is
// caught here, not only when an evicted key's miss comes back (exit 75,
// "state_disk3: nonce bsync differs at ring I", or "at seen of I"). 1, or
// 0 when the tables went off.
var d3hb_ck: u64;                   // the owner: requests checked

var d3hb_nck: u64;                  // and indices
var d3hb_m_ck: [u8; 48] = "state_disk3: nonce bsync differs at ring ";
var d3hb_m_ck1: [u8; 48] = "state_disk3: nonce bsync differs at seen of ";
fn d3h_bchk() -> u64 {
    if d3h_check == 0 {
        return 1;
    }
    let s = d3hb_rd(144);
    if d3hb_ck == d3hb_head || pf_r64(d3hb_req(d3hb_ck), D3HB_RE, 24) > s {
        return 1;
    }
    if d3hb_acq() == 0 {
        return d3h_off(14);
    }
    s = d3hb_rd(144);
    let it = 0;
    while d3hb_ck != d3hb_head && it < D3HB_RN fuel D3HB_RN {
        let q = d3hb_req(d3hb_ck);
        let a = pf_r64(q, D3HB_RE, 0);
        let n = pf_r64(q, D3HB_RE, 8);
        let cap = pf_r64(q, D3HB_RE, 16);
        if pf_r64(q, D3HB_RE, 24) > s {
            break;
        }
        if cap == 0 || cap > D3H_CAP || a >= cap {
            return d3h_off(15);
        }
        let m = n;
        let all = 0;
        if m >= cap {
            m = cap;
            all = 1;
        }
        let j = 0;
        while j < m fuel D3H_CAP {
            let i = j;
            if all == 0 {
                i = wadd(a, j) % cap;
            }
            d3h_bchk1(i, s);
            j = j + 1;
        }
        d3hb_nck = wadd(d3hb_nck, m);
        d3hb_ck = wadd(d3hb_ck, 1);
        it = it + 1;
    }
    d3hb_rel();
    return 1;
}

// Ring index i (and the seen slot of the hash the tables hold there) as the
// tables hold it, against the committed value at S's view.
fn d3h_bchk1(i: u64, s: u64) -> u64 {
    let raw = bufaddr(d3hb_t1);
    d3h_rslot(i, raw);
    let v = bufaddr(d3hb_t2);
    if d3h_bchkv(raw, v, s) == 1 {
        d3h_bchk_eq(v, d3h_rv(i), i, 1);
    }
    let h = d3h_rv(i);
    if v3t_zero(h) == 1 {
        return 0;
    }
    d3h_sslot(h, raw);
    if d3h_bchkv(raw, v, s) == 0 {
        return 0;
    }
    let hk = bufaddr(d3hb_hs);
    st_keccak256(raw, 32, hk);
    let w = bufaddr(d3hb_nv);
    v3t_z32(w, 32, 0);
    let j = v2q_get(d3h_q(), D3H_QB, hk);
    if j != V2_NONE && j < D3H_CAP {
        v3t_cp32(w, 32, 0, d3h_svv(j), 32, 0);
    }
    return d3h_bchk_eq(v, w, i, 2);
}

// The committed value of the precompile's raw slot raw into v: 1, or 0 when
// it changed after s (not to compare).
@span(raw, 32, v, 32) fn d3h_bchkv(raw: u64, v: u64, s: u64) -> u64 {
    v3t_z32(v, 32, 0);
    let e = v3t_sfind(bufaddr(d3h_naddr), raw);
    if e != 0 {
        if v3t_sstamp(e) > s {
            return 0;
        }
        v3t_scommitted(e, v);
        return 1;
    }
    v2_slot(bufaddr(d3h_naddr), raw, v);
    return 1;
}

// x and y the same 32 bytes, else the message for index i's path (1 its
// ring value, 2 its hash's seen value) and a halt (75, d3h_same).
@span(x, 32, y, 32) fn d3h_bchk_eq(x: u64, y: u64, i: u64, path: u64) -> u64 {
    if path == 1 {
        return d3h_same(x, y, bufaddr(d3hb_m_ck), wadd(i, 1));
    }
    return d3h_same(x, y, bufaddr(d3hb_m_ck1), wadd(i, 1));
}

// After an eviction: the most slot entries one pass kept for the limit.
fn d3h_bpeak() -> u64 {
    if v3t_stat(21) > d3hb_pko {
        d3hb_pko = v3t_stat(21);
    }
    return 0;
}

// In the builder (its loop, d3hf_feed): one chunk of the sync while the
// owner does not hold the tables. 1 when it synced or moved S, else 0.
fn d3hb_serve() -> u64 {
    if d3hb_on != 1 || d3hb_mem == 0 || d3h_inbld != D3hRole.Builder {
        return 0;
    }
    if d3hb_rd(80) != 0 {
        return 0;
    }
    d3hb_bb = wadd(d3hb_bb, 1);
    d3hb_wr(64, d3hb_bb);
    fence_sl();
    let r = 0;
    if (d3hb_rd(24) & 1) == 0 {
        r = d3hb_chunk();
    }
    d3hb_bb = wadd(d3hb_bb, 1);
    d3hb_wr(64, d3hb_bb);
    return r;
}

// The chunk: up to D3HB_C indices of the oldest request, once F reached its
// epoch (the view moved on after reading F); a request done moves the
// tail, P and S (last); none left: S := Q (read before the head).
fn d3hb_chunk() -> u64 {
    let q0 = d3hb_rd(8);
    let hd = d3hb_rd(0);
    let tail = d3hb_rd(128);
    let s = d3hb_rd(144);
    if tail == hd {
        let qs = wadd(q0, d3t_hb_ahead());
        if qs > s {
            d3hb_wr(144, qs);
            return 1;
        }
        return 0;
    }
    if wsub(hd, tail) > D3HB_RN {
        d3hb_wr(80, 2);
        return 0;
    }
    let q = d3hb_req(tail);
    let a = pf_r64(q, D3HB_RE, 0);
    let n = pf_r64(q, D3HB_RE, 8);
    let cap = pf_r64(q, D3HB_RE, 16);
    let e = pf_r64(q, D3HB_RE, 24);
    if cap == 0 || cap > D3H_CAP || a >= cap {
        d3hb_wr(80, 2);
        return 0;
    }
    if e > d3hb_vf {
        let f = d3hb_rd(16);
        if f < e {
            return 0;
        }
        sd2r_advance();
        d3hb_vf = f;
        d3hb_wr(112, wadd(d3hb_rd(112), 1));
    }
    let m = n;
    let all = 0;
    if m >= cap {
        m = cap;
        all = 1;
    }
    let j = d3hb_rd(136);
    d3h_nq = d3hb_rd(160);
    d3h_nj = d3hb_rd(168);
    d3h_nf = d3hb_rd(176);
    let c = 0;
    let ok = 1;
    while j < m && c < D3HB_C fuel D3HB_C {
        let i = j;
        if all == 0 {
            i = wadd(a, j) % cap;
        }
        d3hb_ni = wadd(d3hb_ni, 1);
        if d3t_hb_skip(i) == 0 {
            if d3hb_one(i) == 0 {
                ok = 0;
                break;
            }
        }
        j = j + 1;
        c = c + 1;
    }
    d3hb_wr(160, d3h_nq);
    d3hb_wr(168, d3h_nj);
    d3hb_wr(176, d3h_nf);
    if ok == 0 {
        d3hb_wr(80, 1);
        return 0;
    }
    d3hb_wr(88, wadd(d3hb_rd(88), 1));
    d3hb_wr(96, wadd(d3hb_rd(96), c));
    if j >= m {
        d3hb_wr(152, wadd(a, n) % cap);
        d3hb_wr(136, 0);
        d3hb_wr(128, wadd(tail, 1));
        d3hb_wr(144, wadd(e, d3t_hb_ahead()));
    } else {
        d3hb_wr(136, j);
    }
    // TL_D3H_PROF=1: this process's clock reads, not the owner's (the
    // line's rf and sf are its store reads)
    d3h_prof_line();
    return 1;
}

// TL_D3H_PROF=1's clock in the builder (0 without it: no syscall).
fn d3hb_clk() -> u64 {
    if d3h_prof != 2 {
        return 0;
    }
    return r3s_now();
}

// In the builder: ring[i] from the store into the ring table, and the seen
// slots of the hash the table held and the one it holds. Every store read
// first, then the writes inside one odd GB (the owner's and the readers'
// reads of the tables meet a write only in those few stores). 1, or 0 when
// the set no longer fits.
fn d3hb_one(i: u64) -> u64 {
    let raw = bufaddr(d3h_raw);
    let t0 = d3hb_clk();
    d3h_rslot(i, raw);
    let t1 = d3hb_clk();
    let nv = bufaddr(d3hb_nv);
    v3t_z32(nv, 32, 0);
    sd2r_slot(bufaddr(d3h_naddr), raw, nv);
    let t2 = d3hb_clk();
    d3h_pn[0] = wadd(d3h_pn[0], 1);
    d3h_pt[0] = wadd(d3h_pt[0], wsub(t1, t0));
    d3h_pt[1] = wadd(d3h_pt[1], wsub(t2, t1));
    // this process is the tables' one writer: the hash they hold is still
    let old = bufaddr(d3h_old);
    v3t_cp32(old, 32, 0, d3h_rv(i), 32, 0);
    let so = d3hb_seen_rd(old, bufaddr(d3hb_hs), bufaddr(d3hb_vo));
    let sn = 0;
    if v3t_eq32(old, 32, 0, nv, 32, 0) == 0 {
        sn = d3hb_seen_rd(nv, bufaddr(d3hb_hs2), bufaddr(d3hb_vn));
    }
    let t3 = d3hb_clk();
    d3hb_gbc = wadd(d3hb_gbc, 1);
    d3hb_wr(72, d3hb_gbc);
    v3t_cp32(d3h_rv(i), 32, 0, nv, 32, 0);
    let ok = 1;
    if so == 1 && d3h_seen_set1(bufaddr(d3hb_hs), bufaddr(d3hb_vo)) == 0 {
        ok = 0;
    }
    if ok == 1 && sn == 1 && d3h_seen_set1(bufaddr(d3hb_hs2), bufaddr(d3hb_vn)) == 0 {
        ok = 0;
    }
    d3hb_gbc = wadd(d3hb_gbc, 1);
    d3hb_wr(72, d3hb_gbc);
    d3h_pt[6] = wadd(d3h_pt[6], wsub(d3hb_clk(), t3));
    return ok;
}

// seen[h]'s hashed slot into hs and its value from the store into v: 1, or
// 0 when h is zero (no seen slot).
@span(h, 32, hs, 32, v, 32) fn d3hb_seen_rd(h: u64, hs: u64, v: u64) -> u64 {
    if v3t_zero(h) == 1 {
        return 0;
    }
    d3h_pn[2] = wadd(d3h_pn[2], 1);
    let raw = bufaddr(d3h_raw);
    let t0 = d3hb_clk();
    d3h_sslot(h, raw);
    st_keccak256(raw, 32, hs);
    let t1 = d3hb_clk();
    v3t_z32(v, 32, 0);
    sd2r_slot(bufaddr(d3h_naddr), raw, v);
    let t2 = d3hb_clk();
    d3h_pt[3] = wadd(d3h_pt[3], wsub(t1, t0));
    d3h_pt[4] = wadd(d3h_pt[4], wsub(t2, t1));
    return 1;
}

// With d3h_log, TL_D3H_BSYNC=1's headroom line: "state_disk3: nonce bsync
// synced <S> lag <blocks> reqs <published> <taken> fallbacks <episodes>
// walked <indices> refused <reads> held peak <one pass's kept for the
// limit> slots peak <Nonce slot entries at a sync> table slots <n>/<budget>
// accounts <n>/<budget> mib <MiB>/<MiB> builder <indices> <chunks> <view
// moves>"
var d3hb_m0: [u8; 48] = "state_disk3: nonce bsync synced ";
var d3hb_m1: [u8; 8] = " lag ";
var d3hb_m2: [u8; 8] = " reqs ";
var d3hb_m3: [u8; 16] = " fallbacks ";
var d3hb_m4: [u8; 16] = " walked ";
var d3hb_m5: [u8; 16] = " refused ";
var d3hb_m6: [u8; 16] = " held peak ";
var d3hb_m7: [u8; 16] = " slots peak ";
var d3hb_m8: [u8; 16] = " table slots ";
var d3hb_m9: [u8; 16] = " accounts ";
var d3hb_m10: [u8; 8] = " mib ";
var d3hb_m11: [u8; 16] = " builder ";
fn d3h_blog() -> u64 {
    if d3hb_on != 1 || d3hb_mem == 0 || d3h_me() == 0 {
        return 0;
    }
    let s = d3hb_rd(144);
    d3h_puts(bufaddr(d3hb_m0), 48);
    put_num(s);
    d3h_puts(bufaddr(d3hb_m1), 8);
    if v3t_epoch > s {
        put_num(wsub(v3t_epoch, s));
    } else {
        put_num(0);
    }
    d3h_puts(bufaddr(d3hb_m2), 8);
    put_num(d3hb_head);
    put(32);
    put_num(d3hb_rd(128));
    d3h_puts(bufaddr(d3hb_m3), 16);
    put_num(d3hb_nfb);
    d3h_puts(bufaddr(d3hb_m4), 16);
    put_num(d3hb_nfw);
    d3h_puts(bufaddr(d3hb_m5), 16);
    put_num(d3hb_nbr);
    d3h_puts(bufaddr(d3hb_m6), 16);
    put_num(d3hb_pko);
    d3h_puts(bufaddr(d3hb_m7), 16);
    put_num(d3hb_pks);
    d3h_puts(bufaddr(d3hb_m8), 16);
    put_num(v3t_stat(1));
    put(47);
    put_num(v3t_budget(2));
    d3h_puts(bufaddr(d3hb_m9), 16);
    put_num(v3t_stat(0));
    put(47);
    put_num(v3t_budget(1));
    d3h_puts(bufaddr(d3hb_m10), 8);
    put_num(wadd(wmul(v3t_stat(1), V3T_SE), wmul(v3t_stat(0), V3T_AE)) >> 20);
    put(47);
    put_num(wadd(wmul(v3t_budget(2), V3T_SE), wmul(v3t_budget(1), V3T_AE)) >> 20);
    d3h_puts(bufaddr(d3hb_m11), 16);
    put_num(d3hb_rd(96));
    put(32);
    put_num(d3hb_rd(88));
    put(32);
    put_num(d3hb_rd(112));
    put(10);
    flush();
    return 0;
}

// Counters: 0 the state (0 not built, 1 held, 2 not held, 3 building),
// 1 ring answers, 2 seen answers, 3 absent-seen answers, 4 misses sent to
// the store, 5 syncs, 6 and 7 ring and seen entries the feeder's windows
// made resident, 8 absent-seen answers of noted new hashes.
@total fn d3h_stat(i: u64) -> u64 {
    if i == 0 {
        return d3h_st;
    }
    if i == 1 {
        return d3h_hr;
    }
    if i == 2 {
        return d3h_hs;
    }
    if i == 3 {
        return d3h_ha;
    }
    if i == 4 {
        return d3h_fall;
    }
    if i == 6 {
        return d3hf_nr;
    }
    if i == 7 {
        return d3hf_ns;
    }
    if i == 8 {
        return d3h_hn;
    }
    return d3h_syncs;
}

var d3h_m0: [u8; 48] = "state_disk3: nonce ring ";
var d3h_m1: [u8; 16] = " seen ";
var d3h_m2: [u8; 16] = " ms ";
var d3h_m3: [u8; 16] = " syncs ";
var d3h_m4: [u8; 32] = " answers ring/seen/absent ";
var d3h_m5: [u8; 16] = " to store ";
var d3h_m6: [u8; 16] = " off ";
var d3h_m8: [u8; 32] = " fed ring/seen/refused/bufs ";
var d3h_m9: [u8; 16] = " new ";
var d3h_m10: [u8; 16] = " kept ";
var d3h_m11: [u8; 16] = " laps ";
var d3h_m12: [u8; 16] = " drift ";
var d3h_m13: [u8; 16] = " hinted ";
var d3h_m14: [u8; 16] = " token ";

@total @span(p, n) fn d3h_puts(p: u64, n: u64) -> u64 {
    let i = 0;
    while i < n && i < 64 fuel 64 {
        let c = load8(p + i);
        if c == 0 {
            return 0;
        }
        put(c);
        i = i + 1;
    }
    return 0;
}

// "state_disk3: nonce ring <n> seen <s> ms <ms> syncs <k> answers
// ring/seen/absent <r> <s> <a> to store <f> fed ring/seen/refused/bufs
// <r> <s> <x> <b> new <a of them noted> kept <indices adoptions
// skipped> laps <pre-T11 laps synced whole> drift <rebuilds for a walk
// that would not end at the pointer> hinted <ring misses found at an
// offered index>[ off <why>]"
fn d3h_log(n: u64) -> u64 {
    d3h_puts(bufaddr(d3h_m0), 48);
    put_num(n);
    d3h_puts(bufaddr(d3h_m1), 16);
    put_num(d3h_nq);
    d3h_puts(bufaddr(d3h_m2), 16);
    put_num(d3h_ms);
    d3h_puts(bufaddr(d3h_m3), 16);
    put_num(d3h_syncs);
    d3h_puts(bufaddr(d3h_m4), 32);
    put_num(d3h_hr);
    put(32);
    put_num(d3h_hs);
    put(32);
    put_num(d3h_ha);
    d3h_puts(bufaddr(d3h_m5), 16);
    put_num(d3h_fall);
    d3h_puts(bufaddr(d3h_m8), 32);
    put_num(d3hf_nr);
    put(32);
    put_num(d3hf_ns);
    put(32);
    put_num(d3hf_nx);
    put(32);
    put_num(d3hf_nb);
    d3h_puts(bufaddr(d3h_m9), 16);
    put_num(d3h_hn);
    d3h_puts(bufaddr(d3h_m10), 16);
    put_num(d3hf_nk);
    d3h_puts(bufaddr(d3h_m11), 16);
    put_num(d3h_nlap);
    d3h_puts(bufaddr(d3h_m12), 16);
    put_num(d3h_ndrift);
    d3h_puts(bufaddr(d3h_m13), 16);
    put_num(d3h_n_rhint);
    d3h_puts(bufaddr(d3h_m14), 16);
    put_num(d3h_tokh());
    put(32);
    put_num(d3h_tokun);
    put(32);
    if d3h_gtok == D3hTok.Held {
        put_num(1);
    } else {
        put_num(0);
    }
    if d3h_st == 2 {
        d3h_puts(bufaddr(d3h_m6), 16);
        put_num(d3h_why);
    }
    put(10);
    flush();
    return d3h_blog();
}

unitless d3hf_check.off "a byte offset in a tuple, kept u64: callers pass 32 and 128 and the inliner binds a constant argument only to a parameter spelled u64, so a unit here changes the code";
