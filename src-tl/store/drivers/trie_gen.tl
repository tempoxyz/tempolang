// Random trie and state generator for the alloy-trie oracle: writes tests in
// the line protocol of drivers/trie.tl with "R -" roots, for
//   trie_gen | tl-trie | trie
// where oracle/'s tl-trie (alloy-trie's HashBuilder) fills in each root and
// trie.tl (mpt.tl, state_root.tl) checks it. Test kinds, round robin:
//   0 plain trie, one key length per test (1..32 bytes, alloy's Nibbles
//     limit), keys grown from
//     earlier keys so they share long prefixes
//   1 plain trie, mixed key lengths kept prefix-free (HashBuilder has no
//     branch values; the Ethereum vectors cover those)
//   2 secure trie (S), any key lengths, prefixes allowed
//   3 state: accounts (A) with storage (K): zero and repeated slots, a later
//     listing of an address replacing the earlier one
// Values are 1..80 bytes, so nodes fall on both sides of the 32-byte
// embedding threshold; puts overwrite and delete (D) present and absent keys.
//   trie_gen [tests] [seed]    needs lines.tl

var tg_rng: u64;
var tg_arg: [u8; 32];

fn tg_next() -> u64 {
    tg_rng = wadd(tg_rng, 0x9E3779B97F4A7C15);
    let z = tg_rng;
    z = wmul(z ^ (z >> 30), 0xBF58476D1CE4E5B9);
    z = wmul(z ^ (z >> 27), 0x94D049BB133111EB);
    return z ^ (z >> 31);
}

fn tg_below(n: u64) -> u64 {
    return tg_next() % n;
}

fn tg_argnum(i: u64, dflt: u64) -> u64 {
    if argc() <= i {
        return dflt;
    }
    let l = argv(i, tg_arg, 0, 32);
    let v = 0;
    let j = 0;
    while j < l fuel 32 {
        v = v * 10 + (tg_arg[j] - '0');
        j = j + 1;
    }
    return v;
}

const TG_MAXK = 160;
const TG_KW = 48;
var tg_keys: u64;
var tg_klen: u64;
@capacity(TG_MAXK, drop) var tg_nk: u64;
var tg_buf: u64;

// A byte from a small alphabet (so nibbles collide) or any byte.
fn tg_byte() -> u64 {
    let p = tg_below(6);
    if p == 0 { return 0x00; }
    if p == 1 { return 0x01; }
    if p == 2 { return 0x10; }
    if p == 3 { return 0xab; }
    return tg_below(256);
}

fn tg_hex(a: u64, n: u64) -> u64 {
    if n == 0 {
        mv_put('-');
        return 0;
    }
    mv_hexout(a, n);
    return 0;
}

// Random value of 1..80 bytes at tg_buf; returns its length.
fn tg_val() -> u64 {
    let k = tg_below(5);
    let n = 1;
    if k == 0 {
        n = 1;
    } else if k == 1 {
        n = 1 + tg_below(8);
    } else if k == 2 {
        n = 20 + tg_below(16);
    } else {
        n = 1 + tg_below(80);
    }
    let i = 0;
    while i < n fuel 128 {
        store8(tg_buf + i, tg_byte());
        i = i + 1;
    }
    return n;
}

