// ecrecover throughput (built from rt.tl crypto/keccak.tl crypto/keccak_f.tl
// crypto/secp256k1.tl crypto/ecrecover.tl crypto/x86_jit.tl
// crypto/secp256k1_jit.tl crypto/drivers/ecrecover_bench.tl):
// stdin holds "hash r s v" lines (tests/crypto/secp256k1/frozen/bench.txt);
// the lines that recover are cycled through ecrecover_address (public key
// recovery plus the keccak address) for N calls (argument 1, default 2000),
// seven times, and "bench ecrecover <best> <median> /s" is printed, in
// process CPU time (clock_gettime CLOCK_PROCESS_CPUTIME_ID), so a loaded
// host slows it less than wall time would. A second argument "jit" runs on
// secp256k1_jit.tl's generated code ("bench ecrecover-jit ...").

var eb_ts: [u8; 16];
var eb_arg: [u8; 24];
var eb_r: [u64; 7];
var eb_pos: u64;

fn eb_now() -> u64 {
    if syscall6(228, 2, bufaddr(eb_ts), 0, 0, 0, 0) != 0 {
        exit(90);
    }
    let p = bufaddr(eb_ts);
    return load64(p) * 1000000000 + load64(p + 8);
}

fn eb_hexv(c: u64) -> u64 {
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

fn eb_skip() -> u64 {
    while eb_pos < len && (src[eb_pos] == ' ' || src[eb_pos] == '\t' || src[eb_pos] == '\r') fuel MAX_SRC {
        eb_pos = eb_pos + 1;
    }
    return 0;
}

// Hex token (<= 64 digits) -> 32 big-endian bytes at a; 0 when malformed.
fn eb_hex(a: u64) -> u64 {
    eb_skip();
    let s = eb_pos;
    while eb_pos < len && eb_hexv(src[eb_pos]) < 16 fuel MAX_SRC {
        eb_pos = eb_pos + 1;
    }
    let n = eb_pos - s;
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
        store8(o, load8(o) | (eb_hexv(src[s + i]) << (4 * (q % 2))));
        i = i + 1;
    }
    return 1;
}

fn eb_dec() -> u64 {
    eb_skip();
    let v = 0;
    let n = 0;
    while n < 20 && eb_pos < len && src[eb_pos] >= '0' && src[eb_pos] <= '9' fuel 20 {
        n = n + 1;
        v = v * 10 + src[eb_pos] - '0';
        eb_pos = eb_pos + 1;
    }
    return v;
}

fn eb_eol() -> u64 {
    while eb_pos < len && src[eb_pos] != '\n' fuel MAX_SRC {
        eb_pos = eb_pos + 1;
    }
    eb_pos = eb_pos + 1;
    return 0;
}

// Sorts eb_r and prints "<label> <best> <median>" as calls per second.
fn eb_report(n: u64) -> u64 {
    let a = 0;
    while a < 7 fuel 7 {
        let b = a + 1;
        while b < 7 fuel 7 {
            if eb_r[b] < eb_r[a] {
                let x = eb_r[a];
                eb_r[a] = eb_r[b];
                eb_r[b] = x;
            }
            b = b + 1;
        }
        a = a + 1;
    }
    put_num(n * 1000000000 / eb_r[0]);
    put(' ');
    put_num(n * 1000000000 / eb_r[3]);
    return 0;
}

fn eb_load(e: u64) -> u64 {
    let i = 0;
    while i < 96 fuel 96 {
        ec_in[i] = load8(e + i);
        i = i + 1;
    }
    return 0;
}

fn main() -> u64 {
    read_all();
    let n = 2000;
    if argc() >= 2 {
        argv(1, eb_arg, 0, 24);
        n = 0;
        let j = 0;
        while eb_arg[j] >= '0' && eb_arg[j] <= '9' fuel 24 {
            n = n * 10 + eb_arg[j] - '0';
            j = j + 1;
        }
    }
    let jit = 0;
    if argc() >= 3 {
        argv(2, eb_arg, 0, 24);
        if eb_arg[0] == 'j' {
            jit = secp256k1_use_jit();
        }
    }
    let base = arena_alloc(104 * 4096);
    let cnt = 0;
    while eb_pos < len && cnt < 4096 fuel 1000000 {
        let e = base + 104 * cnt;
        let k = eb_hex(e) + eb_hex(e + 32) + eb_hex(e + 64);
        let v = eb_dec();
        eb_eol();
        if k == 3 {
            store8(e + 96, v);
            eb_load(e);
            if ecrecover_address(v) == 1 {
                cnt = cnt + 1;
            }
        }
    }
    if cnt == 0 {
        exit(4);
    }
    let run = 0;
    while run < 7 fuel 7 {
        let t0 = eb_now();
        let i = 0;
        let j = 0;
        while i < n fuel 1000000000 {
            let e = base + 104 * j;
            eb_load(e);
            if ecrecover_address(load8(e + 96)) != 1 {
                exit(5);
            }
            j = j + 1;
            if j == cnt {
                j = 0;
            }
            i = i + 1;
        }
        eb_r[run] = eb_now() - t0;
        run = run + 1;
    }
    put('b'); put('e'); put('n'); put('c'); put('h'); put(' ');
    put('e'); put('c'); put('r'); put('e'); put('c'); put('o'); put('v'); put('e'); put('r');
    if jit == 1 {
        put('-'); put('j'); put('i'); put('t');
    }
    put(' ');
    eb_report(n);
    put(' '); put('/'); put('s'); put(' ');
    put_num(n);
    put(' '); put('c'); put('a'); put('l'); put('l'); put('s'); put(' ');
    put_num(cnt);
    put(' '); put('k'); put('e'); put('y'); put('s');
    put('\n');
    flush();
    return 0;
}
@legacy;
