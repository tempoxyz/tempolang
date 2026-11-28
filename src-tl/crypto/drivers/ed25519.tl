// Test driver for src-tl/crypto/ed25519.tl (build: tlc build0 rt.tl
// crypto/sha512.tl crypto/ed25519.tl crypto/drivers/ed25519.tl -o ed25519).
// One case per line on stdin (hex, '-' for an empty message):
//   p SK            prints PK
//   s SK MSG        prints PK SIG, and checks the signature verifies
//   v PK SIG MSG    prints ok or bad
//   n PK SIG NS MSG prints ok or bad for commonware's union_unique(NS, MSG)
//   m SK NS MSG     prints the ed25519_sign_ns signature, checked by
//                   ed25519_verify_ns
// A self-check failure prints MISMATCH and exits 1. "ed25519 bench K N"
// times N signs (K = s) or verifies (K = v) of a 64-byte message.

var edd_arg: [u8; 16];
var edd_bad: u64;

fn edd_hx(c: u64) -> u64 {
    if c >= '0' && c <= '9' {
        return c - '0';
    }
    if c >= 'a' && c <= 'f' {
        return c - 'a' + 10;
    }
    exit(4);
    return 0;
}

fn edd_nib(v: u64) -> u64 {
    if v < 10 {
        return '0' + v;
    }
    return 'a' + v - 10;
}

var edd_pos: u64;
var edd_n: u64;

// Decodes the next space-separated hex field of src at edd_pos into mem;
// sets edd_n to its byte count.
fn edd_field(mem: u64) -> u64 {
    while edd_pos < len && src[edd_pos] == ' ' fuel MAX_SRC {
        edd_pos = edd_pos + 1;
    }
    edd_n = 0;
    if edd_pos < len && src[edd_pos] == '-' {
        edd_pos = edd_pos + 1;
        return 0;
    }
    while edd_pos + 1 < len && src[edd_pos] != ' ' && src[edd_pos] != '\n' fuel MAX_SRC {
        store8(mem + edd_n, edd_hx(src[edd_pos]) * 16 + edd_hx(src[edd_pos + 1]));
        edd_n = edd_n + 1;
        edd_pos = edd_pos + 2;
    }
    return 0;
}

fn edd_hex(mem: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel MAX_SRC {
        put(edd_nib(load8(mem + i) >> 4));
        put(edd_nib(load8(mem + i) & 15));
        i = i + 1;
    }
    return 0;
}

fn edd_verdict(r: u64) -> u64 {
    if r == 0 {
        put('o'); put('k');
    } else {
        put('b'); put('a'); put('d');
    }
    put('\n');
    return 0;
}

fn edd_num(k: u64) -> u64 {
    argv(k, edd_arg, 0, 16);
    let n = 0;
    let j = 0;
    while edd_arg[j] >= '0' && edd_arg[j] <= '9' fuel 16 {
        n = n * 10 + edd_arg[j] - '0';
        j = j + 1;
    }
    return n;
}

fn ed25519_drv_main() -> u64 {
    let a = arena_alloc(64);
    let b = arena_alloc(64);
    let c = arena_alloc(64);
    let ns = arena_alloc(MAX_SRC);
    if argc() >= 4 {
        argv(2, edd_arg, 0, 16);
        let kind = edd_arg[0];
        let n = edd_num(3);
        let i = 0;
        while i < 32 fuel 32 {
            store8(a + i, i * 7 + 1);
            store8(ns + i, i);
            store8(ns + 32 + i, 255 - i);
            i = i + 1;
        }
        ed25519_pubkey(a, b);
        ed25519_sign(a, ns, 64, c);
        i = 0;
        while i < n fuel 100000000 {
            if kind == 's' {
                ed25519_sign(a, ns, 64, c);
            } else if ed25519_verify(b, ns, 64, c) != 0 {
                return 1;
            }
            i = i + 1;
        }
        return 0;
    }
    read_all();
    let msg = arena_alloc(MAX_SRC);
    edd_pos = 0;
    while edd_pos < len fuel MAX_SRC {
        let op = src[edd_pos];
        edd_pos = edd_pos + 1;
        if op == 'p' {
            edd_field(a);
            ed25519_pubkey(a, b);
            edd_hex(b, 32);
            put('\n');
        } else if op == 's' {
            edd_field(a);
            edd_field(msg);
            let n = edd_n;
            ed25519_sign(a, msg, n, c);
            ed25519_pubkey(a, b);
            edd_hex(b, 32);
            put(' ');
            edd_hex(c, 64);
            put('\n');
            if ed25519_verify(b, msg, n, c) != 0 {
                edd_bad = 1;
            }
        } else if op == 'v' {
            edd_field(a);
            let pn = edd_n;
            edd_field(b);
            let sn = edd_n;
            edd_field(msg);
            if pn != 32 || sn != 64 {
                edd_verdict(2);
            } else {
                edd_verdict(ed25519_verify(a, msg, edd_n, b));
            }
        } else if op == 'n' {
            edd_field(a);
            edd_field(b);
            edd_field(ns);
            let nn = edd_n;
            edd_field(msg);
            edd_verdict(ed25519_verify_ns(a, ns, nn, msg, edd_n, b));
        } else if op == 'm' {
            edd_field(a);
            edd_field(ns);
            let nn = edd_n;
            edd_field(msg);
            ed25519_sign_ns(a, ns, nn, msg, edd_n, c);
            edd_hex(c, 64);
            put('\n');
            ed25519_pubkey(a, b);
            if ed25519_verify_ns(b, ns, nn, msg, edd_n, c) != 0 {
                edd_bad = 1;
            }
        } else {
            exit(5);
        }
        while edd_pos < len && src[edd_pos] != '\n' fuel MAX_SRC {
            edd_pos = edd_pos + 1;
        }
        edd_pos = edd_pos + 1;
    }
    if edd_bad != 0 {
        put('M'); put('I'); put('S'); put('M'); put('A'); put('T'); put('C'); put('H'); put('\n');
        flush();
        return 1;
    }
    flush();
    return 0;
}
@legacy;
