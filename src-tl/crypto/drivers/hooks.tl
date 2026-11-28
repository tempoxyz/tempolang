// Driver for src-tl/crypto/hooks.tl (build: rt.tl crypto/keccak.tl
// crypto/keccak_f.tl crypto/sha256.tl crypto/secp256k1.tl
// crypto/ecrecover.tl crypto/hooks.tl crypto/drivers/hooks.tl). Each stdin
// line is "HASH PARITY R S" (hex 64, decimal, hex 64, hex 64); prints
// secp256k1_recover's status and, on 0, the 40-hex-digit address.

var hp: u64;

fn hk_hexv(c: u64) -> u64 {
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

fn hk_skip() -> u64 {
    while hp < len && src[hp] == ' ' fuel MAX_SRC {
        hp = hp + 1;
    }
    if hp + 1 < len && src[hp] == '0' && src[hp + 1] == 'x' {
        hp = hp + 2;
    }
    return 0;
}

// 32 big-endian bytes from 64 hex digits into arena dst.
fn hk_word(dst: u64) -> u64 {
    hk_skip();
    let i = 0;
    while i < 32 fuel 32 {
        store8(dst + i, hk_hexv(src[hp]) * 16 + hk_hexv(src[hp + 1]));
        hp = hp + 2;
        i = i + 1;
    }
    return 0;
}

fn hk_nib(v: u64) -> u64 {
    if v < 10 {
        return '0' + v;
    }
    return 'a' + v - 10;
}

fn hooks_drv_main() -> u64 {
    read_all();
    let m = arena_alloc(160);
    hp = 0;
    while hp < len fuel MAX_SRC {
        hk_word(m);
        hk_skip();
        let v = src[hp] - '0';
        hp = hp + 1;
        hk_word(m + 32);
        hk_word(m + 64);
        let st = secp256k1_recover(m, v, m + 32, m + 64, m + 96);
        put_num(st);
        if st == 0 {
            put(' ');
            let i = 0;
            while i < 20 fuel 20 {
                put(hk_nib(load8(m + 96 + i) >> 4));
                put(hk_nib(load8(m + 96 + i) & 15));
                i = i + 1;
            }
        }
        put('\n');
        while hp < len && src[hp] != '\n' fuel MAX_SRC {
            hp = hp + 1;
        }
        hp = hp + 1;
    }
    flush();
    return 0;
}
@legacy;
