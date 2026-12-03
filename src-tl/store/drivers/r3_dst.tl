// r3_dst.tl: the r3 root engine (store/r3.tl) against store/mpt_mem.tl's
// root of a model, from scratch, every block.
//
//   r3_dst SEED BLOCKS R FLUSH CANARY OPS LEAVES LAG [MASK [AHK [BKD [WARM [0 [WRAP [RESTART [HOT [EVICT [IDLE [SPLIT [PF [TAIL [TAILHOT [EVDEPTH [EVTARGET [HINT [XO [PASS]]]]]]]]]]]]]]]]]]]]
//
// A random base state (accounts, some with large storage; keys random or
// clustered under long shared prefixes, down to the last nibble, so tries
// get deep branches, extensions and inline nodes) is the provider's
// (r3p_sum / r3p_leaves below answer from a frozen copy: summaries whose
// branch references mpt_mem computes over the range's suffixes, or the
// leaves themselves, LEAVES 0..2: never / sometimes / whenever allowed).
// Then BLOCKS blocks of up to OPS random operations go to the engine and
// the model at once: slot writes, overwrites with the same value, deletes,
// new slots, account updates (nonce, balance, cc), new accounts, deleted
// accounts, deleted and re-created ones (storage wiped), in R workers (0:
// inline in this process), hashing every FLUSH writes (0: at the close).
// LAG 1 closes block n + 1 before reading root n. Every root must equal
// the model's; prints "r3_dst seed= R= blocks= ops= ok= bad= first_bad="
// and exits 1 on any mismatch. MASK (bits; 0 all) limits the operations:
// 1 entry writes, 2 new slots, 4 account updates, 8 new accounts, 16
// deletes, 32 re-creations. AHK: the hash-ahead depth cutoff (store/r3.tl
// r3_config_ahead; default the engine's). BKD (1..3): the provider says
// every trie has v2 buckets of that depth (r3p_depth; base counts from the
// frozen copy, r3p_cnt), and every block's bucket records (r3_bk_get) are
// checked against the model (kind, count, a LEAF's key and value, a NODE's
// lcp, branch hash and key prefix), and every bucket the block touched must
// have one (in non-lag runs). WARM 1: right after the start, 8 fixed
// owners' tries are warmed (r3_warm: revealed and hashed in the workers'
// idle time, between the blocks' records). CANARY 1..3 plants an engine bug
// (store/r3.tl r3_config), which must make a root differ. Argument 13
// must be 0 (it was WS, the write-set range runs: that feed was removed as
// dead code).
// WRAP 1: a smaller base, and groups of leaves hot in one close and written
// again 255, 256, 257, 511 and 512 closes later (d_wround below), so a
// leaf's 8-bit close number has come round; run 600 blocks or more. CANARY
// 22 (store/r3.tl: a leaf's count goes on from its close number alone) must
// fail. Prints " whot= wgap=" (the groups' hot closes and closes GAP later).
// RESTART K: every K blocks r3 stops and starts again (r3_respawn) over a
// base frozen afresh from the model (a restart over the store at the
// current state, as disk3's and the in-memory node's restarts are), so the
// workers re-reveal what they held; needs LAG 0. HOT P: P% of the
// operations on an account or entry pick it from a hot set (the first 8
// accounts, the first 256 entries) instead of all of them, so a few keys
// are written every block beside the cold rest. Prints " restarts=".
// CANARY 90 (with RESTART): a restart keeps the old base (as eviction over
// a view pinned at the workers' fork would read written prefixes at their
// old content): a root must differ.
// EVICT P (forked workers, LAG 0, no WS, WARM or RESTART): every P blocks
// the base is frozen afresh from the model into one of two shared slots
// (point i: slot i & 1, the model after that point's close), and r3 is
// told to evict (store/r3.tl r3_evict) with the previous point's close as
// e and its slot as the view: each worker copies that slot into its base
// (r3p_advance) and frees every storage trie untouched since e and for IDLE
// closes (default 1). The view so lags the newest close by P blocks, and an
// owner written after e must stay. Prints " evicted=" (tries freed, every
// worker). CANARY 91: the workers keep their view (r3p_advance copies
// nothing), so tries come back at the base's content; CANARY 24
// (store/r3.tl): eviction ignores e: each must make a root differ.
// SPLIT 2 (store/r3.tl r3_config_split; forked workers, no WS): after
// every close with 16 writes or more the engine splits or moves a unit
// (an owner's slot or a region) picked from the block's sampled writes,
// shipping its content between workers; SPLIT 1: only when a worker took
// over 1.5 times the mean. Every root, storage root and bucket record must
// still be the model's. Prints " splits= moves=". CANARY 92 (with EVICT
// and SPLIT): worker 0 refuses every view advance; r3 must stop with
// R3Err.Split (exit 3, w0_hashes=15) rather than give a wrong root.
// TAIL T (store/r3.tl r3_config_tail): a late hash-ahead pass T records
// before each block's predicted end (the previous block's records; this
// driver's blocks vary in size, so it lands anywhere in a block or not at
// all); TAIL 1: the adaptive late passes (up to 4 a block, timed from the
// last block's pace and the passes' ns a write); TAILHOT 1: those passes
// mark and hash the hot leaves listed so far (the close's walk of them,
// mid-block). Every root must still be the model's.
// EVDEPTH D (with EVICT): the eviction also makes stubs of cold clean
// subtrees at nibble depth D or more inside the tries it keeps
// (store/r3.tl r3_evict_sub); prints " subs=". CANARY 30 (store/r3.tl):
// a subtree's last write is ignored, so one written after the view's close
// is made a stub and read back stale: a root must differ. EVTARGET T
// (with EVDEPTH): each worker stops making stubs once its live units are T
// or fewer, the oldest cold subtrees first.
// HINT 1 (store/r3.tl r3_hint): reveal-only hints between the operations
// and at each block's start, drawn from a random stream of their own (so
// the operations, and every root, are those of the same run without
// them): accounts live, deleted and never made, slot keys live, deleted
// and of wiped tries, random keys under live owners and under owners
// with no account, keys one nibble off a live one, and after each DEL the
// destroyed account's key and slot keys (again after a re-creation).
// HINT 2: the same with the workers' read-ahead on (r3_config_pf), so
// hints are probed too. Every root must still be the model's; prints
// " hints=" (sent). CANARY 31 (store/r3.tl): a hint writes its key as its
// own value: a root must differ.
// XO 1 (argument 26; store/r3.tl r3_config_xown mode Ext, store/r3x_model.tl; no PF or
// WRAP): account 0 (the base's largest storage) is the external owner, its
// storage never r3's: about 40% of the operations write its slots (r3
// hands them to the model seam), the random deletes leave it alone, and in
// odd seeds it is deleted and re-created with writes in the same block at
// a third of the run, deleted at half of it and re-created next block
// without writes, and (seeds 3 mod 4) deleted and re-created without
// writes at two thirds. Every root and storage root must still be the
// model's from scratch; a provider question about the owner's storage
// trie fails the run (counted in the model's shared page), and no bucket
// record of that trie is expected. Prints " xo= xw= xdel= xroots= xasks="
// (the owner's writes, deletes, the seam's roots, those questions). CANARY 93: the model seam posts every root with a bit
// flipped: a root must differ.
// PASS P (argument 27; store/r3.tl r3_pass, disk3's TL_XE_P2H): after
// every P operations of a block a PASS record asks every worker for a
// hash-ahead pass with the hot leaves listed so far, at that point of its
// stream (the passes disk3 asks after each early batch, mid-block); with
// a hot set the leaves hashed early are written again later in the block.
// Every root, storage root and bucket record must still be the model's.

const DA = 1024;          // accounts
const DS = 262144;        // slot entries
const DNONE = 18446744073709551615;

var d_rng: u64;
var d_ak: [u8; 32768];    // account keys
var d_ae: [u64; 1024];    // exists
var d_an: [u64; 1024];    // nonce
var d_ab: [u8; 32768];    // balance
var d_ac: [u8; 32768];    // codehash
var d_acc: [u8; 32768];   // cc (zero: none)
var d_al: [u64; 1024];    // slot key shape: shared prefix nibbles
var d_abase: [u8; 32768]; // slot key cluster base
var d_ah: [u64; 1024];    // first slot entry + 1
var d_asr: [u8; 32768];   // storage roots (reference scratch)
@range(1024) var d_na: u64;
var d_sk: [u8; 8388608];  // slot keys
var d_sv: [u8; 8388608];  // slot values (zero: absent)
var d_sa: [u64; 262144];  // the account
var d_sn: [u64; 262144];  // next entry + 1
var d_sdead: [u64; 262144]; // 1: off its account's list (wiped)
@range(262144) var d_ns: u64;
var d_akl: u64;           // account key shape
var d_hotp: u64;          // HOT: percent of picks from the hot set
var d_nrs: u64;           // RESTART: restarts made
var d_spl: u64;           // SPLIT (r3_config_split)

// 1 when account a's storage slot of v2 bucket b (at depth d_bkd) is split
// in the producer's newest table (store/r3.tl r3_spfind).
@total fn d_split_slot(a: u64, b: u64) -> u64 {
    if r3_tv == 0 || r3_sp0 == 0 || d_bkd == 0 || d_bkd > 3 {
        return 0;
    }
    r3_kload(d_k(a % DA), 1);
    let n = (b >> (4 * (d_bkd - 1))) & 15;
    if r3_spfind(r3_tv, n) != 0 {
        return 1;
    }
    return 0;
}
var d_evp: u64;           // EVICT: blocks between eviction points
var d_evk: u64;           // IDLE closes
var d_evd: u64;           // EVDEPTH: subtrees at this nibble depth or more made stubs too (0: whole tries only)
var d_evt: u64;           // EVTARGET: a worker's live units the in-trie eviction stops at (0: none)
var d_evs: u64;           // subtrees the workers made stubs (r3_wstat 26, summed)
var d_evi: u64;           // eviction points so far
var d_evc: u64;           // the last point's close
var d_snap: u64;          // the two shared base slots (D_SNB bytes each)
var d_dcan: u64;          // this driver's canary (90, 91)
var d_evn: u64;           // tries the workers evicted (r3_wstat 24, summed)
var d_foot: u64;          // the largest worker's pool footprint at the end (units; printed " foot=" MiB)
var d_flive: u64;         // the largest worker's live units at the end (printed " live=" MiB)
var d_xo: u64;            // XO: account 0's storage is external (r3_config_xown mode Ext)
var d_xw: u64;            // XO: the owner's slot writes
var d_xdel: u64;          // XO: the owner's deletes

// the base (the provider's): copies at the start, sorted
var b_ak: [u8; 32768];
var b_ae: [u64; 1024];
var b_av: [u8; 196608];   // account leaf values, 192 bytes each
var b_avl: [u64; 1024];
@range(1024) var b_na: u64;
var b_sk: [u8; 8388608];
var b_sv: [u8; 8388608];
var b_sa: [u64; 262144];
@range(262144) var b_ns: u64;
var b_ord: [u64; 262144]; // slot entries by (account, key)
var b_tmp: [u64; 262144];
var b_lo: [u64; 1024];    // each account's range in b_ord
var b_hi: [u64; 1024];
var b_aord: [u64; 1024];  // existing accounts by key
@range(1025) var b_nao: u64;
var b_atmp: [u64; 1024];
var d_leaves: u64;        // LEAVES argument
var d_calls: u64;

