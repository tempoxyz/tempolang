// snd_part's checks (src-tl/lib/snd_part.tl), over SPT_N pseudo-random
// 20-byte senders (splitmix64 words, the low 4 bytes of the third):
//   1. snd_seed_init draws once: a second call returns the same seed;
//   2. for n = 2, 4 and 8 every shard gets within 2% of SPT_N / n;
//   3. every n in 1..64 gives a shard < n for every sender;
//   4. a pinned seed gives the same shards on a second pass (determinism),
//      and another seed moves some senders (the seed is in the partition);
//   5. senders picked to land on shard 0 of 8 under one seed spread over all
//      8 shards under another (crafted senders do not carry across nodes).
// Prints one summary line; exit 0 iff every check holds.

const SPT_N = 100000;
const SPT_K = 4096;                      // senders kept for the determinism pass

var spt_a: [u8; 20];
var spt_rng: u64;
var spt_bad: u64;
var spt_cnt: [u64; 64];
var spt_keep: [u64; 4096];               // each kept sender's shard of 64 (pass 1)
var spt_crafted: [u64; 12288];           // shard-0 senders (seed A): their rng states

fn spt_next() -> u64 {
    spt_rng = wadd(spt_rng, 0x9E3779B97F4A7C15);
    let z = spt_rng;
    z = wmul(z ^ (z >> 30), 0xBF58476D1CE4E5B9);
    z = wmul(z ^ (z >> 27), 0x94D049BB133111EB);
    return z ^ (z >> 31);
}

// The next sender into spt_a.
fn spt_addr() -> u64 {
    let p = bufaddr(spt_a);
    store64(p, spt_next());
    store64(p + 8, spt_next());
    let w = spt_next();
    let i = 0;
    while i < 4 fuel 4 {
        store8(p + 16 + i, (w >> (8 * i)) & 255);
        i = i + 1;
    }
    return 0;
}

fn spt_fail(what: u64, a: u64, b: u64) -> u64 {
    put('f'); put('a'); put('i'); put('l'); put(' ');
    put_num(what); put(' '); put_num(a); put(' '); put_num(b); put(10);
    spt_bad = wadd(spt_bad, 1);
    return 0;
}

// Check 2 for n shards; the largest deviation from SPT_N / n, per 10,000.
fn spt_uniform(n: u64) -> u64 {
    let i = 0;
    while i < 64 fuel 64 {
        spt_cnt[i] = 0;
        i = i + 1;
    }
    spt_rng = 12345;
    let j = 0;
    while j < SPT_N fuel SPT_N {
        spt_addr();
        let s = snd_part(bufaddr(spt_a), n);
        if s >= n {
            spt_fail(3, n, s);
            return 10000;
        }
        spt_cnt[s] = wadd(spt_cnt[s], 1);
        j = j + 1;
    }
    let want = SPT_N / n;
    let worst = 0;
    let s = 0;
    while s < n fuel 64 {
        let c = spt_cnt[s];
        let d = 0;
        if c > want { d = c - want; } else { d = want - c; }
        if d > SPT_N { d = SPT_N; }
        let pm = d * 10000 / want;
        if pm > worst { worst = pm; }
        if d * 50 > want {                           // more than 2%
            spt_fail(2, n, c);
        }
        s = s + 1;
    }
    return worst;
}

