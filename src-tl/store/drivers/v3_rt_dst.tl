// v3_rt_dst.tl: the resident record table (store/v3_rt.tl, v3t_) against a
// reference model.
//
//   v3_rt_dst SEED STEPS [CANARY]
//
// Keys: 12 addresses x 24 slots (half small slot numbers, half random
// words), values small random words (often zero, often repeated), so
// destroys, rewrites, forks, reverts, commits and evictions keep meeting
// on the same records. The model is a full copy of the state per pending
// block (v3t_'s overlay slot x is model state x + 1, the committed state
// is state 0, open-block checkpoints are states 41..48): a block starts
// as a copy of its parent's state, a write changes it, a destroy clears
// the account and every slot of it, a commit makes it the committed
// state. That is the visible state by construction, with none of
// v3_rt.tl's versions, wipe marks or write positions.
//
// The committed state plays the store: whenever v3t_afind / v3t_sfind
// miss, the record is filled from it (v3t_afill, v3t_sfill) as the
// backend does, so evicted records come back from it. An sstore on an
// account the open block sees absent is preceded by the backend's touch
// (v3t_aput exists 1, nonce 0, balance 0, empty code hash, cc 0).
//
// Operations, with a block open: aput (fresh account, nonce bump, balance
// or cc change), akill, sput, reads, checkpoint, revert to a random
// checkpoint of the stack, seal, abort. Between blocks: begin on the
// current position (its slot must be the lowest free one), position at a
// random sealed slot or the head, commit1 of the head's child on the path
// (and probes: commit1 of any other slot must return 1 and change
// nothing), drop of a random sealed slot (and its descendants), evict
// with tiny budgets, reads. Every read (v3t_aget, v3t_aexists, v3t_sget)
// is compared with the model at the current position; the code hash only
// when the account exists (the backend substitutes keccak("") for an
// absent one). Every 400 steps every key is compared; at the end every
// key at the head and at 5 random positions, then every pending block is
// dropped (no version or wipe may stay live), everything is evicted and
// every key compared once more after the refill. The overlay lists
// (v3t_ov_alist / v3t_ov_slist and their walks, v3t_ov_count,
// v3t_ov_wipes) of the open block and every sealed one must name exactly
// the accounts and slots the model says that block wrote (after its
// reverts), once each, and its destroyed accounts; every account entry's
// storage mark (v3t_asrne) 1 only when the committed storage is empty;
// v3t_ahk / v3t_shs keccak of the raw keys (entries are reused after
// evictions). Even seeds shrink the
// indexes after v3t_init (16 account cells, 512 slot cells for the 12
// and 288 keys), so probe runs are long and eviction's backward-shift
// deletion moves cells; odd seeds keep v3t_init's sizes.
//
// CANARY sets v3t_canary (1: a slot read ignores the wipe, 2: a revert
// keeps the versions it made, 3: eviction drops entries with versions,
// 4: a forked reader ignores the seqlock, 5: a forked reader trusts every
// miss, 6: a batched probe loses its group's first key; with READER 2: 7 a
// lagging reader ignores eviction's limit, 8 eviction's sequence, 9 the last
// committed wipe), which must make it fail at some seed. Every full check also compares the batched probes
// (v3t_afind_many, v3t_sfind_many) of every key and a few absent ones with
// the single probes (kinds 23, 24).
//
// READER (a 4th argument of 1): a reader process forked after the start
// state (store/v3_rt.tl's forked-reader protocol) hammers v3t_rd_a /
// v3t_rd_s on random keys while the run goes on, keeping each pinned view
// for up to 64 reads. Every commit first writes the committed state it
// makes into a shared ring of epochs (the store: a miss reads the newest
// one, which runs ahead of the table's published epoch as v2_finalize
// does), so every value the reader takes, resident or from the store,
// must be the ring's state at the epoch it pinned. The owner spins inside
// each change (v3t_slow) so the reader meets them. The reader's counts
// print as "rd reads= hits= misses= repins= torn= skipped= fails=" before
// the last line; its fails count in fail=. READER 2: the same reader with a
// store view that lags the table (see "READER 2" below).
//
// The last line: "v3_rt_dst seed= steps= blocks= commits= drops= aborts=
// reverts= evicted= wscans= reads= fail=N"; the first 8 mismatches before it with
// their step and kind (1-6 account fields and aexists, 7 a slot, 11-12
// the position, 13-20 an operation's result, 21 live versions or wipes
// left after every block was dropped, 22 entries left after evicting
// everything). Exit status 1 when N > 0.

const RD_NA = 12;
const RD_NS = 24;
const RD_AWD = 14;              // account words: exists, nonce, bal 4, ch 4, cc 4
const RD_SW0 = 168;             // slot words start (RD_NA * RD_AWD)
const RD_FL = 1320;             // flag words start: 12 accounts, then 288 slots
const RD_W = 1620;              // words per state (168 + 12 * 24 * 4 + 300 flags)
const RD_MB = 40;               // overlay slots the model follows
const RD_CPS = 41;              // first checkpoint state
const RD_LIVE = 24;             // pending blocks at most
const RD_NONE = 18446744073709551615;

var rd_m: [u64; 79380];         // 49 states of RD_W words
var rd_tst: [u64; 40];          // 0 free, 1 open, 2 sealed
var rd_tpar: [u64; 40];
var rd_mk: [u64; 40];
var rd_tip: u64;
var rd_open: u64;
var rd_cpn: u64;
var rd_cpv: [u64; 8];
var rd_rng: u64;
var rd_step: u64;
var rd_fail: u64;
var rd_blocks: u64;
var rd_commits: u64;
var rd_drops: u64;
var rd_aborts: u64;
var rd_reverts: u64;
var rd_evicted: u64;
var rd_reads: u64;
var rd_addr: [u8; 384];         // 12 addresses, 32 apart
var rd_slot: [u8; 768];         // 24 slot keys
var rd_bb: [u8; 128];           // bal @0, ch @32, cc @64, slot value @96
var rd_out: [u8; 112];
var rd_o32: [u8; 32];
var rd_che: [u8; 32];           // keccak of nothing
var rd_zero: [u8; 32];
var rd_hka: [u8; 384];          // keccak of each address
var rd_hks: [u8; 768];          // keccak of each slot key
var rd_seen: [u64; 288];
var rd_arg: [u8; 64];
var rd_text: [u8; 256] = "v3_rt_dst seed=| steps=| blocks=| commits=| drops=| aborts=| reverts=| evicted=| reads=| fail=|mismatch step=| kind=| acct=| slot=| got=| want=| tip=| open=| wscans=|";

fn rd_say(id: u64) -> u64 {
    let seg = 0;
    let i = 0;
    while i < 256 fuel 256 {
        let c = rd_text[i];
        if c == 0 {
            break;
        }
        if c == '|' {
            seg = seg + 1;
            if seg > id {
                break;
            }
        } else if seg == id {
            put(c);
        }
        i = i + 1;
    }
    return 0;
}

fn rd_saynum(id: u64, v: u64) -> u64 {
    rd_say(id);
    return put_num(v);
}