var d_nib: [u8; 64];
var d_tmp: [u8; 4096];
var d_key: [u8; 32];
var d_val: [u8; 32];
var d_root: [u8; 32];
var d_got: [u8; 32];
var d_exp: [u8; 2048];    // expected roots by block % 64
var d_eroot: [u8; 32];
var d_arg: [u8; 64];

@trusted("the argv intrinsic: at most 60 bytes of argument i into the 64-byte d_arg; its length") fn d_argv(i: u64) -> u64 {
    return argv(i, d_arg, 0, 60);
}

fn d_num(i: u64, def: u64) -> u64 {
    if argc() <= i {
        return def;
    }
    let n = d_argv(i);
    let v = 0;
    let j = 0;
    while j < n && j < 60 fuel 60 {
        let c = d_arg[j];
        if c >= '0' && c <= '9' && v < 100000000000 {
            v = v * 10 + c - '0';
        }
        j = j + 1;
    }
    return v;
}

fn d_r() -> u64 {
    let x = d_rng;
    x = x ^ (x << 13);
    x = x ^ (x >> 7);
    x = x ^ (x << 17);
    d_rng = x;
    return x;
}

@span(p, 32) fn d_hex(p: u64) -> u64 {
    let i = 0;
    while i < 32 fuel 32 {
        let b = pf_r8(p, 32, i);
        let hi = b >> 4;
        let lo = b & 15;
        if hi < 10 {
            put('0' + hi);
        } else {
            put('a' + hi - 10);
        }
        if lo < 10 {
            put('0' + lo);
        } else {
            put('a' + lo - 10);
        }
        i = i + 1;
    }
    return 0;
}

// 32-byte records of the big arrays.
@span(return, 32) fn d_k(a: u64) -> u64 {
    return mpt_sl(bufaddr(d_ak), 32768, 32 * (a % DA), 32);
}

@span(return, 32) fn d_bal(a: u64) -> u64 {
    return mpt_sl(bufaddr(d_ab), 32768, 32 * (a % DA), 32);
}

@span(return, 32) fn d_code(a: u64) -> u64 {
    return mpt_sl(bufaddr(d_ac), 32768, 32 * (a % DA), 32);
}

@span(return, 32) fn d_cc(a: u64) -> u64 {
    return mpt_sl(bufaddr(d_acc), 32768, 32 * (a % DA), 32);
}

@span(return, 32) fn d_base(a: u64) -> u64 {
    return mpt_sl(bufaddr(d_abase), 32768, 32 * (a % DA), 32);
}

@span(return, 32) fn d_sr(a: u64) -> u64 {
    return mpt_sl(bufaddr(d_asr), 32768, 32 * (a % DA), 32);
}

@span(return, 32) fn d_skp(s: u64) -> u64 {
    return mpt_sl(bufaddr(d_sk), 8388608, 32 * (s % DS), 32);
}

@span(return, 32) fn d_svp(s: u64) -> u64 {
    return mpt_sl(bufaddr(d_sv), 8388608, 32 * (s % DS), 32);
}

@span(return, 32) fn b_skp(s: u64) -> u64 {
    return mpt_sl(bufaddr(b_sk), 8388608, 32 * (s % DS), 32);
}

@span(return, 32) fn b_svp(s: u64) -> u64 {
    return mpt_sl(bufaddr(b_sv), 8388608, 32 * (s % DS), 32);
}

@span(return, 32) fn b_akp(a: u64) -> u64 {
    return mpt_sl(bufaddr(b_ak), 32768, 32 * (a % DA), 32);
}

@span(dst, 32, src, 32) fn d_cp(dst: u64, src: u64) -> u64 {
    rlp_copy_from(dst, 32, 0, src, 32, 0, 32);
    return 0;
}

@span(p, 32) fn d_zero32(p: u64) -> u64 {
    pf_zero(p, 32);
    return 0;
}

@span(p, 32) fn d_isz(p: u64) -> u64 {
    if pf_lz(p) >= 32 {
        return 1;
    }
    return 0;
}

// 32 random bytes at p: the first lz zero.
@span(p, 32) fn d_rand(p: u64, lz: u64) -> u64 {
    let i = 0;
    while i < 32 fuel 32 {
        if i < lz {
            pf_w8(p, 32, i, 0);
        } else {
            pf_w8(p, 32, i, d_r() & 255);
        }
        i = i + 1;
    }
    return 0;
}

// A random nonzero value of random length.
@span(p, 32) fn d_rval(p: u64) -> u64 {
    let k = d_r() % 8;
    let lz = 0;
    if k < 3 {
        lz = 31;
    } else if k < 5 {
        lz = 24 + d_r() % 8;
    } else if k < 7 {
        lz = d_r() % 32;
    }
    d_rand(p, lz);
    if d_isz(p) == 1 {
        pf_w8(p, 32, 31, 1);
    }
    return 0;
}

// A key at p: the first l nibbles of base, the rest random.
@span(p, 32, base, 32) fn d_rkey(p: u64, base: u64, l: u64) -> u64 {
    d_rand(p, 0);
    let i = 0;
    while i < l && i < 64 fuel 64 {
        let b = pf_r8(base, 32, i / 2);
        let o = pf_r8(p, 32, i / 2);
        if i % 2 == 0 {
            pf_w8(p, 32, i / 2, (b & 240) | (o & 15));
        } else {
            pf_w8(p, 32, i / 2, (o & 240) | (b & 15));
        }
        i = i + 1;
    }
    return 0;
}

@total fn d_shape() -> u64 {
    let k = d_r() % 12;
    if k < 5 {
        return 0;
    }
    if k == 5 {
        return 1;
    }
    if k == 6 {
        return 3;
    }
    if k == 7 {
        return 20;
    }
    if k == 8 {
        return 44;
    }
    if k == 9 {
        return 58;
    }
    if k == 10 {
        return 62;
    }
    return 63;
}

// ---- the model ----

// The live entry of account a with key p (DNONE: none).
@span(p, 32) fn d_find(a: u64, p: u64) -> u64 {
    let e = d_ah[a % DA];
    let it = 0;
    while e != 0 && it < DS fuel 262144 {
        let s = e - 1;
        if pf_cmp(d_skp(s), p) == 1 {
            return s;
        }
        e = d_sn[s % DS];
        it = it + 1;
    }
    return DNONE;
}

// A new entry of account a with key p.
@span(p, 32) fn d_add(a: u64, p: u64) -> u64 {
    let s = d_ns;
    if s >= DS - 1 {
        return DNONE;
    }
    d_cp(d_skp(s), p);
    d_zero32(d_svp(s));
    d_sa[s] = a;
    d_sn[s] = d_ah[a % DA];
    d_ah[a % DA] = s + 1;
    d_ns = s + 1;
    return s;
}

// Write value p (zero: delete) to entry s, in the model and the engine.
@span(p, 32) fn d_write(s: u64, p: u64) -> u64 {
    let a = d_sa[s % DS];
    // the account's leaf (its storage root) changes only with a value
    let same = pf_cmp(d_svp(s), p);
    d_cp(d_svp(s), p);
    r3_slot_sp(r3_prod(0), d_k(a), d_skp(s), p);
    // XO: the external owner's storage makes no bucket records
    if d_xo == 0 || a != 0 {
        d_touch(1, a, d_skp(s));
    } else {
        d_xw = wadd(d_xw, 1);
    }
    if same != 1 {
        d_touch(0, a, d_k(a));
    }
    return 0;
}

@total fn d_put_acct(a: u64) -> u64 {
    r3_acct(r3_prod(0), d_k(a), d_an[a % DA], d_bal(a), d_code(a), d_cc(a));
    d_touch(0, a, d_k(a));
    return 0;
}

// ---- WRAP 1: a leaf's 8-bit close number comes round (store/r3.tl
// r3_heat, R3_H_HL) ----
//
// Ten groups of three slot leaves (in two accounts of the base, one with
// random keys, one with keys under a 20-nibble shared prefix) and, in the
// even groups, one account's leaf: group g is hot in close s = g + 1 (each
// leaf written twice, the two rounds apart in the block with random
// operations before, between and after them), then written again GAP
// closes later (once in even groups, twice in odd ones), GAP 255, 256,
// 257, 511 or 512 by g / 2, and the cycle repeats every GAP + 3 + g / 2
// closes. The random operations leave these accounts alone, so nothing
// else writes the leaves in between: at GAP 256 and 512 a leaf's close
// number in its header equals the close's again.
const DWG = 10;
var d_wrap: u64;            // WRAP
var d_hot: [u64; 1024];     // 1: an account the random operations leave alone
var d_wgs: [u64; 30];       // group g's slot entries, g * 3 + i
var d_wga: [u64; 10];       // group g's account (DNONE: none)
var d_wnh: u64;             // groups' hot closes
var d_wnr: u64;             // groups' closes GAP later

@total fn d_wgap(g: u64) -> u64 {
    let k = (g / 2) % 5;
    if k == 0 {
        return 255;
    }
    if k == 1 {
        return 256;
    }
    if k == 2 {
        return 257;
    }
    if k == 3 {
        return 511;
    }
    return 512;
}

// Group g's writes in block n: 2 hot, 1 GAP after a hot close, 0 none.
@total fn d_wev(g: u64, n: u64) -> u64 {
    let s = g + 1;
    if n < s {
        return 0;
    }
    let gap = d_wgap(g);
    let t = (n - s) % (gap + 3 + g / 2);
    if t == 0 {
        return 2;
    }
    if t == gap {
        return 1;
    }
    return 0;
}

// Round k (0, 1) of block n's writes to the groups' leaves.
@total fn d_wround(n: u64, k: u64) -> u64 {
    let g = 0;
    while g < DWG fuel 10 {
        let ev = d_wev(g, n);
        if ev == 2 || (ev == 1 && (k == 0 || g % 2 == 1)) {
            if k == 0 && ev == 2 {
                d_wnh = wadd(d_wnh, 1);
            } else if k == 0 {
                d_wnr = wadd(d_wnr, 1);
            }
            let i = 0;
            while i < 3 fuel 3 {
                d_rval(bufaddr(d_val));
                d_write(d_wgs[(g * 3 + i) % 30], bufaddr(d_val));
                i = i + 1;
            }
            let a = d_wga[g % 10];
            if a != DNONE {
                d_an[a % DA] = wadd(d_an[a % DA], 1);
                d_put_acct(a);
            }
        }
        g = g + 1;
    }
    return 0;
}

// A new account of the base the random operations leave alone (slot keys
// under an l-nibble shared prefix).
fn d_wacct(l: u64) -> u64 {
    let it = 0;
    while it < 16 fuel 16 {
        let a = d_new_acct();
        if a != DNONE {
            d_al[a % DA] = l;
            d_hot[a % DA] = 1;
            return a;
        }
        it = it + 1;
    }
    return DNONE;
}

