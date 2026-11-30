// r3_cold_bench.tl: the r3 root engine (store/r3.tl) over a real datadir v2
// (store/v3_r3p.tl, disk3's provider) under first-touch writes into big
// tries: the shape of a bloated state's transfers to cold recipients, where
// every write lands in a bucket of v2's (docs/DISK_NODE.md 2) that r3 has
// never revealed.
//
//   r3_cold_bench PATH R BLOCKS COLD HOT PACE SEED FLUSH [CHECK [OFF [OWNERS]]]
//
// PATH a state.v2 an import made (scripts/engine/r3_cold_bench.sh makes one:
// OWNERS owners 0x20c0..00 to ..03, 1 to 4, default 4, with the dump's
// slots). R forked workers (1..16). Each measured block writes COLD slots at
// random new keys of a random owner and HOT slots out of 2,000 fixed keys per owner
// (written once before the measured blocks), spread over PACE ms (0: as fast
// as it can), then closes and waits for the root. FLUSH: writes per worker
// between hash-ahead passes (r3_start's flush_ops; the node's
// TL_D3_R3_FLUSH, 4096). CHECK 1 also stages every write into v2 and checks
// r3's root against v2_root_pending at every block. OFF: the provider's
// v3p_pmode (bit 0: no bucket kept, bit 1: LEAVES answers below the bucket
// depth; 3 is the provider before the kept buckets).
// Prints one line per block and a summary: close-to-root ms (median, p90,
// max), and over the measured blocks per cold write the workers' apply,
// hash-ahead, phase 1 and phase 2 us (r3_wstat), process CPU, hashes and
// reveals, and the live MiB the workers hold (and bytes added per cold write).

var cb_nw: [u8; 8];             // cb_nap's word (always 0)
var cb_arg: [u8; 4096];
var cb_path: [u8; 4096];
var cb_rng: u64;
var cb_addr: [u8; 80];          // the four owners' addresses
var cb_hk: [u8; 128];           // their hashed addresses
var cb_raw: [u8; 32];
var cb_hs: [u8; 32];
var cb_val: [u8; 32];
var cb_root: [u8; 32];
var cb_root2: [u8; 32];
var cb_hot: [u8; 256000];       // 2,000 hot raw slots per owner (32 bytes each, 4 owners)
var cb_lat: [u64; 4096];
var cb_sv: [u64; 16];
var cb_check: u64;
var cb_fail: u64;

const CB_HOT = 2000;

fn cb_now() -> u64 {
    return r3s_now();
}

// A nap of ns nanoseconds: a futex wait on a word nothing wakes.
fn cb_nap(ns: u64) -> u64 {
    if ns >= 1000000000 {
        return 0;
    }
    return r3s_wait(bufaddr(cb_nw), 0, ns);
}

@trusted("the argv intrinsic: at most cap <= 4000 bytes of argument i into the 4096-byte cb_arg; its length") fn cb_argv(i: u64, cap: u64) -> u64 {
    if cap > 4000 {
        return 0;
    }
    return argv(i, cb_arg, 0, cap);
}

fn cb_num(i: u64, d: u64) -> u64 {
    if argc() <= i {
        return d;
    }
    let n = cb_argv(i, 64);
    let v = 0;
    let j = 0;
    while j < n && j < 64 fuel 64 {
        let c = cb_arg[j];
        if c >= '0' && c <= '9' && v < 100000000000 {
            v = v * 10 + c - '0';
        }
        j = j + 1;
    }
    return v;
}

fn cb_r() -> u64 {
    let x = cb_rng;
    x = x ^ (x << 13);
    x = x ^ (x >> 7);
    x = x ^ (x << 17);
    cb_rng = x;
    return x;
}

@span(p, 32) fn cb_rand32(p: u64, lz: u64) -> u64 {
    let i = 0;
    while i < 32 fuel 32 {
        if i < lz {
            pf_w8(p, 32, i, 0);
        } else {
            pf_w8(p, 32, i, cb_r() & 255);
        }
        i = i + 1;
    }
    return 0;
}

@total fn cb_tprint(ns: u64) -> u64 {
    put_num(ns / 1000000);
    put('.');
    let f = (ns / 10000) % 100;
    if f < 10 {
        put('0');
    }
    put_num(f);
    return 0;
}

// n / 100 with two decimals
@total fn cb_c(n: u64) -> u64 {
    put_num(n / 100);
    put('.');
    let f = n % 100;
    if f < 10 {
        put('0');
    }
    put_num(f);
    return 0;
}

