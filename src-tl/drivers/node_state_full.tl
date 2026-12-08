// Stateful node state checks (node/state_full.tl over tl-store's state.tl):
// the genesis alloc and the voter overlays, without the import pipeline.
//
//   node_state_full < genesis lines [steps] (genesis.sh A/S lines; B/R/C/G
//   lines are skipped)
//     loads the alloc through prestate_account / prestate_slot, seals it,
//     prints its root (incremental and state_root_full), then runs a seeded
//     overlay workload: each step opens a candidate on a random parent (the
//     committed head or a sealed overlay), checks the root there equals
//     the parent's recorded root (also through state_begin_block's parent
//     check and state_root_full), writes random accounts, slots and code
//     under nested checkpoints with random reverts, records its root and
//     seals it, or aborts it; and at random drops an overlay subtree or
//     commits one (finality), checking the committed root. At the end every
//     overlay is dropped and the root must be the last committed root.
// Args after the input: steps (default 2000), seed, canary (sf_canary),
// full-root period (default 16; 0 never), defer (1: the deferred root,
// store/state_r3.tl sr3_post / sr3_take: every sealed block's root is
// posted, written past (more writes, mid-block r3 streams) and taken, each
// against state_root_full at the post; aborted blocks stream mid-block and
// are positioned on again before their parent's root; then a pipeline of
// stacked blocks, each one's writes before the previous one's take, with
// drops of posted blocks, commits and tries catch-ups (sr3_mm_cur): roots
// against state_root_full; run with TL_FULL_R3=1), wrap blocks (0 none; a
// run of that many blocks after the stacked ones, d_wrap below: keys hot in
// one block, written twice with r3's mid-block stream between, written
// again 255, 256, 257, 511 and 512 blocks later, every root posted, taken
// after the next block's first writes and checked against state_root_full;
// then no pipeline and no big block).
// Prints one summary line with timings; exit 0 iff no mismatch.

// The node/iface.tl seam's results (a state backend, the precompile
// dispatch): node/iface.tl declares them, and a program that links a
// stub in its place declares the same enum.
enum IfRes {
    Ok,
    Unavailable,
    Invalid,
    NotPrecompile,
}
var if_nonce: u64;
var if_rec: u64;          // node/iface.tl's, which store/state.tl writes
var if_code: u64;
var if_shint: u64;
var if_code_len: u64;

const SD_OV = 1024;
var d_root: [u8; 32768];  // 32 per overlay slot: root recorded at seal
var d_dig: [u8; 32768];   // 32 per overlay slot
var d_live: [u8; SD_OV];
var d_sfi: [u64; SD_OV];   // state_full's overlay slot of each
var d_head_root: [u8; 32];
var d_tmp: [u8; 512];
var d_rng: u64;
var d_bad: u64;
var d_checks: u64;
var d_sealed: u64;
var d_aborted: u64;
var d_dropped: u64;
var d_committed: u64;
var d_switches: u64;
var d_writes: u64;
var d_ts: [u8; 16];
var d_open_us: u64;        // time in ovl_open (positioning) and ovl_commit
var d_seal_us: u64;        // time in ovl_seal
var d_addrs: [u8; 5120];  // 20 per address pool entry
const D_NADDR = 256;
var d_words: [u8; 250] = "state_full genesis_accounts=| genesis_slots=| genesis_root=| load_us=| root_us=|state_full overlays steps=| sealed=| aborted=| dropped=| committed=| switches=| records=| applied=| checks=| mismatches=| canary=| us=| open_commit_us=| seal_us=|";
var d_cps: [u64; 4];
var d_full: u64;          // state_root_full every d_full checked steps (0: never)
var d_defer: u64;         // 1: the deferred root's checks
var d_posts: u64;         // roots posted and taken (d_defer)
var d_early: u64;         // mid-block r3 streams (d_defer)
var d_drops: u64;         // posted blocks dropped (d_defer)
var d_dw: [u8; 160] = "state_full defer posts=| early=| drops=| tries=| r3_posted=| r3_roots=| r3_caps=| r3_starts=| r3_drops=|";

@total fn d_rand() -> u64 {
    let x = d_rng;
    x = x ^ (x << 13);
    x = x ^ (x >> 7);
    x = x ^ (x << 17);
    d_rng = x;
    return x;
}

fn d_now_us() -> u64 {
    syscall6(228, 1, bufaddr(d_ts), 0, 0, 0, 0);
    return wadd(wmul(load64(bufaddr(d_ts)), 1000000), load64(bufaddr(d_ts) + 8) / 1000);
}

// Address pool entry i.
@pre(i < D_NADDR) @span(return, 20) fn d_addr(i: u64) -> u64 {
    return bufaddr(d_addrs) + 20 * i;
}

@span(p, n) @pre(n <= 64) fn d_word(p: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 64 {
        store8(p + i, 0);
        i = i + 1;
    }
    return 0;
}

fn d_arg_num(k: u64, dflt: u64) -> u64 {
    if argc() <= k {
        return dflt;
    }
    let a = sys_argv(k);
    let v = 0;
    let i = 0;
    while i < 20 fuel 20 {
        let c = load8(a + i);
        if c < '0' || c > '9' {
            break;
        }
        v = wadd(wmul(v, 10), c - '0');
        i = i + 1;
    }
    return v;
}

fn d_fail(tag: u64, step: u64) -> u64 {
    if d_bad < 8 {
        put('M');
        put(' ');
        put(tag);
        put(' ');
        put_num(step);
        put('\n');
        flush();
    }
    d_bad = wadd(d_bad, 1);
    return 0;
}

