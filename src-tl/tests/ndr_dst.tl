// ndr_dst.tl: the NDB root worker (src-tl/tests/ndb_root.tl) against a reference
// root of the same key/value set computed from scratch in this process by
// store/mpt.tl's sorted builder (an independent construction: mpt_mem
// never runs here), every block.
//
//   ndr_dst SEED N BLOCKS FLUSH CAN OPS MODE NIB
//
// The workers are TL_NDB_W's (src-tl/tests/ndb_root.tl ndr_init). NIB shapes the
// keys' first byte: under 256 every key's first byte is NIB (one first
// nibble, one second: its subtrie's root a leaf or an extension), 256 + x
// every key's first nibble x (its root a leaf or a branch), 300 every
// key's first nibble 3 or 12; anything else (the default) leaves keys as
// they are.
//
// MODE 0 (check): a base of N slots (about 1 in 16 an empty cell the seam
// skips) given through the seam ndb_base_at, then BLOCKS blocks of OPS
// random writes each: overwrites, new slots, deletes, same-value writes,
// deletes of slots never written, values of 1..32 bytes; one block (the
// middle one) starts with a wipe. FLUSH is the hash-ahead interval
// (ndr_config; 0 hashes at closes only), CAN 1 the canary (every 7th root
// a bit off: it must fail, exit 1). Roots are read at once (odd SEED) or
// one block behind; one block's root is read by a forked child too; after
// more than 64 closes the first must answer NdrErr.Old; the worker's leaf
// count must equal the model's; then a second worker over an empty base
// gives the empty root and, one of its workers (SEED % W) killed, answers
// NdrErr.Dead instead of hanging.
// One line "ndr_dst ... bad=0 ..." and exit 0 when all hold.
//
// The generated keccak (crypto/hash_jit.tl, as the node runs) in MODE 1
// and 3 and at even seeds.
//
// MODE 1 (measure): no reference; per block OPS writes over the base
// (half overwrites, a quarter new slots, a quarter deletes, values of 1..8
// bytes), then (MODE 1) the ring drained before the close or (MODE 3) the
// close at once; prints the base build, the close-to-root latency
// (median, mean, max), the workers' CPU and apply time per write (summed
// over the workers; puts= the writes sent), hashing per close (summed),
// worker 0's memory and the workers' pools.

const D_MAXID = 8388608;
var d_v: [u64; 8388608];           // per slot id: its value word (0: absent)
var d_seed: u64;
var d_rng: u64;
var d_nid: u64;                    // ids made so far
var d_nbase: u64;
var d_mode: u64;
var d_nib: u64;                    // NIB (above)
var d_np: u64;                     // writes sent
var d_key: [u8; 32];
var d_val: [u8; 32];
var d_rlp: [u8; 64];
var d_exp: [u8; 2048];             // expected roots by bn % 64
var d_got: [u8; 32];
var d_ref: [u8; 32];
var d_arg: [u8; 64];
var d_lat: [u64; 4096];
var d_path: [u8; 4096];
var d_st: [u8; 8192];
var d_labs: [u8; 512] = "ndr_dst seed=| n=| blocks=| flush=| can=| ops=| roots=| bad=| base=| child=| old=| leaves=| model=| dead=| first_bad=| mode=| base_ms=| lat_med_us=| lat_mean_us=| lat_max_us=| cpu_ns_put=| apply_ns_put=| hclose_us=| ahead_us_blk=| rss_kb=| hwm_kb=| pool_mb=| pfull=| live=| empty=| restart=| base_cpu_ms=| skipped=| w=| nib=| puts=|";

@trusted("the argv intrinsic: at most 60 bytes of argument i into the 64-byte d_arg; its length") fn d_argv(i: u64) -> u64 {
    return argv(i, d_arg, 0, 60);
}

fn d_num(i: u64, def: u64) -> u64 {
    if argc() <= i {
        return def;
    }
    let n = d_argv(i);
    let v = 0;
    let j = 0;
    while j < n && j < 60 fuel 60 {
        let c = d_arg[j];
        if c >= '0' && c <= '9' && v < 100000000000 {
            v = v * 10 + c - '0';
        }
        j = j + 1;
    }
    return v;
}

