// Fuzz target hex: node/hex.tl's hex codec (hex_val, hex_decode, hex_nib,
// put_hex_byte, put_hex) and node/vectors.tl's input-token decoder (get_hex,
// its 16-digit hex16/hex4 fast path) as a differential.
//
// Input: a selector byte, then the bytes under test. selector & 3:
//   0  text -> hex_decode (dn = n / 2): accept iff an even count of
//      [0-9a-fA-F] (a reference decoder); accepted bytes re-encode through
//      put_hex to the lowercased text and decode again to themselves
//   1  text -> get_hex (in a forked child: it exits 5 on a bad token)
//      against a model of its documented token rules (leading spaces /
//      newlines / CRs skipped, optional 0x, token ends at a space or a
//      newline, a bad digit, an odd count or more than cap bytes exits 5;
//      cap = (selector >> 2) or n / 2 + 1 when that is 63)
//   2  bytes -> put_hex (at most 32 KiB, the output buffer's half) -> text:
//      2n lowercase digits, the reference encoding; decodes back through
//      hex_decode in lower, upper and mixed case, and through get_hex
//   3  hex_decode with dn = (selector >> 2) % (n / 2 + 2): accept iff the
//      reference accepts and n / 2 <= dn, and nothing written at dst[dn]
//
// fz_fail codes:
//   60 hex_decode accept / reject differs from the reference
//   61 hex_decode wrote other bytes than the reference
//   62 hex_decode returned another length than n / 2
//   63 hex_decode wrote past n / 2 bytes
//   64 put_hex of the decoded bytes is not the lowercased text
//   65 hex_decode of put_hex's text is not the decoded bytes
//   66 get_hex (child) returned another count than the model
//   67 get_hex (child) wrote other bytes than the model, or wrote past cap
//   68 get_hex (child) left ip somewhere other than the model's token end
//   69 get_hex did not exit 5 where the model says the token is bad
//   70 get_hex exited (not 0) where the model accepts the token
//   71 put_hex wrote another count than 2n, or a byte that is not [0-9a-f]
//   72 put_hex's text differs from the reference encoding
//   73 hex_decode of put_hex's text is not the input bytes
//   74 hex_decode of the upper / mixed-case text is not the input bytes
//   75 hex_decode wrote at dst[dn] (past its destination)
//   76 hex_val differs from the reference on some byte
//   77 hex_nib differs from the reference

const FHX_MAXN = 65536;
const FHX_BAD = 4294967295;
const FHX_EXIT5 = 18446744073709551615;
var fhx_dst: [u8; 65600];
var fhx_ref: [u8; 65600];
var fhx_txt: [u8; 131200];
var fhx_st: [u8; 16];
var fhx_lc: [u8; 16] = "0123456789abcdef";
var fhx_done: u64;
var fhx_gip: u64;

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn fhx_rval(c: u64) -> u64 {
    if c >= 48 && c <= 57 {
        return c - 48;
    }
    if c >= 97 && c <= 102 {
        return c - 87;
    }
    if c >= 65 && c <= 70 {
        return c - 55;
    }
    return 255;
}

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn fhx_lower(c: u64) -> u64 {
    if c >= 65 && c <= 90 {
        return c + 32;
    }
    return c;
}

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn fhx_upper(c: u64) -> u64 {
    if c >= 97 && c <= 122 {
        return c - 32;
    }
    return c;
}

// Reference decode of t[0..m) into fhx_ref; 1 when valid hex of even length.
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn fhx_rdec(t: u64, m: u64) -> u64 {
    if m % 2 != 0 {
        return 0;
    }
    let i = 0;
    while i < m fuel 1048576 {
        let h = fhx_rval(load8(t + i));
        let l = fhx_rval(load8(t + i + 1));
        if h > 15 || l > 15 {
            return 0;
        }
        fhx_ref[i / 2] = h * 16 + l;
        i = i + 2;
    }
    return 1;
}

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn fhx_tables() -> u64 {
    if fhx_done == 1 {
        return 0;
    }
    fhx_done = 1;
    let c = 0;
    while c < 256 fuel 256 {
        if hex_val(c) != fhx_rval(c) {
            fz_fail(76);
        }
        c = c + 1;
    }
    let d = 0;
    while d < 16 fuel 16 {
        if hex_nib(d) != fhx_lc[d] {
            fz_fail(77);
        }
        d = d + 1;
    }
    return 0;
}

