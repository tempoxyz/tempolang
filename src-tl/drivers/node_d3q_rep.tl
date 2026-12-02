// The build worker's pool copy (node/state_disk3_pwr.tl, TL_D3_PWSEL) over
// node/mempool.tl alone, no input (tests/node/state_disk3/run.sh,
// PWSEL_ONLY=1). Built from rt.tl, sys.tl, node/hex.tl, the node's crypto and
// codec, node/mempool.tl, node/state_disk3_pwr.tl and this file.
//
// The validator L fills its pool, records it as shipped (d3q_rinit) and
// forks the worker W, as d3b_pre does. Then RQ_ROUNDS rounds: L changes its
// pool (adds of new entries of 60 to 600 bytes and of live ones again,
// drops, inclusions, expiry in the first half, entries marked classified
// with their sender put in the sender cache, then a ring full of positions
// that compacts), writes
// the difference (d3q_diff; every RQ_RS-th round a RESET first), and W
// applies it (d3q_apply). After each W's pool must be L's: the same ring
// head, tail and live count, every live slot's hash, length and bytes
// (W's digest of them equal L's), its index entry (mp_find), its bytes'
// keccak its hash, the sender W's cache holds for a classified entry the
// one L put (a sender evicted from either cache is W's to recover), and
// W's checksum L's (d3q_apply 0).
// Canary (argument "can"): a byte of one diff's first added hash changed:
// W's apply must refuse it (8).
// Prints "d3q replica rounds=... ok=... bad=..." and exits 1 on any
// disagreement.

const B_TXS = 1;                  // node/import.tl's, for mp_seen (not linked here)
const RQ_ROUNDS = 80;
const RQ_RS = 11;
const RQ_SYNC = 4096;             // the rounds' words: 0 L's round, 8 W's done round, 16 W's verdict, 24 W's digest, 32 W's own checks failed
var rq_m: [u8; 40] = "d3q replica rounds=";
var rq_k: [u8; 64] = "ok bad adds dels oks resets caught compacted full";
var rq_tx: [u8; 4096];
var rq_snd: [u8; 64];
var rq_x: u64;                    // xorshift state
var rq_sync: u64;

@total fn rq_rand() -> u64 {
    let x = rq_x;
    x = x ^ (x << 13);
    x = x ^ (x >> 7);
    x = x ^ (x << 17);
    rq_x = x;
    return x;
}

@span(return, RQ_SYNC) fn rq_s() -> u64 {
    if rq_sync == 0 {
        exit(1);
    }
    return rq_sync;
}

// " k=v" with k the n bytes at offset o of rq_k.
fn rq_kv(o: u64, n: u64, v: u64) -> u64 {
    put(' ');
    let i = 0;
    while i < n && i < 16 fuel 16 {
        let j = wadd(o, i);
        if j >= 64 {
            break;
        }
        put(rq_k[j]);
        i = i + 1;
    }
    put('=');
    put_num(v);
    return 0;
}

// The sender the test gives hash h32's entry: bytes 4..24 of the hash
// flipped, into the 20 bytes at out.
@span(h32, 32, out, 20) fn rq_sender(h32: u64, out: u64) -> u64 {
    let i = 0;
    while i < 20 fuel 20 {
        store8(out + i, load8(h32 + 4 + i) ^ 0x5a);
        i = i + 1;
    }
    return 0;
}

// A new entry: n random bytes (n from 60 to 600), added to L's pool.
fn rq_add() -> u64 {
    let n = 60 + rq_rand() % 541;
    let i = 0;
    while i < n && i < 4096 fuel 4096 {
        rq_tx[i] = rq_rand() & 255;
        i = i + 1;
    }
    if mp_add(bufaddr(rq_tx), n) == 1 {
        return 1;
    }
    return 0;
}

// A random live slot of L's pool, or MP_NONE.
fn rq_live() -> u64 {
    if mp_live == 0 {
        return MP_NONE;
    }
    let w = wsub(mp_tail, mp_head);
    if w == 0 {
        return MP_NONE;
    }
    let k = 0;
    while k < 64 fuel 64 {
        let q = wadd(mp_head, rq_rand() % w);
        let s = mp_slot(q);
        if mp_st[s] != MpState.Free {
            return s;
        }
        k = k + 1;
    }
    return MP_NONE;
}

