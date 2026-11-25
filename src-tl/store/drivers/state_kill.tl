// state_kill.tl: real-process crash/restart DST of the persistent node
// state (store/state_kv.tl over trie_db.tl and kv.tl on store/filedisk.tl),
// run by tests/store/state_kill.sh, which SIGKILLs it and starts it again
// on the same file. Prefix sk_. Declares the iface globals state.tl needs.
//
//   state_kill path seed run lo hi blocks kill [canary [stkv_canary]]
//
// Attaches the device file path as it is (sd_attach: created or
// zero-extended, never truncated), runs state_open (kv recovery) and checks
// the recovered state: block number k with lo <= k <= hi, and every
// account, slot, persisted code, state_root (incremental, from the stored
// trie), state_root_full, and trie_db's root from scratch over the stored
// leaves (td_full_root, stored storage roots and branch nodes verified)
// equal to the model's root from scratch after k blocks; prints "open <k>".
// Then it commits blocks k + 1 .. blocks, printing (and flushing) "acked
// <b>" after each st_commit_one returns, a full check every 4 blocks, and
// exits 0. Block b is a function of (seed, b) only (its own RNG stream:
// random set_account, sstore incl. zeroing, set_code, bk_state_destroy,
// EIP-161 deletes, nested checkpoint / revert, mid-block roots; 1 in 5
// attempts aborted and retried), so a restarted process continues the
// same chain and the model at any k is a replay of blocks 1..k. kill > 0
// kills the process with SIGKILL at disk op 1 + below(kill) of an RNG
// seeded by (seed, run) (filedisk's sd_kill_at; recovery's own writes
// count, so it can die inside recovery): then the run is a pure function
// of its arguments. canary 1 prints "acked <b>" before st_commit_one (an
// early acknowledgement the script must catch); stkv_canary sets
// state_kv.tl's. Exit 0 ok, 1 on a violation (a "state_kill VIOLATION ..."
// line), 137 when killed. A SIGKILL keeps the page cache: process crash,
// not power loss (state_crash.sh covers power loss on the simulated disk).

const IF_OK = 0;
const IF_UNAVAILABLE = 1;
const IF_INVALID = 2;
var if_nonce: u64;
var if_rec: u64;          // node/iface.tl's, which store/state.tl writes
var if_code: u64;
var if_code_len: u64;

var sk_words: [u8; 256] = "state_kill|seed|run|k|lo|hi|blocks|commits|aborts|ckpts|violations|VIOLATION|open_rc|number|acct|slot|code|root|root_full|tdroot|kill_at|checks|replayed|";
var sk_arg: [u8; 4096];

fn sk_word(k: u64) -> u64 {
    let i = 0;
    let w = 0;
    while i < 256 fuel 256 {
        let c = sk_words[i];
        if c == '|' {
            if w == k {
                return 0;
            }
            w = w + 1;
        } else if w == k {
            mv_put(c);
        }
        i = i + 1;
    }
    return 0;
}

fn sk_kv(k: u64, v: u64) -> u64 {
    mv_put(' ');
    sk_word(k);
    mv_put('=');
    mv_num(v);
    return 0;
}

fn sk_argnum(i: u64, dflt: u64) -> u64 {
    if argc() <= i {
        return dflt;
    }
    let l = argv(i, sk_arg, 0, 64);
    let v = 0;
    let j = 0;
    while j < l fuel 64 {
        let c = sk_arg[j];
        if c < '0' || c > '9' {
            exit(64);
        }
        v = v * 10 + (c - '0');
        j = j + 1;
    }
    return v;
}

var sk_rng: u64;

fn sk_below(n: u64) -> u64 {
    return kvr_below(sk_rng, n);
}

fn sk_rand(dst: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 4096 {
        store8(dst + i, kvr_next(sk_rng) & 255);
        i = i + 1;
    }
    return 0;
}

fn sk_copy(d: u64, s: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 1099511627776 {
        store64(d + i, load64(s + i));
        i = i + 8;
    }
    return 0;
}

// --- model ------------------------------------------------------------------

