// Signing driver (built from rt.tl crypto/sha256.tl crypto/secp256k1.tl
// crypto/secp256k1_sign.tl crypto/drivers/sign.tl): each stdin line is
// "key hash" in hex (64 digits each); prints r || s || recid as 130 hex
// digits, or "err N" with sign_hash's result.

var sd_pos: u64;

fn sd_hexval(c: u64) -> u64 {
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

fn sd_nib(v: u64) -> u64 {
    if v < 10 {
        return '0' + v;
    }
    return 'a' + v - 10;
}

// Parses 64 hex digits into 32 bytes at addr; returns 0 when malformed.
fn sd_hex32(addr: u64) -> u64 {
    while sd_pos < len && (src[sd_pos] == ' ' || src[sd_pos] == '\t') fuel MAX_SRC {
        sd_pos = sd_pos + 1;
    }
    let i = 0;
    while i < 32 fuel 32 {
        if sd_pos + 1 >= len {
            return 0;
        }
        let a = sd_hexval(src[sd_pos]);
        let b = sd_hexval(src[sd_pos + 1]);
        if a > 15 || b > 15 {
            return 0;
        }
        store8(addr + i, a * 16 + b);
        sd_pos = sd_pos + 2;
        i = i + 1;
    }
    return 1;
}

fn sign_drv_main() -> u64 {
    read_all();
    let key = arena_alloc(32);
    let hash = arena_alloc(32);
    let sig = arena_alloc(72);
    sd_pos = 0;
    while sd_pos < len fuel MAX_SRC {
        if src[sd_pos] == '\n' {
            sd_pos = sd_pos + 1;
            continue;
        }
        let ok = sd_hex32(key);
        if ok == 1 {
            ok = sd_hex32(hash);
        }
        if ok == 1 {
            let rc = sign_hash(hash, key, sig);
            if rc == 0 {
                let i = 0;
                while i < 65 fuel 65 {
                    let b = load8(sig + i);
                    put(sd_nib(b >> 4));
                    put(sd_nib(b & 15));
                    i = i + 1;
                }
            } else {
                put('e'); put('r'); put('r'); put(' ');
                put_num(rc);
            }
        } else {
            put('e'); put('r'); put('r'); put(' '); put('p');
        }
        put('\n');
        while sd_pos < len && src[sd_pos] != '\n' fuel MAX_SRC {
            sd_pos = sd_pos + 1;
        }
    }
    flush();
    return 0;
}
@legacy;
