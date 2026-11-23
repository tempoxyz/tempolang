// kv_dst.tl: deterministic simulation test of kv.tl on simdisk.tl.
//
// Build: tlc build0 src-tl/rt.tl src-tl/store/kv_rng.tl
//   src-tl/store/simdisk.tl src-tl/store/kv.tl src-tl/store/drivers/kv_dst.tl
// Run: kv_dst [seeds [ops [mode [first_seed [ckpt [fsync [rot [mis
//   [partial [rec [gap [gapmask [strict [pool]]]]]]]]]]]]]]
// (defaults 200 2000 0 1 50 20 10 10 50 33 0 7 0 KD_POOL). pool is
// kv_config's node pool (a cache size for a store that evicts: small
// pools make eviction and dirty-budget checkpoints run under crashes). strict = 1: the
// store claims to detect media damage, so a rollback to a correct earlier
// prefix (k < acked) without reporting corruption is a violation too
// (counted as strict_rollbacks; the seed goes on from k). mode 0 checks the store;
// modes 1..7 are canaries that must produce violations: 1 commit without
// fsync, 2 replay of a commit whose checksum fails, 3 superblock before
// the snapshot fsync, 4 a lying-fsync device (half of all fsyncs), 5 freed
// pages reused early, 6 no scan past the replay stop point, 7 no page
// checksum verification (6 and 7 need bit-rot and misdirected writes). The
// crash mix, in percent: ckpt, the chance a checkpoint gets a crash aimed
// inside it (half at its 1st or 2nd fsync, half at one of its writes);
// fsync, the chance an ordinary crash is aimed at one of the next 4
// fsyncs instead of a uniform op in the next KD_GAP; rot and mis, the
// chance a crash also flips bits in written sectors or misdirects a
// pending write; partial, the chance the interrupted write got a prefix
// of its sectors out; rec, the chance recovery itself is crashed at one
// of its first 4 ops.
//
// Per seed: a random workload of puts and deletes over KD_T tables of
// KD_N keys of 0..64 bytes (32 and 64-byte hashed keys, short keys, and
// prefixes and zero-byte extensions of each other) with values of
// 0..1024 bytes, commits (block = commit number) and checkpoints. A third of
// the seeds use large batches (up to KV_BATCH_OPS records, ~40 KiB: a
// commit of many sectors written as several writes). After each crash:
// sd_crash() applies the fault model, kv_open() recovers (sometimes
// itself crashed, then recovered again), and the store is compared with
// the reference model (a plain array per key, and a journal of every
// acknowledged batch so the state after any earlier commit can be
// rebuilt):
//   (a) durability: k >= acked, every acknowledged commit present;
//   (b) atomicity: the state equals the model after exactly k commits
//       (a cursor walk of every table in the model's own byte order, the
//       live count, sampled gets, and seeks at and just past a key),
//       k = acked or acked + 1 when a commit was in flight;
//   (c) recovered seq and block number == k;
//   (d) idempotence: lose power again (no faults), recover, same state.
// When the crash corrupted media (bitrot, misdirected write) the store
// may only detect, not repair: kv_open() reporting corruption (it is then
// reformatted and the workload goes on) or a correct earlier state k <
// acked (a rollback) are allowed; any state that matches no commit
// prefix is a silent_corruption violation; a commit beyond acked
// recovered after an earlier rollback (a stale commit of the rolled-back
// suffix replayed) is a resurrected violation. A crash cycle that ends in an
// allowed outcome counts as survived. A violation prints one replayable
// line and ends that seed.
//
// Detection gaps (gap, the chance per crash, and gapmask, which kinds):
// after sd_crash() and before recovery the driver damages acknowledged
// state where only a store that binds what it reads to what it wrote can
// notice: 1 stale page, an overwritten tree page reverts to its old,
// once valid contents at the same address; 2 superblock fallback, the
// newest superblock reverts to the one it overwrote or gets a flipped
// bit, so only the older one looks valid; 4 newest-commit rot, a bit
// flips in the checksummed bytes of the newest acknowledged commit (when
// no checkpoint followed it). After such a crash the store must report
// corruption or recover exactly (k = acked, or acked + 1 with the commit
// in flight). A correct earlier prefix k < acked is an undetected_gap
// violation (counted as gap_missed; the seed goes on from k so the rate
// is measured), any other state silent_corruption. The fault table counts, per fault class, the
// power losses that exercised it and its events.

const KD_T = 4;
const KD_N = 1024;
const KD_KEYS = 4096;
const KD_E = 1040;
const KD_DISK = 8388608;
const KD_POOL = 4096;
const KD_BMAX = 256;
const KD_GAP = 100;
const KD_FUEL = 1073741824;
const KD_TEXT = 674;

