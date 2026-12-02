// Precompile 0x05 modexp: EIP-198 with EIP-2565 gas; from Osaka EIP-7883
// gas and the EIP-7823 1024-byte limits. Numbers are little-endian 32-bit
// limbs (u64 words) in arena scratch buffers; reduction is Knuth's
// algorithm D (remainder only). Every limb is below 2^32, so the & PCM_M32
// on a loaded limb (or a carry) changes no value: it gives the checker the
// bound.

@deterministic;

const PCM_LIMBS = 4100;     // per operand (16 KiB)
const PCM_F2 = 2 * PCM_LIMBS + 1;
const PCM_F4 = 4 * PCM_LIMBS;
const PCM_F8 = 8 * PCM_LIMBS;
const PCM_HUGE = 18446744073709551615;
const PCM_M32 = 4294967295;
const PCM_M40 = 1099511627775;
const PCM_PL = 4 * PCM_LIMBS + 4;   // pcm_p's limbs
const PCM_NMAX = PCM_LIMBS - 4;     // limbs of a reduced operand at most
const PCM_NMAX2 = 2 * PCM_NMAX;
const PCM_NMAX4 = 4 * PCM_NMAX;     // operand bytes at most

// pcm_init has run (On) or not yet (Off).
machine PcmInit {
    Off, On;
    Off -> On;
}
var pcm_ready: PcmInit;
@range(140737488355328) var pcm_m: u64;     // modulus, n limbs
@range(140737488355328) var pcm_b: u64;     // base mod m
@range(140737488355328) var pcm_r: u64;     // accumulator
@range(140737488355328) var pcm_p: u64;     // product (2n + 1 limbs)
@range(140737488355328) var pcm_vn: u64;    // normalized divisor
var pcm_n: u64;
// pcm_word read an input word that does not fit in 40 bits (Big) or not
// since the last reset (Fits).
machine PcmBig {
    Fits, Big;
    Fits -> Big;
    Big -> Big;
    * -> Fits;
}
var pcm_big: PcmBig;

fn pcm_init() -> u64 {
    if pcm_ready == PcmInit.On {
        return 0;
    }
    pcm_ready = PcmInit.On;
    pcm_m = rt_alloc(8 * PCM_LIMBS);
    pcm_b = rt_alloc(8 * PCM_LIMBS);
    pcm_r = rt_alloc(8 * PCM_LIMBS);
    pcm_vn = rt_alloc(8 * PCM_LIMBS);
    pcm_p = rt_alloc(8 * (4 * PCM_LIMBS + 4));
    return 0;
}

// The buffers pcm_init made (their only assignments); each halts on 0.
@span(return, PCM_LIMBS * 8) fn pcm_mp() -> u64 {
    if pcm_m == 0 { rt_fatal(SPAN_BAD); return 0; }
    return pcm_m;
}
@span(return, PCM_LIMBS * 8) fn pcm_bp() -> u64 {
    if pcm_b == 0 { rt_fatal(SPAN_BAD); return 0; }
    return pcm_b;
}
@span(return, PCM_LIMBS * 8) fn pcm_rp() -> u64 {
    if pcm_r == 0 { rt_fatal(SPAN_BAD); return 0; }
    return pcm_r;
}
@span(return, PCM_LIMBS * 8) fn pcm_vnp() -> u64 {
    if pcm_vn == 0 { rt_fatal(SPAN_BAD); return 0; }
    return pcm_vn;
}
@span(return, PCM_PL * 8) fn pcm_pp() -> u64 {
    if pcm_p == 0 { rt_fatal(SPAN_BAD); return 0; }
    return pcm_p;
}

// Limb i of a PCM_LIMBS-limb buffer (pcm_m, pcm_b, pcm_r, pcm_vn); an
// index past it halts.
@span(a, PCM_LIMBS * 8) fn pcm_ld(a: u64, i: u64) -> u64 {
    if i >= PCM_LIMBS {
        rt_fatal(SPAN_BAD);
        return 0;
    }
    return span_ld64(a, PCM_LIMBS, i);
}

@span(a, PCM_LIMBS * 8) fn pcm_st(a: u64, i: u64, v: u64) -> u64 {
    if i >= PCM_LIMBS {
        rt_fatal(SPAN_BAD);
        return 0;
    }
    span_st64(a, PCM_LIMBS, i, v);
    return 0;
}

// The same for the product buffer pcm_p (PCM_PL limbs).
fn pcm_pld(i: u64) -> u64 {
    if i >= PCM_PL {
        rt_fatal(SPAN_BAD);
        return 0;
    }
    return span_ld64(pcm_pp(), PCM_PL, i);
}