fn rd_argn(i: u64, d: u64) -> u64 {
    if argc() <= i {
        return d;
    }
    let n = argv(i, rd_arg, 0, 32);
    let v = 0;
    let j = 0;
    while j < n fuel 64 {
        let c = rd_arg[j];
        if c >= '0' && c <= '9' {
            v = v * 10 + c - '0';
        }
        j = j + 1;
    }
    return v;
}

fn rd_rand() -> u64 {
    rd_rng = wadd(rd_rng, 0x9E3779B97F4A7C15);
    let z = rd_rng;
    z = wmul(z ^ (z >> 30), 0xBF58476D1CE4E5B9);
    z = wmul(z ^ (z >> 27), 0x94D049BB133111EB);
    return z ^ (z >> 31);
}

fn rd_below(n: u64) -> u64 {
    if n == 0 {
        return 0;
    }
    return rd_rand() % n;
}

// --- the model ----------------------------------------------------------------------

fn rd_aw(s: u64, i: u64) -> u64 {
    return s * RD_W + i * RD_AWD;
}

fn rd_sw(s: u64, i: u64, j: u64) -> u64 {
    return s * RD_W + RD_SW0 + (i * RD_NS + j) * 4;
}

// The model state the current position sees.
fn rd_cur() -> u64 {
    if rd_open != RD_NONE {
        return rd_open + 1;
    }
    if rd_tip != RD_NONE {
        return rd_tip + 1;
    }
    return 0;
}

fn rd_copy(d: u64, s: u64) -> u64 {
    let k = 0;
    while k < RD_W fuel 1620 {
        rd_m[d * RD_W + k] = rd_m[s * RD_W + k];
        k = k + 1;
    }
    return 0;
}

// The flag words of state s: account i (1 written in this block, 2
// destroyed in it), slot (i, j) (1 written).
fn rd_fa(s: u64, i: u64) -> u64 {
    return s * RD_W + RD_FL + i;
}

fn rd_fs(s: u64, i: u64, j: u64) -> u64 {
    return s * RD_W + RD_FL + RD_NA + i * RD_NS + j;
}

fn rd_clrfl(s: u64) -> u64 {
    let k = RD_FL;
    while k < RD_W fuel 300 {
        rd_m[s * RD_W + k] = 0;
        k = k + 1;
    }
    return 0;
}

// A random value word at model words m..m+3: zero (3/8), a small one
// (3/8, few distinct), or random.
fn rd_rword(m: u64) -> u64 {
    let r = rd_below(8);
    rd_m[m] = 0;
    rd_m[m + 1] = 0;
    rd_m[m + 2] = 0;
    rd_m[m + 3] = 0;
    if r >= 3 && r < 6 {
        rd_m[m + 3] = 1 + rd_below(5);
    }
    if r >= 6 {
        rd_m[m] = rd_rand();
        rd_m[m + 1] = rd_rand();
        rd_m[m + 2] = rd_rand();
        rd_m[m + 3] = rd_rand();
    }
    return 0;
}

fn rd_setw(m: u64, p: u64) -> u64 {
    rd_m[m] = load64(p);
    rd_m[m + 1] = load64(p + 8);
    rd_m[m + 2] = load64(p + 16);
    rd_m[m + 3] = load64(p + 24);
    return 0;
}

fn rd_zw(m: u64) -> u64 {
    rd_m[m] = 0;
    rd_m[m + 1] = 0;
    rd_m[m + 2] = 0;
    rd_m[m + 3] = 0;
    return 0;
}

// rd_bb + off := model words m..m+3
fn rd_tobb(off: u64, m: u64) -> u64 {
    let p = bufaddr(rd_bb) + off;
    store64(p, rd_m[m]);
    store64(p + 8, rd_m[m + 1]);
    store64(p + 16, rd_m[m + 2]);
    store64(p + 24, rd_m[m + 3]);
    return 0;
}

fn rd_eqw(p: u64, m: u64) -> u64 {
    if load64(p) != rd_m[m] || load64(p + 8) != rd_m[m + 1] {
        return 0;
    }
    if load64(p + 16) != rd_m[m + 2] || load64(p + 24) != rd_m[m + 3] {
        return 0;
    }
    return 1;
}

fn rd_under(i: u64, x: u64) -> u64 {
    let c = i;
    let n = 0;
    while c < RD_MB && n < 64 fuel 64 {
        if c == x {
            return 1;
        }
        c = rd_tpar[c];
        n = n + 1;
    }
    return 0;
}

fn rd_nsealed() -> u64 {
    let n = 0;
    let i = 0;
    while i < RD_MB fuel 40 {
        if rd_tst[i] == 2 {
            n = n + 1;
        }
        i = i + 1;
    }
    return n;
}

// A random sealed slot, or RD_NONE.
fn rd_pick() -> u64 {
    let n = rd_nsealed();
    if n == 0 {
        return RD_NONE;
    }
    let k = rd_below(n);
    let i = 0;
    while i < RD_MB fuel 40 {
        if rd_tst[i] == 2 {
            if k == 0 {
                return i;
            }
            k = k - 1;
        }
        i = i + 1;
    }
    return RD_NONE;
}

// --- mismatches ---------------------------------------------------------------------

fn rd_bad(kind: u64, a: u64, s: u64, got: u64, want: u64) -> u64 {
    rd_fail = rd_fail + 1;
    if rd_fail <= 8 {
        rd_saynum(10, rd_step);
        rd_saynum(11, kind);
        rd_saynum(12, a);
        rd_saynum(13, s);
        rd_saynum(14, got);
        rd_saynum(15, want);
        rd_saynum(16, rd_tip);
        rd_saynum(17, rd_open);
        put(10);
        flush();
    }
    return 0;
}

// --- the table, filled from the committed state (the store) --------------------------

fn rd_ap(i: u64) -> u64 {
    return bufaddr(rd_addr) + 32 * i;
}

fn rd_sp(j: u64) -> u64 {
    return bufaddr(rd_slot) + 32 * j;
}

fn rd_aentry(i: u64) -> u64 {
    let e = v3t_afind(rd_ap(i));
    if e != 0 {
        return e;
    }
    let b = rd_aw(0, i);
    rd_tobb(0, b + 2);
    rd_tobb(32, b + 6);
    rd_tobb(64, b + 10);
    let srne = 1;
    let j = 0;
    while j < RD_NS fuel 24 {
        let m = rd_sw(0, i, j);
        if (rd_m[m] | rd_m[m + 1] | rd_m[m + 2] | rd_m[m + 3]) != 0 {
            srne = 2;
        }
        j = j + 1;
    }
    let bb = bufaddr(rd_bb);
    return v3t_afill(v3t_own(0), rd_ap(i), rd_m[b], rd_m[b + 1], bb, bb + 32, bb + 64, srne);
}

fn rd_sentry(i: u64, j: u64) -> u64 {
    let a = rd_aentry(i);
    let e = v3t_sfind(rd_ap(i), rd_sp(j));
    if e != 0 {
        return e;
    }
    if rd_rand2() % 4 == 0 {
        // between the miss and its fill another key is probed, so the
        // table's last miss is that key's: the fill must not take its cell
        // (canary 10). Its own generator: the run's draws stay the same.
        let i2 = rd_rand2() % RD_NA;
        let j2 = rd_rand2() % RD_NS;
        v3t_sfind(rd_ap(i2), rd_sp(j2));
    }
    rd_tobb(96, rd_sw(0, i, j));
    return v3t_sfill(v3t_own(0), a, rd_ap(i), rd_sp(j), bufaddr(rd_bb) + 96);
}
var rd_rng2: u64;

