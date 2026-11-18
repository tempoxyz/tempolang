// State seam DST, genesis check and perf driver for src-tl/store/state.tl.
// Declares the iface globals state.tl needs (IF_OK, IF_INVALID, if_nonce,
// if_code, if_code_len) so it builds without node/iface.tl.
//
//   state_dst dst [blocks] [maxops] [seed] [canary]
//     random blocks of random ops (set_account incl. empty accounts,
//     sstore incl. zeroing, set_code, state_destroy incl. re-creation in
//     the same block, EIP-161 deletes on odd seeds (st_eip161 = 1: empty
//     account writes delete), nested checkpoint/revert, reads, mid-block roots, whole
//     block aborts) on state.tl and on a model (plain arrays: committed C,
//     working W; no journal: a revert rebuilds W from C by replaying the
//     block's op log). After every block every account, slot and code read
//     is compared, and state_root (incremental) and state_root_full must
//     both equal sr_* recomputed over the model. canary 1..4 sets st_canary.
//   state_dst slab
//     tiny slabs (st_config): writes past a full account, slot or code slab
//     get IF_UNAVAILABLE and change nothing; the rest keeps working.
//   state_dst genesis < lines   (A/K/R lines of drivers/genesis_vec.tl)
//     loads the accounts through state_*, compares state_root and
//     state_root_full with R.
//   state_dst perf [accounts] [blocks] [dirty] [full]
//     seeds accounts x 4 slots, then blocks of dirty random writes, each
//     followed by state_root and commit (full=1: state_root_full instead).
// Prints one summary line; exit 0 iff no mismatch.

const IF_OK = 0;
const IF_UNAVAILABLE = 1;
const IF_INVALID = 2;
var if_nonce: u64;
var if_code: u64;
var if_code_len: u64;

var sd_words: [u8; 256] = "state_dst|blocks|ops|root_checks|read_checks|mismatches|canary|genesis|ok|FAIL|perf|dirty|accounts|slots|MISMATCH|seed|block|root|read|code|reverts|aborts|full|compactions|destroys|slab|unavailable|";
var sd_arg: [u8; 64];