// Label i of d_labs.
fn d_lab(i: u64) -> u64 {
    let k = 0;
    let j = 0;
    while j < 512 fuel 512 {
        let c = d_labs[j];
        if c == '|' {
            k = k + 1;
            if k > i {
                return 0;
            }
        } else if k == i {
            put(c);
        }
        j = j + 1;
    }
    return 0;
}

fn d_kv(i: u64, v: u64) -> u64 {
    d_lab(i);
    put_num(v);
    return 0;
}

@total fn d_mix(x: u64) -> u64 {
    let z = wadd(x, 0x9E3779B97F4A7C15);
    z = wmul(z ^ (z >> 30), 0xBF58476D1CE4E5B9);
    z = wmul(z ^ (z >> 27), 0x94D049BB133111EB);
    return z ^ (z >> 31);
}

@total fn d_r() -> u64 {
    d_rng = d_mix(d_rng);
    return d_rng;
}

// Slot id's hashed key into d_key.
fn d_mkkey(id: u64) -> u64 {
    let j = 0;
    while j < 4 fuel 4 {
        pf_w64(bufaddr(d_key), 32, 8 * j, d_mix(wadd(wmul(d_seed, 0x100000001B3), wadd(wmul(id, 4), j))));
        j = j + 1;
    }
    if d_nib < 256 {
        d_key[0] = d_nib;
    } else if d_nib < 272 {
        d_key[0] = ((d_nib - 256) << 4) | (d_key[0] & 15);
    } else if d_nib == 300 {
        let x = 0x30;
        if (d_key[1] & 1) == 1 {
            x = 0xc0;
        }
        d_key[0] = x | (d_key[0] & 15);
    }
    return 0;
}

// The 32-byte big-endian value of value word v into d_val: its last L
// bytes (L = 1 + the top five bits of v) from v's expansion, the first of
// them nonzero; 0 all zero.
fn d_mkval(v: u64) -> u64 {
    pf_zero(bufaddr(d_val), 32);
    if v == 0 {
        return 0;
    }
    let l = 1 + ((v >> 59) & 31);
    let i = 32 - l;
    let x = v;
    while i < 32 fuel 32 {
        x = d_mix(x);
        let b = x & 255;
        if i == 32 - l && b == 0 {
            b = 1;
        }
        d_val[i] = b;
        i = i + 1;
    }
    return 0;
}

// A random nonzero value word: any length (MODE 0) or 1..8 bytes (MODE 1).
fn d_newv() -> u64 {
    let v = d_r();
    if d_mode != 0 {
        v = v & 0x07FFFFFFFFFFFFFF;
    }
    if v == 0 {
        v = 1;
    }
    return v;
}

// The base seam (src-tl/tests/ndb_root.tl ndr_start): slot i of the base.
@span(hs_out32, 32, val_out32, 32) fn ndb_base_at(i: u64, hs_out32: u64, val_out32: u64) -> u64 {
    if i >= d_nbase || i >= D_MAXID {
        return 0;
    }
    let v = d_v[i];
    if v == 0 {
        return 0;
    }
    d_mkkey(i);
    d_mkval(v);
    let j = 0;
    while j < 4 fuel 4 {
        store64(hs_out32 + 8 * j, pf_r64(bufaddr(d_key), 32, 8 * j));
        store64(val_out32 + 8 * j, pf_r64(bufaddr(d_val), 32, 8 * j));
        j = j + 1;
    }
    return 1;
}

// A write of value word v to slot id, to the worker and the model.
fn d_put(id: u64, v: u64) -> u64 {
    if id >= D_MAXID {
        return 1;
    }
    d_mkkey(id);
    d_mkval(v);
    d_v[id] = v;
    d_np = wadd(d_np, 1);
    if ndr_put(bufaddr(d_key), bufaddr(d_val)) != NdrErr.Ok {
        return 1;
    }
    return 0;
}

// The model's root from scratch (store/mpt.tl) into d_ref.
fn d_refroot() -> u64 {
    let m = mpt_mark();
    let id = 0;
    while id < d_nid && id < D_MAXID fuel D_MAXID {
        let v = d_v[id];
        if v != 0 {
            d_mkkey(id);
            d_mkval(v);
            let w = rlp_put_uint_be_s(bufaddr(d_rlp), 64, 0, bufaddr(d_val), 32);
            if w <= 33 {
                mpt_put(bufaddr(d_key), 32, bufaddr(d_rlp), w);
            }
        }
        id = id + 1;
    }
    mpt_root(m, bufaddr(d_ref));
    mpt_truncate(m);
    return 0;
}

