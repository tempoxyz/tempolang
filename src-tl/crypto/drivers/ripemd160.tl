// Test driver for src-tl/crypto/ripemd160.tl, linked by
// tests/crypto_ripemd160.tl with drivers/vec_lib.tl. Self-checking: one
// vector per line on stdin, hex fields ("-" empty), its expected result
// last; '#' lines are comments:
//   r MSG DIGEST             ripemd160_to (20 bytes)
//   p MSG WORD               ripemd160_precompile (32 bytes, left-padded)
//   R COUNT BYTE DIGEST      COUNT copies of the byte BYTE (hex)
// Prints MISMATCH lines and "ripemd160: ok / total vectors"; exit 1 unless
// all pass.

var rmdd_m_sum: [u8; 32] = "ripemd160: ";
var rmdd_o: [u8; 32];

fn rmdd_vec() -> u64 {
    let c = vl_c0();
    let o = bufaddr(rmdd_o);
    if c == 'r' || c == 'p' {
        let m = vl_bytes(1);
        let n = vl_blen(1);
        if c == 'r' {
            ripemd160_to(m, n, o);
            return vl_check(vl_eq(o, 20, 2), o, 20);
        }
        let w = ripemd160_precompile(m, n, o);
        return vl_check(w == 32 && vl_eq(o, 32, 2), o, 32);
    }
    if c == 'R' {
        // R COUNT BYTEHEX DIGEST: COUNT copies of one byte
        let k = vl_num(1);
        if k > MAX_SRC {
            exit(5);
        }
        let b = vl_bytes(2);
        let v = load8(b);
        let big = rt_alloc(k);
        let i = 0;
        while i < k fuel MAX_SRC {
            store8(big + i, v);
            i = i + 1;
        }
        ripemd160_to(big, k, o);
        return vl_check(vl_eq(o, 20, 3), o, 20);
    }
    exit(5);
    return 0;
}

fn ripemd160_drv_main() -> u64 {
    read_all();
    let it = 0;
    while it < MAX_SRC && vl_next() == 1 fuel MAX_SRC {
        it = it + 1;
        rmdd_vec();
    }
    return vl_done(bufaddr(rmdd_m_sum), 32);
}