const SK_NA = 32;
const SK_NS = 16;
const SK_NC = 5;
const SK_MREC = 592;     // exists, nonce, bal 32, ch 32, NS slots x 32
const SK_MSZ = 18984;    // NA x MREC + NC code flags (8 each)
const SK_OREC = 96;
const SK_OCAP = 8192;
const SK_DEPTH = 8;
const SK_CMAX = 1024;
const SK_DISK = 8388608;
const SK_LOG = 65536;
const SK_POOL = 512;

var sk_addr: u64;
var sk_slot: u64;
var sk_code: u64;
var sk_codel: [u64; SK_NC];
var sk_cpend: [u64; SK_NC];
var sk_codeh: u64;
var sk_mc: u64;          // model after the last committed block
var sk_mw: u64;          // working model
var sk_ops: u64;
@capacity(SK_OCAP, fatal) var sk_on: u64;
var sk_cps: [u64; SK_DEPTH];
var sk_cpm: [u64; SK_DEPTH];
@capacity(SK_DEPTH, drop) var sk_depth: u64;
var sk_bad: u64;
var sk_t: u64;
var sk_seed: u64;
var sk_run: u64;
var sk_live: u64;        // 1: drive the store, 0: model only (replay)
var sk_canary: u64;
var sk_n_commits: u64;
var sk_n_aborts: u64;
var sk_n_checks: u64;

fn sk_violation(what: u64, v: u64) -> u64 {
    if sk_bad < 10 {
        sk_word(0);
        mv_put(' ');
        sk_word(11);
        sk_kv(1, sk_seed);
        sk_kv(2, sk_run);
        mv_put(' ');
        sk_word(what);
        mv_put('=');
        mv_num(v);
        mv_put('\n');
        mv_flush();
    }
    sk_bad = sk_bad + 1;
    return 0;
}

fn sk_val(dst: u64) -> u64 {
    st_zero32(dst);
    let r = sk_below(4);
    if r == 1 {
        store8(dst + 31, 1 + sk_below(255));
    } else if r == 2 {
        sk_rand(dst + 24, 8);
    } else if r == 3 {
        sk_rand(dst, 32);
    }
    return 0;
}

fn sk_mreset(m: u64) -> u64 {
    let i = 0;
    while i < SK_MSZ fuel 1099511627776 {
        store64(m + i, 0);
        i = i + 8;
    }
    i = 0;
    while i < SK_NA fuel SK_NA {
        st_cp32(m + SK_MREC * i + 48, st_kempty);
        i = i + 1;
    }
    return 0;
}

fn sk_mtouch(m: u64) -> u64 {
    if load64(m) == 0 {
        store64(m, 1);
        store64(m + 8, 0);
        st_zero32(m + 16);
        st_cp32(m + 48, st_kempty);
    }
    return 0;
}

// Model of bk_state_destroy / an EIP-161 delete: the account and its slots.
fn sk_mdestroy(m: u64) -> u64 {
    let i = 0;
    while i < SK_MREC fuel SK_MREC {
        store64(m + i, 0);
        i = i + 8;
    }
    st_cp32(m + 48, st_kempty);
    return 0;
}

fn sk_apply(w: u64, o: u64) -> u64 {
    let k = load64(o);
    let m = w + SK_MREC * load64(o + 8);
    if k == 1 && st_eip161 == 1 && load64(o + 24) == 0 && st_is_zero32(o + 32) == 1 && st_eq(o + 64, st_kempty, 32) == 1 {
        sk_mdestroy(m);
    } else if k == 1 {
        store64(m, 1);
        store64(m + 8, load64(o + 24));
        st_cp32(m + 16, o + 32);
        st_cp32(m + 48, o + 64);
    } else if k == 2 {
        sk_mtouch(m);
        st_cp32(m + 80 + 32 * load64(o + 16), o + 32);
    } else if k == 4 {
        sk_mdestroy(m);
    } else {
        sk_mtouch(m);
        st_cp32(m + 48, sk_codeh + 32 * load64(o + 16));
    }
    return 0;
}

