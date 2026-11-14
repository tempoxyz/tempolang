// kv_every.tl: exhaustive crash-point check of kv.tl on simdisk.tl.
//
// Build: rt.tl store/kv_rng.tl store/simdisk.tl store/kv.tl
//   store/drivers/kv_every.tl
// Run: kv_every [seed [variants [pool [lazy [canary]]]]]
//   (defaults 1 4 48 0 0)
//
// kv_dst aims crashes at random ops; this driver cuts power at every one.
// A fixed workload from seed (KE_W commits of staged puts and deletes over
// KE_N keys of 0..64 bytes, keys that are zero-byte
// extensions of others, in three tables; values of 0..1024 bytes, one commit of many small
// records, an explicit checkpoint after every 4th commit, a 24 KiB log so commits
// checkpoint when it fills, and a dirty budget of 2 nodes so commits also
// checkpoint for it) first runs without a crash: its disk ops (writes and
// fsyncs, from the format on) are counted, N. Then for every op k in 1..N
// and every drain variant v < variants (the simdisk fault stream: lost,
// applied, torn, garbage, reordered and partial writes), power is lost at
// op k; recovery runs, and for every op j of that recovery recovery is
// also cut at op j (its own crash applying the fault model again) and run
// once more. After each recovery:
//   the store holds exactly commits 1..s with s = acked, or acked + 1 when
//   a commit was in flight (every key through kv_getk, and a cursor walk
//   of every table in key order against the model), block = 100 + s,
//   kv_verify() passes, and a clean power cycle and reopen give the same
//   state (recovery is idempotent).
// While a batch is staged, every read sees only committed state (a get
// after each staged op), and a cursor opened before a commit returns no
// entry after it (any commit invalidates an open cursor).
// lazy = 1 opens with kv_tune's lazy scan; canary sets kv_canary (kv.tl's
// planted bugs), which must then produce violations.
// Prints one line per violation and
// "kv_every seed=.. variants=.. pool=.. ops=N runs=.. recovery_cuts=..
// in_flight=.. next_commit=.. exact=.. read_checks=.. violations=..";
// exits 1 on a violation.

const KE_N = 96;
const KE_W = 12;
const KE_OPMAX = 512;
const KE_DISK = 524288;
const KE_LOG = 24576;
const KE_FUEL = 1073741824;
const KE_TEXT = 192;

var ke_text: [u8; 192] = "kv_every seed=| variants=| pool=| ops=| runs=| recovery_cuts=| in_flight=| exact=| violations=|\n|violation kind=| k=| v=| j=| acked=| seq=| rc=| next_commit=| read_checks=| lazy=| checkpoints=";
var ke_arg: [u8; 32];
var ke_keys: u64;
var ke_klen: u64;
var ke_tab: u64;
var ke_ord: u64;
var ke_ops: u64;
var ke_nops: u64;
var ke_cend: u64;
var ke_snl: u64;
var ke_snv: u64;
var ke_buf: u64;
var ke_kb: u64;
var ke_rng: u64;
var ke_seed: u64;
var ke_viol: u64;
var ke_runs: u64;
var ke_cuts: u64;
var ke_infl: u64;
var ke_ninf: u64;
var ke_next: u64;
var ke_exact: u64;
var ke_reads: u64;
var ke_k: u64;
var ke_v: u64;
var ke_j: u64;
var ke_acked: u64;
var ke_lazy: u64;

