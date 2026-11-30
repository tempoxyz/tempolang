// equiv_word_divnear.tl: proves exec/word.tl's w_div and w_mod equal
// ew_udivmod (equiv_word_lib.tl, binary long division, x / 0 = x % 0 = 0)
// over two more enumerated families:
//
//   B  the 786 ew_val words (0, all ones, every 2^k, every 2^k + 2^255,
//      every 2^k - 1, ten patterns, eight fixed pseudo-random words) as
//      dividend x the 510 divisors 2^k - 1 and 2^k + 1 for k = 1..255:
//      every normalization shift 0..31 of algorithm D at every divisor
//      length 1..8 digits: 400,860 cases;
//   C  every pair of 191 u64 values (0, 2^64 - 1, and 2^k - 1, 2^k, 2^k + 1
//      for k = 1..63), the native 64-bit path: 36,481 cases.
//
// Each case (ed_case in equiv_word_divlib.tl) runs each function with its
// destination filled with garbage, aliasing the dividend and aliasing the
// divisor; all must equal the reference. A Python port of w_divcore_s over
// family B (not part of this test) took every branch of algorithm D and
// every shift 0..31. Exhaustive over these families, not over all 2^512
// operand pairs.
//
// No arguments. Prints one line per function,
//   equiv word_divnear/<fn>: fast == ref over ... (N cases)
// and exits 0; on the first mismatch prints the inputs and outputs and exits 1.

var ed_ok0: [u8; 128] = "equiv word_divnear/w_div: fast == ref over 786 values x 510 divisors 2^k-1,2^k+1 and 191 x 191 u64 edges";
var ed_ok1: [u8; 128] = "equiv word_divnear/w_mod: fast == ref over 786 values x 510 divisors 2^k-1,2^k+1 and 191 x 191 u64 edges";

fn main() -> u64 {
    w_init();
    let a = bufaddr(ed_a);
    let b = bufaddr(ed_b);
    let cases = 0;
    let i = 0;
    while i < EW_NV fuel 786 {
        let j = 0;
        while j < 510 fuel 510 {
            ew_val(i, a);
            ed_near(j, b);
            if ed_case(1) != 0 {
                return 1;
            }
            cases = wadd(cases, 1);
            j = j + 1;
        }
        i = i + 1;
    }
    i = 0;
    while i < 191 fuel 191 {
        let j = 0;
        while j < 191 fuel 191 {
            ew_set4(a, ed_v64(i), 0, 0, 0);
            ew_set4(b, ed_v64(j), 0, 0, 0);
            if ed_case(1) != 0 {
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
