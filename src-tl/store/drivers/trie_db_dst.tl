// trie_db DST, crash DST and bench for src-tl/store/trie_db.tl on kv.tl
// (tdb_kv.tl) over simdisk, driving the trie API directly the way a state
// layer does (state.tl's kv backing lives elsewhere). Prefix tq_.
//
//   trie_db_dst dst [blocks] [maxops] [seed] [canary]
//     hashed state model (accounts by hashed address: nonce, balance, code
//     hash; slots by hashed slot): committed C and working W. Blocks of
//     random account writes (incl. empty accounts and re-creation), slot
//     writes (incl. zeroing), storage wipes (selfdestruct-like: account
//     removed, its whole storage deleted, maybe re-created in the same
//     block) and mid-block roots; 10% aborted; 10% followed by a reopen
//     (kv_open). Every root (mid-block and committed) must equal a
//     from-scratch MPT over the model; after every block also the
//     from-scratch root over the stored leaves (td_full_root), stored
//     storage roots right (td_fbad = 0) and every stored branch node
//     rebuilt from the leaves and compared, no orphans (td_vbad = 0).
//     canary: 1 stale stored hash reused, 2 node deletes dropped, 3 wipes
//     not staged, 4 no node updates written (each must be caught).
//   trie_db_dst crash [blocks] [maxops] [seed] [canary] [partial]
//     the same, with a power loss aimed into most commits (fsync, write or
//     op targets, sometimes again in recovery) and clean power cycles
//     (partial: the percent chance the interrupted write got a prefix of
//     its sectors out);
//     after kv_open the root (from stored nodes, empty prefix set) must be
//     the last acknowledged block's or the in-flight block's, the model
//     follows, and the checks above hold.
//   trie_db_dst oracle [blocks] [maxops] [seed]
//     dst, also writing each committed block as H/X/Z lines (W against C,
//     pre-hashed keys; a wiped account is destroyed and re-listed) and
//     "R <incremental root>" for oracle/ tl-trie, which roots the whole
//     state from scratch with alloy-trie and compares.
//   trie_db_dst genesis < lines   (A/K/R lines of drivers/genesis_vec.tl)
//     the state in one commit; the root must equal R when computed, after
//     a power cycle (from stored nodes) and from scratch over the leaves.
//   trie_db_dst bench [accounts] [blocks] [dirty]
//     seeds accounts (4 slots each), then blocks of dirty random slot +
//     account writes, each root + commit; prints counters (time it from
//     the shell for blocks/s).
// Prints one summary line; exit 0 iff no mismatch.

const TQ_NA = 64;
const TQ_NS = 32;
const TQ_AREC = 120;     // exists, nonce, bal 32, ch 32, sroot 32, wiped
const TQ_SREC = 32;

var tq_arg: [u8; 64];
var tq_rng: u64;
var tq_hk: u64;
var tq_hs: u64;
var tq_ca: u64;
var tq_wa: u64;
var tq_cs: u64;
var tq_ws: u64;
var tq_t: u64;
var tq_ov: u64;
var tq_ovb: u64;
var tq_ovq: u64;
var tq_eroot: u64;
var tq_kempty: u64;
var tq_bad: u64;
var tq_seed: u64;
var tq_block: u64;
var tq_roots: u64;
var tq_full: u64;
var tq_ops: u64;
var tq_wipes: u64;
var tq_aborts: u64;
var tq_reopens: u64;
var tq_commits: u64;
var tq_crashes: u64;
var tq_rcrashes: u64;
var tq_rnew: u64;
var tq_rold: u64;
var tq_mode: u64;
var tq_canary: u64;
var tq_emit: u64;

var tq_words: [u8; 400] = "trie_db_dst|seed|blocks|ops|root_checks|full_checks|mismatches|canary|wipes|aborts|reopens|commits|crashes|recovery_crashes|recovered_new|recovered_old|MISMATCH|block|root|full|fbad|vbad|recover|bench|accounts|dirty|gets|seeks|hash_items|leaf_items|node_puts|node_dels|genesis|slots|nodes|";

fn tq_str(s: u64) -> u64 {
    let i = 0;
    let w = 0;
    while i < 400 fuel 400 {
        let c = tq_words[i];
        if c == '|' {
            if w == s {
                return 0;
            }
            w = w + 1;
        } else if w == s {
            mv_put(c);
        }
        i = i + 1;
    }
    return 0;
}

fn tq_kv(k: u64, v: u64) -> u64 {
    mv_put(' ');
    tq_str(k);
    mv_put('=');
    mv_num(v);
    return 0;
}

fn tq_argnum(i: u64, dflt: u64) -> u64 {
    if argc() <= i {
        return dflt;
    }
    let l = argv(i, tq_arg, 0, 64);
    let v = 0;
    let j = 0;
    while j < l fuel 64 {
        v = v * 10 + (tq_arg[j] - '0');
        j = j + 1;
    }
    return v;
}