// Key i is a prefix of j or j of i.
fn tg_prefix_rel(a: u64, al: u64, b: u64, bl: u64) -> u64 {
    let m = al;
    if bl < m {
        m = bl;
    }
    let i = 0;
    while i < m fuel 64 {
        if load8(a + i) != load8(b + i) {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

// New key of length l at slot tg_nk, grown from an earlier key's prefix.
fn tg_newkey(l: u64) -> u64 {
    let ka = tg_keys + TG_KW * tg_nk;
    let keep = 0;
    if tg_nk > 0 && tg_below(3) != 0 {
        let src = tg_below(tg_nk);
        keep = tg_below(l + 1);
        if keep > load64(tg_klen + 8 * src) {
            keep = load64(tg_klen + 8 * src);
        }
        let j = 0;
        while j < keep fuel 64 {
            store8(ka + j, load8(tg_keys + TG_KW * src + j));
            j = j + 1;
        }
    }
    let j = keep;
    while j < l fuel 64 {
        store8(ka + j, tg_byte());
        j = j + 1;
    }
    store64(tg_klen + 8 * tg_nk, l);
    return ka;
}

fn tg_kv_ops(kind: u64) -> u64 {
    let fixed = 1 + tg_below(32);
    let ops = 1 + tg_below(120);
    let i = 0;
    while i < ops fuel 1024 {
        let r = tg_below(10);
        let ki = 0;
        if tg_nk == 0 || (r < 6 && tg_nk < TG_MAXK) {
            let l = fixed;
            if kind != 0 {
                l = 1 + tg_below(10);
            }
            let ka = tg_newkey(l);
            let ok = 1;
            if kind == 1 {
                let j = 0;
                while j < tg_nk fuel TG_MAXK {
                    if tg_prefix_rel(ka, l, tg_keys + TG_KW * j, load64(tg_klen + 8 * j)) == 1 {
                        ok = 0;
                    }
                    j = j + 1;
                }
            }
            if ok == 0 {
                i = i + 1;
                continue;
            }
            ki = tg_nk;
            if tg_nk < TG_MAXK {
                tg_nk = tg_nk + 1;
            }
        } else {
            ki = tg_below(tg_nk);
        }
        let ka = tg_keys + TG_KW * ki;
        let kl = load64(tg_klen + 8 * ki);
        if r >= 8 {
            mv_put('D'); mv_put(' ');
            tg_hex(ka, kl);
        } else {
            let vl = tg_val();
            mv_put('P'); mv_put(' ');
            tg_hex(ka, kl);
            mv_put(' ');
            tg_hex(tg_buf, vl);
        }
        mv_put('\n');
        i = i + 1;
    }
    return 0;
}

// A big-endian word of 0..n random bytes (n <= 32), often small or zero.
fn tg_word(n: u64) -> u64 {
    let l = tg_below(n + 1);
    if tg_below(4) == 0 {
        l = 0;
    }
    if l == 0 {
        mv_put('0'); mv_put('x'); mv_put('0');
        return 0;
    }
    let i = 0;
    while i < l fuel 32 {
        store8(tg_buf + i, tg_below(256));
        i = i + 1;
    }
    mv_hexout(tg_buf, l);
    return 0;
}

fn tg_state() -> u64 {
    let na = 1 + tg_below(60);
    let i = 0;
    while i < na fuel 64 {
        // a repeated address now and then: the later listing wins
        let ka = tg_keys + TG_KW * tg_nk;
        if tg_nk > 0 && (tg_nk == TG_MAXK || tg_below(8) == 0) {
            ka = tg_keys + TG_KW * tg_below(tg_nk);
        } else {
            let j = 0;
            while j < 20 fuel 20 {
                store8(ka + j, tg_byte());
                j = j + 1;
            }
            if tg_nk < TG_MAXK {
                tg_nk = tg_nk + 1;
            }
        }
        mv_put('A'); mv_put(' ');
        mv_hexout(ka, 20);
        mv_put(' ');
        tg_word(8);
        mv_put(' ');
        tg_word(32);
        mv_put(' ');
        let cl = 0;
        if tg_below(3) == 0 {
            cl = 1 + tg_below(100);
        }
        let j = 0;
        while j < cl fuel 128 {
            store8(tg_buf + j, tg_below(256));
            j = j + 1;
        }
        tg_hex(tg_buf, cl);
        mv_put('\n');
        let ns = tg_below(30);
        if tg_below(3) == 0 {
            ns = 0;
        }
        j = 0;
        while j < ns fuel 32 {
            mv_put('K'); mv_put(' ');
            if tg_below(4) == 0 {
                // a small slot, so repeats happen
                mv_num(tg_below(4));
            } else {
                tg_word(32);
            }
            mv_put(' ');
            tg_word(32);
            mv_put('\n');
            j = j + 1;
        }
        i = i + 1;
    }
    return 0;
}

fn main() -> u64 {
    let tests = tg_argnum(1, 400);
    let seed = tg_argnum(2, 1);
    tg_keys = arena_alloc(TG_KW * (TG_MAXK + 64));
    tg_klen = arena_alloc(8 * (TG_MAXK + 64));
    tg_buf = arena_alloc(256);
    tg_rng = wmul(seed, 0xD1B54A32D192ED03);
    let t = 0;
    while t < tests fuel 1099511627776 {
        let kind = t % 4;
        tg_nk = 0;
        mv_put('T'); mv_put(' '); mv_put('g');
        mv_num(seed); mv_put('-'); mv_num(t); mv_put('-'); mv_num(kind);
        mv_put('\n');
        if kind == 2 {
            mv_put('S'); mv_put('\n');
        }
        if kind == 3 {
            tg_state();
        } else {
            tg_kv_ops(kind);
        }
        mv_put('R'); mv_put(' '); mv_put('-'); mv_put('\n');
        t = t + 1;
    }
    mv_flush();
    return 0;
}
@legacy;