fn rd_rand2() -> u64 {
    let x = rd_rng2;
    if x == 0 {
        x = 88172645463325252;
    }
    x = x ^ (x << 13);
    x = x ^ (x >> 7);
    x = x ^ (x << 17);
    rd_rng2 = x;
    return x;
}

// --- reads --------------------------------------------------------------------------

fn rd_chk_acct(i: u64) -> u64 {
    let s = rd_cur();
    let e = rd_aentry(i);
    let o = bufaddr(rd_out);
    v3t_aget(e, o);
    let b = rd_aw(s, i);
    let ex = rd_m[b];
    rd_reads = rd_reads + 1;
    if load64(o) != ex {
        rd_bad(1, i, 0, load64(o), ex);
    }
    if load64(o + 8) != rd_m[b + 1] {
        rd_bad(2, i, 0, load64(o + 8), rd_m[b + 1]);
    }
    if rd_eqw(o + 16, b + 2) == 0 {
        rd_bad(3, i, 0, load64(o + 40), rd_m[b + 5]);
    }
    if ex == 1 && rd_eqw(o + 48, b + 6) == 0 {
        rd_bad(4, i, 0, load64(o + 72), rd_m[b + 9]);
    }
    if rd_eqw(o + 80, b + 10) == 0 {
        rd_bad(5, i, 0, load64(o + 104), rd_m[b + 13]);
    }
    let x = v3t_aexists(e);
    if x != ex {
        rd_bad(6, i, 0, x, ex);
    }
    let sr = v3t_asrne(e);
    if sr == 1 && rd_cempty(i) == 0 {
        rd_bad(8, i, 0, sr, 2);
    }
    if rd_below(6) == 0 && rd_eq32(v3t_ahk(e), bufaddr(rd_hka) + 32 * i) == 0 {
        rd_bad(9, i, 0, 0, 1);
    }
    return 0;
}

// 1 when the committed storage of account i is empty.
fn rd_cempty(i: u64) -> u64 {
    let j = 0;
    while j < RD_NS fuel 24 {
        let m = rd_sw(0, i, j);
        if (rd_m[m] | rd_m[m + 1] | rd_m[m + 2] | rd_m[m + 3]) != 0 {
            return 0;
        }
        j = j + 1;
    }
    return 1;
}

fn rd_eq32(a: u64, b: u64) -> u64 {
    if load64(a) != load64(b) || load64(a + 8) != load64(b + 8) {
        return 0;
    }
    if load64(a + 16) != load64(b + 16) || load64(a + 24) != load64(b + 24) {
        return 0;
    }
    return 1;
}

// The account index of the 20 bytes at p, RD_NA when none.
fn rd_aidx(p: u64) -> u64 {
    let i = 0;
    while i < RD_NA fuel 12 {
        let a = rd_ap(i);
        if load64(p) == load64(a) && load64(p + 8) == load64(a + 8) && (load64(p + 16) & 0xFFFFFFFF) == (load64(a + 16) & 0xFFFFFFFF) {
            return i;
        }
        i = i + 1;
    }
    return RD_NA;
}

fn rd_sidx(p: u64) -> u64 {
    let j = 0;
    while j < RD_NS fuel 24 {
        if rd_eq32(p, rd_sp(j)) == 1 {
            return j;
        }
        j = j + 1;
    }
    return RD_NS;
}

// Slot x's overlay lists against its model state's flags.
fn rd_chk_lists(x: u64) -> u64 {
    let s = x + 1;
    let k = 0;
    while k < 288 fuel 288 {
        rd_seen[k] = 0;
        k = k + 1;
    }
    let na = 0;
    let v = v3t_ov_alist(x);
    while v != 0 && na < 100 fuel 100 {
        let i = rd_aidx(v3t_aaddr(v3t_av_ent(v)));
        if i >= RD_NA {
            rd_bad(23, x, 0, v, 0);
            return 0;
        }
        if rd_seen[i] != 0 {
            rd_bad(24, i, x, rd_seen[i], 0);
        }
        rd_seen[i] = 1;
        na = na + 1;
        v = v3t_av_next(v);
    }
    let nk = 0;
    let i2 = 0;
    while i2 < RD_NA fuel 12 {
        let fl = rd_m[rd_fa(s, i2)];
        if (fl & 1) != rd_seen[i2] {
            rd_bad(25, i2, x, rd_seen[i2], fl & 1);
        }
        if (fl & 2) == 2 {
            nk = nk + 1;
        }
        i2 = i2 + 1;
    }
    if v3t_ov_wipes(x) != nk {
        rd_bad(26, x, 0, v3t_ov_wipes(x), nk);
    }
    k = 0;
    while k < 288 fuel 288 {
        rd_seen[k] = 0;
        k = k + 1;
    }
    let ns = 0;
    let u = v3t_ov_slist(x);
    while u != 0 && ns < 400 fuel 400 {
        let e = v3t_sv_ent(u);
        let ia = rd_aidx(v3t_aaddr(v3t_sacct(e)));
        let j = rd_sidx(v3t_sslot32(e));
        if ia >= RD_NA || j >= RD_NS || rd_aidx(v3t_aaddr(v3t_sacct(e))) != rd_aidx(mpt_sl(v3t_s(e), V3T_SE, 32, 20)) {
            rd_bad(27, x, 0, u, 0);
            return 0;
        }
        if rd_seen[ia * RD_NS + j] != 0 {
            rd_bad(28, ia, j, x, 0);
        }
        rd_seen[ia * RD_NS + j] = 1;
        ns = ns + 1;
        u = v3t_sv_next(u);
    }
    k = 0;
    while k < 288 fuel 288 {
        let fs = rd_m[s * RD_W + RD_FL + RD_NA + k];
        if fs != rd_seen[k] {
            rd_bad(29, k / RD_NS, k % RD_NS, rd_seen[k], fs);
        }
        k = k + 1;
    }
    if v3t_ov_count(x) != na + ns {
        rd_bad(30, x, 0, v3t_ov_count(x), na + ns);
    }
    return 0;
}

// The lists of the open block and every sealed one.
fn rd_chk_all_lists() -> u64 {
    let x = 0;
    while x < RD_MB fuel 40 {
        if rd_tst[x] != 0 {
            rd_chk_lists(x);
        }
        x = x + 1;
    }
    return 0;
}

fn rd_chk_slot(i: u64, j: u64) -> u64 {
    let s = rd_cur();
    let e = rd_sentry(i, j);
    let o = bufaddr(rd_o32);
    v3t_sget(e, o);
    let m = rd_sw(s, i, j);
    rd_reads = rd_reads + 1;
    if rd_eqw(o, m) == 0 {
        rd_bad(7, i, j, load64(o + 24) ^ load64(o), rd_m[m + 3] ^ rd_m[m]);
    }
    if rd_below(6) == 0 && rd_eq32(v3t_shs(e), bufaddr(rd_hks) + 32 * j) == 0 {
        rd_bad(10, i, j, 0, 1);
    }
    return 0;
}