fn sk_rebuild(n: u64) -> u64 {
    sk_copy(sk_mw, sk_mc, SK_MSZ);
    let i = 0;
    while i < n fuel SK_OCAP {
        sk_apply(sk_mw, sk_ops + SK_OREC * i);
        i = i + 1;
    }
    return 0;
}

// The state root of model m from scratch (state_root.tl's builder).
fn sk_mroot(m: u64, out: u64) -> u64 {
    sr_begin();
    let a = 0;
    while a < SK_NA fuel SK_NA {
        let r = m + SK_MREC * a;
        if load64(r) == 1 {
            sr_account(sk_addr + 32 * a, load64(r + 8), r + 16, r + 48);
            let s = 0;
            while s < SK_NS fuel SK_NS {
                sr_slot(sk_slot + 32 * s, r + 80 + 32 * s);
                s = s + 1;
            }
        }
        a = a + 1;
    }
    sr_root(out);
    return 0;
}

// Everything readable equals model m; the incremental root, the full
// in-memory root and trie_db's root from scratch over the stored leaves
// equal the model's root from scratch.
fn sk_check(m: u64) -> u64 {
    sk_n_checks = sk_n_checks + 1;
    let bal = sk_t + 576;
    let ch = sk_t + 608;
    let v = sk_t + 640;
    let a = 0;
    while a < SK_NA fuel SK_NA {
        let r = m + SK_MREC * a;
        bk_state_account(sk_addr + 32 * a, bal, ch);
        let ok = 1;
        if load64(r) == 1 {
            if if_nonce != load64(r + 8) || st_eq(bal, r + 16, 32) == 0 || st_eq(ch, r + 48, 32) == 0 {
                ok = 0;
            }
        } else if if_nonce != 0 || st_is_zero32(bal) == 0 || st_eq(ch, st_kempty, 32) == 0 {
            ok = 0;
        }
        if ok == 0 {
            sk_violation(14, a);
        }
        let s = 0;
        while s < SK_NS fuel SK_NS {
            bk_state_sload(sk_addr + 32 * a, sk_slot + 32 * s, v);
            if st_eq(v, r + 80 + 32 * s, 32) == 0 {
                sk_violation(15, a * 100 + s);
            }
            s = s + 1;
        }
        a = a + 1;
    }
    let c = 0;
    while c < SK_NC fuel SK_NC {
        if load64(m + SK_NA * SK_MREC + 8 * c) == 1 && sk_codel[c] > 0 {
            if bk_state_code(sk_codeh + 32 * c) != IF_OK || if_code_len != sk_codel[c] {
                sk_violation(16, c);
            } else {
                let i = 0;
                while i < if_code_len fuel SK_CMAX {
                    if load8(if_code + i) != load8(sk_code + SK_CMAX * c + i) {
                        sk_violation(16, c);
                        break;
                    }
                    i = i + 1;
                }
            }
        }
        c = c + 1;
    }
    let want = sk_t + 512;
    let got = sk_t + 544;
    sk_mroot(m, want);
    state_root(got);
    if st_eq(got, want, 32) == 0 {
        sk_violation(17, 0);
    }
    state_root_full(got);
    if st_eq(got, want, 32) == 0 {
        sk_violation(18, 0);
    }
    td_full_root(got);
    if st_eq(got, want, 32) == 0 || td_fbad != 0 || td_vbad != 0 {
        sk_violation(19, td_fbad * 1000 + td_vbad);
    }
    return 0;
}