// The groups' accounts and leaves, in the base (before b_freeze).
fn d_wsetup() -> u64 {
    let h0 = d_wacct(0);
    let h1 = d_wacct(20);
    if h0 == DNONE || h1 == DNONE {
        return 75;
    }
    let i = 0;
    while i < 30 fuel 30 {
        let a = h0;
        if i % 2 == 1 {
            a = h1;
        }
        let s = d_new_slot(a);
        if s == DNONE {
            return 75;
        }
        d_rval(d_svp(s));
        d_wgs[i] = s;
        i = i + 1;
    }
    // more slots around them, never written
    i = 0;
    while i < 80 fuel 80 {
        let a2 = h0;
        if i % 2 == 1 {
            a2 = h1;
        }
        let s2 = d_new_slot(a2);
        if s2 != DNONE {
            d_rval(d_svp(s2));
        }
        i = i + 1;
    }
    let g = 0;
    while g < DWG fuel 10 {
        d_wga[g] = DNONE;
        if g % 2 == 0 {
            d_wga[g] = d_wacct(0);
        }
        g = g + 1;
    }
    return 0;
}

// ---- r3's v2 bucket records against the model ----

var d_bkd: u64;               // BKD
var d_dead: [u64; 1024];      // 1: deleted since the start (r3 makes no more records for its storage)
var dt_st: [u64; 65536];      // this block's touched buckets: trie (0 accounts, 1 storage)
var dt_a: [u64; 65536];       //   the account (storage) 
var dt_b: [u64; 65536];       //   the bucket
@range(65536) var d_nt: u64;
var d_nbk: u64;               // records checked
var d_bkbadn: u64;            // records that differ from the model
var d_bkmiss: u64;            // touched buckets without a record
var d_brec: [u8; 296];
var d_bks: [u64; 32768];      // a bucket's model leaves (entry index; the account for the account trie)
var d_bkh: [u8; 32];

// The bucket of key p at depth d_bkd.
@span(p, 32) fn d_bkt(p: u64) -> u64 {
    if d_bkd < 1 || d_bkd > 3 {
        return 0;
    }
    return bswap(load64(p)) >> (64 - 4 * d_bkd);
}

@span(p, 32) fn d_touch(st: u64, a: u64, p: u64) -> u64 {
    if d_bkd == 0 {
        return 0;
    }
    let n = d_nt;
    if n >= 65535 {
        return 0;
    }
    dt_st[n] = st;
    dt_a[n] = a;
    dt_b[n] = d_bkt(p);
    d_nt = n + 1;
    return 0;
}

// The model's leaves of bucket b of trie (st, a): their count into d_bks.
@total fn d_bk_leaves(st: u64, a: u64, b: u64) -> u64 {
    let n = 0;
    if st == 0 {
        let x = 0;
        while x < d_na && x < DA fuel 1024 {
            if d_ae[x] == 1 && d_bkt(d_k(x)) == b && n < 32768 {
                d_bks[n] = x;
                n = n + 1;
            }
            x = x + 1;
        }
        return n;
    }
    let e = d_ah[a % DA];
    let it = 0;
    while e != 0 && it < DS fuel 262144 {
        let s = e - 1;
        if d_isz(d_svp(s)) == 0 && d_bkt(d_skp(s)) == b && n < 32768 {
            d_bks[n] = s;
            n = n + 1;
        }
        e = d_sn[s % DS];
        it = it + 1;
    }
    return n;
}

// Leaf j's key and its value at d_tmp[0 ..] (its length).
@span(return, 32) fn d_bk_key(st: u64, j: u64) -> u64 {
    if st == 0 {
        return d_k(d_bks[j % 32768]);
    }
    return d_skp(d_bks[j % 32768]);
}

@total fn d_bk_val(st: u64, j: u64) -> u64 {
    let x = d_bks[j % 32768];
    if st == 0 {
        return d_acct_rlp(x, d_sr(x), d_an[x % DA], d_bal(x), d_code(x), d_cc(x));
    }
    return rlp_put_uint_be_s(bufaddr(d_tmp), 4096, 0, d_svp(x), 32);
}

// Record at d_brec against the model: 1 when it agrees.
@total fn d_bk_ok() -> u64 {
    let rec = bufaddr(d_brec);
    let st = pf_r64(rec, 296, 0);
    let dd = pf_r64(rec, 296, 8);
    let b = pf_r64(rec, 296, 16);
    if dd != d_bkd || st > 1 {
        return 0;
    }
    let a = DA;
    if st == 1 {
        let x = 0;
        while x < d_na && x < DA fuel 1024 {
            if pf_cmp(d_k(x), mpt_sl(rec, 296, 24, 32)) == 1 {
                a = x;
            }
            x = x + 1;
        }
        if a == DA {
            return 0;
        }
    }
    let n = d_bk_leaves(st, a, b);
    let s = mpt_sl(rec, 296, 56, 80);
    let kind = pf_r8(s, 80, 64);
    if pf_r32(s, 80, 68) != n {
        return 0;
    }
    if n == 0 {
        if kind == 0 {
            return 1;
        }
        return 0;
    }
    if n == 1 {
        if kind != 1 || pf_cmp(mpt_sl(s, 80, 32, 32), d_bk_key(st, 0)) != 1 {
            return 0;
        }
        let vl = d_bk_val(st, 0);
        if vl > 152 || pf_r64(rec, 296, 136) != vl {
            return 0;
        }
        let i = 0;
        while i < vl && i < 152 fuel 152 {
            if pf_r8(rec, 296, 144 + i) != d_tmp[i] {
                return 0;
            }
            i = i + 1;
        }
        return 1;
    }
    if kind != 2 {
        return 0;
    }
    let lcp = 64;
    let j = 1;
    while j < n && j < 32768 fuel 32768 {
        let c = pf_lcpn(d_bk_key(st, 0), d_bk_key(st, j));
        if c < lcp {
            lcp = c;
        }
        j = j + 1;
    }
    if lcp >= 64 || pf_r8(s, 80, 65) != lcp || d_pcmp(mpt_sl(s, 80, 32, 32), d_bk_key(st, 0), lcp) != 1 {
        return 0;
    }
    // the branch at lcp: mpt_mem's root of the suffixes from it
    mm_reset();
    j = 0;
    while j < n && j < 32768 fuel 32768 {
        let vl2 = d_bk_val(st, j);
        if vl2 > 4096 {
            return 0;
        }
        d_nibs(d_bk_key(st, j));
        let kl = 64 - lcp;
        mm_put(mpt_sl(bufaddr(d_nib), 64, lcp, kl), kl, mpt_sl(bufaddr(d_tmp), 4096, 0, vl2), vl2);
        j = j + 1;
    }
    mm_root(bufaddr(d_bkh));
    if pf_cmp(bufaddr(d_bkh), mpt_sl(s, 80, 0, 32)) != 1 {
        return 0;
    }
    return 1;
}

// Every record of block bn checked, and every bucket the block touched
// covered: the number of problems.
@total fn d_check_bk(bn: R3Close) -> u64 {
    if d_bkd == 0 {
        d_nt = 0;
        return 0;
    }
    let nr = r3_bk_n(bn);
    if nr > 4096 {
        // gone or overflowed (none here): a problem
        d_nt = 0;
        return 1;
    }
    let bad = 0;
    let k = 0;
    while k < nr && k < 4096 fuel 4096 {
        r3_bk_get(bn, k, bufaddr(d_brec));
        d_nbk = wadd(d_nbk, 1);
        if d_bk_ok() == 0 {
            bad = wadd(bad, 1);
            d_bkbadn = wadd(d_bkbadn, 1);
        }
        k = k + 1;
    }
    // coverage
    let t = 0;
    while t < d_nt && t < 65536 fuel 65536 {
        let st = dt_st[t];
        let a = dt_a[t] % DA;
        let skip = 0;
        if st == 1 && d_dead[a] == 1 {
            skip = 1;
        }
        // regions (SPLIT): a split slot's buckets have no records (a
        // merge rebuilds them): skip only owners whose slot of this
        // bucket is in the producer's owner map (it only grows); the
        // records made must still be right
        if st == 1 && d_spl != 0 && skip == 0 && d_split_slot(a, dt_b[t]) == 1 {
            skip = 1;
        }
        if skip == 0 {
            let found = 0;
            let k2 = 0;
            while k2 < nr && k2 < 4096 && found == 0 fuel 4096 {
                r3_bk_get(bn, k2, bufaddr(d_brec));
                let rec = bufaddr(d_brec);
                if pf_r64(rec, 296, 0) == st && pf_r64(rec, 296, 16) == dt_b[t] {
                    if st == 0 || pf_cmp(mpt_sl(rec, 296, 24, 32), d_k(a)) == 1 {
                        found = 1;
                    }
                }
                k2 = k2 + 1;
            }
            if found == 0 {
                bad = wadd(bad, 1);
                d_bkmiss = wadd(d_bkmiss, 1);
            }
        }
        t = t + 1;
    }
    d_nt = 0;
    return bad;
}

// Wipe account a's storage in the model (the list emptied).
@total fn d_wipe(a: u64) -> u64 {
    let e = d_ah[a % DA];
    let it = 0;
    while e != 0 && it < DS fuel 262144 {
        let s = e - 1;
        d_zero32(d_svp(s));
        d_sdead[s % DS] = 1;
        e = d_sn[s % DS];
        it = it + 1;
    }
    d_ah[a % DA] = 0;
    return 0;
}

// A new account (key shape d_akl), not yet written anywhere.
@total fn d_new_acct() -> u64 {
    let a = d_na;
    if a >= DA - 1 {
        return DNONE;
    }
    let base = 0;
    if a > 0 {
        base = d_r() % a;
    }
    d_rkey(d_k(a), d_k(base), d_akl);
    let j = 0;
    while j < a && j < DA fuel 1024 {
        if pf_cmp(d_k(j), d_k(a)) == 1 {
            return DNONE;
        }
        j = j + 1;
    }
    d_na = a + 1;
    d_ae[a] = 1;
    d_an[a] = d_r() % 1000;
    d_rval(d_bal(a));
    d_rand(d_code(a), 0);
    d_zero32(d_cc(a));
    if d_r() % 4 == 0 {
        d_rand(d_cc(a), 0);
    }
    d_al[a] = d_shape();
    d_rand(d_base(a), 0);
    d_ah[a] = 0;
    return a;
}

// A new slot of account a with a random value: its entry.
@total fn d_new_slot(a: u64) -> u64 {
    d_rkey(bufaddr(d_key), d_base(a), d_al[a % DA]);
    let s = DNONE;
    if d_al[a % DA] >= 40 {
        s = d_find(a, bufaddr(d_key));
    }
    if s == DNONE {
        s = d_add(a, bufaddr(d_key));
    }
    return s;
}

// ---- the reference root (mpt_mem from scratch) ----

@span(k, 32) fn d_nibs(k: u64) -> u64 {
    let i = 0;
    while i < 64 fuel 64 {
        d_nib[i] = pf_nib(k, i);
        i = i + 1;
    }
    return 0;
}

fn d_ref_sroot(a: u64) -> u64 {
    mm_reset();
    let n = 0;
    let e = d_ah[a % DA];
    let it = 0;
    while e != 0 && it < DS fuel 262144 {
        let s = e - 1;
        if d_isz(d_svp(s)) == 0 {
            let w = rlp_put_uint_be_s(bufaddr(d_tmp), 4096, 0, d_svp(s), 32);
            d_nibs(d_skp(s));
            if w > 4096 {
                return 73;
            }
            mm_put(bufaddr(d_nib), 64, mpt_sl(bufaddr(d_tmp), 4096, 0, w), w);
            n = wadd(n, 1);
        }
        e = d_sn[s % DS];
        it = it + 1;
    }
    if n == 0 {
        d_cp(d_sr(a), bufaddr(d_eroot));
        return 0;
    }
    mm_root(d_sr(a));
    return 0;
}

