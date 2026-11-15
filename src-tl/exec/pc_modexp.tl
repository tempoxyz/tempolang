// Precompile 0x05 modexp: EIP-198 with EIP-2565 gas; from Osaka EIP-7883
// gas and the EIP-7823 1024-byte limits. Numbers are little-endian 32-bit
// limbs (u64 words) in arena scratch buffers; reduction is Knuth's
// algorithm D (remainder only).

const PCM_LIMBS = 4100;     // per operand (16 KiB)
const PCM_F2 = 2 * PCM_LIMBS + 1;
const PCM_F4 = 4 * PCM_LIMBS;
const PCM_F8 = 8 * PCM_LIMBS;
const PCM_HUGE = 18446744073709551615;
const PCM_M32 = 4294967295;

var pcm_ready: u64;
@range(140737488355328) var pcm_m: u64;     // modulus, n limbs
@range(140737488355328) var pcm_b: u64;     // base mod m
@range(140737488355328) var pcm_r: u64;     // accumulator
@range(140737488355328) var pcm_p: u64;     // product (2n + 1 limbs)
@range(140737488355328) var pcm_vn: u64;    // normalized divisor
var pcm_n: u64;
var pcm_big: u64;

fn pcm_init() -> u64 {
    if pcm_ready == 1 {
        return 0;
    }
    pcm_ready = 1;
    pcm_m = arena_alloc(8 * PCM_LIMBS);
    pcm_b = arena_alloc(8 * PCM_LIMBS);
    pcm_r = arena_alloc(8 * PCM_LIMBS);
    pcm_vn = arena_alloc(8 * PCM_LIMBS);
    pcm_p = arena_alloc(8 * (4 * PCM_LIMBS + 4));
    return 0;
}

fn pcm_ld(a: u64, i: u64) -> u64 {
    return load64(a + 8 * i);
}

fn pcm_st(a: u64, i: u64, v: u64) -> u64 {
    store64(a + 8 * i, v);
    return 0;
}

// The 32-byte big-endian input word at byte s as a u64; sets pcm_big when
// it does not fit in 40 bits.
fn pcm_word(buf: u64, off: u64, len: u64, s: u64) -> u64 {
    let v = 0;
    let i = 0;
    while i < 32 fuel 32 {
        let c = pc_in(buf, off, len, s + i);
        if i < 27 {
            if c != 0 {
                pcm_big = 1;
            }
        } else {
            v = v * 256 + c;
        }
        i = i + 1;
    }
    return v;
}

// Byte s of the input, zero past its end (s may be huge).
fn pcm_byte(buf: u64, off: u64, len: u64, s: u64) -> u64 {
    if s < len {
        return load8(buf + off + s);
    }
    return 0;
}

// Big-endian bytes [s, s+n) into limbs of a; returns the limb count
// (at least 1).
fn pcm_load(a: u64, buf: u64, off: u64, len: u64, s: u64, n: u64) -> u64 {
    let nl = (n + 3) / 4;
    if nl == 0 {
        nl = 1;
    }
    let i = 0;
    while i < nl fuel PCM_LIMBS {
        pcm_st(a, i, 0);
        i = i + 1;
    }
    i = 0;
    while i < n fuel PCM_F4 {
        // byte i from the end
        let c = pcm_byte(buf, off, len, s + n - 1 - i);
        let k = i / 4;
        pcm_st(a, k, pcm_ld(a, k) | (c << (8 * (i % 4))));
        i = i + 1;
    }
    return nl;
}

@total fn pcm_clz32(x: u64) -> u64 {
    let n = 0;
    let v = x;
    while (v & 2147483648) == 0 && n < 32 fuel 33 {
        v = (v << 1) & PCM_M32;
        n = n + 1;
    }
    return n;
}

// u (ul limbs, with room for one more) = u mod v (pcm_n limbs, normalized
// copy in pcm_vn with shift pcm_s); the remainder lands in u[0..n).
var pcm_s: u64;

fn pcm_setmod() -> u64 {
    let n = pcm_n;
    // strip leading zero limbs
    while n > 1 && pcm_ld(pcm_m, n - 1) == 0 fuel PCM_LIMBS {
        n = n - 1;
    }
    pcm_n = n;
    pcm_s = pcm_clz32(pcm_ld(pcm_m, n - 1));
    let i = n;
    while i > 0 fuel PCM_LIMBS {
        i = i - 1;
        let v = (pcm_ld(pcm_m, i) << pcm_s) & PCM_M32;
        if i > 0 && pcm_s > 0 {
            v = v | (pcm_ld(pcm_m, i - 1) >> (32 - pcm_s));
        }
        pcm_st(pcm_vn, i, v);
    }
    return 0;
}