fn sk_op(kind: u64) -> u64 {
    if sk_on == SK_OCAP {
        exit(90);
    }
    let o = sk_ops + SK_OREC * sk_on;
    store64(o, kind);
    let a = sk_below(SK_NA);
    store64(o + 8, a);
    let addr = sk_addr + 32 * a;
    if kind == 1 {
        let n = 0;
        if sk_below(3) != 0 {
            n = kvr_next(sk_rng);
            if sk_below(2) == 0 {
                n = n & 255;
            }
        }
        sk_val(o + 32);
        let c = sk_below(4);
        if c == 0 {
            st_cp32(o + 64, st_kempty);
        } else if c == 3 {
            sk_rand(o + 64, 32);
        } else {
            st_cp32(o + 64, sk_codeh + 32 * sk_below(SK_NC));
        }
        if sk_below(8) == 0 {
            // an empty account (EIP-161 deletes it)
            n = 0;
            st_zero32(o + 32);
            st_cp32(o + 64, st_kempty);
        }
        store64(o + 24, n);
        if sk_live == 1 {
            bk_state_set_account(addr, n, o + 32, o + 64);
        }
    } else if kind == 2 {
        let s = sk_below(SK_NS);
        store64(o + 16, s);
        sk_val(o + 32);
        if sk_below(4) == 0 {
            st_zero32(o + 32);
        }
        if sk_live == 1 {
            bk_state_sstore(addr, sk_slot + 32 * s, o + 32);
        }
    } else if kind == 4 {
        if sk_live == 1 {
            bk_state_destroy(addr);
        }
    } else {
        let c = sk_below(SK_NC);
        store64(o + 16, c);
        sk_cpend[c] = 1;
        if sk_live == 1 {
            bk_state_set_code(addr, sk_code + SK_CMAX * c, sk_codel[c]);
        }
    }
    sk_apply(sk_mw, o);
    sk_on = sk_on + 1;
    return 0;
}

fn sk_ack(b: u64) -> u64 {
    mv_put('a'); mv_put('c'); mv_put('k'); mv_put('e'); mv_put('d'); mv_put(' ');
    mv_num(b);
    mv_put('\n');
    mv_flush();
    return 0;
}

// One attempt at block b: 1 when it committed (store and model), 0 when
// it was aborted (model back to the committed one).
fn sk_attempt(b: u64) -> u64 {
    if sk_live == 1 {
        let prev = sk_t + 704;
        state_root(prev);
        if st_begin_one(b, prev) != IF_OK {
            sk_violation(13, b);
        }
    }
    sk_on = 0;
    sk_depth = 0;
    let n = 1 + sk_below(24);
    let j = 0;
    while j < n fuel 1099511627776 {
        let r = sk_below(100);
        if r < 14 {
            sk_op(1);
        } else if r < 56 {
            sk_op(2);
        } else if r < 62 {
            sk_op(3);
        } else if r < 66 {
            sk_op(4);
        } else if r < 76 {
            if sk_depth < SK_DEPTH {
                sk_cps[sk_depth] = 0;
                if sk_live == 1 {
                    sk_cps[sk_depth] = state_checkpoint();
                }
                sk_cpm[sk_depth] = sk_on;
                sk_depth = sk_depth + 1;
            }
        } else if r < 84 {
            if sk_depth > 0 {
                sk_depth = sk_depth - 1;
                if sk_live == 1 {
                    state_revert(sk_cps[sk_depth]);
                }
                sk_on = sk_cpm[sk_depth];
                sk_rebuild(sk_on);
            }
        } else if r < 90 {
            if sk_depth > 0 {
                sk_depth = sk_depth - 1;
            }
        } else if sk_live == 1 {
            let got = sk_t + 544;
            state_root(got);
        }
        j = j + 1;
    }
    if sk_below(5) == 0 {
        if sk_live == 1 {
            bk_state_abort();
            sk_n_aborts = sk_n_aborts + 1;
        }
        sk_copy(sk_mw, sk_mc, SK_MSZ);
        return 0;
    }
    // code created since the last commit becomes durable with this one
    let c = 0;
    while c < SK_NC fuel SK_NC {
        if sk_cpend[c] == 1 {
            store64(sk_mw + SK_NA * SK_MREC + 8 * c, 1);
        }
        sk_cpend[c] = 0;
        c = c + 1;
    }
    if sk_live == 1 {
        if sk_canary == 1 {
            sk_ack(b);
        }
        st_commit_one();
        sk_n_commits = sk_n_commits + 1;
        if sk_canary != 1 {
            sk_ack(b);
        }
    }
    sk_copy(sk_mc, sk_mw, SK_MSZ);
    return 1;
}

// Block b, from its own RNG stream: attempts until one commits.
fn sk_block(b: u64) -> u64 {
    kvr_seed(sk_rng, wadd(wmul(sk_seed, 1000003), b));
    while sk_attempt(b) == 0 fuel 1000000 {
    }
    return 0;
}

