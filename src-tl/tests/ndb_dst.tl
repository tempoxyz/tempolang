// ndb_dst.tl: the Nonce precompile's database (store/ndb.tl,
// store/ndb_log.tl) against a model.
//
//   ndb_dst SEED EPOCHS DIR [CANARY]
//
// Keys: NU hashed slots, made so their home cells fall in the first ND_HW
// cells (long clusters, so removals move cells). The writes are a function
// of the run: key i is born at epoch i / NB, written then and by mix's
// rule (mix(seed, i, e) % 8 == 0, the value (i << 32 | e) + 1, or zero when
// mix's next bits say so) and zeroed at its NW-th epoch, so any process can
// name the newest write of a key at or before an epoch (nd_at) and check
// what it read. The owner writes every epoch's ops into the table
// (ndb_put), logs them to the WAL (ndbw_log), publishes, reaps (ndb_reap)
// and checks every key's newest value and its values at the two epochs
// before; the live cells must stay below ND_LB. A forked reader reads
// random keys at random published epochs back to e - 3 while the owner
// writes and reaps, and checks every value (a version gone is counted, not
// a failure). At epoch EPOCHS / 2 a forked child writes the checkpoint
// (slot 1) with reaps paused (ndb_scan_set), which must succeed, while the
// owner runs on up to NDB_R / 2 epochs; NDB_R + 4 epochs later another
// (slot 2) runs unpaused while the owner reaps: it must be refused when the
// generation moved during its scan, and is counted. At the end the table
// is cleared, loaded from slot 1 and the WAL replayed up to an epoch R past
// it (reaping as it goes), and every key compared with the model at R.
// Canaries (each must fail): 1 the checkpoint's header names its block
// plus one (the load refuses it), 2 readers ignore versions (store/ndb.tl
// ndb_canary), 3 the replay stops one record early, 4 readers and scans
// ignore the generation (the unpaused checkpoint is taken).

const NU = 2097152;
// keys are born NB an epoch and live NW epochs (written at birth, then by
// mix's rule, zeroed at NW): the seen set's shape, so zeroed cells are
// removed (store/ndb.tl ndb_reap) and the table stays bounded
const NB = 512;
const NW = 50;
const OPS_MASK = 7;
const ND_HW = 65536;                // home cells used
const ND_LB = 135168;               // live cells bound: 4 * NB * (NW + NDB_R)

var nd_seed: u64;
var nd_hk: u64;                     // NU * 32 hashed slots
var nd_sig: u64;                    // a shared page: 0 a checkpoint child started
var nd_v32: [u8; 32];
var nd_o32: [u8; 32];
var nd_r32: [u8; 32];
var nd_path: [u8; 4096];
var nd_bad: u64;
var nd_refused: u64;                // unpaused checkpoints refused (generation moved)
var nd_quiet: u64;                  // unpaused checkpoints no reap overlapped

fn nd_mix(i: u64, e: u64) -> u64 {
    let z = wadd(wmul(nd_seed, 0x9E3779B97F4A7C15), wadd(wmul(i, 0xBF58476D1CE4E5B9), wmul(e, 0x94D049BB133111EB)));
    z = wmul(z ^ (z >> 30), 0xBF58476D1CE4E5B9);
    z = wmul(z ^ (z >> 27), 0x94D049BB133111EB);
    return z ^ (z >> 31);
}

// The value key i takes at epoch e (0: zero), or all ones when e writes no
// value to it.
fn nd_w(i: u64, e: u64) -> u64 {
    let b = i / NB;
    if e < b || e > wadd(b, NW) {
        return 18446744073709551615;
    }
    if e == b {
        return wadd((i << 32) | e, 1);
    }
    if e == wadd(b, NW) {
        return 0;
    }
    let m = nd_mix(i, e);
    if (m & OPS_MASK) != 0 {
        return 18446744073709551615;
    }
    if ((m >> 8) & 3) == 0 {
        return 0;
    }
    return wadd((i << 32) | e, 1);
}

// The value of key i at epoch e (the newest write at or before it; 0 none).
fn nd_at(i: u64, e: u64) -> u64 {
    let x = e;
    if x > wadd(i / NB, NW) {
        return 0;
    }
    let n = 0;
    while x > 0 && n < 1048576 fuel 1048576 {
        let v = nd_w(i, x);
        if v != 18446744073709551615 {
            return v;
        }
        x = x - 1;
        n = n + 1;
    }
    return 0;
}

@span(return, NU * 32) fn nd_keys() -> u64 {
    if nd_hk == 0 {
        exit(7);
    }
    return nd_hk;
}

