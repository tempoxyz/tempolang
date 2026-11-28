var drv_mode: u64;
// ecrecover driver (built from rt.tl crypto/keccak.tl crypto/keccak_f.tl
// crypto/secp256k1.tl crypto/ecrecover.tl crypto/drivers/ecrecover.tl):
// each stdin line is "hash r s recid" with
// hash, r, s in hex (up to 64 digits, optional 0x) and recid in decimal
// (0, 1, 2, 3, or v = 27, 28). Prints X || Y as 128 hex digits, or "fail".
// With any argument it appends " low" or " high" for s (EIP-2), and with
// the argument "addr" also " " and the recovered address (40 hex digits,
// keccak256(X || Y)[12..32], through ecrecover.tl). With "pre" it runs
// the 128-byte precompile input format instead (see drv_pre).

var drv_pos: u64;
var drv_arg: [u8; 16];

fn drv_skip() -> u64 {
    while drv_pos < len && (src[drv_pos] == ' ' || src[drv_pos] == '\t' || src[drv_pos] == '\r') fuel MAX_SRC {
        drv_pos = drv_pos + 1;
    }
    return 0;
}

fn drv_hexval(c: u64) -> u64 {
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

// Parses a hex token into slot d; returns 0 when malformed.
fn drv_hex(d: u64) -> u64 {
    drv_skip();
    if drv_pos + 1 < len && src[drv_pos] == '0' && (src[drv_pos + 1] == 'x' || src[drv_pos + 1] == 'X') {
        drv_pos = drv_pos + 2;
    }
    let s = drv_pos;
    while drv_pos < len && drv_hexval(src[drv_pos]) < 16 fuel MAX_SRC {
        drv_pos = drv_pos + 1;
    }
    let n = drv_pos - s;
    if n == 0 || n > 64 {
        return 0;
    }
    let i = 0;
    while i < 8 fuel 8 {
        skf[d * 8 + i] = 0;
        i = i + 1;
    }
    i = 0;
    while i < n fuel 64 {
        let q = n - 1 - i;
        let dv = drv_hexval(src[s + i]) & 15;
        skf[d * 8 + q / 8] = skf[d * 8 + q / 8] | (dv << (4 * (q % 8)));
        i = i + 1;
    }
    return 1;
}

fn drv_dec() -> u64 {
    drv_skip();
    let v = 0;
    let n = 0;
    while drv_pos < len && src[drv_pos] >= '0' && src[drv_pos] <= '9' && n < 18 fuel 32 {
        v = v * 10 + (src[drv_pos] - '0');
        drv_pos = drv_pos + 1;
        n = n + 1;
    }
    if n == 0 {
        return 1000;
    }
    return v;
}

fn drv_put_hex(a: u64) -> u64 {
    let k = 0;
    while k < 8 fuel 8 {
        let x = skf[a * 8 + 7 - k];
        let j = 0;
        while j < 8 fuel 8 {
            let nib = (x >> (28 - 4 * j)) & 15;
            if nib < 10 {
                put('0' + nib);
            } else {
                put('a' + nib - 10);
            }
            j = j + 1;
        }
        k = k + 1;
    }
    return 0;
}

fn drv_nib(v: u64) -> u64 {
    if v < 10 {
        return '0' + v;
    }
    return 'a' + v - 10;
}

fn drv_put_str(s0: u64) -> u64 {
    if s0 == 0 {
        put('f');
        put('a');
        put('i');
        put('l');
    }
    return 0;
}


// Precompile mode (argument "pre"): each stdin line is the raw precompile
// input in hex (any length; "-" for empty); prints the output in hex (64
// digits) or "-" for empty output.
fn drv_pre() -> u64 {
    drv_pos = 0;
    while drv_pos < len fuel MAX_SRC {
        drv_skip();
        if drv_pos < len && src[drv_pos] == '\n' {
            drv_pos = drv_pos + 1;
            continue;
        }
        let i = 0;
        while i < 128 fuel 128 {
            ec_pin[i] = 0;
            i = i + 1;
        }
        let n = 0;
        while drv_pos + 1 < len && drv_hexval(src[drv_pos]) < 16 && drv_hexval(src[drv_pos + 1]) < 16 fuel MAX_SRC {
            if n < 128 {
                ec_pin[n] = drv_hexval(src[drv_pos]) * 16 + drv_hexval(src[drv_pos + 1]);
            }
            n = n + 1;
            drv_pos = drv_pos + 2;
        }
        if ecrecover_precompile() == 32 {
            i = 0;
            while i < 32 fuel 32 {
                put(drv_nib(ec_pout[i] >> 4));
                put(drv_nib(ec_pout[i] & 15));
                i = i + 1;
            }
        } else {
            put('-');
        }
        put('\n');
        while drv_pos < len && src[drv_pos] != '\n' fuel MAX_SRC {
            drv_pos = drv_pos + 1;
        }
    }
    flush();
    return 0;
}

fn ecrecover_drv_main() -> u64 {
    sk_init();
    read_all();
    let flag = drv_mode != 0;
    let addr = 0;
    if flag {
        drv_arg[0] = drv_mode;
        addr = drv_arg[0] == 'a';
        if drv_arg[0] == 'p' {
            return drv_pre();
        }
    }
    drv_pos = 0;
    while drv_pos < len fuel MAX_SRC {
        drv_skip();
        if drv_pos < len && src[drv_pos] == '\n' {
            drv_pos = drv_pos + 1;
            continue;
        }
        let ok = drv_hex(EC_Z);
        if ok == 1 {
            ok = drv_hex(EC_R);
        }
        if ok == 1 {
            ok = drv_hex(EC_S);
        }
        let v = drv_dec();
        if v == 27 || v == 28 {
            v = v - 27;
        }
        if ok == 1 {
            ok = ec_recover(v);
        }
        if ok == 1 {
            drv_put_hex(EC_QX);
            drv_put_hex(EC_QY);
        } else {
            drv_put_str(0);
        }
        if flag {
            if ec_low_s == 1 {
                put(' '); put('l'); put('o'); put('w');
            } else {
                put(' '); put('h'); put('i'); put('g'); put('h');
            }
        }
        if addr && ok == 1 {
            sk_store_be(EC_QX, 0);
            sk_store_be(EC_QY, 32);
            ec_hash_address();
            put(' ');
            let i = 0;
            while i < 20 fuel 20 {
                let b = ec_addr[i];
                put(drv_nib(b >> 4));
                put(drv_nib(b & 15));
                i = i + 1;
            }
        }
        put('\n');
        while drv_pos < len && src[drv_pos] != '\n' fuel MAX_SRC {
            drv_pos = drv_pos + 1;
        }
    }
    flush();
    return 0;
}
@legacy;