// The current root against want32 (incremental and from scratch).
@span(want32, 32) fn d_check(want32: u64, tag: u64, step: u64) -> u64 {
    let r = bufaddr(d_tmp) + 64;
    state_root(r);
    d_checks = wadd(d_checks, 1);
    if st_eq(r, want32, 32) == 0 {
        d_fail(tag, step);
    }
    if d_full > 0 && step % d_full == 0 && step > 0 {
        state_root_full(r);
        if st_eq(r, want32, 32) == 0 {
            d_fail('F', step);
        }
    }
    return 0;
}

// A random live overlay slot, or SD_OV for the committed head.
fn d_pick() -> u64 {
    let n = 0;
    let i = 0;
    while i < SD_OV fuel SD_OV {
        n = wadd(n, d_live[i]);
        i = i + 1;
    }
    if n > SD_OV {
        n = SD_OV;
    }
    let k = d_rand() % (n + 1);
    i = 0;
    while i < SD_OV fuel SD_OV {
        if d_live[i] == 1 {
            if k == 0 {
                return i;
            }
            k = k - 1;
        }
        i = i + 1;
    }
    return SD_OV;
}

fn d_live_n() -> u64 {
    let n = 0;
    let i = 0;
    while i < SD_OV fuel SD_OV {
        n = wadd(n, d_live[i]);
        i = i + 1;
    }
    return n;
}

// Random writes of one candidate block.
fn d_block(step: u64) -> u64 {
    let ops = 1 + d_rand() % 24;
    let depth = 0;
    let o = 0;
    while o < ops fuel 64 {
        let a = d_addr(d_rand() % D_NADDR);
        let w = bufaddr(d_tmp) + 128;
        let k = d_rand() % 10;
        if k < 4 {
            d_word(w, 32);
            store64(w + 24, d_rand() % 3);
            store64(w + 32, d_rand() % 64);
            state_sstore(a, w + 32, w);
        } else if k < 7 {
            d_word(w, 32);
            store64(w + 24, d_rand());
            state_set_account(a, d_rand() % 5, w, bufaddr(st_keb));
        } else if k == 7 {
            store64(w, d_rand());
            store64(w + 8, step);
            state_set_code(a, w, 1 + d_rand() % 16);
        } else if k == 8 && depth < 4 {
            d_cps[depth] = state_checkpoint();
            depth = depth + 1;
        } else if depth > 0 {
            depth = depth - 1;
            if d_rand() % 2 == 0 {
                state_revert(d_cps[depth]);
            }
        }
        if d_defer == 1 && d_rand() % 6 == 0 {
            // what is written so far to r3 mid-block (xe's chunks)
            d_early = wadd(d_early, sr3_early());
        }
        d_writes = wadd(d_writes, 1);
        o = o + 1;
    }
    return 0;
}

@pre(p <= SD_OV) @span(return, 32) fn d_parent_root(p: u64) -> u64 {
    if p == SD_OV {
        return bufaddr(d_head_root);
    }
    return bufaddr(d_root) + 32 * p;
}

// The parent's digest: the committed head's (state_full's sf_dig, which
// ovl_open takes as 0 did) or overlay slot p's.
@pre(p <= SD_OV) @span(return, 32) fn d_parent_dig(p: u64) -> u64 {
    if p == SD_OV {
        return sf_dig(SF_NONE);
    }
    return d_ov_dig(p);
}

@pre(p < SD_OV) @span(return, 32) fn d_ov_dig(p: u64) -> u64 {
    return bufaddr(d_dig) + 32 * p;
}

@pre(p < SD_OV) @span(return, 32) fn d_ov_root(p: u64) -> u64 {
    return bufaddr(d_root) + 32 * p;
}

// Overlay slot j was dropped by state_full (its slot no longer live).
@pre(j < SD_OV) fn d_gone(j: u64) -> u64 {
    let x = d_sfi[j];
    if x < SF_OV_MAX && sf_ov_live[x] == 1 {
        return 0;
    }
    return 1;
}

// Discards the open block as ovl_drop(0) does (its writes undone, the
// state left at its parent), without passing 0 for a digest.
fn d_drop_open() -> u64 {
    if st_in_block == StBlock.Open {
        state_abort();
    }
    return 0;
}

