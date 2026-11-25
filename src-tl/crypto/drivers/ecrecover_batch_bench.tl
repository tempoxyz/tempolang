// Batched ecrecover (crypto/secp256k1.tl ec_recover_batch) against
// ec_recover, and its speed. Built from rt.tl crypto/keccak.tl
// crypto/keccak_f.tl crypto/secp256k1.tl crypto/ecrecover.tl
// crypto/jit_map.tl crypto/x86_jit.tl crypto/secp256k1_jit.tl
// crypto/drivers/ecrecover_batch_bench.tl. stdin holds "hash r s v" lines
// (tests/crypto/secp256k1/frozen/bench.txt). First every line, and a copy
// with r, s or v spoiled in every third entry, goes through batches of
// 1..EB_MAX entries and must give ec_recover's result entry by entry
// (exit 3 otherwise). Then N recoveries (argument 1, default 4096) are
// timed seven times, one at a time (ec_recover) and in batches of 16, 64
// and 256, and "batch <size> <best ns> <median ns> ns/recovery" printed in
// process CPU time; argument 2 "jit" runs on secp256k1_jit.tl's code.
// Argument 2 "cmp": every stdin line (any count up to the input limit) in
// batches of 256, 8, 13, 64, 1, 3, 10, 27, ... through ec_recover_batch on
// the IFMA engine (when the CPU has it) and again with ecb_vec_off, which must
// agree byte for byte (ok, EIP-2 flag, X || Y); prints "cmp <lines>
// <mismatches> vec <lanes> fb <lanes handed back>", exit 3 on a mismatch.

var bb_ts: [u8; 16];
var bb_arg: [u8; 24];
var bb_r: [u64; 7];
var bb_pos: u64;
var bb_ref: u64;     // per entry: 1 ok, then X || Y (72 bytes)

fn bb_now() -> u64 {
    if syscall6(228, 2, bufaddr(bb_ts), 0, 0, 0, 0) != 0 {
        exit(90);
    }
    let p = bufaddr(bb_ts);
    return load64(p) * 1000000000 + load64(p + 8);
}

fn bb_hexv(c: u64) -> u64 {
    if c >= '0' && c <= '9' {
        return c - '0';
    }
    if c >= 'a' && c <= 'f' {
        return c - 'a' + 10;
    }
    if c >= 'A' && c <= 'F' {
        return c - 'A' + 10;
    }
    return 16;
}

fn bb_skip() -> u64 {
    while bb_pos < len && (src[bb_pos] == ' ' || src[bb_pos] == '\t' || src[bb_pos] == '\r') fuel MAX_SRC {
        bb_pos = bb_pos + 1;
    }
    return 0;
}

// Hex token (<= 64 digits) -> 32 big-endian bytes at a; 0 when malformed.
fn bb_hex(a: u64) -> u64 {
    bb_skip();
    let s = bb_pos;
    while bb_pos < len && bb_hexv(src[bb_pos]) < 16 fuel MAX_SRC {
        bb_pos = bb_pos + 1;
    }
    let n = bb_pos - s;
    if n == 0 || n > 64 {
        return 0;
    }
    let i = 0;
    while i < 32 fuel 32 {
        store8(a + i, 0);
        i = i + 1;
    }
    i = 0;
    while i < n fuel 64 {
        let q = n - 1 - i;
        let o = a + 31 - q / 2;
        store8(o, load8(o) | (bb_hexv(src[s + i]) << (4 * (q % 2))));
        i = i + 1;
    }
    return 1;
}

fn bb_dec() -> u64 {
    bb_skip();
    let v = 0;
    let n = 0;
    while n < 20 && bb_pos < len && src[bb_pos] >= '0' && src[bb_pos] <= '9' fuel 20 {
        n = n + 1;
        v = v * 10 + src[bb_pos] - '0';
        bb_pos = bb_pos + 1;
    }
    return v;
}

fn bb_eol() -> u64 {
    while bb_pos < len && src[bb_pos] != '\n' fuel MAX_SRC {
        bb_pos = bb_pos + 1;
    }
    bb_pos = bb_pos + 1;
    return 0;
}

// ec_recover on the 97-byte entry at e (hash, r, s, recid): 1 ok.
fn bb_one(e: u64) -> u64 {
    sk_init();
    let i = 0;
    while i < 96 fuel 96 {
        ec_in[i] = load8(e + i);
        i = i + 1;
    }
    sk_load_be(EC_Z, 0);
    sk_load_be(EC_R, 32);
    sk_load_be(EC_S, 64);
    return ec_recover(load8(e + 96));
}

