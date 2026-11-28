// Test driver for src-tl/crypto/hmac_sha256.tl, linked by
// tests/crypto_hmac.tl with drivers/vec_lib.tl. Self-checking: one vector
// per line on stdin, hex fields ("-" empty), its expected result last; '#'
// lines are comments:
//   h KEY MSG TAG            HMAC-SHA256, one-shot and streamed in 1- and
//                            7-byte pieces
//   t KEY MSG TAGPREFIX      the same, comparing the first bytes only
//   x SALT IKM PRK           HKDF-Extract
//   e PRK INFO L OKM         HKDF-Expand (L at most HD_OCAP)
//   k SALT IKM INFO L OKM    HKDF (extract then expand)
// Prints MISMATCH lines and "hmac: ok / total vectors"; exit 1 unless all
// pass.

const HD_OCAP = 8192;

var hd_m_sum: [u8; 32] = "hmac: ";
var hd_o: [u8; 32];
var hd_o1: [u8; 32];
var hd_o7: [u8; 32];
var hd_prk: [u8; 32];
var hd_x: [u8; HD_OCAP];

@span(key, kl, m, n, o, 32)
fn hd_pieces(key: u64, kl: u64, m: u64, n: u64, piece: u64, o: u64) -> u64 {
    hm_begin(key, kl);
    let p = 0;
    let it = 0;
    while p < n && it < MAX_SRC fuel MAX_SRC {
        it = it + 1;
        let rest = n - p;
        let k = piece;
        if rest < piece {
            k = rest;
        }
        hm_update(m + p, k);
        p = p + k;
    }
    return hm_end(o);
}

// HKDF-Expand of token pi (prk_n bytes at prk) with the info token ii into
// L (token li) bytes, checked against token ei.
@span(prk, prk_n)
fn hd_expand(prk: u64, prk_n: u64, ii: u64, li: u64, ei: u64) -> u64 {
    let l = vl_num(li);
    if l > HD_OCAP {
        exit(5);
    }
    let o = bufaddr(hd_x);
    let r = hk_expand(prk, prk_n, vl_bytes(ii), vl_blen(ii), l, o);
    return vl_check(r == 0 && vl_eq(o, l, ei), o, l);
}

fn hd_vec() -> u64 {
    let c = vl_c0();
    if c == 'h' || c == 't' {
        let key = vl_bytes(1);
        let kl = vl_blen(1);
        let m = vl_bytes(2);
        let n = vl_blen(2);
        let tl = vl_blen(3);
        let o = bufaddr(hd_o);
        hm_sha256(key, kl, m, n, o);
        hd_pieces(key, kl, m, n, 1, bufaddr(hd_o1));
        hd_pieces(key, kl, m, n, 7, bufaddr(hd_o7));
        let same = 1;
        let i = 0;
        while i < 32 fuel 32 {
            if hd_o1[i] != hd_o[i] || hd_o7[i] != hd_o[i] {
                same = 0;
            }
            i = i + 1;
        }
        let good = 0;
        if same == 1 && (c == 't' || tl == 32) && tl <= 32 {
            good = vl_eq(o, tl, 3);
        }
        return vl_check(good, o, 32);
    }
    if c == 'x' {
        let px = bufaddr(hd_prk);
        hk_extract(vl_bytes(1), vl_blen(1), vl_bytes(2), vl_blen(2), px);
        return vl_check(vl_eq(px, 32, 3), px, 32);
    }
    if c == 'e' {
        return hd_expand(vl_bytes(1), vl_blen(1), 2, 3, 4);
    }
    if c == 'k' {
        let pk = bufaddr(hd_prk);
        hk_extract(vl_bytes(1), vl_blen(1), vl_bytes(2), vl_blen(2), pk);
        return hd_expand(pk, 32, 3, 4, 5);
    }
    exit(5);
    return 0;
}

fn hmac_drv_main() -> u64 {
    read_all();
    let it = 0;
    while it < MAX_SRC && vl_next() == 1 fuel MAX_SRC {
        it = it + 1;
        hd_vec();
    }
    return vl_done(bufaddr(hd_m_sum), 32);
}