fn pcm_reduce(u: u64, ul: u64) -> u64 {
    let n = pcm_n;
    let s = pcm_s;
    if n == 1 {
        let d = pcm_ld(pcm_m, 0);
        let r = 0;
        let i = ul;
        while i > 0 fuel PCM_F8 {
            i = i - 1;
            r = ((r << 32) | pcm_ld(u, i)) % d;
            pcm_st(u, i, 0);
        }
        pcm_st(u, 0, r);
        return 0;
    }
    let m = ul;
    if m < n {
        let z0 = m;
        while z0 < n fuel PCM_LIMBS {
            pcm_st(u, z0, 0);
            z0 = z0 + 1;
        }
        return 0;
    }
    // normalize u in place, one extra limb on top
    pcm_st(u, m, 0);
    if s > 0 {
        let i = m;
        while i > 0 fuel PCM_F8 {
            let hi = (pcm_ld(u, i) << s) & PCM_M32;
            pcm_st(u, i, hi | (pcm_ld(u, i - 1) >> (32 - s)));
            i = i - 1;
        }
        pcm_st(u, 0, (pcm_ld(u, 0) << s) & PCM_M32);
    }
    let vtop = pcm_ld(pcm_vn, n - 1);
    let vsec = pcm_ld(pcm_vn, n - 2);
    let j = m - n + 1;
    while j > 0 fuel PCM_F8 {
        j = j - 1;
        let num = (pcm_ld(u, j + n) << 32) | pcm_ld(u, j + n - 1);
        let qhat = num / vtop;
        let rhat = num % vtop;
        while qhat > PCM_M32 || qhat * vsec > ((rhat << 32) | pcm_ld(u, j + n - 2)) fuel 4 {
            qhat = qhat - 1;
            rhat = rhat + vtop;
            if rhat > PCM_M32 {
                break;
            }
        }
        let carry = 0;
        let borrow = 0;
        let i = 0;
        while i < n fuel PCM_LIMBS {
            let p = qhat * pcm_ld(pcm_vn, i) + carry;
            carry = p >> 32;
            let x = pcm_ld(u, i + j) + 4294967296 - (p & PCM_M32) - borrow;
            pcm_st(u, i + j, x & PCM_M32);
            borrow = 1 - (x >> 32);
            i = i + 1;
        }
        let x = pcm_ld(u, j + n) + 4294967296 - carry - borrow;
        pcm_st(u, j + n, x & PCM_M32);
        if (x >> 32) == 0 {
            // went negative: add v back once
            let c = 0;
            i = 0;
            while i < n fuel PCM_LIMBS {
                let t = pcm_ld(u, i + j) + pcm_ld(pcm_vn, i) + c;
                pcm_st(u, i + j, t & PCM_M32);
                c = t >> 32;
                i = i + 1;
            }
            pcm_st(u, j + n, (pcm_ld(u, j + n) + c) & PCM_M32);
        }
    }
    // unnormalize the remainder u[0..n)
    if s > 0 {
        let i = 0;
        while i < n fuel PCM_LIMBS {
            let v = pcm_ld(u, i) >> s;
            v = v | ((pcm_ld(u, i + 1) << (32 - s)) & PCM_M32);
            if i == n - 1 {
                v = pcm_ld(u, i) >> s;
            }
            pcm_st(u, i, v);
            i = i + 1;
        }
    }
    let z = n;
    while z <= m fuel PCM_F8 {
        pcm_st(u, z, 0);
        z = z + 1;
    }
    return 0;
}

// d = a * b mod m (a, b, d: n limbs; d may alias a or b).
fn pcm_mulmod(d: u64, a: u64, b: u64) -> u64 {
    let n = pcm_n;
    let p = pcm_p;
    let i = 0;
    while i < 2 * n + 1 fuel PCM_F2 {
        pcm_st(p, i, 0);
        i = i + 1;
    }
    i = 0;
    while i < n fuel PCM_LIMBS {
        let ai = pcm_ld(a, i);
        if ai != 0 {
            let c = 0;
            let j = 0;
            while j < n fuel PCM_LIMBS {
                let t = ai * pcm_ld(b, j) + pcm_ld(p, i + j) + c;
                pcm_st(p, i + j, t & PCM_M32);
                c = t >> 32;
                j = j + 1;
            }
            pcm_st(p, i + n, c);
        }
        i = i + 1;
    }
    pcm_reduce(p, 2 * n);
    i = 0;
    while i < n fuel PCM_LIMBS {
        pcm_st(d, i, pcm_ld(p, i));
        i = i + 1;
    }
    return 0;
}

@total fn pcm_bitlen8(c: u64) -> u64 {
    let n = 0;
    let v = c;
    while v != 0 && n < 9 fuel 9 {
        v = v >> 1;
        n = n + 1;
    }
    return n;
}