fn main() -> u64 {
    // 1. the drawn seed stays
    let s0 = snd_seed_init();
    if snd_seed_init() != s0 {
        spt_fail(1, 0, 0);
    }
    snd_seed_pin(0x0123456789ABCDEF);
    if snd_seed_init() != 0x0123456789ABCDEF {
        spt_fail(1, 1, 0);
    }
    // 2. uniform within 2%
    let w2 = spt_uniform(2);
    let w4 = spt_uniform(4);
    let w8 = spt_uniform(8);
    // 3. < n for every n in 1..64
    spt_rng = 99;
    let j = 0;
    while j < 20000 fuel 20000 {
        spt_addr();
        let n = 1;
        while n <= 64 fuel 64 {
            let s = snd_part(bufaddr(spt_a), n);
            if s >= n {
                spt_fail(3, n, s);
            }
            n = n + 1;
        }
        j = j + 1;
    }
    // edge senders: all zero and all ones
    let i = 0;
    while i < 20 fuel 20 {
        spt_a[i] = 0;
        i = i + 1;
    }
    if snd_part(bufaddr(spt_a), 64) >= 64 { spt_fail(3, 64, 0); }
    i = 0;
    while i < 20 fuel 20 {
        spt_a[i] = 255;
        i = i + 1;
    }
    if snd_part(bufaddr(spt_a), 64) >= 64 { spt_fail(3, 64, 1); }
    // 4. determinism under a pinned seed; another seed moves some senders
    snd_seed_pin(77);
    spt_rng = 5;
    j = 0;
    while j < SPT_K fuel SPT_K {
        spt_addr();
        spt_keep[j] = snd_part(bufaddr(spt_a), 64);
        j = j + 1;
    }
    snd_seed_pin(78);
    spt_rng = 5;
    let moved = 0;
    j = 0;
    while j < SPT_K fuel SPT_K {
        spt_addr();
        if snd_part(bufaddr(spt_a), 64) != spt_keep[j] { moved = wadd(moved, 1); }
        j = j + 1;
    }
    if moved < SPT_K / 2 {
        spt_fail(4, 1, moved);
    }
    snd_seed_pin(77);
    spt_rng = 5;
    j = 0;
    while j < SPT_K fuel SPT_K {
        spt_addr();
        if snd_part(bufaddr(spt_a), 64) != spt_keep[j] {
            spt_fail(4, 0, j);
        }
        j = j + 1;
    }
    // 5. crafted: senders on shard 0 of 8 under seed A, spread under seed B
    snd_seed_pin(0xA5A5A5A5A5A5A5A5);
    spt_rng = 31337;
    let nc = 0;
    j = 0;
    while j < SPT_N && nc < 12288 fuel SPT_N {
        let st = spt_rng;
        spt_addr();
        if snd_part(bufaddr(spt_a), 8) == 0 {
            spt_crafted[nc] = st;
            nc = wadd(nc, 1);
        }
        j = j + 1;
    }
    snd_seed_pin(0x3C6EF372FE94F82A);
    i = 0;
    while i < 64 fuel 64 {
        spt_cnt[i] = 0;
        i = i + 1;
    }
    j = 0;
    while j < nc && j < 12288 fuel 12288 {
        spt_rng = spt_crafted[j];
        spt_addr();
        let s = snd_part(bufaddr(spt_a), 8);
        if s < 8 { spt_cnt[s] = wadd(spt_cnt[s], 1); }
        j = j + 1;
    }
    let s = 0;
    let cmin = nc;
    let cmax = 0;
    while s < 8 fuel 8 {
        if spt_cnt[s] < cmin { cmin = spt_cnt[s]; }
        if spt_cnt[s] > cmax { cmax = spt_cnt[s]; }
        s = s + 1;
    }
    // each of the 8 shards gets a fair share of them (within 10%)
    if nc > 12288 { nc = 12288; }
    if cmin > nc { cmin = nc; }
    if cmax > nc { cmax = nc; }
    if nc < 10000 || cmin * 8 * 10 < nc * 9 || cmax * 8 * 10 > nc * 11 {
        spt_fail(5, cmin, cmax);
    }
    put('s'); put('n'); put('d'); put('_'); put('p'); put('a'); put('r'); put('t'); put(' ');
    put('w'); put('o'); put('r'); put('s'); put('t'); put('_'); put('b'); put('p'); put(' ');
    put_num(w2); put(' '); put_num(w4); put(' '); put_num(w8);
    put(' '); put('m'); put('o'); put('v'); put('e'); put('d'); put(' '); put_num(moved);
    put(' '); put('c'); put('r'); put('a'); put('f'); put('t'); put('e'); put('d'); put(' '); put_num(nc);
    put(' '); put_num(cmin); put(' '); put_num(cmax);
    put(' '); put('b'); put('a'); put('d'); put(' '); put_num(spt_bad); put(10);
    flush();
    if spt_bad != 0 {
        return 1;
    }
    return 0;
}