// The account leaf of a (storage root sr) at d_tmp[1024 ..]: its length.
@span(sr, 32) fn d_acct_rlp(a: u64, sr: u64, nonce: Nonce, bal: u64, code: u64, cc: u64) -> u64 {
    let pay = 1024;
    let o = 0;
    o = rlp_put_u64_s(bufaddr(d_tmp), 4096, pay, nonce);
    o = o + rlp_put_uint_be_s(bufaddr(d_tmp), 4096, pay + o, bal, 32);
    pf_w8(bufaddr(d_tmp), 4096, pay + o, 0xa0);
    rlp_copy_from(bufaddr(d_tmp), 4096, pay + o + 1, sr, 32, 0, 32);
    o = o + 33;
    pf_w8(bufaddr(d_tmp), 4096, pay + o, 0xa0);
    rlp_copy_from(bufaddr(d_tmp), 4096, pay + o + 1, code, 32, 0, 32);
    o = o + 33;
    if d_isz(cc) == 0 {
        pf_w8(bufaddr(d_tmp), 4096, pay + o, 0xa1);
        pf_w8(bufaddr(d_tmp), 4096, pay + o + 1, 0);
        rlp_copy_from(bufaddr(d_tmp), 4096, pay + o + 2, cc, 32, 0, 32);
        o = o + 34;
    }
    if o > 400 {
        return 0;
    }
    let ol = o;
    return mpt_wrap_s(bufaddr(d_tmp), 4096, 0, mpt_sl(bufaddr(d_tmp), 4096, pay, ol), ol);
}

@span(out, 32) fn d_ref_root(out: u64) -> u64 {
    let a = 0;
    while a < d_na && a < DA fuel 1024 {
        if d_ae[a] == 1 {
            d_ref_sroot(a);
        }
        a = a + 1;
    }
    mm_reset();
    let n = 0;
    a = 0;
    while a < d_na && a < DA fuel 1024 {
        if d_ae[a] == 1 {
            let w = d_acct_rlp(a, d_sr(a), d_an[a], d_bal(a), d_code(a), d_cc(a));
            if w > 4096 {
                return 73;
            }
            d_nibs(d_k(a));
            mm_put(bufaddr(d_nib), 64, mpt_sl(bufaddr(d_tmp), 4096, 0, w), w);
            n = wadd(n, 1);
        }
        a = a + 1;
    }
    if n == 0 {
        d_cp(out, bufaddr(d_eroot));
        return 0;
    }
    mm_root(out);
    return 0;
}

// ---- the base and the provider ----

// Order of slot entries i, j of the base: 0 i < j, 1 equal, 2 greater.
@total fn b_cmp(i: u64, j: u64) -> u64 {
    let ai = b_sa[i % DS];
    let aj = b_sa[j % DS];
    if ai < aj {
        return 0;
    }
    if ai > aj {
        return 2;
    }
    return pf_cmp(b_skp(i), b_skp(j));
}

// Bottom-up merge sort of b_ord[0 .. n) by b_cmp.
@total fn b_sort(n: u64) -> u64 {
    if n > DS {
        return 0;
    }
    let w = 1;
    let it = 0;
    while w < n && it < 64 fuel 64 {
        it = it + 1;
        let lo = 0;
        let it2 = 0;
        while lo < n && lo < DS && it2 < DS fuel 262144 {
            it2 = it2 + 1;
            let mid = lo + w;
            if mid > n {
                mid = n;
            }
            let hi = mid + w;
            if hi > n || hi < mid {
                hi = n;
            }
            let i = lo;
            let j = mid;
            let k = lo;
            while k < hi && k < DS fuel 262144 {
                let takei = 0;
                if i < mid && i < DS {
                    if j >= hi || j >= DS {
                        takei = 1;
                    } else if b_cmp(b_ord[i], b_ord[j]) != 2 {
                        takei = 1;
                    }
                }
                if takei == 1 && i < DS {
                    b_tmp[k] = b_ord[i];
                    i = i + 1;
                } else if j < DS {
                    b_tmp[k] = b_ord[j];
                    j = j + 1;
                }
                k = k + 1;
            }
            lo = hi;
            if hi == n {
                lo = n;
            }
        }
        let c = 0;
        while c < n && c < DS fuel 262144 {
            b_ord[c] = b_tmp[c];
            c = c + 1;
        }
        w = w * 2;
    }
    return 0;
}

// Accounts by key (insertion sort: at most DA).
@total fn b_asort() -> u64 {
    let n = 0;
    let a = 0;
    while a < b_na && a < DA fuel 1024 {
        if b_ae[a] == 1 && n < DA {
            b_aord[n] = a;
            n = n + 1;
        }
        a = a + 1;
    }
    let i = 1;
    while i < n && i < DA fuel 1024 {
        let x = b_aord[i];
        let j = i;
        while j > 0 && j < DA && pf_cmp(b_akp(b_aord[j - 1]), b_akp(x)) == 2 fuel 1024 {
            b_aord[j] = b_aord[j - 1];
            j = j - 1;
        }
        if j < DA {
            b_aord[j] = x;
        }
        i = i + 1;
    }
    b_nao = n;
    return 0;
}

// Freeze the model as the base: copies, storage roots, account values,
// sorted orders.
fn b_freeze() -> u64 {
    rlp_copy_from(bufaddr(b_ak), 32768, 0, bufaddr(d_ak), 32768, 0, 32768);
    rlp_copy_from(bufaddr(b_sk), 8388608, 0, bufaddr(d_sk), 8388608, 0, 8388608);
    rlp_copy_from(bufaddr(b_sv), 8388608, 0, bufaddr(d_sv), 8388608, 0, 8388608);
    b_na = d_na;
    b_ns = d_ns;
    let a = 0;
    while a < DA fuel 1024 {
        b_ae[a] = d_ae[a];
        a = a + 1;
    }
    let s = 0;
    let n = 0;
    while s < d_ns && s < DS fuel 262144 {
        b_sa[s] = d_sa[s];
        if d_isz(d_svp(s)) == 0 && d_ae[d_sa[s] % DA] == 1 && n < DS {
            b_ord[n] = s;
            n = n + 1;
        }
        s = s + 1;
    }
    b_sort(n);
    a = 0;
    while a < DA fuel 1024 {
        b_lo[a] = 0;
        b_hi[a] = 0;
        a = a + 1;
    }
    let i = 0;
    while i < n && i < DS fuel 262144 {
        let x = b_sa[b_ord[i] % DS] % DA;
        if b_hi[x] == 0 {
            b_lo[x] = i;
        }
        b_hi[x] = i + 1;
        i = i + 1;
    }
    a = 0;
    while a < d_na && a < DA fuel 1024 {
        if d_ae[a] == 1 {
            d_ref_sroot(a);
            let w = d_acct_rlp(a, d_sr(a), d_an[a], d_bal(a), d_code(a), d_cc(a));
            if w > 192 {
                return 70;
            }
            rlp_copy_from(bufaddr(b_av), 196608, 192 * a, bufaddr(d_tmp), 4096, 0, w);
            b_avl[a] = w;
        }
        a = a + 1;
    }
    b_asort();
    return 0;
}

// Compare the first d nibbles of keys a and b: 0 less, 1 equal, 2 greater.
@span(a, 32, b, 32) fn d_pcmp(a: u64, b: u64, d: u64) -> u64 {
    let i = 0;
    while i < d && i < 64 fuel 64 {
        let x = pf_nib(a, i);
        let y = pf_nib(b, i);
        if x < y {
            return 0;
        }
        if x > y {
            return 2;
        }
        i = i + 1;
    }
    return 1;
}

// The trie's entries under the prefix: the range [r_lo, r_hi) of its order
// (owner 0: the accounts), r_t the trie (DA: accounts, else the account).
var r_lo: u64;
var r_hi: u64;
var r_t: u64;

// The key of position i of trie t's order.
@span(return, 32) fn r_key(t: u64, i: u64) -> u64 {
    if t == DA {
        return b_akp(b_aord[i % DA]);
    }
    return b_skp(b_ord[i % DS]);
}

@span(owner, 32, key, 32) fn r_range(st: u64, owner: u64, key: u64, d: u64) -> u64 {
    let lo = 0;
    let hi = 0;
    r_t = DA;
    if st == 0 {
        hi = b_nao;
    } else {
        let a = 0;
        let found = DA;
        while a < b_na && a < DA fuel 1024 {
            if b_ae[a] == 1 && pf_cmp(b_akp(a), owner) == 1 {
                found = a;
            }
            a = a + 1;
        }
        if found == DA {
            r_lo = 0;
            r_hi = 0;
            return 0;
        }
        r_t = found;
        lo = b_lo[found];
        hi = b_hi[found];
    }
    // lower bound: first with prefix >= key's
    let l = lo;
    let h = hi;
    let it = 0;
    while l < h && it < 64 fuel 64 {
        let m = wadd(l, wsub(h, l) / 2);
        if d_pcmp(r_key(r_t, m), key, d) == 0 {
            l = wadd(m, 1);
        } else {
            h = m;
        }
        it = it + 1;
    }
    let first = l;
    h = hi;
    it = 0;
    while l < h && it < 64 fuel 64 {
        let m2 = wadd(l, wsub(h, l) / 2);
        if d_pcmp(r_key(r_t, m2), key, d) != 2 {
            l = wadd(m2, 1);
        } else {
            h = m2;
        }
        it = it + 1;
    }
    r_lo = first;
    r_hi = l;
    return 0;
}

// Leaf value of position i into buf[off ..] (cap bytes): its length.
@span(buf, cap) fn r_val(buf: u64, cap: u64, off: Off, i: u64) -> u64 {
    if r_t == DA {
        let a = b_aord[i % DA] % DA;
        let n = b_avl[a];
        if n > 192 {
            return 0;
        }
        rlp_copy_from(buf, cap, off, bufaddr(b_av), 196608, 192 * a, n);
        return n;
    }
    let w = rlp_put_uint_be_s(bufaddr(d_tmp), 4096, 2048, b_svp(b_ord[i % DS]), 32);
    rlp_copy_from(buf, cap, off, bufaddr(d_tmp), 4096, 2048, w);
    return w;
}

// XO: r3 never asks about the external owner's storage trie (counted in
// the model's shared page, from any worker: the run fails on any).
@span(owner, 32) fn d_xask(st: u64, owner: u64) -> u64 {
    if d_xo != 0 && st == 1 && pf_cmp(owner, d_k(0)) == 1 {
        return r3xm_ask();
    }
    return 0;
}