@total fn d_live() -> u64 {
    let n = 0;
    let id = 0;
    while id < d_nid && id < D_MAXID fuel D_MAXID {
        if d_v[id] != 0 {
            n = n + 1;
        }
        id = id + 1;
    }
    return n;
}

fn d_same(a: u64, b: u64) -> u64 {
    let j = 0;
    while j < 4 fuel 4 {
        if load64(a + 8 * j) != load64(b + 8 * j) {
            return 0;
        }
        j = j + 1;
    }
    return 1;
}

// The expected root of bn (d_exp) against the worker's.
fn d_check(bn: u64) -> u64 {
    if ndr_root(bn, bufaddr(d_got)) != NdrErr.Ok {
        return 2;
    }
    let x = mpt_sl(bufaddr(d_exp), 2048, 32 * (bn & 63), 32);
    if d_same(x, bufaddr(d_got)) == 1 {
        return 0;
    }
    return 1;
}

fn d_setexp(bn: u64) -> u64 {
    let x = mpt_sl(bufaddr(d_exp), 2048, 32 * (bn & 63), 32);
    let j = 0;
    while j < 4 fuel 4 {
        store64(x + 8 * j, pf_r64(bufaddr(d_ref), 32, 8 * j));
        j = j + 1;
    }
    return 0;
}

// One block's random writes (MODE 0's mix, or MODE 1's).
fn d_ops(ops: u64) -> u64 {
    let k = 0;
    while k < ops fuel 100000000 {
        let r = d_r() % 100;
        let e = 0;
        if d_mode != 0 {
            if r < 50 && d_nid > 0 {
                e = d_put(d_r() % d_nid, d_newv());
            } else if r < 75 {
                d_nid = wadd(d_nid, 1);
                e = d_put(wsub(d_nid, 1), d_newv());
            } else if d_nid > 0 {
                e = d_put(d_r() % d_nid, 0);
            }
        } else if r < 35 && d_nid > 0 {
            e = d_put(d_r() % d_nid, d_newv());
        } else if r < 55 {
            d_nid = wadd(d_nid, 1);
            e = d_put(wsub(d_nid, 1), d_newv());
        } else if r < 75 && d_nid > 0 {
            e = d_put(d_r() % d_nid, 0);
        } else if r < 85 && d_nid > 0 {
            let id = d_r() % d_nid;
            if id < D_MAXID {
                e = d_put(id, d_v[id]);
            }
        } else {
            d_nid = wadd(d_nid, 1);
            e = d_put(wsub(d_nid, 1), 0);
        }
        if e != 0 {
            return e;
        }
        k = k + 1;
    }
    return 0;
}

// A field of /proc/PID/status in kB: f 0 VmRSS, 1 VmHWM.
var d_dig: [u8; 32];
fn d_status(pid: u64, f: u64) -> u64 {
    let p = bufaddr(d_path);
    pf_zero(p, 64);
    d_path[0] = '/';
    d_path[1] = 'p';
    d_path[2] = 'r';
    d_path[3] = 'o';
    d_path[4] = 'c';
    d_path[5] = '/';
    // the pid's digits, least significant first, then copied in order
    let nd = 0;
    let x = pid;
    while nd < 20 fuel 20 {
        d_dig[nd] = '0' + x % 10;
        x = x / 10;
        nd = nd + 1;
        if x == 0 {
            break;
        }
    }
    let i = 6;
    let k = 0;
    while k < nd && k < 20 fuel 20 {
        d_path[6 + k] = d_dig[wsub(wsub(nd, 1), k) & 31];
        k = k + 1;
    }
    i = 6 + nd;
    if i > 26 {
        return 0;
    }
    d_path[i] = '/';
    d_path[i + 1] = 's';
    d_path[i + 2] = 't';
    d_path[i + 3] = 'a';
    d_path[i + 4] = 't';
    d_path[i + 5] = 'u';
    d_path[i + 6] = 's';
    d_path[i + 7] = 0;
    let n = sys_read_file(p, bufaddr(d_st), 8192);
    if n > 8000 {
        return 0;
    }
    // "VmRSS:" or "VmHWM:" at a line start, then spaces and the number
    let c3 = 'R';
    let c4 = 'S';
    let c5 = 'S';
    if f == 1 {
        c3 = 'H';
        c4 = 'W';
        c5 = 'M';
    }
    let j = 0;
    while j < n && j < 8000 fuel 8000 {
        if (j == 0 || d_st[j - 1] == 10) && d_st[j] == 'V' && d_st[j + 1] == 'm' && d_st[j + 2] == c3 && d_st[j + 3] == c4 && d_st[j + 4] == c5 && d_st[j + 5] == ':' {
            let v = 0;
            let q = j + 6;
            let t = 0;
            while t < 64 fuel 64 {
                if q >= n || q >= 8100 {
                    return v;
                }
                let c = d_st[q];
                if c >= '0' && c <= '9' {
                    v = wadd(wmul(v, 10), c - '0');
                } else if c != ' ' && c != 9 {
                    return v;
                }
                q = q + 1;
                t = t + 1;
            }
            return v;
        }
        j = j + 1;
    }
    return 0;
}

