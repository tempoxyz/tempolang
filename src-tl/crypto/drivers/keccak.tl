// Test and bench driver for src-tl/crypto/keccak.tl.
// Build: tlc build0 rt.tl crypto/keccak.tl crypto/keccak_f.tl
//        crypto/drivers/keccak.tl -o keccak
//
//   keccak            reads one hex message per line on stdin (an empty line
//                     is the empty message) and prints "k <keccak256> s
//                     <sha3-256>" per line. Each keccak256 is computed four
//                     ways (arena fast path, kmsg buffer path, and both with
//                     the reference permutation) plus once through the
//                     word-wise keccak256(src, n, dst) and once sponged
//                     over kst and keccak_permute; any disagreement prints
//                     "MISMATCH" and exits 1.
//   keccak bench N    hashes a 1 MiB arena buffer N times (one sponge per
//                     MiB) and prints the first digest (a profiling loop;
//                     tests/crypto/bench.sh measures rates).
//   keccak ref N      same with the reference permutation.
//   keccak small N    N keccak256 hashes of 64 bytes (a storage-slot key
//                     preimage), each over the previous digest.

var arg: [u8; 64];
var dig: [u8; 32];

fn hexv(c: u64) -> u64 {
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

fn hexdig(v: u64) -> u64 {
    if v < 10 {
        return '0' + v;
    }
    return 'a' + v - 10;
}

fn put_kout() -> u64 {
    let i = 0;
    while i < 32 fuel 32 {
        put(hexdig(kout[i] >> 4));
        put(hexdig(kout[i] & 15));
        i = i + 1;
    }
    return 0;
}

fn save_dig() -> u64 {
    let i = 0;
    while i < 32 fuel 32 {
        dig[i] = kout[i];
        i = i + 1;
    }
    return 0;
}

// keccak256(src, n, dst), the word-wise adapter, against dig.
fn same_adapter(mem: u64, n: u64, o: u64) -> u64 {
    keccak256(mem, n, o);
    let i = 0;
    while i < 32 fuel 32 {
        if load8(o + i) != dig[i] {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

// keccak256 sponged here over kst and keccak_permute (the path a caller
// with its own absorb takes, such as store/mpt.tl), against dig.
fn same_permute(mem: u64, n: u64) -> u64 {
    keccak_reset();
    let off = 0;
    while n - off >= KECCAK_RATE fuel KMSG_CAP {
        let j = 0;
        while j < 17 fuel 17 {
            kst[j] = kst[j] ^ load64(mem + off + 8 * j);
            j = j + 1;
        }
        keccak_permute();
        off = off + KECCAK_RATE;
    }
    let rem = n - off;
    let i = 0;
    while i < rem fuel KECCAK_RATE {
        kblk[i] = load8(mem + off + i);
        i = i + 1;
    }
    keccak_final(rem, 0x01);
    return same_dig();
}

fn same_dig() -> u64 {
    let i = 0;
    while i < 32 fuel 32 {
        if dig[i] != kout[i] {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

fn arg_num(i: u64) -> u64 {
    let n = argv(i, arg, 0, 64);
    let v = 0;
    let j = 0;
    while j < n fuel 64 {
        v = v * 10 + (arg[j] - '0');
        j = j + 1;
    }
    return v;
}

fn bench(n: u64, use_ref: u64) -> u64 {
    let size = 1048576;
    let buf = arena_alloc(size);
    let i = 0;
    while i < size / 8 fuel 131072 {
        store64(buf + 8 * i, wmul(i, 0x9e3779b97f4a7c15));
        i = i + 1;
    }
    k_use_ref = use_ref;
    i = 0;
    while i < n fuel 1000000 {
        keccak256_mem(buf, size);
        i = i + 1;
    }
    put_kout();
    put('\n');
    flush();
    return 0;
}

fn small(n: u64) -> u64 {
    let buf = arena_alloc(64);
    let i = 0;
    while i < n fuel 100000000 {
        keccak256_mem(buf, 64);
        let j = 0;
        while j < 4 fuel 4 {
            store64(buf + 8 * j, kst[j]);
            j = j + 1;
        }
        i = i + 1;
    }
    put_kout();
    put('
');
    flush();
    return 0;
}

fn keccak_drv_main() -> u64 {
    if argc() >= 3 {
        argv(1, arg, 0, 64);
        if arg[0] == 'b' {
            return bench(arg_num(2), 0);
        }
        if arg[0] == 's' {
            return small(arg_num(2));
        }
        return bench(arg_num(2), 1);
    }
    read_all();
    let mem = arena_alloc(MAX_SRC);
    let ko = arena_alloc(32);
    let pos = 0;
    let bad = 0;
    while pos < len fuel MAX_SRC {
        let e = pos;
        while e < len && src[e] != '\n' fuel MAX_SRC {
            e = e + 1;
        }
        let n = (e - pos) / 2;
        if n > KMSG_CAP {
            exit(5);
        }
        let i = 0;
        while i < n fuel KMSG_CAP {
            let b = hexv(src[pos + 2 * i]) * 16 + hexv(src[pos + 2 * i + 1]);
            store8(mem + i, b);
            kmsg[i] = b;
            i = i + 1;
        }
        k_use_ref = 0;
        keccak256_mem(mem, n);
        save_dig();
        keccak256_buf(0, n);
        bad = bad + 1 - same_dig();
        bad = bad + 1 - same_adapter(mem, n, ko);
        bad = bad + 1 - same_permute(mem, n);
        k_use_ref = 1;
        keccak256_mem(mem, n);
        bad = bad + 1 - same_dig();
        keccak256_buf(0, n);
        bad = bad + 1 - same_dig();
        k_use_ref = 0;
        put('k');
        put(' ');
        put_kout();
        sha3_256_mem(mem, n);
        put(' ');
        put('s');
        put(' ');
        put_kout();
        put('\n');
        pos = e + 1;
    }
    if bad != 0 {
        put('M');
        put('I');
        put('S');
        put('M');
        put('A');
        put('T');
        put('C');
        put('H');
        put('\n');
        flush();
        return 1;
    }
    flush();
    return 0;
}
@legacy;
