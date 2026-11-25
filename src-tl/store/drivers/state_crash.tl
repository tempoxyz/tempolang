// state_crash.tl: crash DST, genesis reopen and perf for the persistent
// node state (store/state_kv.tl over store/kv.tl on store/simdisk.tl).
// Declares the iface globals state.tl needs. Prefix sc_.
//
//   state_crash dst [scenarios] [seed] [canary] [kvcanary] [partial] [rec]
//     Each scenario: a fresh disk, state_open, a few random blocks of
//     state_* ops (set_account, sstore incl. zeroing, set_code with codes
//     up to 1000 B, bk_state_destroy (incl. re-creation in the same block),
//     EIP-161 deletes (st_eip161 = 1: empty account writes delete), TIP-1108
//     config commitments (bk_state_set_config_commitment: the leaf's
//     extension item, a 136-byte account value in the store), nested
//     checkpoint/revert, reads, mid-block roots, 1 in 5 blocks aborted)
//     checked against a model; after every block also trie_db's root from
//     scratch over the stored leaves (td_full_root, stored storage roots
//     and branch nodes verified) must equal the model's root; then a power loss aimed at a
//     random disk op or at the n-th fsync ahead (ends of commits and
//     checkpoints), simdisk's fault model (lost, torn, reordered, garbage
//     sectors; no bitrot/misdirected writes); state_open must succeed with
//     exactly k committed blocks, k in {acked, acked + 1}: every account,
//     slot, persisted code, the block number, state_root and
//     state_root_full equal the model after k blocks. Then more blocks
//     (checked), a clean reopen (checked). canary sets stkv_canary,
//     kvcanary kv_canary: each must yield violations. partial: the percent
//     chance the write the crash interrupts got a prefix of its sectors
//     out; rec: the percent chance state_open itself loses power at one of
//     its first ops (then it runs again), and with rec a clean power loss
//     right after recovery must reopen to the same k.
//   state_crash genesis < lines   (A/K/R lines of drivers/genesis_vec.tl)
//     loads a genesis through state_*, commits it as block 0 on a 64 MiB
//     disk, reopens, compares state_root, state_root_full and the block
//     number with R; then a block on top, reopen, compare again.
//   state_crash perf [accounts] [blocks] [dirty]
//     seeds accounts x 4 slots (block 0), then blocks of dirty random
//     writes with state_root + persisted commit; then a reopen. Prints
//     blocks/s and open ms (clock_gettime).
// Prints summary lines; exit 0 iff no violation.

const IF_OK = 0;
const IF_UNAVAILABLE = 1;
const IF_INVALID = 2;
var if_nonce: u64;
var if_rec: u64;          // node/iface.tl's, which store/state.tl writes
var if_code: u64;
var if_code_len: u64;

var sc_words: [u8; 512] = "state_crash|scenarios|survived|violations|blocks|commits|aborts|crashes|k_acked|k_next|ckpts|reopens|canary|kvcanary|VIOLATION|seed|scenario|open_rc|number|acct|slot|code|root|root_full|genesis|ok|FAIL|perf|accounts|dirty|blocks_per_s_x100|open_ms|commit_us|open_accts|open_slots|open_codes|reopen|no_crash|kv_puts|wal_bytes|tdroot|destroys|wipes|roots|td_seeks|td_gets|node_puts|kv_dels|partial|recovery_cuts|";
var sc_arg: [u8; 64];

