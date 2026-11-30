// v2_dst.tl: datadir v2 (store/v2.tl) against a model, over simdisk.
//
//   v2_dst d SEED BLOCKS [BUCKET [PRE]]  random blocks: slot puts (a quarter
//     zero: deletes), account puts, del_account wipes (some re-created in
//     the same block), runs of slots into one owner (tries grow from D = 0
//     through promotion and deeper buckets), codes, meta, aborts and
//     reopens. Every staged root equals the model's root built with
//     store/mpt_mem.tl (one trie per owner, then the account trie), and
//     after commits every account, slot, code and (PRE 1) the slot
//     iteration matches the model.
//   v2_dst c SEED BLOCKS [BUCKET [PRE]]  the same with a power loss at a
//     random disk op of a third of the commits (simdisk: lost, torn,
//     reordered and partial writes): after v2_open the state is the model
//     at the last acknowledged block or the one in flight, never anything
//     else, and every read matches it.
//   v2_dst x SEED BLOCKS [BUCKET [PRE]]  crashes with bit rot and
//     misdirected writes as well (simdisk sd_rot_pct, sd_mis_pct 30):
//     v2_open or a read must report the damage (rc != 0, v2_bad) or the
//     state must be exact.
// Modes D, C and X are d, c and x over the M2 path (store/v2_wal.tl): every
// block finalized through the WAL into a delta layer, merged into pages
// every 1-7 blocks or past a small layer budget (so crashes land in
// appends, syncs and merges), reopened from the WAL (recovery) or after a
// clean close (merged). A crash in a finalize leaves the last acknowledged
// block or the one in flight, never anything else.
// Argument 6: a store/v2.tl canary (v2_canary), which must make it fail;
// 11-14 are store/v2_wal.tl's (v2w_canary 1-4), 17-18 its kept-root ones,
// 19 its WAL-owner one (tests/store/v2_kill.sh, mode K's argument 10),
// 22 store/v2_delta.tl's (v2l_canary 2: the layers' union forgets wipes).
// Every read check also compares the union's answers with a search of
// every layer (vd_check_union).
// Arguments 7-11 (store/v2_root.tl, tests/store/v2_root.sh): root workers
// (default 1), leaves per chunk (0: V2R_CH; a small one sends most jobs
// to v2_build), 1 for v2.tl's serial roots, a datadir file (the driver
// built over store/v2_file.tl, mode d: workers forked once and reading
// the file across commits and reopens), and 1 to print each committed
// block as oracle/ tl-trie's block lines (H/X/Z, then R and v2's root;
// TIP-1108 commitments zero, which tl-trie's accounts lack). Argument
// 12: worker 1 dies at that round (the parent must take its share).
//   v2_dst A SEED 0 BUCKET PRE  root-ahead's reuse checks, directed
//     (vd_ahead_unit below); the last line as d's.
//   v2_dst Y SEED 0 BUCKET PRE  root-ahead over kept layers, directed
//     (vd_ahead_pop below: a kept layer replaced by one of the same size).
// Argument 15: 1 turns root-ahead on (store/v2_root.tl: every slot put
// noted, planned every 8 puts and at each block's end, built in-line over
// simdisk or by the persistent workers over a file; notes dropped every
// third block, so stale ones must only miss). Argument 10 "0" is no datadir file. Argument 13 (D, C, X): merge every
// that many blocks (0: 1-7 by seed). Argument 14 (C): the power loss at
// exactly that disk op of every third finalize (tests/store/v2_dst.sh
// sweeps it, so every op of an append, a sync and a merge is hit).
//   v2_dst U SEED BLOCKS [BUCKET [PRE]]  kept roots (store/v2_wal.tl
//     v2_keep_root, docs/DISK_NODE.md 4.1) over simdisk: each block is
//     staged and rooted over the kept layers of the blocks before it (its
//     root against mpt_mem's of the model), then kept, aborted, or the top
//     kept layers popped (the model back to the state below); the bottom
//     kept layer is finalized without a root (v2_finalize_kept: the
//     committed root must be that block's), or every kept layer is dropped
//     and the bottom block's state staged whole and finalized from
//     staging; reads go through the kept layers; reopens drop them. V: the
//     same with a power loss at a random disk op of a third of the
//     finalizes: after the reopen the state is the last finalized block or
//     the one in flight.
//   v2_dst u SEED BLOCKS [BUCKET [PRE]]  U with every keep's root changes
//     exported (store/v2_wal.tl v2_seg_export), undone, the staged
//     accounts' rooted fields cleared, and imported (v2_keep_import), as
//     the node takes a root a sealer process made; canary 40 (the import
//     drops the accounts' fields) must be caught.
//   v2_dst w SEED BLOCKS [BUCKET [PRE]]  U with every block kept before its
//     root and given it after (v2_keep_defer, v2_keep_attach).
//   v2_dst p SEED BLOCKS [BUCKET [PRE]]  the pipelined node's store
//     (vd_pipe_run below); P: the same with V's power loss. Canaries 60
//     and 61 must be caught in p. Argument 17: 1 prints each step (vd_ev).
//   v2_dst K SEED BLOCKS BUCKET PRE PATH  (the build over real files,
//     store/v2_file.tl and v2_wal_file.tl): the datadir at PATH opened
//     (recovery) or made; the store's block B checked against the model
//     rebuilt from blocks 1..B (block b's writes are a function of SEED
//     and b), then blocks B+1..BLOCKS finalized, each printed as "ack b"
//     once acknowledged. tests/store/v2_kill.sh kills it with SIGKILL and
//     restarts it: B must be the last ack or the one after. Argument 8 1:
//     only make a datadir without a WAL (as an import leaves one) and exit,
//     so the next run's open writes its WAL id from a fresh process.
//     Argument 10: a canary (as argument 6 of the other modes); an open
//     that fails prints "o" and its code.
//   v2_dst D SEED BLOCKS BUCKET PRE 0 R CAP 0 PATH (the file build): mode D
//     on a real file, where merges run in a forked process and are adopted
//     at later blocks (store/v2_merge.tl); a reopen kills a merge in
//     flight. Every few blocks a forked reader pins the generation it was
//     forked at (v2e_take), waits for two adoptions, then checks every read
//     of its stale view against the model as it was at its fork: a page
//     reused under it reads wrong or fails its checksum (canary 15: the
//     adoption ignores reader epochs; 16: it keeps the TT page ids it had
//     at the fork).
//   v2_dst G|H|I SEED BLOCKS [BUCKET [PRE]]  D (G, H) and C (I) with no v2
//     root: every block finalized with the model's root (store/v2_wal.tl
//     v2_finalize_given, disk3's r3 path), so the store's summaries stay
//     the superblock's and each merge's own root must reach the given one;
//     G and I pass every account's storage root from the model and export,
//     undo and import each in-line merge's summaries (the forked merger's
//     path, store/v2_merge.tl v2g_export, v2g_import), H passes none (a
//     layer's storage root may read zero, unknown); half the reopens merge
//     every layer first (v2_given_settle). Over a file (as D's file build)
//     merges are forked and adopted with the import. Canaries (argument 6):
//     41 the import skipped, 42 a sixth of the given roots wrong (the
//     driver's own root check off: the merge or recovery must catch them),
//     43 a wiped owner's trie kept, 44 a quarter of the storage roots
//     passed wrong (the layers' account reads must catch them), 45 the
//     merges make and deepen no trie, 46 the adoption loads none (both:
//     after every finalization every live trie is at the depth its count
//     wants and the account trie split once it outgrows 2 buckets: 91),
//     47 the adoption keeps the node's trie of an owner the merge wiped and
//     made again at the same depth (its stale summaries: the next merge's
//     root differs, exit 116). Every given block also hands v2 the model's
//     bucket records (vd_flat: store/v2_merge.tl v2g_buckets), an aborted
//     block's too; the merges self-check them (v2g_selfcheck 1) unless
//     argument 16 is 1 (installed unchecked; run with TL_V2_RECHECK=9999).
//     Canaries 48 (NODE hashes wrong: exit 116 with argument 16), 49
//     (counts wrong: the self-check's exit 119), 50 (store/v2_root.tl
//     v2f_canary 1: records count before their block is final and past
//     the merge's newest block, exit 116) and 51 (v2f_canary 2: a record
//     of another depth kept, exit 116).
// The last line: "v2_dst mode=M seed= blocks= roots= reads= crashes=
// detected= fail=", exit status 0 when fail=0.

const VD_NA = 24;
const VD_NS = 400;
const VD_SIM = 134217728;
const VD_AE = 160;              // account: exists u64 | nonce u64 | bal 32 @16 | ch 32 @48 | cc 32 @80 | sroot 32 @112

var vd_rng: u64;
var vd_wal: u64;                // 1: modes D, C, X, K
var vd_file: u64;               // 1: a datadir file (the file build)
var vd_rpid: u64;               // a forked reader, its slot and its result
var vd_rslot: u64;
var vd_readers: u64;
var vd_rbad: u64;
var vd_rgood: u64;              // readers that checked everything and matched
// Every other reader advances (store/v2_merge.tl v2e_advance) to the
// node's newest view (up to VD_ADV times, until two adoptions were seen),
// and checks a digest of every account and slot it reads against the one
// the node published for the view's newest block (vd_dig). When its view
// names a pending layer (store/v2_delta.tl v2_pub_pending) it keeps a
// digest of that layer's slot entries and, once the block is a layer of a
// later view, checks that layer's entries give the same one (vd_pchk).
// vd_rfresh: such readers that matched across an adoption. Canary 30
// (v2e_canary 1): an advance keeps the old generation's index; 23
// (v2l_canary 3): the node ignores every pin. Each must be caught.
const VD_ADV = 40;
@range(1) var vd_rkind: u64;
var vd_rcur: u64;               // the running reader's kind (1: advancing)
var vd_rfresh: u64;
var vd_dig: u64;                // 65536 shared: 16 per block b % 2048 (b + 1 | digest); 40000 + 8 i: slot i's pending checks
var vd_pchk: u64;
var vd_mode: u64;
var vd_fail: u64;
var vd_roots: u64;
var vd_reads: u64;
var vd_crashes: u64;
var vd_detected: u64;
var vd_resid: u64;                // crashes that lost the last acknowledged block to damage two copies cannot tell (docs/DISK_NODE.md 5)
const VD_MAN = 3840;             // VD_NA * VD_AE
const VD_MSN = 307200;           // VD_NA * VD_NS * 32
const VD_CDN = 18944;            // 64 codes * 296
var vd_ma: [u8; 3840];          // model accounts (working)
var vd_ms: [u8; 307200];        // model slots: VD_NA * VD_NS * 32 (working)
var vd_ca: [u8; 3840];          // committed copies
var vd_cs: [u8; 307200];
var vd_addr: [u8; 768];         // VD_NA * 32
var vd_raw: [u8; 12800];        // VD_NS * 32 raw slot keys
var vd_hraw: [u8; 12800];       // keccak of each raw key
var vd_haddr: [u8; 768];        // keccak of each address
var vd_tmp: [u8; 16384];
var vd_path: [u8; 4096];
var vd_nib: [u8; 64];
var vd_codes: [u8; 18944];      // up to 64 codes: len u64 | hash 32 | 256 bytes
@range(64) var vd_ncode: u64;
var vd_ccodes: [u8; 18944];
@range(64) var vd_cncode: u64;
var vd_orc: u64;                // 1: print tl-trie block lines
var vd_ahead: u64;              // argument 15: root-ahead on
var vd_ahn: u64;
var vd_ahblk: u64;
var vd_given: u64;              // modes G, I (1: given roots with the model's storage roots) and H (2: storage roots unknown)
var vd_gwrong: u64;             // canary 42: a sixth of the given roots wrong
var vd_gsrbad: u64;             // canary 44: given storage roots wrong
var vd_srs: [u8; 1728];         // VD_NA records: haddr 32 | storage root 32 | exists u64
var vd_words: [u8; 240] = "v2_dst mode=| seed=| blocks=| roots=| reads=| crashes=| detected=| tries=| pages=| hashed=| fail=|v2_root rounds=| jobs=| lost=| forks=|v2_ahead rounds=| jobs=| hits=| misses=|";

fn vd_word(k: u64) -> u64 {
    let i = 0;
    let w = 0;
    while i < 240 && w < k fuel 240 {
        if vd_words[i] == '|' {
            w = w + 1;
        }
        i = i + 1;
    }
    while i < 240 && vd_words[i] != '|' fuel 240 {
        put(vd_words[i]);
        i = i + 1;
    }
    return 0;
}

fn vd_r() -> u64 {
    let x = vd_rng;
    x = x ^ (x << 13);
    x = x ^ (x >> 7);
    x = x ^ (x << 17);
    vd_rng = x;
    return x;
}

fn vd_below(n: u64) -> u64 {
    if n == 0 {
        return 0;
    }
    return vd_r() % n;
}

var vd_dbg: u64;
fn vd_ev(c: u64, b: u64) -> u64 {
    if vd_dbg == 1 {
        put(c);
        put_num(b);
        put(' ');
    }
    return 0;
}
fn vd_ok(c: u64, tag: u64) -> u64 {
    if c == 0 {
        vd_fail = wadd(vd_fail, 1);
        if vd_fail < 12 {
            put('F');
            put('A');
            put('I');
            put('L');
            put(' ');
            put_num(tag);
            put(10);
            flush();
        }
    }
    return 0;
}

