// Keccak-256 / SHA3-256 on the frozen vectors (tests/crypto/keccak/frozen,
// made by tests/crypto/freeze.sh): drivers/keccak.tl's checks (fast and
// reference permutations, arena and buffer paths agree) and its output
// against pycryptodome / hashlib. Run by scripts/test.sh; exit 1 on mismatch.

var tk_in: [u8; 64] = "tests/crypto/keccak/frozen/msgs.txt";
var tk_exp: [u8; 64] = "tests/crypto/keccak/frozen/expected.txt";
var tk_lab: [u8; 16] = "keccak";

fn main() -> u64 {
    let pid = ci_spawn(ci_open(bufaddr(tk_in)));
    if pid == 0 {
        exit(keccak_drv_main());
    }
    ci_join(pid);
    ci_expect(bufaddr(tk_lab), bufaddr(tk_exp), 0, 0);
    return ci_done(bufaddr(tk_lab));
}
