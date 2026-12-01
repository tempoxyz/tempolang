// equiv_r3_batch.tl: r3_bown (store/r3.tl) through the generated batch loop
// (r3_bbj, built by r3_bbj_build, entered from r3_bown_j) equals r3_bown's
// own loop with every message from r3_branch_loop (r3_bbj and r3_bmj both
// 0), over a bounded domain of job sequences, by exhaustive enumeration.
//
//   equiv_r3_batch      (no arguments) the whole proof
//
// What is compared. Two copies of the same branch jobs (nodes A and B)
// and the same messages already queued (m copies of a dummy branch's
// message, queued with r3_q, for a dummy node per copy) go through r3_bown(0,
// k): A with the generated batch loop, B with r3_bown's own loop and the
// loop encoder. Afterwards every job node's 768 bytes (its own reference
// at byte 40, the reference length in the header, the dirty bit, the
// rest) must be equal between A and B, the dummies' 768 bytes too, and the
// queue empty (r3_mn 0) after both.
//
// The domain: every sequence of k = 1..4 jobs over six job kinds, x every
// queue fill m at entry in {0, 508, 509, 510, 511} (a batch is R3_MN =
// 512 messages: with 508..511 the batch fills at every job position, the
// generated loop's "batch full" return and r3_bown_j's declined-job path
// each meeting the boundary). The kinds: 0 a 16-child branch of hashes (a
// long f9 header), 1 a 2-child branch of hashes (f8), 2 a hash and an
// inline child (declined: the loop encodes it), 3 one hashed child
// (declined: payload under 56), 4 an eref-only job (skipped by both), 5
// one inline child of length 1 (declined; its 18-byte message is its own
// reference, the batch's short-message path). (6 + 36 + 216 + 1296) x 5
// rounds; N counts the rounds.
//
// Not enumerated: the reference bytes and child words (random per node:
// both paths copy, never test, them; equiv_r3_branch covers the encoder
// body over every child mask); the jobs' depths and parents (r3_bown
// reads neither); sequences longer than 4 or other queue fills (only
// tested by store/drivers/r3_bmj_dst.tl's random rounds). keccak is
// shared by both paths (keccak_use_jit, as r3 runs).
//
// Prints "equiv r3_batch: fast == ref over ... (N cases)" and exits 0, or
// the first counterexample (m, the kinds, the job and byte that differ)
// and exits 1.

var ea_rng: u64;
var ea_a: [u64; 4];       // job nodes, copy A
var ea_b: [u64; 4];       // copy B
var ea_kd: [u64; 4];      // the round's kinds
var ea_t: [u8; 224] = "equiv r3_batch: fast == ref over every sequence of 1..4 branch jobs of 6 kinds x queue fill 0,508..511 (| cases)|equiv r3_batch: MISMATCH fill=| kinds=| job=| byte=| fast=0x| ref=0x| mn=|";

// Word k of the text t (n bytes, words ending in '|').
@span(t, n) fn ea_word(t: u64, n: u64, k: u64) -> u64 {
    let i = 0;
    let w = 0;
    while i < n && w < k fuel 256 {
        if load8(t + i) == '|' {
            w = w + 1;
        }
        i = i + 1;
    }
    while i < n && load8(t + i) != '|' fuel 256 {
        put(load8(t + i));
        i = i + 1;
    }
    return 0;
}

fn ea_say(k: u64) -> u64 {
    return ea_word(mpt_sl(bufaddr(ea_t), 224, 0, 224), 224, k);
}

fn ea_hexd(v: u64) -> u64 {
    if v < 10 {
        return put('0' + v);
    }
    return put('a' + v - 10);
}

@total fn ea_next() -> u64 {
    let z = wadd(ea_rng, 11400714819323198485);
    ea_rng = z;
    z = (z ^ (z >> 30)) ^ rotl(z, 17);
    z = z ^ (z >> 27) ^ rotl(z, 41);
    return z ^ (z >> 31);
}

// Child i of xn present with a reference of stored length l in slot s
// (a hash: 33, first byte a0), or (l 0) absent.
@span(xn, 768) fn ea_child(xn: u64, i: u64, s: u64, l: u64) -> u64 {
    if i >= 16 || s >= 16 {
        return 0;
    }
    if l == 0 {
        store64(xn + 88 + (i << 3), 0);
        return 0;
    }
    store64(xn + 88 + (i << 3), ea_next() | 1);
    let r = xn + 216 + 34 * s;
    store8(r, l);
    if l == 33 {
        store8(r + 1, 0xa0);
    }
    return 1;
}

// Branch node xn of kind kd (the header's comment above), random bytes
// elsewhere; dirty, b random.
@span(xn, 768) fn ea_node(xn: u64, kd: u64) -> u64 {
    let k = 40;
    while k < 768 fuel 728 {
        store8(xn + k, ea_next() & 255);
        k = k + 1;
    }
    let m = 0;
    let i = 0;
    while i < 16 fuel 16 {
        ea_child(xn, i, 0, 0);
        i = i + 1;
    }
    if kd == 0 || kd == 4 {
        m = 65535;
        i = 0;
        while i < 16 fuel 16 {
            ea_child(xn, i, i, 33);
            i = i + 1;
        }
    } else if kd == 1 {
        m = 0x0081;
        ea_child(xn, 0, 0, 33);
        ea_child(xn, 7, 1, 33);
    } else if kd == 2 {
        m = 0x0005;
        ea_child(xn, 0, 0, 33);
        ea_child(xn, 2, 1, 5);
    } else if kd == 3 {
        m = 0x0100;
        ea_child(xn, 8, 0, 33);
    } else {
        m = 0x0002;
        ea_child(xn, 1, 0, 1);
    }
    store64(xn, R3Kind.Branch | 256 | (R3_NONE << 16) | ((ea_next() % 60) << 24) | (m << 48));
    return 0;
}

