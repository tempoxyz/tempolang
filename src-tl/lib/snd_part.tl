// snd_part.tl: the sender partition shared by xe's admission shards
// (src-tl/xe/xe_in.tl) and disk3's mempool shards (node/spv.tl): which of n
// shards owns a sender, so a sender's transactions (and its nonce order)
// stay in one shard whichever pipeline admits them
// (docs/engine/admission_shards.md, "Sender partition").
//
// A sender address is already keccak output, so three loads, a xor and one
// multiply spread it; the per-node seed (snd_seed, drawn once from the
// node's rand seam, node/hex.tl nd_random64) keeps an outside sender from
// choosing addresses that all land on one shard. The seed is a plain
// global: snd_seed_init runs in the consensus process before anything
// forks, so every process forked after it (front workers, admission and
// mempool shards) inherits the same seed and the same partition.

var snd_seed: u64;                       // the partition's seed (snd_seed_init)
var snd_seeded: u64;                     // 1 once snd_seed is set

// The node's seed, drawn once (later calls return the same one): call it
// before the forks. 64 bits from getrandom(2) through nd_random64.
@total fn snd_seed_init() -> u64 {
    if snd_seeded == 0 {
        snd_seed = nd_random64();
        snd_seeded = 1;
    }
    return snd_seed;
}

// Tests and replays: the seed s in place of a drawn one (before
// snd_seed_init, which then keeps it).
@total fn snd_seed_pin(s: u64) -> u64 {
    snd_seed = s;
    snd_seeded = 1;
    return 0;
}

// The shard of the 20-byte sender at a20 among n shards (1 <= n <= 64):
// always < n, the same in every process of one node. k is the address's
// three words (bytes 0-7, 8-15 and 16-19, little-endian) xored with the
// seed; its Fibonacci product's high 32 bits h scale to [0, n) as
// (h * n) >> 32 (no division).
@insns(27)
@total @span(a20, 20) @pre(n >= 1 && n <= 64) fn snd_part(a20: u64, n: u64) -> u64 {
    let k = load64(a20) ^ load64(a20 + 8) ^ (load64(a20 + 12) >> 32) ^ snd_seed;
    let h = wmul(k, 0x9E3779B97F4A7C15) >> 32;
    return (h * n) >> 32;
}