fn sd_word(k: u64) -> u64 {
    let i = 0;
    let w = 0;
    while i < 256 fuel 256 {
        let c = sd_words[i];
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

fn sd_kv(k: u64, v: u64) -> u64 {
    mv_put(' ');
    sd_word(k);
    mv_put('=');
    mv_num(v);
    return 0;
}

fn sd_argnum(i: u64, dflt: u64) -> u64 {
    if argc() <= i {
        return dflt;
    }
    let l = argv(i, sd_arg, 0, 64);
    let v = 0;
    let j = 0;
    while j < l fuel 64 {
        v = v * 10 + (sd_arg[j] - '0');
        j = j + 1;
    }
    return v;
}

var sd_rng: u64;

fn sd_below(n: u64) -> u64 {
    return kvr_below(sd_rng, n);
}

fn sd_rand(dst: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 4096 {
        store8(dst + i, kvr_next(sd_rng) & 255);
        i = i + 1;
    }
    return 0;
}

// --- the DST ----------------------------------------------------------------

const SD_NA = 24;
const SD_NS = 16;
const SD_NC = 5;
const SD_MREC = 592;     // exists, nonce, bal 32, ch 32, NS slots x 32
const SD_OREC = 96;      // kind, a, s|cidx, nonce, val/bal 32, ch 32
const SD_OCAP = 8192;
const SD_DEPTH = 8;

var sd_addr: u64;
var sd_slot: u64;
var sd_code: u64;
var sd_codel: [u64; SD_NC];
var sd_codeset: [u64; SD_NC];
var sd_codeh: u64;
var sd_mc: u64;
var sd_mw: u64;
var sd_ops: u64;
@capacity(SD_OCAP, fatal) var sd_on: u64;
var sd_cps: [u64; SD_DEPTH];
var sd_cpm: [u64; SD_DEPTH];
@capacity(SD_DEPTH, drop) var sd_depth: u64;
var sd_bad: u64;
var sd_roots: u64;
var sd_reads: u64;
var sd_t: u64;        // scratch
var sd_seed: u64;
var sd_block: u64;

fn sd_mismatch(what: u64) -> u64 {
    if sd_bad < 10 {
        sd_word(14);
        sd_kv(15, sd_seed);
        sd_kv(16, sd_block);
        mv_put(' ');
        sd_word(what);
        mv_put('\n');
    }
    sd_bad = sd_bad + 1;
    return 0;
}

fn sd_copy(d: u64, s: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 1099511627776 {
        store64(d + i, load64(s + i));
        i = i + 8;
    }
    return 0;
}

fn sd_val(dst: u64) -> u64 {
    st_zero32(dst);
    let r = sd_below(4);
    if r == 1 {
        store8(dst + 31, 1 + sd_below(255));
    } else if r == 2 {
        sd_rand(dst + 24, 8);
    } else if r == 3 {
        sd_rand(dst, 32);
    }
    return 0;
}

fn sd_mtouch(m: u64) -> u64 {
    if load64(m) == 0 {
        store64(m, 1);
        store64(m + 8, 0);
        st_zero32(m + 16);
        st_cp32(m + 48, st_kempty);
    }
    return 0;
}

// Model of state_destroy / an EIP-161 delete: the account and its slots.
fn sd_mdestroy(m: u64) -> u64 {
    let i = 0;
    while i < SD_MREC fuel SD_MREC {
        store64(m + i, 0);
        i = i + 8;
    }
    st_cp32(m + 48, st_kempty);
    return 0;
}

var sd_destroys: u64;

fn sd_apply(w: u64, o: u64) -> u64 {
    let k = load64(o);
    let m = w + SD_MREC * load64(o + 8);
    if k == 1 && st_eip161 == 1 && load64(o + 24) == 0 && st_is_zero32(o + 32) == 1 && st_eq(o + 64, st_kempty, 32) == 1 {
        sd_mdestroy(m);
    } else if k == 4 {
        sd_mdestroy(m);
    } else if k == 1 {
        store64(m, 1);
        store64(m + 8, load64(o + 24));
        st_cp32(m + 16, o + 32);
        st_cp32(m + 48, o + 64);
    } else if k == 2 {
        sd_mtouch(m);
        st_cp32(m + 80 + 32 * load64(o + 16), o + 32);
    } else {
        sd_mtouch(m);
        st_cp32(m + 48, sd_codeh + 32 * load64(o + 16));
    }
    return 0;
}

fn sd_rebuild(n: u64) -> u64 {
    sd_copy(sd_mw, sd_mc, SD_NA * SD_MREC);
    let i = 0;
    while i < n fuel SD_OCAP {
        sd_apply(sd_mw, sd_ops + SD_OREC * i);
        i = i + 1;
    }
    return 0;
}

// sr_* root over model m into out.
fn sd_mroot(m: u64, out: u64) -> u64 {
    sr_begin();
    let a = 0;
    while a < SD_NA fuel SD_NA {
        let r = m + SD_MREC * a;
        if load64(r) == 1 {
            sr_account(sd_addr + 32 * a, load64(r + 8), r + 16, r + 48);
            let s = 0;
            while s < SD_NS fuel SD_NS {
                sr_slot(sd_slot + 32 * s, r + 80 + 32 * s);
                s = s + 1;
            }
        }
        a = a + 1;
    }
    sr_root(out);
    return 0;
}

fn sd_root_check(m: u64) -> u64 {
    let want = sd_t + 512;
    let got = sd_t + 544;
    sd_mroot(m, want);
    state_root(got);
    sd_roots = sd_roots + 1;
    if st_eq(got, want, 32) == 0 {
        sd_mismatch(17);
    }
    return 0;
}

fn sd_read_check(m: u64, a: u64, s: u64) -> u64 {
    let r = m + SD_MREC * a;
    let bal = sd_t + 576;
    let ch = sd_t + 608;
    let v = sd_t + 640;
    state_account(sd_addr + 32 * a, bal, ch);
    sd_reads = sd_reads + 1;
    let ok = 1;
    if load64(r) == 1 {
        if if_nonce != load64(r + 8) || st_eq(bal, r + 16, 32) == 0 || st_eq(ch, r + 48, 32) == 0 {
            ok = 0;
        }
    } else {
        if if_nonce != 0 || st_is_zero32(bal) == 0 || st_eq(ch, st_kempty, 32) == 0 {
            ok = 0;
        }
    }
    if ok == 0 {
        sd_mismatch(12);
    }
    state_sload(sd_addr + 32 * a, sd_slot + 32 * s, v);
    if st_eq(v, r + 80 + 32 * s, 32) == 0 {
        sd_mismatch(18);
    }
    return 0;
}

fn sd_full_check(m: u64) -> u64 {
    let a = 0;
    while a < SD_NA fuel SD_NA {
        let s = 0;
        while s < SD_NS fuel SD_NS {
            sd_read_check(m, a, s);
            s = s + 1;
        }
        let r = m + SD_MREC * a;
        let c = 0;
        while c < SD_NC fuel SD_NC {
            if sd_codeset[c] == 1 && st_eq(r + 48, sd_codeh + 32 * c, 32) == 1 {
                if state_code(r + 48) != IF_OK || if_code_len != sd_codel[c] {
                    sd_mismatch(19);
                } else {
                    let i = 0;
                    while i < if_code_len fuel 4096 {
                        if load8(if_code + i) != load8(sd_code + 128 * c + i) {
                            sd_mismatch(19);
                            break;
                        }
                        i = i + 1;
                    }
                }
            }
            c = c + 1;
        }
        a = a + 1;
    }
    sd_root_check(m);
    let want = sd_t + 512;
    let got = sd_t + 544;
    state_root_full(got);
    sd_roots = sd_roots + 1;
    if st_eq(got, want, 32) == 0 {
        sd_mismatch(22);
    }
    return 0;
}

fn sd_op(kind: u64) -> u64 {
    if sd_on == SD_OCAP {
        exit(90);
    }
    let o = sd_ops + SD_OREC * sd_on;
    store64(o, kind);
    let a = sd_below(SD_NA);
    store64(o + 8, a);
    let addr = sd_addr + 32 * a;
    if kind == 1 {
        let n = 0;
        if sd_below(3) != 0 {
            n = kvr_next(sd_rng);
            if sd_below(2) == 0 {
                n = n & 255;
            }
        }
        sd_val(o + 32);
        let c = sd_below(4);
        if c == 0 {
            st_cp32(o + 64, st_kempty);
        } else if c == 3 {
            sd_rand(o + 64, 32);
        } else {
            st_cp32(o + 64, sd_codeh + 32 * sd_below(SD_NC));
        }
        if sd_below(8) == 0 {
            n = 0;
            st_zero32(o + 32);
            st_cp32(o + 64, st_kempty);
        }
        store64(o + 24, n);
        state_set_account(addr, n, o + 32, o + 64);
    } else if kind == 2 {
        let s = sd_below(SD_NS);
        store64(o + 16, s);
        sd_val(o + 32);
        state_sstore(addr, sd_slot + 32 * s, o + 32);
    } else if kind == 4 {
        state_destroy(addr);
        sd_destroys = sd_destroys + 1;
    } else {
        let c = sd_below(SD_NC);
        store64(o + 16, c);
        sd_codeset[c] = 1;
        state_set_code(addr, sd_code + 128 * c, sd_codel[c]);
    }
    sd_apply(sd_mw, o);
    sd_on = sd_on + 1;
    return 0;
}

fn sd_dst() -> u64 {
    let blocks = sd_argnum(2, 1000);
    let maxops = sd_argnum(3, 40);
    sd_seed = sd_argnum(4, 1);
    st_canary = sd_argnum(5, 0);
    st_eip161 = sd_seed & 1;
    store64(sd_rng, 0);
    kvr_seed(sd_rng, sd_seed);
    sd_addr = arena_alloc(32 * SD_NA);
    sd_slot = st_zalloc(32 * SD_NS);
    sd_code = arena_alloc(128 * SD_NC);
    sd_codeh = arena_alloc(32 * SD_NC);
    sd_mc = st_zalloc(SD_NA * SD_MREC);
    sd_mw = st_zalloc(SD_NA * SD_MREC);
    sd_ops = arena_alloc(SD_OREC * SD_OCAP);
    let i = 0;
    while i < SD_NA fuel SD_NA {
        sd_rand(sd_addr + 32 * i, 20);
        i = i + 1;
    }
    i = 0;
    while i < SD_NS fuel SD_NS {
        if i < 4 {
            store8(sd_slot + 32 * i + 31, i);
        } else {
            sd_rand(sd_slot + 32 * i, 32);
        }
        i = i + 1;
    }
    sd_codel[0] = 0;
    sd_codel[1] = 1;
    sd_codel[2] = 33;
    sd_codel[3] = 100;
    sd_codel[4] = 7;
    i = 0;
    while i < SD_NC fuel SD_NC {
        sd_rand(sd_code + 128 * i, 128);
        st_keccak256(sd_code + 128 * i, sd_codel[i], sd_codeh + 32 * i);
        i = i + 1;
    }
    // model starts with every account missing: ch defaults to keccak("")
    i = 0;
    while i < SD_NA fuel SD_NA {
        st_cp32(sd_mc + SD_MREC * i + 48, st_kempty);
        st_cp32(sd_mw + SD_MREC * i + 48, st_kempty);
        i = i + 1;
    }
    let tops = 0;
    let reverts = 0;
    let aborts = 0;
    let compacts = 0;
    let prev = sd_t + 704;
    // seeds with bit 1 (and canary 5) run every block as a TL_PAR block
    // does for the slots table's overlay: a turn at the block's start, the
    // old table's entries moved a few at a time between ops, and a flush
    // now and then (store/state.tl st_q_turn, st_q_step, st_q_flush)
    let qmode = 0;
    if (sd_seed & 2) != 0 || st_canary == 5 {
        qmode = 1;
    }
    sd_block = 0;
    while sd_block < blocks fuel 1099511627776 {
        state_root(prev);
        if state_begin_block(sd_block + 1, prev) != IF_OK {
            sd_mismatch(16);
        }
        if qmode == 1 {
            if sd_below(10) == 0 {
                st_q_flush();
            }
            st_q_turn();
        }
        sd_on = 0;
        sd_depth = 0;
        let n = 1 + sd_below(maxops);
        let j = 0;
        while j < n fuel 1099511627776 {
            let r = sd_below(100);
            if r < 14 {
                sd_op(1);
            } else if r < 51 {
                sd_op(2);
            } else if r < 58 {
                sd_op(3);
            } else if r < 62 {
                sd_op(4);
            } else if r < 72 {
                if sd_depth < SD_DEPTH {
                    sd_cps[sd_depth] = state_checkpoint();
                    sd_cpm[sd_depth] = sd_on;
                    sd_depth = sd_depth + 1;
                }
            } else if r < 80 {
                if sd_depth > 0 {
                    sd_depth = sd_depth - 1;
                    state_revert(sd_cps[sd_depth]);
                    sd_on = sd_cpm[sd_depth];
                    sd_rebuild(sd_on);
                    reverts = reverts + 1;
                }
            } else if r < 85 {
                if sd_depth > 0 {
                    sd_depth = sd_depth - 1;
                }
            } else if r < 95 {
                sd_read_check(sd_mw, sd_below(SD_NA), sd_below(SD_NS));
            } else {
                sd_root_check(sd_mw);
            }
            if qmode == 1 && sd_below(3) == 0 {
                st_q_step(1 + sd_below(3));
            }
            tops = tops + 1;
            j = j + 1;
        }
        let abort = 0;
        if sd_below(5) == 0 {
            abort = 1;
        }
        if abort == 0 || sd_below(2) == 0 {
            sd_root_check(sd_mw);
        }
        if abort == 1 {
            state_abort();
            sd_copy(sd_mw, sd_mc, SD_NA * SD_MREC);
            aborts = aborts + 1;
        } else {
            state_commit();
            sd_copy(sd_mc, sd_mw, SD_NA * SD_MREC);
        }
        if sd_below(20) == 0 {
            st_compact();
            compacts = compacts + 1;
        }
        sd_full_check(sd_mc);
        sd_block = sd_block + 1;
    }
    sd_word(0);
    sd_kv(15, sd_seed);
    sd_kv(1, blocks);
    sd_kv(2, tops);
    sd_kv(20, reverts);
    sd_kv(21, aborts);
    sd_kv(23, compacts);
    sd_kv(24, sd_destroys);
    sd_kv(3, sd_roots);
    sd_kv(4, sd_reads);
    sd_kv(12, st_stats_accounts());
    sd_kv(13, st_stats_slots());
    sd_kv(6, st_canary);
    sd_kv(5, sd_bad);
    mv_put('\n');
    mv_flush();
    if sd_bad == 0 {
        return 0;
    }
    return 1;
}

// --- genesis ----------------------------------------------------------------

fn sd_word32(dst: u64) -> u64 {
    let n = mv_unhex(sd_t + 3072);
    if n > 32 {
        exit(6);
    }
    st_zero32(dst);
    rlp_copy(dst + 32 - n, sd_t + 3072, n);
    return 0;
}

fn sd_genesis() -> u64 {
    mv_kb = arena_alloc(4194304);
    mv_vb = arena_alloc(4194304);
    let ab = sd_t;
    mv_read_all();
    state_begin_block(0, 0);
    let accts = 0;
    let slots = 0;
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
            sd_word32(ab + 32);
            let nonce = 0;
            let q = 24;
            while q < 32 fuel 8 {
                nonce = (nonce << 8) | load8(ab + 32 + q);
                q = q + 1;
            }
            mv_tok();
            sd_word32(ab + 64);
            mv_tok();
            let cl = mv_unhex(mv_kb);
            state_set_account(ab, nonce, ab + 64, st_kempty);
            if cl > 0 {
                state_set_code(ab, mv_kb, cl);
            }
            accts = accts + 1;
        } else if c == 'K' {
            mv_tok();
            sd_word32(ab + 128);
            mv_tok();
            sd_word32(ab + 160);
            state_sstore(ab, ab + 128, ab + 160);
            slots = slots + 1;
        } else if c == 'R' {
            mv_tok();
            let wl = mv_unhex(mv_vb);
            state_root(ab + 256);
            state_root_full(ab + 288);
            sd_roots = sd_roots + 2;
            if wl != 32 || st_eq(ab + 256, mv_vb, 32) == 0 {
                sd_bad = sd_bad + 1;
                sd_word(9);
                mv_put(' ');
                sd_word(17);
                mv_put(' ');
                mv_hexout(ab + 256, 32);
                mv_put('\n');
            }
            if wl != 32 || st_eq(ab + 288, mv_vb, 32) == 0 {
                sd_bad = sd_bad + 1;
                sd_word(9);
                mv_put(' ');
                sd_word(22);
                mv_put(' ');
                mv_hexout(ab + 288, 32);
                mv_put('\n');
            }
            state_commit();
        } else {
            exit(10);
        }
        mv_eol();
    }
    sd_word(7);
    mv_put(' ');
    if sd_bad == 0 && sd_roots > 0 {
        sd_word(8);
    } else {
        sd_word(9);
    }
    sd_kv(12, accts);
    sd_kv(13, slots);
    sd_kv(3, sd_roots);
    sd_kv(5, sd_bad);
    mv_put('\n');
    mv_flush();
    if sd_bad == 0 && sd_roots > 0 {
        return 0;
    }
    return 1;
}