@span(return, 32) fn nd_key(i: u64) -> u64 {
    return mpt_sl(nd_keys(), NU * 32, (i & (NU - 1)) * 32, 32);
}

@span(p, 32) fn nd_enc(p: u64, v: u64) -> u64 {
    pf_zero(p, 32);
    pf_w64(p, 32, 24, bswap(v));
    return 0;
}

@span(p, 32) fn nd_dec(p: u64) -> u64 {
    return bswap(pf_r64(p, 32, 24));
}

fn nd_fail(what: u64, i: u64, e: u64, got: u64, want: u64) -> u64 {
    put('F'); put('A'); put('I'); put('L'); put(' ');
    put_num(what); put(' '); put_num(i); put(' '); put_num(e); put(' ');
    put_num(got); put(' '); put_num(want); put(10);
    flush();
    nd_bad = wadd(nd_bad, 1);
    return 0;
}

// Argument i's decimal digits, d when there is none.
fn nd_argn(i: u64, d: u64) -> u64 {
    if argc() <= i {
        return d;
    }
    let n = sys_argv_raw(i);
    if n > 32 {
        n = 32;
    }
    let v = 0;
    let j = 0;
    while j < n fuel 64 {
        let c = sys_arg[j];
        if c >= '0' && c <= '9' {
            v = wadd(wmul(v, 10), c - '0');
        }
        j = j + 1;
    }
    return v;
}

// One check of key i at epoch e (NDB_NOW: the newest, model epoch top).
fn nd_check(i: u64, e: u64, top: u64, what: u64) -> u64 {
    let want = nd_at(i, top);
    let r = 0;
    if e == NDB_NOW {
        r = ndb_get(nd_key(i), bufaddr(nd_o32));
    } else {
        r = ndb_get_at(nd_key(i), e, bufaddr(nd_o32));
    }
    if r == 2 {
        return 2;
    }
    let got = nd_dec(bufaddr(nd_o32));
    if got != want {
        nd_fail(what, i, top, got, want);
        return 1;
    }
    return 0;
}

// The forked reader: reads until the owner's header says epoch stop.
fn nd_reader(stop: u64) -> ! {
    let it = 0;
    let gone = 0;
    let reads = 0;
    let z = wadd(nd_seed, 77);
    while it < 4294967296 fuel 4294967296 {
        it = it + 1;
        let pe = ndb_epoch();
        if pe >= stop {
            break;
        }
        if pe < 4 {
            xo_pause();
        } else {
        z = wadd(wmul(z, 6364136223846793005), 1442695040888963407);
        let e = pe - ((z >> 50) & 3);
        let lo = 0;
        if e > NW + 1 {
            lo = wmul(wsub(e, NW + 1), NB);
        }
        let sp = wsub(wmul(wadd(e, 1), NB), lo);
        if sp == 0 {
            sp = 1;
        }
        let i = wadd(lo, (z >> 20) % sp) & (NU - 1);
        let r = nd_check(i, e, e, 9);
        if r == 2 {
            gone = gone + 1;
        } else if r == 1 {
            exit(9);
        }
        reads = reads + 1;
        }
    }
    put('R'); put(' '); put_num(reads); put(' '); put_num(gone); put(10);
    flush();
    if reads == 0 {
        exit(8);
    }
    exit(0);
    return 0;
}

// A forked checkpoint writer: slot k, generation gen, block cb at epoch e,
// reaps paused (ndb_scan_set) when paused is 1. Exits 0 written, 2 refused
// with the generation moved, 3 written although it moved, 4 refused with
// it still, 1 a write failed.
fn nd_ck_child(k: u64, gen: u64, cb: u64, e: u64, seq: u64, off: u64, paused: u64) -> ! {
    if nd_sig == 0 {
        exit(5);
    }
    if paused == 1 {
        ndb_scan_set(r3s_now());
    }
    xo_fence();
    store64(nd_sig, 1);
    let rc = ndbc_write(k, gen, cb, e, bufaddr(nd_r32), seq, off, ndbw_stat(3));
    if paused == 1 {
        ndb_scan_set(0);
    }
    let moved = 0;
    if ndbc_g1 != ndbc_g0 {
        moved = 1;
    }
    if rc == 1 {
        exit(1);
    }
    if rc == 0 && moved == 1 {
        exit(3);
    }
    if rc == 2 && moved == 0 {
        exit(4);
    }
    exit(rc);
    return 0;
}

