// secp256k1 ecrecover, as tests/crypto/secp256k1/run.sh checks it but on
// committed data: the frozen coincurve vectors (frozen/vectors.txt, addr
// mode), the precompile format (precompile_vectors.txt: go-ethereum's
// ecRecover.json plus edge cases; field 2 is the expected output) and real
// Tempo transactions (tempo_txs.txt: the sender, field 5, must recover).
// Run by scripts/test.sh; exit 1 on any mismatch.

var te_vec: [u8; 64] = "tests/crypto/secp256k1/frozen/vectors.txt";
var te_exp: [u8; 64] = "tests/crypto/secp256k1/frozen/expected.txt";
var te_pre: [u8; 64] = "tests/crypto/secp256k1/precompile_vectors.txt";
var te_tx: [u8; 64] = "tests/crypto/secp256k1/tempo_txs.txt";
var te_l1: [u8; 32] = "ecrecover";
var te_l2: [u8; 32] = "ecrecover precompile";
var te_l3: [u8; 32] = "tempo tx sender";
var te_l4: [u8; 16] = "secp256k1";

fn te_run(path: u64, mode: u64) -> u64 {
    let pid = ci_spawn(ci_open(path));
    if pid == 0 {
        drv_mode = mode;
        exit(ecrecover_drv_main());
    }
    return ci_join(pid);
}

fn main() -> u64 {
    te_run(bufaddr(te_vec), 'a');
    ci_expect(bufaddr(te_l1), bufaddr(te_exp), 0, 0);
    te_run(bufaddr(te_pre), 'p');
    ci_expect(bufaddr(te_l2), bufaddr(te_pre), 0, 2);
    te_run(bufaddr(te_tx), 'a');
    ci_expect(bufaddr(te_l3), bufaddr(te_tx), 3, 5);
    return ci_done(bufaddr(te_l4));
}