fn tq_below(n: u64) -> u64 {
    return kvr_below(tq_rng, n);
}

fn tq_rand(dst: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 1099511627776 {
        store8(dst + i, kvr_next(tq_rng) & 255);
        i = i + 1;
    }
    return 0;
}

fn tq_copy(d: u64, s: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 1099511627776 {
        store64(d + i, load64(s + i));
        i = i + 8;
    }
    return 0;
}

fn tq_eq(a: u64, b: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 1099511627776 {
        if load64(a + i) != load64(b + i) {
            return 0;
        }
        i = i + 8;
    }
    return 1;
}

fn tq_zero(p: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 1099511627776 {
        store64(p + i, 0);
        i = i + 8;
    }
    return 0;
}

fn tq_is_zero32(p: u64) -> u64 {
    if (load64(p) | load64(p + 8) | load64(p + 16) | load64(p + 24)) == 0 {
        return 1;
    }
    return 0;
}

fn tq_mismatch(what: u64) -> u64 {
    if tq_bad < 10 {
        tq_str(16);
        tq_kv(1, tq_seed);
        tq_kv(17, tq_block);
        mv_put(' ');
        tq_str(what);
        mv_put('\n');
    }
    tq_bad = tq_bad + 1;
    return 0;
}

fn tq_val(dst: u64) -> u64 {
    tq_zero(dst, 32);
    let r = tq_below(4);
    if r == 1 {
        store8(dst + 31, 1 + tq_below(255));
    } else if r == 2 {
        tq_rand(dst + 24, 8);
    } else if r == 3 {
        tq_rand(dst, 32);
    }
    return 0;
}

fn tq_acc(m: u64, a: u64) -> u64 { return m + TQ_AREC * a; }
fn tq_slot(m: u64, a: u64, s: u64) -> u64 { return m + TQ_SREC * (a * TQ_NS + s); }

fn tq_leaf(r: u64, sr: u64, out: u64) -> u64 {
    let pay = tq_t + 2048;
    let o = 0;
    o = o + rlp_put_u64_s(pay, 6144, o, load64(r + 8));
    o = o + rlp_put_uint_be_s(pay, 6144, o, r + 16, 32);
    o = o + rlp_put_bytes_s(pay, 6144, o, sr, 32);
    o = o + rlp_put_bytes_s(pay, 6144, o, r + 48, 32);
    return mpt_wrap_s(out, rlp_hlen(o) + o, 0, pay, o);
}

fn tq_slot_leaf(v: u64, out: u64) -> u64 {
    let w = rlp_put_uint_be_s(out, 33, 0, v, 32);
    if w == 1 && load8(out) == 0x80 {
        return 0;
    }
    return w;
}

// From-scratch root over model (am, sm) into out; storage roots into a
// scratch copy (the model's own sroot fields belong to tq_inc_root).
fn tq_model_root(am: u64, sm: u64, out: u64) -> u64 {
    let m = mpt_mark();
    let v = tq_t + 1024;
    let acc = tq_t + 1536;
    let sr = tq_t + 3500;
    let a = 0;
    while a < TQ_NA fuel TQ_NA {
        let r = tq_acc(am, a);
        if load64(r) == 1 {
            let k = mpt_mark();
            let s = 0;
            while s < TQ_NS fuel TQ_NS {
                let w = tq_slot_leaf(tq_slot(sm, a, s), v);
                if w > 0 {
                    mpt_put(tq_hs + 32 * s, 32, v, w);
                }
                s = s + 1;
            }
            mpt_root(k, sr);
            mpt_truncate(k);
            let l = tq_leaf(r, sr, acc);
            mpt_put(tq_hk + 32 * a, 32, acc, l);
        }
        a = a + 1;
    }
    mpt_root(m, out);
    mpt_truncate(m);
    return 0;
}

fn tq_ent(k: u64, v: u64, vl: u64) -> u64 {
    let e = tq_ovq;
    tq_ovq = tq_ovq + 48 + ((vl + 7) / 8) * 8;
    rlp_copy(e, k, 32);
    store64(e + 32, vl);
    store64(e + 40, e + 48);
    rlp_copy(e + 48, v, vl);
    return e;
}

