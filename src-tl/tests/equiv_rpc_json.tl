// equiv_rpc_json.tl: node/rpc_json.tl's word-at-a-time JSON scanners
// against byte-at-a-time references written here, by exhaustive
// enumeration:
//
//   1. rq_plain8 (1 when none of a word's 8 bytes is a quote or a
//      backslash, by the zero-byte test on the word xor each) == the
//      byte loop, over every word whose bytes are each one of 0x00 0x22
//      0x23 0x5c 0x5d 0xa2 0xff (7^8: every mix of quotes, backslashes,
//      the bytes one above them (zero after a borrow), zero and high
//      bytes, so every borrow chain between them), and every word with any
//      values at any two byte positions over 'a' elsewhere;
//   2. rq_hex8 (eight hex digits to four bytes: range tests per byte,
//      then nibble packing) == hex_val (node/hex.tl) per byte and the
//      pairs packed, or 2^64 - 1 when a byte is no digit: every word with
//      any values at any one or two byte positions over the bases "0",
//      "f" and "A" (every byte value next to every other), and every word
//      of the digits 0 9 A F a f (6^8);
//   3. rq_hex (a JSON string "0x<digits>" to bytes: sixteen digits a step
//      through rq_hex8, then pairs) == a pair-at-a-time spec, over every
//      digit count 0..80 x any byte value at any one digit or framing
//      position (the quotes, the 0 and the x) over a digit pattern of
//      every case, each with the room max = the bytes it needs, one less
//      and 8 more: the same result and digit count, the same bytes on
//      success, nothing written past them;
//   4. rq_str_end_i (a JSON string's end, stepping over plain words with
//      rq_plain8) == a byte loop, from the opening quote at index 0, 1, 3
//      or 7, over every content of up to 11 bytes of a, quote and
//      backslash (3^n), and every content of 12..40 bytes of a with any
//      two positions a quote or a backslash and any one position any byte.
//
// Prints one "equiv NAME: ..." line per pair with its case count and exits
// 0, or the first counterexample and exits 1.

var ej_n: [u64; 8];
var ej_b7: [u64; 7];
var ej_d6: [u64; 6];
var ej_s: [u8; 128];               // a JSON string (pairs 3 and 4)
var ej_d: [u8; 64];                // rq_hex's output
var ej_r: [u8; 64];                // the spec's
var ej_txt: [u8; 768] = "equiv rq_plain8: rq_plain8 == byte loop over 7^8 quote/backslash-neighbour words and every two-byte deviation (|equiv rq_hex8: rq_hex8 == hex_val per byte over every one- and two-byte deviation of 3 bases and 6^8 digit words (|equiv rq_hex: rq_hex == pair-at-a-time spec over digit counts 0..80 x any byte at any position x room (|equiv rq_str_end_i: rq_str_end_i == byte loop over contents of quote/backslash/a to 11 bytes, deviations to 40, 4 starts (| cases)|equiv rpc_json: MISMATCH pair input got want: |";
const EJ_G = 0xee;

fn ej_say(k: u64) -> u64 {
    let i = 0;
    let w = 0;
    while i < 768 && w < k fuel 768 {
        if ej_txt[i] == '|' {
            w = w + 1;
        }
        i = i + 1;
    }
    while i < 768 && ej_txt[i] != '|' && ej_txt[i] != 0 fuel 768 {
        put(ej_txt[i]);
        i = i + 1;
    }
    return 0;
}

fn ej_fail(pair: u64, x: u64, y: u64, got: u64, want: u64) -> u64 {
    ej_say(5);
    put_num(pair);
    put(' ');
    put_num(x);
    put(' ');
    put_num(y);
    put(' ');
    put_num(got);
    put(' ');
    put_num(want);
    put('\n');
    flush();
    exit(1);
    return 1;
}

fn ej_count(k: u64) -> u64 {
    if k < 8 {
        ej_n[k] = wadd(ej_n[k], 1);
    }
    return 0;
}