// put_hex of the m bytes at a into fhx_txt (2m bytes); returns the count.
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn fhx_enc(a: u64, m: u64) -> u64 {
    n_out = 0;
    put_hex(a, m);
    let k = n_out;
    let i = 0;
    while i < k && i < 131200 fuel 131200 {
        fhx_txt[i] = out[i];
        i = i + 1;
    }
    n_out = 0;
    return k;
}

// get_hex's documented rules on t[0..m) with cap bytes: the count (bytes
// in fhx_ref, the token end in fhx_gip), or FHX_EXIT5.
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn fhx_gmodel(t: u64, m: u64, cap: u64) -> u64 {
    let p = 0;
    while p < m fuel 1048576 {
        let c = load8(t + p);
        if c != 32 && c != 10 && c != 13 {
            break;
        }
        p = p + 1;
    }
    if p + 1 < m {
        if load8(t + p) == 48 && load8(t + p + 1) == 120 {
            p = p + 2;
        }
    }
    let n = 0;
    while p < m fuel 1048576 {
        let c = load8(t + p);
        if c == 32 || c == 10 {
            break;
        }
        if p + 1 >= m {
            return FHX_EXIT5;
        }
        let h = fhx_rval(c);
        let l = fhx_rval(load8(t + p + 1));
        if h > 15 || l > 15 {
            return FHX_EXIT5;
        }
        if n >= cap {
            return FHX_EXIT5;
        }
        fhx_ref[n] = h * 16 + l;
        n = n + 1;
        p = p + 2;
    }
    fhx_gip = p;
    return n;
}

