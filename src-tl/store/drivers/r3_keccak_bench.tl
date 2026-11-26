// r3_keccak_bench.tl: keccak-256 per core at the trie's message sizes
// (docs/ENGINE.md 8, "keccak-256 per core (32-532 B)"), single thread.
//
//   r3_keccak_bench          250 ms per measurement (KB_MS)
//
// Modes, each at 32, 64, 100, 136, 200, 272, 400 and 532 bytes:
//   ref1     store/mpt.tl's st_keccak256 one message at a time on the
//            generic permutation (keccak_use_generic: ct_keccak_f)
//   refmany  crypto/keccak.tl's keccak256_many without the JIT (its
//            fallback: crypto's keccak256 one at a time, ct_keccak_f)
//   jit1     st_keccak256 one at a time after keccak_use_jit() (the
//            generated code, keccak256_jit; how exec/pc_jit.tl runs it)
//   many     keccak256_many over batches of 4096 messages after
//            keccak_use_jit() (8 messages per pass when cpuid has AVX-512)
// Each measurement hashes 4096 distinct messages of the size (536-byte
// stride) round after round until MS have passed on CLOCK_MONOTONIC, three
// times, one line per repeat:
//   kbench mode=M size=B rep=R n=N ns_per_hash=X perms_per_hash=P
//          ns_per_perm=Y mb_s=Z
// (P = ceil((B + 1) / 136), the permutations one message takes; X and Y
// with two decimals). Before timing: keccak256("") and keccak256("abc")
// against their published digests in both modes, and at every size
// keccak256_many's digests against st_keccak256's; exit 1 on a mismatch.
// Build and run: scripts/engine/keccak_bench.sh.

const KB_N = 4096;
const KB_STRIDE = 536;
const KB_MAXLEN = 532;
const KB_MS = 250;                // per measurement (argv is not checked yet)

var kb_msg: [u8; 2195456];        // KB_N messages, KB_STRIDE apart
var kb_src: [u8; 32768];          // KB_N words each
var kb_len: [u8; 32768];
var kb_dst: [u8; 32768];
var kb_out: [u8; 131072];         // KB_N digests
var kb_chk: [u8; 131072];
var kb_one: [u8; 32];
var kb_ts: [u8; 16];
var kb_sizes: [u64; 8];
var kb_rng: u64;
var kb_ms: u64;
var kb_words: [u8; 160] = "kbench mode=| size=| rep=| n=| ns_per_hash=| perms_per_hash=| ns_per_perm=| mb_s=|ref1|refmany|jit1|many|kbench jit_fn=| avx=| jit8=|kbench FAIL |";

// Word k of kb_words ('|'-separated).
fn kb_word(k: u64) -> u64 {
    let i = 0;
    let w = 0;
    while i < 160 && w < k fuel 160 {
        if kb_words[i] == '|' {
            w = w + 1;
        }
        i = i + 1;
    }
    while i < 160 && kb_words[i] != '|' fuel 160 {
        put(kb_words[i]);
        i = i + 1;
    }
    return 0;
}

// CLOCK_MONOTONIC in nanoseconds.
fn kb_ns() -> u64 {
    if syscall6(228, 1, bufaddr(kb_ts), 0, 0, 0, 0) != 0 {
        exit(90);
    }
    let s = load64(bufaddr(kb_ts));
    let ns = load64(bufaddr(kb_ts) + 8);
    if s > 18000000000 || ns >= 1000000000 {
        exit(91);
    }
    return s * 1000000000 + ns;
}

fn kb_next() -> u64 {
    let x = kb_rng;
    x = x ^ (x << 13);
    x = x ^ (x >> 7);
    x = x ^ (x << 17);
    kb_rng = x;
    return x;
}

// v / 100 with two decimals.
fn kb_fix(v: u64) -> u64 {
    put_num(v / 100);
    put('.');
    put('0' + (v / 10) % 10);
    return put('0' + v % 10);
}

fn kb_fail(k: u64) -> u64 {
    kb_word(15);
    put_num(k);
    put('\n');
    flush();
    exit(1);
    return 1;
}

// The KB_N messages' addresses, lengths (sz) and digest slots, the arrays
// keccak256_many reads.
fn kb_setup(sz: u64) -> u64 {
    let i = 0;
    while i < KB_N fuel 4096 {
        store64(bufaddr(kb_src) + 8 * i, bufaddr(kb_msg) + i * KB_STRIDE);
        store64(bufaddr(kb_len) + 8 * i, sz);
        store64(bufaddr(kb_dst) + 8 * i, bufaddr(kb_out) + i * 32);
        i = i + 1;
    }
    return 0;
}

// One round: every message once, single (st_keccak256) or batched.
fn kb_round(sz: u64, many: u64) -> u64 {
    if sz > KB_MAXLEN {
        return kb_fail(2);
    }
    if many == 1 {
        return keccak256_many(KB_N, bufaddr(kb_src), bufaddr(kb_len), bufaddr(kb_dst));
    }
    let i = 0;
    while i < KB_N fuel 4096 {
        st_keccak256(bufaddr(kb_msg) + i * KB_STRIDE, sz, bufaddr(kb_out) + i * 32);
        i = i + 1;
    }
    return 0;
}

// The 32 bytes at kb_one equal the little-endian words w0..w3.
fn kb_vec_eq(w0: u64, w1: u64, w2: u64, w3: u64) -> u64 {
    if load64(bufaddr(kb_one)) != w0 || load64(bufaddr(kb_one) + 8) != w1 || load64(bufaddr(kb_one) + 16) != w2 || load64(bufaddr(kb_one) + 24) != w3 {
        return 0;
    }
    return 1;
}