@span(owner, 32, key, 32, out, 288) fn r3p_sum(st: u64, owner: u64, key: u64, d: u64, out: u64) -> u64 {
    d_xask(st, owner);
    d_calls = wadd(d_calls, 1);
    r_range(st, owner, key, d);
    let lo = r_lo;
    let hi = r_hi;
    if hi <= lo {
        return R3Sum.Empty;
    }
    if hi - lo == 1 {
        rlp_copy_from(out, 288, 0, r_key(r_t, lo), 32, 0, 32);
        let vl = r_val(out, 288, 96, lo);
        pf_w64(out, 288, 88, vl);
        return R3Sum.Leaf;
    }
    let b = pf_lcpn(r_key(r_t, lo), r_key(r_t, hi - 1));
    let pick = 0;
    if d_leaves == 2 {
        pick = 1;
    } else if d_leaves == 1 && (pf_r8(key, 32, 31) + d) % 3 == 0 {
        pick = 1;
    }
    if b >= 48 {
        pick = 1;
    }
    if pick == 1 && hi - lo <= R3_LVCAP {
        return R3Sum.Leaves;
    }
    if b >= 64 {
        return R3Sum.Leaves;
    }
    // the branch at depth b: mpt_mem's root over the suffixes from b
    mm_reset();
    let i = lo;
    while i < hi && i < DS fuel 262144 {
        d_nibs(r_key(r_t, i));
        let vl2 = r_val(bufaddr(d_tmp), 4096, 0, i);
        let kl = 64 - b;
        if vl2 > 4096 {
            return R3Sum.Leaves;
        }
        mm_put(mpt_sl(bufaddr(d_nib), 64, b, kl), kl, mpt_sl(bufaddr(d_tmp), 4096, 0, vl2), vl2);
        i = i + 1;
    }
    rlp_copy_from(out, 288, 0, r_key(r_t, lo), 32, 0, 32);
    pf_w64(out, 288, 32, b);
    pf_w64(out, 288, 40, 33);
    pf_w8(out, 288, 48, 0xa0);
    mm_root(mpt_sl(out, 288, 49, 32));
    return R3Sum.Node;
}

// The v2 bucket depth of every trie (BKD), and a bucket's leaves at the
// base.
@span(owner, 32) fn r3p_depth(st: u64, owner: u64) -> u64 {
    d_xask(st, owner);
    return d_bkd;
}

@span(owner, 32, key, 32) fn r3p_cnt(st: u64, owner: u64, key: u64, d: u64) -> u64 {
    d_xask(st, owner);
    r_range(st, owner, key, d);
    return wsub(r_hi, r_lo);
}

@span(owner, 32, key, 32, buf, 917504) fn r3p_leaves(st: u64, owner: u64, key: u64, d: u64, buf: u64, cap: u64) -> u64 {
    d_xask(st, owner);
    r_range(st, owner, key, d);
    let lo = r_lo;
    let hi = r_hi;
    if hi <= lo || hi - lo > cap || cap > R3_LVCAP {
        return 0;
    }
    let i = lo;
    let n = 0;
    while i < hi && n < R3_LVCAP fuel 4096 {
        let e = R3_LE * n;
        rlp_copy_from(buf, 917504, e, r_key(r_t, i), 32, 0, 32);
        let vl = r_val(buf, 917504, e + 40, i);
        pf_w64(buf, 917504, e + 32, vl);
        n = n + 1;
        i = i + 1;
    }
    return n;
}

// ---- the storage roots r3 exports (r3_sroot_n / r3_sroot_get) ----

var d_so: [u8; 32];
var d_sroot: [u8; 32];
var d_nsr: u64;           // records checked

// Every storage-root record of block bn against the model (d_ref_root just
// computed the storage roots of the existing accounts): 0, or the number of
// records that differ.
@total fn d_check_sroots(bn: R3Close) -> u64 {
    let n = r3_sroot_n(bn);
    if n > 1048576 {
        return 1;
    }
    let bad = 0;
    let k = 0;
    while k < n && k < 1048576 fuel 1048576 {
        let ex = r3_sroot_get(bn, k, bufaddr(d_so), bufaddr(d_sroot));
        let a = 0;
        let found = DA;
        while a < d_na && a < DA fuel 1024 {
            if pf_cmp(d_k(a), bufaddr(d_so)) == 1 {
                found = a;
            }
            a = a + 1;
        }
        if found == DA || ex > 1 || ex != d_ae[found % DA] {
            bad = wadd(bad, 1);
        } else if ex == 1 && pf_cmp(bufaddr(d_sroot), d_sr(found)) != 1 {
            bad = wadd(bad, 1);
        }
        d_nsr = wadd(d_nsr, 1);
        k = k + 1;
    }
    return bad;
}

// ---- the run ----

// ---- HINT: reveal-only hints (store/r3.tl r3_hint) ----
var d_hint: u64;           // HINT
var d_pass: u64;           // PASS
var d_hrng: u64;           // their own random stream
var d_hk: [u8; 32];
var d_ho: [u8; 32];
var d_nhint: u64;          // hints sent
var d_hdel: [u64; 8];      // a deleted account's slot entries hinted

fn d_hr() -> u64 {
    let x = d_hrng;
    x = x ^ (x << 13);
    x = x ^ (x >> 7);
    x = x ^ (x << 17);
    d_hrng = x;
    return x;
}

@span(p, 32) fn d_hrand(p: u64) -> u64 {
    let i = 0;
    while i < 32 fuel 32 {
        pf_w8(p, 32, i, d_hr() & 255);
        i = i + 1;
    }
    return 0;
}

@span(owner, 32, key, 32) fn d_hsend(st: u64, owner: u64, key: u64) -> u64 {
    d_nhint = wadd(d_nhint, 1);
    return r3_hint(r3_prod(0), st, owner, key);
}

// One hint of a random kind.
fn d_hint_one() -> u64 {
    let k = d_hr() % 8;
    let a = 0;
    if d_na > 0 {
        a = d_hr() % d_na;
    }
    let s = DNONE;
    if d_ns > 0 {
        s = d_hr() % d_ns;
    }
    let hk = bufaddr(d_hk);
    let ho = bufaddr(d_ho);
    if k == 0 && d_na > 0 {
        // an account: live, deleted or re-created
        return d_hsend(0, d_k(a), d_k(a));
    }
    if k == 1 {
        // an account never made
        d_hrand(hk);
        return d_hsend(0, hk, hk);
    }
    if (k == 2 || k == 3) && s != DNONE {
        // a slot key: live, deleted, or of a wiped trie
        return d_hsend(1, d_k(d_sa[s % DS]), d_skp(s));
    }
    if k == 4 && d_na > 0 {
        // a key never written under a live (or deleted) owner
        d_hrand(hk);
        return d_hsend(1, d_k(a), hk);
    }
    if k == 5 {
        // under an owner with no account
        d_hrand(ho);
        d_hrand(hk);
        return d_hsend(1, ho, hk);
    }
    if k == 6 && s != DNONE {
        // a slot key one nibble off a live one
        d_cp(hk, d_skp(s));
        pf_w8(hk, 32, 31, pf_r8(hk, 32, 31) ^ (1 + d_hr() % 15));
        return d_hsend(1, d_k(d_sa[s % DS]), hk);
    }
    if k == 7 && d_na > 0 {
        d_cp(hk, d_k(a));
        pf_w8(hk, 32, 31, pf_r8(hk, 32, 31) ^ (16 * (1 + d_hr() % 15)));
        return d_hsend(0, hk, hk);
    }
    return 0;
}

// Account a's key and up to 8 of its slot entries' keys (d_hdel, n of
// them) hinted.
fn d_hint_acct(a: u64, n: u64) -> u64 {
    d_hsend(0, d_k(a), d_k(a));
    let i = 0;
    while i < n && i < 8 fuel 8 {
        d_hsend(1, d_k(a), d_skp(d_hdel[i]));
        i = i + 1;
    }
    return 0;
}

// One random operation of a block, in the model and the engine.
var d_mask: u64;           // argument 9: the operations allowed (bits, below; 0: all)

@total fn d_allowed(k: u64) -> u64 {
    if d_mask == 0 {
        return 1;
    }
    let bit = 32;
    if k >= 97 {
        bit = 8;
    } else if k < 50 {
        bit = 1;
    } else if k < 80 {
        bit = 2;
    } else if k < 92 {
        bit = 4;
    } else {
        bit = 16;
    }
    if (d_mask & bit) != 0 {
        return 1;
    }
    return 0;
}

// XO: a write of the external owner's storage (account 0): an entry of
// it overwritten, written its own value or deleted, or a new slot.
@total fn d_xop() -> u64 {
    let x = d_r() % 10;
    if x < 6 && d_ns > 0 {
        let s = d_r() % d_ns;
        if d_sa[s % DS] == 0 && d_sdead[s % DS] == 0 {
            let y = d_r() % 8;
            if y == 0 {
                d_zero32(bufaddr(d_val));
            } else if y == 1 {
                d_cp(bufaddr(d_val), d_svp(s));
            } else {
                d_rval(bufaddr(d_val));
            }
            d_write(s, bufaddr(d_val));
            return 0;
        }
    }
    let s2 = d_new_slot(0);
    if s2 != DNONE {
        d_rval(bufaddr(d_val));
        d_write(s2, bufaddr(d_val));
    }
    return 0;
}

// XO: the external owner deleted (r3_delacct: the seam's r3x_wipe), then
// re-created at once with w new slots when re > 0.
@total fn d_xdelete(re: u64, w: u64) -> u64 {
    if d_ae[0] == 0 {
        return 0;
    }
    r3_delacct(r3_prod(0), d_k(0));
    d_xdel = wadd(d_xdel, 1);
    d_dead[0] = 1;
    d_touch(0, 0, d_k(0));
    d_wipe(0);
    d_ae[0] = 0;
    if re > 0 {
        d_ae[0] = 1;
        d_put_acct(0);
        let j = 0;
        while j < w && j < 64 fuel 64 {
            d_xop();
            j = j + 1;
        }
    }
    return 0;
}

// XO: the run's planned deletes of the owner in block n of nb (seed s).
@total fn d_xevent(n: u64, nb: u64, s: u64) -> u64 {
    if (s & 1) == 0 || nb < 6 {
        return 0;
    }
    if n == nb / 3 {
        return d_xdelete(1, 3 + d_r() % 20);
    }
    if n == nb / 2 {
        return d_xdelete(0, 0);
    }
    if n == wadd(nb / 2, 1) && d_ae[0] == 0 {
        // re-created without writes: the empty root until an XROOT
        d_ae[0] = 1;
        d_an[0] = 0;
        d_rval(d_bal(0));
        d_put_acct(0);
        return 0;
    }
    if (s & 3) == 3 && n == wmul(nb / 3, 2) {
        return d_xdelete(1, 0);
    }
    return 0;
}

