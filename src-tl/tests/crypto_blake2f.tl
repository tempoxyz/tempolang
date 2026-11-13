// EIP-152 blake2f on the committed vectors: tests/crypto/blake2f/published.txt and a
// frozen sample of random vectors (tests/crypto/blake2f/frozen/random.txt,
// made by tests/crypto/blake2f/vectors.py OUT 40 7). drivers/blake2f.tl checks
// each line and exits 1 on a mismatch. Run by scripts/test.sh.

var tb2f_f0: [u8; 64] = "tests/crypto/blake2f/published.txt";
var tb2f_f1: [u8; 64] = "tests/crypto/blake2f/frozen/random.txt";
var tb2f_lab: [u8; 24] = "blake2f";

fn tb2f_one(path: u64) -> u64 {
    let pid = ci_spawn(ci_open(path));
    if pid == 0 {
        exit(blake2f_drv_main());
    }
    ci_join(pid);
    return ci_self(bufaddr(tb2f_lab), ci_lastnum(2), ci_lastnum(4));
}

fn main() -> u64 {
    tb2f_one(bufaddr(tb2f_f0));
    tb2f_one(bufaddr(tb2f_f1));
    return ci_done(bufaddr(tb2f_lab));
}