// The incremental root of W over the committed store (what a state layer
// does at state_root): storage tries of changed accounts, then the
// account trie. Leaves the node updates pending (td_stage).
fn tq_inc_root(out: u64) -> u64 {
    td_begin();
    tq_ovq = tq_ovb;
    let v = tq_t + 1024;
    let acc = tq_t + 1536;
    let na = 0;
    let a = 0;
    while a < TQ_NA fuel TQ_NA {
        let c = tq_acc(tq_ca, a);
        let w = tq_acc(tq_wa, a);
        let wiped = load64(w + 112);
        let changed = wiped;
        if load64(w) == 0 {
            tq_copy(w + 80, tq_eroot, 32);
        } else {
            let n = 0;
            let s = 0;
            while s < TQ_NS fuel TQ_NS {
                let ws = tq_slot(tq_ws, a, s);
                let put = 0;
                if wiped == 1 {
                    if tq_is_zero32(ws) == 0 {
                        put = 1;
                    }
                } else if tq_eq(ws, tq_slot(tq_cs, a, s), 32) == 0 {
                    put = 1;
                }
                if put == 1 {
                    let l = tq_slot_leaf(ws, v);
                    store64(tq_ov + 8 * (TQ_NA + n), tq_ent(tq_hs + 32 * s, v, l));
                    n = n + 1;
                }
                s = s + 1;
            }
            if n > 0 || wiped == 1 {
                n = td_sort(tq_ov + 8 * TQ_NA, n);
                td_trie_root(4, 2, tq_hk + 32 * a, tq_ov + 8 * TQ_NA, n, wiped, w + 80);
            } else {
                tq_copy(w + 80, c + 80, 32);
            }
        }
        if tq_eq(c, w, 112) == 0 {
            changed = 1;
        }
        if changed == 1 {
            let l = 0;
            if load64(w) == 1 {
                l = tq_leaf(w, w + 80, acc);
            }
            store64(tq_ov + 8 * na, tq_ent(tq_hk + 32 * a, acc, l));
            na = na + 1;
        }
        a = a + 1;
    }
    na = td_sort(tq_ov, na);
    td_trie_root(3, 1, 0, tq_ov, na, 0, out);
    return 0;
}

// Stage the block (wipes, leaves, nodes) and kv_commit it; call right
// after tq_inc_root.
fn tq_commit(block: u64) -> u64 {
    let v = tq_t + 1024;
    let k = tq_t + 1280;
    let a = 0;
    while a < TQ_NA fuel TQ_NA {
        if load64(tq_acc(tq_wa, a) + 112) == 1 && tq_canary != 3 {
            td_wipe(tq_hk + 32 * a);
        }
        a = a + 1;
    }
    a = 0;
    while a < TQ_NA fuel TQ_NA {
        let c = tq_acc(tq_ca, a);
        let w = tq_acc(tq_wa, a);
        let wiped = load64(w + 112);
        if tq_eq(c, w, 112) == 0 || wiped == 1 {
            if load64(w) == 1 {
                rlp_wr_be_s(v, 512, 0, load64(w + 8), 8);
                rlp_copy(v + 8, w + 16, 32);
                rlp_copy(v + 40, w + 80, 32);
                rlp_copy(v + 72, w + 48, 32);
                tdb_put(1, tq_hk + 32 * a, 32, v, 104);
            } else {
                tdb_del(1, tq_hk + 32 * a, 32);
            }
        }
        let s = 0;
        while s < TQ_NS fuel TQ_NS {
            let ws = tq_slot(tq_ws, a, s);
            if wiped == 1 || tq_eq(ws, tq_slot(tq_cs, a, s), 32) == 0 {
                rlp_copy(k, tq_hk + 32 * a, 32);
                rlp_copy(k + 32, tq_hs + 32 * s, 32);
                if tq_is_zero32(ws) == 0 {
                    tdb_put(2, k, 64, ws, 32);
                } else if wiped == 0 {
                    tdb_del(2, k, 64);
                }
            }
            s = s + 1;
        }
        a = a + 1;
    }
    td_stage();
    tdb_commit(block);
    return 0;
}

fn tq_emit_line(c: u64, a: u64) -> u64 {
    mv_put(c);
    mv_put(' ');
    mv_hexout(tq_hk + 32 * a, 32);
    return 0;
}

fn tq_emit_slot(a: u64, s: u64) -> u64 {
    tq_emit_line('Z', a);
    mv_put(' ');
    mv_hexout(tq_hs + 32 * s, 32);
    mv_put(' ');
    mv_hexout(tq_slot(tq_ws, a, s), 32);
    mv_put('\n');
    return 0;
}