fn ke_say(id: u64) -> u64 {
    let seg = 0;
    let i = 0;
    while i < KE_TEXT fuel KE_FUEL {
        let c = ke_text[i];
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

fn ke_arg_num(i: u64, dflt: u64) -> u64 {
    if i >= argc() {
        return dflt;
    }
    let n = argv(i, ke_arg, 0, 32);
    let v = 0;
    let j = 0;
    while j < n fuel 33 {
        let c = ke_arg[j];
        if c < '0' || c > '9' {
            exit(64);
        }
        v = v * 10 + (c - '0');
        j = j + 1;
    }
    return v;
}

// Key lengths: 0, 1, 7, 8, 31, 32, 33, 63.
fn ke_len(i: u64) -> u64 {
    let l = 0;
    if i == 1 { l = 1; }
    if i == 2 { l = 7; }
    if i == 3 { l = 8; }
    if i == 4 { l = 31; }
    if i == 5 { l = 32; }
    if i == 6 { l = 33; }
    if i == 7 { l = 63; }
    return l;
}

fn ke_mix(x: u64) -> u64 {
    let z = wadd(x, 0x9E3779B97F4A7C15);
    z = wmul(z ^ (z >> 30), 0xBF58476D1CE4E5B9);
    z = wmul(z ^ (z >> 27), 0x94D049BB133111EB);
    return z ^ (z >> 31);
}

// 1 when keys a and b are the same (table, length, bytes).
fn ke_same(a: u64, b: u64) -> u64 {
    if load64(ke_tab + a * 8) != load64(ke_tab + b * 8) || load64(ke_klen + a * 8) != load64(ke_klen + b * 8) {
        return 0;
    }
    let i = 0;
    while i < load64(ke_klen + a * 8) fuel 64 {
        if load8(ke_keys + a * 64 + i) != load8(ke_keys + b * 64 + i) {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

// Key i: base i / 2 sets the bytes, table (1 + base % 3) and length; an
// odd key is its even sibling plus one zero byte, so prefixes sort first.
// A key equal to an earlier one is drawn again (a longer one when
// it is empty).
fn ke_make_keys() -> u64 {
    let i = 0;
    while i < KE_N fuel KE_N {
        let base = i / 2;
        let l = ke_len((base + ke_seed) % 8);
        let salt = 0;
        let dup = 1;
        while dup == 1 fuel 64 {
            let b = 0;
            while b < 64 fuel 64 {
                store8(ke_keys + i * 64 + b, 0);
                b = b + 1;
            }
            b = 0;
            while b < l fuel 64 {
                store8(ke_keys + i * 64 + b, (ke_mix(wadd(ke_seed, base * 131 + salt * 7919 + b / 8)) >> ((b % 8) * 8)) & 255);
                b = b + 1;
            }
            store64(ke_klen + i * 8, l);
            store64(ke_tab + i * 8, 1 + base % 3);
            if i % 2 == 1 {
                store64(ke_klen + i * 8, l + 1);
                b = 0;
                while b < l fuel 64 {
                    store8(ke_keys + i * 64 + b, load8(ke_keys + (i - 1) * 64 + b));
                    b = b + 1;
                }
            }
            dup = 0;
            let j = 0;
            while j < i fuel KE_N {
                if ke_same(i, j) == 1 {
                    dup = 1;
                }
                j = j + 1;
            }
            salt = salt + 1;
            if dup == 1 && l < 2 {
                l = l + 2;
            }
        }
        i = i + 1;
    }
    return 0;
}

// Key order: 0 when key a sorts before key b (table, bytes, length).
fn ke_less(a: u64, b: u64) -> u64 {
    let ta = load64(ke_tab + a * 8);
    let tb = load64(ke_tab + b * 8);
    if ta != tb {
        if ta < tb {
            return 1;
        }
        return 0;
    }
    let la = load64(ke_klen + a * 8);
    let lb = load64(ke_klen + b * 8);
    let m = la;
    if lb < m {
        m = lb;
    }
    let i = 0;
    while i < m fuel 64 {
        let ca = load8(ke_keys + a * 64 + i);
        let cb = load8(ke_keys + b * 64 + i);
        if ca != cb {
            if ca < cb {
                return 1;
            }
            return 0;
        }
        i = i + 1;
    }
    if la < lb {
        return 1;
    }
    return 0;
}

fn ke_sort() -> u64 {
    let i = 0;
    while i < KE_N fuel KE_N {
        store64(ke_ord + i * 8, i);
        i = i + 1;
    }
    i = 1;
    while i < KE_N fuel KE_N {
        let x = load64(ke_ord + i * 8);
        let j = i;
        while j > 0 fuel KE_N {
            let y = load64(ke_ord + (j - 1) * 8);
            if ke_less(x, y) == 0 {
                break;
            }
            store64(ke_ord + j * 8, y);
            j = j - 1;
        }
        store64(ke_ord + j * 8, x);
        i = i + 1;
    }
    return 0;
}

// The value bytes of op o (vlen bytes) into dst.
fn ke_val(o: u64, dst: u64) -> u64 {
    let vlen = load64(ke_ops + o * 24 + 8);
    let vs = load64(ke_ops + o * 24 + 16);
    let b = 0;
    while b < vlen fuel 1024 {
        store8(dst + b, (ke_mix(wadd(vs, b / 8)) >> ((b % 8) * 8)) & 255);
        b = b + 1;
    }
    return vlen;
}

// The workload: ops (key | kind << 8, vlen, value seed); ke_cend[c] the
// end of commit c's ops; snapshots of the model after each commit
// (ke_snl: 0 absent, else vlen + 1; ke_snv: the bytes).
fn ke_make_ops() -> u64 {
    kvr_seed(ke_rng, wadd(ke_seed, 0xE7E7));
    ke_nops = 0;
    let c = 1;
    while c <= KE_W fuel KE_W {
        let n = 2 + kvr_below(ke_rng, 9);
        let big = 0;
        if c == 6 {
            big = 1;
            n = 60;
        }
        let i = 0;
        let bytes = 0;
        while i < n fuel 64 {
            let o = ke_nops;
            let key = kvr_below(ke_rng, KE_N);
            let kind = 1;
            if kvr_below(ke_rng, 4) == 0 {
                kind = 2;
            }
            let vlen = kvr_below(ke_rng, 33);
            let vr = kvr_below(ke_rng, 10);
            if big == 0 && vr >= 6 {
                vlen = 301 + kvr_below(ke_rng, 724);
            } else if big == 0 && vr >= 3 {
                vlen = 65 + kvr_below(ke_rng, 236);
            }
            // A commit's records fit the 24 KiB log's batch (7496 bytes).
            let rec = 8 + kv_round(load64(ke_klen + key * 8), 8);
            if kind == 1 {
                rec = rec + kv_round(vlen, 8);
            }
            if bytes + rec > 7000 {
                break;
            }
            bytes = bytes + rec;
            store64(ke_ops + o * 24, key | (kind << 8));
            store64(ke_ops + o * 24 + 8, vlen);
            store64(ke_ops + o * 24 + 16, kvr_next(ke_rng));
            ke_nops = ke_nops + 1;
            i = i + 1;
        }
        store64(ke_cend + c * 8, ke_nops);
        c = c + 1;
    }
    // Snapshots: commit 0 is empty.
    let k = 0;
    while k < KE_N fuel KE_N {
        store64(ke_snl + k * 8, 0);
        k = k + 1;
    }
    let o = 0;
    c = 1;
    while c <= KE_W fuel KE_W {
        sd_copy(ke_snl + c * KE_N * 8, ke_snl + (c - 1) * KE_N * 8, KE_N * 8);
        sd_copy(ke_snv + c * KE_N * 1024, ke_snv + (c - 1) * KE_N * 1024, KE_N * 1024);
        while o < load64(ke_cend + c * 8) fuel KE_OPMAX {
            let w = load64(ke_ops + o * 24);
            let key = w & 255;
            if (w >> 8) == 2 {
                store64(ke_snl + (c * KE_N + key) * 8, 0);
            } else {
                let vlen = ke_val(o, ke_snv + (c * KE_N + key) * 1024);
                store64(ke_snl + (c * KE_N + key) * 8, vlen + 1);
            }
            o = o + 1;
        }
        c = c + 1;
    }
    return 0;
}

fn ke_violation(kind: u64, rc: u64, seq: u64) -> u64 {
    ke_viol = ke_viol + 1;
    if ke_viol <= 20 {
        ke_say(10);
        put_num(kind);
        ke_say(11);
        put_num(ke_k);
        ke_say(12);
        put_num(ke_v);
        ke_say(13);
        put_num(ke_j);
        ke_say(14);
        put_num(ke_acked);
        ke_say(15);
        put_num(seq);
        ke_say(16);
        put_num(rc);
        ke_say(9);
        flush();
    }
    return 1;
}

// 1 when key i reads as in snapshot s.
fn ke_get_ok(i: u64, s: u64) -> u64 {
    let r = kv_getk(load64(ke_tab + i * 8), ke_keys + i * 64, load64(ke_klen + i * 8), ke_buf);
    let want = load64(ke_snl + (s * KE_N + i) * 8);
    if r != want {
        return 0;
    }
    if r == 0 {
        return 1;
    }
    let a = ke_snv + (s * KE_N + i) * 1024;
    let b = 0;
    while b < r - 1 fuel 1024 {
        if load8(ke_buf + b) != load8(a + b) {
            return 0;
        }
        b = b + 1;
    }
    return 1;
}

// 1 when the store holds exactly snapshot s: every key, and a cursor walk
// of tables 1 to 3 in the model's order.
fn ke_check(s: u64) -> u64 {
    let i = 0;
    while i < KE_N fuel KE_N {
        if ke_get_ok(i, s) == 0 {
            return 0;
        }
        i = i + 1;
    }
    let t = 1;
    while t <= 3 fuel 3 {
        let ok = kv_seekk(t, ke_kb, 0);
        let p = 0;
        while p < KE_N fuel KE_N {
            let x = load64(ke_ord + p * 8);
            p = p + 1;
            if load64(ke_tab + x * 8) == t && load64(ke_snl + (s * KE_N + x) * 8) != 0 {
            if ok == 0 {
                return 0;
            }
            let kl = kv_cur_key(ke_kb);
            if kl != load64(ke_klen + x * 8) {
                return 0;
            }
            let b = 0;
            while b < kl fuel 64 {
                if load8(ke_kb + b) != load8(ke_keys + x * 64 + b) {
                    return 0;
                }
                b = b + 1;
            }
            let vl = kv_cur_val(ke_buf);
            if vl + 1 != load64(ke_snl + (s * KE_N + x) * 8) {
                return 0;
            }
            b = 0;
            while b < vl fuel 1024 {
                if load8(ke_buf + b) != load8(ke_snv + (s * KE_N + x) * 1024 + b) {
                    return 0;
                }
                b = b + 1;
            }
            ok = kv_next();
            }
        }
        if ok == 1 {
            return 0;
        }
        t = t + 1;
    }
    return 1;
}

// Runs the workload with power lost at op k (0: never). Returns 1 when the
// power was lost; ke_acked and ke_infl say where.
fn ke_workload(k: u64, checks: u64) -> u64 {
    sd_init(KE_DISK, wadd(ke_mix(ke_seed), ke_v));
    sd_faults = 1;
    sd_partial_pct = 50;
    sd_rot_pct = 0;
    sd_mis_pct = 0;
    sd_crash_at = k;
    kv_tune(2, ke_lazy);
    kv_open();
    ke_acked = 0;
    ke_infl = 0;
    if sd_crashed == 1 {
        return 1;
    }
    let o = 0;
    let c = 1;
    while c <= KE_W fuel KE_W {
        while o < load64(ke_cend + c * 8) fuel KE_OPMAX {
            let w = load64(ke_ops + o * 24);
            let key = w & 255;
            if (w >> 8) == 2 {
                kv_delk(load64(ke_tab + key * 8), ke_keys + key * 64, load64(ke_klen + key * 8));
            } else {
                let vlen = ke_val(o, ke_buf);
                kv_putk(load64(ke_tab + key * 8), ke_keys + key * 64, load64(ke_klen + key * 8), ke_buf, vlen);
            }
            if checks == 1 {
                // Staged records are invisible until the commit.
                ke_reads = ke_reads + 1;
                if ke_get_ok((o * 7 + c) % KE_N, c - 1) == 0 {
                    ke_violation(8, 0, kv_seq);
                }
            }
            o = o + 1;
        }
        let cur = 0;
        if checks == 1 {
            cur = kv_seekk(1, ke_kb, 0);
        }
        kv_commit(100 + c);
        if sd_crashed == 1 {
            ke_infl = 1;
            return 1;
        }
        ke_acked = c;
        if checks == 1 && cur == 1 && kv_next() == 1 {
            // A cursor from before the commit still walks the tree.
            ke_violation(9, 0, kv_seq);
        }
        if c % 4 == 0 {
            kv_checkpoint();
            if sd_crashed == 1 {
                return 1;
            }
        }
        c = c + 1;
    }
    return 0;
}

// After a power loss: recovery, cut at its op j when j > 0. Returns 1
// when the cut fell inside recovery (a later j may too).
fn ke_recover(j: u64) -> u64 {
    sd_crash();
    let cut = 0;
    if j > 0 {
        sd_crash_at = sd_ops + j;
    }
    let rc = kv_open();
    if sd_crashed == 1 {
        cut = 1;
        ke_cuts = ke_cuts + 1;
        sd_crash();
        sd_clear_targets();
        rc = kv_open();
    }
    sd_clear_targets();
    ke_runs = ke_runs + 1;
    ke_ninf = ke_ninf + ke_infl;
    if rc != 0 {
        ke_violation(1, rc, 0);
        return cut;
    }
    let s = kv_seq;
    if s != ke_acked && (ke_infl == 0 || s != ke_acked + 1) {
        ke_violation(2, rc, s);
        return cut;
    }
    if ke_check(s) == 0 {
        ke_violation(3, rc, s);
        return cut;
    }
    if (s == 0 && kv_block != 0) || (s != 0 && kv_block != 100 + s) {
        ke_violation(4, rc, s);
        return cut;
    }
    let vr = kv_verify();
    if vr != 0 {
        ke_violation(5, vr, s);
        return cut;
    }
    if s == ke_acked + 1 {
        ke_next = ke_next + 1;
    }
    sd_faults = 0;
    sd_crash();
    rc = kv_open();
    sd_faults = 1;
    if rc != 0 {
        ke_violation(6, rc, s);
        return cut;
    }
    if kv_seq != s || ke_check(s) == 0 {
        ke_violation(7, rc, kv_seq);
        return cut;
    }
    ke_exact = ke_exact + 1;
    return cut;
}

fn main() -> u64 {
    ke_seed = ke_arg_num(1, 1);
    let variants = ke_arg_num(2, 4);
    let pool = ke_arg_num(3, 48);
    ke_lazy = ke_arg_num(4, 0);
    let canary = ke_arg_num(5, 0);
    ke_keys = arena_alloc(KE_N * 64);
    ke_klen = arena_alloc(KE_N * 8);
    ke_tab = arena_alloc(KE_N * 8);
    ke_ord = arena_alloc(KE_N * 8);
    ke_ops = arena_alloc(KE_OPMAX * 24);
    ke_cend = arena_alloc((KE_W + 1) * 8);
    ke_snl = arena_alloc((KE_W + 1) * KE_N * 8);
    ke_snv = arena_alloc((KE_W + 1) * KE_N * 1024);
    ke_buf = arena_alloc(1032);
    ke_kb = arena_alloc(72);
    ke_rng = arena_alloc(8);
    ke_make_keys();
    ke_sort();
    ke_make_ops();
    kv_config(KE_DISK, KE_LOG, pool);
    kv_init();
    kv_canary = canary;
    // Baseline: no crash; the op count; every read check.
    ke_v = 0;
    ke_workload(0, 1);
    let n = sd_ops;
    let nck = kv_n_checkpoints;
    ke_k = 0;
    ke_j = 0;
    if ke_acked != KE_W || ke_check(KE_W) == 0 {
        ke_violation(10, 0, kv_seq);
    }
    let v = 0;
    while v < variants fuel KE_FUEL {
        ke_v = v;
        let k = 1;
        while k <= n fuel KE_FUEL {
            ke_k = k;
            let j = 0;
            while j < 64 fuel 64 {
                ke_j = j;
                if ke_workload(k, 0) == 0 {
                    break;
                }
                if ke_recover(j) == 0 && j > 0 {
                    break;
                }
                j = j + 1;
            }
            k = k + 1;
        }
        v = v + 1;
    }
    ke_say(0);
    put_num(ke_seed);
    ke_say(1);
    put_num(variants);
    ke_say(2);
    put_num(pool);
    ke_say(19);
    put_num(ke_lazy);
    ke_say(3);
    put_num(n);
    ke_say(20);
    put_num(nck);
    ke_say(4);
    put_num(ke_runs);
    ke_say(5);
    put_num(ke_cuts);
    ke_say(6);
    put_num(ke_ninf);
    ke_say(17);
    put_num(ke_next);
    ke_say(7);
    put_num(ke_exact);
    ke_say(18);
    put_num(ke_reads);
    ke_say(8);
    put_num(ke_viol);
    ke_say(9);
    flush();
    if ke_viol != 0 {
        return 1;
    }
    return 0;
}
@legacy;
