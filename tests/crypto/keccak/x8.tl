// Exercise keccak256_many (the API used by v2i_hash), not a test sponge.
// Every batch has eight distinct inputs: the mixed batch includes the one
// possible empty input, and same-size random batches differ in byte zero.
const K8T_MAX = 4216;
var k8t_msg: [u8; 8 * K8T_MAX];
var k8t_srcs: [u8; 64];
var k8t_lens: [u8; 64];
var k8t_dsts: [u8; 64];
var k8t_got: [u8; 256];
var k8t_ref: [u8; 256];
var k8t_rng: u64;
var k8t_avx: u64;
var k8t_batches: u64;
var k8t_short_batches: u64;

// The Ethereum Keccak-256 rows in published.txt, in lane order.
var k8t_empty: [u8; 64] = "c5d2460186f7233c927e7db2dcc703c0e500b653ca82273b7bfad8045d85a470";
var k8t_abc: [u8; 64] = "4e03657aea45a94fc7d47ba826c8d667c0d1e6e33a64a036ec44f58fa12d6c45";
var k8t_list: [u8; 64] = "1dcc4de8dec75d7aab85b567b6ccd41ad312451b948a7413f0a142fd40d49347";
var k8t_str: [u8; 64] = "56e81f171bcc55a6ff8345e692c0f86e5b48e01b996cadc001622fb5e363b421";

var k8t_label: [u8; 16] = "keccak x8: ";
var k8t_init: [u8; 56] = "FAIL: feature probe passed but x8 setup failed\n";
var k8t_kat: [u8; 56] = "FAIL: scalar known answer in lane ";
var k8t_route: [u8; 56] = "FAIL: generated x8 page did not run, batch length ";
var k8t_diff: [u8; 56] = "FAIL: scalar mismatch, input length ";
var k8t_lane: [u8; 16] = ", lane ";
var k8t_skip: [u8; 64] = "SKIP AVX-512 (CPU/OS); scalar fallback: ";
var k8t_ok: [u8; 56] = "AVX-512 x8: ";
var k8t_many_text: [u8; 48] = " batches through import keccak256_many, ";
var k8t_short_text: [u8; 48] = " through keccak256_many_short; ";
var k8t_end: [u8; 56] = " scalar comparisons, 4 published vectors, 0 mismatches\n";

@span(p, n) fn k8t_puts(p: u64, n: u64) -> u64 {
    let i = 0;
    while i < n && load8(p + i) != 0 fuel 64 {
        put(load8(p + i));
        i = i + 1;
    }
    return 0;
}

fn k8t_hex(c: u64) -> u64 {
    if c >= 'a' && c <= 'f' {
        return c - 'a' + 10;
    }
    if c >= '0' && c <= '9' {
        return c - '0';
    }
    return 256;
}

@span(hex, 64) fn k8t_known(hex: u64) -> u64 {
    let j = 0;
    while j < 32 fuel 32 {
        let b = (k8t_hex(load8(hex + 2 * j)) << 4) | k8t_hex(load8(hex + 2 * j + 1));
        if kout[j] != b {
            return 0;
        }
        j = j + 1;
    }
    return 1;
}

@pre(lane < 8 && n <= K8T_MAX) fn k8t_fill(lane: u64, n: u64) -> u64 {
    let p = bufaddr(k8t_msg) + lane * K8T_MAX;
    let l = n;
    let known = n == 0 && lane < 4;
    if n == 0 {
        // Deliberately unsorted, with lanes finishing at different steps.
        if lane == 0 { l = 0; }
        if lane == 1 {
            l = 3;
            store8(p, 'a'); store8(p + 1, 'b'); store8(p + 2, 'c');
        }
        if lane == 2 { l = 1; store8(p, 0xc0); }
        if lane == 3 { l = 1; store8(p, 0x80); }
        if lane == 4 { l = 272; }
        if lane == 5 { l = 135; }
        if lane == 6 { l = 137; }
        if lane == 7 { l = 1; }
    }
    if known == 0 {
        let j = 0;
        while j < l fuel K8T_MAX {
            k8t_rng = wadd(wmul(k8t_rng, 6364136223846793005), 1442695040888963407);
            store8(p + j, (k8t_rng >> 56) & 255);
            j = j + 1;
        }
        store8(p, lane);  // guarantee distinct messages even at length 1
    }
    store64(bufaddr(k8t_srcs) + 8 * lane, p);
    store64(bufaddr(k8t_lens) + 8 * lane, l);
    store64(bufaddr(k8t_dsts) + 8 * lane, bufaddr(k8t_got) + 32 * lane);

    keccak256_mem(p, l); // k_use_ref selects the scalar spec permutation
    if known != 0 &&
       ((lane == 0 && k8t_known(bufaddr(k8t_empty)) == 0)
        || (lane == 1 && k8t_known(bufaddr(k8t_abc)) == 0)
        || (lane == 2 && k8t_known(bufaddr(k8t_list)) == 0)
        || (lane == 3 && k8t_known(bufaddr(k8t_str)) == 0)) {
        k8t_puts(bufaddr(k8t_kat), 56);
        put_num(lane);
        put('\n');
        return 1;
    }
    let j = 0;
    while j < 32 fuel 32 {
        k8t_ref[32 * lane + j] = kout[j];
        j = j + 1;
    }
    return 0;
}