@total fn d_div(a: u64, b: u64) -> u64 {
    if b == 0 {
        return 0;
    }
    return a / b;
}

fn d_sort(n: u64) -> u64 {
    let i = 1;
    while i < n && i < 4096 fuel 4096 {
        let x = d_lat[i];
        let j = i;
        while j > 0 && d_lat[j - 1] > x fuel 4096 {
            d_lat[j] = d_lat[j - 1];
            j = j - 1;
        }
        d_lat[j] = x;
        i = i + 1;
    }
    return 0;
}

// The base: N slots, about 1 in 16 an empty cell.
fn d_base(n: u64) -> u64 {
    d_nbase = n;
    d_nid = n;
    let i = 0;
    while i < n && i < D_MAXID fuel D_MAXID {
        let v = d_newv();
        if d_mode == 0 && d_r() % 16 == 5 {
            v = 0;
        }
        d_v[i] = v;
        i = i + 1;
    }
    return 0;
}

fn d_measure(n: u64, blocks: u64, ops: u64) -> u64 {
    if blocks == 0 || blocks > 4096 {
        exit(2);
    }
    d_base(n);
    let src = 0;
    if ndr_start(src, n) != NdrErr.Ok {
        exit(3);
    }
    if ndr_base_root(bufaddr(d_got)) != NdrErr.Ok {
        exit(4);
    }
    let pid = ndr_pid();
    let skipped = fks_n();
    let np0 = d_np;
    let c0 = ndr_stat(NdrStat.Cpu);
    let a0 = ndr_stat(NdrStat.Apply);
    let bn = 100;
    let b = 0;
    let sum = 0;
    while b < blocks && b < 4096 fuel 4096 {
        if d_ops(ops) != 0 {
            exit(5);
        }
        if d_mode == 1 {
            let w = 0;
            while ndr_backlog() != 0 && w < 18446744073709551615 fuel 18446744073709551615 {
                xo_pause();
                w = w + 1;
                if (w & 65535) == 0 && ndr_fail() != NdrErr.Ok {
                    exit(9);
                }
            }
        }
        let t0 = r3s_now();
        if ndr_close(bn) != NdrErr.Ok {
            exit(6);
        }
        if ndr_root(bn, bufaddr(d_got)) != NdrErr.Ok {
            exit(7);
        }
        let lat = wsub(r3s_now(), t0);
        d_lat[b] = lat;
        sum = wadd(sum, lat);
        bn = bn + 1;
        b = b + 1;
    }
    let rss = d_status(pid, 0);
    let hwm = d_status(pid, 1);
    let live = d_live();
    if ndr_stop() != NdrErr.Ok {
        exit(8);
    }
    let puts = wsub(d_np, np0);
    if puts == 0 {
        puts = 1;
    }
    d_sort(blocks);
    d_kv(0, d_seed);
    d_kv(15, d_mode);
    d_kv(1, n);
    d_kv(2, blocks);
    d_kv(5, ops);
    d_kv(3, ndr_flush);
    d_kv(16, ndr_stat(NdrStat.BaseMs));
    d_kv(31, c0 / 1000000);
    d_kv(32, skipped);
    d_kv(17, d_lat[(blocks / 2) & 4095] / 1000);
    d_kv(18, d_div(sum, blocks) / 1000);
    d_kv(19, d_lat[(blocks - 1) & 4095] / 1000);
    d_kv(20, wsub(ndr_stat(NdrStat.Cpu), c0) / puts);
    d_kv(21, wsub(ndr_stat(NdrStat.Apply), a0) / puts);
    d_kv(22, d_div(ndr_stat(NdrStat.HClose), blocks) / 1000);
    d_kv(23, d_div(ndr_stat(NdrStat.Ahead), blocks) / 1000);
    d_kv(24, rss);
    d_kv(25, hwm);
    d_kv(26, ndr_stat(NdrStat.Pool) / 1048576);
    d_kv(27, ndr_stat(NdrStat.PFull));
    d_kv(28, live);
    d_kv(11, ndr_stat(NdrStat.Leaves));
    d_kv(33, ndr_stat(NdrStat.Workers));
    d_kv(35, puts);
    put(10);
    flush();
    return 0;
}