@total fn d_op() -> u64 {
    if d_xo != 0 && d_ae[0] == 1 && d_r() % 100 < 40 {
        return d_xop();
    }
    let k = d_r() % 100;
    if d_allowed(k) == 0 && d_na > 0 {
        return 0;
    }
    if d_na == 0 || k >= 97 {
        let a = d_new_acct();
        if a != DNONE {
            d_put_acct(a);
            let m = d_r() % 4;
            let j = 0;
            while j < m fuel 4 {
                let s = d_new_slot(a);
                if s != DNONE {
                    d_rval(bufaddr(d_val));
                    d_write(s, bufaddr(d_val));
                }
                j = j + 1;
            }
        }
        return 0;
    }
    let a2 = d_r() % d_na;
    if d_hotp > 0 && d_r() % 100 < d_hotp {
        a2 = d_r() % d_na % 8;
    }
    if d_hot[a2 % DA] == 1 {
        return 0;
    }
    if d_ae[a2 % DA] == 0 {
        // re-create a deleted account (empty storage)
        if k < 10 {
            d_ae[a2 % DA] = 1;
            d_an[a2 % DA] = 0;
            d_rval(d_bal(a2));
            d_put_acct(a2);
        }
        return 0;
    }
    if k < 50 && d_ns > 0 {
        // an existing entry of a live account: overwrite, same value, or delete
        let s2 = d_r() % d_ns;
        if d_hotp > 0 && d_r() % 100 < d_hotp {
            s2 = d_r() % d_ns % 256;
        }
        if d_ae[d_sa[s2 % DS] % DA] == 0 || d_sdead[s2 % DS] == 1 || d_hot[d_sa[s2 % DS] % DA] == 1 {
            return 0;
        }
        let x = d_r() % 8;
        if x == 0 {
            d_zero32(bufaddr(d_val));
        } else if x == 1 {
            d_cp(bufaddr(d_val), d_svp(s2));
        } else {
            d_rval(bufaddr(d_val));
        }
        d_write(s2, bufaddr(d_val));
        return 0;
    }
    if k < 80 {
        let s3 = d_new_slot(a2);
        if s3 != DNONE {
            d_rval(bufaddr(d_val));
            d_write(s3, bufaddr(d_val));
        }
        return 0;
    }
    if k < 92 {
        d_an[a2 % DA] = wadd(d_an[a2 % DA], 1);
        if d_r() % 2 == 0 {
            d_rval(d_bal(a2));
        }
        if d_r() % 5 == 0 {
            d_zero32(d_cc(a2));
            if d_r() % 2 == 0 {
                d_rand(d_cc(a2), 0);
            }
        }
        d_put_acct(a2);
        return 0;
    }
    // delete (sometimes re-create at once, with new storage); XO: the
    // external owner only by d_xevent
    if d_xo != 0 && a2 == 0 {
        return 0;
    }
    r3_delacct(r3_prod(0), d_k(a2));
    // HINT: the destroyed keys hinted right after the DEL
    let nh = 0;
    if d_hint != 0 {
        let e = d_ah[a2 % DA];
        while e != 0 && nh < 8 fuel 8 {
            d_hdel[nh] = e - 1;
            nh = nh + 1;
            e = d_sn[(e - 1) % DS];
        }
        d_hint_acct(a2, nh);
    }
    d_dead[a2 % DA] = 1;
    d_touch(0, a2, d_k(a2));
    d_wipe(a2);
    d_ae[a2 % DA] = 0;
    if k < 95 {
        d_ae[a2 % DA] = 1;
        d_put_acct(a2);
        if d_hint != 0 {
            // and again in the re-created account's empty trie
            d_hint_acct(a2, nh);
        }
        let s4 = d_new_slot(a2);
        if s4 != DNONE {
            d_rval(bufaddr(d_val));
            d_write(s4, bufaddr(d_val));
        }
    }
    return 0;
}

// The base: na accounts, storage of mixed sizes (one large).
@total fn d_base_state(na: u64) -> u64 {
    let i = 0;
    let it = 0;
    while i < na && i < DA - 8 && it < 1024 fuel 1024 {
        it = it + 1;
        let a = d_new_acct() % DA;
        if a != DNONE % DA {
            let m = d_r() % 8;
            if d_r() % 4 == 0 {
                m = d_r() % 200;
            }
            if i == 0 {
                m = 20000;
                if d_wrap != 0 {
                    m = 300;
                }
                d_al[a] = 0;
            }
            if i == 1 {
                m = 3000;
                if d_wrap != 0 {
                    m = 100;
                }
                d_al[a] = 1;
            }
            if d_al[a] >= 40 && m > 300 {
                m = 300;
            }
            let j = 0;
            while j < m && j < 20000 fuel 20000 {
                let s = d_new_slot(a);
                if s != DNONE {
                    d_rval(d_svp(s));
                }
                j = j + 1;
            }
        }
        i = i + 1;
    }
    return 0;
}

// ---- proofs (PF 1: store/r3.tl r3_pf_*) ----
// After each root, a batch of proofs: accounts (existing, deleted, a key
// one nibble off an existing one, a random key) and slots of a few
// existing accounts (live, deleted, near misses, random), each against
// mpt_mem's nodes on the same key's path in the model's trie from scratch
// (as node/rpc_proof_full.tl's pf_walk reads them), byte for byte, with
// the root node's hash and the leaf's value.
var d_pf: u64;             // PF
var d_pfn: u64;            // proofs checked
var d_pfbad: u64;          // proofs that differ
var d_pf1: u64;            // storage tries of one leaf proven
var d_pfm: u64;            // proofs whose answer had no room (asked again)
var d_pfsp: u64;           // proofs of a storage trie with a split slot (r3_pf_get 1, r3_pf_split: the tries answer)
var d_pfr: [u8; 65536];    // r3's answer
var d_pfw: [u8; 65536];    // mpt_mem's walk
var d_pfk: [u8; 8192];     // the batch's keys
var d_pfa: [u64; 256];     // each one's account (DNONE: no account)
var d_pfs: [u64; 256];     // its trie: 0 accounts, 1 the account's storage
@range(256) var d_pfq: u64;
var d_pfz: [u8; 32];

// mpt_mem's nodes on key32's path in the trie at node n into d_pfw, laid
// out as r3_pf_get's (the count, then each node's length and bytes).
@span(key32, 32) fn d_pf_walk(n: u64, key32: u64) -> u64 {
    d_nibs(key32);
    let o = 8;
    let cnt = 0;
    let d = 0;
    let it = 0;
    while n != 0 && it < 130 fuel 130 {
        it = it + 1;
        if mm_bound(n) > 4096 {
            pf_w64(bufaddr(d_pfw), 65536, 0, 131); // no walk: d_pf_same answers 0
            return 0;
        }
        let el = mm_enc(n, bufaddr(d_tmp), 4096);
        if el > 640 || o > 65536 - 656 {
            pf_w64(bufaddr(d_pfw), 65536, 0, 131); // no walk: d_pf_same answers 0
            return 0;
        }
        pf_w64(bufaddr(d_pfw), 65536, o, el);
        rlp_copy_from(bufaddr(d_pfw), 65536, o + 8, bufaddr(d_tmp), 4096, 0, el);
        o = o + 8 + ((el + 7) & 18446744073709551608);
        cnt = wadd(cnt, 1);
        let t = mm_w(n, 0);
        if t == MmKind.Branch {
            if d >= 64 {
                break;
            }
            n = mm_w(n, MM_CH + d_nib[d]);
            d = d + 1;
        } else if t == MmKind.Ext {
            let pl = mm_w(n, MM_PL);
            if d > 64 || pl > 64 - d {
                break;
            }
            let pa = mm_at(mm_w(n, MM_PA), pl);
            let j = 0;
            let same = 1;
            while j < pl && j < 64 fuel 64 {
                let q = wadd(d, j);
                if q >= 64 || load8(pa + j) != d_nib[q] {
                    same = 0;
                }
                j = j + 1;
            }
            if same == 0 {
                break;
            }
            d = d + pl;
            n = mm_w(n, MM_XC);
        } else {
            break;
        }
    }
    pf_w64(bufaddr(d_pfw), 65536, 0, cnt);
    return o;
}

// 1 when r3's answer d_pfr has the walk's nodes, byte for byte.
@total fn d_pf_same() -> u64 {
    let n = pf_r64(bufaddr(d_pfr), 65536, 0);
    if n != pf_r64(bufaddr(d_pfw), 65536, 0) || n > 130 {
        return 0;
    }
    let o = 8;
    let k = 0;
    while k < n && k < 130 fuel 130 {
        if o > 65536 - 656 {
            return 0;
        }
        let l = pf_r64(bufaddr(d_pfr), 65536, o);
        if l != pf_r64(bufaddr(d_pfw), 65536, o) || l == 0 || l > 640 {
            return 0;
        }
        let j = 0;
        while j < l && j < 640 fuel 640 {
            if pf_r8(bufaddr(d_pfr), 65536, o + 8 + j) != pf_r8(bufaddr(d_pfw), 65536, o + 8 + j) {
                return 0;
            }
            j = j + 1;
        }
        o = o + 8 + ((l + 7) & 18446744073709551608);
        k = k + 1;
    }
    return 1;
}

@span(return, 32) fn d_pfkp(i: u64) -> u64 {
    return mpt_sl(bufaddr(d_pfk), 8192, 32 * (i % 256), 32);
}

// Request q: key p of account a's storage (st 1) or the account trie (st 0).
@span(p, 32) fn d_pf_req(st: u64, a: u64, p: u64) -> u64 {
    let q = d_pfq;
    if q >= 255 {
        return 0;
    }
    d_cp(d_pfkp(q), p);
    d_pfa[q] = a;
    d_pfs[q] = st;
    if st == 0 {
        r3_pf_add(0, bufaddr(d_pfz), p);
    } else {
        r3_pf_add(1, d_k(a), p);
    }
    d_pfq = q + 1;
    return 0;
}

// Request q's answer against the model's trie, built in mm (its root
// node mm_root_node, its root want32): the nodes, the root and the value.
@span(want32, 32) fn d_pf_one(q: u64, want32: u64) -> u64 {
    let rc = r3_pf_get(q, bufaddr(d_pfr), 65536);
    if rc == 2 {
        d_pfm = wadd(d_pfm, 1);
        return 0;
    }
    if rc == 1 && r3_pf_split(q) == 1 {
        d_pfsp = wadd(d_pfsp, 1);
        return 0;
    }
    d_pfn = wadd(d_pfn, 1);
    let bad = 0;
    if rc != 0 {
        bad = 1;
    } else {
        d_pf_walk(mm_root_node, d_pfkp(q));
        if d_pf_same() == 0 || pf_cmp(bufaddr(r3_pf_rh), want32) != 1 {
            bad = 1;
        }
        // the value: the account's leaf, or the slot's RLP
        let a = d_pfa[q];
        if d_pfs[q] == 0 {
            // the account whose key it is (a near miss may be another's)
            a = DNONE;
            let j = 0;
            while j < d_na && j < DA fuel 1024 {
                if pf_cmp(d_k(j), d_pfkp(q)) == 1 {
                    a = j;
                }
                j = j + 1;
            }
        }
        let vl = 0;
        if a != DNONE && d_pfs[q] == 0 && d_ae[a % DA] == 1 {
            vl = d_acct_rlp(a, d_sr(a), d_an[a % DA], d_bal(a), d_code(a), d_cc(a));
        } else if a != DNONE && d_pfs[q] == 1 {
            let s = d_find(a, d_pfkp(q));
            if s != DNONE && d_isz(d_svp(s)) == 0 {
                vl = rlp_put_uint_be_s(bufaddr(d_tmp), 4096, 0, d_svp(s), 32);
            }
        }
        if vl != r3_pf_vl || vl > 192 {
            bad = 1;
        } else {
            let j = 0;
            while j < vl && j < 192 fuel 192 {
                if r3_pf_v[j] != pf_r8(bufaddr(d_tmp), 4096, j) {
                    bad = 1;
                }
                j = j + 1;
            }
        }
    }
    if bad == 1 {
        d_pfbad = wadd(d_pfbad, 1);
        if d_pfbad < 6 {
            put('X'); put(' '); put_num(q); put(' '); put_num(d_pfs[q]); put(' '); put_num(rc); put(' ');
            put_num(d_pf_same()); put(' '); put_num(pf_cmp(bufaddr(r3_pf_rh), want32)); put(' '); put_num(r3_pf_vl);
            put(' '); put_num(pf_r64(bufaddr(d_pfr), 65536, 0)); put(' '); put_num(pf_r64(bufaddr(d_pfw), 65536, 0));
            put(' '); put_num(d_pfa[q]); put(' '); put('y'); put_num(r3_pf_why);
            put(10);
            let o = 8;
            let k = 0;
            while k < 3 fuel 3 {
                let l = pf_r64(bufaddr(d_pfr), 65536, o);
                let l2 = pf_r64(bufaddr(d_pfw), 65536, o);
                put('r'); put_num(l); put(' '); put('w'); put_num(l2); put(10);
                if l > 640 { break; }
                o = wadd(wadd(o, 8), (l + 7) & 18446744073709551608);
                k = k + 1;
            }
            flush();
        }
    }
    return bad;
}

