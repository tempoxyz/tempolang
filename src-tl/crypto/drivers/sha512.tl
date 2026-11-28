// Test driver for src-tl/crypto/sha512.tl (build: tlc build0 rt.tl
// crypto/sha512.tl crypto/drivers/sha512.tl -o sha512). One hex message per
// line on stdin (empty line = empty message); prints its SHA-512, computed
// both in one call and streamed in pieces of 1, 7, 64 and 65 bytes; any
// disagreement prints MISMATCH and exits 1. "sha512 bench N" hashes 1 MiB
// N times.

var s5d_arg: [u8; 16];
var s5d_first: [u8; 64];

fn s5d_hx(c: u64) -> u64 {
    if c >= '0' && c <= '9' {
        return c - '0';
    }
    if c >= 'a' && c <= 'f' {
        return c - 'a' + 10;
    }
    exit(4);
    return 0;
}

fn s5d_nib(v: u64) -> u64 {
    if v < 10 {
        return '0' + v;
    }
    return 'a' + v - 10;
}

fn s5d_streamed(mem: u64, n: u64, piece: u64) -> u64 {
    sha512_init();
    let p = 0;
    while p < n fuel MAX_SRC {
        let k = piece;
        if n - p < k {
            k = n - p;
        }
        sha512_update(mem + p, k);
        p = p + k;
    }
    sha512_final();
    let i = 0;
    while i < 64 fuel 64 {
        if s5out[i] != s5d_first[i] {
            return 1;
        }
        i = i + 1;
    }
    return 0;
}

fn sha512_drv_main() -> u64 {
    if argc() >= 3 {
        argv(2, s5d_arg, 0, 16);
        let n = 0;
        let j = 0;
        while s5d_arg[j] >= '0' && s5d_arg[j] <= '9' fuel 16 {
            n = n * 10 + s5d_arg[j] - '0';
            j = j + 1;
        }
        let buf = arena_alloc(1048576);
        let i = 0;
        while i < n fuel 100000 {
            sha512_mem(buf, 1048576);
            i = i + 1;
        }
        return 0;
    }
    read_all();
    let mem = arena_alloc(MAX_SRC);
    let pos = 0;
    let bad = 0;
    while pos < len fuel MAX_SRC {
        let e = pos;
        while e < len && src[e] != '\n' fuel MAX_SRC {
            e = e + 1;
        }
        let n = (e - pos) / 2;
        let i = 0;
        while i < n fuel MAX_SRC {
            store8(mem + i, s5d_hx(src[pos + 2 * i]) * 16 + s5d_hx(src[pos + 2 * i + 1]));
            i = i + 1;
        }
        sha512_mem(mem, n);
        i = 0;
        while i < 64 fuel 64 {
            s5d_first[i] = s5out[i];
            put(s5d_nib(s5out[i] >> 4));
            put(s5d_nib(s5out[i] & 15));
            i = i + 1;
        }
        put('\n');
        bad = bad + s5d_streamed(mem, n, 1) + s5d_streamed(mem, n, 7) + s5d_streamed(mem, n, 64) + s5d_streamed(mem, n, 65);
        pos = e + 1;
    }
    if bad != 0 {
        put('M'); put('I'); put('S'); put('M'); put('A'); put('T'); put('C'); put('H'); put('\n');
        flush();
        return 1;
    }
    flush();
    return 0;
}
@legacy;