// The block about to be accepted (W against C) for tl-trie, then its root.
fn tq_emit_block(root: u64) -> u64 {
    let a = 0;
    while a < TQ_NA fuel TQ_NA {
        let c = tq_acc(tq_ca, a);
        let w = tq_acc(tq_wa, a);
        let wiped = load64(w + 112);
        let gone = 0;
        if wiped == 1 || (load64(c) == 1 && load64(w) == 0) {
            tq_emit_line('X', a);
            mv_put('\n');
            gone = 1;
        }
        if load64(w) == 1 {
            if gone == 1 || load64(c) == 0 || tq_eq(c + 8, w + 8, 72) == 0 {
                tq_emit_line('H', a);
                mv_put(' ');
                rlp_wr_be_s(tq_t, 8192, 4000, load64(w + 8), 8);
                mv_hexout(tq_t + 4000, 8);
                mv_put(' ');
                mv_hexout(w + 16, 32);
                mv_put(' ');
                mv_hexout(w + 48, 32);
                mv_put('\n');
            }
            let s = 0;
            while s < TQ_NS fuel TQ_NS {
                let ws = tq_slot(tq_ws, a, s);
                if gone == 1 {
                    if tq_is_zero32(ws) == 0 {
                        tq_emit_slot(a, s);
                    }
                } else if tq_eq(ws, tq_slot(tq_cs, a, s), 32) == 0 {
                    tq_emit_slot(a, s);
                }
                s = s + 1;
            }
        }
        a = a + 1;
    }
    mv_put('R');
    mv_put(' ');
    mv_hexout(root, 32);
    mv_put('\n');
    return 0;
}

fn tq_accept() -> u64 {
    let a = 0;
    while a < TQ_NA fuel TQ_NA {
        store64(tq_acc(tq_wa, a) + 112, 0);
        a = a + 1;
    }
    tq_copy(tq_ca, tq_wa, TQ_NA * TQ_AREC);
    tq_copy(tq_cs, tq_ws, TQ_NA * TQ_NS * TQ_SREC);
    return 0;
}

fn tq_rollback() -> u64 {
    tq_copy(tq_wa, tq_ca, TQ_NA * TQ_AREC);
    tq_copy(tq_ws, tq_cs, TQ_NA * TQ_NS * TQ_SREC);
    td_begin();
    return 0;
}

fn tq_touch(w: u64) -> u64 {
    if load64(w) == 0 {
        store64(w, 1);
        store64(w + 8, 0);
        tq_zero(w + 16, 32);
        rlp_copy(w + 48, tq_kempty, 32);
    }
    return 0;
}

fn tq_one_op() -> u64 {
    let r = tq_below(100);
    let a = tq_below(TQ_NA);
    let w = tq_acc(tq_wa, a);
    if r < 25 {
        tq_touch(w);
        if tq_below(6) == 0 {
            store64(w + 8, 0);
            tq_zero(w + 16, 32);
            rlp_copy(w + 48, tq_kempty, 32);
        } else {
            store64(w + 8, tq_below(1000));
            tq_val(w + 16);
            tq_rand(w + 48, 32);
        }
    } else if r < 85 {
        tq_touch(w);
        tq_val(tq_slot(tq_ws, a, tq_below(TQ_NS)));
    } else if r < 92 {
        tq_zero(w, 80);
        rlp_copy(w + 80, tq_eroot, 32);
        store64(w + 112, 1);
        tq_zero(tq_slot(tq_ws, a, 0), TQ_NS * TQ_SREC);
        tq_wipes = tq_wipes + 1;
    } else {
        let want = tq_t + 64;
        let got = tq_t + 96;
        tq_inc_root(got);
        tq_model_root(tq_wa, tq_ws, want);
        tq_roots = tq_roots + 1;
        if tq_eq(got, want, 32) == 0 {
            tq_mismatch(18);
        }
    }
    return 0;
}

fn tq_check_store() -> u64 {
    let want = tq_t + 64;
    let got = tq_t + 96;
    tq_model_root(tq_ca, tq_cs, want);
    td_begin();
    td_trie_root(3, 1, 0, tq_ov, 0, 0, got);
    tq_roots = tq_roots + 1;
    if tq_eq(got, want, 32) == 0 {
        tq_mismatch(18);
    }
    td_full_root(got);
    tq_full = tq_full + 1;
    if tq_eq(got, want, 32) == 0 {
        tq_mismatch(19);
    }
    if td_fbad != 0 {
        tq_mismatch(20);
    }
    if td_vbad != 0 {
        tq_mismatch(21);
    }
    return 0;
}

fn tq_power_loss() -> u64 {
    tq_crashes = tq_crashes + 1;
    sd_crash();
    sd_clear_targets();
    if tq_below(4) == 0 {
        sd_crash_at = sd_ops + 1 + tq_below(4);
    }
    let rc = tdb_open();
    if sd_crashed == 1 {
        tq_rcrashes = tq_rcrashes + 1;
        sd_crash();
        sd_clear_targets();
        rc = tdb_open();
    }
    sd_clear_targets();
    if rc != 0 {
        tq_mismatch(22);
    }
    return 0;
}