@total fn cb_ws(r: u64, k: u64) -> u64 {
    let s = 0;
    let w = 0;
    while w < r && w < 16 fuel 16 {
        s = wadd(s, r3_wstat(w, k));
        w = w + 1;
    }
    return s;
}

var cb_words: [u8; 400] = "r3_cold_bench block=| writes=| root_ms=|r3_cold_bench R=| blocks=| cold=| hot=| pace_ms=| flush=| root_ms_med=| p90=| max=| per_cold_us apply=| ahead=| phase1=| phase2=| cpu=| hashes_cold=| reveals_cold=| live_mib=| live_b_cold=| checked=| fail=|";

@total fn cb_word(k: u64) -> u64 {
    let i = 0;
    let w = 0;
    while i < 400 && w < k fuel 400 {
        if cb_words[i] == '|' {
            w = w + 1;
        }
        i = i + 1;
    }
    while i < 400 && cb_words[i] != '|' fuel 400 {
        put(cb_words[i]);
        i = i + 1;
    }
    return 0;
}

// One slot write: owner o, raw slot at raw, value cb_val; to r3 (hashed)
// and, with CHECK, staged into v2.
@span(raw, 32) fn cb_write(o: u64, raw: u64) -> u64 {
    st_keccak256(raw, 32, bufaddr(cb_hs));
    r3_slot(r3_prod(0), mpt_sl(bufaddr(cb_hk), 128, (o & 3) * 32, 32), bufaddr(cb_hs), bufaddr(cb_val));
    if cb_check == 1 {
        if v2_put_slot(mpt_sl(bufaddr(cb_addr), 80, (o & 3) * 20, 20), raw, bufaddr(cb_val)) != 0 {
            cb_fail = wadd(cb_fail, 1);
        }
    }
    return 0;
}

@span(return, 32) fn cb_hotp(o: u64, h: u64) -> u64 {
    return mpt_sl(bufaddr(cb_hot), 256000, ((o & 3) * CB_HOT + h % CB_HOT) * 32, 32);
}

fn cb_close(k: u64) -> u64 {
    r3_close(r3_prod(0), k);
    if r3_root(k, bufaddr(cb_root)) != 0 {
        cb_fail = wadd(cb_fail, 1);
        return 1;
    }
    if cb_check == 1 {
        if v2_root_pending(bufaddr(cb_root2)) != 0 || v2_eq32(bufaddr(cb_root), bufaddr(cb_root2)) == 0 {
            cb_fail = wadd(cb_fail, 1);
        }
    }
    return 0;
}