// A random account index (0 when there are none).
fn d_pick_a() -> u64 {
    let n = d_na;
    if n == 0 {
        return 0;
    }
    return d_r() % n;
}

// A batch of proofs right after root bn (read): 0, or a worker's error.
unitless d_proofs.bn "the DST's round counter, printed with a failure; not a chain height";
fn d_proofs(bn: u64) -> u64 {
    r3_pf_reset();
    d_pfq = 0;
    let t = 0;
    while t < 6 fuel 6 {
        let a = d_pick_a();
        d_pf_req(0, a, d_k(a));
        t = t + 1;
    }
    // absent: one nibble off an existing key (a deep miss), and random
    let a1 = d_pick_a();
    d_cp(bufaddr(d_key), d_k(a1));
    pf_w8(bufaddr(d_key), 32, 31, pf_r8(bufaddr(d_key), 32, 31) ^ 1);
    d_pf_req(0, DNONE, bufaddr(d_key));
    d_rand(bufaddr(d_key), 0);
    d_pf_req(0, DNONE, bufaddr(d_key));
    // storage of up to 4 existing accounts
    let u = 0;
    while u < 4 fuel 4 {
        let a = d_pick_a();
        if d_ae[a % DA] == 1 {
            let e = d_ah[a % DA];
            let k = 0;
            let it = 0;
            while e != 0 && k < 6 && it < DS fuel 262144 {
                let s = e - 1;
                if d_r() % 3 == 0 {
                    d_pf_req(1, a, d_skp(s));
                    k = k + 1;
                    if d_r() % 2 == 0 {
                        d_cp(bufaddr(d_key), d_skp(s));
                        pf_w8(bufaddr(d_key), 32, 31, pf_r8(bufaddr(d_key), 32, 31) ^ 16);
                        d_pf_req(1, a, bufaddr(d_key));
                    }
                }
                e = d_sn[s % DS];
                it = it + 1;
            }
            d_rand(bufaddr(d_key), 0);
            d_pf_req(1, a, bufaddr(d_key));
        }
        u = u + 1;
    }
    let e2 = r3_pf_run(r3_prod(0));
    if e2 != 0 {
        return e2;
    }
    // the account trie's proofs against the model's (its root: block bn's)
    d_ref_root(bufaddr(d_root));
    let q = 0;
    while q < d_pfq && q < 256 fuel 256 {
        if d_pfs[q] == 0 {
            d_pf_one(q, bufaddr(d_root));
        }
        q = q + 1;
    }
    // each storage trie's (built once for its run of requests)
    q = 0;
    let cur = DNONE;
    while q < d_pfq && q < 256 fuel 256 {
        if d_pfs[q] == 1 {
            let a2 = d_pfa[q];
            if a2 != cur {
                d_ref_sroot(a2);
                cur = a2;
                if mm_root_node != 0 && mm_w(mm_root_node, 0) == MmKind.Leaf {
                    d_pf1 = wadd(d_pf1, 1);
                }
            }
            d_pf_one(q, d_sr(a2));
        }
        q = q + 1;
    }
    return 0;
}

fn main() -> u64 {
    let seed = d_num(1, 1);
    let blocks = d_num(2, 20);
    let r = d_num(3, 0);
    let flush = d_num(4, 0);
    let canary = d_num(5, 0);
    let ops = d_num(6, 300);
    d_leaves = d_num(7, 1);
    let lag = d_num(8, 0);
    d_mask = d_num(9, 0);
    d_bkd = d_num(11, 0);
    if d_bkd > 3 {
        d_bkd = 3;
    }
    if argc() > 10 {
        r3_config_ahead(d_num(10, 5));
    }
    // argument 13 was WS (the write-set range runs, removed)
    if d_num(13, 0) != 0 {
        put_num(98);
        flush();
        return 2;
    }
    d_rng = rotl(seed, 23) ^ 88172645463325252 ^ seed;
    keccak_use_jit();
    mm_init();
    d_tmp[0] = 0x80;
    st_keccak256(bufaddr(d_tmp), 1, bufaddr(d_eroot));
    let ak = d_r() % 4;
    d_akl = 0;
    if ak == 1 {
        d_akl = 30;
    } else if ak == 2 {
        d_akl = 62;
    }
    d_wrap = d_num(14, 0);
    let rsk = d_num(15, 0);
    d_hotp = d_num(16, 0);
    d_evp = d_num(17, 0);
    d_evk = d_num(18, 1);
    d_evd = d_num(23, 0);
    d_evt = d_num(24, 0);
    d_dcan = canary;
    d_spl = d_num(19, 0);
    if d_spl > 2 {
        d_spl = 2;
    }
    r3_config_split(d_spl, 16);
    if d_evp != 0 && (lag != 0 || rsk != 0 || r == 0 || d_num(12, 0) != 0) {
        put_num(96);
        flush();
        return 2;
    }
    if d_evp != 0 {
        // shared before r3_start: the workers inherit the mapping
        d_snap = os_shm(D_SNB2, 0, R3S_HALT);
    }
    if rsk != 0 && lag != 0 {
        put_num(97);
        flush();
        return 2;
    }
    d_pf = d_num(20, 0);
    d_xo = d_num(26, 0);
    if d_xo != 0 && (d_pf != 0 || d_wrap != 0) {
        put_num(95);
        flush();
        return 2;
    }
    let nb = 40 + d_r() % 80;
    if d_wrap != 0 {
        nb = 8 + nb % 16;
    }
    d_base_state(nb);
    if d_wrap != 0 {
        if d_wsetup() != 0 { return 75; }
    }
    b_freeze();
    // CANARY 90 (this driver's): a restart keeps the old base, so the new
    // workers reveal written prefixes at their old content
    if canary != 90 && canary != 91 && canary != 92 && canary != 93 {
        r3_config(canary, 0);
    }
    r3_config_tail(d_num(21, 0), d_num(22, 0));
    // XO: account 0's storage in the model seam (its slots at the base),
    // its shared page mapped before r3_start; CANARY 93 its roots off by a
    // bit
    if d_xo != 0 {
        r3xm_open();
        r3xm_canary(canary);
        let xs = 0;
        while xs < d_ns && xs < DS fuel 262144 {
            if d_sa[xs] == 0 && d_sdead[xs] == 0 && d_isz(d_svp(xs)) == 0 {
                r3x_put(d_skp(xs), d_svp(xs));
            }
            xs = xs + 1;
        }
        r3_config_xown(2, d_k(0));
    }
    d_hint = d_num(25, 0);
    d_pass = d_num(27, 0);
    d_hrng = rotl(seed, 41) ^ 0x2545F4914F6CDD1D;
    if d_hint == 2 {
        r3_config_pf(1);
    }
    let inl = 0;
    if r == 0 {
        inl = 1;
        r = 1;
    }
    if r3_start(r, inl, flush) != 0 {
        put_num(99);
        flush();
        return 2;
    }
    if d_num(12, 0) == 1 {
        let wi = 0;
        while wi < 8 fuel 8 {
            r3_warm(r3_prod(0), d_k(wi * 37));
            wi = wi + 1;
        }
    }
    let bad = 0;
    let ok = 0;
    let first = DNONE;
    let total = 0;
    let bn = 1000;
    let n = 0;
    while n < blocks && n < 100000 fuel 100000 {
        if rsk != 0 && n > 0 && n % rsk == 0 {
            // a restart over the state now: the base frozen again, the
            // workers started over it with nothing resident
            r3_stop(r3_prod(0));
            if canary != 90 {
                b_freeze();
            }
            if r3_respawn(r, inl, flush) != 0 {
                put_num(99);
                flush();
                return 2;
            }
            d_nrs = wadd(d_nrs, 1);
        }
        let m = d_r() % (ops % 1000000 + 1);
        if n == 0 {
            m = 0;
        }
        let j = 0;
        let wk = 0;
        let xk = 0;
        if d_hint != 0 {
            // a block's start: a burst of hints, as disk3's prefetch sends
            let hb = d_hr() % 64;
            let hi = 0;
            while hi < hb fuel 64 {
                d_hint_one();
                hi = hi + 1;
            }
        }
        while j < m && j < 1000000 fuel 1000000 {
            if d_hint != 0 && d_hr() % 4 == 0 {
                d_hint_one();
            }
            if d_pass != 0 && j > 0 && j % d_pass == 0 {
                r3_pass(r3_prod(0), 1);
            }
            if d_xo != 0 && xk == 0 && j == m / 2 {
                d_xevent(n, blocks, seed);
                xk = 1;
            }
            // WRAP: the groups' two rounds at a third and two thirds
            if d_wrap != 0 && wk == 0 && j == m / 3 {
                d_wround(n, 0);
                wk = 1;
            }
            if d_wrap != 0 && wk == 1 && j == (2 * m) / 3 {
                d_wround(n, 1);
                wk = 2;
            }
            d_op();
            j = j + 1;
        }
        if d_xo != 0 && xk == 0 {
            d_xevent(n, blocks, seed);
        }
        if d_wrap != 0 && wk == 0 {
            d_wround(n, 0);
            wk = 1;
        }
        if d_wrap != 0 && wk == 1 {
            d_wround(n, 1);
        }
        total = wadd(total, m);
        r3_close(r3_prod(0), wadd(bn, n));
        d_ref_root(mpt_sl(bufaddr(d_exp), 2048, 32 * ((wadd(bn, n)) % 64), 32));
        let rd = n;
        if lag == 1 {
            if n == 0 {
                rd = DNONE;
            } else {
                rd = n - 1;
            }
        }
        if rd != DNONE {
            let e = r3_root(wadd(bn, rd), bufaddr(d_got));
            if e != 0 {
                r3_kill_all(r3_prod(0));
                d_print(seed, r, blocks, total, ok, wadd(bad, 1), n, e);
                return 3;
            }
            let sbad = 0;
            if lag == 0 {
                sbad = d_check_sroots(wadd(bn, rd));
                sbad = wadd(sbad, d_check_bk(wadd(bn, rd)));
            } else {
                d_nt = 0;
            }
            if sbad != 0 || pf_cmp(bufaddr(d_got), mpt_sl(bufaddr(d_exp), 2048, 32 * ((wadd(bn, rd)) % 64), 32)) != 1 {
                bad = wadd(bad, 1);
                if first == DNONE {
                    first = rd;
                }
            } else {
                ok = wadd(ok, 1);
            }
            // proofs right after the root (the rings end at its close)
            if d_pf != 0 && lag == 0 {
                let ep = d_proofs(wadd(bn, rd));
                if ep != 0 {
                    r3_kill_all(r3_prod(0));
                    d_print(seed, r, blocks, total, ok, wadd(bad, 1), n, ep);
                    return 3;
                }
            }
        }
        if d_evp != 0 && n > 0 && n % d_evp == 0 {
            d_evict_point(wadd(bn, n));
        }
        n = n + 1;
    }
    if lag == 1 && blocks > 0 {
        let e2 = r3_root(wsub(wadd(bn, blocks), 1), bufaddr(d_got));
        if e2 != 0 {
            r3_kill_all(r3_prod(0));
            d_print(seed, r, blocks, total, ok, wadd(bad, 1), blocks, e2);
            return 3;
        }
        if pf_cmp(bufaddr(d_got), mpt_sl(bufaddr(d_exp), 2048, 32 * ((wsub(wadd(bn, blocks), 1)) % 64), 32)) != 1 {
            bad = wadd(bad, 1);
        } else {
            ok = wadd(ok, 1);
        }
    }
    // XO: a provider question about the owner's storage trie fails the run
    if d_xo != 0 && r3xm_asks() != 0 {
        bad = wadd(bad, 1);
    }
    put_src(0, 0);
    let hs = r3_wstat(0, 5);
    // the largest worker's pool footprint and live units, MiB (r3_wstat 23, 7)
    let fw = 0;
    while fw < r && fw < 16 fuel 16 {
        d_evn = wadd(d_evn, r3_wstat(fw, 24));
        d_evs = wadd(d_evs, r3_wstat(fw, 26));
        if r3_wstat(fw, 23) > d_foot {
            d_foot = r3_wstat(fw, 23);
        }
        if r3_wstat(fw, 7) > d_flive {
            d_flive = r3_wstat(fw, 7);
        }
        fw = fw + 1;
    }
    r3_stop(r3_prod(0));
    d_print(seed, r, blocks, total, ok, bad, first, hs);
    if bad != 0 || d_pfbad != 0 {
        return 1;
    }
    return 0;
}