// A checkpoint child forked (after the owner published epoch e): the pid;
// the owner waits until it started (its scan mark is then visible).
fn nd_ck_fork(k: u64, gen: u64, cb: u64, e: u64, paused: u64) -> u64 {
    if nd_sig == 0 {
        nd_fail(8, k, e, 0, 0);
        return 0;
    }
    store64(nd_sig, 0);
    xo_fence();
    let seq = ndbw_stat(0);
    let off = ndbw_stat(1);
    nd_enc(bufaddr(nd_r32), e);
    let pid = r3s_fork();
    if pid == 0 {
        nd_ck_child(k, gen, cb, e, seq, off, paused);
    }
    let n = 0;
    while load64(nd_sig) == 0 && n < 4294967296 fuel 4294967296 {
        xo_pause();
        n = n + 1;
        if (n & 1048575) == 0 && r3s_reap(pid, 1) == pid {
            nd_fail(8, k, e, r3s_wstatus(), 0);
            return 0;
        }
    }
    return pid;
}

// The checkpoint child pid reaped (blocking when wait is 1): 1 when it
// ended, its verdict checked (paused: it must have written; unpaused:
// written untouched or refused when the generation moved).
fn nd_ck_end(pid: u64, paused: u64, wait: u64) -> u64 {
    if pid == 0 {
        return 1;
    }
    let nohang = 1;
    if wait == 1 {
        nohang = 0;
    }
    let r = r3s_reap(pid, nohang);
    if r != pid {
        return 0;
    }
    let st = r3s_wstatus();
    let code = (st >> 8) & 255;
    if (st & 127) != 0 {
        nd_fail(10, st, paused, 0, 0);
        return 1;
    }
    if paused == 1 {
        if code != 0 {
            nd_fail(11, code, 0, 0, 0);
        }
        return 1;
    }
    if code == 2 {
        nd_refused = wadd(nd_refused, 1);
    } else if code == 0 {
        nd_quiet = wadd(nd_quiet, 1);
    } else {
        nd_fail(12, code, 0, 0, 0);
    }
    return 1;
}