// MODE 4: spill (> NDR_RN = 65536 writes in one block), wipe-in-spill, and
// restart-after-spill-kill (a relay killed while records are spilled must not
// leak those spilled records into a restarted empty relay).
fn d_spill(ops: u64) -> u64 {
    let nops = ops;
    if nops < 65600 {
        nops = 70000;
    }
    if nops > 200000 {
        nops = 200000;
    }
    mpt_init();
    d_nid = 0;
    d_nbase = 0;
    d_np = 0;
    let bad = 0;
    let part_a = 1;
    let spill_clean = 0;

    // Part A: >65536 writes in block 1000, then >65536 writes with a wipe at
    // write 67000 in block 1001, each checked against store/mpt.tl from scratch.
    if ndr_start(0, 0) != NdrErr.Ok {
        exit(3);
    }
    let m0 = mpt_mark();
    mpt_root(m0, bufaddr(d_ref));
    mpt_truncate(m0);
    if ndr_base_root(bufaddr(d_got)) != NdrErr.Ok {
        part_a = 0;
        bad = bad + 1;
    } else if d_same(bufaddr(d_got), bufaddr(d_ref)) != 1 {
        part_a = 0;
        bad = bad + 1;
    }
    d_nid = 2048;
    let k = 0;
    while k < nops fuel 200000 {
        let id = k & 2047;
        let v = d_r();
        if v == 0 {
            v = 1;
        }
        if (k & 7) == 0 {
            v = 0;
        }
        if d_put(id, v) != 0 {
            exit(5);
        }
        k = k + 1;
    }
    if ndr_close(1000) != NdrErr.Ok {
        exit(6);
    }
    d_refroot();
    d_setexp(1000);
    if d_check(1000) != 0 {
        part_a = 0;
        bad = bad + 1;
    }
    k = 0;
    while k < nops fuel 200000 {
        if k == 67000 {
            if ndr_wipe() != NdrErr.Ok {
                exit(5);
            }
            let z = 0;
            while z < d_nid && z < D_MAXID fuel D_MAXID {
                d_v[z] = 0;
                z = z + 1;
            }
        }
        let id = k & 2047;
        let v = d_r();
        if v == 0 {
            v = 1;
        }
        if d_put(id, v) != 0 {
            exit(5);
        }
        k = k + 1;
    }
    if ndr_close(1001) != NdrErr.Ok {
        exit(6);
    }
    d_refroot();
    d_setexp(1001);
    if d_check(1001) != 0 {
        part_a = 0;
        bad = bad + 1;
    }
    if ndr_stop() != NdrErr.Ok {
        exit(8);
    }

    // Part B: kill relay, fill ring (65536) + spill 164 writes while dead,
    // stop, restart on empty base, close block 6000 with zero writes: root
    // must be the empty trie root (no stale spilled writes leaked).
    let z2 = 0;
    while z2 < d_nid && z2 < D_MAXID fuel D_MAXID {
        d_v[z2] = 0;
        z2 = z2 + 1;
    }
    d_nid = 0;
    if ndr_start(0, 0) != NdrErr.Ok {
        exit(3);
    }
    let m1 = mpt_mark();
    mpt_root(m1, bufaddr(d_ref));
    mpt_truncate(m1);
    if ndr_base_root(bufaddr(d_got)) != NdrErr.Ok {
        exit(4);
    }
    let pid = ndr_wpid(0);
    r3s_kill(pid, 9);
    let wt = 0;
    while wt < 200000 fuel 200000 {
        xo_pause();
        wt = wt + 1;
    }
    let sp = 0;
    while sp < 65700 fuel 70000 {
        d_mkkey(sp & 1023);
        d_mkval(wadd(sp, 1));
        if ndr_put(bufaddr(d_key), bufaddr(d_val)) != NdrErr.Ok {
            break;
        }
        sp = sp + 1;
    }
    if ndr_stop() != NdrErr.Ok {
        exit(8);
    }
    if ndr_start(0, 0) != NdrErr.Ok {
        exit(9);
    }
    let base2 = 0;
    if ndr_base_root(bufaddr(d_got)) != NdrErr.Ok {
        base2 = 0;
    } else if d_same(bufaddr(d_got), bufaddr(d_ref)) == 1 {
        base2 = 1;
    }
    if ndr_close(6000) != NdrErr.Ok {
        exit(10);
    }
    if ndr_root(6000, bufaddr(d_got)) != NdrErr.Ok {
        exit(11);
    }
    if base2 == 1 && d_same(bufaddr(d_got), bufaddr(d_ref)) == 1 {
        spill_clean = 1;
    } else {
        bad = bad + 1;
    }
    if ndr_stop() != NdrErr.Ok {
        exit(12);
    }
    put(115); put(112); put(105); put(108); put(108); put(32);
    put(112); put(97); put(114); put(116); put(95); put(97); put(61); put_num(part_a);
    put(32); put(112); put(117); put(115); put(104); put(101); put(100); put(61); put_num(sp);
    put(32); put(115); put(112); put(105); put(108); put(108); put(95); put(99); put(108); put(101); put(97); put(110); put(61); put_num(spill_clean);
    put(32); put(98); put(97); put(100); put(61); put_num(bad);
    put(10);
    flush();
    if bad != 0 {
        exit(1);
    }
    return 0;
}