var d_words: [u8; 176] = "r3_dst seed=| R=| blocks=| ops=| ok=| bad=| first_bad=| accounts=| slots=| provider_calls=| w0_hashes=| sroots=| bkrecs=| bkbad=| bkmiss=|";

fn d_word(k: u64) -> u64 {
    let i = 0;
    let w = 0;
    while i < 176 && w < k fuel 176 {
        if d_words[i] == '|' {
            w = w + 1;
        }
        i = i + 1;
    }
    while i < 176 && d_words[i] != '|' fuel 176 {
        put(d_words[i]);
        i = i + 1;
    }
    return 0;
}

fn d_print(seed: u64, r: u64, blocks: u64, total: u64, ok: u64, bad: u64, first: u64, hs: u64) -> u64 {
    d_word(0);
    put_num(seed);
    d_word(1);
    put_num(r);
    d_word(2);
    put_num(blocks);
    d_word(3);
    put_num(total);
    d_word(4);
    put_num(ok);
    d_word(5);
    put_num(bad);
    d_word(6);
    if first == DNONE {
        put('-');
    } else {
        put_num(first);
    }
    d_word(7);
    put_num(d_na);
    d_word(8);
    put_num(d_ns);
    d_word(9);
    put_num(d_calls);
    d_word(10);
    put_num(hs);
    d_word(11);
    put_num(d_nsr);
    d_word(12);
    put_num(d_nbk);
    d_word(13);
    put_num(d_bkbadn);
    d_word(14);
    put_num(d_bkmiss);
    if d_evp != 0 {
        put(' '); put('e'); put('v'); put('i'); put('c'); put('t'); put('e'); put('d'); put('='); put_num(d_evn);
        put(' '); put('s'); put('u'); put('b'); put('s'); put('='); put_num(d_evs);
    }
    if d_nrs != 0 {
        put(' '); put('r'); put('e'); put('s'); put('t'); put('a'); put('r'); put('t'); put('s'); put('='); put_num(d_nrs);
    }
    if d_foot != 0 {
        put(' '); put('f'); put('o'); put('o'); put('t'); put('='); put_num(d_foot / 8192);
        put(' '); put('l'); put('i'); put('v'); put('e'); put('='); put_num(d_flive / 8192);
    }
    if d_pf != 0 {
        put(' '); put('p'); put('f'); put('='); put_num(d_pfn);
        put(' '); put('p'); put('f'); put('b'); put('a'); put('d'); put('='); put_num(d_pfbad);
        put(' '); put('p'); put('f'); put('1'); put('='); put_num(d_pf1);
        put(' '); put('p'); put('f'); put('m'); put('='); put_num(d_pfm);
        put(' '); put('p'); put('f'); put('s'); put('p'); put('='); put_num(d_pfsp);
    }
    if d_wrap != 0 {
        put(' '); put('w'); put('h'); put('o'); put('t'); put('='); put_num(d_wnh);
        put(' '); put('w'); put('g'); put('a'); put('p'); put('='); put_num(d_wnr);
    }
    if d_xo != 0 {
        put(' '); put('x'); put('o'); put('='); put_num(d_xo);
        put(' '); put('x'); put('w'); put('='); put_num(d_xw);
        put(' '); put('x'); put('d'); put('e'); put('l'); put('='); put_num(d_xdel);
        put(' '); put('x'); put('r'); put('o'); put('o'); put('t'); put('s'); put('='); put_num(r3xm_nroots);
        put(' '); put('x'); put('a'); put('s'); put('k'); put('s'); put('='); put_num(r3xm_asks());
    }
    if d_hint != 0 {
        put(' '); put('h'); put('i'); put('n'); put('t'); put('s'); put('='); put_num(d_nhint);
    }
    if d_spl != 0 {
        put(' '); put('s'); put('p'); put('l'); put('i'); put('t'); put('s'); put('='); put_num(r3_split_stat(2));
        put(' '); put('m'); put('o'); put('v'); put('e'); put('s'); put('='); put_num(r3_split_stat(3));
    }
    put(10);
    flush();
    return 0;
}

// ---- EVICT: the base in two shared slots ----
// A slot: b_ak | b_ae | b_av | b_avl | b_sk | b_sv | b_sa | b_ord | b_lo |
// b_hi | b_aord | b_na, b_ns, b_nao (a word each).
const D_SNB = 21241920;
const D_SNB2 = 42483840;

// The base into slot q (put 1) or slot q into the base (put 0).
fn d_snap_io(q: u64, put: u64) -> u64 {
    if d_snap == 0 {
        return 1;
    }
    if (q & 1) == 1 {
        return d_slot_io(mpt_sl(d_snap, D_SNB2, D_SNB, D_SNB), put);
    }
    return d_slot_io(mpt_sl(d_snap, D_SNB2, 0, D_SNB), put);
}

@span(sl, 21241920) fn d_slot_io(sl: u64, put: u64) -> u64 {
    d_cpb(sl, 0, bufaddr(b_ak), 32768, put);
    d_cpb(sl, 40960, bufaddr(b_av), 196608, put);
    d_cpb(sl, 245760, bufaddr(b_sk), 8388608, put);
    d_cpb(sl, 8634368, bufaddr(b_sv), 8388608, put);
    // the word arrays, a word at a time
    let k = 0;
    while k < 1024 fuel 1024 {
        if put == 1 {
            pf_w64(sl, D_SNB, 32768 + 8 * k, b_ae[k]);
            pf_w64(sl, D_SNB, 237568 + 8 * k, b_avl[k]);
            pf_w64(sl, D_SNB, 21217280 + 8 * k, b_lo[k]);
            pf_w64(sl, D_SNB, 21225472 + 8 * k, b_hi[k]);
            pf_w64(sl, D_SNB, 21233664 + 8 * k, b_aord[k]);
        } else {
            b_ae[k] = pf_r64(sl, D_SNB, 32768 + 8 * k);
            b_avl[k] = pf_r64(sl, D_SNB, 237568 + 8 * k);
            b_lo[k] = pf_r64(sl, D_SNB, 21217280 + 8 * k);
            b_hi[k] = pf_r64(sl, D_SNB, 21225472 + 8 * k);
            b_aord[k] = pf_r64(sl, D_SNB, 21233664 + 8 * k);
        }
        k = k + 1;
    }
    let m = 0;
    while m < 262144 fuel 262144 {
        if put == 1 {
            pf_w64(sl, D_SNB, 17022976 + 8 * m, b_sa[m]);
            pf_w64(sl, D_SNB, 19120128 + 8 * m, b_ord[m]);
        } else {
            b_sa[m] = pf_r64(sl, D_SNB, 17022976 + 8 * m);
            b_ord[m] = pf_r64(sl, D_SNB, 19120128 + 8 * m);
        }
        m = m + 1;
    }
    if put == 1 {
        pf_w64(sl, D_SNB, 21241856, b_na);
        pf_w64(sl, D_SNB, 21241864, b_ns);
        pf_w64(sl, D_SNB, 21241872, b_nao);
        return 0;
    }
    let na = pf_r64(sl, D_SNB, 21241856);
    let ns = pf_r64(sl, D_SNB, 21241864);
    let nao = pf_r64(sl, D_SNB, 21241872);
    if na > 1024 || ns > 262144 || nao > 1025 {
        return 1;
    }
    b_na = na;
    b_ns = ns;
    b_nao = nao;
    return 0;
}

// n bytes between slot sl at off and the array at a (put 1: into the slot).
@span(sl, 21241920, a, n) fn d_cpb(sl: u64, off: Off, a: u64, n: u64, put: u64) -> u64 {
    if off > D_SNB || n > D_SNB - off {
        return 1;
    }
    if put == 1 {
        rlp_copy_from(sl, D_SNB, off, a, n, 0, n);
    } else {
        rlp_copy_from(a, n, 0, sl, D_SNB, off, n);
    }
    return 0;
}

// An eviction point after close c (LAG 0: its root read, every worker past
// it): the base frozen from the model into this point's slot, then r3 told
// to evict with the previous point's close and slot.
fn d_evict_point(c: u64) -> u64 {
    b_freeze();
    d_snap_io(d_evi & 1, 1);
    if d_evi >= 1 {
        r3_evict(r3_prod(0), d_evc, wadd(c, 1), d_evk, (d_evi - 1) & 1, d_evd, d_evt);
    }
    d_evc = c;
    d_evi = wadd(d_evi, 1);
    return 0;
}

// r3's eviction (store/r3.tl r3_evict), in a worker: its base from slot
// view (canary 91: kept).
@total fn r3p_advance(view: u64) -> u64 {
    if d_snap == 0 {
        return 1;
    }
    // CANARY 92 (with SPLIT): worker 0's advances are refused, so its view
    // lags the others'; r3 must stop (R3Err.Split), not root stale reveals
    if d_dcan == 92 && r3_w == 0 {
        return 1;
    }
    if d_dcan != 91 {
        return d_snap_io(view & 1, 0);
    }
    return 0;
}
unitless r3p_advance.view "the provider's own view token (disk3: a store generation; the test driver: a slot index), not a quantity";

// r3's provider mode (store/r3.tl r3_pmode): this provider answers one
// way, so a mode changes nothing.
@total fn r3p_mode(m: u64) -> u64 {
    return 0;
}

// r3's read-ahead (store/r3.tl r3_pf_scan): this provider reads no device,
// so hints do nothing.
@total fn r3p_pf_open() -> u64 {
    return 0;
}

@total @span(h, 81920) fn r3p_prefetch(h: u64, n: u64) -> u64 {
    return 0;
}
