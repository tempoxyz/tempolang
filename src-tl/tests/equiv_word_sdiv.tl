// equiv_word_sdiv.tl: proves exec/word.tl's w_sdiv and w_smod (EVM SDIV and
// SMOD over two's complement words) equal eq_ref (equiv_word_divlib.tl):
// with |x| = x or -x as bit 255 of x is 0 or 1, SDIV(a, b) = |a| / |b|
// negated when exactly one of a, b is negative, SMOD(a, b) = |a| % |b|
// negated when a is negative, both 0 when b = 0 (so -2^255 / -1 = -2^255,
// every result mod 2^256), the division ew_udivmod (binary long division)
// and the negation ew_negw (flip every bit, add one) from
// equiv_word_lib.tl. Domain: every pair of the 1,296 limb-edge words (each
// limb one of 0, 1, 2^32 - 1, 2^32, 2^63, 2^64 - 1; -1, -2^255,
// 2^255 - 1 and 0 among them) as dividend and divisor: 1,679,616 cases,
// each with a garbage destination (equiv_word_sdivnear checks aliasing).
// Exhaustive over these pairs, not over all 2^512 operand pairs.
//
// No arguments. Prints one line per function,
//   equiv word_sdiv/<fn>: fast == ref over ... (N cases)
// and exits 0; on the first mismatch prints the inputs and outputs and exits 1.

var eq_ok0: [u8; 128] = "equiv word_sdiv/w_sdiv: fast == ref over 6^4 x 6^4 limb-edge pairs (limbs 0,1,2^32-1,2^32,2^63,2^64-1)";
var eq_ok1: [u8; 128] = "equiv word_sdiv/w_smod: fast == ref over 6^4 x 6^4 limb-edge pairs (limbs 0,1,2^32-1,2^32,2^63,2^64-1)";

fn main() -> u64 {
    w_init();
    let a = bufaddr(eq_a);
    let b = bufaddr(eq_b);
    let cases = 0;
    let i = 0;
    while i < 1296 fuel 1296 {
        let j = 0;
        while j < 1296 fuel 1296 {
            ed_word(i, a);
            ed_word(j, b);
            if eq_case(0) != 0 {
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