var d_kcan: [u8; 16] = "TL_NDR_CAN=";

fn main() -> u64 {
    d_seed = d_num(1, 1);
    let n = d_num(2, 2000);
    let blocks = d_num(3, 20);
    let fl = d_num(4, 8192);
    let can = d_num(5, 0);
    let ops = d_num(6, 500);
    d_mode = d_num(7, 0);
    d_nib = d_num(8, 1000);
    d_rng = d_mix(d_seed);
    if n > 7000000 || blocks > 4000 || ops > 1000000 {
        exit(2);
    }
    // the generated keccak, as the node runs (crypto/hash_jit.tl): MODE 1
    // and 3, and MODE 0 at even seeds (odd ones keep the tl0 code)
    if d_mode != 0 || (d_seed & 1) == 0 {
        hash_use_jit();
    }
    if ndr_init() != NdrErr.Ok {
        exit(2);
    }
    // TL_NDR_CAN=1 (the root engine leaves it to its tests: the driver)
    let ne = xo_environ(bufaddr(ndr_env), NDR_ENVB);
    if (ndr_envv(bufaddr(d_kcan), 11, ne, 0) & 1) == 1 {
        ndr_can = 1;
    }
    // the environment's knobs win when set (TL_NDR_FLUSH, TL_NDR_CAN);
    // else the arguments
    if argc() > 4 {
        ndr_config(fl, can | ndr_can);
    }
    if d_mode == 4 {
        return d_spill(ops);
    }
    if d_mode != 0 {
        return d_measure(n, blocks, ops);
    }
    mpt_init();
    d_base(n);
    let bad = 0;
    let fbad = 0;
    // the base root
    d_refroot();
    let src = 0;
    if ndr_start(src, n) != NdrErr.Ok {
        exit(3);
    }
    // the fork left mpt.tl's large mappings (mpt_init's) out of the worker
    let skipped = fks_n();
    let baseok = 0;
    if ndr_base_root(bufaddr(d_got)) != NdrErr.Ok {
        baseok = 0;
    } else if d_same(bufaddr(d_got), bufaddr(d_ref)) == 1 {
        baseok = 1;
    }
    if baseok == 0 {
        bad = bad + 1;
    }
    let lag = 1 - (d_seed & 1);
    let bn0 = 1000;
    let bn = bn0;
    let roots = 0;
    let child = 0;
    let b = 0;
    while b < blocks fuel 4096 {
        if b == blocks / 2 {
            if ndr_wipe() != NdrErr.Ok {
                exit(5);
            }
            let id = 0;
            while id < d_nid && id < D_MAXID fuel D_MAXID {
                d_v[id] = 0;
                id = id + 1;
            }
        }
        if d_ops(ops) != 0 {
            exit(5);
        }
        if ndr_close(bn) != NdrErr.Ok {
            exit(6);
        }
        d_refroot();
        d_setexp(bn);
        if b == 3 {
            // a forked child reads the root too
            let pid = r3s_fork();
            if pid == 0 {
                let c = d_check(bn);
                exit(c);
            }
            r3s_reap(pid, 0);
            if r3s_wstatus() == 0 {
                child = 1;
            } else {
                bad = bad + 1;
            }
        }
        if lag == 0 {
            let c = d_check(bn);
            roots = roots + 1;
            if c != 0 {
                if bad == 0 {
                    fbad = bn - bn0 + 1;
                }
                bad = bad + 1;
            }
        } else if b > 0 {
            let c = d_check(bn - 1);
            roots = roots + 1;
            if c != 0 {
                if bad == 0 {
                    fbad = bn - bn0;
                }
                bad = bad + 1;
            }
        }
        bn = bn + 1;
        b = b + 1;
    }
    if lag == 1 && blocks > 0 {
        let c = d_check(bn - 1);
        roots = roots + 1;
        if c != 0 {
            if bad == 0 {
                fbad = bn - bn0;
            }
            bad = bad + 1;
        }
    }
    // more than 64 closes: the first entry holds a later root
    let old = 2;
    if blocks > 64 {
        old = 0;
        if ndr_root(bn0, bufaddr(d_got)) == NdrErr.Old {
            old = 1;
        } else {
            bad = bad + 1;
        }
    }
    if ndr_stop() != NdrErr.Ok {
        exit(8);
    }
    let leaves = ndr_stat(NdrStat.Leaves);
    let live = d_live();
    // all ones: an engine that does not count its leaves (store/ndb_r3.tl)
    if leaves != live && leaves != 18446744073709551615 {
        bad = bad + 1;
    }
    // a second worker over an empty base: the empty root, then killed
    d_nbase = 0;
    let restart = 0;
    let empty = 0;
    let dead = 0;
    if ndr_start(0, 0) == NdrErr.Ok {
        restart = 1;
        let m = mpt_mark();
        mpt_root(m, bufaddr(d_ref));
        if ndr_base_root(bufaddr(d_got)) != NdrErr.Ok {
            empty = 0;
        } else if d_same(bufaddr(d_got), bufaddr(d_ref)) == 1 {
            empty = 1;
        }
        d_put(0, 5);
        let nw = ndr_stat(NdrStat.Workers);
        if nw == 0 {
            nw = 1;
        }
        r3s_kill(ndr_wpid(d_seed % nw), 9);
        let e1 = ndr_close(5000);
        let e2 = ndr_root(5000, bufaddr(d_got));
        if e2 == NdrErr.Dead && (e1 == NdrErr.Ok || e1 == NdrErr.Dead) {
            dead = 1;
        }
        if ndr_stop() != NdrErr.Ok {
            exit(8);
        }
    } else {
        restart = 0;
    }
    if restart == 0 || empty == 0 || dead == 0 {
        bad = bad + 1;
    }
    d_kv(0, d_seed);
    d_kv(1, n);
    d_kv(2, blocks);
    d_kv(3, ndr_flush);
    d_kv(4, ndr_can);
    d_kv(5, ops);
    d_kv(6, roots);
    d_kv(7, bad);
    d_kv(14, fbad);
    d_kv(8, baseok);
    d_kv(9, child);
    d_kv(10, old);
    d_kv(11, leaves);
    d_kv(12, live);
    d_kv(30, restart);
    d_kv(29, empty);
    d_kv(13, dead);
    d_kv(32, skipped);
    d_kv(33, ndr_stat(NdrStat.Workers));
    d_kv(34, d_nib);
    put(10);
    flush();
    if bad != 0 {
        exit(1);
    }
    return 0;
}