// Batched probes (v3t_afind_many / v3t_sfind_many) of every key, and a few
// absent ones, against the single probes.
var rd_bk: [u8; 16384];
var rd_bo: [u8; 2560];
fn rd_chk_batch() -> u64 {
    let kb = bufaddr(rd_bk);
    let n = 0;
    while n < RD_NA + 4 fuel 16 {
        if n < RD_NA {
            rlp_copy(kb + 20 * n, rd_ap(n), 20);
        } else {
            store64(kb + 20 * n, rd_rand());
            store64(kb + 20 * n + 8, rd_rand());
            store64(kb + 20 * n + 12, rd_rand());
        }
        n = n + 1;
    }
    let got = v3t_afind_many(kb, 20 * n, bufaddr(rd_bo), 2560);
    let want = 0;
    let k = 0;
    while k < n fuel 16 {
        let e = v3t_afind(kb + 20 * k);
        if e != 0 {
            want = want + 1;
        }
        if load64(bufaddr(rd_bo) + 8 * k) != e {
            rd_bad(23, k, 0, load64(bufaddr(rd_bo) + 8 * k), e);
        }
        k = k + 1;
    }
    if got != want {
        rd_bad(23, 99, 0, got, want);
    }
    // slots: every key of a few accounts and some absent ones
    n = 0;
    let i = rd_below(RD_NA);
    let c = 0;
    while c < 10 fuel 10 {
        let j = 0;
        while j < RD_NS fuel 24 {
            rlp_copy(kb + 52 * n, rd_ap((i + c) % RD_NA), 20);
            rlp_copy(kb + 52 * n + 20, rd_sp(j), 32);
            n = n + 1;
            j = j + 1;
        }
        c = c + 1;
    }
    k = 0;
    while k < 7 fuel 7 {
        rlp_copy(kb + 52 * n, rd_ap(k), 20);
        store64(kb + 52 * n + 20, rd_rand());
        store64(kb + 52 * n + 28, 0);
        store64(kb + 52 * n + 36, 0);
        store64(kb + 52 * n + 44, rd_rand());
        n = n + 1;
        k = k + 1;
    }
    got = v3t_sfind_many(kb, 52 * n, bufaddr(rd_bo), 2560);
    want = 0;
    k = 0;
    while k < n fuel 320 {
        let e = v3t_sfind(kb + 52 * k, kb + 52 * k + 20);
        if e != 0 {
            want = want + 1;
        }
        if load64(bufaddr(rd_bo) + 8 * k) != e {
            rd_bad(24, k, 0, load64(bufaddr(rd_bo) + 8 * k), e);
        }
        k = k + 1;
    }
    if got != want {
        rd_bad(24, 99, 0, got, want);
    }
    return 0;
}

fn rd_full() -> u64 {
    rd_chk_batch();
    rd_chk_all_lists();
    let i = 0;
    while i < RD_NA fuel 12 {
        rd_chk_acct(i);
        let j = 0;
        while j < RD_NS fuel 24 {
            rd_chk_slot(i, j);
            j = j + 1;
        }
        i = i + 1;
    }
    return 0;
}

fn rd_read() -> u64 {
    let i = rd_below(RD_NA);
    if rd_below(3) == 0 {
        return rd_chk_acct(i);
    }
    return rd_chk_slot(i, rd_below(RD_NS));
}

fn rd_chk_pos() -> u64 {
    let t = v3t_tip_slot();
    if t != rd_tip {
        rd_bad(11, 0, 0, t, rd_tip);
    }
    let o = v3t_open_slot();
    if o != rd_open {
        rd_bad(12, 0, 0, o, rd_open);
    }
    return 0;
}

// --- the open block's writes ----------------------------------------------------------

fn rd_aput(i: u64) -> u64 {
    let w = rd_open + 1;
    let b = rd_aw(w, i);
    let k = rd_below(4);
    if rd_m[b] == 0 || k == 0 {
        rd_m[b + 1] = rd_below(4);
        rd_rword(b + 2);
        rd_rword(b + 6);
        rd_rword(b + 10);
    } else if k == 1 {
        rd_m[b + 1] = rd_m[b + 1] + 1;
    } else if k == 2 {
        rd_rword(b + 2);
    } else {
        rd_rword(b + 10);
        if rd_below(2) == 0 {
            rd_rword(b + 6);
        }
    }
    rd_m[b] = 1;
    rd_m[rd_fa(w, i)] = rd_m[rd_fa(w, i)] | 1;
    let e = rd_aentry(i);
    rd_tobb(0, b + 2);
    rd_tobb(32, b + 6);
    rd_tobb(64, b + 10);
    let bb = bufaddr(rd_bb);
    return v3t_aput(v3t_own(0), e, 1, rd_m[b + 1], bb, bb + 32, bb + 64);
}

fn rd_akill(i: u64) -> u64 {
    let w = rd_open + 1;
    let b = rd_aw(w, i);
    let e = rd_aentry(i);
    v3t_akill(v3t_own(0), e, bufaddr(rd_che));
    rd_m[rd_fa(w, i)] = 3;
    rd_m[b] = 0;
    rd_m[b + 1] = 0;
    rd_zw(b + 2);
    rd_setw(b + 6, bufaddr(rd_che));
    rd_zw(b + 10);
    let j = 0;
    while j < RD_NS fuel 24 {
        rd_zw(rd_sw(w, i, j));
        j = j + 1;
    }
    return 0;
}

fn rd_sput(i: u64, j: u64) -> u64 {
    let w = rd_open + 1;
    let b = rd_aw(w, i);
    if rd_m[b] == 0 {
        // the backend's touch before an sstore on an absent account
        let a = rd_aentry(i);
        v3t_aput(v3t_own(0), a, 1, 0, bufaddr(rd_zero), bufaddr(rd_che), bufaddr(rd_zero));
        rd_m[rd_fa(w, i)] = rd_m[rd_fa(w, i)] | 1;
        rd_m[b] = 1;
        rd_m[b + 1] = 0;
        rd_zw(b + 2);
        rd_setw(b + 6, bufaddr(rd_che));
        rd_zw(b + 10);
    }
    let m = rd_sw(w, i, j);
    rd_m[rd_fs(w, i, j)] = 1;
    rd_rword(m);
    let e = rd_sentry(i, j);
    rd_tobb(96, m);
    return v3t_sput(v3t_own(0), e, bufaddr(rd_bb) + 96);
}

fn rd_checkpoint() -> u64 {
    if rd_cpn >= 8 {
        return 0;
    }
    rd_cpv[rd_cpn] = v3t_checkpoint();
    rd_copy(RD_CPS + rd_cpn, rd_open + 1);
    rd_cpn = rd_cpn + 1;
    return 0;
}

fn rd_revert() -> u64 {
    if rd_cpn == 0 {
        return 0;
    }
    let k = rd_below(rd_cpn);
    let r = v3t_revert(v3t_own(0), rd_cpv[k]);
    if r != 0 {
        rd_bad(13, k, 0, r, 0);
    }
    rd_copy(rd_open + 1, RD_CPS + k);
    rd_cpn = k + 1;
    rd_reverts = rd_reverts + 1;
    return 0;
}