fn main() -> u64 {
    if argc() < 2 {
        return 2;
    }
    let pn = cb_argv(1, 4000);
    if pn >= 4096 {
        return 2;
    }
    rlp_copy_from(bufaddr(cb_path), 4096, 0, bufaddr(cb_arg), 4096, 0, pn);
    cb_path[pn] = 0;
    let r = cb_num(2, 4);
    let blocks = cb_num(3, 20);
    let cold = cb_num(4, 2000);
    let hot = cb_num(5, 4000);
    let pace = cb_num(6, 300) % 100000;
    cb_rng = wadd(wmul(cb_num(7, 1), 2654435761), 12345);
    let flush = cb_num(8, 4096);
    cb_check = cb_num(9, 0);
    v3p_pmode = cb_num(10, 0);
    let nown = cb_num(11, 4);
    if nown == 0 || nown > 4 {
        nown = 4;
    }
    if r == 0 || r > 16 {
        r = 4;
    }
    if blocks > 4096 {
        blocks = 4096;
    }
    keccak_use_jit();
    if v2_open(bufaddr(cb_path)) != 0 {
        put_num(3);
        put(10);
        flush();
        return 3;
    }
    let o = 0;
    while o < 4 fuel 4 {
        let a = mpt_sl(bufaddr(cb_addr), 80, o * 20, 20);
        pf_w8(a, 20, 0, 0x20);
        pf_w8(a, 20, 1, 0xc0);
        pf_w8(a, 20, 19, o);
        st_keccak256(a, 20, mpt_sl(bufaddr(cb_hk), 128, o * 32, 32));
        o = o + 1;
    }
    let h = 0;
    while h < 4 * CB_HOT && h < 8000 fuel 8000 {
        cb_rand32(mpt_sl(bufaddr(cb_hot), 256000, h * 32, 32), 0);
        h = h + 1;
    }
    let w = 0;
    while w < 16 fuel 16 {
        v3p_slot[w] = 0;
        w = w + 1;
    }
    if r3_start(r, 0, flush) != 0 {
        return 4;
    }
    // the hot slots first (unmeasured)
    let bn = 0;
    h = 0;
    while h < nown * CB_HOT && h < 8000 fuel 8000 {
        cb_rand32(bufaddr(cb_val), 24);
        cb_write(h / CB_HOT, cb_hotp(h / CB_HOT, h));
        h = h + 1;
    }
    cb_close(bn);
    bn = bn + 1;
    let s0 = 0;
    while s0 < 16 fuel 16 {
        cb_sv[s0] = cb_ws(r, s0);
        s0 = s0 + 1;
    }
    let n = 0;
    while n < blocks && n < 4096 fuel 4096 {
        let te = cb_now();
        let tot = wadd(cold, hot);
        let k = 0;
        let c = 0;
        while k < tot && k < 10000000 fuel 10000000 {
            cb_rand32(bufaddr(cb_val), 24);
            // cold and hot writes interleaved
            if c < cold && (k % 2 == 0 || wsub(k, c) >= hot) {
                let ow = cb_r() % nown;
                cb_rand32(bufaddr(cb_raw), 0);
                cb_write(ow, bufaddr(cb_raw));
                c = c + 1;
            } else {
                let x = cb_r();
                cb_write(x % nown, cb_hotp(x % nown, (x >> 8) % CB_HOT));
            }
            k = k + 1;
            if pace != 0 && k % 256 == 0 && tot > 0 {
                let due = wmul(pace * 1000000 / tot, k);
                let el = wsub(cb_now(), te);
                if el < due {
                    cb_nap(wsub(due, el));
                }
            }
        }
        let tc = cb_now();
        cb_close(bn);
        let lat = wsub(cb_now(), tc);
        cb_lat[n] = lat;
        cb_word(0);
        put_num(bn);
        cb_word(1);
        put_num(tot);
        cb_word(2);
        cb_tprint(lat);
        put(10);
        bn = bn + 1;
        n = n + 1;
    }
    // sorted (insertion sort)
    let i = 1;
    while i < blocks && i < 4096 fuel 4096 {
        let v = cb_lat[i];
        let j = i;
        while j > 0 && j < 4096 && cb_lat[j - 1] > v fuel 4096 {
            cb_lat[j] = cb_lat[j - 1];
            j = j - 1;
        }
        if j < 4096 {
            cb_lat[j] = v;
        }
        i = i + 1;
    }
    let nc = wmul(cold, blocks);
    if nc == 0 {
        nc = 1;
    }
    cb_word(3);
    put_num(r);
    cb_word(4);
    put_num(blocks);
    cb_word(5);
    put_num(cold);
    cb_word(6);
    put_num(hot);
    cb_word(7);
    put_num(pace);
    cb_word(8);
    put_num(flush);
    if blocks > 0 && blocks <= 4096 {
        cb_word(9);
        cb_tprint(cb_lat[blocks / 2]);
        cb_word(10);
        cb_tprint(cb_lat[(blocks * 9) / 10]);
        cb_word(11);
        cb_tprint(cb_lat[blocks - 1]);
    }
    // per cold write (ns / 10: us with two decimals)
    cb_word(12);
    cb_c(wsub(cb_ws(r, 4), cb_sv[4]) / 10 / nc);
    cb_word(13);
    cb_c(wsub(cb_ws(r, 9), cb_sv[9]) / 10 / nc);
    cb_word(14);
    cb_c(wsub(cb_ws(r, 0), cb_sv[0]) / 10 / nc);
    cb_word(15);
    cb_c(wsub(cb_ws(r, 2), cb_sv[2]) / 10 / nc);
    cb_word(16);
    cb_c(wsub(cb_ws(r, 10), cb_sv[10]) / 10 / nc);
    cb_word(17);
    cb_c(wmul(wsub(cb_ws(r, 5), cb_sv[5]), 100) / nc);
    cb_word(18);
    cb_c(wmul(wsub(cb_ws(r, 6), cb_sv[6]), 100) / nc);
    cb_word(19);
    put_num(wmul(cb_ws(r, 7), 128) >> 20);
    cb_word(20);
    put_num(wmul(wsub(cb_ws(r, 7), cb_sv[7]), 128) / nc);
    cb_word(21);
    put_num(cb_check);
    cb_word(22);
    put_num(cb_fail);
    put(10);
    flush();
    r3_stop(r3_prod(0));
    if cb_fail != 0 {
        return 1;
    }
    return 0;
}
