// Keccak-256 / SHA3-256 on the frozen vectors (tests/crypto/keccak/frozen:
// published vectors, every length 0..299, rate boundaries, random lengths):
// drivers/keccak.tl's checks (fast and reference permutations, arena and
// buffer paths agree) and its output against pycryptodome / hashlib, once
// on ct_keccak_f and once on x86_jit.tl's generated permutation
// (keccak_use_jit). Run by scripts/test.sh; exit 1 on mismatch.

var tk_in: [u8; 64] = "tests/crypto/keccak/frozen/msgs.txt.gz";
var tk_exp: [u8; 64] = "tests/crypto/keccak/frozen/expected.txt";
var tk_lab: [u8; 16] = "keccak";
var tk_labj: [u8; 16] = "keccak (jit)";

fn tk_one(jit: u64, lab: u64) -> u64 {
    let pid = ci_spawn(ci_open(bufaddr(tk_in)));
    if pid == 0 {
        if jit == 1 {
            keccak_use_jit();
        }
        exit(keccak_drv_main());
    }
    ci_join(pid);
    return ci_expect(lab, bufaddr(tk_exp), 0, 0);
}

fn main() -> u64 {
    tk_one(0, bufaddr(tk_lab));
    tk_one(1, bufaddr(tk_labj));
    return ci_done(bufaddr(tk_lab));
}