fn main() -> u64 {
    read_in();
    tmp = rt_alloc(64);
    let pa = rt_alloc(64);
    let pb = rt_alloc(64);
    let pc = rt_alloc(1048576);
    let steps = d_arg_num(1, 2000);
    if steps >= 10000000 {
        exit(2);
    }
    d_rng = 0x9E3779B97F4A7C15 ^ d_arg_num(2, 1);
    sf_canary = d_arg_num(3, 0);
    d_full = d_arg_num(4, 16);
    d_defer = d_arg_num(5, 0);
    d_pfe = d_arg_num(7, 0);
    prestate_reset();
    let t0 = d_now_us();
    let ga = 0;
    let gs = 0;
    let nl = 0;
    while nl < 100000000 fuel 100000000 {
        nl = nl + 1;
        let tag = get_tag();
        if tag == 0 {
            break;
        }
        if tag == 'A' {
            get_hex(pa, 64);
            get_hex(pb, 64);
            let nonce = get_dec();
            let cl = get_hex(pc, 1048576);
            prestate_account(pa, pb, nonce, pc, cl);
            if ga < D_NADDR / 2 {
                rlp_copy(d_addr(ga), pa, 20);
            }
            ga = wadd(ga, 1);
        } else if tag == 'S' {
            get_hex(pa, 64);
            get_hex(pb, 64);
            get_hex(pc, 1048576);
            prestate_slot(pa, pb, pc);
            if d_gsn < 64 && gs % 7 == 0 {
                rlp_copy(mem_sl(bufaddr(d_gso), 2048, 32 * d_gsn, 20), pa, 20);
                rlp_copy(mem_sl(bufaddr(d_gsk), 2048, 32 * d_gsn, 32), pb, 32);
                d_gsn = d_gsn + 1;
            }
            gs = wadd(gs, 1);
        } else {
            skip_line();
        }
    }
    prestate_reset();
    let t1 = d_now_us();
    state_root(bufaddr(d_head_root));
    let t2 = d_now_us();
    state_root_full(bufaddr(d_tmp));
    if st_eq(bufaddr(d_tmp), bufaddr(d_head_root), 32) == 0 {
        d_fail('G', 0);
    }
    let i = ga;
    if i > D_NADDR / 2 {
        i = D_NADDR / 2;
    }
    while i < D_NADDR fuel D_NADDR {
        d_word(d_addr(i), 20);
        store64(d_addr(i), 0xC0FFEE + i);
        i = i + 1;
    }
    d_word(bufaddr(d_tmp) + 256, 32);
    ovl_head(bufaddr(d_tmp) + 256);
    let t3 = d_now_us();
    let s = 1;
    while s <= steps fuel 10000000 {
        let k = d_rand() % 16;
        if k < 11 {
            if d_live_n() < SD_OV - 1 {
                let p = d_pick();
                let a0 = sf_stats_applied();
                let ta = d_now_us();
                if ovl_open(d_parent_dig(p)) != IfRes.Ok {
                    d_fail('O', s);
                }
                d_open_us = wadd(d_open_us, wsub(d_now_us(), ta));
                if sf_stats_applied() != a0 {
                    d_switches = wadd(d_switches, 1);
                }
                d_check(d_parent_root(p), 'P', s);
                if d_pfe != 0 && s % d_pfe == 0 {
                    d_proofs('P', s);
                }
                if state_begin_block(s, d_parent_root(p)) != IfRes.Ok {
                    d_fail('B', s);
                }
                d_block(s);
                if d_rand() % 8 == 0 {
                    d_drop_open();
                    d_aborted = wadd(d_aborted, 1);
                    if d_defer == 1 {
                        // positioned on the parent again before its root:
                        // the undo of what went to r3 mid-block must stay
                        // marked (node/state_full.tl sf_tat, sf_tclean)
                        if ovl_open(d_parent_dig(p)) != IfRes.Ok {
                            d_fail('O', s);
                        }
                    }
                    d_check(d_parent_root(p), 'A', s);
                } else {
                    let slot = 0;
                    while slot < SD_OV fuel SD_OV {
                        if d_live[slot] != 1 {
                            break;
                        }
                        slot = slot + 1;
                    }
                    if slot >= SD_OV {
                        slot = SD_OV - 1;     // never: d_live_n() < SD_OV - 1
                    }
                    let dg = d_ov_dig(slot);
                    d_word(dg, 32);
                    store64(dg, s);
                    store64(dg + 8, 0x5EA1);
                    if d_defer == 1 {
                        d_deferred(d_ov_root(slot), s);
                    } else {
                        state_root(d_ov_root(slot));
                    }
                    let tb = d_now_us();
                    if ovl_seal(dg) != IfRes.Ok {
                        d_fail('S', s);
                    }
                    d_seal_us = wadd(d_seal_us, wsub(d_now_us(), tb));
                    d_live[slot] = 1;
                    d_sfi[slot] = sf_find(dg);
                    d_sealed = wadd(d_sealed, 1);
                    d_check(d_ov_root(slot), 'Z', s);
                }
            }
        } else if k < 13 {
            let p = d_pick();
            if p != SD_OV {
                if ovl_drop(d_ov_dig(p)) != IfRes.Ok {
                    d_fail('D', s);
                }
                // mirror: p and its descendants (by asking state_full)
                let j = 0;
                while j < SD_OV fuel SD_OV {
                    if d_live[j] == 1 && d_gone(j) == 1 {
                        d_live[j] = 0;
                    }
                    j = j + 1;
                }
                if d_live[p] == 1 {
                    d_fail('d', s);
                }
                d_dropped = wadd(d_dropped, 1);
            }
        } else {
            let p = d_pick();
            if p != SD_OV {
                let tc = d_now_us();
                if ovl_commit(d_ov_dig(p)) != IfRes.Ok {
                    d_fail('C', s);
                }
                d_open_us = wadd(d_open_us, wsub(d_now_us(), tc));
                // a reader of the committed state: the head positioned when
                // the commit left it due (state_full ovl_keeps, ovl_settle)
                ovl_settle();
                st_cp32(bufaddr(d_head_root), d_ov_root(p));
                d_live[p] = 0;
                let j = 0;
                while j < SD_OV fuel SD_OV {
                    if d_live[j] == 1 && d_gone(j) == 1 {
                        d_live[j] = 0;
                    }
                    j = j + 1;
                }
                d_check(bufaddr(d_head_root), 'H', s);
                d_committed = wadd(d_committed, 1);

            }
        }
        s = s + 1;
    }
    // revisit every live overlay, then drop them all
    let j = 0;
    while j < SD_OV fuel SD_OV {
        if d_live[j] == 1 {
            ovl_open(d_ov_dig(j));
            d_check(d_ov_root(j), 'R', 0);
            d_drop_open();
        }
        j = j + 1;
    }
    j = 0;
    while j < SD_OV fuel SD_OV {
        if d_live[j] == 1 && sf_find(d_ov_dig(j)) != SF_NONE {
            ovl_drop(d_ov_dig(j));
        }
        d_live[j] = 0;
        j = j + 1;
    }
    // ovl_open(0) then ovl_drop(0): the committed head, no block open
    ovl_home();
    d_check(bufaddr(d_head_root), 'E', 0);
    // stacked blocks (the voter's path): three pending blocks, each on
    // the previous one's root, aborted together; the same writes replayed
    // give the same roots and are committed together
    let st = rt_alloc(96);
    let r2 = rt_alloc(96);
    let oh = rt_alloc(32);
    st_cp32(oh, bufaddr(d_head_root));
    let seed = d_rng;
    let round = 0;
    while round < 2 fuel 2 {
        d_rng = seed;
        let b = 0;
        while b < 3 fuel 3 {
            let rc = 0;
            if b > 0 {
                rc = state_begin_block(steps + 1 + b, st + 32 * (b - 1));
            } else {
                rc = state_begin_block(steps + 1, bufaddr(d_head_root));
            }
            if rc != IfRes.Ok {
                d_fail('b', b);
            }
            d_block(steps + 1 + b);
            if round == 0 {
                state_root(st + 32 * b);
            } else {
                state_root(r2 + 32 * b);
                if st_eq(r2 + 32 * b, st + 32 * b, 32) == 0 {
                    d_fail('r', b);
                }
            }
            b = b + 1;
        }
        if round == 0 {
            state_abort();
            d_check(bufaddr(d_head_root), 'a', 0);
        } else {
            state_commit();
            st_cp32(bufaddr(d_head_root), st + 64);
            d_check(bufaddr(d_head_root), 'c', 0);
            if d_pfe != 0 {
                // the state before the three blocks, through the history
                // they were filed in (sfh_file_journal), and back
                ovl_home();
                d_hist(steps, oh, 0);
            }
        }
        round = round + 1;
    }
    // the deferred root's pipeline (before the big block's 32768 slots,
    // which would make every state_root_full slow)
    let tries = 0;
    let wn = d_arg_num(6, 0);
    if wn > 0 {
        d_wrap(wn, steps);
        if d_bad > 0 {
            exit(1);
        }
        return 0;
    }
    if d_defer == 1 {
        tries = d_pipe(steps);
        ovl_home();
    }
    // one block past tl-store's old journal cap (524288 records, which
    // blocks of a few thousand transactions reached on a devnet at 400
    // tx/s): 1048576 writes over 8 accounts' 4096 slots, sealed as an
    // overlay; home gives the head's root again, the overlay reopened
    // gives the block's, and committed it is the head
    let bd = rt_alloc(64);
    let br = rt_alloc(32);
    store64(bd, 0x6b636f6c62676962);
    store64(bd + 8, steps);
    ovl_open(sf_dig(SF_NONE));
    if state_begin_block(steps + 4, bufaddr(d_head_root)) != IfRes.Ok {
        d_fail('B', 0);
    }
    let w = bufaddr(d_tmp) + 128;
    let i = 0;
    while i < 1048576 fuel 2097152 {
        st_zero32(w);
        st_zero32(w + 32);
        store64(w, i + 1);
        store64(w + 32, i % 4096);
        state_sstore(d_addr(i % 8), w + 32, w);
        i = i + 1;
    }
    state_root(br);
    if ovl_seal(bd) != IfRes.Ok {
        d_fail('S', 0);
    }
    ovl_home();
    d_check(bufaddr(d_head_root), 'H', 0);
    ovl_open(bd);
    d_check(br, 'O', 0);
    if ovl_commit(bd) != IfRes.Ok {
        d_fail('C', 0);
    }
    ovl_settle();
    st_cp32(bufaddr(d_head_root), br);
    d_check(bufaddr(d_head_root), 'K', 0);
    let t4 = d_now_us();
    put_w(0);
    put_num(ga);
    put_w(1);
    put_num(gs);
    put_w(2);
    put_hex(bufaddr(d_tmp), 32);
    put_w(3);
    put_num(wsub(t1, t0));
    put_w(4);
    put_num(wsub(t2, t1));
    put('\n');
    put_w(5);
    put_num(steps);
    put_w(6);
    put_num(d_sealed);
    put_w(7);
    put_num(d_aborted);
    put_w(8);
    put_num(d_dropped);
    put_w(9);
    put_num(d_committed);
    put_w(10);
    put_num(d_switches);
    put_w(11);
    put_num(sf_stats_records());
    put_w(12);
    put_num(sf_stats_applied());
    put_w(13);
    put_num(d_checks);
    put_w(14);
    put_num(d_bad);
    put_w(15);
    put_num(sf_canary);
    put_w(16);
    put_num(wsub(t4, t3));
    put_w(17);
    put_num(d_open_us);
    put_w(18);
    put_num(d_seal_us);
    put('\n');
    if d_defer == 1 {
        d_pw(0);
        put_num(d_posts);
        d_pw(1);
        put_num(d_early);
        d_pw(2);
        put_num(d_drops);
        d_pw(3);
        put_num(tries);
        d_pw(4);
        put_num(sr3_stat(13));
        d_pw(5);
        put_num(sr3_stat(0));
        d_pw(6);
        put_num(sr3_stat(11));
        d_pw(7);
        put_num(sr3_stat(8));
        d_pw(8);
        put_num(sr3_stat(16));
        put('\n');
    }
    if d_pfe != 0 {
        d_pf_line();
        if sr3_stat(15) != 0 {
            d_fail('Q', 0);
        }
    }
    flush();
    if d_bad > 0 {
        exit(1);
    }
    return 0;
}