fn rd_seal() -> u64 {
    if rd_below(4) == 0 {
        rd_chk_lists(rd_open);
    }
    let x = v3t_seal();
    if x != rd_open {
        rd_bad(14, 0, 0, x, rd_open);
    }
    rd_tst[rd_open] = 2;
    rd_tip = rd_open;
    rd_open = RD_NONE;
    rd_cpn = 0;
    return 0;
}

fn rd_abort() -> u64 {
    v3t_abort(v3t_own(0));
    rd_tst[rd_open] = 0;
    rd_tpar[rd_open] = RD_NONE;
    rd_open = RD_NONE;
    rd_cpn = 0;
    rd_aborts = rd_aborts + 1;
    return 0;
}

// --- between blocks -------------------------------------------------------------------

// The lowest free slot (RD_MB when none).
fn rd_lowfree() -> u64 {
    let q = RD_MB;
    let i = RD_MB;
    while i > 0 fuel 40 {
        i = i - 1;
        if rd_tst[i] == 0 {
            q = i;
        }
    }
    return q;
}

fn rd_begin() -> u64 {
    let want = rd_lowfree();
    let s = rd_cur();
    let x = v3t_begin();
    if x != want || x >= RD_MB {
        rd_bad(15, 0, 0, x, want);
        if x >= RD_MB {
            return 0;
        }
    }
    rd_tst[x] = 1;
    rd_tpar[x] = rd_tip;
    rd_copy(x + 1, s);
    rd_clrfl(x + 1);
    rd_open = x;
    rd_cpn = 0;
    rd_blocks = rd_blocks + 1;
    return 0;
}

fn rd_position(t: u64) -> u64 {
    v3t_position(t);
    rd_tip = t;
    return 0;
}

fn rd_drop(x: u64) -> u64 {
    let r = v3t_drop(v3t_own(0), x);
    if r != 0 {
        rd_bad(16, x, 0, r, 0);
    }
    if rd_tip != RD_NONE && rd_under(rd_tip, x) == 1 {
        rd_tip = rd_tpar[x];
    }
    let i = 0;
    while i < RD_MB fuel 40 {
        rd_mk[i] = 0;
        if rd_tst[i] == 2 && rd_under(i, x) == 1 {
            rd_mk[i] = 1;
        }
        i = i + 1;
    }
    i = 0;
    while i < RD_MB fuel 40 {
        if rd_mk[i] == 1 {
            rd_tst[i] = 0;
            rd_tpar[i] = RD_NONE;
        }
        i = i + 1;
    }
    rd_drops = rd_drops + 1;
    return 0;
}

// commit1 of the head's child on the path (with probes of wrong ones).
fn rd_commit() -> u64 {
    let r = RD_NONE;
    if rd_tip != RD_NONE {
        r = rd_tip;
        let n = 0;
        while rd_tpar[r] != RD_NONE && n < 64 fuel 64 {
            r = rd_tpar[r];
            n = n + 1;
        }
    }
    if r == RD_NONE || rd_below(5) == 0 {
        let y = rd_pick();
        if y != RD_NONE && y != r {
            let q = v3t_commit1(v3t_own(0), y);
            if q != 1 {
                rd_bad(17, y, 0, q, 1);
            }
        }
        if rd_below(9) == 0 {
            // a free slot is not one either
            let f = rd_lowfree();
            if f < RD_MB && v3t_commit1(v3t_own(0), f) != 1 {
                rd_bad(18, f, 0, 0, 1);
            }
        }
        if r == RD_NONE {
            return 0;
        }
    }
    // the store first (as v2_finalize before the table's commit)
    // (the store's epoch moves first, as before v2_finalize)
    v3t_store_ahead(v3t_own(0));
    rr_snap(v3t_rd_epoch() + 1, r + 1);
    rr_lag_done();
    // the store's finalize takes a while (a WAL record, a delta layer)
    // before the table commits: readers meet that window
    if rr_on == 1 {
        let k = 0;
        while k < 200 fuel 200 {
            v3t_spin();
            k = k + 1;
        }
    }
    let res = v3t_commit1(v3t_own(0), r);
    if res != 0 {
        rd_bad(19, r, 0, res, 0);
        return 0;
    }
    rd_copy(0, r + 1);
    let i = 0;
    while i < RD_MB fuel 40 {
        rd_mk[i] = 0;
        if rd_tst[i] == 2 && rd_under(i, r) == 0 {
            rd_mk[i] = 1;
        }
        i = i + 1;
    }
    i = 0;
    while i < RD_MB fuel 40 {
        if rd_mk[i] == 1 {
            rd_tst[i] = 0;
            rd_tpar[i] = RD_NONE;
        }
        i = i + 1;
    }
    rd_tst[r] = 0;
    rd_tpar[r] = RD_NONE;
    i = 0;
    while i < RD_MB fuel 40 {
        if rd_tst[i] != 0 && rd_tpar[i] == r {
            rd_tpar[i] = RD_NONE;
        }
        i = i + 1;
    }
    if rd_tip == r {
        rd_tip = RD_NONE;
    }
    rd_commits = rd_commits + 1;
    return 0;
}

fn rd_evict(abud: u64, sbud: u64) -> u64 {
    rr_lag_lim();
    rd_evicted = rd_evicted + v3t_evict(v3t_own(0), abud, sbud);
    return 0;
}

fn rd_step1() -> u64 {
    if rd_open != RD_NONE {
        let r = rd_below(100);
        let i = rd_below(RD_NA);
        if r < 24 {
            rd_aput(i);
        } else if r < 28 {
            rd_akill(i);
        } else if r < 54 {
            rd_sput(i, rd_below(RD_NS));
        } else if r < 74 {
            rd_read();
        } else if r < 80 {
            rd_checkpoint();
        } else if r < 85 {
            rd_revert();
        } else if r < 94 {
            rd_seal();
        } else if r < 96 {
            rd_abort();
        } else {
            rd_read();
        }
        rd_chk_pos();
        return 0;
    }
    let ns = rd_nsealed();
    let r2 = rd_below(100);
    if ns >= 14 && r2 < 50 {
        if rd_below(3) == 0 {
            let x = rd_pick();
            if x != RD_NONE {
                rd_drop(x);
            }
        } else {
            if rd_tip == RD_NONE {
                rd_position(rd_pick());
            }
            rd_commit();
        }
    } else if r2 < 40 {
        if ns < RD_LIVE {
            rd_begin();
        }
    } else if r2 < 56 {
        if rd_below(4) == 0 {
            rd_position(RD_NONE);
        } else {
            rd_position(rd_pick());
        }
    } else if r2 < 68 {
        rd_commit();
    } else if r2 < 74 {
        let y = rd_pick();
        if y != RD_NONE {
            rd_drop(y);
        } else {
            // not a sealed slot: 1, nothing changes
            let q = v3t_drop(v3t_own(0), rd_below(RD_MB));
            if q != 1 {
                rd_bad(20, 0, 0, q, 1);
            }
        }
    } else if r2 < 86 {
        rd_evict(rd_below(4), rd_below(40));
    } else if r2 < 98 {
        rd_read();
    } else {
        rd_full();
    }
    rd_chk_pos();
    return 0;
}