// Every live slot's hash, length and first bytes, the ring's head, tail
// and live count: the digest both sides compute.
fn rq_digest() -> u64 {
    let d = wadd(wmul(mp_head, 3), wmul(mp_tail, 5));
    d = wadd(d, wmul(mp_live, 7));
    let s = 0;
    while s < MP_N fuel MP_N {
        if mp_st[s] != MpState.Free {
            let n = mp_len[s];
            let r = mp_raw_of(s, n);
            let b = 0;
            if n > 0 {
                b = mem_ld8(r, n, 0);
            }
            d = wadd(d, d3q_mix(wadd(mp_h64[s], wadd(wmul(n, 1000003), b)), s));
        }
        s = s + 1;
    }
    return d;
}

// W's own checks of its pool: each live entry's index entry and keccak,
// and the sender of each entry L had classified. The failures.
fn rq_wcheck() -> u64 {
    let bad = 0;
    let s = 0;
    while s < MP_N fuel MP_N {
        if mp_st[s] != MpState.Free {
            let n = mp_len[s];
            if mp_find(mp_hash_of(s)) != s {
                bad = wadd(bad, 1);
            }
            keccak256(mp_raw_of(s, n), n, bufaddr(rq_snd) + 32);
            if mem_eq(bufaddr(rq_snd) + 32, mp_hash_of(s), 32) == 0 {
                bad = wadd(bad, 1);
            }
            if d3q_lok[s] == D3qLok.Yes {
                rq_sender(mp_hash_of(s), bufaddr(rq_snd));
                if sc_get(mp_hash_of(s)) != 0 && mem_eq(mem_sl(sc_slot(mp_hash_of(s)), SC_SZ, 32, 20), bufaddr(rq_snd), 20) == 0 {
                    bad = wadd(bad, 1);
                }
            }
        }
        s = s + 1;
    }
    return bad;
}

// W: each round's diff applied, its verdict, digest and checks.
fn rq_worker() -> ! {
    let y = rq_s();
    let seen = 0;
    let k = 0;
    while k < 1000000000 fuel 1000000000 {
        k = k + 1;
        let r = load64(y);
        if r == seen {
            syscall6(24, 0, 0, 0, 0, 0, 0);    // sched_yield
            continue;
        }
        seen = r;
        if r == 1000000 {
            break;
        }
        let v = d3q_apply();
        store64(y + 16, v);
        store64(y + 24, rq_digest());
        store64(y + 32, rq_wcheck());
        store64(y + 8, r);
    }
    exit(0);
    return 0;
}

// L: round r posted, W's answer waited for (at most 1e9 yields).
fn rq_post(r: u64) -> u64 {
    let y = rq_s();
    store64(y, r);
    let k = 0;
    while load64(y + 8) != r && k < 1000000000 fuel 1000000000 {
        syscall6(24, 0, 0, 0, 0, 0, 0);
        k = k + 1;
    }
    if load64(y + 8) != r {
        return 0;
    }
    return 1;
}