// ---- proofs (argument 7: every that many steps; store/state_r3.tl sr3_pf_*) ----
// With r3's roots, eth_getProof's nodes come from r3's workers
// (sr3_pf_*). At a check (the state as it stands: an overlay's parent, a
// pending block of the pipeline mid-block, an older committed block
// through the history), every request's answer is kept, then the tries are
// caught up (sr3_mm_cur, the old way) and each answer must equal the
// nodes on its key's path in the tries (node/rpc_proof_full.tl's pf_walk)
// byte for byte, with the account's storage root; requests: accounts of
// the genesis, of new ones, absent ones, their genesis slots, small keys
// the blocks write and keys nobody wrote. Prints "state_full proofs" with
// the counts; any difference is an M line (tag 'Q').
var d_pfe: u64;            // check every this many steps (0: none)
var d_pfn: u64;            // proofs compared
var d_pfc: u64;            // checks
var d_pfh: u64;            // checks at an older block
var d_pfhx: u64;           // older blocks the history did not reach
var d_pfa: [u8; 640];      // the check's addresses (20 bytes at 32 i)
var d_pfk: [u8; 8192];     // its keys (32 each: 8 per address)
var d_pfx: [u64; 256];     // the answers' offsets in d_pfb (0: none)
var d_pfb: [u8; 4194304];  // the answers (sr3_pf_get's layout each)
var d_pfw: [u8; 65536];    // a walk of the tries
var d_pfs: [u8; 640];      // each address's storage root from r3's leaf
var d_pfe2: [u8; 4096];    // a node's encoding
var d_gso: [u8; 2048];     // genesis slots: owner (20 bytes at 32 i)
var d_gsk: [u8; 2048];     // and key (32 at 32 i)
@range(64) var d_gsn: u64;
var d_pw2: [u8; 112] = "state_full proofs checks=| historical=| unreached=| compared=| from_r3=| not_trie=|";