// keccak256("") and keccak256("abc") in the current mode, through
// st_keccak256 and keccak256_many.
fn kb_vectors(code: u64) -> u64 {
    st_keccak256(bufaddr(kb_msg), 0, bufaddr(kb_one));
    if kb_vec_eq(0x3c23f7860146d2c5, 0xc003c7dcb27d7e92, 0x3b2782ca53b600e5, 0x70a4855d04d8fa7b) == 0 {
        kb_fail(code);
    }
    kb_msg[0] = 'a';
    kb_msg[1] = 'b';
    kb_msg[2] = 'c';
    st_keccak256(bufaddr(kb_msg), 3, bufaddr(kb_one));
    if kb_vec_eq(0x4fa945ea7a65034e, 0x67d6c826a87bd4c7, 0x36a0643ae3e6d1c0, 0x456c2da18ff544ec) == 0 {
        kb_fail(code + 1);
    }
    kb_setup(3);
    kb_round(3, 1);
    let i = 0;
    while i < 32 fuel 32 {
        kb_one[i] = kb_out[i];
        i = i + 1;
    }
    if kb_vec_eq(0x4fa945ea7a65034e, 0x67d6c826a87bd4c7, 0x36a0643ae3e6d1c0, 0x456c2da18ff544ec) == 0 {
        kb_fail(code + 2);
    }
    return 0;
}

// keccak256_many's digests equal st_keccak256's at size sz.
fn kb_cross(sz: u64, code: u64) -> u64 {
    kb_setup(sz);
    kb_round(sz, 0);
    let i = 0;
    while i < 131072 fuel 131072 {
        kb_chk[i] = kb_out[i];
        kb_out[i] = 0;
        i = i + 1;
    }
    kb_round(sz, 1);
    i = 0;
    while i < 131072 fuel 131072 {
        if kb_chk[i] != kb_out[i] {
            kb_fail(code);
        }
        i = i + 1;
    }
    return 0;
}

// One measurement: rounds until kb_ms milliseconds have passed; prints
// its line.
fn kb_measure(mode: u64, sz: u64, rep: u64) -> u64 {
    let many = 0;
    if mode == 1 || mode == 3 {
        many = 1;
    }
    let ms = kb_ms;
    if sz > KB_MAXLEN || mode > 3 || ms > 100000 {
        return kb_fail(5);
    }
    kb_setup(sz);
    kb_round(sz, many);
    let target = ms * 1000000;
    let n = 0;
    let t0 = kb_ns();
    let el = 0;
    while el < target && n < 1000000000000 fuel 1099511627776 {
        kb_round(sz, many);
        n = n + KB_N;
        let t = kb_ns();
        if t < t0 {
            return kb_fail(3);
        }
        el = t - t0;
    }
    if n == 0 || el == 0 || el > 100000000000000 || n > 1000000000000 {
        return kb_fail(4);
    }
    let perms = (sz + 1 + 135) / 136;
    let x100 = el * 100 / n;
    kb_word(0);
    kb_word(8 + mode);
    kb_word(1);
    put_num(sz);
    kb_word(2);
    put_num(rep);
    kb_word(3);
    put_num(n);
    kb_word(4);
    kb_fix(x100);
    kb_word(5);
    put_num(perms);
    kb_word(6);
    kb_fix(x100 / perms);
    kb_word(7);
    // bytes per microsecond: MB/s
    put_num(n / 1000 * sz * 1000000 / el);
    put('\n');
    flush();
    return 0;
}

// Every size, three repeats each, in mode (0 ref1, 1 refmany, 2 jit1,
// 3 many).
fn kb_mode(mode: u64) -> u64 {
    let rep = 1;
    while rep <= 3 fuel 3 {
        let s = 0;
        while s < 8 fuel 8 {
            kb_measure(mode, kb_sizes[s], rep);
            s = s + 1;
        }
        rep = rep + 1;
    }
    return 0;
}

// The messages: the same random bytes in both modes.
fn kb_fill() -> u64 {
    kb_rng = 0x9E3779B97F4A7C15;
    let i = 0;
    while i < 2195456 fuel 2195456 {
        kb_msg[i] = kb_next() & 255;
        i = i + 1;
    }
    return 0;
}

fn kb_phase(m0: u64, code: u64) -> u64 {
    kb_vectors(code);
    kb_fill();
    let s = 0;
    while s < 8 fuel 8 {
        kb_cross(kb_sizes[s], code + 10 + s);
        s = s + 1;
    }
    kb_mode(m0);
    kb_mode(m0 + 1);
    return 0;
}

fn main() -> u64 {
    kb_ms = KB_MS;
    kb_sizes[0] = 32;
    kb_sizes[1] = 64;
    kb_sizes[2] = 100;
    kb_sizes[3] = 136;
    kb_sizes[4] = 200;
    kb_sizes[5] = 272;
    kb_sizes[6] = 400;
    kb_sizes[7] = 532;
    keccak_init();
    keccak_use_generic();
    kb_phase(0, 10);
    keccak_use_jit();
    kb_word(12);
    put_num(k_jit_fn != 0);
    kb_word(13);
    put_num(k_jit_avx != 0);
    kb_word(14);
    put_num(k_jit8 != 0);
    put('\n');
    flush();
    kb_phase(2, 30);
    return 0;
}