fn pcm_pst(i: u64, v: u64) -> u64 {
    if i >= PCM_PL {
        rt_fatal(SPAN_BAD);
        return 0;
    }
    span_st64(pcm_pp(), PCM_PL, i, v);
    return 0;
}

// The 32-byte big-endian input word at byte s as a u64; sets pcm_big when
// it does not fit in 40 bits (the caller masks the result to 40 bits).
@span(buf, len) fn pcm_word(buf: u64, off: Off, len: Unpaid, s: u64) -> u64 {
    let v = 0;
    let i = 0;
    while i < 32 fuel 32 {
        let c = pc_in(buf, off, len, s + i);
        if i < 27 {
            if c != 0 {
                pcm_big = PcmBig.Big;
            }
        } else {
            v = (v << 8) | c;
        }
        i = i + 1;
    }
    return v;
}

// Big-endian bytes [s, s+n) into limbs of a; returns the limb count
// (at least 1).
@span(buf, len, a, PCM_LIMBS * 8) fn pcm_load(a: u64, buf: u64, off: Off, len: PcPaid, s: u64, n: u64) -> u64 {
    if n > PCM_NMAX4 {
        rt_fatal(SPAN_BAD);
        return 0;
    }
    if n == 0 {
        pcm_st(a, 0, 0);
        return 1;
    }
    let nl = (n + 3) / 4;
    let i = 0;
    while i < nl fuel PCM_LIMBS {
        pcm_st(a, i, 0);
        i = i + 1;
    }
    i = 0;
    while i < n fuel PCM_F4 {
        // byte i from the end, at s + n - (i + 1)
        let i1 = i + 1;
        if i1 <= n {
            let c = pc_in(buf, off, len, s + (n - i1));
            let k = i / 4;
            pcm_st(a, k, pcm_ld(a, k) | (c << (8 * (i % 4))));
        }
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
    if n == 0 {
        rt_fatal(SPAN_BAD);
        return 0;
    }
    if n > PCM_NMAX {
        rt_fatal(SPAN_BAD);
        return 0;
    }
    // strip leading zero limbs (limbs n - 1 down to 1)
    let m = n;
    let k = 1;
    while k < n fuel PCM_LIMBS {
        let t = n - k;
        if pcm_ld(pcm_mp(), t) != 0 {
            break;
        }
        m = t;
        k = k + 1;
    }
    if m == 0 {
        rt_fatal(SPAN_BAD);
        return 0;
    }
    if m > PCM_NMAX {
        rt_fatal(SPAN_BAD);
        return 0;
    }
    pcm_n = m;
    let s = pcm_clz32(pcm_ld(pcm_mp(), m - 1));
    if s > 32 {
        rt_fatal(SPAN_BAD);     // pcm_clz32 counts at most 32
        return 0;
    }
    pcm_s = s;
    let i = 0;
    while i < m fuel PCM_LIMBS {
        let v = (pcm_ld(pcm_mp(), i) << s) & PCM_M32;
        if i > 0 && s > 0 {
            v = v | (pcm_ld(pcm_mp(), i - 1) >> (32 - s));
        }
        pcm_st(pcm_vnp(), i, v);
        i = i + 1;
    }
    return 0;
}

// u is pcm_p (pcm_pld / pcm_pst).
fn pcm_reduce(ul: u64) -> u64 {
    let n = pcm_n;
    let s = pcm_s;
    if n == 0 {
        rt_fatal(SPAN_BAD);
        return 0;
    }
    if n > PCM_NMAX {
        rt_fatal(SPAN_BAD);
        return 0;
    }
    if ul > PCM_NMAX2 {
        rt_fatal(SPAN_BAD);
        return 0;
    }
    if n == 1 {
        let d = pcm_ld(pcm_mp(), 0) & PCM_M32;
        if d == 0 {
            rt_fatal(SPAN_BAD);     // pc_modexp returns before a zero modulus
            return 0;
        }
        let r = 0;
        // limbs ul - 1 down to 0
        let k = 1;
        while k <= ul fuel PCM_F8 {
            let i = ul - k;
            r = ((r << 32) | pcm_pld(i)) % d;
            pcm_pst(i, 0);
            k = k + 1;
        }
        pcm_pst(0, r);
        return 0;
    }
    let m = ul;
    if m < n {
        let z0 = m;
        while z0 < n fuel PCM_LIMBS {
            pcm_pst(z0, 0);
            z0 = z0 + 1;
        }
        return 0;
    }
    if s > 31 {
        rt_fatal(SPAN_BAD);     // the top limb of a nonzero modulus is nonzero
        return 0;
    }
    // normalize u in place, one extra limb on top (limbs m down to 1)
    pcm_pst(m, 0);
    if s > 0 {
        let k = 1;
        while k <= m fuel PCM_F8 {
            let i = m - k;
            let hi = (pcm_pld(i + 1) << s) & PCM_M32;
            pcm_pst(i + 1, hi | (pcm_pld(i) >> (32 - s)));
            k = k + 1;
        }
        pcm_pst(0, (pcm_pld(0) << s) & PCM_M32);
    }
    let vtop = pcm_ld(pcm_vnp(), n - 1) & PCM_M32;
    let vsec = pcm_ld(pcm_vnp(), n - 2) & PCM_M32;
    if vtop == 0 {
        rt_fatal(SPAN_BAD);     // normalized: its top bit is set
        return 0;
    }
    // quotient digits j = m - n down to 0
    let jt = m - n;
    let kj = 0;
    while kj <= jt fuel PCM_F8 {
        let j = jt - kj;
        let num = (pcm_pld(j + n) << 32) | pcm_pld(j + n - 1);
        let qhat = num / vtop;
        let rhat = num % vtop;
        let x2 = pcm_pld(j + n - 2);
        // Knuth D3: at most two corrections
        let r = 0;
        while r < 4 fuel 4 {
            let more = 0;
            if qhat > 0 && rhat <= PCM_M32 {
                if qhat > PCM_M32 || qhat * vsec > ((rhat << 32) | x2) {
                    more = 1;
                    qhat = qhat - 1;
                    rhat = rhat + vtop;
                }
            }
            if more == 0 || rhat > PCM_M32 {
                break;
            }
            r = r + 1;
        }
        if qhat > 4294967296 {
            rt_fatal(SPAN_BAD);     // Knuth D3: qhat <= q + 1 <= 2^32
            return 0;
        }
        let carry = 0;
        let borrow = 0;
        let i = 0;
        while i < n fuel PCM_LIMBS {
            let p = qhat * (pcm_ld(pcm_vnp(), i) & PCM_M32) + (carry & PCM_M32);
            carry = p >> 32;
            let x = (pcm_pld(i + j) & PCM_M32) + 4294967296 - (p & PCM_M32) - (borrow & 1);
            pcm_pst(i + j, x & PCM_M32);
            borrow = 1 - (x >> 32);
            i = i + 1;
        }
        let x = (pcm_pld(j + n) & PCM_M32) + 4294967296 - (carry & PCM_M32) - (borrow & 1);
        pcm_pst(j + n, x & PCM_M32);
        if (x >> 32) == 0 {
            // went negative: add v back once
            let c = 0;
            i = 0;
            while i < n fuel PCM_LIMBS {
                let t = (pcm_pld(i + j) & PCM_M32) + (pcm_ld(pcm_vnp(), i) & PCM_M32) + (c & 1);
                pcm_pst(i + j, t & PCM_M32);
                c = t >> 32;
                i = i + 1;
            }
            pcm_pst(j + n, ((pcm_pld(j + n) & PCM_M32) + (c & 1)) & PCM_M32);
        }
        kj = kj + 1;
    }
    // unnormalize the remainder u[0..n)
    if s > 0 {
        let i = 0;
        while i < n fuel PCM_LIMBS {
            let v = pcm_pld(i) >> s;
            v = v | ((pcm_pld(i + 1) << (32 - s)) & PCM_M32);
            if i == n - 1 {
                v = pcm_pld(i) >> s;
            }
            pcm_pst(i, v);
            i = i + 1;
        }
    }
    let z = n;
    while z <= m fuel PCM_F8 {
        pcm_pst(z, 0);
        z = z + 1;
    }
    return 0;
}

// d = a * b mod m (a, b, d: n limbs; d may alias a or b).
@span(d, PCM_LIMBS * 8, a, PCM_LIMBS * 8, b, PCM_LIMBS * 8) fn pcm_mulmod(d: u64, a: u64, b: u64) -> u64 {
    let n = pcm_n;
    if n == 0 {
        rt_fatal(SPAN_BAD);
        return 0;
    }
    if n > PCM_NMAX {
        rt_fatal(SPAN_BAD);
        return 0;
    }
    let n2 = 2 * n + 1;
    let i = 0;
    while i < n2 fuel PCM_F2 {
        pcm_pst(i, 0);
        i = i + 1;
    }
    i = 0;
    while i < n fuel PCM_LIMBS {
        let ai = pcm_ld(a, i) & PCM_M32;
        if ai != 0 {
            let c = 0;
            let j = 0;
            while j < n fuel PCM_LIMBS {
                let t = ai * (pcm_ld(b, j) & PCM_M32) + (pcm_pld(i + j) & PCM_M32) + (c & PCM_M32);
                pcm_pst(i + j, t & PCM_M32);
                c = t >> 32;
                j = j + 1;
            }
            pcm_pst(i + n, c);
        }
        i = i + 1;
    }
    pcm_reduce(2 * n);
    i = 0;
    while i < n fuel PCM_LIMBS {
        pcm_st(d, i, pcm_pld(i));
        i = i + 1;
    }
    return 0;
}

// ---- 256-bit fast path: odd moduli of at most 32 bytes ----
// The same b^e mod m as the limb code below, in 4 64-bit limbs:
// Montgomery multiplication (CIOS, R = 2^256) with 4-bit fixed windows
// over the exponent. The base is reduced and R^2 mod m found by the
// generic reduction (pcm_reduce); the result goes back to pcm_r as 32-bit
// limbs for the output loop. pcf_v holds PCF_NV 4-limb values: 0..15 the
// window table b^k R mod m, then the accumulator, R^2 mod m, 1 and the
// base.
const PCF_NV = 20;
const PCF_ACC = 16;
const PCF_R2 = 17;
const PCF_ONE = 18;
const PCF_B = 19;
var pcf_v: [u64; 80];
var pcf_p0: u64;
var pcf_p1: u64;
var pcf_p2: u64;
var pcf_p3: u64;
var pcf_n0: u64;

// d = a b / 2^256 mod m (pcf_p, pcf_n0), fully reduced, for a, b < m;
// d may alias a or b.
@pre(d < PCF_NV && a < PCF_NV && b < PCF_NV) fn pcf_mont(d: u64, a: u64, b: u64) -> u64 {
    let a0 = pcf_v[4 * a]; let a1 = pcf_v[4 * a + 1]; let a2 = pcf_v[4 * a + 2]; let a3 = pcf_v[4 * a + 3];
    let b0 = pcf_v[4 * b]; let b1 = pcf_v[4 * b + 1]; let b2 = pcf_v[4 * b + 2]; let b3 = pcf_v[4 * b + 3];
    let p0 = pcf_p0; let p1 = pcf_p1; let p2 = pcf_p2; let p3 = pcf_p3; let n0 = pcf_n0;
    let t0 = 0; let t1 = 0; let t2 = 0; let t3 = 0; let t4 = 0; let t5 = 0;
    let lo = 0; let hi = 0; let c = 0; let m = 0; let s = 0;
    // t += a * b0
    c = 0;
    lo = wmul(a0, b0); hi = mulhi(a0, b0); t0 = adc(t0, lo, 0); hi = wadd(hi, carry()); t0 = adc(t0, c, 0); c = wadd(hi, carry());
    lo = wmul(a1, b0); hi = mulhi(a1, b0); t1 = adc(t1, lo, 0); hi = wadd(hi, carry()); t1 = adc(t1, c, 0); c = wadd(hi, carry());
    lo = wmul(a2, b0); hi = mulhi(a2, b0); t2 = adc(t2, lo, 0); hi = wadd(hi, carry()); t2 = adc(t2, c, 0); c = wadd(hi, carry());
    lo = wmul(a3, b0); hi = mulhi(a3, b0); t3 = adc(t3, lo, 0); hi = wadd(hi, carry()); t3 = adc(t3, c, 0); c = wadd(hi, carry());
    t4 = adc(t4, c, 0); t5 = carry();
    // t = (t + m p) / 2^64
    m = wmul(t0, n0);
    lo = wmul(m, p0); hi = mulhi(m, p0); s = adc(t0, lo, 0); c = wadd(hi, carry());
    lo = wmul(m, p1); hi = mulhi(m, p1); s = adc(t1, lo, 0); hi = wadd(hi, carry()); s = adc(s, c, 0); c = wadd(hi, carry()); t0 = s;
    lo = wmul(m, p2); hi = mulhi(m, p2); s = adc(t2, lo, 0); hi = wadd(hi, carry()); s = adc(s, c, 0); c = wadd(hi, carry()); t1 = s;
    lo = wmul(m, p3); hi = mulhi(m, p3); s = adc(t3, lo, 0); hi = wadd(hi, carry()); s = adc(s, c, 0); c = wadd(hi, carry()); t2 = s;
    t3 = adc(t4, c, 0); t4 = wadd(t5, carry());
    // t += a * b1
    c = 0;
    lo = wmul(a0, b1); hi = mulhi(a0, b1); t0 = adc(t0, lo, 0); hi = wadd(hi, carry()); t0 = adc(t0, c, 0); c = wadd(hi, carry());
    lo = wmul(a1, b1); hi = mulhi(a1, b1); t1 = adc(t1, lo, 0); hi = wadd(hi, carry()); t1 = adc(t1, c, 0); c = wadd(hi, carry());
    lo = wmul(a2, b1); hi = mulhi(a2, b1); t2 = adc(t2, lo, 0); hi = wadd(hi, carry()); t2 = adc(t2, c, 0); c = wadd(hi, carry());
    lo = wmul(a3, b1); hi = mulhi(a3, b1); t3 = adc(t3, lo, 0); hi = wadd(hi, carry()); t3 = adc(t3, c, 0); c = wadd(hi, carry());
    t4 = adc(t4, c, 0); t5 = carry();
    // t = (t + m p) / 2^64
    m = wmul(t0, n0);
    lo = wmul(m, p0); hi = mulhi(m, p0); s = adc(t0, lo, 0); c = wadd(hi, carry());
    lo = wmul(m, p1); hi = mulhi(m, p1); s = adc(t1, lo, 0); hi = wadd(hi, carry()); s = adc(s, c, 0); c = wadd(hi, carry()); t0 = s;
    lo = wmul(m, p2); hi = mulhi(m, p2); s = adc(t2, lo, 0); hi = wadd(hi, carry()); s = adc(s, c, 0); c = wadd(hi, carry()); t1 = s;
    lo = wmul(m, p3); hi = mulhi(m, p3); s = adc(t3, lo, 0); hi = wadd(hi, carry()); s = adc(s, c, 0); c = wadd(hi, carry()); t2 = s;
    t3 = adc(t4, c, 0); t4 = wadd(t5, carry());
    // t += a * b2
    c = 0;
    lo = wmul(a0, b2); hi = mulhi(a0, b2); t0 = adc(t0, lo, 0); hi = wadd(hi, carry()); t0 = adc(t0, c, 0); c = wadd(hi, carry());
    lo = wmul(a1, b2); hi = mulhi(a1, b2); t1 = adc(t1, lo, 0); hi = wadd(hi, carry()); t1 = adc(t1, c, 0); c = wadd(hi, carry());
    lo = wmul(a2, b2); hi = mulhi(a2, b2); t2 = adc(t2, lo, 0); hi = wadd(hi, carry()); t2 = adc(t2, c, 0); c = wadd(hi, carry());
    lo = wmul(a3, b2); hi = mulhi(a3, b2); t3 = adc(t3, lo, 0); hi = wadd(hi, carry()); t3 = adc(t3, c, 0); c = wadd(hi, carry());
    t4 = adc(t4, c, 0); t5 = carry();
    // t = (t + m p) / 2^64
    m = wmul(t0, n0);
    lo = wmul(m, p0); hi = mulhi(m, p0); s = adc(t0, lo, 0); c = wadd(hi, carry());
    lo = wmul(m, p1); hi = mulhi(m, p1); s = adc(t1, lo, 0); hi = wadd(hi, carry()); s = adc(s, c, 0); c = wadd(hi, carry()); t0 = s;
    lo = wmul(m, p2); hi = mulhi(m, p2); s = adc(t2, lo, 0); hi = wadd(hi, carry()); s = adc(s, c, 0); c = wadd(hi, carry()); t1 = s;
    lo = wmul(m, p3); hi = mulhi(m, p3); s = adc(t3, lo, 0); hi = wadd(hi, carry()); s = adc(s, c, 0); c = wadd(hi, carry()); t2 = s;
    t3 = adc(t4, c, 0); t4 = wadd(t5, carry());
    // t += a * b3
    c = 0;
    lo = wmul(a0, b3); hi = mulhi(a0, b3); t0 = adc(t0, lo, 0); hi = wadd(hi, carry()); t0 = adc(t0, c, 0); c = wadd(hi, carry());
    lo = wmul(a1, b3); hi = mulhi(a1, b3); t1 = adc(t1, lo, 0); hi = wadd(hi, carry()); t1 = adc(t1, c, 0); c = wadd(hi, carry());
    lo = wmul(a2, b3); hi = mulhi(a2, b3); t2 = adc(t2, lo, 0); hi = wadd(hi, carry()); t2 = adc(t2, c, 0); c = wadd(hi, carry());
    lo = wmul(a3, b3); hi = mulhi(a3, b3); t3 = adc(t3, lo, 0); hi = wadd(hi, carry()); t3 = adc(t3, c, 0); c = wadd(hi, carry());
    t4 = adc(t4, c, 0); t5 = carry();
    // t = (t + m p) / 2^64
    m = wmul(t0, n0);
    lo = wmul(m, p0); hi = mulhi(m, p0); s = adc(t0, lo, 0); c = wadd(hi, carry());
    lo = wmul(m, p1); hi = mulhi(m, p1); s = adc(t1, lo, 0); hi = wadd(hi, carry()); s = adc(s, c, 0); c = wadd(hi, carry()); t0 = s;
    lo = wmul(m, p2); hi = mulhi(m, p2); s = adc(t2, lo, 0); hi = wadd(hi, carry()); s = adc(s, c, 0); c = wadd(hi, carry()); t1 = s;
    lo = wmul(m, p3); hi = mulhi(m, p3); s = adc(t3, lo, 0); hi = wadd(hi, carry()); s = adc(s, c, 0); c = wadd(hi, carry()); t2 = s;
    t3 = adc(t4, c, 0); t4 = wadd(t5, carry());
    // t < 2p: one conditional subtraction
    let u0 = sbb(t0, p0, 0); let u1 = sbb(t1, p1, carry()); let u2 = sbb(t2, p2, carry()); let u3 = sbb(t3, p3, carry());
    let bw = carry();
    let o = 4 * d;
    if t4 != 0 || bw == 0 {
        pcf_v[o] = u0; pcf_v[o + 1] = u1; pcf_v[o + 2] = u2; pcf_v[o + 3] = u3;
    } else {
        pcf_v[o] = t0; pcf_v[o + 1] = t1; pcf_v[o + 2] = t2; pcf_v[o + 3] = t3;
    }
    return 0;

}

// 64-bit limb k of the n 32-bit limbs at a (a PCM_LIMBS buffer).
@span(a, PCM_LIMBS * 8) fn pcf_l64(a: u64, n: u64, k: u64) -> u64 {
    let lo = 0;
    let hi = 0;
    if 2 * k < n {
        lo = pcm_ld(a, 2 * k) & PCM_M32;
    }
    if 2 * k + 1 < n {
        hi = pcm_ld(a, 2 * k + 1) & PCM_M32;
    }
    return lo | (hi << 32);
}

// Value s from the n 32-bit limbs at a.
@span(a, PCM_LIMBS * 8) @pre(s < PCF_NV) fn pcf_load(s: u64, a: u64, n: u64) -> u64 {
    let k = 0;
    while k < 4 fuel 4 {
        pcf_v[4 * s + k] = pcf_l64(a, n, k);
        k = k + 1;
    }
    return 0;
}

@pre(d < PCF_NV && s < PCF_NV) fn pcf_copy(d: u64, s: u64) -> u64 {
    let k = 0;
    while k < 4 fuel 4 {
        pcf_v[4 * d + k] = pcf_v[4 * s + k];
        k = k + 1;
    }
    return 0;
}

// One exponent nibble w into the accumulator (st: 1 once a nonzero nibble
// started it); the new st.
@pre(w < 16) fn pcf_nib(w: u64, st: u64) -> u64 {
    if st == 1 {
        pcf_mont(PCF_ACC, PCF_ACC, PCF_ACC);
        pcf_mont(PCF_ACC, PCF_ACC, PCF_ACC);
        pcf_mont(PCF_ACC, PCF_ACC, PCF_ACC);
        pcf_mont(PCF_ACC, PCF_ACC, PCF_ACC);
        if w != 0 {
            pcf_mont(PCF_ACC, PCF_ACC, w);
        }
        return 1;
    }
    if w != 0 {
        pcf_copy(PCF_ACC, w);
        return 1;
    }
    return 0;
}

// pcm_r = pcm_b ^ e mod m for the es exponent bytes at 96 + bs, with
// pcm_m odd, pcm_n <= 8 limbs (pcm_setmod ran) and pcm_b reduced: 0, or 1
// with nothing written when pcm_n is 0 or above 8 (never: the caller
// checked it), so the generic loop runs instead.
@span(buf, len) fn pcf_run(buf: u64, off: Off, len: PcPaid, bs: u64, es: u64) -> u64 {
    let n = pcm_n;
    if n == 0 || n > 8 {
        return 1;
    }
    pcf_p0 = pcf_l64(pcm_mp(), n, 0);
    pcf_p1 = pcf_l64(pcm_mp(), n, 1);
    pcf_p2 = pcf_l64(pcm_mp(), n, 2);
    pcf_p3 = pcf_l64(pcm_mp(), n, 3);
    // -m^-1 mod 2^64 (Newton: each step doubles the correct low bits)
    let p0 = pcf_p0;
    let x = p0;
    let it = 0;
    while it < 6 fuel 6 {
        x = wmul(x, wsub(2, wmul(p0, x)));
        it = it + 1;
    }
    pcf_n0 = wsub(0, x);
    // R^2 = 2^512 mod m: limb 16 of the product buffer
    let i = 0;
    while i < 18 fuel 18 {
        pcm_pst(i, 0);
        i = i + 1;
    }
    pcm_pst(16, 1);
    pcm_reduce(17);
    let k = 0;
    while k < 4 fuel 4 {
        let lo = 0;
        let hi = 0;
        if 2 * k < n {
            lo = pcm_pld(2 * k) & PCM_M32;
        }
        if 2 * k + 1 < n {
            hi = pcm_pld(2 * k + 1) & PCM_M32;
        }
        pcf_v[4 * PCF_R2 + k] = lo | (hi << 32);
        pcf_v[4 * PCF_ONE + k] = 0;
        k = k + 1;
    }
    pcf_v[4 * PCF_ONE] = 1;
    pcf_load(PCF_B, pcm_bp(), n);
    pcf_mont(0, PCF_R2, PCF_ONE);       // R mod m: 1
    pcf_mont(1, PCF_B, PCF_R2);         // b R mod m
    let w = 2;
    while w < 16 fuel 16 {
        pcf_mont(w, w - 1, 1);
        w = w + 1;
    }
    let st = 0;
    let j = 0;
    while j < es fuel 1099511627776 {
        let c = pc_in(buf, off, len, 96 + bs + j) & 255;
        st = pcf_nib(c >> 4, st);
        st = pcf_nib(c & 15, st);
        j = j + 1;
    }
    if st == 0 {
        pcf_copy(PCF_ACC, 0);
    }
    pcf_mont(PCF_ACC, PCF_ACC, PCF_ONE);
    i = 0;
    while i < n fuel 8 {
        let v = pcf_v[4 * PCF_ACC + i / 2];
        if i % 2 == 1 {
            v = v >> 32;
        }
        pcm_st(pcm_rp(), i, v & PCM_M32);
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

// mc * iter once the caller saw iter <= PCM_HUGE / mc: no overflow.
@trusted("modexp gas: the caller checked iter <= PCM_HUGE / mc, so mc * iter fits") fn pcm_cost(mc: u64, iter: u64) -> u64 {
    return mc * iter;
}

// Status as pc_call's: 0 ok, 1 failure (all gas), 2 unsupported size. The
// gas rule reads the three lengths and the exponent's head (pc_in) before
// the charge; the operands are loaded from the paid input after it.
@span(buf, len) fn pc_modexp(buf: u64, off: Off, len: Unpaid, gas: Gas) -> u64 {
    pcm_big = PcmBig.Fits;
    let bs = pcm_word(buf, off, len, 0) & PCM_M40;
    let bbig = 0;
    if pcm_big == PcmBig.Big {
        bbig = 1;
    }
    pcm_big = PcmBig.Fits;
    let es = pcm_word(buf, off, len, 32) & PCM_M40;
    pcm_big = PcmBig.Fits;
    let ms = pcm_word(buf, off, len, 64) & PCM_M40;
    let mbig = 0;
    if pcm_big == PcmBig.Big {
        mbig = 1;
    }
    pcm_big = PcmBig.Fits;
    pcm_word(buf, off, len, 32);
    let osaka = pc_fork >= FORK_OSAKA;
    if osaka && (pcm_big == PcmBig.Big || bbig == 1 || mbig == 1 || bs > 1024 || es > 1024 || ms > 1024) {
        pc_gas = gas;
        return 1;
    }
    let mx = bs;
    if ms > mx {
        mx = ms;
    }
    let cost = PCM_HUGE;
    if pcm_big == PcmBig.Fits && bbig == 0 && mbig == 0 {
        // exponent head: its first min(32, es) bytes
        let hl = es;
        if hl > 32 {
            hl = 32;
        }
        if hl > 32 {
            rt_fatal(SPAN_BAD);     // set just above
            return 0;
        }
        let hb = 0;
        let i = 0;
        while i < hl fuel 32 {
            let c = pc_in(buf, off, len, 96 + bs + i);
            let i1 = i + 1;
            if hb == 0 && c != 0 && i1 <= hl {
                hb = 8 * (hl - i1) + (pcm_bitlen8(c) & 15);
            }
            i = i + 1;
        }
        if hb > 256 {
            rt_fatal(SPAN_BAD);     // 8 * 31 + 8 at most
            return 0;
        }
        let iter = 0;
        if hb > 0 {
            iter = hb - 1;
        }
        if es > 32 {
            // iter <= 255 here: the mask changes nothing
            if osaka {
                iter = (iter & 255) + 16 * (es - 32);
            } else {
                iter = (iter & 255) + 8 * (es - 32);
            }
        }
        if iter == 0 {
            iter = 1;
        }
        let words = ((mx & PCM_M40) + 7) / 8;     // mx <= PCM_M40 already
        let mc = PCM_HUGE;
        if words < 4294967296 {
            mc = words * words;   // else (mx / 8)^2 >= 2^64: cost stays PCM_HUGE
        }
        if osaka {
            if words > 128 {
                rt_fatal(SPAN_BAD);     // Osaka returned above for sizes past 1024
                return 0;
            }
            if mx <= 32 {
                mc = 16;
            } else {
                mc = 2 * (words * words);
            }
        }
        if words < 4294967296 && (mc == 0 || iter <= PCM_HUGE / mc) {
            cost = pcm_cost(mc, iter);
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
    let pl = pc_pay(len, cost, gas);
    if pl > len {
        return 1;
    }
    pc_out_len = 0;
    if ms == 0 {
        return 0;
    }
    if ms > PCM_NMAX4 {
        return 2;
    }
    if bs > PCM_NMAX4 {
        return 2;
    }
    let i = 0;
    while i < ms fuel PCM_F4 {
        span_st8(pc_outp(), PC_OUT_CAP, i, 0);
        i = i + 1;
    }
    pc_out_len = ms;
    let ml = pcm_load(pcm_mp(), buf, off, pl, 96 + bs + es, ms);
    if ml > PCM_NMAX {
        rt_fatal(SPAN_BAD);     // pcm_load returns at most PCM_NMAX limbs
        return 0;
    }
    pcm_n = ml;
    let nz = 0;
    i = 0;
    while i < ml fuel PCM_LIMBS {
        if pcm_ld(pcm_mp(), i) != 0 {
            nz = 1;
        }
        i = i + 1;
    }
    if nz == 0 {
        return 0;
    }
    pcm_setmod();
    let n = pcm_n;
    if n > PCM_NMAX {
        rt_fatal(SPAN_BAD);     // pcm_setmod only strips limbs
        return 0;
    }
    // base mod m into pcm_b (via the product buffer)
    let bl = pcm_load(pcm_pp(), buf, off, pl, 96, bs);
    pcm_reduce(bl);
    i = 0;
    while i < n fuel PCM_LIMBS {
        pcm_st(pcm_bp(), i, pcm_pld(i));
        pcm_st(pcm_rp(), i, 0);
        i = i + 1;
    }
    if n <= 8 && (pcm_ld(pcm_mp(), 0) & 1) == 1 {
        if pcf_run(buf, off, pl, bs, es) == 0 {
            return pcm_out(ms, n);
        }
    }
    pcm_st(pcm_rp(), 0, 1);
    // r = 1 mod m
    let n2 = 2 * n + 1;
    i = 0;
    while i < n2 fuel PCM_F2 {
        pcm_pst(i, 0);
        i = i + 1;
    }
    pcm_pst(0, 1);
    pcm_reduce(n);
    i = 0;
    while i < n fuel PCM_LIMBS {
        pcm_st(pcm_rp(), i, pcm_pld(i));
        i = i + 1;
    }
    let started = 0;
    let k = 0;
    while k < es fuel 1099511627776 {
        let c = pc_in(buf, off, pl, 96 + bs + k);
        let t = 0;
        while t < 8 fuel 8 {
            if started == 1 {
                pcm_mulmod(pcm_rp(), pcm_rp(), pcm_rp());
            }
            if ((c >> (7 - t)) & 1) == 1 {
                pcm_mulmod(pcm_rp(), pcm_rp(), pcm_bp());
                started = 1;
            }
            t = t + 1;
        }
        k = k + 1;
    }
    return pcm_out(ms, n);
}

// pcm_r (n limbs) as ms big-endian bytes of the output.
fn pcm_out(olen: u64, n: u64) -> u64 {
    let i = 0;
    while i < olen fuel PCM_F4 {
        let q = i / 4;
        let c = 0;
        if q < n {
            c = (pcm_ld(pcm_rp(), q) >> (8 * (i % 4))) & 255;
        }
        let i1 = i + 1;
        if i1 <= olen {
            span_st8(pc_outp(), PC_OUT_CAP, olen - i1, c & 255);   // c is a byte already
        }
        i = i + 1;
    }
    return 0;
}