fn tq_setup(seed: u64, na: u64) -> u64 {
    tq_seed = seed;
    tq_rng = arena_alloc(8);
    kvr_seed(tq_rng, seed);
    tq_t = arena_alloc(8192);
    tq_hk = arena_alloc(32 * na);
    tq_hs = arena_alloc(32 * TQ_NS);
    tq_ca = arena_alloc(TQ_AREC * na);
    tq_wa = arena_alloc(TQ_AREC * na);
    tq_cs = arena_alloc(TQ_SREC * TQ_NS * na);
    tq_ws = arena_alloc(TQ_SREC * TQ_NS * na);
    tq_ov = arena_alloc(8 * (na + TQ_NS + 8));
    tq_ovb = arena_alloc(4194304);
    tq_eroot = arena_alloc(32);
    tq_kempty = arena_alloc(32);
    store8(tq_t, 0x80);
    st_keccak256(tq_t, 1, tq_eroot);
    st_keccak256(tq_t, 0, tq_kempty);
    tq_rand(tq_hk, 32 * na);
    tq_rand(tq_hs, 32 * TQ_NS);
    tq_zero(tq_ca, TQ_AREC * na);
    tq_zero(tq_cs, TQ_SREC * TQ_NS * na);
    let i = 0;
    while i < na fuel 1099511627776 {
        rlp_copy(tq_acc(tq_ca, i) + 80, tq_eroot, 32);
        i = i + 1;
    }
    tq_rollback();
    return 0;
}

fn tq_run(blocks: u64, maxops: u64) -> u64 {
    let croot = tq_t + 192;
    let nroot = tq_t + 224;
    tq_model_root(tq_ca, tq_cs, croot);
    let b = 1;
    while b <= blocks fuel 1099511627776 {
        tq_block = b;
        let n = 1 + tq_below(maxops);
        let i = 0;
        while i < n fuel 1099511627776 {
            tq_one_op();
            i = i + 1;
        }
        tq_ops = tq_ops + n;
        if tq_below(10) == 0 {
            tq_aborts = tq_aborts + 1;
            tq_rollback();
        } else {
            tq_inc_root(nroot);
            tq_model_root(tq_wa, tq_ws, tq_t + 256);
            tq_roots = tq_roots + 1;
            if tq_eq(nroot, tq_t + 256, 32) == 0 {
                tq_mismatch(18);
            }
            if tq_mode == 1 && tq_below(10) < 7 {
                sd_clear_targets();
                let k = tq_below(3);
                if k == 0 {
                    sd_crash_fs = sd_fsyncs + 1 + tq_below(3);
                } else if k == 1 {
                    sd_crash_wr = sd_writes + 1 + tq_below(24);
                } else {
                    sd_crash_at = sd_ops + 1 + tq_below(40);
                }
            }
            tq_commit(b);
            if sd_crashed == 1 {
                tq_power_loss();
                let got = tq_t + 288;
                td_begin();
                td_trie_root(3, 1, 0, tq_ov, 0, 0, got);
                if tq_eq(got, nroot, 32) == 1 {
                    tq_rnew = tq_rnew + 1;
                    tq_accept();
                } else if tq_eq(got, croot, 32) == 1 {
                    tq_rold = tq_rold + 1;
                    tq_rollback();
                } else {
                    tq_mismatch(22);
                    tq_rollback();
                }
            } else {
                sd_clear_targets();
                tq_commits = tq_commits + 1;
                if tq_emit == 1 {
                    tq_emit_block(nroot);
                }
                tq_accept();
            }
        }
        if tq_below(10) == 0 {
            if tq_mode == 1 {
                tq_power_loss();
            } else {
                tdb_open();
            }
            tq_reopens = tq_reopens + 1;
        }
        tq_check_store();
        tq_model_root(tq_ca, tq_cs, croot);
        b = b + 1;
    }
    return 0;
}

fn tq_stats() -> u64 {
    tq_kv(26, td_n_gets);
    tq_kv(27, td_n_seeks);
    tq_kv(28, td_n_hitems);
    tq_kv(29, td_n_litems);
    tq_kv(30, td_n_puts);
    tq_kv(31, td_n_dels);
    return 0;
}

fn tq_summary(blocks: u64) -> u64 {
    tq_str(0);
    tq_kv(1, tq_seed);
    tq_kv(2, blocks);
    tq_kv(3, tq_ops);
    tq_kv(11, tq_commits);
    tq_kv(8, tq_wipes);
    tq_kv(9, tq_aborts);
    tq_kv(10, tq_reopens);
    if tq_mode == 1 {
        tq_kv(12, tq_crashes);
        tq_kv(13, tq_rcrashes);
        tq_kv(14, tq_rnew);
        tq_kv(15, tq_rold);
    }
    tq_kv(4, tq_roots);
    tq_kv(5, tq_full);
    tq_stats();
    tq_kv(7, tq_canary);
    tq_kv(6, tq_bad);
    mv_put('\n');
    mv_flush();
    if tq_bad == 0 {
        return 0;
    }
    return 1;
}

