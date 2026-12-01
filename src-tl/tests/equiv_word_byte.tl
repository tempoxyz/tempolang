// equiv_word_byte.tl: proves exec/word.tl's w_byte (EVM BYTE) and w_signext
// (EVM SIGNEXTEND) equal byte-at-a-time references written here, over an
// enumerated domain. Byte j of a word is its j-th least significant byte.
//
//   BYTE(i, x): 0 when i >= 32, else the one-byte word byte 31 - i of x;
//   SIGNEXTEND(b, x): x when b >= 31, else byte j of the result is byte j
//   of x for j <= b and 0xff or 0 (as bit 7 of byte b of x is 1 or 0) above.
//
// Domain, every pair: 113 index words (every index 0..40, every 2^k for
// k = 6..63, and the 14 wide words of ew_shw: 2^64 - 1, 2^64, 2^64 + 1,
// 2^64 + 5, 2^128, 2^128 + 3, 2^192, 2^192 + 255, 2^255, 2^255 + 1,
// 2^256 - 1, 2^32, 2^63, 2^63 + 7) x 25,362 value words (each of the 32
// byte positions set to each of the 256 byte values over three backgrounds,
// all zero bytes, all 0xff bytes and the bytes 0x1f..0x00, and the 786
// words of ew_val): 2,865,906 cases per function. Each case runs the
// function three times (destination filled with garbage, aliasing the
// value, aliasing the index); all three must equal the reference.
//
// Exhaustive in the index below 41 (every index the functions treat
// differently is below 32) and over every value of the byte that BYTE
// selects and of the sign byte SIGNEXTEND reads, at every position, over
// the three backgrounds; not exhaustive over whole value words. The
// references are written in this file.
//
// No arguments. Prints one line per function,
//   equiv word_byte/<fn>: fast == ref over ... (N cases)
// and exits 0; on the first mismatch prints the inputs and outputs and exits 1.

const EB_NI = 113;
const EB_NV = 25362;

var eb_x: [u8; 32];
var eb_i: [u8; 32];
var eb_d: [u8; 32];
var eb_r: [u8; 32];
var eb_t: [u8; 32];
var eb_u: [u8; 32];

var eb_ok0: [u8; 128] = "equiv word_byte/w_byte: fast == ref over 113 index words (0..40, 2^k, wide) x 25362 value words";
var eb_ok1: [u8; 128] = "equiv word_byte/w_signext: fast == ref over 113 index words (0..40, 2^k, wide) x 25362 value words";
var eb_n0: [u8; 32] = "equiv word_byte/w_byte";
var eb_n1: [u8; 32] = "equiv word_byte/w_signext";
var eb_ki: [u8; 8] = "index";
var eb_kv: [u8; 8] = "value";
var eb_kf: [u8; 8] = "fast";
var eb_kfv: [u8; 16] = "fast(d=value)";
var eb_kfi: [u8; 16] = "fast(d=index)";
var eb_kr: [u8; 8] = "ref";

// Index word i of the 113.
@span(d, 32) fn eb_idx(i: u64, d: u64) -> u64 {
    if i < 41 {
        return ew_set4(d, i, 0, 0, 0);
    }
    if i < 99 {
        return ew_set4(d, 1 << ((i - 35) & 63), 0, 0, 0);
    }
    return ew_shw(512 + (i - 99), d);
}

// Value word i of the 25,362: i < 24,576 is position p = i / 768 % 32,
// background g = i / 256 % 3, byte value i % 256; the rest ew_val.
@span(d, 32) fn eb_val(i: u64, d: u64) -> u64 {
    if i >= 24576 {
        return ew_val(i - 24576, d);
    }
    let p = (i / 768) % 32;
    let g = (i / 256) % 3;
    let j = 0;
    while j < 32 fuel 32 {
        let c = 0;
        if g == 1 {
            c = 255;
        } else if g == 2 {
            c = j;
        }
        store8(d + j, c);
        j = j + 1;
    }
    store8(d + p, i % 256);
    return 0;
}

// The references: op 0 BYTE(n, x), op 1 SIGNEXTEND(n, x), byte by byte.
@span(r, 32, ix, 32, x, 32) fn eb_ref(op: u64, r: u64, ix: u64, x: u64) -> u64 {
    let n = ew_amount(ix);
    let j = 0;
    if op == 0 {
        while j < 32 fuel 32 {
            store8(r + j, 0);
            j = j + 1;
        }
        if n < 32 {
            store8(r, load8(x + (31 - n)));
        }
        return 0;
    }
    let fill = 0;
    if n < 31 && (load8(x + n) >> 7) != 0 {
        fill = 255;
    }
    while j < 32 fuel 32 {
        if n >= 31 || j <= n {
            store8(r + j, load8(x + j));
        } else {
            store8(r + j, fill);
        }
        j = j + 1;
    }
    return 0;
}

@span(d, 32, ix, 32, x, 32) fn eb_fast(op: u64, d: u64, ix: u64, x: u64) -> u64 {
    if op == 0 {
        return w_byte(d, ix, x);
    }
    return w_signext(d, ix, x);
}

fn eb_run(op: u64) -> u64 {
    let x = bufaddr(eb_x);
    let ix = bufaddr(eb_i);
    let d = bufaddr(eb_d);
    let r = bufaddr(eb_r);
    let t = bufaddr(eb_t);
    let u = bufaddr(eb_u);
    let cases = 0;
    let vi = 0;
    while vi < EB_NV fuel 25362 {
        let ii = 0;
        while ii < EB_NI fuel 113 {
            eb_val(vi, x);
            eb_idx(ii, ix);
            eb_ref(op, r, ix, x);
            ew_junk(d);
            eb_fast(op, d, ix, x);
            ew_cp(t, x);
            eb_fast(op, t, ix, t);
            ew_cp(u, ix);
            eb_fast(op, u, u, x);
            if ew_same(d, r) == 0 || ew_same(t, r) == 0 || ew_same(u, r) == 0 {
                if op == 0 {
                    ew_bad(bufaddr(eb_n0), 32);
                } else {
                    ew_bad(bufaddr(eb_n1), 32);
                }
                ew_field(bufaddr(eb_ki), 8, ix);
                ew_field(bufaddr(eb_kv), 8, x);
                ew_field(bufaddr(eb_kf), 8, d);
                ew_field(bufaddr(eb_kfv), 16, t);
                ew_field(bufaddr(eb_kfi), 16, u);
                ew_field(bufaddr(eb_kr), 8, r);
                return ew_end();
            }
            cases = wadd(cases, 1);
            ii = ii + 1;
        }
        vi = vi + 1;
    }
    if op == 0 {
        ew_ok(bufaddr(eb_ok0), 128, cases);
    } else {
        ew_ok(bufaddr(eb_ok1), 128, cases);
    }
    return 0;
}

fn main() -> u64 {
    if eb_run(0) != 0 {
        return 1;
    }
    if eb_run(1) != 0 {
        return 1;
    }
    return 0;
}
