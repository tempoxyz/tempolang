// Bench accounts for the offline builder bench (scripts/node-build/bench.sh).
// Built from rt.tl node/hex.tl crypto/keccak.tl crypto/keccak_f.tl
// crypto/sha256.tl crypto/secp256k1.tl crypto/secp256k1_sign.tl
// crypto/ecrecover.tl drivers/node_keys.tl.
// usage: node_keys <first> <count>
// Prints, for i = first .. first + count - 1,
//   K <key, 64 hex> <address, 40 hex> 0 0 0 0 0 0
// as drivers/node_load.tl's K lines (every nonce 0): the key is
// keccak256("tl-build-bench" padded to 24 bytes || i as 8 bytes big-endian)
// and the address the one sender recovery gives for a signature it makes.

var nk_args: [u8; 32];
var nk_tag: [u8; 16] = "tl-build-bench";

fn nk_arg(i: u64) -> u64 {
    let n = argv(i, nk_args, 0, 31);
    let v = 0;
    let k = 0;
    while k < n fuel 32 {
        v = v * 10 + nk_args[k] - '0';
        k = k + 1;
    }
    return v;
}

fn main() -> u64 {
    if argc() < 3 {
        exit(2);
    }
    let first = nk_arg(1);
    let count = nk_arg(2);
    let pre = arena_alloc(32);
    let key = arena_alloc(32);
    let sig = arena_alloc(72);
    let i = 0;
    while i < 24 fuel 24 {
        store8(pre + i, 0);
        if i < 14 {
            store8(pre + i, nk_tag[i]);
        }
        i = i + 1;
    }
    let n = 0;
    while n < count fuel 100000000 {
        let x = first + n;
        let b = 0;
        while b < 8 fuel 8 {
            store8(pre + 24 + b, (x >> (56 - 8 * b)) & 255);
            b = b + 1;
        }
        keccak256(pre, 32, key);
        if sign_hash(key, key, sig) != 0 {
            exit(3);
        }
        let j = 0;
        while j < 32 fuel 32 {
            ec_in[j] = load8(key + j);
            j = j + 1;
        }
        j = 0;
        while j < 64 fuel 64 {
            ec_in[32 + j] = load8(sig + j);
            j = j + 1;
        }
        if ecrecover_address(load8(sig + 64)) != 1 {
            exit(4);
        }
        put('K'); put(' ');
        put_hex(key, 32);
        put(' ');
        put_hex(bufaddr(ec_addr), 20);
        put(' '); put('0'); put(' '); put('0'); put(' '); put('0'); put(' ');
        put('0'); put(' '); put('0'); put(' '); put('0'); put('\n');
        n = n + 1;
    }
    flush();
    return 0;
}
@legacy;