@pre(n <= K8T_MAX) fn k8t_check(n: u64, short: u64) -> u64 {
    let i = 0;
    while i < 256 fuel 256 {
        k8t_got[i] = k8t_ref[i] ^ 255;
        i = i + 1;
    }
    // Word zero is only counted down to zero by the generated page. A
    // scalar dispatch (even if all digests match) leaves the sentinel.
    let base = bufaddr(k8_ctlb);
    let ctl = base + ((64 - (base & 63)) & 63); // the aligned start used by kj8_ctl
    if k8t_avx != 0 {
        store64(ctl, K8_STEPS + 1);
    }
    let srcs = bufaddr(k8t_srcs);
    let lens = bufaddr(k8t_lens);
    let dsts = bufaddr(k8t_dsts);
    if short != 0 && n < KECCAK_RATE {
        keccak256_many_short(8, srcs, lens, dsts, n);
        k8t_short_batches = wadd(k8t_short_batches, 1);
    } else {
        keccak256_many(8, srcs, lens, dsts);
        k8t_batches = wadd(k8t_batches, 1);
    }
    if k8t_avx != 0 && load64(ctl) != 0 {
        k8t_puts(bufaddr(k8t_route), 56);
        put_num(n);
        put('\n');
        return 1;
    }
    i = 0;
    while i < 256 fuel 256 {
        if k8t_got[i] != k8t_ref[i] {
            let lane = i / 32;
            k8t_puts(bufaddr(k8t_diff), 56);
            put_num(load64(lens + 8 * lane));
            k8t_puts(bufaddr(k8t_lane), 16);
            put_num(lane);
            put('\n');
            return 1;
        }
        i = i + 1;
    }
    return 0;
}

@pre(n <= K8T_MAX) fn k8t_batch(n: u64) -> u64 {
    k_use_ref = 1;
    let lane = 0;
    while lane < 8 fuel 8 {
        if k8t_fill(lane, n) != 0 {
            return 1;
        }
        lane = lane + 1;
    }
    k_use_ref = 0;
    if k8t_check(n, 0) != 0 {
        return 1;
    }
    // n = 0 denotes the mixed fixture, not a homogeneous zero-length batch.
    if n != 0 && n < KECCAK_RATE {
        return k8t_check(n, 1);
    }
    return 0;
}

fn main() -> u64 {
    k8t_rng = 7;
    k8t_puts(bufaddr(k8t_label), 16);
    if kj_have() == 1 {
        if keccak_use_jit() != 2 || k_jit8 == 0 || k8_ctl == 0 {
            k8t_puts(bufaddr(k8t_init), 56);
            flush();
            return 1;
        }
        k8t_avx = 1;
    }
    if k8t_batch(0) != 0 || k8t_batch(1) != 0 || k8t_batch(32) != 0 || k8t_batch(64) != 0
       || k8t_batch(135) != 0 || k8t_batch(136) != 0 || k8t_batch(137) != 0
       || k8t_batch(271) != 0 || k8t_batch(272) != 0 || k8t_batch(273) != 0
       || k8t_batch(407) != 0 || k8t_batch(408) != 0 || k8t_batch(1024) != 0
       || k8t_batch(K8T_MAX) != 0 {
        flush();
        return 1;
    }
    if k8t_avx != 0 {
        k8t_puts(bufaddr(k8t_ok), 56);
    } else {
        k8t_puts(bufaddr(k8t_skip), 64);
    }
    put_num(k8t_batches);
    k8t_puts(bufaddr(k8t_many_text), 48);
    put_num(k8t_short_batches);
    k8t_puts(bufaddr(k8t_short_text), 48);
    put_num(wmul(8, wadd(k8t_batches, k8t_short_batches)));
    k8t_puts(bufaddr(k8t_end), 56);
    flush();
    return 0;
}
