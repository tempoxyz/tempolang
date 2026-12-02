// ndb_restart.tl: post-restart execution, checkpoint, forked-reader, and reap
// regression test after an NDB WAL replay (docs/engine/ndb.md).
//
//   ndb_restart DIR
//
// Simulates a restart where Run 1 commits epochs 1..40 (checkpoint at 20, WAL
// records 21..40), Run 2 loads the checkpoint and replays the WAL up to block
// 40, and then Run 2 (whose v3t_epoch starts from 0) commits blocks 41..65 at
// epochs e_new = 1..25:
//   (a) Forked-reader check: ndb_get_at(k, e_new) on untouched WAL-replayed
//       keys (inserted or updated in epochs 21..40) must return their
//       replayed values, never 0 or the stale epoch-0 checkpoint value.
//   (b) Post-restart checkpoint: ndbc_write at block 45 (e_new = 5, gen 2)
//       followed by Run 3 ndbc_load must preserve every WAL-replayed key.
//   (c) Reap liveness: zeroings written at e_new = 1..5 must be reaped once
//       e_new > 5 + NDB_R (by e_new = 25), not frozen behind pre-restart
//       reap-queue timestamps.

const NR_CK = 20;
const NR_R1 = 40;
const NR_R2 = 25;
const NR_PER = 64;

var nr_path: [u8; 4096];
var nr_k: [u8; 32];
var nr_v: [u8; 32];
var nr_o: [u8; 32];
var nr_r: [u8; 32];
var nr_bad: u64;

fn nr_mix(a: u64, b: u64) -> u64 {
    let z = wadd(wmul(a, 0x9E3779B97F4A7C15), wmul(b, 0xBF58476D1CE4E5B9));
    z = wmul(z ^ (z >> 30), 0xBF58476D1CE4E5B9);
    z = wmul(z ^ (z >> 27), 0x94D049BB133111EB);
    return z ^ (z >> 31);
}

@span(p, 32) fn nr_key(p: u64, grp: u64, id: u64) -> u64 {
    pf_w64(p, 32, 0, nr_mix(grp, id));
    pf_w64(p, 32, 8, nr_mix(id, wadd(grp, 17)));
    pf_w64(p, 32, 16, grp);
    pf_w64(p, 32, 24, id);
    return 0;
}

@span(p, 32) fn nr_val(p: u64, v: u64) -> u64 {
    pf_zero(p, 32);
    if v != 0 {
        pf_w64(p, 32, 24, v);
        pf_w64(p, 32, 16, nr_mix(v, 3));
    }
    return 0;
}

fn nr_fail(tag: u64, a: u64, b: u64, c: u64) -> u64 {
    if nr_bad < 16 {
        put('F'); put('A'); put('I'); put('L'); put(' ');
        put_num(tag); put(' '); put_num(a); put(' ');
        put_num(b); put(' '); put_num(c); put(10);
    }
    nr_bad = wadd(nr_bad, 1);
    return 0;
}

fn nr_put_log(grp: u64, id: u64, v: u64, ep: u64) -> u64 {
    nr_key(bufaddr(nr_k), grp, id);
    nr_val(bufaddr(nr_v), v);
    if ndb_put(bufaddr(nr_k), bufaddr(nr_v), ep) != 0 {
        exit(10);
    }
    if ndbw_op(bufaddr(nr_k), bufaddr(nr_v)) != 0 {
        exit(11);
    }
    return 0;
}

fn nr_expect(grp: u64, id: u64, exp: u64, qep: u64, tag: u64) -> u64 {
    nr_key(bufaddr(nr_k), grp, id);
    nr_val(bufaddr(nr_v), exp);
    let r = ndb_get_at(bufaddr(nr_k), qep, bufaddr(nr_o));
    if r >= 2 {
        return nr_fail(tag, grp, id, r);
    }
    if pf_cmp(bufaddr(nr_o), bufaddr(nr_v)) != 1 {
        return nr_fail(tag, grp, id, pf_r64(bufaddr(nr_o), 32, 24));
    }
    return 0;
}

