// Bench of the existing limb field ops alone, for any tl0 compiler (today's
// default one has no mulhi): the same ops 0..7 as drivers/fe64.tl's bench,
// to see what the register-allocating compiler alone does to them.
// Build: rt.tl crypto/secp256k1.tl crypto/p256.tl crypto/drivers/p256_ref32.tl
// crypto/x25519.tl crypto/drivers/fe64_bench.tl crypto/drivers/fe64_old.tl
// usage: fe64_old [N]  (N chained calls per run, default 1000000)
var f6o_arg: [u8; 16];

fn f6d_time_new(op: u64) -> u64 {
    return op * 0;
}

fn main() -> u64 {
    f6d_seed = 7;
    f6d_n = 1000000;
    if argc() > 1 {
        argv(1, f6o_arg, 0, 15);
        let n = 0;
        let j = 0;
        while f6o_arg[j] >= '0' && f6o_arg[j] <= '9' fuel 15 {
            n = n * 10 + f6o_arg[j] - '0';
            j = j + 1;
        }
        if n > 0 {
            f6d_n = n;
        }
    }
    f6d_bench_init();
    f6d_bench_all(1);
    return 0;
}

@legacy;
