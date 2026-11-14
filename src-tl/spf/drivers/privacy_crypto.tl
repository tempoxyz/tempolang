// Test driver for the privacy crypto lane: crypto/aes.tl, crypto/aes_gcm.tl,
// spf/zpc_aes_gcm.tl, spf/zpc_chaum_pedersen.tl and spf/zpc_ecies.tl (build
// line in tests/spf/privacy/run.sh). Self-checking: one vector per line on
// stdin, hex fields ("-" empty), expected result last; '#' lines are comments:
//   e KEY PT CT                          AES block (and 4-block batch)
//   s KEY NONCE AAD PT CT TAG            GCM seal gives CT, TAG; open gives PT
//   o KEY NONCE AAD CT TAG PT|fail       GCM open
//   z KEY NONCE AAD CT TAG PT|fail       zpc_aes_gcm_decrypt (AES-256)
//   g CTLEN AADLEN GAS|overflow          zpc_aes_gcm_gas (decimal)
//   r X PARITY XY|fail                   zpc_recover_point
//   c EX EP SX SP QX QP S C 1|0          zpc_cp_verify
//   d PUB 1|0                            zpc_decode_compressed_public_key
//   m KEY MSG MAC                        zpc_hmac_sha256
//   k IKM SALT INFO OKM                  zpc_hkdf_sha256
//   i PORTAL KEYIDX EPHX SENDER INFO     zpc_hkdf_info
//   p PORTAL KEYIDX EPHX SENDER SSX NONCE CT TAG TO MEMO | ... fail
//                                        zpc_deposit_payload
//   u CALLER ACCOUNTS 1|0                zpc_privacy_check_caller
// Prints MISMATCH lines and "privacy: ok / total vectors"; exit 1 unless all
// pass.

var pd_ts: [u64; 16];
var pd_te: [u64; 16];
var pd_nt: u64;
var pd_ok: u64;
var pd_total: u64;
var pd_line: u64;
var pd_mem: u64;
var pd_top: u64;

fn pd_hx(c: u64) -> u64 {
    if c >= '0' && c <= '9' {
        return c - '0';
    }
    if c >= 'a' && c <= 'f' {
        return c - 'a' + 10;
    }
    if c >= 'A' && c <= 'F' {
        return c - 'A' + 10;
    }
    exit(4);
    return 0;
}

fn pd_nib(v: u64) -> u64 {
    if v < 10 {
        return '0' + v;
    }
    return 'a' + v - 10;
}

fn pd_split(s: u64, e: u64) -> u64 {
    pd_nt = 0;
    let p = s;
    while p < e fuel MAX_SRC {
        while p < e && src[p] == ' ' fuel MAX_SRC {
            p = p + 1;
        }
        if p == e {
            break;
        }
        let q = p;
        while q < e && src[q] != ' ' fuel MAX_SRC {
            q = q + 1;
        }
        if pd_nt < 16 {
            pd_ts[pd_nt] = p;
            pd_te[pd_nt] = q;
        }
        pd_nt = pd_nt + 1;
        p = q;
    }
    return pd_nt;
}

fn pd_blen(k: u64) -> u64 {
    if pd_te[k] - pd_ts[k] == 1 && src[pd_ts[k]] == '-' {
        return 0;
    }
    return (pd_te[k] - pd_ts[k]) / 2;
}

fn pd_bytes(k: u64) -> u64 {
    let n = pd_blen(k);
    let a = pd_top;
    let i = 0;
    while i < n fuel MAX_SRC {
        store8(a + i, pd_hx(src[pd_ts[k] + 2 * i]) * 16 + pd_hx(src[pd_ts[k] + 2 * i + 1]));
        i = i + 1;
    }
    pd_top = pd_top + n + 64;
    return a;
}

fn pd_alloc(n: u64) -> u64 {
    let a = pd_top;
    pd_top = pd_top + n + 64;
    return a;
}

fn pd_num(k: u64) -> u64 {
    let v = 0;
    let p = pd_ts[k];
    while p < pd_te[k] fuel 24 {
        v = v * 10 + (src[p] - '0');
        p = p + 1;
    }
    return v;
}

fn pd_isfail(k: u64) -> u64 {
    return pd_te[k] - pd_ts[k] == 4 && src[pd_ts[k]] == 'f' && src[pd_ts[k] + 1] == 'a';
}