fn main() -> u64 {
    mp_init();
    let can = 0;
    if argc() > 1 {
        can = 1;
    }
    rq_x = 0x2545f4914f6cdd1d;
    rq_sync = nd_mmap_shared(RQ_SYNC);
    d3q_g = nd_mmap_shared(D3Q_SZ);
    mp_now = 1000;
    let i = 0;
    while i < 3000 fuel 3000 {
        rq_add();
        i = i + 1;
    }
    d3q_rinit();
    let pid = syscall6(57, 0, 0, 0, 0, 0, 0);
    if pid == 0 {
        rq_worker();
    }
    if pid > 18446744073709547520 {
        exit(1);
    }
    let ok = 0;
    let bad = 0;
    let caught = 0;
    let adds = 0;
    let dels = 0;
    let oks = 0;
    let r = 1;
    while r <= RQ_ROUNDS fuel RQ_ROUNDS {
        // the round's changes
        let na = 500 + rq_rand() % 3000;
        let j = 0;
        while j < na && j < 4000 fuel 4000 {
            adds = wadd(adds, rq_add());
            j = j + 1;
        }
        let nd = rq_rand() % 1500;
        j = 0;
        while j < nd && j < 1500 fuel 1500 {
            let s = rq_live();
            if s < MP_N {
                let w = rq_rand() % 4;
                if w == 0 {
                    mp_include(mp_hash_of(s));
                } else if w == 1 {
                    // the same bytes again: refused while live
                    let n = mp_len[s];
                    if n <= 4096 {
                        mem_copy(bufaddr(rq_tx), mp_raw_of(s, n), n);
                        mp_add(bufaddr(rq_tx), n);
                    }
                    mp_drop(s);
                } else {
                    mp_drop(s);
                }
                dels = wadd(dels, 1);
            }
            j = j + 1;
        }
        let nk = rq_rand() % 2000;
        j = 0;
        while j < nk && j < 2000 fuel 2000 {
            let s = rq_live();
            if s < MP_N && mp_st[s] == MpState.New {
                rq_sender(mp_hash_of(s), bufaddr(rq_snd));
                sc_put(mp_hash_of(s), bufaddr(rq_snd), 0, 0, bufaddr(rq_snd));
                mp_st[s] = MpState.Ok;
                oks = wadd(oks, 1);
            }
            j = j + 1;
        }
        if r % 7 == 0 && r < RQ_ROUNDS / 2 {
            mp_now = wadd(mp_now, MP_TTL_MS / 3);
            mp_expire(mp_now);
        }
        if r % RQ_RS == 0 {
            d3q_rs = D3qRs.Need;
        }
        if d3q_diff() == 0 {
            bad = wadd(bad, 1);
            break;
        }
        // the canary: one added hash's byte changed in the diff
        let cr = 0;
        if can == 1 && r == RQ_ROUNDS / 2 {
            let g = d3q_m();
            let o = 0;
            let c = 0;
            while o < load64(g + D3Q_DN) && c < 1000000 fuel 1000000 {
                let op = load64(mem_sl(g, D3Q_SZ, wadd(D3Q_FA, o), 8));
                if (op >> 56) == D3qOp.Add {
                    let p = mem_sl(g, D3Q_SZ, wadd(D3Q_FA, o), 48);
                    store8(p + 47, load8(p + 47) ^ 1);
                    cr = 1;
                    break;
                }
                if (op >> 56) == D3qOp.Del {
                    o = wadd(o, 16);
                } else if (op >> 56) == D3qOp.Ok {
                    o = wadd(o, 72);
                } else if (op >> 56) == D3qOp.Reset {
                    o = wadd(o, 8);
                } else {
                    break;
                }
                c = c + 1;
            }
        }
        if rq_post(r) == 0 {
            bad = wadd(bad, 1);
            break;
        }
        let y = rq_s();
        if cr == 1 {
            if load64(y + 16) == 8 {
                caught = 1;
            }
            break;
        }
        if load64(y + 16) == 0 && load64(y + 24) == rq_digest() && load64(y + 32) == 0 {
            ok = wadd(ok, 1);
        } else {
            bad = wadd(bad, 1);
            // which check: W's verdict, digests, W's own checks
            put('r');
            put_num(r);
            put(' ');
            put_num(load64(y + 16));
            put(' ');
            put_num(load64(y + 24) ^ rq_digest());
            put(' ');
            put_num(load64(y + 32));
            put(10);
        }
        r = r + 1;
    }
    store64(rq_s(), 1000000);
    let st = 0;
    syscall6(61, pid, bufaddr(rq_tx), 0, 0, 0, 0);
    tm_line(ok, bad, adds, dels, oks, caught);
    if can == 1 {
        if caught == 1 {
            return 0;
        }
        return 1;
    }
    if bad != 0 || ok != RQ_ROUNDS {
        st = 1;
    }
    return st;
}

fn tm_line(ok: u64, bad: u64, adds: u64, dels: u64, oks: u64, caught: u64) -> u64 {
    let i = 0;
    while i < 19 fuel 19 {
        put(rq_m[i]);
        i = i + 1;
    }
    put_num(RQ_ROUNDS);
    rq_kv(0, 2, ok);
    rq_kv(3, 3, bad);
    rq_kv(7, 4, adds);
    rq_kv(12, 4, dels);
    rq_kv(17, 3, oks);
    rq_kv(21, 6, d3q_c[17]);
    rq_kv(28, 6, caught);
    rq_kv(35, 9, mp_n_compact);
    rq_kv(45, 4, mp_n_full);
    put(10);
    flush();
    return 0;
}