// --- a forked reader (READER 1) ---------------------------------------------------

const RR = 1024;                 // epochs the ring keeps
const RR_W = 1320;               // RD_FL: a committed state's words
var rr_on: u64;
var rr_ring: u64;                // RR * RR_W words, shared
var rr_ctl: u64;                 // shared: 0 store epoch | 8 done | 16.. counts | 128.. first fail
var rr_pid: u64;
var rr_path: u64;                // 0 a resident value, 100 the store's (a fail's kind adds it)
var rr_out: [u8; 128];
var rr_v: [u8; 32];
var rr_st: [u8; 16];
var rr_text: [u8; 128] = "rd reads=| hits=| misses=| repins=| torn=| skipped=| fails=|rd fail kind=| ev=| key=| got=| want=|";

fn rr_say(id: u64) -> u64 {
    let seg = 0;
    let i = 0;
    while i < 128 fuel 128 {
        let c = rr_text[i];
        if c == 0 {
            break;
        }
        if c == '|' {
            seg = seg + 1;
            if seg > id {
                break;
            }
        } else if seg == id {
            put(c);
        }
        i = i + 1;
    }
    return 0;
}

fn rr_c(i: u64) -> u64 {
    return load64(rr_ctl + 8 * i);
}

fn rr_cinc(i: u64) -> u64 {
    store64(rr_ctl + 8 * i, load64(rr_ctl + 8 * i) + 1);
    return 0;
}

// The ring's word w of epoch ev.
fn rr_w(ev: u64, w: u64) -> u64 {
    return load64(rr_ring + 8 * ((ev % RR) * RR_W + w));
}

// Model state st's committed words into the ring as epoch ev, the store's epoch
// moved to it (before the table commits it).
fn rr_snap(ev: u64, st: u64) -> u64 {
    if rr_on == 0 {
        return 0;
    }
    let k = 0;
    while k < RR_W fuel 1320 {
        store64(rr_ring + 8 * ((ev % RR) * RR_W + k), rd_m[st * RD_W + k]);
        k = k + 1;
    }
    store64(rr_ctl, ev);
    return 0;
}

fn rr_fail(kind: u64, ev: u64, key: u64, got: u64, want: u64) -> u64 {
    if rr_c(8) == 0 {
        store64(rr_ctl + 128, kind + rr_path);
        store64(rr_ctl + 136, ev);
        store64(rr_ctl + 144, key);
        store64(rr_ctl + 152, got);
        store64(rr_ctl + 160, want);
    }
    rr_cinc(8);
    return 0;
}

// 1 when the ring's epoch ev may have been overwritten since.
fn rr_gone(ev: u64) -> u64 {
    if rr_c(0) >= ev + RR - 2 {
        rr_cinc(7);
        return 1;
    }
    return 0;
}

// Account i as read (rr_out, v3t_rd_a's layout) against the ring at ev.
fn rr_chk_a(i: u64, ev: u64) -> u64 {
    let o = bufaddr(rr_out);
    let b = i * RD_AWD;
    let bad = 0;
    let ex = rr_w(ev, b);
    if load64(o) != ex {
        bad = 1;
    }
    if load64(o + 8) != rr_w(ev, b + 1) {
        bad = 2;
    }
    let k = 0;
    while k < 4 fuel 4 {
        if load64(o + 16 + 8 * k) != rr_w(ev, b + 2 + k) {
            bad = 3;
        }
        if ex == 1 && load64(o + 48 + 8 * k) != rr_w(ev, b + 6 + k) {
            bad = 4;
        }
        if load64(o + 80 + 8 * k) != rr_w(ev, b + 10 + k) {
            bad = 5;
        }
        k = k + 1;
    }
    if load64(o + 112) == 1 {
        let j = 0;
        while j < RD_NS fuel 24 {
            let m = RD_SW0 + (i * RD_NS + j) * 4;
            if (rr_w(ev, m) | rr_w(ev, m + 1) | rr_w(ev, m + 2) | rr_w(ev, m + 3)) != 0 {
                bad = 6;
            }
            j = j + 1;
        }
    }
    if bad != 0 && rr_gone(ev) == 0 {
        rr_fail(bad, ev, i, load64(o + 8), rr_w(ev, b + 1));
    }
    return 0;
}

// The store's account i (the ring's newest epoch) into rr_out.
fn rr_store_a(i: u64) -> u64 {
    let o = bufaddr(rr_out);
    let sh = rr_c(0);
    let b = i * RD_AWD;
    store64(o, rr_w(sh, b));
    store64(o + 8, rr_w(sh, b + 1));
    let k = 0;
    while k < 4 fuel 4 {
        store64(o + 16 + 8 * k, rr_w(sh, b + 2 + k));
        store64(o + 48 + 8 * k, rr_w(sh, b + 6 + k));
        store64(o + 80 + 8 * k, rr_w(sh, b + 10 + k));
        k = k + 1;
    }
    store64(o + 112, 0);
    return sh;
}

fn rr_chk_s(i: u64, j: u64, ev: u64) -> u64 {
    let m = RD_SW0 + (i * RD_NS + j) * 4;
    let v = bufaddr(rr_v);
    let bad = 0;
    let k = 0;
    while k < 4 fuel 4 {
        if load64(v + 8 * k) != rr_w(ev, m + k) {
            bad = 7;
        }
        k = k + 1;
    }
    if bad != 0 && rr_gone(ev) == 0 {
        if rr_c(8) == 0 {
            store64(rr_ctl + 168, rr_c(0));
            store64(rr_ctl + 176, load64(v3t_hdr + 8));
            store64(rr_ctl + 184, v3t_rd_epoch());
            store64(rr_ctl + 192, v3t_rd_a(rd_ap(i), bufaddr(rr_out), 1000000));
            store64(rr_ctl + 200, load64(bufaddr(rr_out)));
            let e = 0;
            while e < 200 fuel 200 {
                if rr_w(e, m + 3) != 0 && e <= rr_c(0) { store64(rr_ctl + 208, e); }
                e = e + 1;
            }
            store64(rr_ctl + 216, rr_w(ev, i * RD_AWD));
            store64(rr_ctl + 224, rr_w(rr_c(0), i * RD_AWD));
        }
        rr_fail(bad, ev, 1000 * i + j, load64(v + 24), rr_w(ev, m + 3));
    }
    return 0;
}