fn pd_isword(k: u64, c: u64) -> u64 {
    return src[pd_ts[k]] == c;
}

fn pd_eq(a: u64, n: u64, k: u64) -> u64 {
    if pd_blen(k) != n {
        return 0;
    }
    let i = 0;
    while i < n fuel MAX_SRC {
        let b = pd_hx(src[pd_ts[k] + 2 * i]) * 16 + pd_hx(src[pd_ts[k] + 2 * i + 1]);
        if load8(a + i) != b {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

fn pd_puthex(a: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel MAX_SRC {
        put(pd_nib(load8(a + i) >> 4));
        put(pd_nib(load8(a + i) & 15));
        i = i + 1;
    }
    return 0;
}

var pd_m_bad: [u8; 16] = "MISMATCH line ";
var pd_m_got: [u8; 8] = " got ";

fn pd_check(good: u64, a: u64, n: u64) -> u64 {
    pd_total = pd_total + 1;
    if good == 1 {
        pd_ok = pd_ok + 1;
        return 0;
    }
    let i = 0;
    while pd_m_bad[i] != 0 fuel 16 {
        put(pd_m_bad[i]);
        i = i + 1;
    }
    put_num(pd_line);
    i = 0;
    while pd_m_got[i] != 0 fuel 8 {
        put(pd_m_got[i]);
        i = i + 1;
    }
    pd_puthex(a, n);
    put('\n');
    return 0;
}

// The hex token k as one byte value (a parity such as 02).
fn pd_byte(k: u64) -> u64 {
    return load8(pd_bytes(k));
}

var pd_m_sum: [u8; 32] = "privacy: ";
var pd_m_vec: [u8; 16] = " vectors";

fn pd_run() -> u64 {
    read_all();
    pd_mem = arena_alloc(MAX_SRC * 2 + 1048576);
    let pos = 0;
    while pos < len fuel MAX_SRC {
        let e = pos;
        while e < len && src[e] != '\n' fuel MAX_SRC {
            e = e + 1;
        }
        pd_line = pd_line + 1;
        pd_top = pd_mem;
        if e > pos && src[pos] != '#' {
            pd_split(pos, e);
            pd_vec();
        }
        pos = e + 1;
    }
    let i = 0;
    while pd_m_sum[i] != 0 fuel 32 {
        put(pd_m_sum[i]);
        i = i + 1;
    }
    put_num(pd_ok);
    put(' ');
    put('/');
    put(' ');
    put_num(pd_total);
    i = 0;
    while pd_m_vec[i] != 0 fuel 16 {
        put(pd_m_vec[i]);
        i = i + 1;
    }
    put('\n');
    flush();
    if pd_ok != pd_total || pd_total == 0 {
        return 1;
    }
    return 0;
}

fn pd_flag(v: u64) -> u64 {
    let a = pd_alloc(1);
    store8(a, v);
    return a;
}

fn pd_vec() -> u64 {
    let c = src[pd_ts[0]];
    if c == 'e' {
        let key = pd_bytes(1);
        let pt = pd_bytes(2);
        let o = pd_alloc(16);
        if aes_set_key(key, pd_blen(1)) != 0 {
            return pd_check(0, o, 0);
        }
        aes_encrypt_block(pt, o);
        let b = pd_alloc(64);
        let i = 0;
        while i < 64 fuel 64 {
            store8(b + i, load8(pt + (i & 15)));
            i = i + 1;
        }
        aes_encrypt4(b, b);
        let same = 1;
        let j = 0;
        while j < 64 fuel 64 {
            if load8(b + j) != load8(o + (j & 15)) {
                same = 0;
            }
            j = j + 1;
        }
        return pd_check(same && pd_eq(o, 16, 3), o, 16);
    }
    if c == 's' {
        let key = pd_bytes(1);
        let nonce = pd_bytes(2);
        let aad = pd_bytes(3);
        let pt = pd_bytes(4);
        let n = pd_blen(4);
        let ct = pd_alloc(n);
        let tag = pd_alloc(16);
        ag_seal(key, pd_blen(1), nonce, aad, pd_blen(3), pt, n, ct, tag);
        let good = pd_eq(ct, n, 5) && pd_eq(tag, 16, 6);
        pd_check(good, tag, 16);
        let back = pd_alloc(n);
        let ok = ag_open(key, pd_blen(1), nonce, aad, pd_blen(3), ct, n, tag, back);
        return pd_check(ok == 1 && pd_eq(back, n, 4), back, n);
    }
    if c == 'o' || c == 'z' {
        let key = pd_bytes(1);
        let nonce = pd_bytes(2);
        let aad = pd_bytes(3);
        let ct = pd_bytes(4);
        let n = pd_blen(4);
        let tag = pd_bytes(5);
        let o = pd_alloc(n);
        let ok = 0;
        if c == 'o' {
            ok = ag_open(key, pd_blen(1), nonce, aad, pd_blen(3), ct, n, tag, o);
        } else {
            ok = zpc_aes_gcm_decrypt(key, nonce, ct, n, aad, pd_blen(3), tag, o);
        }
        if pd_isfail(6) {
            return pd_check(ok == 0, pd_flag(ok), 1);
        }
        return pd_check(ok == 1 && pd_eq(o, n, 6), o, n);
    }
    if c == 'g' {
        let ct_len = pd_num(1);
        let aad_len = pd_num(2);
        let ov = zpc_aes_gcm_gas_overflows(ct_len, aad_len);
        let g = zpc_aes_gcm_gas(ct_len, aad_len);
        if src[pd_ts[3]] == 'o' {
            return pd_check(ov == 1, pd_flag(ov), 1);
        }
        return pd_check(ov == 0 && g == pd_num(3), pd_flag(g & 255), 1);
    }
    if c == 'r' {
        let o = pd_alloc(64);
        let ok = zpc_recover_point(pd_bytes(1), pd_byte(2), o);
        if pd_isfail(3) {
            return pd_check(ok == 0, o, 64);
        }
        return pd_check(ok == 1 && pd_eq(o, 64, 3), o, 64);
    }
    if c == 'c' {
        let ok = zpc_cp_verify(pd_bytes(1), pd_byte(2), pd_bytes(3), pd_byte(4), pd_bytes(5), pd_byte(6), pd_bytes(7), pd_bytes(8));
        return pd_check(ok == pd_num(9), pd_flag(ok), 1);
    }
    if c == 'd' {
        let ok = zpc_decode_compressed_public_key(pd_bytes(1), pd_blen(1));
        return pd_check(ok == pd_num(2), pd_flag(ok), 1);
    }
    if c == 'm' {
        let o = pd_alloc(32);
        zpc_hmac_sha256(pd_bytes(1), pd_blen(1), pd_bytes(2), pd_blen(2), o);
        return pd_check(pd_eq(o, 32, 3), o, 32);
    }
    if c == 'k' {
        let o = pd_alloc(32);
        zpc_hkdf_sha256(pd_bytes(1), pd_bytes(2), pd_blen(2), pd_bytes(3), pd_blen(3), o);
        return pd_check(pd_eq(o, 32, 4), o, 32);
    }
    if c == 'i' {
        let o = pd_alloc(104);
        zpc_hkdf_info(pd_bytes(1), pd_bytes(2), pd_bytes(3), pd_bytes(4), o);
        return pd_check(pd_eq(o, 104, 5), o, 104);
    }
    if c == 'p' {
        let to = pd_alloc(20);
        let memo = pd_alloc(32);
        let ok = zpc_deposit_payload(pd_bytes(1), pd_bytes(2), pd_bytes(3), pd_bytes(4), pd_bytes(5), pd_bytes(6), pd_bytes(7), pd_blen(7), pd_bytes(8), to, memo);
        if pd_isfail(9) {
            return pd_check(ok == 0, pd_flag(ok), 1);
        }
        return pd_check(ok == 1 && pd_eq(to, 20, 9) && pd_eq(memo, 32, 10), to, 52);
    }
    if c == 'u' {
        let ok = zpc_privacy_check_caller(pd_bytes(1), pd_bytes(2), pd_blen(2) / 20);
        return pd_check(ok == pd_num(3), pd_flag(ok), 1);
    }
    exit(5);
    return 0;
}

fn main() -> u64 {
    return pd_run();
}
@legacy;