fn main() -> u64 {
    st_config(1024, 8192, 64, 1048576);
    st_init();
    st_eip161 = 1;
    sk_rng = arena_alloc(8);
    sk_t = arena_alloc(8192);
    if argc() < 8 {
        exit(64);
    }
    sd_use_arg(1);
    sk_seed = sk_argnum(2, 1);
    sk_run = sk_argnum(3, 0);
    let lo = sk_argnum(4, 0);
    let hi = sk_argnum(5, 0);
    let blocks = sk_argnum(6, 0);
    let kill = sk_argnum(7, 0);
    sk_canary = sk_argnum(8, 0);
    stkv_canary = sk_argnum(9, 0);
    // the chain's fixed universe: addresses, slots, codes from the seed
    kvr_seed(sk_rng, sk_seed);
    sk_addr = arena_alloc(32 * SK_NA);
    sk_slot = st_zalloc(32 * SK_NS);
    sk_code = arena_alloc(SK_CMAX * SK_NC);
    sk_codeh = arena_alloc(32 * SK_NC);
    sk_mc = st_zalloc(SK_MSZ);
    sk_mw = st_zalloc(SK_MSZ);
    sk_ops = arena_alloc(SK_OREC * SK_OCAP);
    let i = 0;
    while i < SK_NA fuel SK_NA {
        sk_rand(sk_addr + 32 * i, 20);
        i = i + 1;
    }
    i = 0;
    while i < SK_NS fuel SK_NS {
        if i < 4 {
            store8(sk_slot + 32 * i + 31, i);
        } else {
            sk_rand(sk_slot + 32 * i, 32);
        }
        i = i + 1;
    }
    sk_codel[0] = 0;
    sk_codel[1] = 1;
    sk_codel[2] = 120;
    sk_codel[3] = 300;
    sk_codel[4] = 1000;
    i = 0;
    while i < SK_NC fuel SK_NC {
        sk_rand(sk_code + SK_CMAX * i, SK_CMAX);
        st_keccak256(sk_code + SK_CMAX * i, sk_codel[i], sk_codeh + 32 * i);
        i = i + 1;
    }
    let kill_at = 0;
    if kill > 0 {
        kvr_seed(sk_rng, wadd(wmul(sk_seed, 7919), sk_run + 1));
        kill_at = 1 + sk_below(kill);
    }
    kv_config(SK_DISK, SK_LOG, SK_POOL);
    sd_attach(SK_DISK);
    sd_kill_at = kill_at;
    let rc = state_open();
    if rc != 0 {
        sk_violation(12, rc);
        return 1;
    }
    let k = st_number;
    if k < lo || k > hi {
        sk_violation(3, k);
    }
    // the model after k blocks: a replay of blocks 1..k
    sk_live = 0;
    sk_mreset(sk_mc);
    sk_mreset(sk_mw);
    let b = 1;
    while b <= k fuel 1099511627776 {
        sk_block(b);
        b = b + 1;
    }
    sk_check(sk_mc);
    mv_put('o'); mv_put('p'); mv_put('e'); mv_put('n'); mv_put(' ');
    mv_num(k);
    mv_put('\n');
    mv_flush();
    sk_live = 1;
    b = k + 1;
    while b <= blocks && sk_bad == 0 fuel 1099511627776 {
        sk_block(b);
        if b % 4 == 0 {
            sk_check(sk_mc);
        }
        b = b + 1;
    }
    sk_word(0);
    sk_kv(1, sk_seed);
    sk_kv(2, sk_run);
    sk_kv(3, k);
    sk_kv(4, lo);
    sk_kv(5, hi);
    sk_kv(20, kill_at);
    sk_kv(7, sk_n_commits);
    sk_kv(8, sk_n_aborts);
    sk_kv(9, kv_n_checkpoints);
    sk_kv(21, sk_n_checks);
    sk_kv(10, sk_bad);
    mv_put('\n');
    mv_flush();
    if sk_bad == 0 {
        return 0;
    }
    return 1;
}
@legacy;