// bench: na accounts x 4 slots seeded, then blocks of dirty writes.
fn tq_bench(na: u64, blocks: u64, dirty: u64) -> u64 {
    kv_config(67108864, 8388608, 8192);
    sd_init(67108864, 7);
    sd_faults = 0;
    tq_setup(7, TQ_NA);
    tdb_open();
    let hk = arena_alloc(32 * na);
    tq_rand(hk, 32 * na);
    let v = tq_t + 1024;
    let k = tq_t + 1280;
    let acc = tq_t + 1536;
    let ov = arena_alloc(8 * (na + dirty + 8));
    let ob = arena_alloc(512 * (2000 + dirty + 8));
    let sov = arena_alloc(64);
    let root = tq_t + 64;
    let rec = tq_t + 3072;
    tq_zero(rec, 120);
    store64(rec, 1);
    rlp_copy(rec + 48, tq_kempty, 32);
    let a = 0;
    let b = 0;
    while a < na fuel 1099511627776 {
        let end = a + 2000;
        if end > na {
            end = na;
        }
        td_begin();
        tq_ovq = ob;
        let n = 0;
        while a < end fuel 1099511627776 {
            let e = hk + 32 * a;
            let sn = 0;
            let s = 0;
            while s < 4 fuel 4 {
                tq_val(v);
                store8(v + 31, 1 + s);
                let l = tq_slot_leaf(v, acc);
                store64(sov + 8 * sn, tq_ent(tq_hs + 32 * s, acc, l));
                rlp_copy(k, e, 32);
                rlp_copy(k + 32, tq_hs + 32 * s, 32);
                tdb_put(2, k, 64, v, 32);
                sn = sn + 1;
                s = s + 1;
            }
            sn = td_sort(sov, sn);
            td_trie_root(4, 2, e, sov, sn, 0, rec + 80);
            store64(rec + 8, a);
            let l = tq_leaf(rec, rec + 80, acc);
            store64(ov + 8 * n, tq_ent(e, acc, l));
            n = n + 1;
            rlp_wr_be_s(v, 512, 0, a, 8);
            tq_zero(v + 8, 32);
            rlp_copy(v + 40, rec + 80, 32);
            rlp_copy(v + 72, tq_kempty, 32);
            tdb_put(1, e, 32, v, 104);
            a = a + 1;
        }
        n = td_sort(ov, n);
        td_trie_root(3, 1, 0, ov, n, 0, root);
        td_stage();
        b = b + 1;
        tdb_commit(b);
    }
    td_n_gets = 0;
    td_n_seeks = 0;
    td_n_hitems = 0;
    td_n_litems = 0;
    td_n_puts = 0;
    td_n_dels = 0;
    let i = 0;
    while i < blocks fuel 1099511627776 {
        td_begin();
        tq_ovq = ob;
        let n = 0;
        let d = 0;
        while d < dirty fuel 1099511627776 {
            let x = (tq_below(na / dirty + 1) * dirty + d) % na;
            let e = hk + 32 * x;
            let s = tq_below(4);
            tq_val(v);
            store8(v + 31, 1 + tq_below(200));
            let l = tq_slot_leaf(v, acc);
            store64(sov, tq_ent(tq_hs + 32 * s, acc, l));
            rlp_copy(k, e, 32);
            rlp_copy(k + 32, tq_hs + 32 * s, 32);
            tdb_put(2, k, 64, v, 32);
            td_trie_root(4, 2, e, sov, 1, 0, rec + 80);
            store64(rec + 8, x + i + 1);
            let l2 = tq_leaf(rec, rec + 80, acc);
            store64(ov + 8 * n, tq_ent(e, acc, l2));
            n = n + 1;
            rlp_wr_be_s(v, 512, 0, x + i + 1, 8);
            tq_zero(v + 8, 32);
            rlp_copy(v + 40, rec + 80, 32);
            rlp_copy(v + 72, tq_kempty, 32);
            tdb_put(1, e, 32, v, 104);
            d = d + 1;
        }
        n = td_sort(ov, n);
        td_trie_root(3, 1, 0, ov, n, 0, root);
        td_stage();
        b = b + 1;
        tdb_commit(b);
        i = i + 1;
    }
    tq_str(23);
    tq_kv(24, na);
    tq_kv(2, blocks);
    tq_kv(25, dirty);
    tq_stats();
    // the last incremental root vs a full recompute over the stored leaves
    let full = tq_t + 128;
    td_full_root(full);
    if tq_eq(full, root, 32) == 0 || td_fbad != 0 || td_vbad != 0 {
        tq_bad = 1;
    }
    tq_kv(6, tq_bad);
    mv_put('\n');
    mv_flush();
    return tq_bad;
}

