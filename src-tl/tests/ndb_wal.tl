// ndb_wal.tl: the Nonce precompile's database's WAL ring (store/ndb_log.tl)
// at its edges, on a ring of 16 pages (ndbw_config_ring).
//
//   ndb_wal DIR
//
// 1 (full): the live records start at page 8 (a checkpoint's position
// there) and 16 one-page records fill the ring, wrapping to page 0; the
// 17th must be refused (2): the write position is back at the live start. 2 (dropped, then
// a wrap): records 0..7 from page 8 on (record 7 at page 15); a replay to
// record 6's block drops record 7; a new record 7 of two pages does not fit
// at page 15 and goes to page 0; a second replay to the new record 7's block
// must apply all eight records and reach it, never the dropped one left at
// page 15. Prints "ndb_wal full=R1 drop=B,N" (R1 the 17th write's answer, B
// the block the second replay reached, N the records it applied) and exits
// 0 when both hold, else 1.

var nw_path: [u8; 4096];
var nw_k: [u8; 32];
var nw_v: [u8; 32];
var nw_r: [u8; 32];

fn nw_argp() -> u64 {
    let n = sys_argv_raw(1);
    let j = 0;
    while j < n && j < 4000 fuel 4000 {
        nw_path[j] = sys_arg[j];
        j = j + 1;
    }
    nw_path[j] = 0;
    return 0;
}

// One record of block b with ops writes (ops <= 62: one page; 64: two).
fn nw_log(b: u64, ops: u64) -> u64 {
    ndbw_begin();
    let i = 0;
    while i < ops && i < 100 fuel 100 {
        pf_zero(bufaddr(nw_k), 32);
        pf_w64(bufaddr(nw_k), 32, 0, wadd(wmul(b, 1000), i));
        pf_zero(bufaddr(nw_v), 32);
        pf_w64(bufaddr(nw_v), 32, 24, bswap(wadd(b, 1)));
        if ndbw_op(bufaddr(nw_k), bufaddr(nw_v)) != 0 {
            return 9;
        }
        i = i + 1;
    }
    pf_zero(bufaddr(nw_r), 32);
    pf_w64(bufaddr(nw_r), 32, 0, b);
    return ndbw_log(b, b, 0, bufaddr(nw_r));
}

fn main() -> u64 {
    if argc() < 2 {
        exit(2);
    }
    nw_argp();
    ndbw_config_ring(65536);
    if ndb_init() != 0 || ndbw_open(bufaddr(nw_path)) != 0 {
        exit(3);
    }
    // 1: full: the live records from page 8, the ring wrapping to it
    ndbw_at(0, 32768, 0, 32768);
    ndbw_chain(0);
    let i = 0;
    let bad = 0;
    while i < 16 fuel 16 {
        if nw_log(i + 1, 1) != 0 {
            bad = 1;
        }
        i = i + 1;
    }
    let r17 = nw_log(17, 1);
    // 2: dropped, then a wrap
    ndbw_at(100, 32768, 100, 32768);
    ndbw_chain(0);
    i = 0;
    while i < 8 fuel 8 {
        if nw_log(wadd(200, i), 1) != 0 {
            bad = 1;
        }
        i = i + 1;
    }
    if ndb_clear() != 0 {
        exit(4);
    }
    let a1 = ndbw_replay(100, 32768, 0, 206);
    if a1 != 7 {
        bad = 1;
    }
    // the next record: block 300, two pages, past the end: at page 0
    if nw_log(300, 64) != 0 {
        bad = 1;
    }
    if ndb_clear() != 0 {
        exit(4);
    }
    let a2 = ndbw_replay(100, 32768, 0, 300);
    let blk = ndb_block();
    put('n'); put('d'); put('b'); put('_'); put('w'); put('a'); put('l'); put(' ');
    put('f'); put('u'); put('l'); put('l'); put('='); put_num(r17); put(' ');
    put('d'); put('r'); put('o'); put('p'); put('='); put_num(blk); put(','); put_num(a2); put(10);
    flush();
    if bad != 0 || r17 != 2 || blk != 300 || a2 != 8 {
        exit(1);
    }
    return 0;
}