// One read of account i (sl 0) or slot (i, sl - 1) at view ev, re-pinned
// as the protocol says: the view it ends at.
fn rr_one(i: u64, sl: u64, ev0: u64) -> u64 {
    let ev = ev0;
    let t = 0;
    while t < 100000 fuel 100000 {
        let r = 0;
        if sl == 0 {
            r = v3t_rd_a(rd_ap(i), bufaddr(rr_out), ev);
        } else {
            r = v3t_rd_s(rd_ap(i), rd_sp(sl - 1), bufaddr(rr_v), ev);
        }
        rr_cinc(2);
        if r == 1 {
            rr_path = 0;
            rr_cinc(3);
            if sl == 0 {
                rr_chk_a(i, ev);
            } else {
                rr_chk_s(i, sl - 1, ev);
            }
            return ev;
        }
        if r == 3 {
            rr_cinc(6);
        } else if r == 2 {
            rr_cinc(5);
            ev = v3t_rd_epoch();
        } else {
            // the store
            if sl == 0 {
                rr_store_a(i);
            } else {
                let sh = rr_c(0);
                let m = RD_SW0 + (i * RD_NS + sl - 1) * 4;
                let k = 0;
                while k < 4 fuel 4 {
                    store64(bufaddr(rr_v) + 8 * k, rr_w(sh, m + k));
                    k = k + 1;
                }
            }
            if v3t_rd_miss_ok(ev) == 1 {
                rr_path = 100;
                rr_cinc(4);
                if sl == 0 {
                    rr_chk_a(i, ev);
                } else {
                    rr_chk_s(i, sl - 1, ev);
                }
                return ev;
            }
            rr_cinc(5);
            ev = v3t_rd_epoch();
        }
        t = t + 1;
    }
    return ev;
}

// --- READER 2: a reader whose store view lags the table (store/v3_rt.tl
// v3t_rd_lag_ok, node/state_disk3_rd.tl TL_D3R_LAG) ---------------------------
// The owner's store (the ring) is finalized behind the table as disk3's
// stager does: a done epoch (ctl word 96) that trails the ring's newest by a
// random amount, and the owner's own view (rr_vview, at most done) bounds
// eviction (v3t_evict_lim(view + 1)), as the node's lagging reads do. The
// reader pins the table's epoch without waiting, keeps a view of the ring at
// some done epoch d for up to 64 reads, answers misses from it when
// v3t_rd_lag_ok says they hold, and checks every value it takes against the
// ring at the epoch it pinned. Canaries 7 (the limit ignored), 8 (eviction's
// sequence ignored) and 9 (the last wipe ignored) must fail.

var rr_mode: u64;                // 1 exact (rr_one), 2 lagging
var rr_vview: u64;               // the owner's view (eviction keeps what changed past it)
var rr_lagd: u64;                // the reader's view: the ring's epoch d

// After each commit's snapshot: the done epoch moves on at random (never
// past the ring's newest, never so far behind that the ring overwrote it).
fn rr_lag_done() -> u64 {
    if rr_mode != 2 {
        return 0;
    }
    let sh = rr_c(0);
    let d = rr_c(12);
    if sh > d + 400 {
        d = sh - 400;
    }
    if rd_below(3) == 0 && sh > d {
        d = d + rd_below(sh - d + 1);
    }
    store64(rr_ctl + 96, d);
    return 0;
}

// Before each eviction: the owner's view moves on at random up to done, and
// eviction keeps every entry stamped past it.
fn rr_lag_lim() -> u64 {
    if rr_mode != 2 {
        return 0;
    }
    let d = rr_c(12);
    if rd_below(2) == 0 && d > rr_vview {
        rr_vview = rr_vview + rd_below(d - rr_vview + 1);
    }
    v3t_evict_lim(v3t_own(0), rr_vview + 1);
    return 0;
}

// The reader's view moved to the newest done epoch, waiting (naps) until it
// holds need; 0 when the run ended first.
fn rr_lag_view(need: u64) -> u64 {
    let it = 0;
    while rr_c(12) < need && rr_c(1) == 0 && it < 100000000 fuel 100000000 {
        v3t_rd_nap();
        it = it + 1;
    }
    rr_lagd = rr_c(12);
    if rr_lagd < need {
        return 0;
    }
    return 1;
}

// One read as rr_one, with misses from the lagging view.
fn rr_one_lag(i: u64, sl: u64, ev0: u64) -> u64 {
    let ev = ev0;
    let t = 0;
    while t < 100000 fuel 100000 {
        let s0 = v3t_rd_evseq();
        let r = 0;
        if sl == 0 {
            r = v3t_rd_a(rd_ap(i), bufaddr(rr_out), ev);
        } else {
            r = v3t_rd_s(rd_ap(i), rd_sp(sl - 1), bufaddr(rr_v), ev);
        }
        rr_cinc(2);
        if r == 1 {
            rr_path = 0;
            rr_cinc(3);
            if sl == 0 {
                rr_chk_a(i, ev);
            } else {
                rr_chk_s(i, sl - 1, ev);
            }
            return ev;
        }
        if r == 3 {
            rr_cinc(6);
        } else if r == 2 {
            rr_cinc(5);
            ev = v3t_rd_epoch();
        } else {
            let d = rr_lagd;
            if sl == 0 {
                rr_store_a_at(i, d);
            } else {
                let m = RD_SW0 + (i * RD_NS + sl - 1) * 4;
                let k = 0;
                while k < 4 fuel 4 {
                    store64(bufaddr(rr_v) + 8 * k, rr_w(d, m + k));
                    k = k + 1;
                }
            }
            let isl = 0;
            if sl != 0 {
                isl = 1;
            }
            if rr_gone(d) == 0 && v3t_rd_lag_ok(ev, d, d, s0, isl) == 1 {
                rr_path = 200;
                rr_cinc(4);
                if sl == 0 {
                    rr_chk_a(i, ev);
                } else {
                    rr_chk_s(i, sl - 1, ev);
                }
                return ev;
            }
            rr_cinc(5);
            ev = v3t_rd_epoch();
            let need = v3t_rd_lag_need(ev, isl);
            if rr_lag_view(need) == 0 {
                return ev;
            }
        }
        t = t + 1;
    }
    return ev;
}

fn rr_child() -> u64 {
    rd_rng = wadd(rd_rng, 0x5851F42D4C957F2D);
    if rr_mode == 2 {
        return rr_child_lag();
    }
    let ev = v3t_rd_epoch();
    let left = 0;
    let n = 0;
    while rr_c(1) == 0 && n < 100000000 fuel 100000000 {
        if left == 0 {
            ev = v3t_rd_epoch();
            left = 1 + rd_below(64);
        }
        left = left - 1;
        let i = rd_below(RD_NA);
        let sl = 0;
        if rd_below(5) >= 2 {
            sl = 1 + rd_below(RD_NS);
        }
        ev = rr_one(i, sl, ev);
        n = n + 1;
    }
    syscall6(231, 0, 0, 0, 0, 0, 0);
    return 0;
}

fn rr_child_lag() -> u64 {
    let ev = v3t_rd_epoch();
    rr_lagd = rr_c(12);
    let left = 0;
    let n = 0;
    while rr_c(1) == 0 && n < 100000000 fuel 100000000 {
        if left == 0 {
            // a fresh pin (the table's newest, no wait), sometimes a fresh view
            ev = v3t_rd_epoch();
            if rd_below(2) == 0 {
                rr_lagd = rr_c(12);
            }
            left = 1 + rd_below(64);
        }
        left = left - 1;
        let i = rd_below(RD_NA);
        let sl = 0;
        if rd_below(5) >= 2 {
            sl = 1 + rd_below(RD_NS);
        }
        ev = rr_one_lag(i, sl, ev);
        n = n + 1;
    }
    syscall6(231, 0, 0, 0, 0, 0, 0);
    return 0;
}