// --- perf -------------------------------------------------------------------

fn sd_perf() -> u64 {
    let nacc = sd_argnum(2, 10000);
    let blocks = sd_argnum(3, 10);
    let dirty = sd_argnum(4, 1000);
    let full = sd_argnum(5, 0);
    store64(sd_rng, 0);
    kvr_seed(sd_rng, 7);
    let addrs = arena_alloc(32 * nacc + 32);
    let slot = sd_t + 64;
    let val = sd_t + 96;
    let bal = sd_t + 128;
    let out = sd_t + 160;
    state_begin_block(0, 0);
    let i = 0;
    while i < nacc fuel 1099511627776 {
        sd_rand(addrs + 32 * i, 20);
        sd_val(bal);
        state_set_account(addrs + 32 * i, i, bal, st_kempty);
        let s = 0;
        while s < 4 fuel 4 {
            st_zero32(slot);
            store8(slot + 31, s);
            sd_rand(val, 32);
            state_sstore(addrs + 32 * i, slot, val);
            s = s + 1;
        }
        i = i + 1;
    }
    state_root(out);
    state_commit();
    let b = 0;
    while b < blocks fuel 1099511627776 {
        state_begin_block(b + 1, 0);
        let k = 0;
        while k < dirty fuel 1099511627776 {
            let a = addrs + 32 * sd_below(nacc);
            if sd_below(4) == 0 {
                sd_val(bal);
                state_set_account(a, k, bal, st_kempty);
            } else {
                st_zero32(slot);
                store8(slot + 31, sd_below(8));
                sd_val(val);
                state_sstore(a, slot, val);
            }
            k = k + 1;
        }
        if full == 1 {
            state_root_full(out);
        } else {
            state_root(out);
        }
        state_commit();
        b = b + 1;
    }
    sd_word(10);
    sd_kv(12, nacc);
    sd_kv(1, blocks);
    sd_kv(11, dirty);
    sd_kv(22, full);
    sd_kv(13, st_stats_slots());
    mv_put(' ');
    mv_hexout(out, 32);
    mv_put('\n');
    mv_flush();
    return 0;
}