// ---- 1. rq_plain8 ----

@total fn ej_plain_ref(v: u64) -> u64 {
    let i = 0;
    while i < 8 fuel 8 {
        let c = (v >> (8 * i)) & 255;
        if c == 0x22 || c == 0x5c {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

fn ej_plain(v: u64) -> u64 {
    let got = rq_plain8(v);
    let want = ej_plain_ref(v);
    if got != want {
        ej_fail(1, v, 0, got, want);
    }
    return ej_count(0);
}

// Byte i of word v set to c.
@pre(i < 8) fn ej_setb(v: u64, i: u64, c: u64) -> u64 {
    let sh = 8 * i;
    return (v & ((255 << sh) ^ 18446744073709551615)) | ((c & 255) << sh);
}

// Every word over base (each byte bb) with any values at positions i < j,
// checked by f (1 rq_plain8, 2 rq_hex8).
fn ej_pairs(bb: u64, f: u64) -> u64 {
    let base = bb * 0x0101010101010101;
    let i = 0;
    while i < 8 fuel 8 {
        let j = i + 1;
        while j < 8 fuel 8 {
            let x = 0;
            while x < 65536 fuel 65536 {
                let v = ej_setb(ej_setb(base, i, x & 255), j, x >> 8);
                if f == 1 {
                    ej_plain(v);
                } else {
                    ej_hex8(v);
                }
                x = x + 1;
            }
            j = j + 1;
        }
        i = i + 1;
    }
    return 0;
}

fn ej_pair1() -> u64 {
    // every word of the seven bytes: a base-7 count
    let x = 0;
    while x < 5764801 fuel 5764801 {
        let v = 0;
        let y = x;
        let i = 0;
        while i < 8 fuel 8 {
            v = v | (ej_b7[y % 7] << (8 * i));
            y = y / 7;
            i = i + 1;
        }
        ej_plain(v);
        x = x + 1;
    }
    return ej_pairs(0x61, 1);
}

// ---- 2. rq_hex8 ----

@total fn ej_hex8_ref(v: u64) -> u64 {
    let r = 0;
    let k = 0;
    while k < 4 fuel 4 {
        let h = hex_val((v >> (16 * k)) & 255);
        let l = hex_val((v >> (16 * k + 8)) & 255);
        if h > 15 || l > 15 {
            return 18446744073709551615;
        }
        r = r | (((h << 4) | l) << (8 * k));
        k = k + 1;
    }
    return r;
}

fn ej_hex8(v: u64) -> u64 {
    let got = rq_hex8(v);
    let want = ej_hex8_ref(v);
    if got != want {
        ej_fail(2, v, 0, got, want);
    }
    return ej_count(1);
}

fn ej_pair2() -> u64 {
    ej_pairs(0x30, 2);
    ej_pairs(0x66, 2);
    ej_pairs(0x41, 2);
    let x = 0;
    while x < 1679616 fuel 1679616 {
        let v = 0;
        let y = x;
        let i = 0;
        while i < 8 fuel 8 {
            v = v | (ej_d6[y % 6] << (8 * i));
            y = y / 6;
            i = i + 1;
        }
        ej_hex8(v);
        x = x + 1;
    }
    return 0;
}

// ---- 3. rq_hex ----

// The spec over ej_s[0..n) with room max into ej_r: the byte count or
// 0xffffffff, and the digit count to ej_rd (when the framing is right).
var ej_rd: u64;
@pre(n <= 128 && max <= 64) fn ej_hex_ref(n: u64, max: u64) -> u64 {
    ej_rd = 18446744073709551615;
    if n < 4 {
        return 4294967295;
    }
    if ej_s[0] != '"' || ej_s[n - 1] != '"' || ej_s[1] != '0' {
        return 4294967295;
    }
    if ej_s[2] != 'x' && ej_s[2] != 'X' {
        return 4294967295;
    }
    let d = n - 4;
    ej_rd = d;
    let nb = (d + 1) / 2;
    if nb > max {
        return 4294967295;
    }
    // digit k of the d at 3 + k; an odd count is left-padded with a zero
    let o = 0;
    while o < nb && o < 64 fuel 64 {
        let k = 2 * o;          // the high digit's index in the padded count
        let h = 0;
        if d % 2 == 1 {
            if o > 0 {
                h = hex_val(ej_s[3 + k - 1]);
            }
            let l = hex_val(ej_s[3 + k]);
            if h > 15 || l > 15 {
                return 4294967295;
            }
            ej_r[o] = (h << 4) | l;
        } else {
            h = hex_val(ej_s[3 + k]);
            let l = hex_val(ej_s[3 + k + 1]);
            if h > 15 || l > 15 {
                return 4294967295;
            }
            ej_r[o] = (h << 4) | l;
        }
        o = o + 1;
    }
    return nb;
}

// ej_s[0..n) both ways at room max.
@pre(n <= 128 && max <= 64) fn ej_hex1(n: u64, max: u64, tag: u64) -> u64 {
    let j = 0;
    while j < 64 fuel 64 {
        ej_d[j] = EJ_G;
        j = j + 1;
    }
    rq_hex_digits = 18446744073709551615;
    let got = rq_hex(ej_s, n, ej_d, max);
    let gd = rq_hex_digits;
    let want = ej_hex_ref(n, max);
    if got != want {
        ej_fail(3, n, tag, got, want);
    }
    if want != 4294967295 && gd != ej_rd {
        ej_fail(3, n, tag, gd, ej_rd);
    }
    if want != 4294967295 {
        j = 0;
        while j < 64 fuel 64 {
            let w = EJ_G;
            if j < want {
                w = ej_r[j];
            }
            if ej_d[j] != w {
                ej_fail(3, n, tag, 1000 + j, w);
            }
            j = j + 1;
        }
    }
    return ej_count(2);
}

// The string of d digits (the pattern) in ej_s: its length.
@pre(d <= 80) fn ej_hex_str(d: u64) -> u64 {
    ej_s[0] = '"';
    ej_s[1] = '0';
    ej_s[2] = 'x';
    let k = 0;
    while k < d fuel 80 {
        let c = k % 22;
        let ch = '0' + c;
        if c >= 16 {
            ch = 'A' + c - 16;
        } else if c >= 10 {
            ch = 'a' + c - 10;
        }
        ej_s[3 + k] = ch;
        k = k + 1;
    }
    ej_s[3 + d] = '"';
    return d + 4;
}

@pre(d <= 80) fn ej_hex_rooms(d: u64, n: u64, tag: u64) -> u64 {
    if n > 128 {
        exit(2);
    }
    let nb = (d + 1) / 2;
    ej_hex1(n, nb, tag);
    if nb > 0 {
        ej_hex1(n, nb - 1, tag);
    }
    ej_hex1(n, nb + 8, tag);
    return 0;
}

fn ej_pair3() -> u64 {
    let d = 0;
    while d <= 80 fuel 81 {
        let n = ej_hex_str(d);
        ej_hex_rooms(d, n, 0);
        ej_s[2] = 'X';
        ej_hex_rooms(d, n, 1);
        let p = 0;
        while p < n && p < 84 fuel 84 {
            let keep = ej_s[p];
            let c = 0;
            while c < 256 fuel 256 {
                ej_s[p] = c;
                ej_hex_rooms(d, n, 2 + 256 * p + c);
                c = c + 1;
            }
            ej_s[p] = keep;
            p = p + 1;
        }
        d = d + 1;
    }
    return 0;
}

// ---- 4. rq_str_end_i ----

// From the quote at ej_s[i], i < n: the index after the closing quote, or 0.
@pre(n <= 128) fn ej_end_ref(n: u64, i: u64) -> u64 {
    let j = i + 1;
    let esc = 0;
    while j < n fuel 128 {
        let c = ej_s[j];
        if esc == 1 {
            esc = 0;
        } else if c == '"' {
            return j + 1;
        } else if c == 92 {
            esc = 1;
        }
        j = j + 1;
    }
    return 0;
}

// ej_s[i + 1 .. i + 1 + m) is set: both ways, for the string from i.
@pre(i < 8 && m <= 40) fn ej_end1(i: u64, m: u64) -> u64 {
    let n = i + 1 + m;
    if i >= n || n > 128 {
        exit(2);
    }
    ej_s[i] = '"';
    let got = rq_str_end_i(ej_s, n, i);
    let want = ej_end_ref(n, i);
    if got != want {
        ej_fail(4, n, i, got, want);
    }
    return ej_count(3);
}

// The alphabet a, quote, backslash.
@total fn ej_abc(x: u64) -> u64 {
    if x == 1 {
        return '"';
    }
    if x == 2 {
        return 92;
    }
    return 'a';
}

@pre(i < 8) fn ej_end_all(i: u64) -> u64 {
    // every content of up to 11 bytes over the alphabet
    let m = 0;
    let tot = 1;
    while m <= 11 fuel 12 {
        let x = 0;
        while x < tot && x < 177147 fuel 177147 {
            let y = x;
            let k = 0;
            while k < m fuel 11 {
                ej_s[i + 1 + k] = ej_abc(y % 3);
                y = y / 3;
                k = k + 1;
            }
            ej_end1(i, m);
            x = x + 1;
        }
        tot = wmul(tot, 3);
        m = m + 1;
    }
    // 12..40 bytes of a: any two positions a quote or backslash, any one
    // position any byte
    m = 12;
    while m <= 40 fuel 29 {
        let k = 0;
        while k < m fuel 40 {
            ej_s[i + 1 + k] = 'a';
            k = k + 1;
        }
        let p = 0;
        while p < m fuel 40 {
            let c = 0;
            while c < 256 fuel 256 {
                ej_s[i + 1 + p] = c;
                ej_end1(i, m);
                c = c + 1;
            }
            ej_s[i + 1 + p] = 'a';
            let q = p + 1;
            while q < m fuel 40 {
                let s = 1;
                while s <= 4 fuel 4 {
                    ej_s[i + 1 + p] = ej_abc(1 + (s & 1));
                    ej_s[i + 1 + q] = ej_abc(1 + (s >> 1 & 1));
                    ej_end1(i, m);
                    s = s + 1;
                }
                ej_s[i + 1 + q] = 'a';
                q = q + 1;
            }
            ej_s[i + 1 + p] = 'a';
            p = p + 1;
        }
        m = m + 1;
    }
    return 0;
}

fn ej_pair4() -> u64 {
    let j = 0;
    while j < 128 fuel 128 {
        ej_s[j] = 'z';
        j = j + 1;
    }
    ej_end_all(0);
    ej_end_all(1);
    ej_end_all(3);
    ej_end_all(7);
    return 0;
}

fn main() -> u64 {
    ej_b7[0] = 0x00; ej_b7[1] = 0x22; ej_b7[2] = 0x23; ej_b7[3] = 0x5c;
    ej_b7[4] = 0x5d; ej_b7[5] = 0xa2; ej_b7[6] = 0xff;
    ej_d6[0] = '0'; ej_d6[1] = '9'; ej_d6[2] = 'A'; ej_d6[3] = 'F';
    ej_d6[4] = 'a'; ej_d6[5] = 'f';
    ej_pair1();
    ej_pair2();
    ej_pair3();
    ej_pair4();
    let k = 0;
    while k < 4 fuel 4 {
        ej_say(k);
        put_num(ej_n[k]);
        ej_say(4);
        put('\n');
        k = k + 1;
    }
    flush();
    return 0;
}