// --- wide: one root over n new keys (trie_db_dst wide [n]) ------------------
//
// n random keys (32-byte values) as one block's overlay of an empty
// account trie: td_trie_root's item stream and node updates grow past
// their initial buffers (trie_db.tl td_grow) for n of a few hundred
// thousand, and its root must equal the streaming builder's (td_sb_*, the
// bulk import's) over the same leaves. Prints "wide n= icap= pcap=
// equal=" (equal 1 when the roots match); exit 1 when they differ.
fn tq_wide(n: u64) -> u64 {
    kv_config(8388608, 1048576, 2048);
    sd_init(8388608, 7);
    sd_faults = 0;
    tq_setup(7, TQ_NA);
    tdb_open();
    let es = mmap(80 * n + 8);
    let ov = mmap(8 * n + 8);
    tq_rand(es, 80 * n);
    let i = 0;
    while i < n fuel 1099511627776 {
        let e = es + 80 * i;
        store64(e + 32, 32);
        store64(e + 40, e + 48);
        store64(ov + 8 * i, e);
        i = i + 1;
    }
    let m = td_sort(ov, n);
    td_begin();
    td_trie_root(3, 1, 0, ov, m, 0, tq_t + 3584);
    td_begin();
    td_sb_begin(0, 3, 0);
    i = 0;
    while i < m fuel 1099511627776 {
        let e = load64(ov + 8 * i);
        td_sb_add(0, e, e + 48, 32);
        i = i + 1;
    }
    td_sb_end(0, tq_t + 3616);
    let eq = tq_eq(tq_t + 3584, tq_t + 3616, 32);
    let w = bufaddr(tq_wide_w);
    tq_wide_txt(w, 0, 7);
    mv_num(m);
    tq_wide_txt(w, 7, 13);
    mv_num(td_icap);
    tq_wide_txt(w, 13, 19);
    mv_num(td_pcap);
    tq_wide_txt(w, 19, 26);
    mv_num(eq);
    mv_put(10);
    mv_flush();
    return 1 - eq;
}

var tq_wide_w: [u8; 40] = "wide n= icap= pcap= equal=";

fn tq_wide_txt(w: u64, a: u64, b: u64) -> u64 {
    let j = a;
    while j < b fuel 40 {
        mv_put(load8(w + j));
        j = j + 1;
    }
    return 0;
}

fn main() -> u64 {
    let mode = 'd';
    if argc() > 1 {
        argv(1, tq_arg, 0, 64);
        mode = tq_arg[0];
    }
    mpt_init();
    if mode == 'g' {
        return tq_genesis();
    }
    if mode == 'w' {
        return tq_wide(tq_argnum(2, 300000));
    }
    if mode == 'b' {
        return tq_bench(tq_argnum(2, 10000), tq_argnum(3, 100), tq_argnum(4, 100));
    }
    let blocks = tq_argnum(2, 200);
    let maxops = tq_argnum(3, 40);
    let seed = tq_argnum(4, 1);
    tq_canary = tq_argnum(5, 0);
    if tq_canary != 3 {
        td_canary = tq_canary;
    }
    kv_config(8388608, 1048576, 2048);
    sd_init(8388608, wadd(seed, 0x7171));
    tq_setup(seed, TQ_NA);
    if mode == 'o' {
        tq_emit = 1;
    }
    if mode == 'c' {
        tq_mode = 1;
        sd_partial_pct = tq_argnum(6, 0);
    } else {
        sd_faults = 0;
    }
    tdb_open();
    tq_run(blocks, maxops);
    return tq_summary(blocks);
}

// --- genesis: A/K/R lines (drivers/genesis_vec.tl) through the persisted
// path: leaves + stored nodes in one commit, root vs R, reopen, root from
// stored nodes vs R, full recompute vs R, node verifier.

const TQ_GA = 65536;

fn tq_word32(dst: u64) -> u64 {
    let b = tq_t + 4096;
    let n = mv_unhex(b);
    tq_zero(dst, 32);
    if n > 32 {
        exit(6);
    }
    rlp_copy(dst + 32 - n, b, n);
    return 0;
}

fn tq_be8(p: u64) -> u64 {
    let v = 0;
    let i = 0;
    while i < 8 fuel 8 {
        v = (v << 8) | load8(p + i);
        i = i + 1;
    }
    return v;
}

// Finish the account at rec (hk 32, nonce word, bal 32, ch 32) with its
// slots ov[0..n): storage root, leaves staged, account entry appended.
fn tq_gclose(rec: u64, sov: u64, n: u64, aov: u64, na: u64) -> u64 {
    let sroot = tq_t + 3600;
    let m = td_sort(sov, n);
    td_trie_root(4, 2, rec, sov, m, 0, sroot);
    let k = tq_t + 1280;
    let i = 0;
    while i < m fuel 1099511627776 {
        let e = load64(sov + 8 * i);
        if load64(e + 32) > 0 {
            rlp_copy(k, rec, 32);
            rlp_copy(k + 32, e, 32);
            tdb_put(2, k, 64, e + 88, 32);
        }
        i = i + 1;
    }
    let v = tq_t + 1024;
    rlp_wr_be_s(v, 512, 0, load64(rec + 32), 8);
    rlp_copy(v + 8, rec + 40, 32);
    rlp_copy(v + 40, sroot, 32);
    rlp_copy(v + 72, rec + 72, 32);
    tdb_put(1, rec, 32, v, 104);
    let acc = tq_t + 1536;
    let pay = tq_t + 2048;
    let o = 0;
    o = o + rlp_put_u64_s(pay, 6144, o, load64(rec + 32));
    o = o + rlp_put_uint_be_s(pay, 6144, o, rec + 40, 32);
    o = o + rlp_put_bytes_s(pay, 6144, o, sroot, 32);
    o = o + rlp_put_bytes_s(pay, 6144, o, rec + 72, 32);
    let l = mpt_wrap_s(acc, rlp_hlen(o) + o, 0, pay, o);
    store64(aov + 8 * na, tq_ent(rec, acc, l));
    return 0;
}

