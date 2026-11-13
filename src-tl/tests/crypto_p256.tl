// P-256 ECDSA verification on the frozen vectors (tests/crypto/p256/frozen:
// Wycheproof secp256r1 sha256 P1363 + DER, random cryptography signatures
// and invalid variants, real Tempo P256 approvals). Each line carries
// its expected result; drivers/p256.tl checks it and exits 1 on a mismatch.
// Run by scripts/test.sh.

var tp_in: [u8; 64] = "tests/crypto/p256/frozen/vectors.txt";
var tp_lab: [u8; 16] = "p256";

fn main() -> u64 {
    let pid = ci_spawn(ci_open(bufaddr(tp_in)));
    if pid == 0 {
        exit(p256_drv_main());
    }
    ci_join(pid);
    ci_self(bufaddr(tp_lab), ci_lastnum(2), ci_lastnum(4));
    return ci_done(bufaddr(tp_lab));
}