var kd_text: [u8; 674] = "violation mode=| seed=| cycle=| kind=| acked=| seq=|\n|kv_dst mode=| seeds=| ops=| crashes=| survived=| violations=| recovery_crashes=| commits=| checkpoints=| truncates=| exact=| rollbacks=| detected=|recover_failed|durability|atomicity|idempotence|final| block=|silent_corruption|fault | events=|lost|applied|torn|garbage|reordered|lying_fsync|bitrot|misdirected|partial_write|scattered| ckpt_crashes=| big_commits=| power_losses=| crashes_with=|fault_table| reformats=|resurrected|verify_failed|stale_page|sb_fallback|newest_rot|undetected_gap| gaps=| gap_detected=| gap_exact=| gap_missed=| gap_skipped=| missed_stale=| missed_sb=| missed_rot=|rollback| strict_rollbacks=";
var kd_arg: [u8; 32];
var kd_keys: u64;
var kd_klen: u64;
var kd_ord: u64;
var kd_rank: u64;
var kd_ckey: u64;
var kd_model: u64;
var kd_bops: u64;
var kd_ov: u64;
var kd_tmp: u64;
var kd_rng: u64;
var kd_jr: u64;
var kd_jb: u64;
var kd_jn: u64;
@capacity(KD_BMAX, drop) var kd_bn: u64;   // full: the next op is a commit (never reached)
var kd_acked: u64;
var kd_mode: u64;
var kd_seed: u64;
var kd_cycle: u64;
var kd_crashes: u64;
var kd_survived: u64;
var kd_violations: u64;
var kd_rcrashes: u64;
var kd_exact: u64;
var kd_rollbacks: u64;
var kd_detected: u64;
var kd_reformats: u64;
var kd_ck_crashes: u64;
var kd_big: u64;
var kd_ck_bias: u64;
var kd_fs_bias: u64;
var kd_rc_bias: u64;
var kd_rolled: u64;
var kd_gap_pct: u64;
var kd_gap_mask: u64;
var kd_lc_ok: u64;
var kd_lc_off: u64;
var kd_gaps: u64;
var kd_gap_det: u64;
var kd_gap_exact: u64;
var kd_gap_missed: u64;
var kd_gap_skipped: u64;
var kd_gap_kind: u64;
var kd_strict: u64;
var kd_strict_rb: u64;
var kd_gap_mk: [u64; 3];

