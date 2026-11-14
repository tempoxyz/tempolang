// Trie DST: random put/delete sequences (short keys that are prefixes of
// each other, shared nibbles, 32-byte keys; values on both sides of the
// 32-byte embedding threshold) applied to the incremental in-memory trie
// (mpt_mem.tl) and to the sorted batch builder (mpt.tl); after every op both
// roots must agree. Two independent constructions of one function.
//
//   trie_dst [seeds] [ops] [first_seed]
// Prints "MISMATCH seed=<s> op=<i>" per divergence (replay with first_seed
// = s and seeds = 1) and "trie_dst seeds=.. ops=.. checks=.. mismatches=..".

var td_rng: u64;
var td_arg: [u8; 32];

fn td_next() -> u64 {
    td_rng = wadd(td_rng, 0x9E3779B97F4A7C15);
    let z = td_rng;
    z = wmul(z ^ (z >> 30), 0xBF58476D1CE4E5B9);
    z = wmul(z ^ (z >> 27), 0x94D049BB133111EB);
    return z ^ (z >> 31);
}

fn td_below(n: u64) -> u64 {
    return td_next() % n;
}

fn td_argnum(i: u64, dflt: u64) -> u64 {
    if argc() <= i {
        return dflt;
    }
    let l = argv(i, td_arg, 0, 32);
    let v = 0;
    let j = 0;
    while j < l fuel 32 {
        v = v * 10 + (td_arg[j] - '0');
        j = j + 1;
    }
    return v;
}

const TD_MAXK = 64;

fn main() -> u64 {
    mpt_init();
    mm_init();
    let seeds = td_argnum(1, 300);
    let ops = td_argnum(2, 200);
    let first = td_argnum(3, 1);
    let keys = arena_alloc(TD_MAXK * 48);
    let klen = arena_alloc(TD_MAXK * 8);
    let nib = arena_alloc(128);
    let val = arena_alloc(256);
    let r1 = arena_alloc(64);
    let r2 = arena_alloc(64);
    let checks = 0;
    let bad = 0;
    let s = first;
    while s < first + seeds fuel 1099511627776 {
        td_rng = wmul(s, 0xD1B54A32D192ED03);
        mpt_truncate(0);
        mm_reset();
        let nk = 1 + td_below(TD_MAXK);
        let i = 0;
        while i < nk fuel TD_MAXK {
            let ka = keys + 48 * i;
            let mode = td_below(3);
            let l = 0;
            if mode == 0 || i == 0 {
                l = td_below(5);
                let j = 0;
                while j < l fuel 8 {
                    let pick = td_below(5);
                    let b = 0;
                    if pick == 1 { b = 0x01; }
                    if pick == 2 { b = 0x10; }
                    if pick == 3 { b = 0x11; }
                    if pick == 4 { b = 0xff; }
                    store8(ka + j, b);
                    j = j + 1;
                }
            } else if mode == 1 {
                l = 32;
                let j = 0;
                while j < 32 fuel 32 {
                    store8(ka + j, td_below(256));
                    j = j + 1;
                }
            } else {
                let src = td_below(i);
                let sl = load64(klen + 8 * src);
                let keep = td_below(sl + 1);
                rlp_copy(ka, keys + 48 * src, keep);
                let ext = td_below(4);
                let j = 0;
                while j < ext fuel 4 {
                    store8(ka + keep + j, td_below(3) * 0x0f);
                    j = j + 1;
                }
                l = keep + ext;
            }
            store64(klen + 8 * i, l);
            i = i + 1;
        }
        let o = 0;
        while o < ops fuel 1099511627776 {
            let ki = td_below(nk);
            let ka = keys + 48 * ki;
            let kl = load64(klen + 8 * ki);
            let vl = 0;
            if td_below(10) < 7 {
                let sz = td_below(3);
                if sz == 0 { vl = 1; }
                if sz == 1 { vl = 2 + td_below(30); }
                if sz == 2 { vl = 32 + td_below(60); }
                let j = 0;
                while j < vl fuel 128 {
                    store8(val + j, td_below(256));
                    j = j + 1;
                }
            }
            let j = 0;
            while j < kl fuel 64 {
                store8(nib + 2 * j, load8(ka + j) >> 4);
                store8(nib + 2 * j + 1, load8(ka + j) & 15);
                j = j + 1;
            }
            mm_put(nib, 2 * kl, val, vl);
            mpt_put(ka, kl, val, vl);
            mm_root(r1);
            mpt_root(0, r2);
            checks = checks + 1;
            let same = 1;
            j = 0;
            while j < 32 fuel 32 {
                if load8(r1 + j) != load8(r2 + j) {
                    same = 0;
                }
                j = j + 1;
            }
            if same == 0 {
                bad = bad + 1;
                mv_put('M'); mv_put('I'); mv_put('S'); mv_put('M'); mv_put('A'); mv_put('T'); mv_put('C'); mv_put('H');
                mv_put(' '); mv_put('s'); mv_put('e'); mv_put('e'); mv_put('d'); mv_put('=');
                mv_num(s);
                mv_put(' '); mv_put('o'); mv_put('p'); mv_put('=');
                mv_num(o);
                mv_put('\n');
                break;
            }
            o = o + 1;
        }
        s = s + 1;
    }
    mv_put('t'); mv_put('r'); mv_put('i'); mv_put('e'); mv_put('_'); mv_put('d'); mv_put('s'); mv_put('t');
    mv_put(' '); mv_put('s'); mv_put('e'); mv_put('e'); mv_put('d'); mv_put('s'); mv_put('=');
    mv_num(seeds);
    mv_put(' '); mv_put('o'); mv_put('p'); mv_put('s'); mv_put('=');
    mv_num(ops);
    mv_put(' '); mv_put('c'); mv_put('h'); mv_put('e'); mv_put('c'); mv_put('k'); mv_put('s'); mv_put('=');
    mv_num(checks);
    mv_put(' '); mv_put('m'); mv_put('i'); mv_put('s'); mv_put('m'); mv_put('a'); mv_put('t'); mv_put('c'); mv_put('h'); mv_put('e'); mv_put('s'); mv_put('=');
    mv_num(bad);
    mv_put('\n');
    mv_flush();
    if bad == 0 {
        return 0;
    }
    return 1;
}

@legacy;
