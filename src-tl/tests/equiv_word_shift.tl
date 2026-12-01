// equiv_word_shift.tl: proves exec/word.tl's w_shl, w_shr (w_shr_fill with
// fill 0) and w_sar (w_shr_fill with the sign as fill) equal bit-at-a-time
// references written here, over an enumerated domain:
//
//   bit i of SHL(s, v) is bit i - s of v, 0 when i < s;
//   bit i of SHR(s, v) is bit i + s of v, 0 when i + s > 255;
//   bit i of SAR(s, v) is bit i + s of v, bit 255 of v when i + s > 255.
//
// Domain, every pair: the 526 shift words of ew_shw (every amount 0..511,
// then 2^64 - 1, 2^64, 2^64 + 1, 2^64 + 5, 2^128, 2^128 + 3, 2^192,
// 2^192 + 255, 2^255, 2^255 + 1, 2^256 - 1, 2^32, 2^63, 2^63 + 7) x the
// 786 value words of ew_val (0, all ones, every 2^k, every 2^k + 2^255,
// every 2^k - 1, ten patterns, eight fixed pseudo-random words):
// 413,436 cases per function. Each case runs the function three times
// (destination filled with garbage, destination aliasing the value,
// destination aliasing the shift word); all three must equal the reference.
//
// Exhaustive in the shift amount (every amount below 512, and amounts of
// 512 or more reach the same "shift >= 256" result through every limb);
// not exhaustive in the value: the value words are a chosen set. That the
// single-bit words (and each with the sign bit) cover every value rests on
// reading the code: each result limb is shifts and ORs of value limbs
// chosen by the amount alone, with no branch on the value but w_sar's sign
// test. That argument is not checked here. The references are written in
// this file (no reference shift exists in src-tl).
//
// No arguments. Prints one line per function,
//   equiv word_shift/<fn>: fast == ref over ... (N cases)
// and exits 0; on the first mismatch prints the inputs and outputs and exits 1.

var es_v: [u8; 32];
var es_s: [u8; 32];
var es_d: [u8; 32];
var es_r: [u8; 32];
var es_t: [u8; 32];
var es_u: [u8; 32];

var es_ok0: [u8; 128] = "equiv word_shift/w_shl: fast == ref over every shift 0..511 and 14 wide shift words x 786 value words";
var es_ok1: [u8; 128] = "equiv word_shift/w_shr: fast == ref over every shift 0..511 and 14 wide shift words x 786 value words";
var es_ok2: [u8; 128] = "equiv word_shift/w_sar: fast == ref over every shift 0..511 and 14 wide shift words x 786 value words";
var es_n0: [u8; 32] = "equiv word_shift/w_shl";
var es_n1: [u8; 32] = "equiv word_shift/w_shr";
var es_n2: [u8; 32] = "equiv word_shift/w_sar";
var es_ks: [u8; 8] = "shift";
var es_kv: [u8; 8] = "value";
var es_kf: [u8; 8] = "fast";
var es_kfv: [u8; 16] = "fast(d=value)";
var es_kfs: [u8; 16] = "fast(d=shift)";
var es_kr: [u8; 8] = "ref";

// The reference: op 0 SHL, 1 SHR, 2 SAR, bit by bit into r.
@span(r, 32, s, 32, v, 32) fn es_ref(op: u64, r: u64, s: u64, v: u64) -> u64 {
    let n = ew_amount(s);
    ew_set4(r, 0, 0, 0, 0);
    let i = 0;
    while i < 256 fuel 256 {
        let b = 0;
        if op == 0 {
            if i >= n {
                b = ew_bit(v, i - n);
            }
        } else {
            let j = i + n;
            if j < 256 {
                b = ew_bit(v, j);
            } else if op == 2 {
                b = ew_bit(v, 255);
            }
        }
        if b != 0 {
            ew_setbit(r, i);
        }
        i = i + 1;
    }
    return 0;
}

@span(d, 32, s, 32, v, 32) fn es_fast(op: u64, d: u64, s: u64, v: u64) -> u64 {
    if op == 0 {
        return w_shl(d, s, v);
    }
    if op == 1 {
        return w_shr(d, s, v);
    }
    return w_sar(d, s, v);
}

fn es_name(op: u64) -> u64 {
    if op == 0 {
        return ew_puts(bufaddr(es_n0), 32);
    }
    if op == 1 {
        return ew_puts(bufaddr(es_n1), 32);
    }
    return ew_puts(bufaddr(es_n2), 32);
}

fn es_okline(op: u64, cases: u64) -> u64 {
    if op == 0 {
        return ew_ok(bufaddr(es_ok0), 128, cases);
    }
    if op == 1 {
        return ew_ok(bufaddr(es_ok1), 128, cases);
    }
    return ew_ok(bufaddr(es_ok2), 128, cases);
}

// Every case of one function; 0 when all agree, 1 after printing the first
// counterexample.
fn es_run(op: u64) -> u64 {
    let v = bufaddr(es_v);
    let s = bufaddr(es_s);
    let d = bufaddr(es_d);
    let r = bufaddr(es_r);
    let t = bufaddr(es_t);
    let u = bufaddr(es_u);
    let cases = 0;
    let si = 0;
    while si < EW_NS fuel 526 {
        let vi = 0;
        while vi < EW_NV fuel 786 {
            ew_shw(si, s);
            ew_val(vi, v);
            es_ref(op, r, s, v);
            ew_junk(d);
            es_fast(op, d, s, v);
            ew_cp(t, v);
            es_fast(op, t, s, t);
            ew_cp(u, s);
            es_fast(op, u, u, v);
            if ew_same(d, r) == 0 || ew_same(t, r) == 0 || ew_same(u, r) == 0 {
                es_name(op);
                ew_puts(bufaddr(ew_t_bad), 16);
                ew_field(bufaddr(es_ks), 8, s);
                ew_field(bufaddr(es_kv), 8, v);
                ew_field(bufaddr(es_kf), 8, d);
                ew_field(bufaddr(es_kfv), 16, t);
                ew_field(bufaddr(es_kfs), 16, u);
                ew_field(bufaddr(es_kr), 8, r);
                return ew_end();
            }
            cases = wadd(cases, 1);
            vi = vi + 1;
        }
        si = si + 1;
    }
    es_okline(op, cases);
    return 0;
}

fn main() -> u64 {
    let op = 0;
    while op < 3 fuel 3 {
        if es_run(op) != 0 {
            return 1;
        }
        op = op + 1;
    }
    return 0;
}
