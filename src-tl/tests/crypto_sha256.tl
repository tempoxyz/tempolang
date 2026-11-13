// SHA-256 on the frozen vectors (tests/crypto/sha256/frozen): one-shot and
// streamed in 1/7/64/65-byte pieces (drivers/sha256.tl) against hashlib.
// Run by scripts/test.sh; exit 1 on mismatch.

var ts_in: [u8; 64] = "tests/crypto/sha256/frozen/msgs.txt";
var ts_exp: [u8; 64] = "tests/crypto/sha256/frozen/expected.txt";
var ts_lab: [u8; 16] = "sha256";

fn main() -> u64 {
    let pid = ci_spawn(ci_open(bufaddr(ts_in)));
    if pid == 0 {
        exit(sha256_drv_main());
    }
    ci_join(pid);
    ci_expect(bufaddr(ts_lab), bufaddr(ts_exp), 0, 0);
    return ci_done(bufaddr(ts_lab));
}