@pre(i < 20) @span(return, 20) fn d_pfap(i: u64) -> u64 {
    return bufaddr(d_pfa) + 32 * i;
}

@pre(i < 256) @span(return, 32) fn d_pfkp(i: u64) -> u64 {
    return bufaddr(d_pfk) + 32 * i;
}

// The record of addr20 when it exists, else 0.
@span(addr20, 20) fn d_rec(addr20: u64) -> u64 {
    let a = st_aget(addr20);
    if a == 0 || load64(st_ar(a) + ST_A_EXISTS) == 0 {
        return 0;
    }
    return a;
}

// The tries' nodes on keccak(k)'s path from node n into d_pfw (count,
// then length and bytes of each), as pf_walk reads them.
@span(k, kl) @pre(kl <= 32) fn d_walk(n: u64, k: u64, kl: u64) -> u64 {
    let h = bufaddr(d_tmp) + 400;
    st_keccak256(k, kl, h);
    let o = 8;
    let cnt = 0;
    let d = 0;
    let it = 0;
    while n != 0 && it < 130 fuel 130 {
        it = it + 1;
        if mm_bound(n) > 4096 || o > 65536 - 656 {
            exit(96);
        }
        let el = mm_enc(n, bufaddr(d_pfe2), 4096);
        if el > 640 {
            exit(96);
        }
        store64(mem_sl(bufaddr(d_pfw), 65536, o, 8), el);
        rlp_copy_from(bufaddr(d_pfw), 65536, wadd(o, 8), bufaddr(d_pfe2), 4096, 0, el);
        o = wadd(wadd(o, 8), (el + 7) & 18446744073709551608);
        cnt = wadd(cnt, 1);
        let t = mm_w(n, 0);
        if t == MmKind.Branch {
            if d >= 64 {
                break;
            }
            let b = load8(mem_sl(h, 32, d / 2, 1));
            let nb = b & 15;
            if d % 2 == 0 {
                nb = b >> 4;
            }
            n = mm_w(n, MM_CH + nb);
            d = d + 1;
        } else if t == MmKind.Ext {
            let pl = mm_w(n, MM_PL);
            if d > 64 || pl > 64 - d {
                break;
            }
            let pa = mm_at(mm_w(n, MM_PA), pl);
            let same = 1;
            let j = 0;
            while j < pl && j < 64 fuel 64 {
                let q = wadd(d, j);
                let b2 = 0;
                if q < 64 {
                    b2 = load8(mem_sl(h, 32, q / 2, 1));
                }
                let nb2 = b2 & 15;
                if q % 2 == 0 {
                    nb2 = b2 >> 4;
                }
                if load8(pa + j) != nb2 {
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
    store64(bufaddr(d_pfw), cnt);
    return o;
}

// 1 when the answer at d_pfb + x has the walk's nodes, byte for byte.
fn d_pf_same(x: u64) -> u64 {
    if x > 4194304 - 65536 {
        return 0;
    }
    let n = load64(mem_sl(bufaddr(d_pfb), 4194304, x, 8));
    if n != load64(bufaddr(d_pfw)) || n > 130 {
        return 0;
    }
    let o = 8;
    let k = 0;
    while k < n && k < 130 fuel 130 {
        if o > 65536 - 656 {
            return 0;
        }
        let l = load64(mem_sl(bufaddr(d_pfb), 4194304, wadd(x, o), 8));
        if l != load64(mem_sl(bufaddr(d_pfw), 65536, o, 8)) || l == 0 || l > 640 {
            return 0;
        }
        let pa = mem_sl(bufaddr(d_pfb), 4194304, wadd(wadd(x, o), 8), 640);
        let pb = mem_sl(bufaddr(d_pfw), 65536, wadd(o, 8), 640);
        let j = 0;
        while j < l && j < 640 fuel 640 {
            if load8(pa + j) != load8(pb + j) {
                return 0;
            }
            j = j + 1;
        }
        o = wadd(wadd(o, 8), (l + 7) & 18446744073709551608);
        k = k + 1;
    }
    return 1;
}

// One check (tag, step): r3's answers kept, the tries caught up, compared.
fn d_proofs(tag: u64, step: u64) -> u64 {
    if sr3_pf_mode() != 1 {
        return 0;
    }
    d_pfc = wadd(d_pfc, 1);
    let root = bufaddr(d_tmp) + 448;
    state_root(root);
    // 12 addresses: pool ones (genesis, new, untouched), genesis slots'
    // owners, one nobody has; 8 keys each
    let na = 12;
    let gn = d_gsn;
    if gn > 64 {
        gn = 64;
    }
    let i = 0;
    while i < na fuel 12 {
        let ap = d_pfap(i);
        if i < 8 {
            rlp_copy(ap, d_addr(d_rand() % D_NADDR), 20);
        } else if i < 11 && gn > 0 {
            rlp_copy(ap, bufaddr(d_gso) + 32 * (d_rand() % gn), 20);
        } else {
            d_word(ap, 20);
            store64(ap, 0xDEADBEEF + step);
        }
        let j = 0;
        while j < 8 fuel 8 {
            let kp = d_pfkp(8 * i + j);
            d_word(kp, 32);
            if j < 3 && gn > 0 {
                rlp_copy(kp, bufaddr(d_gsk) + 32 * (d_rand() % gn), 32);
            } else if j < 6 {
                store64(kp, d_rand() % 80);
            } else {
                store64(kp, d_rand());
                store64(kp + 8, d_rand());
            }
            j = j + 1;
        }
        i = i + 1;
    }
    // r3's answers, one batch per address (its account, then its keys)
    let ob = 0;
    i = 0;
    while i < na fuel 12 {
        let ap = d_pfap(i);
        let ex = 0;
        if d_rec(ap) != 0 {
            ex = 1;
        }
        sr3_pf_begin();
        sr3_pf_add(0, ap, root);
        let j = 0;
        while ex == 1 && j < 8 fuel 8 {
            sr3_pf_add(1, ap, d_pfkp(8 * i + j));
            j = j + 1;
        }
        if sr3_pf_run() != 0 {
            d_fail('Q', step);
            return 0;
        }
        let q = 0;
        while q < 9 fuel 9 {
            let x = 9 * i + q;
            d_pfx[x] = 0;
            if q == 0 || ex == 1 {
                if ob > 4194304 - 65536 {
                    exit(97);
                }
                let dst = mem_sl(bufaddr(d_pfb), 4194304, ob, 65536);
                let rc = 0;
                if q == 0 {
                    rc = sr3_pf_get(q, root, dst, 65536);
                } else {
                    rc = sr3_pf_get(q, mem_sl(bufaddr(d_pfs), 640, 32 * i, 32), dst, 65536);
                }
                if rc != 0 {
                    d_fail('Q', step);
                } else {
                    d_pfx[x] = wadd(ob, 1);
                    let n = load64(mem_sl(bufaddr(d_pfb), 4194304, ob, 8));
                    let o = 8;
                    let k = 0;
                    while k < n && k < 130 && o < 65536 - 8 fuel 130 {
                        let l = load64(mem_sl(bufaddr(d_pfb), 4194304, wadd(ob, o), 8));
                        o = wadd(wadd(o, 8), wadd(l, 7) & 18446744073709551608);
                        k = k + 1;
                    }
                    ob = wadd(ob, wadd(o, 63) & 18446744073709551552);
                }
                if q == 0 && sr3_pf_sroot(mem_sl(bufaddr(d_pfs), 640, 32 * i, 32)) != ex {
                    d_fail('Q', step);
                }
            }
            q = q + 1;
        }
        i = i + 1;
    }
    // the tries caught up (they stay at r3's base otherwise), then the walks
    sr3_mm_cur();
    i = 0;
    while i < na fuel 12 {
        let ap = d_pfap(i);
        let a = d_rec(ap);
        let x0 = d_pfx[9 * i];
        if x0 != 0 {
            d_walk(st_atrie, ap, 20);
            d_pfn = wadd(d_pfn, 1);
            if d_pf_same(x0 - 1) == 0 {
                d_fail('Q', step);
            }
        }
        if a != 0 {
            let sn = load64(st_ar(a) + ST_A_SNODE);
            let sr = bufaddr(d_tmp) + 480;
            mm_root_at(sn, sr);
            if sn == 0 {
                // an empty storage trie: its root is keccak(0x80)
                store8(sr, 0x80);
                st_keccak256(sr, 1, sr);
            }
            if st_eq(sr, mem_sl(bufaddr(d_pfs), 640, 32 * i, 32), 32) == 0 {
                d_fail('Q', step);
            }
            let j = 0;
            while j < 8 fuel 8 {
                let x = d_pfx[9 * i + 1 + j];
                if x != 0 {
                    d_walk(sn, d_pfkp(8 * i + j), 32);
                    d_pfn = wadd(d_pfn, 1);
                    if d_pf_same(x - 1) == 0 {
                        d_fail('Q', step);
                    }
                }
                j = j + 1;
            }
        }
        i = i + 1;
    }
    return 1;
}

// At the committed head: the state at block b (the history: the records
// of every block since written back), its root want32, a check there, and
// back at the head.
@span(want32, 32) fn d_hist(b: u64, want32: u64, step: u64) -> u64 {
    if sfh_goto(b) != 0 {
        d_pfhx = wadd(d_pfhx, 1);
        return 0;
    }
    d_pfh = wadd(d_pfh, 1);
    d_check(want32, 'h', step);
    d_proofs('h', step);
    sfh_home();
    d_check(bufaddr(d_head_root), 'g', step);
    return 1;
}

fn d_pf_line() -> u64 {
    let k = 0;
    let i = 0;
    while k < 6 fuel 6 {
        while i < 112 && d_pw2[i] != '|' fuel 112 {
            put(d_pw2[i]);
            i = i + 1;
        }
        i = wadd(i, 1);
        if k == 0 { put_num(d_pfc); }
        if k == 1 { put_num(d_pfh); }
        if k == 2 { put_num(d_pfhx); }
        if k == 3 { put_num(d_pfn); }
        if k == 4 { put_num(sr3_stat(14)); }
        if k == 5 { put_num(sr3_stat(15)); }
        k = k + 1;
    }
    put('\n');
    return 0;
}

// The sealed block's root through the deferred root (d_defer): posted,
// then more writes (block N + 1's, before N's take; mid-block streams among
// them), then taken: it must be state_root_full's at the post. The root
// after the writes into out32, against state_root_full too.
@span(out32, 32) fn d_deferred(out32: u64, step: u64) -> u64 {
    let e = bufaddr(d_tmp) + 192;
    let r = bufaddr(d_tmp) + 224;
    state_root_full(e);
    let t = sr3_post();
    d_posts = wadd(d_posts, 1);
    d_block(step);
    if d_pfe != 0 && step % d_pfe == 3 {
        // proofs between the post and the take
        d_proofs('D', step);
    }
    sr3_take(t, r);
    if st_eq(r, e, 32) == 0 {
        d_fail('T', step);
    }
    state_root(out32);
    state_root_full(e);
    if st_eq(out32, e, 32) == 0 {
        d_fail('N', step);
    }
    return 0;
}

// The pipeline's shape over stacked blocks (d_defer): each block's root
// posted at its end and taken after the next block's first writes; at
// random a parent check (state_root reads the posted root first), every
// pending block dropped (posted ones among them: the take, now or never,
// still gives the dropped block's root; the head's root after), the
// pending blocks committed, or the tries caught up (sr3_mm_cur, which
// reads the posted root and checks the tries' root against r3's). Every
// root against state_root_full. Returns the catch-ups.
const D_PIPE = 300;
fn d_pipe(steps: u64) -> u64 {
    let n = steps;
    if n > D_PIPE {
        n = D_PIPE;
    }
    let e = rt_alloc(32);
    let r = rt_alloc(32);
    let tk = 0;
    let open = 0;
    let tries = 0;
    let b = 0;
    while b < n fuel D_PIPE {
        let num = wadd(steps, 8 + b);
        let pr = 0;
        if tk != 0 && d_rand() % 4 == 0 {
            pr = e;
        } else if open == 0 && d_rand() % 2 == 0 {
            pr = bufaddr(d_head_root);
        }
        if state_begin_block(num, pr) != IfRes.Ok {
            d_fail('b', b);
        }
        open = 1;
        d_block(num);
        if tk != 0 {
            sr3_take(tk, r);
            if st_eq(r, e, 32) == 0 {
                d_fail('T', b);
            }
            if d_rand() % 4 == 0 {
                // taken again later: the same root
                d_block(num);
                sr3_take(tk, r);
                if st_eq(r, e, 32) == 0 {
                    d_fail('t', b);
                }
            }
        }
        d_block(num);
        state_root_full(e);
        tk = sr3_post();
        d_posts = wadd(d_posts, 1);
        let k = d_rand() % 8;
        if k == 0 {
            state_abort();
            open = 0;
            d_drops = wadd(d_drops, 1);
            if d_rand() % 2 == 0 {
                sr3_take(tk, r);
                if st_eq(r, e, 32) == 0 {
                    d_fail('X', b);
                }
            }
            tk = 0;
            d_check(bufaddr(d_head_root), 'U', 0);
        } else if k == 1 {
            if d_rand() % 2 == 0 {
                state_commit();
                sr3_take(tk, r);
            } else {
                sr3_take(tk, r);
                state_commit();
            }
            if st_eq(r, e, 32) == 0 {
                d_fail('Y', b);
            }
            tk = 0;
            open = 0;
            st_cp32(bufaddr(d_head_root), e);
            d_check(bufaddr(d_head_root), 'c', 0);
        } else if k == 2 && b % 3 == 0 {
            if d_pfe != 0 && b % 2 == 0 {
                // proofs mid-block, a root posted (they read it first)
                d_proofs('q', b);
            } else {
                sr3_mm_cur();
            }
            tries = wadd(tries, 1);
        }
        b = b + 1;
    }
    if open == 1 {
        state_root_full(bufaddr(d_head_root));
        state_commit();
    }
    if tk != 0 {
        sr3_take(tk, r);
        if st_eq(r, bufaddr(d_head_root), 32) == 0 {
            d_fail('Y', 0);
        }
    }
    d_check(bufaddr(d_head_root), 'p', 0);
    return tries;
}

// ---- the wrap run (argument 6): r3's leaf close numbers come round ----
//
// r3 counts a leaf's writes in a close from the close number in its
// header, 8 bits (store/r3.tl r3_heat, R3_H_HL): a leaf written twice in a
// close is listed and only the close marks its path. Ten groups of three
// slots (of two accounts no other write touches, slot keys the random
// blocks never write) and, in the even groups, one account: group g is hot
// in block g + 1 (each key written twice, r3's mid-block stream sr3_early
// between the two rounds so r3 takes both, random blocks before, between
// and after them), then written again GAP blocks later (once in even
// groups, twice in odd ones), GAP 255, 256, 257, 511 or 512 by g / 2, and
// the cycle repeats every GAP + 3 + g / 2 blocks. Each block is one r3
// close: its root posted (sr3_post) at its end, taken after the next
// block's first writes, and against state_root_full at the post; each
// block committed. With fewer than 260 blocks no key is written 256 closes
// after its hot close. Prints "state_full wrap blocks= hot= gap= takes=
// mismatches= r3_starts=" (r3_starts: no restart during the run).
var d_waddr: [u8; 320];       // 0, 1: the slots' accounts; 2 + g / 2: group g's account
var d_wk: [u8; 32];
var d_wv: [u8; 32];
var d_wnon: [u64; 16];
var d_wnh: u64;
var d_wnr: u64;
var d_wtk: u64;
var d_wsay: [u8; 80] = "state_full wrap blocks=| hot=| gap=| takes=| mismatches=| r3_starts=|";

@pre(i < 16) @span(return, 20) fn d_wa(i: u64) -> u64 {
    return bufaddr(d_waddr) + 20 * i;
}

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

// Group g's writes in block b: 2 hot, 1 GAP after a hot block, 0 none.
@total fn d_wev(g: u64, b: u64) -> u64 {
    let s = g + 1;
    if b < s {
        return 0;
    }
    let gap = d_wgap(g);
    let t = (b - s) % (gap + 3 + g / 2);
    if t == 0 {
        return 2;
    }
    if t == gap {
        return 1;
    }
    return 0;
}

// Round k (0, 1) of block b's writes to the groups' keys.
fn d_wround(b: u64, k: u64) -> u64 {
    let g = 0;
    while g < 10 fuel 10 {
        let ev = d_wev(g, b);
        if ev == 2 || (ev == 1 && (k == 0 || g % 2 == 1)) {
            if k == 0 && ev == 2 {
                d_wnh = wadd(d_wnh, 1);
            } else if k == 0 {
                d_wnr = wadd(d_wnr, 1);
            }
            let i = 0;
            while i < 3 fuel 3 {
                d_word(bufaddr(d_wk), 32);
                store64(bufaddr(d_wk) + 8, 0x7A11 + g * 3 + i);
                d_word(bufaddr(d_wv), 32);
                store64(bufaddr(d_wv) + 24, 1 + d_rand() % 1000000);
                if d_rand() % 4 == 0 {
                    // a longer value: the leaf's encoding changes length
                    store64(bufaddr(d_wv), d_rand());
                }
                state_sstore(d_wa((g * 3 + i) % 2), bufaddr(d_wk), bufaddr(d_wv));
                i = i + 1;
            }
            if g % 2 == 0 {
                let x = 2 + g / 2;
                d_wnon[x % 16] = wadd(d_wnon[x % 16], 1);
                d_word(bufaddr(d_wv), 32);
                store64(bufaddr(d_wv) + 24, d_rand());
                state_set_account(d_wa(x % 16), d_wnon[x % 16], bufaddr(d_wv), bufaddr(st_keb));
            }
        }
        g = g + 1;
    }
    return 0;
}

fn d_wrap(nb: u64, steps: u64) -> u64 {
    let e = rt_alloc(32);
    let r = rt_alloc(32);
    let i = 0;
    while i < 16 fuel 16 {
        d_word(d_wa(i), 20);
        store64(d_wa(i), 0xBEEF0000 + i);
        i = i + 1;
    }
    let n0 = sr3_stat(8);
    let tk = 0;
    let takes = 0;
    let b = 0;
    while b < nb && b < 100000 fuel 100000 {
        let num = wadd(steps, 16 + b);
        if state_begin_block(num, 0) != IfRes.Ok {
            d_fail('b', b);
        }
        d_block(num);
        if tk != 0 {
            sr3_take(tk, r);
            takes = wadd(takes, 1);
            if st_eq(r, e, 32) == 0 {
                d_fail('W', b);
            }
        }
        d_wround(b, 0);
        d_block(num);
        // r3 takes the first round in this close (as xe's chunks do)
        d_early = wadd(d_early, sr3_early());
        d_wround(b, 1);
        d_block(num);
        state_root_full(e);
        tk = sr3_post();
        d_posts = wadd(d_posts, 1);
        state_commit();
        b = b + 1;
    }
    if tk != 0 {
        sr3_take(tk, r);
        takes = wadd(takes, 1);
        if st_eq(r, e, 32) == 0 {
            d_fail('W', nb);
        }
    }
    st_cp32(bufaddr(d_head_root), e);
    d_check(bufaddr(d_head_root), 'w', 0);
    d_wsw(0);
    put_num(nb);
    d_wsw(1);
    put_num(d_wnh);
    d_wsw(2);
    put_num(d_wnr);
    d_wsw(3);
    put_num(takes);
    d_wsw(4);
    put_num(d_bad);
    d_wsw(5);
    put_num(wsub(sr3_stat(8), n0));
    put('\n');
    flush();
    return 0;
}

// Word k of d_wsay ('|' separated).
fn d_wsw(k: u64) -> u64 {
    let i = 0;
    while k > 0 && i < 80 fuel 4096 {
        if d_wsay[i] == '|' {
            k = k - 1;
        }
        i = i + 1;
    }
    while i < 80 && d_wsay[i] != '|' fuel 4096 {
        put(d_wsay[i]);
        i = i + 1;
    }
    return 0;
}

// Word k of d_dw ('|' separated).
fn d_pw(k: u64) -> u64 {
    let i = 0;
    while k > 0 && i < 160 fuel 4096 {
        if d_dw[i] == '|' {
            k = k - 1;
        }
        i = i + 1;
    }
    while i < 160 && d_dw[i] != '|' fuel 4096 {
        put(d_dw[i]);
        i = i + 1;
    }
    return 0;
}

// Word k of d_words ('|' separated).
fn put_w(k: u64) -> u64 {
    let i = 0;
    while k > 0 && i < 250 fuel 4096 {
        if d_words[i] == '|' {
            k = k - 1;
        }
        i = i + 1;
    }
    while i < 250 && d_words[i] != '|' fuel 4096 {
        put(d_words[i]);
        i = i + 1;
    }
    return 0;
}