fn main() -> u64 {
    nd_seed = nd_argn(1, 1);
    let ep = nd_argn(2, 200);
    if ep < 8 {
        ep = 8;
    }
    if ep > 4000 {
        ep = 4000;
    }
    let can = nd_argn(4, 0);
    if argc() < 4 {
        put('u'); put('s'); put('a'); put('g'); put('e'); put(10);
        flush();
        exit(2);
    }
    let n = sys_argv_raw(3);
    let j = 0;
    while j < n && j < 4000 fuel 4000 {
        nd_path[j] = sys_arg[j];
        j = j + 1;
    }
    nd_path[j] = 0;
    if can == 2 || can == 4 {
        ndb_canary = can;
    }
    ndb_init();
    nd_sig = os_shm(4096, 0, R3S_HALT);
    nd_hk = mpt_block(NU * 32, 1);
    let i = 0;
    while i < NU fuel 2097152 {
        // unique (i at 16), home (the word at 8) in the first ND_HW cells
        let p = nd_key(i);
        pf_w64(p, 32, 0, nd_mix(i, 7));
        pf_w64(p, 32, 8, nd_mix(i, 9) & (ND_HW - 1));
        pf_w64(p, 32, 16, i);
        pf_w64(p, 32, 24, nd_mix(i, 11));
        i = i + 1;
    }
    if ndbw_open(bufaddr(nd_path)) != 0 || ndbf_open(bufaddr(nd_path), 1) != 0 || ndbf_open(bufaddr(nd_path), 2) != 0 {
        put('o'); put('p'); put('e'); put('n'); put(10);
        flush();
        exit(3);
    }
    ndbw_at(0, 0, 0, 0);
    let pid = r3s_fork();
    if pid == 0 {
        nd_reader(ep);
    }
    let ck = ep / 2;
    let ck2 = wadd(ck, NDB_R + 4);
    let span = wsub(ep, ck);
    if span == 0 {
        span = 1;
    }
    let rr = wadd(wadd(ck, 1), nd_mix(1, 2) % span);
    if rr > ep {
        rr = ep;
    }
    let cpid = 0;                   // a checkpoint child running
    let cpaused = 0;
    let cend = 0;                   // the epoch the owner waits for it at
    let maxlive = 0;
    let e = 1;
    while e <= ep && e <= 4000 fuel 4001 {
        if cpid != 0 {
            let wt = 0;
            if e >= cend {
                wt = 1;
            }
            if nd_ck_end(cpid, cpaused, wt) == 1 {
                cpid = 0;
            }
        }
        ndbw_begin();
        let k0 = 0;
        if e > NW + 1 {
            k0 = wmul(wsub(e, NW + 1), NB);
        }
        let k = k0;
        while k < wmul(wadd(e, 1), NB) && k < NU fuel 2097152 {
            let v = nd_w(k, e);
            if v != 18446744073709551615 {
                nd_enc(bufaddr(nd_v32), v);
                if ndb_put(nd_key(k), bufaddr(nd_v32), e) != 0 {
                    nd_fail(7, k, e, ndb_live(), 0);
                    exit(4);
                }
                if ndbw_op(nd_key(k), bufaddr(nd_v32)) != 0 {
                    exit(4);
                }
            }
            k = k + 1;
        }
        nd_enc(bufaddr(nd_r32), e);
        if ndbw_log(e, e, 0, bufaddr(nd_r32)) != 0 {
            put('l'); put('o'); put('g'); put(10);
            flush();
            exit(4);
        }
        ndb_publish(e, e, bufaddr(nd_r32));
        if ndb_reap(e) != 0 {
            exit(4);
        }
        if ndb_live() > maxlive {
            maxlive = ndb_live();
        }
        if ndb_live() > ND_LB {
            nd_fail(13, ndb_live(), e, 0, 0);
            break;
        }
        // every key once in a while, else a sample
        let c = 0;
        while c < 512 fuel 512 {
            let sp = wsub(wmul(wadd(e, 1), NB), k0);
            if sp == 0 {
                sp = 1;
            }
            let x = wadd(k0, nd_mix(c, wadd(e, 1000000)) % sp) & (NU - 1);
            nd_check(x, NDB_NOW, e, 1);
            if e > 2 {
                if nd_check(x, e - 1, e - 1, 2) == 2 {
                    nd_fail(3, x, e, 0, 0);
                }
                if nd_check(x, e - 2, e - 2, 2) == 2 {
                    nd_fail(3, x, e, 0, 0);
                }
            }
            c = c + 1;
        }
        if (e == ck || e == ck2) && cpid != 0 {
            nd_ck_end(cpid, cpaused, 1);
            cpid = 0;
        }
        if e == ck {
            let cb = ck;
            if can == 1 {
                cb = ck + 1;
            }
            cpaused = 1;
            cpid = nd_ck_fork(1, 1, cb, ck, 1);
            cend = wadd(e, NDB_R / 2);
        } else if e == ck2 && wadd(ck2, NDB_R / 2) <= ep {
            cpaused = 0;
            cpid = nd_ck_fork(2, 2, ck2, ck2, 0);
            cend = wadd(e, NDB_R / 2);
        }
        e = e + 1;
    }
    if cpid != 0 {
        nd_ck_end(cpid, cpaused, 1);
    }
    r3s_reap(pid, 0);
    let st = r3s_wstatus();
    if st != 0 {
        nd_fail(4, st, 0, 0, 0);
    }
    if ndb_rstat(2) != 0 {
        nd_fail(14, ndb_rstat(2), 0, 0, 0);
    }
    let removed = ndb_rstat(0);
    let deferred = ndb_rstat(1);
    // a restart: the checkpoint, then the WAL up to rr
    nd_enc(bufaddr(nd_r32), ck);
    let lr = ndbc_load(1, 1, ck, bufaddr(nd_r32), 0);
    if lr != 0 {
        put('l'); put('o'); put('a'); put('d'); put(' '); put_num(lr); put(10);
        flush();
        exit(6);
    }
    let upto = rr;
    if can == 3 {
        upto = wsub(rr, 1);
    }
    ndbw_replay(ndbc_wseq, ndbc_woff, ndbc_wsum, upto);
    if ndb_block() != upto || ndbw_rerr != NdbwRerr.No {
        nd_fail(5, ndb_block(), upto, 0, 0);
    }
    if ndb_live() > ND_LB {
        nd_fail(13, ndb_live(), rr, 0, 0);
    }
    i = 0;
    while i < wmul(wadd(rr, 1), NB) && i < NU fuel 2097152 {
        nd_check(i, NDB_NOW, rr, 6);
        i = i + 1;
    }
    put('n'); put('d'); put('b'); put(' '); put_num(ep); put(' '); put_num(ndb_live()); put(' '); put_num(ndbw_stat(2)); put(' '); put_num(nd_bad); put(10);
    put('r'); put('e'); put('a'); put('p'); put(' ');
    put_num(maxlive); put(' '); put_num(removed); put(' '); put_num(deferred); put(' ');
    put_num(nd_refused); put(' '); put_num(nd_quiet); put(10);
    flush();
    if nd_bad != 0 {
        exit(1);
    }
    return 0;
}