fn ea_fail(fill: u64, k: u64, job: u64, at: u64, x: u64, y: u64, mn: u64) -> ! {
    ea_say(2);
    put_num(fill);
    ea_say(3);
    let i = 0;
    while i < k && i < 4 fuel 4 {
        put('0' + ea_kd[i]);
        i = i + 1;
    }
    ea_say(4);
    put_num(job);
    ea_say(5);
    put_num(at);
    ea_say(6);
    ea_hexd((x >> 4) & 15);
    ea_hexd(x & 15);
    ea_say(7);
    ea_hexd((y >> 4) & 15);
    ea_hexd(y & 15);
    ea_say(8);
    put_num(mn);
    put(10);
    flush();
    exit(1);
    return 0;
}

// One copy's run: the dummy d's message queued fill times, jobs ids[0..k)
// through r3_bown(0, k). Returns r3_mn after.
fn ea_run(d: u64, fill: u64, k: u64, b: u64) -> u64 {
    r3_mn = 0;
    r3_mshort = 0;
    let j = 0;
    while j < fill && j < 511 fuel 511 {
        let s = r3_branch_loop(bufaddr(r3_mb), R3_MBB, R3_MS * r3_mn, d);
        r3_q(d, s, 0);
        j = j + 1;
    }
    j = 0;
    while j < k && j < 4 fuel 4 {
        if b == 0 {
            r3_bsn[j] = ea_a[j];
        } else {
            r3_bsn[j] = ea_b[j];
        }
        let e = 0;
        if ea_kd[j] == 4 {
            e = 1;
        }
        r3_bsd[j] = 1 | (e << 8) | (1 << 16);
        j = j + 1;
    }
    r3_bown(0, k);
    return r3_mn;
}

// The first differing byte of nodes x and y, else 768.
fn ea_diff(x: u64, y: u64) -> u64 {
    let xn = r3_nd(x);
    let yn = r3_nd(y);
    let o = 0;
    while o < 768 fuel 768 {
        if load8(xn + o) != load8(yn + o) {
            return o;
        }
        o = o + 1;
    }
    return 768;
}

fn ea_byte(x: u64, o: u64) -> u64 {
    return load8(r3_nd(x) + (o % 768));
}

// Round: kinds ea_kd[0..k), queue fill: returns 1 (a mismatch exits).
fn ea_round(da: u64, db: u64, fill: u64, k: u64) -> u64 {
    let j = 0;
    while j < k && j < 4 fuel 4 {
        let an = r3_nd(ea_a[j]);
        ea_node(an, ea_kd[j]);
        rlp_copy_from(r3_pool(), R3_PB, r3_bo(ea_b[j], 0), r3_pool(), R3_PB, r3_bo(ea_a[j], 0), 768);
        j = j + 1;
    }
    rlp_copy_from(r3_pool(), R3_PB, r3_bo(db, 0), r3_pool(), R3_PB, r3_bo(da, 0), 768);
    let ma = ea_run(da, fill, k, 0);
    let bb = r3_bbj;
    let bm = r3_bmj;
    r3_bbj = 0;
    r3_bmj = 0;
    let mb = ea_run(db, fill, k, 1);
    r3_bbj = bb;
    r3_bmj = bm;
    if ma != 0 || mb != 0 {
        return ea_fail(fill, k, 4, 768, 0, 0, ma | (mb << 16));
    }
    j = 0;
    while j < k && j < 4 fuel 4 {
        let o = ea_diff(ea_a[j], ea_b[j]);
        if o < 768 {
            return ea_fail(fill, k, j, o, ea_byte(ea_a[j], o), ea_byte(ea_b[j], o), 0);
        }
        j = j + 1;
    }
    let od = ea_diff(da, db);
    if od < 768 {
        return ea_fail(fill, k, 4, od, ea_byte(da, od), ea_byte(db, od), 0);
    }
    return 1;
}

fn main() -> u64 {
    ea_rng = 0x5eedba7c;
    r3_config(0, 0);
    r3_bmj = r3_bmj_build();
    r3_lmj = r3_lmj_build();
    r3_bbj = r3_bbj_build();
    keccak_use_jit();
    let j = 0;
    while j < 4 fuel 4 {
        ea_a[j] = r3_new(R3Kind.Branch);
        ea_b[j] = r3_new(R3Kind.Branch);
        j = j + 1;
    }
    let da = r3_new(R3Kind.Branch);
    let db = r3_new(R3Kind.Branch);
    ea_node(r3_nd(da), 1);
    let n = 0;
    let k = 1;
    while k < 5 fuel 4 {
        // every sequence of k kinds: c in 0 .. 6^k, base 6 digits
        let tot = 6;
        if k == 2 {
            tot = 36;
        } else if k == 3 {
            tot = 216;
        } else if k == 4 {
            tot = 1296;
        }
        let c = 0;
        while c < tot fuel 1296 {
            let x = c;
            j = 0;
            while j < 4 fuel 4 {
                ea_kd[j] = x % 6;
                x = x / 6;
                j = j + 1;
            }
            n = wadd(n, ea_round(da, db, 0, k));
            let f = 508;
            while f < 512 fuel 4 {
                n = wadd(n, ea_round(da, db, f, k));
                f = f + 1;
            }
            c = c + 1;
        }
        k = k + 1;
    }
    ea_say(0);
    put_num(n);
    ea_say(1);
    put(10);
    flush();
    return 0;
}