// Entry j's batch slot i = the 97 bytes at e.
fn bb_put(i: u64, e: u64) -> u64 {
    let k = 0;
    while k < 97 fuel 97 {
        ecb_in[97 * i + k] = load8(e + k);
        k = k + 1;
    }
    return 0;
}

// Checks entries [0, cnt) of the table at base in batches of size b
// against the references at bb_ref: mismatches.
fn bb_check(base: u64, cnt: u64, b: u64) -> u64 {
    let bad = 0;
    let j = 0;
    while j < cnt fuel 1000000 {
        let m = cnt - j;
        if m > b {
            m = b;
        }
        let i = 0;
        while i < m fuel EB_MAX {
            bb_put(i, base + 104 * (j + i));
            i = i + 1;
        }
        ec_recover_batch(m);
        i = 0;
        while i < m fuel EB_MAX {
            let r = bb_ref + 72 * (j + i);
            if ecb_ok[i] != load8(r) {
                bad = bad + 1;
            } else if ecb_ok[i] == 1 {
                let k = 0;
                while k < 64 fuel 64 {
                    if ecb_out[64 * i + k] != load8(r + 8 + k) {
                        bad = bad + 1;
                        k = 64;
                    }
                    k = k + 1;
                }
            }
            i = i + 1;
        }
        j = j + m;
    }
    return bad;
}

fn bb_refs(base: u64, cnt: u64) -> u64 {
    let j = 0;
    while j < cnt fuel 1000000 {
        let r = bb_ref + 72 * j;
        let ok = bb_one(base + 104 * j);
        store8(r, ok);
        sk_store_be(EC_QX, 0);
        sk_store_be(EC_QY, 32);
        let k = 0;
        while k < 64 fuel 64 {
            store8(r + 8 + k, ec_out[k]);
            k = k + 1;
        }
        j = j + 1;
    }
    return 0;
}

fn bb_report(b: u64, n: u64) -> u64 {
    let a = 0;
    while a < 7 fuel 7 {
        let c = a + 1;
        while c < 7 fuel 7 {
            if bb_r[c] < bb_r[a] {
                let x = bb_r[a];
                bb_r[a] = bb_r[c];
                bb_r[c] = x;
            }
            c = c + 1;
        }
        a = a + 1;
    }
    put('b'); put('a'); put('t'); put('c'); put('h'); put(' ');
    put_num(b);
    put(' ');
    put_num(bb_r[0] / n);
    put(' ');
    put_num(bb_r[3] / n);
    put(' '); put('n'); put('s'); put('\n');
    return 0;
}

var bb_save: [u8; 24576];
fn bb_size(q: u64) -> u64 {
    let r = q % 8;
    if r == 0 {
        return 256;
    }
    if r == 1 {
        return 8;
    }
    if r == 2 {
        return 13;
    }
    if r == 3 {
        return 64;
    }
    if r == 4 {
        return 1;
    }
    if r == 5 {
        return 3;
    }
    if r == 6 {
        return 10;
    }
    return 27;
}

// ec_recover_batch(m) with the engine, then without: mismatches.
fn bb_cmp1(m: u64) -> u64 {
    ecb_vec_off = 0;
    ec_recover_batch(m);
    let i = 0;
    while i < m fuel EB_MAX {
        bb_save[96 * i] = ecb_ok[i];
        bb_save[96 * i + 1] = ecb_lows[i];
        let k = 0;
        while k < 64 fuel 64 {
            bb_save[96 * i + 8 + k] = ecb_out[64 * i + k];
            k = k + 1;
        }
        i = i + 1;
    }
    ecb_vec_off = 1;
    ec_recover_batch(m);
    ecb_vec_off = 0;
    let bad = 0;
    i = 0;
    while i < m fuel EB_MAX {
        let d = 0;
        if bb_save[96 * i] != ecb_ok[i] || bb_save[96 * i + 1] != ecb_lows[i] {
            d = 1;
        }
        if ecb_ok[i] == 1 {
            let k = 0;
            while k < 64 fuel 64 {
                if bb_save[96 * i + 8 + k] != ecb_out[64 * i + k] {
                    d = 1;
                }
                k = k + 1;
            }
        }
        bad = bad + d;
        i = i + 1;
    }
    return bad;
}