// Tiny slabs: 8 accounts, 16 slots, 2 codes, 64 code bytes.
fn sd_slab() -> u64 {
    let a = sd_t;
    let v = sd_t + 64;
    let k = sd_t + 128;
    st_zero32(v);
    store8(v + 31, 9);
    state_begin_block(1, 0);
    let unav = 0;
    let i = 0;
    while i < 10 fuel 10 {
        st_zero32(a);
        store8(a, 1 + i);
        if state_set_account(a, 1, v, st_kempty) == IF_UNAVAILABLE {
            unav = unav + 1;
        }
        i = i + 1;
    }
    if unav != 2 || st_stats_accounts() != 8 {
        sd_mismatch(25);
    }
    // the refused accounts read as missing
    st_zero32(a);
    store8(a, 10);
    state_account(a, k, k + 32);
    if if_nonce != 0 || st_is_zero32(k) == 0 {
        sd_mismatch(25);
    }
    unav = 0;
    st_zero32(a);
    store8(a, 1);
    i = 0;
    while i < 20 fuel 20 {
        st_zero32(k);
        store8(k + 31, i);
        if state_sstore(a, k, v) == IF_UNAVAILABLE {
            unav = unav + 1;
        }
        i = i + 1;
    }
    if unav != 4 || st_stats_slots() != 16 {
        sd_mismatch(25);
    }
    st_zero32(k);
    store8(k + 31, 19);
    state_sload(a, k, v + 32);
    if st_is_zero32(v + 32) == 0 {
        sd_mismatch(25);
    }
    // code: 40 + 24 bytes fit, then the byte slab is full
    let c = sd_t + 1024;
    sd_rand(c, 128);
    if state_set_code(a, c, 40) != IF_OK || state_set_code(a, c + 1, 24) != IF_OK {
        sd_mismatch(25);
    }
    let r1 = state_set_code(a, c + 2, 8);
    state_account(a, k, k + 32);
    st_keccak256(c + 1, 24, k + 64);
    if r1 != IF_UNAVAILABLE || st_eq(k + 32, k + 64, 32) == 0 {
        sd_mismatch(25);
    }
    // the state still works: root, commit, root = full root
    state_root(k);
    state_commit();
    state_root_full(k + 32);
    if st_eq(k, k + 32, 32) == 0 {
        sd_mismatch(17);
    }
    sd_word(25);
    sd_kv(12, st_stats_accounts());
    sd_kv(13, st_stats_slots());
    sd_kv(26, st_stats_full());
    sd_kv(5, sd_bad);
    mv_put('
');
    mv_flush();
    if sd_bad == 0 {
        return 0;
    }
    return 1;
}

// Exercise the audited slab remap boundary with real fork visibility,
// then COW isolation at the same address. Failure mode closes the saved
// memfd before the private remap: it must halt, not read the old span.
fn sd_remap_wait(pid: u64) -> u64 {
    if slt(pid, 0) == 1 { return 1; }
    store64(sd_t + 64, 0);
    let n = 0;
    while n < 1048576 fuel 1048576 {
        let w = syscall6(61, pid, sd_t + 64, 0, 0, 0, 0);
        if w != wsub(0, 4) {
            if w != pid { return 1; }
            return load64(sd_t + 64) != 0;
        }
        n = n + 1;
    }
    return 1;
}

fn sd_remap(fail: u64) -> u64 {
    if st_share_slab() != 0 { return 1; }
    let base = st_sslab;
    store64(base, 0x1122334455667788);
    let pid = syscall6(57, 0, 0, 0, 0, 0, 0);
    if pid == 0 {
        store64(base + 8, 0x2233445566778899);
        return 0;
    }
    if sd_remap_wait(pid) != 0 || load64(base + 8) != 0x2233445566778899 { return 1; }
    if fail == 1 { syscall6(3, st_sfd, 0, 0, 0, 0, 0); }
    st_unshare_slab();
    if fail == 1 { return 1; }
    if st_sslab != base || load64(base) != 0x1122334455667788 { return 1; }
    let pid2 = syscall6(57, 0, 0, 0, 0, 0, 0);
    if pid2 == 0 {
        store64(base + 8, 0x33445566778899aa);
        return 0;
    }
    if sd_remap_wait(pid2) != 0 || load64(base + 8) != 0x2233445566778899 { return 1; }
    return 0;
}

fn main() -> u64 {
    let mode = 'd';
    if argc() > 1 {
        argv(1, sd_arg, 0, 64);
        mode = sd_arg[0];
    }
    if mode == 's' || mode == 'r' || mode == 'f' || mode == 'a' || mode == 'o' {
        st_config(8, 16, 2, 64);
    }
    st_init();
    sd_rng = arena_alloc(8);
    sd_t = arena_alloc(8192);
    store64(sd_rng, 0);
    if mode == 'r' || mode == 'f' {
        return sd_remap(mode == 'f');
    }
    if mode == 'a' { st_arec(st_aslab + st_aspan); return 1; }
    if mode == 'o' { st_srec(st_sslab + st_sspan); return 1; }
    if mode == 's' {
        return sd_slab();
    }
    if mode == 'g' {
        return sd_genesis();
    }
    if mode == 'p' {
        return sd_perf();
    }
    return sd_dst();
}
@legacy;