// Prints word id of kd_text (words are separated by '|').
fn kd_say(id: u64) -> u64 {
    let seg = 0;
    let i = 0;
    while i < KD_TEXT fuel KD_FUEL {
        let c = kd_text[i];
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

fn kd_arg_num(i: u64, dflt: u64) -> u64 {
    if i >= argc() {
        return dflt;
    }
    let n = argv(i, kd_arg, 0, 32);
    let v = 0;
    let j = 0;
    while j < n fuel 33 {
        let c = kd_arg[j];
        if c < '0' || c > '9' {
            exit(64);
        }
        v = v * 10 + (c - '0');
        j = j + 1;
    }
    return v;
}

// Byte order of the keys of slots a and b (lexicographic, a prefix
// first): 0 less, 1 equal, 2 greater. Independent of kv_cmp.
fn kd_bcmp(a: u64, b: u64) -> u64 {
    let la = load64(kd_klen + a * 8);
    let lb = load64(kd_klen + b * 8);
    let i = 0;
    while i < la && i < lb fuel 65 {
        let x = load8(kd_keys + a * 64 + i);
        let y = load8(kd_keys + b * 64 + i);
        if x < y {
            return 0;
        }
        if x > y {
            return 2;
        }
        i = i + 1;
    }
    if la < lb {
        return 0;
    }
    if la > lb {
        return 2;
    }
    return 1;
}

fn kd_rand_key(st: u64, slot: u64, from: u64, to: u64, zeros: u64) -> u64 {
    let i = from;
    while i < to fuel 65 {
        let b = kvr_next(st) & 255;
        if zeros == 1 && (b & 1) == 0 {
            b = 0;
        }
        store8(kd_keys + slot * 64 + i, b);
        i = i + 1;
    }
    store64(kd_klen + slot * 8, to);
    return 0;
}

// Sorts table t's slots by key into kd_ord (insertion sort, once); 1 when
// two slots had equal keys (the later one is then re-drawn).
fn kd_sort(t: u64, st: u64) -> u64 {
    let o = kd_ord + t * KD_N * 8;
    let j = 0;
    while j < KD_N fuel KD_FUEL {
        store64(o + j * 8, t * KD_N + j);
        j = j + 1;
    }
    j = 1;
    while j < KD_N fuel KD_FUEL {
        let x = load64(o + j * 8);
        let k = j;
        while k > 0 fuel KD_FUEL {
            if kd_bcmp(load64(o + (k - 1) * 8), x) != 2 {
                break;
            }
            store64(o + k * 8, load64(o + (k - 1) * 8));
            k = k - 1;
        }
        store64(o + k * 8, x);
        j = j + 1;
    }
    let dup = 0;
    j = 1;
    while j < KD_N fuel KD_FUEL {
        let x = load64(o + j * 8);
        if kd_bcmp(load64(o + (j - 1) * 8), x) == 1 {
            kd_rand_key(st, x, 0, 64, 0);
            dup = 1;
        }
        store64(kd_rank + x * 8, j);
        j = j + 1;
    }
    store64(kd_rank + load64(o) * 8, 0);
    return dup;
}

// Keys: per table KD_N slots of 0..64 bytes: mostly 32 and 64 bytes
// (hashed keys), short keys, prefixes and extensions of the previous
// slot's key (extensions often by zero bytes), so prefix order and the
// zero padding of kv's big-endian words are exercised.
fn kd_alloc(ops: u64) -> u64 {
    kd_keys = arena_alloc(KD_KEYS * 64);
    kd_klen = arena_alloc(KD_KEYS * 8);
    kd_ord = arena_alloc(KD_KEYS * 8);
    kd_rank = arena_alloc(KD_KEYS * 8);
    kd_ckey = arena_alloc(128);
    kd_model = arena_alloc(KD_KEYS * KD_E);
    kd_bops = arena_alloc(KD_BMAX * KD_E);
    kd_ov = arena_alloc(KD_KEYS * 8);
    kd_tmp = arena_alloc(KV_VMAX + 8);
    kd_rng = arena_alloc(8);
    kd_jr = arena_alloc((ops + 1) * KD_E);
    kd_jb = arena_alloc((ops + 2) * 8);
    let st = arena_alloc(8);
    kvr_seed(st, 0x5EED);
    let slot = 0;
    while slot < KD_KEYS fuel KD_FUEL {
        let r = kvr_below(st, 100);
        let pl = 0;
        if slot % KD_N != 0 {
            pl = load64(kd_klen + (slot - 1) * 8);
        }
        if r < 50 {
            kd_rand_key(st, slot, 0, 32, 0);
        } else if r < 65 {
            kd_rand_key(st, slot, 0, 64, 0);
        } else if r < 75 {
            kd_rand_key(st, slot, 0, 1 + kvr_below(st, 31), 0);
        } else if r < 85 && pl > 0 {
            sd_copy(kd_keys + slot * 64, kd_keys + (slot - 1) * 64, 64);
            store64(kd_klen + slot * 8, kvr_below(st, pl));
        } else if r < 95 && pl > 0 && pl < 64 {
            sd_copy(kd_keys + slot * 64, kd_keys + (slot - 1) * 64, 64);
            kd_rand_key(st, slot, pl, pl + 1 + kvr_below(st, 64 - pl), 1);
        } else {
            kd_rand_key(st, slot, 0, 33 + kvr_below(st, 31), 1);
        }
        slot = slot + 1;
    }
    let t = 0;
    while t < KD_T fuel 64 {
        let tries = 0;
        while kd_sort(t, st) == 1 fuel 64 {
            tries = tries + 1;
        }
        t = t + 1;
    }
    return 0;
}

fn kd_violation(kind: u64) -> u64 {
    kd_violations = kd_violations + 1;
    kd_say(0);
    put_num(kd_mode);
    kd_say(1);
    put_num(kd_seed);
    kd_say(2);
    put_num(kd_cycle);
    kd_say(3);
    kd_say(kind);
    kd_say(4);
    put_num(kd_acked);
    kd_say(5);
    put_num(kv_seq);
    kd_say(25);
    put_num(kv_block);
    kd_say(6);
    return 1;
}

fn kd_mslot(w: u64) -> u64 {
    return ((w & 0xFFFF) * KD_N + (w >> 16));
}

// The model entry of slot idx (the staged batch's when overlaid).
fn kd_ment(idx: u64) -> u64 {
    let o = load64(kd_ov + idx * 8);
    if o != 0 {
        return kd_bops + (o - 1) * KD_E;
    }
    return kd_model + idx * KD_E;
}

// 1 when kv's value at dst (length r - 1 from a get, r = 0 absent) is
// model entry e's.
fn kd_same(e: u64, r: u64) -> u64 {
    let w = load64(e);
    if (w & 1) == 0 {
        return r == 0;
    }
    let vlen = w >> 8;
    if r != vlen + 1 {
        return 0;
    }
    let j = 0;
    while j < vlen fuel KD_FUEL {
        if load8(kd_tmp + j) != load8(e + 16 + j) {
            return 0;
        }
        j = j + 1;
    }
    return 1;
}

// 1 when the cursor is on slot idx's key.
fn kd_cur_is(idx: u64) -> u64 {
    let kl = kv_cur_key(kd_ckey);
    if kl != load64(kd_klen + idx * 8) {
        return 0;
    }
    let j = 0;
    while j < kl fuel 65 {
        if load8(kd_ckey + j) != load8(kd_keys + idx * 64 + j) {
            return 0;
        }
        j = j + 1;
    }
    return 1;
}

// 1 when the cursor (seek result ok) stands on the first present slot of
// table t at sorted position >= pos, or at the table's end when none.
fn kd_cur_at(t: u64, pos: u64, ok: u64) -> u64 {
    let j = pos;
    while j < KD_N fuel KD_FUEL {
        let idx = load64(kd_ord + (t * KD_N + j) * 8);
        let e = kd_ment(idx);
        if (load64(e) & 1) == 1 {
            if ok != 1 || kd_cur_is(idx) == 0 {
                return 0;
            }
            return kd_same(e, kv_cur_val(kd_tmp) + 1);
        }
        j = j + 1;
    }
    return ok == 0;
}

fn kd_get(idx: u64) -> u64 {
    let t = idx / KD_N;
    let kl = load64(kd_klen + idx * 8);
    if kl == 32 && (idx & 1) == 0 {
        return kv_get(t + 1, kd_keys + idx * 64, kd_tmp);
    }
    return kv_getk(t + 1, kd_keys + idx * 64, kl, kd_tmp);
}

// 1 when the store is at commit k and equals the model (plus the staged
// batch when useb = 1): a full cursor walk of every table in the model's
// key order (keys, values, nothing extra), the live count, and sampled
// gets and seeks (at a slot's key and just past it).
fn kd_check(k: u64, useb: u64) -> u64 {
    if kv_seq != k || kv_block != k {
        return 0;
    }
    let b = 0;
    if useb == 1 {
        while b < kd_bn fuel KD_BMAX {
            store64(kd_ov + kd_mslot(load64(kd_bops + b * KD_E + 8)) * 8, b + 1);
            b = b + 1;
        }
    }
    let ok = 1;
    let count = 0;
    let t = 0;
    while t < KD_T && ok == 1 fuel 64 {
        let c = kv_seekk(t + 1, kd_ckey, 0);
        let j = 0;
        while j < KD_N fuel KD_FUEL {
            let idx = load64(kd_ord + (t * KD_N + j) * 8);
            let e = kd_ment(idx);
            if (load64(e) & 1) == 1 {
                count = count + 1;
                if c != 1 || kd_cur_is(idx) == 0 || kd_same(e, kv_cur_val(kd_tmp) + 1) == 0 {
                    ok = 0;
                    break;
                }
                c = kv_next();
            }
            j = j + 1;
        }
        if c != 0 {
            ok = 0;
        }
        t = t + 1;
    }
    if count != kv_live {
        ok = 0;
    }
    let q = 0;
    while q < 48 && ok == 1 fuel 64 {
        let idx = kvr_below(kd_rng, KD_KEYS);
        let tt = idx / KD_N;
        let kl = load64(kd_klen + idx * 8);
        let pos = load64(kd_rank + idx * 8);
        if kd_same(kd_ment(idx), kd_get(idx)) == 0 {
            ok = 0;
        }
        if q < 16 {
            if kd_cur_at(tt, pos, kv_seekk(tt + 1, kd_keys + idx * 64, kl)) == 0 {
                ok = 0;
            }
        } else if q < 32 && kl < 64 {
            // Just past the key: the key and a zero byte.
            sd_copy(kd_ckey + 64, kd_keys + idx * 64, 64);
            store8(kd_ckey + 64 + kl, 0);
            if kd_cur_at(tt, pos + 1, kv_seekk(tt + 1, kd_ckey + 64, kl + 1)) == 0 {
                ok = 0;
            }
        }
        q = q + 1;
    }
    if useb == 1 {
        b = 0;
        while b < kd_bn fuel KD_BMAX {
            store64(kd_ov + kd_mslot(load64(kd_bops + b * KD_E + 8)) * 8, 0);
            b = b + 1;
        }
    }
    return ok;
}

fn kd_apply(src: u64, n: u64) -> u64 {
    let b = 0;
    while b < n fuel KD_FUEL {
        let e = src + b * KD_E;
        sd_copy(kd_model + kd_mslot(load64(e + 8)) * KD_E, e, KD_E);
        b = b + 1;
    }
    return 0;
}

// The staged batch was acknowledged (or recovered as the in-flight one).
fn kd_commit_ack() -> u64 {
    sd_copy(kd_jr + kd_jn * KD_E, kd_bops, kd_bn * KD_E);
    kd_jn = kd_jn + kd_bn;
    kd_apply(kd_bops, kd_bn);
    kd_bn = 0;
    kd_acked = kd_acked + 1;
    store64(kd_jb + kd_acked * 8, kd_jn);
    return 0;
}

// The model goes back to its state after commit k (k <= kd_acked).
fn kd_rebuild(k: u64) -> u64 {
    sd_zero(kd_model, KD_KEYS * KD_E);
    let end = load64(kd_jb + k * 8);
    kd_apply(kd_jr, end);
    kd_jn = end;
    kd_acked = k;
    return 0;
}

fn kd_reset_model() -> u64 {
    sd_zero(kd_model, KD_KEYS * KD_E);
    kd_bn = 0;
    kd_acked = 0;
    kd_jn = 0;
    kd_rolled = 0;
    store64(kd_jb, 0);
    return 0;
}

// After detected corruption: a fresh device and an empty store.
fn kd_reformat() -> u64 {
    sd_init(KD_DISK, wadd(wmul(kd_seed, 0x100000001B3), kd_cycle));
    kv_open();
    kd_reset_model();
    kd_reformats = kd_reformats + 1;
    return 0;
}

fn kd_schedule() -> u64 {
    sd_clear_targets();
    if kvr_below(kd_rng, 100) < kd_fs_bias {
        sd_crash_fs = sd_fsyncs + 1 + kvr_below(kd_rng, 4);
    } else {
        sd_crash_at = sd_ops + 1 + kvr_below(kd_rng, KD_GAP);
    }
    return 0;
}

// Before a checkpoint: maybe aim the crash inside it.
fn kd_aim_checkpoint() -> u64 {
    if kvr_below(kd_rng, 100) >= kd_ck_bias {
        return 0;
    }
    sd_clear_targets();
    if kvr_below(kd_rng, 2) == 0 {
        sd_crash_fs = sd_fsyncs + 1 + kvr_below(kd_rng, 3);
    } else {
        sd_crash_wr = sd_writes + 1 + kvr_below(kd_rng, kv_live * 250 / 4096 + 2);
    }
    return 0;
}

// Gap kind 1: an overwritten tree page reverts to its old contents.
fn kd_gap_stale() -> u64 {
    return sd_stale(kv_pg_off, sd_size, KV_PAGE, 10);
}

// Gap kind 2: the newest superblock (highest gen among slots with the
// magic) reverts to what it overwrote, or else a bit flips in it.
fn kd_gap_sb() -> u64 {
    let best = 2;
    let bg = 0;
    let i = 0;
    while i < 2 fuel 3 {
        if load64(sd_dur + i * 512) == KV_MAGIC_SB && load64(sd_dur + i * 512 + 8) >= bg {
            bg = load64(sd_dur + i * 512 + 8);
            best = i;
        }
        i = i + 1;
    }
    if best == 2 || bg == 0 {
        return 0;
    }
    if kvr_below(kd_rng, 2) == 0 && sd_stale(best * 512, best * 512 + 1, 512, 11) == 1 {
        return 1;
    }
    sd_flip(best * 512 + 8 + kvr_below(kd_rng, 72), kvr_below(kd_rng, 8));
    sd_note(11);
    return 1;
}

// Gap kind 4: a bit flips in the newest acknowledged commit, within its
// first KV_HDR + blen bytes on the device (header words and body; with a
// sector-tagged log, tags too). When the store mirrors the log (a second
// copy with the same magic, seq and blen later in the log, wherever),
// half the time every copy is damaged, else only one.
fn kd_gap_rot() -> u64 {
    if kd_lc_ok == 0 {
        return 0;
    }
    let o = KV_LOG_OFF + kd_lc_off;
    if kd_lc_off >= kv_log_size {
        kd_gap_skipped = kd_gap_skipped + 1;
        return 0;
    }
    let h = sd_dur + o;
    if load64(h) != KV_MAGIC_C || load64(h + 16) != kd_acked {
        kd_gap_skipped = kd_gap_skipped + 1;
        return 0;
    }
    let blen = load64(h + 32);
    // Bit-rot in this crash may have hit the length word (canary 8 seed
    // 1861: blen 2^37): a flip KV_HDR + blen bytes on would land far
    // outside the device. Skip a commit whose length does not fit the log.
    if blen > kv_batch_cap || kd_lc_off + KV_HDR + blen > kv_log_size {
        kd_gap_skipped = kd_gap_skipped + 1;
        return 0;
    }
    let o2 = kd_find_mirror(kd_lc_off + 512, blen);
    let mirrored = o2 != 0;
    let both = mirrored && kvr_below(kd_rng, 2) == 0;
    if mirrored && both == 0 && kvr_below(kd_rng, 2) == 0 {
        o = o2;
    }
    sd_flip(o + kvr_below(kd_rng, KV_HDR + blen), kvr_below(kd_rng, 8));
    if both {
        sd_flip(o2 + kvr_below(kd_rng, KV_HDR + blen), kvr_below(kd_rng, 8));
    }
    sd_note(12);
    return 1;
}

// The log offset of the commit with seq q, the first sector from the
// log's start whose header has the magic and that seq (after a checkpoint
// the log restarts near its start); kv_log_size when none.
fn kd_find_commit(q: u64) -> u64 {
    let o = 0;
    while o < kv_log_size fuel KD_FUEL {
        let h = sd_cur + KV_LOG_OFF + o;
        if load64(h) == KV_MAGIC_C && load64(h + 16) == q {
            return o;
        }
        o = o + 512;
    }
    return kv_log_size;
}

// The device offset of a second copy of the newest acknowledged commit
// (header with the magic, seq = acked and blen) at a log offset >= from,
// or 0 when the store keeps one copy.
fn kd_find_mirror(from: u64, blen: u64) -> u64 {
    let o = from;
    while o < kv_log_size fuel KD_FUEL {
        let h = sd_dur + KV_LOG_OFF + o;
        if load64(h) == KV_MAGIC_C && load64(h + 16) == kd_acked && load64(h + 32) == blen {
            return KV_LOG_OFF + o;
        }
        o = o + 512;
    }
    return 0;
}

// Maybe one detection-gap fault, of a kind gapmask allows that applies
// now (tried from a random kind on); 1 when one was applied.
fn kd_inject() -> u64 {
    if kd_gap_pct == 0 || kvr_below(kd_rng, 100) >= kd_gap_pct {
        return 0;
    }
    let start = kvr_below(kd_rng, 3);
    let t = 0;
    while t < 3 fuel 4 {
        let kind = (start + t) % 3;
        if ((kd_gap_mask >> kind) & 1) == 1 {
            let did = 0;
            if kind == 0 {
                did = kd_gap_stale();
            } else if kind == 1 {
                did = kd_gap_sb();
            } else {
                did = kd_gap_rot();
            }
            if did == 1 {
                kd_gaps = kd_gaps + 1;
                kd_gap_kind = kind;
                return 1;
            }
        }
        t = t + 1;
    }
    return 0;
}

// After a crash with a commit in flight (inflight = 1) or not: recover,
// check (a)-(d). 1 on a violation.
fn kd_after_crash(inflight: u64) -> u64 {
    kd_crashes = kd_crashes + 1;
    kd_cycle = kd_cycle + 1;
    sd_crash();
    let bad = sd_corrupted();
    let gap = kd_inject();
    let missed = 0;
    kd_lc_ok = 0;
    if kvr_below(kd_rng, 100) < kd_rc_bias {
        sd_crash_at = sd_ops + 1 + kvr_below(kd_rng, 4);
    }
    let rc = kv_open();
    if sd_crashed == 1 {
        kd_rcrashes = kd_rcrashes + 1;
        sd_crash();
        bad = bad | sd_corrupted();
        rc = kv_open();
    }
    sd_clear_targets();
    if rc != 0 {
        if bad == 1 || gap == 1 {
            kd_detected = kd_detected + 1;
            kd_gap_det = kd_gap_det + gap;
            kd_survived = kd_survived + 1;
            kd_reformat();
            kd_schedule();
            return 0;
        }
        return kd_violation(20);
    }
    let k = kv_seq;
    if inflight == 1 && k == kd_acked + 1 && kd_check(k, 1) == 1 {
        kd_commit_ack();
        kd_exact = kd_exact + 1;
        kd_gap_exact = kd_gap_exact + gap;
    } else if k == kd_acked && kd_check(k, 0) == 1 {
        kd_exact = kd_exact + 1;
        kd_gap_exact = kd_gap_exact + gap;
    } else if k < kd_acked && gap == 1 && bad == 0 {
        // A silent rollback past acknowledged commits: a violation, but
        // the seed goes on from the recovered prefix to measure the rate.
        kd_violation(50);
        kd_rebuild(k);
        if kd_check(k, 0) == 0 {
            return kd_violation(26);
        }
        kd_gap_missed = kd_gap_missed + 1;
        kd_gap_mk[kd_gap_kind] = kd_gap_mk[kd_gap_kind] + 1;
        missed = 1;
        kd_rolled = 1;
    } else if k < kd_acked && bad == 1 && kd_strict == 1 {
        kd_violation(59);
        kd_rebuild(k);
        if kd_check(k, 0) == 0 {
            return kd_violation(26);
        }
        kd_strict_rb = kd_strict_rb + 1;
        missed = 1;
        kd_rolled = 1;
    } else if k < kd_acked && bad == 1 {
        kd_rebuild(k);
        if kd_check(k, 0) == 0 {
            return kd_violation(26);
        }
        kd_rollbacks = kd_rollbacks + 1;
        kd_rolled = 1;
    } else if k > kd_acked && kd_rolled == 1 {
        return kd_violation(45);
    } else if k < kd_acked {
        return kd_violation(21);
    } else if bad == 1 || gap == 1 {
        return kd_violation(26);
    } else {
        return kd_violation(22);
    }
    if kv_verify() != 0 {
        return kd_violation(46);
    }
    kd_bn = 0;
    // (d): power loss right after recovery, no faults, recover again.
    sd_faults = 0;
    sd_crash();
    rc = kv_open();
    sd_faults = 1;
    if rc != 0 || kd_check(kd_acked, 0) == 0 {
        return kd_violation(23);
    }
    if kv_verify() != 0 {
        return kd_violation(46);
    }
    if missed == 0 {
        kd_survived = kd_survived + 1;
    }
    kd_schedule();
    return 0;
}

fn kd_run_seed(seed: u64, ops: u64) -> u64 {
    kd_seed = seed;
    kd_cycle = 0;
    kd_lc_ok = 0;
    kvr_seed(kd_rng, seed);
    sd_init(KD_DISK, wadd(seed, 0xD15C));
    sd_lie = 0;
    kv_canary = 0;
    if (kd_mode >= 1 && kd_mode <= 3) || kd_mode >= 5 {
        kv_canary = kd_mode;
    }
    if kd_mode == 4 {
        sd_lie = 50;
    }
    // Odd seeds leave budget checkpoints in flight (the node's kv_defer: on
    // simdisk the next commit runs the tail) under a small dirty budget, and
    // read the whole store while one is in flight.
    kv_defer = seed & 1;
    kv_dbudget = kv_defer * (8 + seed % 64);
    // Every third seed prefetches each record's leaf at every commit (the
    // node's eng_config_prefetch): kv_pf's loads, evictions and spills run
    // before the log write.
    kv_pf_tables = 18446744073709551615 * (seed % 3 == 0);
    kv_open();
    kd_reset_model();
    let commit_p = 50 + kvr_below(kd_rng, 250);
    if kvr_below(kd_rng, 3) == 0 {
        commit_p = 2 + kvr_below(kd_rng, 9);
    }
    kd_schedule();
    let op = 0;
    while op < ops fuel KD_FUEL {
        let r = kvr_below(kd_rng, 1000);
        if kd_bn == KD_BMAX {
            r = 1000 - 8 - 1;
        }
        if r >= 1000 - commit_p - 8 {
            if r >= 1000 - 8 {
                kd_aim_checkpoint();
                kd_lc_ok = 0;
                kv_checkpoint();
                if sd_crashed == 1 {
                    kd_ck_crashes = kd_ck_crashes + 1;
                    if kd_after_crash(0) == 1 {
                        return 1;
                    }
                }
            } else {
                if kd_bn >= 64 {
                    kd_big = kd_big + 1;
                }
                let t0 = kv_tail;
                let nck = kv_n_checkpoints;
                kv_commit(kd_acked + 1);
                if sd_crashed == 1 {
                    if kd_after_crash(1) == 1 {
                        return 1;
                    }
                } else {
                    kd_commit_ack();
                    if kv_ck_flying() == 1 && (op & 3) == 0 && kd_check(kd_acked, 0) == 0 {
                        return kd_violation(24);
                    }
                    kd_lc_ok = 1;
                    kd_lc_off = t0;
                    if kv_n_checkpoints != nck {
                        kd_lc_off = kd_find_commit(kd_acked);
                    }
                }
            }
        } else {
            let t = kvr_below(kd_rng, KD_T);
            let i = kvr_below(kd_rng, KD_N);
            let e = kd_bops + kd_bn * KD_E;
            store64(e + 8, t | (i << 16));
            let idx = t * KD_N + i;
            let ka = kd_keys + idx * 64;
            let kl = load64(kd_klen + idx * 8);
            let w32 = kl == 32 && (r & 1) == 0;
            if r < 150 {
                store64(e, 0);
                if w32 {
                    kv_del(t + 1, ka);
                } else {
                    kv_delk(t + 1, ka, kl);
                }
            } else {
                let vr = kvr_below(kd_rng, 100);
                let vlen = kvr_below(kd_rng, 65);
                if vr >= 90 {
                    vlen = 301 + kvr_below(kd_rng, KV_VMAX - 300);
                } else if vr >= 60 {
                    vlen = 65 + kvr_below(kd_rng, 236);
                }
                store64(e, 1 | (vlen << 8));
                let j = 0;
                while j < vlen fuel KV_VMAX {
                    store64(e + 16 + j, kvr_next(kd_rng));
                    j = j + 8;
                }
                if w32 {
                    kv_put(t + 1, ka, e + 16, vlen);
                } else {
                    kv_putk(t + 1, ka, kl, e + 16, vlen);
                }
            }
            if kd_bn < KD_BMAX {
                kd_bn = kd_bn + 1;
            }
        }
        op = op + 1;
    }
    // The uncommitted batch is dropped; the committed state must hold, and
    // survive one more power loss with no op in flight.
    sd_clear_targets();
    if kd_check(kd_acked, 0) == 0 {
        return kd_violation(24);
    }
    kd_bn = 0;
    return kd_after_crash(0);
}

fn main() -> u64 {
    let seeds = kd_arg_num(1, 200);
    let ops = kd_arg_num(2, 2000);
    kd_mode = kd_arg_num(3, 0);
    let first = kd_arg_num(4, 1);
    kd_ck_bias = kd_arg_num(5, 50);
    kd_fs_bias = kd_arg_num(6, 20);
    sd_rot_pct = kd_arg_num(7, 10);
    sd_mis_pct = kd_arg_num(8, 10);
    sd_partial_pct = kd_arg_num(9, 50);
    kd_rc_bias = kd_arg_num(10, 33);
    kd_gap_pct = kd_arg_num(11, 0);
    kd_gap_mask = kd_arg_num(12, 7);
    kd_strict = kd_arg_num(13, 0);
    let pool = kd_arg_num(14, KD_POOL);
    sd_hist_on = kd_gap_pct != 0;
    kd_alloc(ops);
    kv_config(KD_DISK, KV_LOG_DEF, pool);
    kv_init();
    let s = first;
    while s < first + seeds fuel KD_FUEL {
        kd_run_seed(s, ops);
        s = s + 1;
    }
    kd_say(43);
    kd_say(41);
    put_num(sd_n_crashes);
    kd_say(6);
    let c = 0;
    while c < SD_NCLASS fuel 16 {
        kd_say(27);
        if c < 10 {
            kd_say(29 + c);
        } else {
            kd_say(47 + c - 10);
        }
        kd_say(42);
        put_num(sd_crashes_with(c));
        kd_say(28);
        put_num(sd_events(c));
        kd_say(6);
        c = c + 1;
    }
    kd_say(7);
    put_num(kd_mode);
    kd_say(8);
    put_num(seeds);
    kd_say(9);
    put_num(ops);
    kd_say(10);
    put_num(kd_crashes);
    kd_say(11);
    put_num(kd_survived);
    kd_say(12);
    put_num(kd_violations);
    kd_say(17);
    put_num(kd_exact);
    kd_say(18);
    put_num(kd_rollbacks);
    kd_say(19);
    put_num(kd_detected);
    kd_say(44);
    put_num(kd_reformats);
    kd_say(13);
    put_num(kd_rcrashes);
    kd_say(39);
    put_num(kd_ck_crashes);
    kd_say(40);
    put_num(kd_big);
    kd_say(14);
    put_num(kv_n_commits);
    kd_say(15);
    put_num(kv_n_checkpoints);
    kd_say(16);
    put_num(kv_n_truncates);
    kd_say(51);
    put_num(kd_gaps);
    kd_say(52);
    put_num(kd_gap_det);
    kd_say(53);
    put_num(kd_gap_exact);
    kd_say(54);
    put_num(kd_gap_missed);
    kd_say(55);
    put_num(kd_gap_skipped);
    kd_say(56);
    put_num(kd_gap_mk[0]);
    kd_say(57);
    put_num(kd_gap_mk[1]);
    kd_say(58);
    put_num(kd_gap_mk[2]);
    kd_say(60);
    put_num(kd_strict_rb);
    kd_say(6);
    flush();
    return 0;
}
@legacy;