// Status as pc_call's: 0 ok, 1 failure (all gas), 2 unsupported size.
fn pc_modexp(buf: u64, off: u64, len: u64, gas: u64) -> u64 {
    pcm_big = 0;
    let bs = pcm_word(buf, off, len, 0);
    let bbig = pcm_big;
    pcm_big = 0;
    let es = pcm_word(buf, off, len, 32);
    pcm_big = 0;
    let ms = pcm_word(buf, off, len, 64);
    let mbig = pcm_big;
    pcm_big = 0;
    pcm_word(buf, off, len, 32);
    let osaka = pc_fork >= FORK_OSAKA;
    if osaka && (pcm_big == 1 || bbig == 1 || mbig == 1 || bs > 1024 || es > 1024 || ms > 1024) {
        pc_gas = gas;
        return 1;
    }
    let mx = bs;
    if ms > mx {
        mx = ms;
    }
    let cost = PCM_HUGE;
    if pcm_big == 0 && bbig == 0 && mbig == 0 {
        // exponent head: its first min(32, es) bytes
        let hl = es;
        if hl > 32 {
            hl = 32;
        }
        let hb = 0;
        let i = 0;
        while i < hl fuel 32 {
            let c = pcm_byte(buf, off, len, 96 + bs + i);
            if hb == 0 && c != 0 {
                hb = 8 * (hl - i - 1) + pcm_bitlen8(c);
            }
            i = i + 1;
        }
        let iter = 0;
        if hb > 0 {
            iter = hb - 1;
        }
        if es > 32 {
            if osaka {
                iter = iter + 16 * (es - 32);
            } else {
                iter = iter + 8 * (es - 32);
            }
        }
        if iter == 0 {
            iter = 1;
        }
        let words = (mx + 7) / 8;
        let mc = PCM_HUGE;
        if words < 4294967296 {
            mc = words * words;   // else (mx / 8)^2 >= 2^64: cost stays PCM_HUGE
        }
        if osaka {
            if mx <= 32 {
                mc = 16;
            } else {
                mc = 2 * mc;
            }
        }
        if words < 4294967296 && (mc == 0 || iter <= PCM_HUGE / mc) {
            cost = mc * iter;
            if osaka == 0 {
                cost = cost / 3;
            }
        }
        let floor = 200;
        if osaka {
            floor = 500;
        }
        if cost < floor {
            cost = floor;
        }
    } else if bs == 0 && ms == 0 && bbig == 0 && mbig == 0 {
        // only es is huge: mult complexity 0
        cost = 200;
    }
    if cost > gas {
        pc_gas = gas;
        return 1;
    }
    pc_gas = cost;
    pc_out_len = 0;
    if ms == 0 {
        return 0;
    }
    if ms > 4 * (PCM_LIMBS - 4) || bs > 4 * (PCM_LIMBS - 4) {
        return 2;
    }
    let i = 0;
    while i < ms fuel PCM_F4 {
        store8(pc_out + i, 0);
        i = i + 1;
    }
    pc_out_len = ms;
    pcm_n = pcm_load(pcm_m, buf, off, len, 96 + bs + es, ms);
    let nz = 0;
    i = 0;
    while i < pcm_n fuel PCM_LIMBS {
        if pcm_ld(pcm_m, i) != 0 {
            nz = 1;
        }
        i = i + 1;
    }
    if nz == 0 {
        return 0;
    }
    pcm_setmod();
    let n = pcm_n;
    // base mod m into pcm_b (via the product buffer)
    let bl = pcm_load(pcm_p, buf, off, len, 96, bs);
    pcm_reduce(pcm_p, bl);
    i = 0;
    while i < n fuel PCM_LIMBS {
        pcm_st(pcm_b, i, pcm_ld(pcm_p, i));
        pcm_st(pcm_r, i, 0);
        i = i + 1;
    }
    pcm_st(pcm_r, 0, 1);
    // r = 1 mod m
    i = 0;
    while i < 2 * n + 1 fuel PCM_F2 {
        pcm_st(pcm_p, i, 0);
        i = i + 1;
    }
    pcm_st(pcm_p, 0, 1);
    pcm_reduce(pcm_p, n);
    i = 0;
    while i < n fuel PCM_LIMBS {
        pcm_st(pcm_r, i, pcm_ld(pcm_p, i));
        i = i + 1;
    }
    let started = 0;
    let k = 0;
    while k < es fuel 1099511627776 {
        let c = pcm_byte(buf, off, len, 96 + bs + k);
        let t = 0;
        while t < 8 fuel 8 {
            if started == 1 {
                pcm_mulmod(pcm_r, pcm_r, pcm_r);
            }
            if ((c >> (7 - t)) & 1) == 1 {
                pcm_mulmod(pcm_r, pcm_r, pcm_b);
                started = 1;
            }
            t = t + 1;
        }
        k = k + 1;
    }
    // r as ms big-endian bytes
    i = 0;
    while i < ms fuel PCM_F4 {
        let q = i / 4;
        let c = 0;
        if q < n {
            c = (pcm_ld(pcm_r, q) >> (8 * (i % 4))) & 255;
        }
        store8(pc_out + ms - 1 - i, c);
        i = i + 1;
    }
    return 0;
}

@legacy;