fn main() -> u64 {
    if argc() < 2 {
        put('u'); put('s'); put('a'); put('g'); put('e'); put(10);
        flush();
        exit(2);
    }
    let n = sys_argv_raw(1);
    let j = 0;
    while j < n && j < 4000 fuel 4000 {
        nr_path[j] = sys_arg[j];
        j = j + 1;
    }
    nr_path[j] = 0;
    if ndb_init() != 0 || ndbw_open(bufaddr(nr_path)) != 0 || ndbf_open(bufaddr(nr_path), 1) != 0 || ndbf_open(bufaddr(nr_path), 2) != 0 {
        exit(3);
    }
    ndbw_at(0, 0, 0, 0);

    let e = 1;
    let ck_seq = 0;
    let ck_off = 0;
    let ck_sum = 0;
    while e <= NR_R1 fuel 64 {
        ndbw_begin();
        if e <= NR_CK {
            let i = 0;
            while i < NR_PER fuel 64 {
                nr_put_log(1, wadd(wmul(wsub(e, 1), NR_PER), i), wadd(1000, e), e);
                i = i + 1;
            }
        } else {
            let idx = wsub(e, wadd(NR_CK, 1));
            let i = 0;
            while i < NR_PER fuel 64 {
                nr_put_log(1, wadd(wmul(idx, NR_PER), i), wadd(5000, e), e);
                nr_put_log(2, wadd(wmul(idx, NR_PER), i), wadd(9000, e), e);
                i = i + 1;
            }
            if e >= 25 && e < 30 {
                let z0 = 0;
                while z0 < 16 fuel 16 {
                    nr_put_log(3, wadd(wmul(wsub(e, 25), 16), z0), 777, e);
                    z0 = z0 + 1;
                }
            }
            if e >= 30 {
                let z1 = 0;
                while z1 < 8 fuel 8 {
                    nr_put_log(3, wadd(wmul(wsub(e, 30), 8), z1), 0, e);
                    z1 = z1 + 1;
                }
            }
        }
        nr_val(bufaddr(nr_r), e);
        if ndbw_log(e, e, 0, bufaddr(nr_r)) != 0 {
            exit(4);
        }
        ndb_publish(e, e, bufaddr(nr_r));
        if ndb_reap(e) != 0 {
            exit(5);
        }
        if e == NR_CK {
            ck_seq = ndbw_stat(0);
            ck_off = ndbw_stat(1);
            ck_sum = ndbw_stat(3);
            if ndbc_write(1, 1, NR_CK, NR_CK, bufaddr(nr_r), ck_seq, ck_off, ck_sum) != 0 {
                exit(6);
            }
        }
        e = e + 1;
    }

    nr_val(bufaddr(nr_r), NR_CK);
    if ndbc_load(1, 1, NR_CK, bufaddr(nr_r), 0) != 0 {
        exit(7);
    }
    ndbw_replay(ndbc_wseq, ndbc_woff, ndbc_wsum, NR_R1);
    if ndb_block() != NR_R1 || ndbw_rerr != NdbwRerr.No {
        exit(8);
    }

    nr_expect(1, 0, 5021, NDB_NOW, 100);
    nr_expect(2, 0, 9021, NDB_NOW, 101);
    let rm_before = ndb_rstat(0);

    // Run 2's record-table epochs restart at 1: the table's go on past the
    // replayed WAL's (state_disk3_ndb.tl's d3n_eoff), since the table's
    // epochs never go back
    let eo = wadd(ndb_epoch(), 1);

    let ck2_blk = 0;
    let e2 = 1;
    while e2 <= NR_R2 fuel 64 {
        let blk = wadd(NR_R1, e2);
        ndbw_begin();
        if e2 == 1 {
            let i = 0;
            while i < 64 fuel 64 {
                nr_put_log(4, i, 42, wadd(e2, eo));
                i = i + 1;
            }
        } else if e2 == 2 {
            let i = 0;
            while i < 64 fuel 64 {
                nr_put_log(4, i, 0, wadd(e2, eo));
                i = i + 1;
            }
        } else {
            nr_put_log(5, e2, wadd(8000, e2), wadd(e2, eo));
        }
        nr_val(bufaddr(nr_r), blk);
        if ndbw_log(blk, wadd(e2, eo), 0, bufaddr(nr_r)) != 0 {
            exit(12);
        }
        if ndb_publish(wadd(e2, eo), blk, bufaddr(nr_r)) != 0 {
            exit(14);
        }
        if ndb_reap(wadd(e2, eo)) != 0 {
            exit(13);
        }

        if e2 == 5 {
            nr_expect(1, 0, 5021, wadd(e2, eo), 201);
            nr_expect(1, wmul(19, NR_PER), 5040, wadd(e2, eo), 202);
            nr_expect(2, 0, 9021, wadd(e2, eo), 203);
            nr_expect(2, wmul(19, NR_PER), 9040, wadd(e2, eo), 204);
            ck2_blk = blk;
            if ndbc_write(2, 2, ck2_blk, wadd(e2, eo), bufaddr(nr_r), ndbw_stat(0), ndbw_stat(1), ndbw_stat(3)) != 0 {
                nr_fail(300, ck2_blk, e2, 0);
            }
        }
        e2 = e2 + 1;
    }

    let rm_after = ndb_rstat(0);
    if wsub(rm_after, rm_before) < 64 {
        nr_fail(400, rm_before, rm_after, ndb_rstat(3));
    }

    nr_val(bufaddr(nr_r), ck2_blk);
    let lr2 = ndbc_load(2, 2, ck2_blk, bufaddr(nr_r), 0);
    if lr2 != 0 {
        nr_fail(301, lr2, ck2_blk, 0);
    } else {
        nr_expect(1, 0, 5021, NDB_NOW, 302);
        nr_expect(1, wmul(19, NR_PER), 5040, NDB_NOW, 303);
        nr_expect(2, 0, 9021, NDB_NOW, 304);
        nr_expect(2, wmul(19, NR_PER), 9040, NDB_NOW, 305);
        nr_expect(5, 5, 8005, NDB_NOW, 306);
    }

    put('n'); put('d'); put('b'); put('_'); put('r'); put('e'); put('s'); put('t'); put('a'); put('r'); put('t');
    put(' '); put('b'); put('a'); put('d'); put('='); put_num(nr_bad);
    put(' '); put('r'); put('m'); put('='); put_num(wsub(rm_after, rm_before)); put(10);
    flush();
    if nr_bad != 0 {
        exit(1);
    }
    return 0;
}