@span(d, n, s, n) fn vd_cp(d: u64, s: u64, n: u64) -> u64 {
    rlp_copy_from(d, n, 0, s, n, 0, n);
    return 0;
}

@span(a, n, b, n) fn vd_eq(a: u64, b: u64, n: u64) -> u64 {
    let i = 0;
    while i < n && i < PF_LMAX fuel PF_LMAX {
        if load8(a + i) != load8(b + i) {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

@span(p, n) fn vd_z(p: u64, n: u64) -> u64 {
    let i = 0;
    while i < n && i < PF_LMAX fuel PF_LMAX {
        if load8(p + i) != 0 {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

@span(p, 32) fn vd_rand32(p: u64, lz: u64) -> u64 {
    let i = 0;
    while i < 32 fuel 32 {
        if i < lz {
            store8(p + i, 0);
        } else {
            store8(p + i, vd_r() & 255);
        }
        i = i + 1;
    }
    return 0;
}

@span(return, VD_AE) @pre(a < VD_NA) fn vd_acc(a: u64) -> u64 {
    return bufaddr(vd_ma) + a * VD_AE;
}

// The committed copy of account a.
@span(return, VD_AE) @pre(a < VD_NA) fn vd_cacc(a: u64) -> u64 {
    return bufaddr(vd_ca) + a * VD_AE;
}

// Address a, its keccak, raw slot key s and its keccak (32 bytes each).
@span(return, 32) @pre(a < VD_NA) fn vd_ad(a: u64) -> u64 {
    return bufaddr(vd_addr) + 32 * a;
}

@span(return, 32) @pre(a < VD_NA) fn vd_ha(a: u64) -> u64 {
    return bufaddr(vd_haddr) + 32 * a;
}

@span(return, 32) @pre(s < VD_NS) fn vd_rw(s: u64) -> u64 {
    return bufaddr(vd_raw) + 32 * s;
}

@span(return, 32) @pre(s < VD_NS) fn vd_hr(s: u64) -> u64 {
    return bufaddr(vd_hraw) + 32 * s;
}

// Code c's entry (296 bytes: len u64 | hash 32 | 256 bytes).
@span(return, 296) @pre(c < 64) fn vd_code(c: u64) -> u64 {
    return bufaddr(vd_codes) + 296 * c;
}

// Code entry e's length (at most 256: vd_block1 writes at most 250).
@span(e, 296) fn vd_clen(e: u64) -> u64 {
    let n = load64(e);
    if n > 256 {
        return 256;
    }
    return n;
}

@span(return, 32) @pre(a < VD_NA && s < VD_NS) fn vd_slot(a: u64, s: u64) -> u64 {
    return bufaddr(vd_ms) + (a * VD_NS + s) * 32;
}

// The committed copy of slot s of owner a.
@span(return, 32) @pre(a < VD_NA && s < VD_NS) fn vd_cslot(a: u64, s: u64) -> u64 {
    return bufaddr(vd_cs) + (a * VD_NS + s) * 32;
}

@span(k, 32, return, 64) fn vd_nibs(k: u64) -> u64 {
    let i = 0;
    while i < 64 fuel 64 {
        let b = load8(k + i / 2);
        if i % 2 == 0 {
            vd_nib[i] = b >> 4;
        } else {
            vd_nib[i] = b & 15;
        }
        i = i + 1;
    }
    return bufaddr(vd_nib);
}

@span(out, 32) @pre(a < VD_NA) fn vd_sroot(a: u64, out: u64) -> u64 {
    mm_reset();
    let n = 0;
    let s = 0;
    while s < VD_NS fuel VD_NS {
        let v = vd_slot(a, s);
        if vd_z(v, 32) == 0 {
            let w = rlp_put_uint_be_s(bufaddr(vd_tmp), 4096, 0, v, 32);
            if w > 4096 {
                w = 4096;
            }
            mm_put(vd_nibs(vd_hr(s)), 64, bufaddr(vd_tmp), w);
            n = 1;
        }
        s = s + 1;
    }
    if n == 0 {
        vd_cp(out, bufaddr(v2_eroot), 32);
        return 0;
    }
    mm_root(out);
    return 0;
}

@span(out, 32) fn vd_ref_root(out: u64) -> u64 {
    let a = 0;
    while a < VD_NA fuel VD_NA {
        let m = vd_acc(a);
        if load64(m) == 1 {
            vd_sroot(a, m + 112);
        }
        a = a + 1;
    }
    mm_reset();
    let n = 0;
    a = 0;
    while a < VD_NA fuel VD_NA {
        if load64(vd_acc(a)) == 1 {
            // the leaf as vd_aval writes it (at vd_tmp, its payload at 1024)
            let w = vd_aval(a, bufaddr(vd_tmp));
            if w > 1024 {
                w = 1024;
            }
            mm_put(vd_nibs(vd_ha(a)), 64, bufaddr(vd_tmp), w);
            n = 1;
        }
        a = a + 1;
    }
    if n == 0 {
        vd_cp(out, bufaddr(v2_eroot), 32);
        return 0;
    }
    mm_root(out);
    return 0;
}

@pre(a < VD_NA) fn vd_exists(a: u64) -> u64 {
    return load64(vd_acc(a));
}

@pre(a < VD_NA) fn vd_put_acct(a: u64) -> u64 {
    vd_touch(a, VD_NS);
    let m = vd_acc(a);
    store64(m, 1);
    store64(m + 8, vd_below(1000));
    if vd_below(10) == 0 {
        store64(m + 8, 18446744073709551615 - vd_below(3) % 3);
    }
    vd_rand32(m + 16, 20 + vd_below(13) % 13);
    if vd_below(3) == 0 {
        vd_cp(m + 48, bufaddr(v2_kempty), 32);
    } else {
        vd_rand32(m + 48, 0);
    }
    if vd_below(4) == 0 {
        vd_rand32(m + 80, 0);
    } else {
        vd_rand32(m + 80, 32);
    }
    if vd_orc == 1 {
        vd_rand32(m + 80, 32);
    }
    vd_ok(v2_put_account(vd_ad(a), load64(m + 8), m + 16, m + 48, m + 80) == 0, 1);
    return 0;
}

@pre(a < VD_NA && s < VD_NS) fn vd_put_slot(a: u64, s: u64) -> u64 {
    vd_touch(a, s);
    let v = vd_slot(a, s);
    if vd_below(4) == 0 {
        vd_rand32(v, 32);
    } else {
        vd_rand32(v, 29 + vd_below(4) % 4);
        if vd_z(v, 32) == 1 {
            store8(v + 31, 1);
        }
    }
    vd_ok(v2_put_slot(vd_ad(a), vd_rw(s), v) == 0, 2);
    if vd_ahead == 1 {
        // root-ahead (store/v2_root.tl): noted at once, planned every 8
        v2r_ah_note(1 + a * VD_NS + s, vd_ad(a), vd_rw(s), v);
        vd_ahn = wadd(vd_ahn, 1);
        if vd_ahn % 8 == 0 {
            v2r_ah_go();
        }
    }
    return 0;
}

@pre(a < VD_NA) fn vd_del(a: u64) -> u64 {
    vd_touch(a, VD_NS);
    let m = vd_acc(a);
    store64(m, 0);
    let s = 0;
    while s < VD_NS fuel VD_NS {
        vd_rand32(vd_slot(a, s), 32);
        s = s + 1;
    }
    vd_ok(v2_del_account(vd_ad(a)) == 0, 3);
    return 0;
}

// Mode A: root-ahead's reuse checks, directed (store/v2_root.tl). Owner 0
// gets 200 slots (bucket 2: depth 2, ~256 buckets) and two slots s1, s2 of
// one bucket are found. (1) The base moves under a plan: s1 = X planned
// ahead and dropped (abort), s2 changed and committed, then s1 = X again
// unplanned: the same staged leaves over another base, which must not
// reuse. (2) A stale value: s1 = Z planned, then s1 = W unplanned, same
// keys and lengths. (3) A plan that holds is reused. Every root against
// mpt_mem's; the hit counter must move only in (3).
fn vd_aroot(tag: u64) -> u64 {
    let root = bufaddr(vd_tmp) + 2048;
    let want = bufaddr(vd_tmp) + 2080;
    vd_ok(v2_root_pending(root) == 0, tag);
    vd_ref_root(want);
    vd_ok(vd_eq(root, want, 32), wadd(tag, 1));
    vd_roots = wadd(vd_roots, 1);
    return 0;
}

@span(src, 32) @pre(s < VD_NS) fn vd_aput(s: u64, src: u64, note: u64) -> u64 {
    let v = vd_slot(0, s);
    vd_cp(v, src, 32);
    vd_ok(v2_put_slot(vd_ad(0), vd_rw(s), v) == 0, 60);
    if note == 1 {
        v2r_ah_note(1 + s, vd_ad(0), vd_rw(s), v);
    }
    return 0;
}

fn vd_ahead_unit() -> u64 {
    v2r_ah_config(1);
    vd_put_acct(0);
    let s = 0;
    while s < 200 fuel 200 {
        vd_put_slot(0, s);
        s = s + 1;
    }
    vd_aroot(61);
    vd_ok(vd_commit(1) == 0, 63);
    vd_save();
    let t = v2_trie_find(vd_ha(0));
    vd_ok(t != V2_NONE, 64);
    if t == V2_NONE {
        return 1;
    }
    let d = v2_tr_d(v2_trp(t));
    vd_ok(d >= 1 && d <= 6, 65);
    if d == 0 || d > 15 {
        return 1;
    }
    let sh = 64 - 4 * d;
    let s1 = 0;
    let s2 = 0;
    let i = 0;
    while i < 200 && s2 == 0 fuel 200 {
        let j = i + 1;
        while j < 200 && s2 == 0 fuel 200 {
            if (v2_k8(vd_hr(i)) >> sh) == (v2_k8(vd_hr(j)) >> sh) {
                s1 = i;
                s2 = j;
            }
            j = j + 1;
        }
        i = i + 1;
    }
    vd_ok(s2 != 0, 66);
    if s1 >= 200 || s2 >= 200 {
        return 1;
    }
    let x = bufaddr(vd_tmp) + 5000;
    let y = bufaddr(vd_tmp) + 5032;
    vd_rand32(x, 0);
    vd_rand32(y, 0);
    // (1) planned, aborted; s2 committed; s1 = X again, unplanned
    vd_aput(s1, x, 1);
    v2r_ah_go();
    v2_abort();
    vd_restore();
    vd_aput(s2, y, 0);
    vd_aroot(67);
    vd_ok(vd_commit(2) == 0, 69);
    vd_save();
    let h0 = v2r_stat(14);
    vd_aput(s1, x, 0);
    vd_aroot(70);
    vd_ok(v2r_stat(14) == h0, 72);
    vd_ok(vd_commit(3) == 0, 73);
    vd_save();
    // (2) a stale value
    vd_rand32(x, 0);
    vd_rand32(y, 0);
    vd_aput(s1, x, 1);
    v2r_ah_go();
    vd_aput(s1, y, 0);
    vd_aroot(74);
    vd_ok(v2r_stat(14) == h0, 76);
    vd_ok(vd_commit(4) == 0, 77);
    vd_save();
    // (3) a plan that holds
    vd_rand32(x, 0);
    vd_aput(s1, x, 1);
    v2r_ah_go();
    vd_aroot(78);
    vd_ok(v2r_stat(14) > h0, 80);
    vd_ok(vd_commit(5) == 0, 81);
    vd_save();
    vd_check_reads();
    return 0;
}

// Mode Y: root-ahead over kept layers (store/v2_wal.tl v2_keep_root,
// v2_unfin_pop; store/v2_root.tl's bases kept across appended layers).
// s2 = Y is kept as a layer, s1 = X is planned over it (its bucket's base
// holds s2 = Y) and aborted, the kept layer is popped and s2 = Z kept in
// its place with no ahead pass between (as many layers as before), then
// s1 = X is planned again: its root must see s2 = Z, so the base kept over
// the popped layer must not be used. Every root against mpt_mem's.
fn vd_ahead_pop() -> u64 {
    v2r_ah_config(1);
    vd_put_acct(0);
    let s = 0;
    while s < 200 fuel 200 {
        vd_put_slot(0, s);
        s = s + 1;
    }
    vd_aroot(90);
    vd_ok(vd_commit(1) == 0, 92);
    vd_save();
    let t = v2_trie_find(vd_ha(0));
    vd_ok(t != V2_NONE, 93);
    if t == V2_NONE {
        return 1;
    }
    let d = v2_tr_d(v2_trp(t));
    if d == 0 || d > 15 {
        vd_ok(0, 93);
        return 1;
    }
    let sh = 64 - 4 * d;
    let s1 = 0;
    let s2 = 0;
    let i = 0;
    while i < 200 && s2 == 0 fuel 200 {
        let j = i + 1;
        while j < 200 && s2 == 0 fuel 200 {
            if (v2_k8(vd_hr(i)) >> sh) == (v2_k8(vd_hr(j)) >> sh) {
                s1 = i;
                s2 = j;
            }
            j = j + 1;
        }
        i = i + 1;
    }
    vd_ok(s2 != 0, 94);
    if s1 >= 200 || s2 >= 200 {
        return 1;
    }
    let x = bufaddr(vd_tmp) + 5000;
    let y = bufaddr(vd_tmp) + 5032;
    let z = bufaddr(vd_tmp) + 5064;
    let w = bufaddr(vd_tmp) + 5096;
    vd_rand32(x, 0);
    vd_rand32(y, 0);
    vd_rand32(z, 0);
    vd_cp(w, vd_slot(0, s2), 32);
    // block 2: s2 = Y, kept
    vd_aput(s2, y, 0);
    vd_aroot(95);
    vd_ok(v2_keep_root(2) == 0, 97);
    vd_save();
    // block 3 over it: s1 = X planned, aborted
    vd_aput(s1, x, 1);
    v2r_ah_go();
    v2_abort();
    vd_restore();
    // the kept layer popped, s2 = Z kept in its place, no pass between
    vd_ok(v2_unfin_pop() == 0, 98);
    vd_cp(vd_slot(0, s2), w, 32);
    vd_save();
    vd_aput(s2, z, 0);
    vd_aroot(99);
    vd_ok(v2_keep_root(3) == 0, 101);
    vd_save();
    // block 4: s1 = X planned again, rooted over s2 = Z
    vd_aput(s1, x, 1);
    v2r_ah_go();
    vd_aroot(102);
    // block 4 dropped, block 3 finalized: the run's last checks see it
    v2_abort();
    vd_restore();
    vd_ok(v2_finalize_kept(3) == 0, 104);
    vd_save();
    vd_check_reads();
    return 0;
}

fn vd_block() -> u64 {
    if vd_ahead == 1 {
        // notes kept across two blocks of three: stale ones must only miss
        vd_ahblk = wadd(vd_ahblk, 1);
        if vd_ahblk % 3 == 0 {
            v2r_ah_clear();
        }
    }
    let rc0 = vd_block1();
    if vd_ahead == 1 {
        v2r_ah_go();
    }
    return rc0;
}

fn vd_block1() -> u64 {
    vd_untouch();
    let ops = 1 + vd_below(40) % 40;
    let k = 0;
    while k < ops fuel 1000 {
        let a = vd_below(VD_NA) % VD_NA;
        let w = vd_below(100);
        if w < 8 {
            vd_put_acct(a);
        } else if w < 10 && vd_exists(a) == 1 {
            vd_del(a);
            if vd_below(2) == 0 {
                vd_put_acct(a);
            }
        } else if w < 13 && vd_exists(a) == 1 {
            let n = 20 + vd_below(120) % 120;
            let j = 0;
            while j < n fuel 200 {
                vd_put_slot(a, vd_below(VD_NS) % VD_NS);
                j = j + 1;
            }
        } else if w < 14 && vd_ncode < 64 {
            let c = vd_code(vd_ncode);
            let len = 1 + vd_below(250) % 250;
            if vd_below(5) == 0 {
                len = 0;
            }
            store64(c, len);
            let i = 0;
            while i < len fuel 256 {
                store8(c + 40 + i, vd_r() & 255);
                i = i + 1;
            }
            st_keccak256(c + 40, len, c + 8);
            vd_ok(v2_put_code(c + 8, c + 40, len) == 0, 4);
            // a code already stored (or staged) is not counted twice
            let dup = 0;
            let q = 0;
            while q < vd_ncode fuel 64 {
                if vd_eq(vd_code(q) + 8, c + 8, 32) == 1 {
                    dup = 1;
                }
                q = q + 1;
            }
            if dup == 0 && vd_ncode < 64 {
                vd_ncode = vd_ncode + 1;
            }
        } else if vd_exists(a) == 1 {
            vd_put_slot(a, vd_below(VD_NS) % VD_NS);
        }
        k = k + 1;
    }
    return 0;
}

// The layers' union (store/v2_delta.tl) against a search of every layer:
// every account and slot of the model, the same answer and value.
fn vd_check_union() -> u64 {
    if v2l_on() == 0 {
        return 0;
    }
    let a = 0;
    while a < VD_NA fuel VD_NA {
        let hk = vd_ha(a);
        let f1 = v2l_acct(hk);
        let r1 = bufaddr(vd_tmp) + 5200;
        vd_cp(r1, bufaddr(v2_rec), 208);
        let f2 = v2l_acct_scan(hk);
        vd_ok(f1 == f2, 80);
        if f1 == 1 && f2 == 1 {
            vd_ok(vd_eq(r1, bufaddr(v2_rec), 208), 81);
        }
        let s = 0;
        while s < VD_NS fuel VD_NS {
            let v1 = bufaddr(vd_tmp) + 5500;
            let v2 = bufaddr(vd_tmp) + 5540;
            let g1 = v2l_slot(hk, vd_hr(s), v1);
            let g2 = v2l_slot_scan(hk, vd_hr(s), v2);
            vd_ok(g1 == g2, 82);
            if g1 == 1 && g2 == 1 {
                vd_ok(vd_eq(v1, v2, 32), 83);
            }
            s = s + 1;
        }
        a = a + 1;
    }
    return 0;
}

fn vd_check_reads() -> u64 {
    vd_check_union();
    let root = bufaddr(vd_tmp) + 2048;
    let want = bufaddr(vd_tmp) + 2080;
    v2_root(root);
    vd_ref_root(want);
    if vd_gwrong == 0 {
        vd_ok(vd_eq(root, want, 32), 10);
    }
    let dst = bufaddr(vd_tmp) + 2200;
    let a = 0;
    while a < VD_NA fuel VD_NA {
        let m = vd_acc(a);
        let f = v2_account(vd_ad(a), dst);
        vd_reads = wadd(vd_reads, 1);
        vd_ok(f == load64(m), 11);
        if f == 1 && load64(m) == 1 {
            vd_ok(load64(dst) == load64(m + 8), 12);
            vd_ok(vd_eq(dst + 8, m + 16, 32), 13);
            vd_ok(vd_eq(dst + 40, m + 48, 32), 14);
            // mode H: a layer's storage root may be unknown (zero)
            vd_ok(vd_eq(dst + 72, m + 112, 32) == 1 || (vd_given == 2 && vd_z(dst + 72, 32) == 1), 15);
            vd_ok(vd_eq(dst + 104, m + 80, 32), 16);
        }
        let s = 0;
        let live = 0;
        while s < VD_NS fuel VD_NS {
            let v = bufaddr(vd_tmp) + 2400;
            let g = v2_slot(vd_ad(a), vd_rw(s), v);
            vd_reads = wadd(vd_reads, 1);
            let mv = vd_slot(a, s);
            if load64(m) == 0 {
                vd_ok(g == 0, 17);
            } else {
                vd_ok(vd_eq(v, mv, 32), 18);
                if vd_z(mv, 32) == 0 {
                    live = wadd(live, 1);
                }
            }
            s = s + 1;
        }
        if (v2_flags & 1) == 1 && load64(m) == 1 {
            v2_slots_iter(vd_ad(a));
            let n = 0;
            let kk = bufaddr(vd_tmp) + 2500;
            let vv = bufaddr(vd_tmp) + 2532;
            while n < 100000 && v2_next(kk, vv) == 1 fuel 100000 {
                let idx = load8(kk + 30) * 256 + load8(kk + 31);
                vd_ok(vd_z(kk, 30) == 1 && idx < VD_NS, 19);
                if idx < VD_NS {
                    vd_ok(vd_eq(vv, vd_slot(a, idx), 32), 20);
                }
                n = n + 1;
            }
            vd_ok(n == live, 21);
        }
        a = a + 1;
    }
    let c = 0;
    while c < vd_ncode fuel 64 {
        let e = vd_code(c);
        let ln = vd_clen(e);
        let got = v2_code(e + 8, bufaddr(vd_tmp) + 3000, 512);
        vd_ok(got == ln + 1, 22);
        if got == ln + 1 {
            vd_ok(vd_eq(bufaddr(vd_tmp) + 3000, e + 40, ln), 23);
        }
        c = c + 1;
    }
    return 0;
}

@span(p, n) @pre(n <= 64) fn vd_hex(p: u64, n: u64) -> u64 {
    put(' ');
    let i = 0;
    while i < n fuel 64 {
        let b = load8(p + i);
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

// The block just committed as tl-trie block lines (the model against its
// last committed copy), then R and v2's root, which tl-trie checks.
fn vd_oracle() -> u64 {
    let a = 0;
    while a < VD_NA fuel VD_NA {
        let m = vd_acc(a);
        let c = vd_cacc(a);
        let hk = vd_ha(a);
        if load64(c) == 1 && load64(m) == 0 {
            put('X');
            vd_hex(hk, 32);
            put(10);
        }
        if load64(m) == 1 {
            if load64(c) == 0 || load64(c + 8) != load64(m + 8) || vd_eq(c + 16, m + 16, 64) == 0 {
                put('H');
                vd_hex(hk, 32);
                let nb = bufaddr(vd_tmp) + 6000;
                store64(nb, 0);
                let k = 0;
                while k < 8 fuel 8 {
                    store8(nb + k, (load64(m + 8) >> (56 - 8 * k)) & 255);
                    k = k + 1;
                }
                vd_hex(nb, 8);
                vd_hex(m + 16, 32);
                vd_hex(m + 48, 32);
                put(10);
            }
            let s = 0;
            while s < VD_NS fuel VD_NS {
                let v = vd_slot(a, s);
                let cv = vd_cslot(a, s);
                if load64(c) == 0 || vd_eq(v, cv, 32) == 0 {
                    put('Z');
                    vd_hex(hk, 32);
                    vd_hex(vd_hr(s), 32);
                    vd_hex(v, 32);
                    put(10);
                }
                s = s + 1;
            }
        }
        a = a + 1;
    }
    let root = bufaddr(vd_tmp) + 6100;
    v2_root(root);
    put('R');
    vd_hex(root, 32);
    put(10);
    flush();
    return 0;
}

fn vd_save() -> u64 {
    vd_cp(bufaddr(vd_ca), bufaddr(vd_ma), VD_MAN);
    vd_cp(bufaddr(vd_cs), bufaddr(vd_ms), VD_MSN);
    vd_cp(bufaddr(vd_ccodes), bufaddr(vd_codes), VD_CDN);
    vd_cncode = vd_ncode;
    return 0;
}

fn vd_restore() -> u64 {
    vd_cp(bufaddr(vd_ma), bufaddr(vd_ca), VD_MAN);
    vd_cp(bufaddr(vd_ms), bufaddr(vd_cs), VD_MSN);
    vd_cp(bufaddr(vd_codes), bufaddr(vd_ccodes), VD_CDN);
    vd_ncode = vd_cncode;
    return 0;
}

// A fresh store and an empty model (after reported damage).
fn vd_fresh(seed: u64, pre: u64) -> u64 {
    vd_close();
    sd_init(VD_SIM, seed);
    vd_ok(vd_create(pre) == 0, 33);
    pf_zero(bufaddr(vd_ma), VD_MAN);
    pf_zero(bufaddr(vd_ms), VD_MSN);
    vd_ncode = 0;
    vd_save();
    return 0;
}

fn vd_create(pre: u64) -> u64 {
    if vd_wal == 1 {
        return v2w_create(bufaddr(vd_path), pre);
    }
    return v2_create(bufaddr(vd_path), pre);
}

fn vd_open() -> u64 {
    if vd_wal == 1 {
        let rc = v2w_open(bufaddr(vd_path));
        if rc == 0 && vd_given != 0 && vd_below(2) == 0 {
            // recovery leaves the summaries at the newest block: merged
            // now, so they describe the pages (store/v2_wal.tl)
            vd_ok(v2_given_settle() == 0, 90);
            vd_ok(v2l_fcount() == 0, 91);
        }
        return rc;
    }
    return v2_open(bufaddr(vd_path));
}

// Closed without writing (after a crash; with a WAL, recovery replays).
fn vd_close() -> u64 {
    if vd_wal == 1 {
        return v2w_drop();
    }
    return v2_close();
}

fn vd_commit(b: u64) -> u64 {
    if vd_wal == 1 && vd_given != 0 {
        let rc = vd_commit_given(b);
        // the tries a merge made or deepened reached this process (in-line,
        // or at a forked merge's adoption): none stays whole or shallow
        // while its owner grows (canaries 45, 46)
        vd_ok(v2g_depth_ok() == 1, 91);
        return rc;
    }
    if vd_wal == 1 {
        return v2_finalize(b);
    }
    return v2_commit(b);
}

// Modes G, H, I: block b finalized with the model's root (vd_tmp + 2160,
// mpt_mem's from scratch) and no v2 root (store/v2_wal.tl
// v2_finalize_given); G and I pass every account's storage root from the
// model (vd_ref_root's), H none.
fn vd_commit_given(b: u64) -> u64 {
    let g = bufaddr(vd_tmp) + 7000;
    vd_cp(g, bufaddr(vd_tmp) + 2160, 32);
    if vd_gwrong == 1 && vd_below(6) == 0 {
        store8(g + 5, (load8(g + 5) ^ 1) & 255);
    }
    let n = 0;
    if vd_given == 1 {
        // r3's storage-root records (r3_sroot_get): hashed owner 32 |
        // storage root 32 | exists u64, every account the model has
        let a = 0;
        while a < VD_NA fuel VD_NA {
            let e = bufaddr(vd_srs) + 72 * a;
            vd_cp(e, vd_ha(a), 32);
            if vd_exists(a) == 1 {
                vd_cp(e + 32, vd_acc(a) + 112, 32);
                store64(e + 64, 1);
                if vd_gsrbad == 1 && vd_below(4) == 0 {
                    // canary 44: a storage root the caller passes is wrong
                    store8(e + 40, (load8(e + 40) ^ 1) & 255);
                }
            } else {
                pf_zero(e + 32, 32);
                store64(e + 64, 0);
            }
            a = a + 1;
        }
        n = VD_NA;
    }
    vd_flat(b);
    return v2_finalize_given(b, g, bufaddr(vd_srs), 72 * n);
}

// --- bucket records (store/v2_root.tl v2f_, store/v2_merge.tl v2g_buckets) ---
// Modes G, H, I: before each finalization the driver hands v2 the
// model's record of every bucket the block touched (r3's records,
// V2F_RE): for the account trie when it has D >= 1, and for each owner
// with a trie of D >= 1, each bucket its touched slots fall in, the
// model's summary of the bucket's leaves at that depth (EMPTY, LEAF, or
// NODE with lcp the common prefix of its smallest and largest key and the
// hash store/mpt_mem.tl's root of the keys' suffixes from lcp, the
// branch's), plus a decoy at the next depth per owner, which v2 must drop
// (its trie is at another depth; canary 51 takes it). An aborted block's
// records are handed too, which v2 must never keep (canary 50).
const VD_BKCAP = 16384;
var vd_tch_on: u64;             // 1: vd_tch kept (every mode but K)
var vd_tch: [u8; 9624];         // VD_NA * (VD_NS + 1): the block touched account a (a * 401) or its slot s (a * 401 + 1 + s)
var vd_bk: [u8; 4849664];       // VD_BKCAP * 296: the block's records
@capacity(VD_BKCAP, drop) var vd_nbk: u64;
var vd_fv: [u8; 4096];          // 4096: a value
var vd_lst: [u8; 4096];         // 512 u64: a bucket's leaves, sorted
var vd_ub: [u8; 4096];          // 512 u64: a trie's touched buckets
var vd_fast: u64;               // argument 16: 1 the merges take the records unchecked (v2g_selfcheck 0)
var vd_fcan: u64;               // canary 48: NODE hashes wrong, 49: counts wrong
var vd_fwords: [u8; 80] = "v2_dst flat installs=| checks=| taken=| dropped=| full=|";

@pre(a < VD_NA) fn vd_touch(a: u64, s: u64) -> u64 {
    if vd_tch_on == 0 {
        return 0;
    }
    store8(bufaddr(vd_tch) + a * (VD_NS + 1), 1);
    if s < VD_NS {
        store8(bufaddr(vd_tch) + a * (VD_NS + 1) + 1 + s, 1);
    }
    return 0;
}

fn vd_untouch() -> u64 {
    if vd_tch_on == 0 {
        return 0;
    }
    pf_zero(bufaddr(vd_tch), VD_NA * (VD_NS + 1));
    return 0;
}

// Account a's leaf value (its RLP) into out (4096 bytes): its length.
@span(out, 4096) @pre(a < VD_NA) fn vd_aval(a: u64, out: u64) -> u64 {
    let m2 = vd_acc(a);
    let pay = out + 1024;
    let o = rlp_put_u64_s(pay, 400, 0, load64(m2 + 8));
    if o > 400 {
        o = 400;
    }
    let o2 = rlp_put_uint_be_s(pay, 400, o, m2 + 16, 32);
    if o2 > 400 {
        o2 = 400;
    }
    o = o + o2;
    pf_w8(pay, 400, o, 0xa0);
    rlp_copy_from(pay, 400, o + 1, m2 + 112, 32, 0, 32);
    o = o + 33;
    pf_w8(pay, 400, o, 0xa0);
    rlp_copy_from(pay, 400, o + 1, m2 + 48, 32, 0, 32);
    o = o + 33;
    if vd_z(m2 + 80, 32) == 0 {
        pf_w8(pay, 400, o, 0xa1);
        pf_w8(pay, 400, o + 1, 0);
        rlp_copy_from(pay, 400, o + 2, m2 + 80, 32, 0, 32);
        o = o + 34;
    }
    if o > 400 {
        o = 400;
    }
    return mpt_wrap_s(out, 1024, 0, pay, o);
}

@span(return, 32) @pre(i < VD_NS) fn vd_fkey(kind: u64, i: u64) -> u64 {
    if kind == 0 {
        // i < VD_NA here (an account's index)
        return vd_ha(i % VD_NA);
    }
    return vd_hr(i);
}

// Leaf i's value (kind 0 account i, 1 owner a's slot i) into vd_fv.
@pre(a < VD_NA && i < VD_NS) fn vd_fval(kind: u64, a: u64, i: u64) -> u64 {
    if kind == 0 {
        return vd_aval(i % VD_NA, bufaddr(vd_fv));
    }
    return rlp_put_uint_be_s(bufaddr(vd_fv), 4096, 0, vd_slot(a, i), 32);
}

// Entry j of vd_lst (a leaf index below VD_NS, as vd_bsum stores them).
@pre(j < 512) fn vd_lget(j: u64) -> u64 {
    return load64(bufaddr(vd_lst) + 8 * j) % VD_NS;
}

// The model's record of bucket b at depth d (kind 0 the account trie, 1
// owner a's storage trie) at r (296 bytes).
@span(r, 296) @pre(a < VD_NA && d >= 1 && d <= 15) fn vd_bsum(kind: u64, a: u64, d: u64, b: u64, r: u64) -> u64 {
    pf_zero(r, 296);
    store64(r, kind);
    store64(r + 8, d);
    store64(r + 16, b);
    if kind == 1 {
        vd_cp(r + 24, vd_ha(a), 32);
    }
    let sh = 64 - 4 * d;
    let lim = VD_NA;
    if kind == 1 {
        lim = VD_NS;
    }
    let n = 0;
    let i = 0;
    while i < lim fuel 400 {
        let mem = 0;
        if kind == 0 {
            if i < VD_NA {
                mem = vd_exists(i);
            }
        } else if vd_z(vd_slot(a, i), 32) == 0 {
            mem = 1;
        }
        if mem == 1 && n < 512 && (v2_k8(vd_fkey(kind, i)) >> sh) == b {
            let j = n;
            while j > 0 && pf_cmp(vd_fkey(kind, vd_lget(j - 1)), vd_fkey(kind, i)) == 2 fuel 512 {
                store64(bufaddr(vd_lst) + 8 * j, load64(bufaddr(vd_lst) + 8 * (j - 1)));
                j = j - 1;
            }
            store64(bufaddr(vd_lst) + 8 * j, i);
            n = n + 1;
        }
        i = i + 1;
    }
    let s = r + 56;
    if n == 0 {
        return 0;
    }
    let i0 = vd_lget(0);
    if n == 1 {
        vd_cp(s + 32, vd_fkey(kind, i0), 32);
        store8(s + 64, 1);
        store8(s + 65, 64);
        store8(s + 66, 1);
        store8(s + 68, 1);
        let vl = vd_fval(kind, a, i0);
        store64(r + 136, vl);
        rlp_copy_from(r, 296, 144, bufaddr(vd_fv), 4096, 0, vl);
        return 0;
    }
    let lcp = pf_lcpn(vd_fkey(kind, i0), vd_fkey(kind, vd_lget(n - 1)));
    if lcp > 64 {
        lcp = 64;
    }
    mm_reset();
    let q = 0;
    while q < n fuel 512 {
        let li = vd_lget(q);
        let vl2 = vd_fval(kind, a, li);
        if vl2 > 4096 {
            vl2 = 4096;
        }
        let nib = vd_nibs(vd_fkey(kind, li));
        mm_put(nib + lcp, 64 - lcp, bufaddr(vd_fv), vl2);
        q = q + 1;
    }
    mm_root(s);
    vd_cp(s + 32, vd_fkey(kind, i0), 32);
    store8(s + 64, 2);
    store8(s + 65, lcp);
    store8(s + 66, 1);
    pf_w32(s, 80, 68, n);
    return 0;
}

// Bucket b into the trie's touched list (vd_ub, nu of them): the new count.
fn vd_uadd(nu: u64, b: u64) -> u64 {
    let i = 0;
    while i < nu && i < 512 fuel 512 {
        if load64(bufaddr(vd_ub) + 8 * i) == b {
            return nu;
        }
        i = i + 1;
    }
    if nu >= 512 {
        return nu;
    }
    store64(bufaddr(vd_ub) + 8 * nu, b);
    return nu + 1;
}

@span(return, 296) fn vd_rec() -> u64 {
    if vd_nbk >= VD_BKCAP {
        vd_ok(0, 93);
        return bufaddr(vd_bk);
    }
    let r = bufaddr(vd_bk) + 296 * vd_nbk;
    vd_nbk = vd_nbk + 1;
    return r;
}

// Block blk's records handed to v2 (v2g_buckets), from the model's state
// (its storage roots as vd_ref_root left them).
fn vd_flat(blk: u64) -> u64 {
    vd_nbk = 0;
    let d0 = v2_tr_d(v2_trp(0));
    if d0 >= 1 && d0 <= 15 {
        let nu = 0;
        let a = 0;
        while a < VD_NA fuel VD_NA {
            if load8(bufaddr(vd_tch) + a * (VD_NS + 1)) == 1 {
                nu = vd_uadd(nu, v2_k8(vd_ha(a)) >> (64 - 4 * d0));
            }
            a = a + 1;
        }
        let k = 0;
        while k < nu && k < 512 fuel 512 {
            vd_bsum(0, 0, d0, load64(bufaddr(vd_ub) + 8 * k), vd_rec());
            k = k + 1;
        }
    }
    let a2 = 0;
    while a2 < VD_NA fuel VD_NA {
        let t = v2_trie_find(vd_ha(a2));
        let d = 0;
        if t != V2_NONE {
            d = v2_tr_d(v2_trp(t));
        }
        if d >= 1 && d <= 15 {
            let nu2 = 0;
            let s = 0;
            while s < VD_NS fuel VD_NS {
                if load8(bufaddr(vd_tch) + a2 * (VD_NS + 1) + 1 + s) == 1 {
                    nu2 = vd_uadd(nu2, v2_k8(vd_hr(s)) >> (64 - 4 * d));
                }
                s = s + 1;
            }
            let k2 = 0;
            while k2 < nu2 && k2 < 512 fuel 512 {
                vd_bsum(1, a2, d, load64(bufaddr(vd_ub) + 8 * k2), vd_rec());
                k2 = k2 + 1;
            }
            if nu2 > 0 && d < 6 {
                // a decoy: the same index at the next depth (dropped)
                vd_bsum(1, a2, d + 1, load64(bufaddr(vd_ub)), vd_rec());
            }
        }
        a2 = a2 + 1;
    }
    if vd_fcan != 0 {
        let i = 0;
        while i < vd_nbk fuel VD_BKCAP {
            let r = bufaddr(vd_bk) + 296 * i;
            let kind = load8(r + 120);
            if vd_fcan == 1 && kind == 2 {
                store8(r + 56, (load8(r + 56) ^ 1) & 255);
            }
            if vd_fcan == 2 && kind != 0 {
                store8(r + 124, (load8(r + 124) + 1) & 255);
            }
            i = i + 1;
        }
    }
    vd_ok(v2g_buckets(blk, bufaddr(vd_bk), 296 * vd_nbk) == 0, 92);
    return 0;
}

fn vd_fstats() -> u64 {
    let i = 0;
    let w = 0;
    while i < 5 fuel 5 {
        let it = 0;
        while it < 80 && w < 80 && vd_fwords[w] != '|' fuel 80 {
            put(vd_fwords[w]);
            w = w + 1;
            it = it + 1;
        }
        if w < 80 {
            w = w + 1;
        }
        put_num(v2f_stat(i));
        i = i + 1;
    }
    put(10);
    flush();
    return 0;
}


@total fn vd_mix(h: u64, w: u64) -> u64 {
    let x = wmul(h ^ w, 0x9E3779B97F4A7C15);
    return x ^ (x >> 29);
}

fn vd_mix32(h: u64, p: u64) -> u64 {
    let x = vd_mix(h, load64(p));
    x = vd_mix(x, load64(p + 8));
    x = vd_mix(x, load64(p + 16));
    return vd_mix(x, load64(p + 24));
}

// The model's digest: every account's fields and, when it exists, its
// slots (the committed state after the last commit).
fn vd_digest_model() -> u64 {
    let h = 7;
    let a = 0;
    while a < VD_NA fuel VD_NA {
        let m = vd_acc(a);
        let ex = load64(m);
        h = vd_mix(h, ex);
        if ex == 1 {
            h = vd_mix(h, load64(m + 8));
            h = vd_mix32(h, m + 16);
            h = vd_mix32(h, m + 48);
            h = vd_mix32(h, m + 80);
            let s = 0;
            while s < VD_NS fuel VD_NS {
                h = vd_mix32(h, vd_slot(a, s));
                s = s + 1;
            }
        }
        a = a + 1;
    }
    return h;
}

// The same digest from the store's reads.
fn vd_digest_store() -> u64 {
    let dst = bufaddr(vd_tmp) + 2200;
    let v = bufaddr(vd_tmp) + 2400;
    let h = 7;
    let a = 0;
    while a < VD_NA fuel VD_NA {
        let ex = v2_account(vd_ad(a), dst);
        h = vd_mix(h, ex);
        if ex == 1 {
            h = vd_mix(h, load64(dst));
            h = vd_mix32(h, dst + 8);
            h = vd_mix32(h, dst + 40);
            h = vd_mix32(h, dst + 104);
            let s = 0;
            while s < VD_NS fuel VD_NS {
                v2_slot(vd_ad(a), vd_rw(s), v);
                h = vd_mix32(h, v);
                vd_reads = wadd(vd_reads, 1);
                s = s + 1;
            }
        }
        a = a + 1;
    }
    return h;
}

// Layer id's slot entries (owner, slot, value), as one digest.
fn vd_digest_slots(id: u64) -> u64 {
    let h = 11;
    let n = v2l_id_ns(id);
    let i = 0;
    while i < n && i < 1048576 fuel 1048576 {
        let e = v2l_id_se(id, i);
        h = vd_mix32(h, e);
        h = vd_mix32(h, e + 32);
        h = vd_mix32(h, e + 64);
        i = i + 1;
    }
    return vd_mix(h, n);
}

// The node, after block b's commit: the model's digest for it.
fn vd_dig_put(b: u64) -> u64 {
    if vd_dig == 0 {
        return 0;
    }
    let d = vd_digb();
    let o = 16 * (b % 2048);
    store64(d + o + 8, vd_digest_model());
    store64(d + o, wadd(b, 1));
    return 0;
}

// The digests shared with forked readers (65536 bytes, see vd_dig),
// mapped by vd_reader_fork before the first read.
@trusted("vd_dig is v2wd_shm(65536) whenever this runs: vd_reader_fork maps it before forking the readers that read it, and the node's callers check vd_dig != 0 first") @span(return, 65536) fn vd_digb() -> u64 {
    return vd_dig;
}

// In a reader: block b's digest as the node published it (it waits up to
// a second for it), or V2_NONE.
fn vd_dig_get(b: u64) -> u64 {
    let dg = vd_digb();
    let o = 16 * (b % 2048);
    let t = 0;
    while t < 500 fuel 500 {
        if load64(dg + o) == wadd(b, 1) {
            let d = load64(dg + o + 8);
            if load64(dg + o) == wadd(b, 1) {
                return d;
            }
        }
        v2wd_nap(2000);
        t = t + 1;
    }
    return V2_NONE;
}

// An advancing reader (see vd_rkind): exits 0 when every view it took
// matched and one came after an adoption, 4 when all matched without
// one, 1 on a mismatch, 3 when its slot or an advance failed.
fn vd_reader_adv(slot: u64, ppid: u64) -> u64 {
    v2wd_pdeath(ppid);
    if (slot & 1) == 1 {
        // half of them load only the index on an advance, as the node's
        // readers do (store/v2.tl v2_rd_index_only)
        v2_rd_index_only();
    }
    let p = v2e_take(slot);
    if p == 0 {
        return v2wd_exit(3);
    }
    let g0 = v2_gen;
    let gens = 0;
    let bad = 0;
    let pb = V2_NONE;
    let pd = 0;
    let pc = 0;
    let vw = bufaddr(vd_tmp) + 3000;
    let k = 0;
    // until two adoptions were seen, at four views at least
    while k < VD_ADV && bad == 0 && (gens < 2 || k < 4 || (pc == 0 && k < 24)) fuel VD_ADV {
        let sq = v2l_view_seq();
        let w = 0;
        while w < 500 && v2l_view_seq() == sq fuel 500 {
            v2wd_nap(2000);
            w = w + 1;
        }
        if v2e_advance(slot) != 0 {
            bad = 3;
        } else {
            if v2_gen != g0 {
                gens = wadd(gens, 1);
                g0 = v2_gen;
            }
            v2e_view(vw);
            let top = load64(vw + 40);
            let d = vd_dig_get(top);
            if d != V2_NONE && d != vd_digest_store() {
                bad = 1;
            }
            // the pending layer, then the same block as a layer
            let n = v2l_count();
            if pb != V2_NONE {
                let l = 0;
                while l < n && l < 4096 fuel 4096 {
                    if v2l_block(l) == pb {
                        if vd_digest_slots(v2l_id(l)) != pd {
                            bad = 1;
                        } else {
                            pc = wadd(pc, 1);
                        }
                        pb = V2_NONE;
                    }
                    l = l + 1;
                }
            }
            let pid = load64(vw + 24);
            if pb == V2_NONE && pid != 0 {
                pb = load64(vw + 32);
                pd = vd_digest_slots(pid - 1);
            }
        }
        k = k + 1;
    }
    store64(vd_digb() + 40000 + 8 * (slot % 64), pc);
    v2e_unpin(p);
    if bad != 0 {
        return v2wd_exit(bad);
    }
    if gens == 0 {
        return v2wd_exit(4);
    }
    return v2wd_exit(0);
}

// In a forked reader: its view is the store and the model at the fork;
// once two merges were adopted after it (or 10 s passed), every read is
// checked against that model. Exits 0 when all match (never returns).
fn vd_reader(slot: u64, ppid: u64) -> u64 {
    v2wd_pdeath(ppid);
    let p = v2e_take(slot);
    if p == 0 {
        return v2wd_exit(3);
    }
    let a0 = v2e_adoptions();
    let i = 0;
    while i < 5000 && v2e_adoptions() < wadd(a0, 2) fuel 5000 {
        v2wd_nap(2000);
        i = i + 1;
    }
    let f0 = vd_fail;
    vd_check_reads();
    let bad = 0;
    if vd_fail != f0 || v2_bad != 0 {
        bad = 1;
    }
    v2e_unpin(p);
    return v2wd_exit(bad);
}

// The forked reader, if any, reaped (wait 1: waiting for it; kill 1:
// killed first, its result ignored).
fn vd_reader_reap(wait: u64, kill: u64) -> u64 {
    if vd_rpid == 0 {
        return 0;
    }
    if kill == 1 {
        v2wd_kill(vd_rpid);
    }
    let st = v2wd_wait(vd_rpid, 1 - (wait & 1));
    if st == V2WD_RUN {
        return 0;
    }
    if vd_rcur == 1 {
        // an advancing reader
        if kill == 0 && st == 0 {
            vd_rfresh = wadd(vd_rfresh, 1);
        }
        if kill == 0 && st == 4 {
            st = 0;
        }
        if vd_dig != 0 {
            let pk = vd_digb() + 40000 + 8 * (vd_rslot % 64);
            vd_pchk = wadd(vd_pchk, load64(pk));
            store64(pk, 0);
        }
    }
    if kill == 0 && st != 0 {
        vd_rbad = wadd(vd_rbad, 1);
        vd_ok(0, 50);
    }
    if kill == 0 && st == 0 {
        vd_rgood = wadd(vd_rgood, 1);
    }
    v2e_release(vd_rslot);
    vd_rpid = 0;
    vd_rslot = 0;
    return 0;
}

// A reader forked now, when none runs (the model is the committed state).
fn vd_reader_fork() -> u64 {
    if vd_rpid != 0 || vd_file == 0 {
        return 0;
    }
    let slot = v2e_reserve();
    if slot == 0 {
        return 0;
    }
    if vd_dig == 0 {
        vd_dig = v2wd_shm(65536);
    }
    vd_rkind = 1 - vd_rkind;
    vd_rcur = vd_rkind;
    flush();
    let ppid = v2wd_getpid();
    let pid = v2wd_fork();
    if pid == 0 {
        if vd_rcur == 1 {
            vd_reader_adv(slot, ppid);
        } else {
            vd_reader(slot, ppid);
        }
        return 0;
    }
    vd_rpid = pid;
    vd_rslot = slot;
    vd_readers = wadd(vd_readers, 1);
    return 0;
}

var vd_mwords: [u8; 192] = "v2_dst merges forks=| adopts=| stalls=| retired=| readers=| checked=| fresh=| pending=| imports=| delta=| whole=| reread=| chunks=| rebuilt=|";

fn vd_mword(k: u64) -> u64 {
    let i = 0;
    let w = 0;
    while i < 192 && w < k fuel 192 {
        if vd_mwords[i] == '|' {
            w = w + 1;
        }
        i = i + 1;
    }
    while i < 192 && vd_mwords[i] != '|' && vd_mwords[i] != 0 fuel 192 {
        put(vd_mwords[i]);
        i = i + 1;
    }
    return 0;
}

var vd_gwords: [u8; 136] = "v2_dst given fins=| srgiven=| srunknown=| drops=| exports=| imports=| sums=| skipped=| loads=|";

// Modes G, H, I: store/v2_wal.tl's v2g_stat counters.
fn vd_gstats() -> u64 {
    let i = 0;
    let w = 0;
    while i < 9 fuel 9 {
        let it = 0;
        while it < 136 && w < 136 && vd_gwords[w] != '|' fuel 136 {
            put(vd_gwords[w]);
            w = w + 1;
            it = it + 1;
        }
        if w < 136 {
            w = w + 1;
        }
        let si = i;
        if i == 8 {
            si = 11;
        }
        put_num(v2g_stat(si));
        i = i + 1;
    }
    put(10);
    flush();
    return 0;
}

fn vd_mstats() -> u64 {
    vd_mword(0);
    put_num(v2m_stat(0));
    vd_mword(1);
    put_num(v2m_stat(1));
    vd_mword(2);
    put_num(v2m_stat(2));
    vd_mword(3);
    put_num(v2m_stat(3));
    vd_mword(4);
    put_num(vd_readers);
    vd_mword(5);
    put_num(vd_rgood);
    vd_mword(6);
    put_num(vd_rfresh);
    vd_mword(7);
    put_num(vd_pchk);
    vd_mword(8);
    put_num(wadd(v2k_stat(1), v2k_stat(9)));
    vd_mword(9);
    put_num(v2m_stat(5));
    vd_mword(10);
    put_num(v2m_stat(6));
    vd_mword(11);
    put_num(v2m_stat(7));
    vd_mword(12);
    put_num(v2m_stat(8));
    vd_mword(13);
    put_num(v2m_stat(11));
    put(10);
    flush();
    return 0;
}

// --- mode U / V: kept roots ----------------------------------------------------

const VD_KMAX = 8;
const VD_KS = 330000;           // a model state: accounts, slots, codes, ncode
var vd_kst: [u8; 2970000];      // VD_KMAX + 1 model states (slot VD_KMAX: committed)
var vd_kblk: [u64; 8];
@capacity(VD_KMAX, drop) var vd_kn: u64;
var vd_kkept: u64;
var vd_kfin: u64;
var vd_kfall: u64;
var vd_kpop: u64;
var vd_krefused: u64;

@span(return, VD_KS) @pre(i <= VD_KMAX) fn vd_kslot(i: u64) -> u64 {
    return bufaddr(vd_kst) + i * VD_KS;
}

@pre(i <= VD_KMAX) fn vd_kput(i: u64) -> u64 {
    let d = vd_kslot(i);
    vd_cp(d, bufaddr(vd_ma), VD_NA * VD_AE);
    vd_cp(d + VD_NA * VD_AE, bufaddr(vd_ms), VD_NA * VD_NS * 32);
    vd_cp(d + VD_NA * VD_AE + VD_NA * VD_NS * 32, bufaddr(vd_codes), 64 * 296);
    store64(d + VD_KS - 8, vd_ncode);
    return 0;
}

@pre(i <= VD_KMAX) fn vd_kget(i: u64) -> u64 {
    let d = vd_kslot(i);
    vd_cp(bufaddr(vd_ma), d, VD_NA * VD_AE);
    vd_cp(bufaddr(vd_ms), d + VD_NA * VD_AE, VD_NA * VD_NS * 32);
    vd_cp(bufaddr(vd_codes), d + VD_NA * VD_AE + VD_NA * VD_NS * 32, 64 * 296);
    let nc = load64(d + VD_KS - 8);
    if nc > 64 {
        nc = 64;
    }
    vd_ncode = nc;
    return 0;
}

// The model state at the top of the kept stack (or the committed one).
fn vd_ktop() -> u64 {
    if vd_kn == 0 {
        return vd_kget(VD_KMAX);
    }
    return vd_kget(vd_kn - 1);
}

// The top kept layer's index (vd_kn - 1 when vd_kn is 1..VD_KMAX, which
// every caller has: a layer waits).
fn vd_ktb() -> u64 {
    return (vd_kn + VD_KMAX - 1) % VD_KMAX;
}

// Every account and slot of the model staged (a block's whole state over
// the committed one), the codes too.
fn vd_kstage_all() -> u64 {
    let a = 0;
    while a < VD_NA fuel VD_NA {
        let m = vd_acc(a);
        let addr = vd_ad(a);
        vd_ok(v2_del_account(addr) == 0, 60);
        if load64(m) == 1 {
            vd_ok(v2_put_account(addr, load64(m + 8), m + 16, m + 48, m + 80) == 0, 61);
            let s = 0;
            while s < VD_NS fuel VD_NS {
                let v = vd_slot(a, s);
                if vd_z(v, 32) == 0 {
                    vd_ok(v2_put_slot(addr, vd_rw(s), v) == 0, 62);
                }
                s = s + 1;
            }
        }
        a = a + 1;
    }
    let c = 0;
    while c < vd_ncode fuel 64 {
        let e = vd_code(c);
        vd_ok(v2_put_code(e + 8, e + 40, vd_clen(e)) == 0, 63);
        c = c + 1;
    }
    return 0;
}

// The kept stack emptied in the store and the model (a reopen, a crash).
fn vd_kclear() -> u64 {
    vd_kn = 0;
    vd_kget(VD_KMAX);
    return 0;
}

// After a reopen: the store's state is the committed model state or (in
// flight) pend's block; the model follows, every read checked.
fn vd_kreopen(b: u64, inflight: u64) -> u64 {
    vd_close();
    let orc = vd_open();
    vd_ok(orc == 0, 64);
    if orc != 0 {
        return 0;
    }
    if inflight <= VD_KMAX && v2_block() == b {
        vd_kget(inflight);
        vd_kput(VD_KMAX);
    }
    vd_kclear();
    let root = bufaddr(vd_tmp) + 2048;
    let want = bufaddr(vd_tmp) + 2080;
    v2_root(root);
    vd_ref_root(want);
    vd_ok(vd_eq(root, want, 32), 65);
    vd_check_reads();
    return 0;
}

fn vd_kept_run(seed: u64, blocks: u64, crash: u64) -> u64 {
    vd_kput(VD_KMAX);
    vd_kn = 0;
    let root = bufaddr(vd_tmp) + 2048;
    let want = bufaddr(vd_tmp) + 2080;
    let b = 1;
    while b <= blocks && b <= 100000 fuel 100000 {
        // pop the top kept layers now and then (a switch to another parent)
        if vd_kn > 0 && vd_below(7) == 0 {
            let k = 1 + vd_below(vd_kn) % vd_kn;
            let j = 0;
            while j < k fuel VD_KMAX {
                vd_ok(v2_unfin_pop() == 0, 66);
                if vd_kn > 0 {
                    vd_kn = vd_kn - 1;
                }
                vd_kpop = wadd(vd_kpop, 1);
                j = j + 1;
            }
            vd_ok(v2_unfin() == vd_kn, 67);
        }
        vd_ktop();
        vd_block();
        // a layer kept before its root gets it now, with the next batch
        // staged (mode w)
        v2k_xattach();
        if v2k_xk == 1 {
            // the batch restaged from the pending layer it is published as,
            // as a sealer process stages it (store/v2_wal.tl v2_stage_pending)
            vd_ok(v2_pub_pending(b) == 0, 120);
            v2e_pend = v2l_pend;
            vd_ok(v2_stage_pending() == 0, 121);
        }
        let prc = v2_root_pending(root);
        vd_ref_root(want);
        vd_ok(prc == 0, 68);
        vd_ok(vd_eq(root, want, 32), 69);
        vd_roots = wadd(vd_roots, 1);
        if vd_below(8) == 0 {
            v2_abort();
        } else if vd_kn < VD_KMAX && v2_keep_root(b) != 0 {
            // refused (a wipe of an owner with a trie): not kept
            v2_abort();
            vd_krefused = wadd(vd_krefused, 1);
        } else if vd_kn < VD_KMAX {
            vd_kput(vd_kn);
            vd_kblk[vd_kn] = b;
            vd_kn = vd_kn + 1;
            vd_kkept = wadd(vd_kkept, 1);
            if vd_below(5) == 0 {
                vd_ktop();
                vd_check_reads_top();
            }
        } else {
            v2_abort();
        }
        // finalize the bottom kept layer, or drop them all and finalize it
        // from staging
        if vd_kn > 0 && (vd_kn >= 3 || vd_below(3) == 0) {
            let fb = vd_kblk[0];
            if crash == 1 && vd_below(3) == 0 {
                sd_crash_at = wadd(wadd(sd_ops, 1), vd_below(60));
            }
            let rc = 0;
            let fall = 0;
            v2k_xattach();
            if vd_below(5) == 0 {
                fall = 1;
                v2_unfin_drop();
                vd_kget(0);
                vd_kstage_all();
                rc = vd_commit(fb);
            } else {
                rc = v2_finalize_kept(fb);
            }
            if sd_crashed == 1 {
                vd_crashes = wadd(vd_crashes, 1);
                sd_crash();
                vd_kreopen(fb, 0);
            } else {
                sd_crash_at = 0;
                vd_ok(rc == 0, 71);
                vd_kget(0);
                vd_kput(VD_KMAX);
                let got = bufaddr(vd_tmp) + 2112;
                v2_root(got);
                vd_ref_root(want);
                vd_ok(vd_eq(got, want, 32), 72);
                vd_ok(v2_block() == fb, 73);
                if fall == 1 {
                    vd_kfall = wadd(vd_kfall, 1);
                    vd_kclear();
                } else {
                    vd_kfin = wadd(vd_kfin, 1);
                    let i = 1;
                    while i < vd_kn fuel VD_KMAX {
                        let d = vd_kslot(i - 1);
                        vd_cp(d, vd_kslot(i), VD_KS);
                        vd_kblk[i - 1] = vd_kblk[i];
                        i = i + 1;
                    }
                    if vd_kn > 0 {
                        vd_kn = vd_kn - 1;
                    }
                    vd_ok(v2_unfin() == vd_kn, 74);
                }
            }
        }
        if vd_below(12) == 0 {
            vd_kreopen(0, VD_KMAX + 1);
        }
        b = b + 1;
    }
    v2_unfin_drop();
    vd_kclear();
    vd_ok(v2w_close() == 0, 75);
    vd_kreopen(0, VD_KMAX + 1);
    put('k');
    put('e');
    put('p');
    put('t');
    put(' ');
    put_num(vd_kkept);
    put(' ');
    put_num(vd_kfin);
    put(' ');
    put_num(vd_kfall);
    put(' ');
    put_num(vd_kpop);
    put(' ');
    put_num(vd_krefused);
    put(10);
    return 0;
}

// --- mode p: the pipelined node's store (node/state_disk2_pipe.tl) ----------------
// Each block kept before its root (store/v2_wal.tl v2_keep_defer) as the
// waiting layer, the next block staged and executed over it, and the root
// attached after (v2_keep_attach) from an export made as the sealer makes
// it (v2_root_waiting: the layer hidden, its batch staged from it, rooted
// over the kept chain below it), either right after the keep (before the
// finalizations and merges that follow it) or before the next block; that
// root against mpt_mem's of the model. Some exports are refused (another
// block's: nothing changes) and the root made again into the other half.
// Reads go through the waiting layer (nonce, balance, slots), and after the
// attach the layer's storage roots are the model's. The bottom kept layer
// is finalized under a waiting one, or every layer dropped and the bottom
// block finalized from staging; pops take the waiting layer too; reopens
// drop it. Some blocks are rooted and kept as before, some aborted.
// Canary 60 (v2k_canary 2: the waiting layer rooted with it in view) must
// be caught. The attach never writes the account entries a forked reader
// may be reading: the rooted ones go to a new place in the arena and the
// layer names it with one store (canary 61: in place, must be caught).
var vd_pw: u64;                 // 1: the top kept layer waits for its root
var vd_px: u64;                 // its export: 0 none, else 1 + the half
var vd_pdef: u64;
var vd_patt: u64;
var vd_pref: u64;
var vd_pearly: u64;
var vd_pwrd: u64;

// The waiting layer's root made as a sealer makes it, into a half: 1 + h.
fn vd_pexport(b: u64, h: u64) -> u64 {
    vd_ev('X', b);
    let r = bufaddr(vd_tmp) + 6040;
    let rc = v2_root_waiting(b, h, r);
    vd_ok(rc == 0, 130);
    vd_ok(vd_eq(r, bufaddr(vd_tmp) + 6000, 32), 131);
    vd_roots = wadd(vd_roots, 1);
    return (h & 1) + 1;
}

// The waiting layer's account entries (the top kept layer's) copied to
// vd_tmp + 6400 (VD_NA entries at most): the arena offset they were read at.
fn vd_psnap() -> u64 {
    let l = wadd(wadd(v2l_fcount(), v2_unfin()), 18446744073709551615);
    let na = v2l_na(l);
    vd_ok(na <= VD_NA + 8, 143);
    let i = 0;
    while i < na && i < 32 fuel 32 {
        vd_cp(bufaddr(vd_tmp) + 6400 + V2L_AE * i, v2l_ae(l, i), V2L_AE);
        i = i + 1;
    }
    return pf_r64(v2l_tp(l), V2L_TE, 32);
}

// After an attach: the entries a reader could have been reading (at the
// offset vd_psnap saw) are as they were (the rooted ones went elsewhere),
// and the layer names the new place.
fn vd_pflip(l: u64, off: u64, na: u64) -> u64 {
    vd_ok(pf_r64(v2l_tp(l), V2L_TE, 32) != off, 144);
    let i = 0;
    while i < na && i < 32 fuel 32 {
        vd_ok(vd_eq(bufaddr(vd_tmp) + 6400 + V2L_AE * i, v2l_at(wadd(off, V2L_AE * i), V2L_AE), V2L_AE), 145);
        i = i + 1;
    }
    return 0;
}

// The waiting layer (block b's) given its root; staged 1 when the next
// block's batch is staged (the root cannot be made again then: the node
// makes it with nothing staged).
fn vd_pattach(b: u64, staged: u64) -> u64 {
    vd_ok(vd_px != 0, 132);
    let h = 0;
    if vd_px != 0 {
        h = (vd_px - 1) & 1;
    }
    if staged == 0 && vd_below(4) == 0 {
        // a refused export (not this block's): nothing changes, and the
        // root is made again into the other half
        let p = v2_seg_buf(h);
        store64(p + 64, wadd(b, 1000000));
        vd_ok(v2_keep_attach(b, h) == 9, 133);
        vd_ok(v2_keep_waiting() == 1, 134);
        vd_pref = wadd(vd_pref, 1);
        vd_ev('R', b);
        h = 1 - h;
        vd_pexport(b, h);
    }
    vd_ev('A', b);
    let l = wadd(wadd(v2l_fcount(), v2_unfin()), 18446744073709551615);
    let na = v2l_na(l);
    let off = vd_psnap();
    vd_ok(v2_keep_attach(b, h) == 0, 135);
    vd_pflip(l, off, na);
    vd_ok(v2_keep_waiting() == 0, 136);
    let got = bufaddr(vd_tmp) + 6080;
    v2_unfin_root(got);
    vd_ok(vd_eq(got, bufaddr(vd_tmp) + 6000, 32), 137);
    vd_pw = 0;
    vd_px = 0;
    vd_patt = wadd(vd_patt, 1);
    return 0;
}

// Every account of the model's top state read from the store: its storage
// root too (the attached layer's rooted fields).
fn vd_psroots() -> u64 {
    vd_ktop();
    let dst = bufaddr(vd_tmp) + 6200;
    let a = 0;
    while a < VD_NA fuel VD_NA {
        let m = vd_acc(a);
        if load64(m) == 1 {
            vd_ok(v2_account(vd_ad(a), dst) == 1, 138);
            vd_ok(vd_eq(dst + 72, m + 112, 32), 139);
        }
        a = a + 1;
    }
    return 0;
}

fn vd_pipe_run(seed: u64, blocks: u64, crash: u64) -> u64 {
    vd_kput(VD_KMAX);
    vd_kn = 0;
    vd_pw = 0;
    vd_px = 0;
    let root = bufaddr(vd_tmp) + 2048;
    let want = bufaddr(vd_tmp) + 2080;
    let b = 1;
    while b <= blocks && b <= 100000 fuel 100000 {
        // pop the top kept layers now and then (the waiting one too)
        if vd_kn > 0 && vd_below(7) == 0 {
            let k = 1 + vd_below(vd_kn) % vd_kn;
            let j = 0;
            while j < k fuel VD_KMAX {
                vd_ok(v2_unfin_pop() == 0, 66);
                if vd_kn > 0 {
                    vd_kn = vd_kn - 1;
                }
                vd_kpop = wadd(vd_kpop, 1);
                j = j + 1;
            }
            vd_ok(v2_unfin() == vd_kn, 67);
            vd_ev('O', k);
            vd_pw = 0;
            vd_px = 0;
            vd_ok(v2_keep_waiting() == 0, 140);
        }
        if vd_pw == 1 {
            // reads through the waiting layer
            if vd_below(3) == 0 {
                vd_ktop();
                vd_check_reads_top();
                vd_pwrd = wadd(vd_pwrd, 1);
            }
            // the sealer's root, if it was not made right after the keep
            if vd_px == 0 {
                vd_px = vd_pexport(vd_kblk[vd_ktb()], vd_below(2));
            }
            // attached before the next block is staged, or after
            if vd_below(3) == 0 {
                vd_pattach(vd_kblk[vd_ktb()], 0);
                vd_psroots();
            }
        }
        vd_ktop();
        vd_block();
        vd_ev('B', b);
        if vd_pw == 1 {
            vd_pattach(vd_kblk[vd_ktb()], 1);
        }
        let r = vd_below(8);
        if r == 0 {
            v2_abort();
            vd_ev('a', b);
        } else if r == 1 || vd_kn >= VD_KMAX {
            // rooted here and kept, as without the pipeline
            let prc = v2_root_pending(root);
            vd_ref_root(want);
            vd_ok(prc == 0, 68);
            vd_ok(vd_eq(root, want, 32), 69);
            vd_roots = wadd(vd_roots, 1);
            vd_ev('N', b);
            if vd_kn < VD_KMAX && v2_keep_root(b) == 0 {
                vd_kput(vd_kn);
                vd_kblk[vd_kn] = b;
                vd_kn = vd_kn + 1;
                vd_kkept = wadd(vd_kkept, 1);
            } else {
                v2_abort();
                vd_krefused = wadd(vd_krefused, 1);
            }
        } else {
            // kept before its root
            vd_ref_root(bufaddr(vd_tmp) + 6000);
            if vd_kn < VD_KMAX && v2_keep_defer(b) == 0 {
                vd_kput(vd_kn);
                vd_kblk[vd_kn] = b;
                vd_kn = vd_kn + 1;
                vd_kkept = wadd(vd_kkept, 1);
                vd_pdef = wadd(vd_pdef, 1);
                vd_ev('W', b);
                vd_pw = 1;
                vd_px = 0;
                vd_ok(v2_keep_waiting() == 1, 141);
                if vd_below(2) == 0 {
                    vd_px = vd_pexport(b, vd_below(2));
                    vd_pearly = wadd(vd_pearly, 1);
                }
            } else {
                // refused (a wipe: such a batch is rooted as before)
                v2_abort();
                vd_krefused = wadd(vd_krefused, 1);
            }
        }
        // finalize the bottom kept layer (under a waiting one), or drop them
        // all and finalize it from staging
        if vd_kn > 0 && (vd_kn >= 3 || vd_below(3) == 0) {
            if vd_pw == 1 && vd_kn == 1 {
                // the node never finalizes a layer before its root
                if vd_px == 0 {
                    vd_px = vd_pexport(vd_kblk[0], vd_below(2));
                }
                vd_pattach(vd_kblk[0], 0);
            }
            let fb = vd_kblk[0];
            vd_ev('F', fb);
            if crash == 1 && vd_below(3) == 0 {
                sd_crash_at = wadd(wadd(sd_ops, 1), vd_below(60));
            }
            let rc = 0;
            let fall = 0;
            if vd_below(5) == 0 {
                fall = 1;
                vd_ev('f', fb);
                v2_unfin_drop();
                vd_pw = 0;
                vd_px = 0;
                vd_kget(0);
                vd_kstage_all();
                rc = vd_commit(fb);
            } else {
                rc = v2_finalize_kept(fb);
            }
            if sd_crashed == 1 {
                vd_crashes = wadd(vd_crashes, 1);
                sd_crash();
                vd_kreopen(fb, 0);
                vd_pw = 0;
                vd_px = 0;
            } else {
                sd_crash_at = 0;
                vd_ok(rc == 0, 71);
                vd_kget(0);
                vd_kput(VD_KMAX);
                let got = bufaddr(vd_tmp) + 2112;
                v2_root(got);
                vd_ref_root(want);
                vd_ok(vd_eq(got, want, 32), 72);
                vd_ok(v2_block() == fb, 73);
                if fall == 1 {
                    vd_kfall = wadd(vd_kfall, 1);
                    vd_kclear();
                } else {
                    vd_kfin = wadd(vd_kfin, 1);
                    let i = 1;
                    while i < vd_kn fuel VD_KMAX {
                        let d = vd_kslot(i - 1);
                        vd_cp(d, vd_kslot(i), VD_KS);
                        vd_kblk[i - 1] = vd_kblk[i];
                        i = i + 1;
                    }
                    if vd_kn > 0 {
                        vd_kn = vd_kn - 1;
                    }
                    vd_ok(v2_unfin() == vd_kn, 74);
                }
            }
        }
        if vd_below(12) == 0 {
            vd_ev('Z', b);
            vd_kreopen(0, VD_KMAX + 1);
            vd_pw = 0;
            vd_px = 0;
            vd_ok(v2_keep_waiting() == 0, 142);
        }
        b = b + 1;
    }
    v2_unfin_drop();
    vd_kclear();
    vd_ok(v2w_close() == 0, 75);
    vd_kreopen(0, VD_KMAX + 1);
    put('p');
    put('i');
    put('p');
    put('e');
    put(' ');
    put_num(vd_pdef);
    put(' ');
    put_num(vd_patt);
    put(' ');
    put_num(vd_pearly);
    put(' ');
    put_num(vd_pref);
    put(' ');
    put_num(vd_pwrd);
    put(' ');
    put_num(vd_kfin);
    put(' ');
    put_num(vd_kfall);
    put(' ');
    put_num(vd_kpop);
    put(10);
    return 0;
}

// Reads against the model's top state (the kept layers included).
fn vd_check_reads_top() -> u64 {
    let f0 = vd_fail;
    let dst = bufaddr(vd_tmp) + 2200;
    let a = 0;
    while a < VD_NA fuel VD_NA {
        let m = vd_acc(a);
        let f = v2_account(vd_ad(a), dst);
        vd_reads = wadd(vd_reads, 1);
        vd_ok(f == load64(m), 76);
        if f == 1 && load64(m) == 1 {
            vd_ok(load64(dst) == load64(m + 8), 77);
            vd_ok(vd_eq(dst + 8, m + 16, 32), 78);
        }
        let s = 0;
        while s < VD_NS fuel VD_NS {
            let v = bufaddr(vd_tmp) + 2400;
            v2_slot(vd_ad(a), vd_rw(s), v);
            vd_reads = wadd(vd_reads, 1);
            if load64(m) == 1 {
                vd_ok(vd_eq(v, vd_slot(a, s), 32), 79);
            }
            s = s + 1;
        }
        a = a + 1;
    }
    if vd_fail < f0 {
        return 0;
    }
    return vd_fail - f0;
}

// The kill test (mode K): see the header.
fn vd_kill(seed: u64, blocks: u64, pre: u64) -> u64 {
    let plain = vd_arg(8, 0);
    let n = vd_argv(6, 4000);
    if n > 4000 {
        n = 4000;
    }
    vd_path[n] = 0;
    v2w_config(3 + seed % 5, 262144, 4194304);
    if plain == 1 {
        let crc = v2_create(bufaddr(vd_path), pre);
        v2_close();
        put('m');
        put('a');
        put('d');
        put('e');
        put(' ');
        put_num(crc);
        put(10);
        flush();
        return crc;
    }
    let orc = vd_open();
    if orc == 7 {
        orc = vd_create(pre);
    }
    if orc != 0 {
        put('o');
        put_num(orc);
        put(10);
        flush();
        return 2;
    }
    let got = v2_block();
    // the model through block got: every block staged and dropped
    let b = 1;
    while b <= got && b <= 100000 fuel 100000 {
        vd_rng = wadd(wadd(wmul(seed, 2654435761), wmul(b, 40503)), 12345);
        vd_block();
        v2_abort();
        vd_save();
        b = b + 1;
    }
    let f0 = vd_fail;
    vd_check_reads();
    put('o');
    put('p');
    put('e');
    put('n');
    put(' ');
    put_num(got);
    put(' ');
    if vd_fail == f0 {
        put('o');
        put('k');
    } else {
        put('F');
    }
    put(10);
    // the ring pre-written at this open (a WAL without an id yet)
    if v2wd_prewritten() > 0 {
        put('p');
        put('r');
        put('e');
        put('w');
        put('r');
        put('i');
        put('t');
        put('e');
        put(' ');
        put_num(v2wd_prewritten());
        put(10);
    }
    flush();
    b = 100001;
    if got < 100000 {
        b = got + 1;
    }
    while b <= blocks && b <= 100000 fuel 100000 {
        vd_rng = wadd(wadd(wmul(seed, 2654435761), wmul(b, 40503)), 12345);
        vd_block();
        let rc = vd_commit(b);
        if rc != 0 {
            put('r');
            put('c');
            put_num(rc);
            put(10);
            flush();
            return 2;
        }
        vd_save();
        put('a');
        put('c');
        put('k');
        put(' ');
        put_num(b);
        put(10);
        flush();
        b = b + 1;
    }
    vd_ok(v2w_close() == 0, 43);
    vd_mstats();
    put('d');
    put('o');
    put('n');
    put('e');
    put(10);
    flush();
    if vd_fail != 0 {
        return 1;
    }
    return 0;
}

// The argv intrinsic into vd_path: at most max bytes of argument i.
@trusted("the argv intrinsic: at most max bytes of argument i into the 4096-byte vd_path (every caller passes max <= 4000); its length") fn vd_argv(i: u64, max: u64) -> u64 {
    return argv(i, vd_path, 0, max);
}

fn vd_arg(i: u64, d: u64) -> u64 {
    if argc() <= i {
        return d;
    }
    let n = vd_argv(i, 64);
    let v = 0;
    let j = 0;
    while j < n && j < 64 fuel 64 {
        let c = vd_path[j];
        if c >= '0' && c <= '9' {
            v = wadd(wmul(v, 10), c - '0');
        }
        j = j + 1;
    }
    return v;
}

fn main() -> u64 {
    let mode = 'd';
    if argc() > 1 {
        vd_argv(1, 8);
        mode = vd_path[0];
    }
    let seed = vd_arg(2, 1);
    let blocks = vd_arg(3, 50);
    let bucket = vd_arg(4, 2);
    let pre = vd_arg(5, 1);
    let can = 0;
    if mode != 'K' {
        // (mode K's argument 6 is its path)
        can = vd_arg(6, 0);
    } else {
        can = vd_arg(10, 0);
    }
    if can == 41 {
        v2g_canary = 1;          // store/v2_merge.tl: the adoption (or the in-line import) skips the merge's summaries (modes G, H, I)
    } else if can == 42 {
        vd_gwrong = 1;           // a sixth of the given roots wrong: the merge or recovery must catch them
    } else if can == 43 {
        v2g_canary = 3;          // store/v2_wal.tl: a given finalization keeps a wiped owner's trie (retired: the merge's v2_commit_tries drops it)
    } else if can == 45 {
        v2g_canary = 5;          // store/v2_merge.tl: a given-roots merge makes and deepens no trie
    } else if can == 46 {
        v2g_canary = 6;          // store/v2_merge.tl: the adoption loads no trie the merge made (file runs)
    } else if can == 47 {
        v2g_canary = 7;          // store/v2_merge.tl: the adoption keeps a trie the merge made again at its depth (file runs)
    } else if can == 48 {
        vd_fcan = 1;             // the records' NODE hashes wrong: the merge's root check (exit 116, with argument 16)
    } else if can == 49 {
        vd_fcan = 2;             // the records' counts wrong: the self-check (exit 119)
    } else if can == 50 {
        v2f_canary = 1;          // store/v2_root.tl: records count before their block is final, whatever the merge's newest block (exit 116, with argument 16)
    } else if can == 51 {
        v2f_canary = 2;          // store/v2_root.tl: a record of another depth kept and installed (exit 116, with argument 16)
    } else if can == 44 {
        vd_gsrbad = 1;           // a quarter of the storage roots passed wrong: the layer's account reads must catch them
    } else if can == 40 {
        v2k_canary = 1;          // store/v2_wal.tl: the import drops the accounts' rooted fields (mode u)
    } else if can == 60 {
        v2k_canary = 2;          // store/v2_wal.tl: the waiting layer rooted with it in view (mode p)
    } else if can == 61 {
        v2k_canary = 4;          // store/v2_wal.tl: attach rewrites the waiting layer's entries in place (mode p)
    } else if can == 62 {
        v2m_dxcan = 1;           // store/v2_merge.tl: the merger's delta omits a page it freed (file runs: v2m_dx_verify, exit 121)
    } else if can >= 30 {
        v2e_canary = can - 29;
    } else if can > 20 {
        v2l_canary = can - 20;
    } else if can > 10 {
        v2w_canary = can - 10;
    } else {
        v2_canary = can;
    }
    // every delta adoption checked against its superblock whole, every
    // index after each op list checked whole (store/v2_index.tl)
    v2m_dxchk = 1;
    v2x_check = 1;
    let rw = vd_arg(7, 1);
    v2r_use_ref(vd_arg(9, 0), vd_arg(8, 0));
    vd_orc = vd_arg(11, 0);
    v2r_test_kill(vd_arg(12, 0));
    vd_ahead = vd_arg(15, 0);
    // every merge rebuilds each bucket it takes a record for and checks
    // the record (store/v2_root.tl's self-check), unless argument 16 is 1
    vd_fast = vd_arg(16, 0);
    v2g_selfcheck = 1 - (vd_fast & 1);
    let mevery = vd_arg(13, 0);
    vd_dbg = vd_arg(17, 0);
    if vd_ahead == 1 {
        v2r_ah_config(1);
    }
    // last: vd_arg reads each argument through vd_path
    let file = 0;
    if argc() > 10 && mode != 'K' {
        let pn = vd_argv(10, 4000);
        if pn > 4000 {
            pn = 4000;
        }
        vd_path[pn] = 0;
        if pn != 1 || vd_path[0] != '0' {
            file = 1;
        }
    }
    if file == 0 {
        vd_path[0] = 0;
    }
    vd_file = file;
    // simdisk: workers forked for each round see its image; a file: once
    v2r_config(rw, 1 - file);
    vd_mode = mode;
    if mode == 'K' {
        vd_wal = 1;
        // the WAL pre-written at its first open, as the front's nodes run
        // (TL_V2_PREWRITE=1): recovery must read the zeros as the log's end
        v2w_prewrite = 1;
        mm_init();
        v2_config(bucket);
        v2_patch_checks(1);
        vd_rng = wadd(wmul(seed, 2654435761), 12345);
        let i0 = 0;
        while i0 < VD_NA fuel VD_NA {
            vd_rand32(vd_ad(i0), 12);
            st_keccak256(vd_ad(i0), 20, vd_ha(i0));
            i0 = i0 + 1;
        }
        i0 = 0;
        while i0 < VD_NS fuel VD_NS {
            store8(vd_rw(i0) + 30, i0 >> 8);
            store8(vd_rw(i0) + 31, i0 & 255);
            st_keccak256(vd_rw(i0), 32, vd_hr(i0));
            i0 = i0 + 1;
        }
        v2r_config(1, 0);
        return vd_kill(seed, blocks, pre);
    }
    let kmode = 0;
    let pmode = 0;
    if mode == 'p' || mode == 'P' {
        // the pipelined node's store: U (P: V) with blocks kept before their
        // roots, rooted as a sealer roots them and attached later
        pmode = 1;
        if mode == 'p' {
            mode = 'U';
        } else {
            mode = 'V';
        }
    }
    if mode == 'w' {
        // U with every block kept before its root and given it after
        // (store/v2_wal.tl v2_keep_defer, v2_keep_attach)
        v2k_xk = 2;
        mode = 'U';
    }
    if mode == 'u' {
        // U with every keep's root exported, undone and imported again
        // (store/v2_wal.tl v2k_xk: the node taking a root another process made)
        v2k_xk = 1;
        mode = 'U';
    }
    if mode == 'U' || mode == 'V' {
        kmode = 1;
        if mode == 'V' {
            kmode = 2;
            mode = 'C';
        } else {
            mode = 'D';
        }
    }
    if mode == 'Y' {
        // root-ahead over kept layers (vd_ahead_pop): the WAL's layers
        vd_wal = 1;
        v2wd_reserve(8388608);
        v2w_config(8, 1073741824, 0);
    }
    if mode == 'G' || mode == 'H' || mode == 'I' {
        // given roots (store/v2_wal.tl v2_finalize_given): D (G, H) and C
        // (I); G and I export, undo and import each in-line merge's
        // summaries (the forked merger's path), H leaves storage roots
        // unknown
        vd_given = 1;
        if mode == 'H' {
            vd_given = 2;
        } else {
            v2g_xk = 1;
        }
        if mode == 'I' {
            mode = 'C';
        } else {
            mode = 'D';
        }
    }
    if mode == 'D' || mode == 'C' || mode == 'X' {
        vd_wal = 1;
        mode = mode + 32;
        v2wd_reserve(8388608);
        v2w_config(1 + seed % 7, 65536 + (seed % 3) * 262144, 0);
        if mevery != 0 {
            v2w_config(mevery, 1073741824, 0);
        }
        if file == 0 {
            vd_path[0] = 0;
        }
    }
    vd_rng = wadd(wmul(seed, 2654435761), 12345);
    mm_init();
    v2_config(bucket);
    v2_patch_checks(1);
    vd_tch_on = 1;
    let i = 0;
    while i < VD_NA fuel VD_NA {
        vd_rand32(vd_ad(i), 12);
        i = i + 1;
    }
    sd_init(VD_SIM, seed);
    sd_faults = 1;
    if mode == 'x' {
        sd_rot_pct = 30;
        sd_mis_pct = 30;
    }
    if mode == 'c' || mode == 'x' {
        v2_config_failstop(0);
    }
    vd_ok(vd_create(pre) == 0, 30);
    i = 0;
    while i < VD_NA fuel VD_NA {
        st_keccak256(vd_ad(i), 20, vd_ha(i));
        i = i + 1;
    }
    i = 0;
    while i < VD_NS fuel VD_NS {
        store8(vd_rw(i) + 30, i >> 8);
        store8(vd_rw(i) + 31, i & 255);
        st_keccak256(vd_rw(i), 32, vd_hr(i));
        i = i + 1;
    }
    vd_save();
    if kmode != 0 && pmode == 1 {
        vd_pipe_run(seed, blocks, kmode - 1);
        blocks = 0;
    } else if kmode != 0 {
        vd_kept_run(seed, blocks, kmode - 1);
        blocks = 0;
    }
    if mode == 'A' {
        vd_ahead_unit();
        blocks = 5;
    }
    if mode == 'Y' {
        vd_ahead_pop();
        blocks = 4;
    }
    let root = bufaddr(vd_tmp) + 2048;
    let want = bufaddr(vd_tmp) + 2080;
    let pend = bufaddr(vd_tmp) + 2160;
    let b = 1;
    if mode == 'A' {
        b = 6;
    }
    if mode == 'Y' {
        b = 5;
    }
    while b <= blocks && b <= 100000 fuel 100000 {
        vd_restore();
        vd_block();
        if vd_below(8) == 0 {
            // an aborted block: the model goes back
            if vd_given == 0 {
                v2_root_pending(root);
            } else {
                // its records handed, as r3 would before a finalization
                // that never comes: v2 must not keep them (canary 50)
                vd_ref_root(want);
                vd_flat(b);
            }
            v2_abort();
            vd_restore();
            if v2f_canary == 1 && vd_below(4) == 0 {
                // a close merges the finalized layers with the aborted
                // block's records handed (canary 50: taken, past the
                // merge's newest block; only then, so every other run
                // keeps its random sequence)
                vd_reader_reap(1, 1);
                vd_ok(v2w_close() == 0, 94);
                vd_ok(vd_open() == 0, 95);
            }
            vd_block();
        }
        let prc = 0;
        if vd_given == 0 {
            prc = v2_root_pending(root);
        }
        vd_ref_root(want);
        if vd_given != 0 {
            // no v2 root: the model's is given (vd_commit_given)
            vd_cp(root, want, 32);
        }
        if mode == 'x' && v2_bad != 0 {
            // damage read while rooting: reported
            vd_detected = wadd(vd_detected, 1);
            vd_fresh(wadd(wmul(seed, 7919), b), pre);
            vd_block();
            prc = v2_root_pending(root);
            vd_ref_root(want);
        }
        vd_ok(prc == 0, 31);
        vd_ok(vd_eq(root, want, 32), 32);
        vd_cp(pend, want, 32);
        vd_roots = wadd(vd_roots, 1);
        if vd_wal == 1 && vd_file == 1 && vd_below(2) == 0 {
            // the batch published for readers before it is final
            vd_ok(v2_pub_pending(b) == 0, 55);
            if vd_rpid != 0 && vd_rcur == 1 {
                // room for an advancing reader to take a view that names it
                v2wd_nap(4000);
            }
        }
        if (mode == 'c' || mode == 'x') && vd_below(3) == 0 {
            sd_crash_at = wadd(wadd(sd_ops, 1), vd_below(80));
            if vd_arg(14, 0) != 0 {
                sd_crash_at = wadd(sd_ops, vd_arg(14, 0));
            }
        }
        let ack = v2_block();
        let rc = vd_commit(b);
        if sd_crashed == 1 {
            vd_crashes = wadd(vd_crashes, 1);
            sd_crash();
            let damaged = sd_flag(6) | sd_flag(7);
            vd_close();
            let orc = vd_open();
            let f0 = vd_fail;
            if orc == 0 {
                let got = bufaddr(vd_tmp) + 2112;
                v2_root(got);
                // the block number too: a block of codes alone keeps the root
                if vd_eq(got, pend, 32) == 1 && v2_block() == b {
                    vd_save();
                } else {
                    vd_restore();
                }
                vd_check_reads();
            }
            if damaged != 0 && (orc != 0 || v2_bad != 0) {
                // reported damage: never a silent wrong state
                vd_fail = f0;
                vd_detected = wadd(vd_detected, 1);
                vd_fresh(wadd(wmul(seed, 7919), b), pre);
            } else if damaged != 0 && orc == 0 && v2_bad == 0 && ack >= 1 && v2_block() == ack - 1 && vd_wal == 1 && v2w_tail_named() == 1 {
                // the documented residual (docs/DISK_NODE.md 5): exactly the
                // last acknowledged block lost, its record named by a header
                // but damaged in both copies past the mend, with no trace
                // of the next record; counted apart, never a failure. Any
                // other loss still fails.
                vd_fail = f0;
                vd_resid = wadd(vd_resid, 1);
                vd_fresh(wadd(wmul(seed, 7919), b), pre);
            } else {
                vd_ok(orc == 0, 34);
                vd_ok(v2_bad == 0, 36);
            }
        } else if mode == 'x' && rc == 2 && v2_bad != 0 {
            sd_crash_at = 0;
            vd_detected = wadd(vd_detected, 1);
            vd_fresh(wadd(wmul(seed, 7919), b), pre);
        } else {
            sd_crash_at = 0;
            vd_ok(rc == 0, 37);
            if vd_orc == 1 {
                vd_oracle();
            }
            vd_save();
            if vd_wal == 1 && vd_file == 1 {
                vd_dig_put(b);
                vd_reader_reap(0, 0);
                if vd_below(12) == 0 {
                    vd_reader_fork();
                }
            }
            if vd_below(4) == 0 {
                let f1 = vd_fail;
                vd_check_reads();
                if mode == 'x' && v2_bad != 0 {
                    vd_fail = f1;
                    vd_detected = wadd(vd_detected, 1);
                    vd_fresh(wadd(wmul(seed, 7919), b), pre);
                }
            }
            if vd_below(10) == 0 {
                vd_reader_reap(1, 1);
                if vd_wal == 1 && vd_below(2) == 0 {
                    vd_ok(v2w_close() == 0, 41);
                } else {
                    vd_close();
                }
                let orc2 = vd_open();
                if mode == 'x' && (orc2 != 0 || v2_bad != 0) {
                    vd_detected = wadd(vd_detected, 1);
                    vd_fresh(wadd(wmul(seed, 7919), b), pre);
                } else {
                    vd_ok(orc2 == 0, 38);
                    vd_check_reads();
                }
            }
        }
        if vd_below(6) == 0 {
            let mb = bufaddr(vd_tmp) + 4000;
            store64(mb, b);
            store64(mb + 8, seed);
            vd_ok(v2_set_meta(mb, 16) == 0, 39);
        }
        b = b + 1;
    }
    sd_rot_pct = 0;
    sd_mis_pct = 0;
    vd_reader_reap(1, 0);
    if vd_wal == 1 {
        vd_ok(v2w_close() == 0, 42);
        vd_mstats();
        if vd_given != 0 {
            vd_gstats();
            vd_fstats();
        }
    } else {
        v2_close();
    }
    let orc3 = vd_open();
    if mode == 'x' && (orc3 != 0 || v2_bad != 0) {
        vd_detected = wadd(vd_detected, 1);
    } else {
        vd_ok(orc3 == 0, 40);
        vd_check_reads();
    }
    if rw > 1 {
        vd_word(11);
        put_num(v2r_stat(0));
        vd_word(12);
        put_num(v2r_stat(1));
        vd_word(13);
        put_num(v2r_stat(2));
        vd_word(14);
        put_num(v2r_stat(3));
        put(10);
    }
    if vd_ahead == 1 {
        vd_word(15);
        put_num(v2r_stat(12));
        vd_word(16);
        put_num(v2r_stat(13));
        vd_word(17);
        put_num(v2r_stat(14));
        vd_word(18);
        put_num(v2r_stat(15));
        put(10);
    }
    vd_word(0);
    put(vd_mode);
    vd_word(1);
    put_num(seed);
    vd_word(2);
    put_num(blocks);
    vd_word(3);
    put_num(vd_roots);
    vd_word(4);
    put_num(vd_reads);
    vd_word(5);
    put_num(vd_crashes);
    vd_word(6);
    put_num(vd_detected);
    if vd_resid != 0 {
        // the residual (a crash's damage on both copies of the last record)
        put(47);
        put_num(vd_resid);
    }
    vd_word(7);
    put_num(v2_stat(5));
    vd_word(8);
    put_num(v2_stat(3));
    vd_word(9);
    put_num(v2_stat(2));
    vd_word(10);
    put_num(vd_fail);
    put(10);
    flush();
    if vd_fail != 0 {
        return 1;
    }
    return 0;
}
