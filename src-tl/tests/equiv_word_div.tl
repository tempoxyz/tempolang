// equiv_word_div.tl: proves exec/word.tl's w_div and w_mod (EVM DIV and MOD:
// the native 64-bit path when both operands fit in 64 bits, else Knuth's
// algorithm D in w_udivmod / w_divcore, short division for a one-digit
// divisor) equal ew_udivmod (equiv_word_lib.tl), a binary long division
// written for these drivers (one dividend bit at a time: shift, compare,
// subtract), with x / 0 = x % 0 = 0, over every pair of the 1,296
// limb-edge words (each of the four limbs one of 0, 1, 2^32 - 1, 2^32,
// 2^63, 2^64 - 1) as dividend and divisor, the zero divisor among them:
// 1,679,616 cases (ed_case in equiv_word_divlib.tl, destination filled
// with garbage; equiv_word_divnear checks aliasing).
//
// A Python port of w_divcore_s over these pairs (not part of this test)
// took every branch of algorithm D but the normalization shifts other than
// 0 and 31: both qhat corrections, qhat >= 2^32, rhat >= 2^32 after the
// first correction, the add-back step, the one-digit divisor, the zero
// divisor and the shorter-dividend paths; equiv_word_divnear covers every
// shift. Exhaustive over these pairs, not over all 2^512 operand pairs.
//
// No arguments. Prints one line per function,
//   equiv word_div/<fn>: fast == ref over ... (N cases)
// and exits 0; on the first mismatch prints the inputs and outputs and exits 1.

var ed_ok0: [u8; 128] = "equiv word_div/w_div: fast == ref over 6^4 x 6^4 limb-edge pairs (limbs 0,1,2^32-1,2^32,2^63,2^64-1)";
var ed_ok1: [u8; 128] = "equiv word_div/w_mod: fast == ref over 6^4 x 6^4 limb-edge pairs (limbs 0,1,2^32-1,2^32,2^63,2^64-1)";

fn main() -> u64 {
    w_init();
    let a = bufaddr(ed_a);
    let b = bufaddr(ed_b);
    let cases = 0;
    let i = 0;
    while i < 1296 fuel 1296 {
        let j = 0;
        while j < 1296 fuel 1296 {
            ed_word(i, a);
            ed_word(j, b);
            if ed_case(0) != 0 {
                return 1;
            }
            cases = wadd(cases, 1);
            j = j + 1;
        }
        i = i + 1;
    }
    ew_ok(bufaddr(ed_ok0), 128, cases);
    ew_ok(bufaddr(ed_ok1), 128, cases);
    return 0;
}