fn tq_genesis() -> u64 {
    kv_config(67108864, 16777216, 8192);
    sd_init(67108864, 1);
    sd_faults = 0;
    tq_setup(1, TQ_NA);
    tdb_open();
    mv_kb = arena_alloc(4194304);
    mv_vb = arena_alloc(4194304);
    mv_read_all();
    let aov = arena_alloc(8 * TQ_GA);
    let sov = arena_alloc(8 * 1048576);
    tq_ovb = arena_alloc(134217728);
    tq_ovq = tq_ovb;
    td_begin();
    let rec = arena_alloc(128);
    let ab = tq_t + 4400;
    let open = 0;
    let na = 0;
    let ns = 0;
    let slots = 0;
    let want = tq_t + 192;
    let got = tq_t + 224;
    while mv_pos < mv_len fuel 1099511627776 {
        let n = mv_tok();
        if n == 0 {
            mv_eol();
            continue;
        }
        let c = mv_in[mv_tok_s];
        if c == 'A' {
            if open == 1 {
                tq_gclose(rec, sov, ns, aov, na);
                na = na + 1;
            }
            mv_tok();
            if mv_unhex(ab) != 20 {
                exit(5);
            }
            st_keccak256(ab, 20, rec);
            mv_tok();
            tq_word32(ab + 32);
            store64(rec + 32, tq_be8(ab + 56));
            mv_tok();
            tq_word32(rec + 40);
            mv_tok();
            let cl = mv_unhex(mv_kb);
            st_keccak256(mv_kb, cl, rec + 72);
            open = 1;
            ns = 0;
        } else if c == 'K' {
            mv_tok();
            tq_word32(ab + 128);
            mv_tok();
            tq_word32(ab + 160);
            let v = tq_t + 1024;
            let l = tq_slot_leaf(ab + 160, v);
            st_keccak256(ab + 128, 32, ab + 192);
            // entry: key | vlen | ptr | leaf value (<= 33) at +48, raw value at +88
            let e = tq_ovq;
            tq_ovq = tq_ovq + 128;
            rlp_copy(e, ab + 192, 32);
            store64(e + 32, l);
            store64(e + 40, e + 48);
            rlp_copy(e + 48, v, l);
            rlp_copy(e + 88, ab + 160, 32);
            store64(sov + 8 * ns, e);
            ns = ns + 1;
            slots = slots + 1;
        } else if c == 'R' {
            if open == 1 {
                tq_gclose(rec, sov, ns, aov, na);
                na = na + 1;
                open = 0;
            }
            mv_tok();
            if mv_unhex(mv_vb) != 32 {
                exit(7);
            }
            rlp_copy(want, mv_vb, 32);
            let m = td_sort(aov, na);
            td_trie_root(3, 1, 0, aov, m, 0, got);
            tq_roots = tq_roots + 1;
            if tq_eq(got, want, 32) == 0 {
                tq_mismatch(18);
            }
            td_stage();
            tdb_commit(1);
            sd_clear_targets();
            tq_power_loss();
            td_begin();
            td_trie_root(3, 1, 0, aov, 0, 0, got);
            tq_roots = tq_roots + 1;
            if tq_eq(got, want, 32) == 0 {
                tq_mismatch(22);
            }
            td_full_root(got);
            tq_full = tq_full + 1;
            if tq_eq(got, want, 32) == 0 {
                tq_mismatch(19);
            }
            if td_fbad != 0 {
                tq_mismatch(20);
            }
            if td_vbad != 0 {
                tq_mismatch(21);
            }
        } else {
            exit(10);
        }
        mv_eol();
    }
    tq_str(32);
    tq_kv(24, na);
    tq_kv(33, slots);
    tq_kv(34, td_n_puts);
    tq_kv(4, tq_roots);
    tq_kv(5, tq_full);
    tq_kv(6, tq_bad);
    mv_put('\n');
    mv_flush();
    if tq_bad == 0 {
        return 0;
    }
    return 1;
}

@legacy;
