// equiv_word_sdivnear.tl: proves exec/word.tl's w_sdiv and w_smod equal
// eq_ref (equiv_word_divlib.tl: the EVM sign rules over ew_udivmod's long
// division of the magnitudes) over the 786 ew_val words (0, all ones,
// every 2^k, every 2^k + 2^255, every 2^k - 1, ten patterns, eight fixed
// pseudo-random words) as dividend x the 510 negative divisors -(2^k) and
// -(2^k + 1) for k = 1..255: 400,860 cases. Each case runs each function
// with its destination filled with garbage, aliasing the dividend and
// aliasing the divisor; all must equal the reference. Exhaustive over this
// family, not over all 2^512 operand pairs.
//
// No arguments. Prints one line per function,
//   equiv word_sdivnear/<fn>: fast == ref over ... (N cases)
// and exits 0; on the first mismatch prints the inputs and outputs and exits 1.

var eq_ok0: [u8; 128] = "equiv word_sdivnear/w_sdiv: fast == ref over 786 values x 510 divisors -(2^k), -(2^k+1)";
var eq_ok1: [u8; 128] = "equiv word_sdivnear/w_smod: fast == ref over 786 values x 510 divisors -(2^k), -(2^k+1)";

fn main() -> u64 {
    w_init();
    let a = bufaddr(eq_a);
    let b = bufaddr(eq_b);
    let cases = 0;
    let i = 0;
    while i < EW_NV fuel 786 {
        let j = 0;
        while j < 510 fuel 510 {
            ew_val(i, a);
            eq_negd(j, b);
            if eq_case(1) != 0 {
                return 1;
            }
            cases = wadd(cases, 1);
            j = j + 1;
        }
        i = i + 1;
    }
    ew_ok(bufaddr(eq_ok0), 128, cases);
    ew_ok(bufaddr(eq_ok1), 128, cases);
    return 0;
}