fn sc_word(k: u64) -> u64 {
    let i = 0;
    let w = 0;
    while i < 512 fuel 512 {
        let c = sc_words[i];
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

fn sc_kv(k: u64, v: u64) -> u64 {
    mv_put(' ');
    sc_word(k);
    mv_put('=');
    mv_num(v);
    return 0;
}

fn sc_argnum(i: u64, dflt: u64) -> u64 {
    if argc() <= i {
        return dflt;
    }
    let l = argv(i, sc_arg, 0, 64);
    let v = 0;
    let j = 0;
    while j < l fuel 64 {
        v = v * 10 + (sc_arg[j] - '0');
        j = j + 1;
    }
    return v;
}

var sc_rng: u64;

fn sc_below(n: u64) -> u64 {
    return kvr_below(sc_rng, n);
}

fn sc_rand(dst: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 4096 {
        store8(dst + i, kvr_next(sc_rng) & 255);
        i = i + 1;
    }
    return 0;
}

fn sc_copy(d: u64, s: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 1099511627776 {
        store64(d + i, load64(s + i));
        i = i + 8;
    }
    return 0;
}

fn sc_now_us() -> u64 {
    let ts = sc_t + 4000;
    syscall6(228, 1, ts, 0, 0, 0, 0);
    return load64(ts) * 1000000 + load64(ts + 8) / 1000;
}

// --- model ------------------------------------------------------------------

const SC_NA = 24;
const SC_NS = 16;
const SC_NC = 5;
const SC_MREC = 624;     // exists, nonce, bal 32, ch 32, NS slots x 32, config commitment 32
const SC_MCC = 592;      // the commitment's offset in a record
const SC_MSZ = 15016;    // NA x MREC + NC code flags (8 each)
const SC_OREC = 96;
const SC_OCAP = 8192;
const SC_DEPTH = 8;
const SC_CMAX = 1024;
const SC_DISK = 2097152;
const SC_LOG = 32768;
const SC_POOL = 512;

var sc_addr: u64;
var sc_slot: u64;
var sc_code: u64;
var sc_codel: [u64; SC_NC];
var sc_cpend: [u64; SC_NC];
var sc_codeh: u64;
var sc_mc: u64;          // committed (acknowledged) model
var sc_mw: u64;          // working model
var sc_ops: u64;
@capacity(SC_OCAP, fatal) var sc_on: u64;
var sc_cps: [u64; SC_DEPTH];
var sc_cpm: [u64; SC_DEPTH];
@capacity(SC_DEPTH, drop) var sc_depth: u64;
var sc_bad: u64;
var sc_sbad: u64;
var sc_t: u64;
var sc_seed: u64;
var sc_scen: u64;
var sc_num: u64;         // committed blocks (the last committed number)
var sc_n_blocks: u64;
var sc_n_commits: u64;
var sc_n_aborts: u64;
var sc_n_destroys: u64;

fn sc_violation(what: u64, v: u64) -> u64 {
    if sc_bad < 10 {
        sc_word(14);
        sc_kv(15, sc_seed);
        sc_kv(16, sc_scen);
        mv_put(' ');
        sc_word(what);
        mv_put('=');
        mv_num(v);
        mv_put('\n');
        mv_flush();
    }
    sc_bad = sc_bad + 1;
    sc_sbad = sc_sbad + 1;
    return 0;
}

fn sc_val(dst: u64) -> u64 {
    st_zero32(dst);
    let r = sc_below(4);
    if r == 1 {
        store8(dst + 31, 1 + sc_below(255));
    } else if r == 2 {
        sc_rand(dst + 24, 8);
    } else if r == 3 {
        sc_rand(dst, 32);
    }
    return 0;
}

fn sc_mreset(m: u64) -> u64 {
    let i = 0;
    while i < SC_MSZ fuel 1099511627776 {
        store64(m + i, 0);
        i = i + 8;
    }
    i = 0;
    while i < SC_NA fuel SC_NA {
        st_cp32(m + SC_MREC * i + 48, st_kempty);
        i = i + 1;
    }
    return 0;
}

fn sc_mtouch(m: u64) -> u64 {
    if load64(m) == 0 {
        store64(m, 1);
        store64(m + 8, 0);
        st_zero32(m + 16);
        st_cp32(m + 48, st_kempty);
    }
    return 0;
}

// Model of bk_state_destroy / an EIP-161 delete: the account and its slots.
fn sc_mdestroy(m: u64) -> u64 {
    let i = 0;
    while i < SC_MREC fuel SC_MREC {
        store64(m + i, 0);
        i = i + 8;
    }
    st_cp32(m + 48, st_kempty);
    return 0;
}

fn sc_apply(w: u64, o: u64) -> u64 {
    let k = load64(o);
    let m = w + SC_MREC * load64(o + 8);
    if k == 1 && st_eip161 == 1 && load64(o + 24) == 0 && st_is_zero32(o + 32) == 1 && st_eq(o + 64, st_kempty, 32) == 1 {
        sc_mdestroy(m);
    } else if k == 1 {
        store64(m, 1);
        store64(m + 8, load64(o + 24));
        st_cp32(m + 16, o + 32);
        st_cp32(m + 48, o + 64);
    } else if k == 2 {
        sc_mtouch(m);
        st_cp32(m + 80 + 32 * load64(o + 16), o + 32);
    } else if k == 4 {
        sc_mdestroy(m);
    } else if k == 5 {
        sc_mtouch(m);
        st_cp32(m + SC_MCC, o + 32);
    } else {
        sc_mtouch(m);
        st_cp32(m + 48, sc_codeh + 32 * load64(o + 16));
    }
    return 0;
}

fn sc_rebuild(n: u64) -> u64 {
    sc_copy(sc_mw, sc_mc, SC_MSZ);
    let i = 0;
    while i < n fuel SC_OCAP {
        sc_apply(sc_mw, sc_ops + SC_OREC * i);
        i = i + 1;
    }
    return 0;
}

fn sc_mroot(m: u64, out: u64) -> u64 {
    sr_begin();
    let a = 0;
    while a < SC_NA fuel SC_NA {
        let r = m + SC_MREC * a;
        if load64(r) == 1 {
            sr_account(sc_addr + 32 * a, load64(r + 8), r + 16, r + 48);
            sr_account_ext(r + SC_MCC);
            let s = 0;
            while s < SC_NS fuel SC_NS {
                sr_slot(sc_slot + 32 * s, r + 80 + 32 * s);
                s = s + 1;
            }
        }
        a = a + 1;
    }
    sr_root(out);
    return 0;
}

// Everything readable equals model m.
fn sc_check(m: u64) -> u64 {
    let bal = sc_t + 576;
    let ch = sc_t + 608;
    let v = sc_t + 640;
    let a = 0;
    while a < SC_NA fuel SC_NA {
        let r = m + SC_MREC * a;
        bk_state_account(sc_addr + 32 * a, bal, ch);
        let ok = 1;
        if load64(r) == 1 {
            if if_nonce != load64(r + 8) || st_eq(bal, r + 16, 32) == 0 || st_eq(ch, r + 48, 32) == 0 {
                ok = 0;
            }
        } else if if_nonce != 0 || st_is_zero32(bal) == 0 || st_eq(ch, st_kempty, 32) == 0 {
            ok = 0;
        }
        if bk_state_config_commitment(sc_addr + 32 * a, v) != IF_OK || st_eq(v, r + SC_MCC, 32) == 0 {
            ok = 0;
        }
        if ok == 0 {
            sc_violation(19, a);
        }
        let s = 0;
        while s < SC_NS fuel SC_NS {
            bk_state_sload(sc_addr + 32 * a, sc_slot + 32 * s, v);
            if st_eq(v, r + 80 + 32 * s, 32) == 0 {
                sc_violation(20, a * 100 + s);
            }
            s = s + 1;
        }
        a = a + 1;
    }
    let c = 0;
    while c < SC_NC fuel SC_NC {
        if load64(m + SC_NA * SC_MREC + 8 * c) == 1 && sc_codel[c] > 0 {
            if bk_state_code(sc_codeh + 32 * c) != IF_OK || if_code_len != sc_codel[c] {
                sc_violation(21, c);
            } else {
                let i = 0;
                while i < if_code_len fuel SC_CMAX {
                    if load8(if_code + i) != load8(sc_code + SC_CMAX * c + i) {
                        sc_violation(21, c);
                        break;
                    }
                    i = i + 1;
                }
            }
        }
        c = c + 1;
    }
    let want = sc_t + 512;
    let got = sc_t + 544;
    sc_mroot(m, want);
    state_root(got);
    if st_eq(got, want, 32) == 0 {
        sc_violation(22, 0);
    }
    state_root_full(got);
    if st_eq(got, want, 32) == 0 {
        sc_violation(23, 0);
    }
    if stkv_on == 1 {
        // the store itself: trie_db's root from scratch over the stored
        // leaves, stored storage roots and branch nodes verified
        td_full_root(got);
        if st_eq(got, want, 32) == 0 || td_fbad != 0 || td_vbad != 0 {
            sc_violation(40, td_fbad * 1000 + td_vbad);
        }
    }
    return 0;
}

fn sc_op(kind: u64) -> u64 {
    if sc_on == SC_OCAP {
        exit(90);
    }
    let o = sc_ops + SC_OREC * sc_on;
    store64(o, kind);
    let a = sc_below(SC_NA);
    store64(o + 8, a);
    let addr = sc_addr + 32 * a;
    if kind == 1 {
        let n = 0;
        if sc_below(3) != 0 {
            n = kvr_next(sc_rng);
            if sc_below(2) == 0 {
                n = n & 255;
            }
        }
        sc_val(o + 32);
        let c = sc_below(4);
        if c == 0 {
            st_cp32(o + 64, st_kempty);
        } else if c == 3 {
            sc_rand(o + 64, 32);
        } else {
            st_cp32(o + 64, sc_codeh + 32 * sc_below(SC_NC));
        }
        if sc_below(8) == 0 {
            // an empty account (EIP-161 deletes it when st_eip161 = 1)
            n = 0;
            st_zero32(o + 32);
            st_cp32(o + 64, st_kempty);
        }
        store64(o + 24, n);
        bk_state_set_account(addr, n, o + 32, o + 64);
    } else if kind == 2 {
        let s = sc_below(SC_NS);
        store64(o + 16, s);
        sc_val(o + 32);
        if sc_below(4) == 0 {
            st_zero32(o + 32);
        }
        bk_state_sstore(addr, sc_slot + 32 * s, o + 32);
    } else if kind == 4 {
        bk_state_destroy(addr);
        sc_n_destroys = sc_n_destroys + 1;
    } else if kind == 5 {
        if sc_below(4) == 0 {
            st_zero32(o + 32);
        } else {
            sc_rand(o + 32, 32);
        }
        bk_state_set_config_commitment(addr, o + 32);
    } else {
        let c = sc_below(SC_NC);
        store64(o + 16, c);
        sc_cpend[c] = 1;
        bk_state_set_code(addr, sc_code + SC_CMAX * c, sc_codel[c]);
    }
    sc_apply(sc_mw, o);
    sc_on = sc_on + 1;
    return 0;
}

// One random block; returns 1 when it committed. check: full check after.
fn sc_block(maxops: u64, check: u64) -> u64 {
    let prev = sc_t + 704;
    state_root(prev);
    if st_begin_one(sc_num + 1, prev) != IF_OK {
        sc_violation(18, sc_num + 1);
    }
    sc_on = 0;
    sc_depth = 0;
    let n = 1 + sc_below(maxops);
    let j = 0;
    while j < n fuel 1099511627776 {
        let r = sc_below(100);
        if r < 14 {
            sc_op(1);
        } else if r < 56 {
            sc_op(2);
        } else if r < 62 {
            sc_op(3);
        } else if r < 66 {
            sc_op(4);
        } else if r < 76 {
            if sc_depth < SC_DEPTH {
                sc_cps[sc_depth] = state_checkpoint();
                sc_cpm[sc_depth] = sc_on;
                sc_depth = sc_depth + 1;
            }
        } else if r < 84 {
            if sc_depth > 0 {
                sc_depth = sc_depth - 1;
                state_revert(sc_cps[sc_depth]);
                sc_on = sc_cpm[sc_depth];
                sc_rebuild(sc_on);
            }
        } else if r < 90 {
            if sc_depth > 0 {
                sc_depth = sc_depth - 1;
            }
        } else if r < 94 {
            sc_op(5);
        } else {
            let got = sc_t + 544;
            state_root(got);
        }
        j = j + 1;
    }
    sc_n_blocks = sc_n_blocks + 1;
    if sc_below(5) == 0 {
        bk_state_abort();
        sc_copy(sc_mw, sc_mc, SC_MSZ);
        sc_n_aborts = sc_n_aborts + 1;
        if check == 1 {
            sc_check(sc_mc);
        }
        return 0;
    }
    // code created since the last commit becomes durable with this one
    let c = 0;
    while c < SC_NC fuel SC_NC {
        if sc_cpend[c] == 1 {
            store64(sc_mw + SC_NA * SC_MREC + 8 * c, 1);
        }
        c = c + 1;
    }
    st_commit_one();
    sc_n_commits = sc_n_commits + 1;
    return 1;
}

fn sc_cpend_clear() -> u64 {
    let c = 0;
    while c < SC_NC fuel SC_NC {
        sc_cpend[c] = 0;
        c = c + 1;
    }
    return 0;
}

// The block was committed (in memory): the model follows.
fn sc_committed() -> u64 {
    sc_copy(sc_mc, sc_mw, SC_MSZ);
    sc_num = sc_num + 1;
    sc_cpend_clear();
    return 0;
}

fn sc_reopen_check(m: u64) -> u64 {
    let rc = state_open();
    if rc != 0 {
        sc_violation(17, rc);
        return 1;
    }
    if st_number != sc_num {
        sc_violation(18, st_number);
    }
    sc_cpend_clear();
    sc_check(m);
    return 0;
}

fn sc_dst() -> u64 {
    let scen = sc_argnum(2, 200);
    sc_seed = sc_argnum(3, 1);
    stkv_canary = sc_argnum(4, 0);
    kv_canary = sc_argnum(5, 0);
    sd_partial_pct = sc_argnum(6, 0);
    let rec_pct = sc_argnum(7, 0);
    let rcuts = 0;
    st_eip161 = 1;
    let maxops = 24;
    kvr_seed(sc_rng, sc_seed);
    sc_addr = arena_alloc(32 * SC_NA);
    sc_slot = st_zalloc(32 * SC_NS);
    sc_code = arena_alloc(SC_CMAX * SC_NC);
    sc_codeh = arena_alloc(32 * SC_NC);
    sc_mc = st_zalloc(SC_MSZ);
    sc_mw = st_zalloc(SC_MSZ);
    sc_ops = arena_alloc(SC_OREC * SC_OCAP);
    let i = 0;
    while i < SC_NA fuel SC_NA {
        sc_rand(sc_addr + 32 * i, 20);
        i = i + 1;
    }
    i = 0;
    while i < SC_NS fuel SC_NS {
        if i < 4 {
            store8(sc_slot + 32 * i + 31, i);
        } else {
            sc_rand(sc_slot + 32 * i, 32);
        }
        i = i + 1;
    }
    sc_codel[0] = 0;
    sc_codel[1] = 1;
    sc_codel[2] = 120;
    sc_codel[3] = 300;
    sc_codel[4] = 1000;
    i = 0;
    while i < SC_NC fuel SC_NC {
        sc_rand(sc_code + SC_CMAX * i, SC_CMAX);
        st_keccak256(sc_code + SC_CMAX * i, sc_codel[i], sc_codeh + 32 * i);
        i = i + 1;
    }
    kv_config(SC_DISK, SC_LOG, SC_POOL);
    let survived = 0;
    let crashes = 0;
    let kacked = 0;
    let knext = 0;
    let nocrash = 0;
    let reopens = 0;
    sc_scen = 0;
    while sc_scen < scen fuel 1099511627776 {
        sc_sbad = 0;
        sd_init(SC_DISK, wadd(wmul(sc_seed, 1000003), sc_scen));
        sd_faults = 1;
        sc_mreset(sc_mc);
        sc_mreset(sc_mw);
        sc_cpend_clear();
        sc_num = 0;
        sc_reopen_check(sc_mc);
        // warm up: a few blocks with full checks
        let pre = sc_below(12);
        let b = 0;
        while b < pre fuel 1099511627776 {
            if sc_block(maxops, 1) == 1 {
                sc_committed();
                sc_check(sc_mc);
            }
            b = b + 1;
        }
        // aim the power loss
        if sc_below(2) == 0 {
            sd_crash_at = sd_ops + 1 + sc_below(80);
        } else {
            sd_crash_fs = sd_fsyncs + 1 + sc_below(24);
        }
        let pre_m = 0;
        b = 0;
        while sd_crashed == 0 && b < 400 fuel 1099511627776 {
            let snap_num = sc_num;
            let com = sc_block(maxops, 0);
            if com == 1 {
                if sd_crashed == 1 {
                    // the in-flight commit: model after it is sc_mw
                    pre_m = 1;
                } else {
                    sc_committed();
                }
            }
            b = b + 1;
        }
        if sd_crashed == 0 {
            sd_clear_targets();
            nocrash = nocrash + 1;
        } else {
            sd_crash();
            crashes = crashes + 1;
            if rec_pct != 0 && sc_below(100) < rec_pct {
                // recovery itself loses power at one of its first ops
                sd_crash_at = sd_ops + 1 + sc_below(6);
            }
            let rc = state_open();
            if sd_crashed == 1 {
                rcuts = rcuts + 1;
                sd_crash();
                sd_clear_targets();
                rc = state_open();
            }
            sd_clear_targets();
            if rc == 0 && rec_pct != 0 {
                // and a clean power loss right after recovery: reopening
                // must give the same k (recovery is idempotent)
                let k0 = st_number;
                sd_faults = 0;
                sd_crash();
                sd_faults = 1;
                rc = state_open();
                if rc == 0 && st_number != k0 {
                    sc_violation(18, st_number);
                }
            }
            if rc != 0 {
                sc_violation(17, rc);
            } else if st_number == sc_num {
                kacked = kacked + 1;
                sc_cpend_clear();
                sc_copy(sc_mw, sc_mc, SC_MSZ);
                sc_check(sc_mc);
            } else if pre_m == 1 && st_number == sc_num + 1 {
                knext = knext + 1;
                sc_committed();
                sc_check(sc_mc);
            } else {
                sc_violation(18, st_number);
            }
            if rc == 0 {
                // the store goes on from k
                let post = 1 + sc_below(6);
                b = 0;
                while b < post fuel 1099511627776 {
                    if sc_block(maxops, 1) == 1 {
                        sc_committed();
                        sc_check(sc_mc);
                    }
                    b = b + 1;
                }
                // clean restart (no power loss)
                sc_reopen_check(sc_mc);
                reopens = reopens + 1;
            }
        }
        if sc_sbad == 0 {
            survived = survived + 1;
        }
        sc_scen = sc_scen + 1;
    }
    sc_word(0);
    sc_kv(15, sc_seed);
    sc_kv(1, scen);
    sc_kv(7, crashes);
    sc_kv(2, survived);
    sc_kv(8, kacked);
    sc_kv(9, knext);
    sc_kv(37, nocrash);
    sc_kv(4, sc_n_blocks);
    sc_kv(5, sc_n_commits);
    sc_kv(6, sc_n_aborts);
    sc_kv(10, kv_n_checkpoints);
    sc_kv(41, sc_n_destroys);
    sc_kv(42, stkv_n_wipes);
    sc_kv(43, stkv_n_roots);
    sc_kv(11, reopens);
    sc_kv(12, stkv_canary);
    sc_kv(13, kv_canary);
    if rec_pct != 0 || sd_partial_pct != 0 {
        sc_kv(48, sd_partial_pct);
        sc_kv(49, rcuts);
    }
    sc_kv(3, sc_bad);
    mv_put('\n');
    mv_flush();
    if sc_bad == 0 {
        return 0;
    }
    return 1;
}

// --- genesis ----------------------------------------------------------------

fn sc_word32(dst: u64) -> u64 {
    let n = mv_unhex(sc_t + 3072);
    if n > 32 {
        exit(6);
    }
    st_zero32(dst);
    rlp_copy(dst + 32 - n, sc_t + 3072, n);
    return 0;
}

fn sc_groot(want: u64, what: u64) -> u64 {
    let got = sc_t + 1024;
    state_root(got);
    if st_eq(got, want, 32) == 0 {
        sc_violation(22, what);
    }
    state_root_full(got);
    if st_eq(got, want, 32) == 0 {
        sc_violation(23, what);
    }
    return 0;
}

fn sc_genesis() -> u64 {
    mv_kb = arena_alloc(4194304);
    mv_vb = arena_alloc(4194304);
    let ab = sc_t;
    mv_read_all();
    kv_config(67108864, 16777216, 8192);
    sd_init(67108864, 1);
    sd_faults = 0;
    let rc = state_open();
    if rc != 0 {
        sc_violation(17, rc);
    }
    st_begin_one(0, 0);
    let accts = 0;
    let slots = 0;
    let want = sc_t + 960;
    let have = 0;
    while mv_pos < mv_len fuel 1099511627776 {
        let n = mv_tok();
        if n == 0 {
            mv_eol();
            continue;
        }
        let c = mv_in[mv_tok_s];
        if c == 'A' {
            mv_tok();
            if mv_unhex(ab) != 20 {
                exit(5);
            }
            mv_tok();
            sc_word32(ab + 32);
            let nonce = 0;
            let q = 24;
            while q < 32 fuel 8 {
                nonce = (nonce << 8) | load8(ab + 32 + q);
                q = q + 1;
            }
            mv_tok();
            sc_word32(ab + 64);
            mv_tok();
            let cl = mv_unhex(mv_kb);
            bk_state_set_account(ab, nonce, ab + 64, st_kempty);
            if cl > 0 {
                bk_state_set_code(ab, mv_kb, cl);
            }
            accts = accts + 1;
        } else if c == 'K' {
            mv_tok();
            sc_word32(ab + 128);
            mv_tok();
            sc_word32(ab + 160);
            bk_state_sstore(ab, ab + 128, ab + 160);
            slots = slots + 1;
        } else if c == 'R' {
            mv_tok();
            if mv_unhex(mv_vb) != 32 {
                exit(7);
            }
            st_cp32(want, mv_vb);
            have = 1;
        } else {
            exit(10);
        }
        mv_eol();
    }
    if have == 0 {
        exit(8);
    }
    sc_groot(want, 0);
    let t0 = sc_now_us();
    st_commit_one();
    let t1 = sc_now_us();
    // power cycle (nothing pending after an acknowledged commit) + reopen
    sd_crash();
    rc = state_open();
    let t2 = sc_now_us();
    if rc != 0 {
        sc_violation(17, rc);
    }
    if st_number != 0 {
        sc_violation(18, st_number);
    }
    sc_groot(want, 1);
    let oa = stkv_open_accts;
    let os = stkv_open_slots;
    let oc = stkv_open_codes;
    // genesis code must read back
    // a block on top, reopen: the root must follow
    st_begin_one(1, want);
    store64(ab + 200, 0);
    st_zero32(ab + 200);
    store8(ab + 200 + 19, 0x42);
    st_zero32(ab + 240);
    store8(ab + 240 + 31, 7);
    bk_state_set_account(ab + 200, 1, ab + 240, st_kempty);
    bk_state_sstore(ab, ab + 128, ab + 240);
    let r1 = sc_t + 1100;
    state_root(r1);
    st_commit_one();
    sd_crash();
    rc = state_open();
    if rc != 0 {
        sc_violation(17, rc);
    }
    if st_number != 1 {
        sc_violation(18, st_number);
    }
    sc_groot(r1, 2);
    sc_word(24);
    mv_put(' ');
    if sc_bad == 0 {
        sc_word(25);
    } else {
        sc_word(26);
    }
    sc_kv(28, accts);
    sc_kv(20, slots);
    sc_kv(33, oa);
    sc_kv(34, os);
    sc_kv(35, oc);
    sc_kv(32, t1 - t0);
    sc_kv(31, (t2 - t1) / 1000);
    sc_kv(38, stkv_n_puts);
    sc_kv(39, kv_n_wal_bytes);
    sc_kv(3, sc_bad);
    mv_put('\n');
    mv_flush();
    if sc_bad == 0 {
        return 0;
    }
    return 1;
}

// --- perf -------------------------------------------------------------------

fn sc_perf() -> u64 {
    let nacc = sc_argnum(2, 10000);
    let blocks = sc_argnum(3, 100);
    let dirty = sc_argnum(4, 1000);
    kvr_seed(sc_rng, 7);
    kv_config(134217728, 16777216, 16384);
    sd_init(134217728, 1);
    sd_faults = 0;
    if state_open() != 0 {
        exit(9);
    }
    let addrs = arena_alloc(32 * nacc + 32);
    let slot = sc_t + 64;
    let val = sc_t + 96;
    let bal = sc_t + 128;
    let out = sc_t + 160;
    st_begin_one(0, 0);
    let i = 0;
    while i < nacc fuel 1099511627776 {
        sc_rand(addrs + 32 * i, 20);
        sc_val(bal);
        bk_state_set_account(addrs + 32 * i, i, bal, st_kempty);
        let s = 0;
        while s < 4 fuel 4 {
            st_zero32(slot);
            store8(slot + 31, s);
            sc_rand(val, 32);
            bk_state_sstore(addrs + 32 * i, slot, val);
            s = s + 1;
        }
        i = i + 1;
    }
    state_root(out);
    st_commit_one();
    let t0 = sc_now_us();
    let ct = 0;
    let b = 0;
    while b < blocks fuel 1099511627776 {
        st_begin_one(b + 1, 0);
        let k = 0;
        while k < dirty fuel 1099511627776 {
            let a = addrs + 32 * sc_below(nacc);
            if sc_below(4) == 0 {
                sc_val(bal);
                bk_state_set_account(a, k, bal, st_kempty);
            } else {
                st_zero32(slot);
                store8(slot + 31, sc_below(8));
                sc_val(val);
                bk_state_sstore(a, slot, val);
            }
            k = k + 1;
        }
        state_root(out);
        let c0 = sc_now_us();
        st_commit_one();
        ct = ct + (sc_now_us() - c0);
        b = b + 1;
    }
    let t1 = sc_now_us();
    sd_crash();
    if state_open() != 0 {
        exit(11);
    }
    let t2 = sc_now_us();
    let got = sc_t + 200;
    state_root(got);
    if st_eq(got, out, 32) == 0 {
        sc_violation(22, 0);
    }
    sc_word(27);
    sc_kv(28, nacc);
    sc_kv(4, blocks);
    sc_kv(29, dirty);
    sc_kv(30, blocks * 100000000 / (t1 - t0 + 1));
    sc_kv(32, ct / (blocks + 1));
    sc_kv(31, (t2 - t1) / 1000);
    sc_kv(34, stkv_open_slots);
    sc_kv(10, kv_n_checkpoints);
    sc_kv(44, td_n_seeks / (blocks + 1));
    sc_kv(45, td_n_gets / (blocks + 1));
    sc_kv(46, td_n_puts / (blocks + 1));
    sc_kv(38, stkv_n_puts / (blocks + 1));
    sc_kv(3, sc_bad);
    mv_put('\n');
    mv_flush();
    return sc_bad;
}

fn main() -> u64 {
    let mode = 'd';
    if argc() > 1 {
        argv(1, sc_arg, 0, 64);
        mode = sc_arg[0];
    }
    if mode == 'd' {
        // 24 accounts x 16 slots: small slabs keep reopen cheap
        st_config(1024, 8192, 64, 1048576);
    }
    st_init();
    sc_rng = arena_alloc(8);
    store64(sc_rng, 0);
    sc_t = arena_alloc(8192);
    if mode == 'g' {
        return sc_genesis();
    }
    if mode == 'p' {
        return sc_perf();
    }
    return sc_dst();
}

@legacy;