fn bb_cmp() -> u64 {
    let e = arena_alloc(104);
    let lines = 0;
    let bad = 0;
    let m = 0;
    let q = 0;
    while bb_pos < len fuel 100000000 {
        let k = bb_hex(e) + bb_hex(e + 32) + bb_hex(e + 64);
        let v = bb_dec();
        bb_eol();
        if k == 3 {
            if v >= 27 {
                v = v - 27;
            }
            store8(e + 96, v & 255);
            bb_put(m, e);
            m = m + 1;
            lines = lines + 1;
            if m == bb_size(q) {
                bad = bad + bb_cmp1(m);
                m = 0;
                q = q + 1;
            }
        }
    }
    if m > 0 {
        bad = bad + bb_cmp1(m);
    }
    put('c'); put('m'); put('p'); put(' ');
    put_num(lines);
    put(' ');
    put_num(bad);
    put(' '); put('v'); put('e'); put('c'); put(' ');
    put_num(ecb_nvec);
    put(' '); put('f'); put('b'); put(' ');
    put_num(ecb_nfb);
    put('\n');
    flush();
    if bad != 0 {
        exit(3);
    }
    return 0;
}

fn main() -> u64 {
    read_all();
    let n = 4096;
    if argc() >= 2 {
        argv(1, bb_arg, 0, 24);
        n = 0;
        let j = 0;
        while bb_arg[j] >= '0' && bb_arg[j] <= '9' fuel 24 {
            n = n * 10 + bb_arg[j] - '0';
            j = j + 1;
        }
    }
    if argc() >= 3 {
        argv(2, bb_arg, 0, 24);
        if bb_arg[0] == 'j' || bb_arg[0] == 'c' {
            secp256k1_use_jit();
        }
        if bb_arg[0] == 'c' {
            return bb_cmp();
        }
    }
    sk_init();
    let base = arena_alloc(104 * 4096);
    bb_ref = arena_alloc(72 * 4096);
    let cnt = 0;
    while bb_pos < len && cnt < 2048 fuel 1000000 {
        let e = base + 104 * cnt;
        let k = bb_hex(e) + bb_hex(e + 32) + bb_hex(e + 64);
        let v = bb_dec();
        bb_eol();
        if k == 3 {
            if v >= 27 {
                v = v - 27;
            }
            store8(e + 96, v);
            cnt = cnt + 1;
        }
    }
    if cnt == 0 {
        exit(4);
    }
    // a spoiled copy: every third entry's r, s or v changed
    let j = 0;
    while j < cnt fuel 4096 {
        let d = base + 104 * (cnt + j);
        let s = base + 104 * j;
        let k = 0;
        while k < 97 fuel 97 {
            store8(d + k, load8(s + k));
            k = k + 1;
        }
        if j % 3 == 0 {
            let w = (j / 3) % 4;
            if w == 0 {
                store8(d + 40, load8(d + 40) ^ 1);
            } else if w == 1 {
                store8(d + 64, 255);
            } else if w == 2 {
                store8(d + 96, 2);
            } else {
                let q = 0;
                while q < 32 fuel 32 {
                    store8(d + 32 + q, 0);
                    q = q + 1;
                }
            }
        }
        j = j + 1;
    }
    let tot = 2 * cnt;
    bb_refs(base, tot);
    let bad = 0;
    let b = 1;
    while b <= EB_MAX fuel 16 {
        bad = bad + bb_check(base, tot, b);
        b = b * 2;
    }
    bad = bad + bb_check(base, tot, 7);
    bad = bad + bb_check(base, tot, 100);
    put('c'); put('h'); put('e'); put('c'); put('k'); put(' ');
    put_num(tot);
    put(' ');
    put_num(bad);
    put(' '); put('v'); put('e'); put('c'); put(' ');
    put_num(ecb_nvec);
    put(' '); put('f'); put('b'); put(' ');
    put_num(ecb_nfb);
    put('\n');
    if bad != 0 {
        flush();
        exit(3);
    }
    // timing: one at a time, then batches
    let run = 0;
    while run < 7 fuel 7 {
        let t0 = bb_now();
        let i = 0;
        while i < n fuel 100000000 {
            if bb_one(base + 104 * (i % cnt)) != 1 {
                exit(5);
            }
            i = i + 1;
        }
        bb_r[run] = bb_now() - t0;
        run = run + 1;
    }
    bb_report(0, n);
    b = 1;
    while b <= EB_MAX fuel 16 {
        if b == 1 || b == 8 || b == 16 || b == 64 || b == 256 {
            run = 0;
            while run < 7 fuel 7 {
                let t0 = bb_now();
                let i = 0;
                while i < n fuel 100000000 {
                    let k = 0;
                    while k < b fuel EB_MAX {
                        bb_put(k, base + 104 * ((i + k) % cnt));
                        k = k + 1;
                    }
                    if ec_recover_batch(b) != b {
                        exit(6);
                    }
                    i = i + b;
                }
                bb_r[run] = bb_now() - t0;
                run = run + 1;
            }
            bb_report(b, n);
        }
        b = b * 2;
    }
    flush();
    return 0;
}
@legacy;