// The ring's account i at epoch d into rr_out (rr_store_a's layout).
fn rr_store_a_at(i: u64, d: u64) -> u64 {
    let o = bufaddr(rr_out);
    let b = i * RD_AWD;
    store64(o, rr_w(d, b));
    store64(o + 8, rr_w(d, b + 1));
    let k = 0;
    while k < 4 fuel 4 {
        store64(o + 16 + 8 * k, rr_w(d, b + 2 + k));
        store64(o + 48 + 8 * k, rr_w(d, b + 6 + k));
        store64(o + 80 + 8 * k, rr_w(d, b + 10 + k));
        k = k + 1;
    }
    store64(o + 112, 0);
    return d;
}

fn rr_start() -> u64 {
    rr_ring = v3t_shm(RR * RR_W * 8);
    rr_ctl = v3t_shm(4096);
    rr_on = 1;
    v3t_slow = 64;
    rr_snap(0, 0);
    flush();
    let pid = syscall6(57, 0, 0, 0, 0, 0, 0);
    if pid == 0 {
        rr_child();
    }
    rr_pid = pid;
    return 0;
}

fn rr_finish() -> u64 {
    if rr_on == 0 {
        return 0;
    }
    store64(rr_ctl + 8, 1);
    syscall6(61, rr_pid, bufaddr(rr_st), 0, 0, 0, 0);
    let i = 0;
    while i < 7 fuel 7 {
        rr_say(i);
        put_num(rr_c(2 + i));
        i = i + 1;
    }
    put(10);
    if rr_c(8) > 0 {
        rr_say(7);
        put_num(load64(rr_ctl + 128));
        rr_say(8);
        put_num(load64(rr_ctl + 136));
        rr_say(9);
        put_num(load64(rr_ctl + 144));
        rr_say(10);
        put_num(load64(rr_ctl + 152));
        rr_say(11);
        put_num(load64(rr_ctl + 160));
        let d = 168;
        while d <= 224 fuel 10 {
            put(32);
            put_num(load64(rr_ctl + d));
            d = d + 8;
        }
        put(10);
        rd_fail = rd_fail + rr_c(8);
    }
    flush();
    return 0;
}

fn main() -> u64 {
    let seed = rd_argn(1, 1);
    let steps = rd_argn(2, 3000);
    v3t_canary = rd_argn(3, 0);
    v3t_init(1);
    if seed % 2 == 0 {
        // tiny indexes (before any insert): probes cluster, and eviction's
        // backward-shift deletion moves cells; 12 accounts fill 3/4 of 16
        v3t_acap = 16;
        v3t_amaxn = 12;
        v3t_scap = 512;
        v3t_smaxn = 384;
    }
    rd_rng = wadd(wmul(seed, 2654435761), 12345);
    rd_tip = RD_NONE;
    rd_open = RD_NONE;
    let i = 0;
    while i < RD_MB fuel 40 {
        rd_tpar[i] = RD_NONE;
        i = i + 1;
    }
    // keccak("") = c5d2460186f7233c927e7db2dcc703c0e500b653ca82273b7bfad8045d85a470
    st_keccak256(bufaddr(rd_zero), 0, bufaddr(rd_che));
    i = 0;
    while i < RD_NA fuel 12 {
        let a = rd_ap(i);
        store64(a, rd_rand());
        store64(a + 8, rd_rand());
        store64(a + 16, rd_rand() & 0xFFFFFFFF);
        i = i + 1;
    }
    i = 0;
    while i < RD_NA fuel 12 {
        st_keccak256(rd_ap(i), 20, bufaddr(rd_hka) + 32 * i);
        i = i + 1;
    }
    i = 0;
    while i < RD_NS fuel 24 {
        let p = rd_sp(i);
        if i < 12 {
            store8(p + 31, i);
        } else {
            store64(p, rd_rand());
            store64(p + 8, rd_rand());
            store64(p + 16, rd_rand());
            store64(p + 24, rd_rand());
        }
        st_keccak256(p, 32, bufaddr(rd_hks) + 32 * i);
        i = i + 1;
    }
    // a committed state to start from: some accounts with storage
    i = 0;
    while i < RD_NA fuel 12 {
        if rd_below(3) != 0 {
            let b = rd_aw(0, i);
            rd_m[b] = 1;
            rd_m[b + 1] = rd_below(5);
            rd_rword(b + 2);
            rd_setw(b + 6, bufaddr(rd_che));
            if rd_below(2) == 0 {
                rd_rword(b + 6);
            }
            rd_rword(b + 10);
            let j = 0;
            while j < RD_NS fuel 24 {
                if rd_below(2) == 0 {
                    rd_rword(rd_sw(0, i, j));
                }
                j = j + 1;
            }
        }
        i = i + 1;
    }
    rr_mode = rd_argn(4, 0);
    if rr_mode == 1 || rr_mode == 2 {
        if rr_mode == 2 {
            v3t_evict_lim(v3t_own(0), 1);
        }
        rr_start();
    }
    rd_step = 0;
    while rd_step < steps fuel 100000000 {
        rd_step1();
        rd_step = rd_step + 1;
        if rd_step % 400 == 0 {
            rd_full();
        }
    }
    // the end: every key at the head and at random positions
    if rd_open != RD_NONE {
        if rd_below(2) == 0 {
            rd_seal();
        } else {
            rd_abort();
        }
    }
    rd_full();
    rd_position(RD_NONE);
    rd_full();
    let k = 0;
    while k < 5 fuel 5 {
        rd_position(rd_pick());
        rd_full();
        k = k + 1;
    }
    // every pending block dropped: no version or wipe stays live
    rd_position(RD_NONE);
    i = 0;
    while i < RD_MB fuel 40 {
        if rd_tst[i] == 2 && rd_tpar[i] == RD_NONE {
            rd_drop(i);
        }
        i = i + 1;
    }
    rd_chk_pos();
    if v3t_stat(2) != 0 || v3t_stat(3) != 0 || v3t_stat(7) != 0 {
        rd_bad(21, v3t_stat(2), v3t_stat(3), v3t_stat(7), 0);
    }
    // everything evicted (clean, two CLOCK rounds), then refilled
    if rr_mode == 2 {
        store64(rr_ctl + 96, rr_c(0));
        rr_vview = rr_c(0);
    }
    rd_evict(0, 0);
    if v3t_stat(0) != 0 || v3t_stat(1) != 0 {
        rd_bad(22, 0, 0, v3t_stat(0), v3t_stat(1));
    }
    rd_full();
    rr_finish();
    rd_saynum(0, seed);
    rd_saynum(1, steps);
    rd_saynum(2, rd_blocks);
    rd_saynum(3, rd_commits);
    rd_saynum(4, rd_drops);
    rd_saynum(5, rd_aborts);
    rd_saynum(6, rd_reverts);
    rd_saynum(7, rd_evicted);
    rd_saynum(18, v3t_stat(6));
    rd_saynum(8, rd_reads);
    rd_saynum(9, rd_fail);
    put(10);
    flush();
    if rd_fail != 0 {
        return 1;
    }
    return 0;
}
@legacy;