// Run get_hex on t[0..m) with cap in a forked child and check it against
// the model; the child's crash is re-raised here.
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn fhx_getcheck(t: u64, m: u64, cap: u64) -> u64 {
    if m > FHX_MAXN || cap > 65536 {
        return 0;
    }
    let want = fhx_gmodel(t, m, cap);
    let pid = syscall6(57, 0, 0, 0, 0, 0, 0);
    if slt(pid, 0) == 1 {
        return 0;
    }
    if pid == 0 {
        let i = 0;
        while i < m fuel 65536 {
            inb[i] = load8(t + i);
            i = i + 1;
        }
        in_len = m;
        ip = 0;
        let j = 0;
        while j < cap + 8 && j < 65600 fuel 65600 {
            fhx_dst[j] = 0xa5;
            j = j + 1;
        }
        let got = get_hex(bufaddr(fhx_dst), cap);
        if want == FHX_EXIT5 {
            // the model says exit 5: returning is the mismatch
            exit(0);
        }
        if got != want {
            fz_fail(66);
        }
        let k = 0;
        while k < got fuel 65536 {
            if fhx_dst[k] != fhx_ref[k] {
                fz_fail(67);
            }
            k = k + 1;
        }
        if fhx_dst[cap] != 0xa5 {
            fz_fail(67);
        }
        if ip != fhx_gip {
            fz_fail(68);
        }
        exit(0);
    }
    let w = syscall6(61, pid, bufaddr(fhx_st), 0, 0, 0, 0);
    if w != pid {
        return 0;
    }
    let status = fhx_st[0] | (fhx_st[1] << 8);
    let sig = status & 127;
    if sig != 0 {
        // the child crashed: crash the same way
        let me = syscall6(39, 0, 0, 0, 0, 0, 0);
        syscall6(62, me, sig, 0, 0, 0, 0);
        exit(128 + sig);
    }
    let code = (status >> 8) & 255;
    if want == FHX_EXIT5 {
        if code != 5 {
            fz_fail(69);
        }
    } else if code != 0 {
        fz_fail(70);
    }
    return 0;
}

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn fhx_mode0(t: u64, m: u64) -> u64 {
    let ok = fhx_rdec(t, m);
    let h = m / 2;
    fhx_dst[h] = 0x5a;
    let r = hex_decode(t, m, bufaddr(fhx_dst), h);
    if (r != FHX_BAD) != (ok == 1) {
        fz_fail(60);
    }
    if fhx_dst[h] != 0x5a {
        fz_fail(63);
    }
    if ok == 0 {
        return 0;
    }
    if r != h {
        fz_fail(62);
    }
    let i = 0;
    while i < h fuel 65536 {
        if fhx_dst[i] != fhx_ref[i] {
            fz_fail(61);
        }
        i = i + 1;
    }
    let k = fhx_enc(bufaddr(fhx_dst), h);
    if k != m {
        fz_fail(64);
    }
    let j = 0;
    while j < m fuel 131072 {
        if fhx_txt[j] != fhx_lower(load8(t + j)) {
            fz_fail(64);
        }
        j = j + 1;
    }
    let r2 = hex_decode(bufaddr(fhx_txt), k, bufaddr(fhx_dst), h);
    if r2 != h {
        fz_fail(65);
    }
    i = 0;
    while i < h fuel 65536 {
        if fhx_dst[i] != fhx_ref[i] {
            fz_fail(65);
        }
        i = i + 1;
    }
    return 0;
}

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn fhx_mode2(sel: u64, a: u64, m: u64) -> u64 {
    if m > 32768 {
        m = 32768;
    }
    let k = fhx_enc(a, m);
    if k != 2 * m {
        fz_fail(71);
    }
    let i = 0;
    while i < m fuel 32768 {
        let b = load8(a + i);
        let c1 = fhx_txt[2 * i];
        let c2 = fhx_txt[2 * i + 1];
        if fhx_rval(c1) > 15 || fhx_rval(c2) > 15 || c1 != fhx_lower(c1) || c2 != fhx_lower(c2) {
            fz_fail(71);
        }
        if c1 != fhx_lc[b >> 4] || c2 != fhx_lc[b & 15] {
            fz_fail(72);
        }
        i = i + 1;
    }
    let r = hex_decode(bufaddr(fhx_txt), k, bufaddr(fhx_dst), m);
    if r != m {
        fz_fail(73);
    }
    i = 0;
    while i < m fuel 32768 {
        if fhx_dst[i] != load8(a + i) {
            fz_fail(73);
        }
        i = i + 1;
    }
    // upper (selector bit 2) or mixed case
    let j = 0;
    while j < k fuel 65536 {
        let up = 1;
        if (sel & 4) == 0 {
            up = (load8(a + j / 2) >> (j % 8)) & 1;
        }
        if up == 1 {
            fhx_txt[j] = fhx_upper(fhx_txt[j]);
        }
        j = j + 1;
    }
    let r2 = hex_decode(bufaddr(fhx_txt), k, bufaddr(fhx_dst), m);
    if r2 != m {
        fz_fail(74);
    }
    i = 0;
    while i < m fuel 32768 {
        if fhx_dst[i] != load8(a + i) {
            fz_fail(74);
        }
        i = i + 1;
    }
    fhx_getcheck(bufaddr(fhx_txt), k, m);
    return 0;
}

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn fhx_mode3(sel: u64, t: u64, m: u64) -> u64 {
    let ok = fhx_rdec(t, m);
    let dn = (sel >> 2) % (m / 2 + 2);
    fhx_dst[dn] = 0x5a;
    let r = hex_decode(t, m, bufaddr(fhx_dst), dn);
    let want = 0;
    if ok == 1 && m / 2 <= dn {
        want = 1;
    }
    if (r != FHX_BAD) != (want == 1) {
        fz_fail(60);
    }
    if fhx_dst[dn] != 0x5a {
        fz_fail(75);
    }
    if want == 1 {
        if r != m / 2 {
            fz_fail(62);
        }
        let i = 0;
        while i < m / 2 fuel 65536 {
            if fhx_dst[i] != fhx_ref[i] {
                fz_fail(61);
            }
            i = i + 1;
        }
    }
    return 0;
}

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn fz_one(p: u64, n: u64) -> u64 {
    if n == 0 {
        return 0;
    }
    fhx_tables();
    let sel = load8(p);
    let t = p + 1;
    let m = n - 1;
    if m > FHX_MAXN {
        m = FHX_MAXN;
    }
    let mode = sel & 3;
    if mode == 0 {
        return fhx_mode0(t, m);
    }
    if mode == 1 {
        let cap = sel >> 2;
        if cap == 63 {
            cap = m / 2 + 1;
        }
        return fhx_getcheck(t, m, cap);
    }
    if mode == 2 {
        return fhx_mode2(sel, t, m);
    }
    return fhx_mode3(sel, t, m);
}
