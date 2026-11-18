// DRAFT: price-parameter revision NOT YET checked or generated.
// Intended replacement: node/pc_dex.tl dx_b2q and dx_q2b, not fill steps.
// Core inputs: every u256 amount, every u64 price, normalized flags.
// The thin TL0 wrapper computes checked price = 67232 + tick first,
// preserving the original helpers' overflow trap for arbitrary u64 ticks.
// No amount/price precondition, extern, witness, or fallback.
// output is written even when fits is false, matching the live helpers.
ledger dex_price_kernel;

const HALF: u256 = 340282366920938463463374607431768211456;
const U64_MAX: u256 = 18446744073709551615;

// price and rounding are private scratch ghosts, not protocol state.
state price: u256;
state rounding: u256;
state output: u256;
state fits: bool;
invariant price_bound: price <= U64_MAX;
invariant rounding_bound: rounding <= U64_MAX;

op convert(amount: u256, price_arg: u64, quote_to_base: u64, up: u64) {
    // Price formation belongs to the wrapper, not modular ledger math.
    // The core handles price_arg=0 explicitly; the wrapper only supplies
    // checked 67232+tick, hence a strictly positive price on success.
    price = price_arg;
    // output temporarily holds the multiplier. No caller may observe
    // ghosts during the op. Both branches set it before the first read.
    if quote_to_base != 0 {
        output = 100000;
        if up != 0 {
            if price > 0 {
                rounding = price - 1;
            } else {
                rounding = U64_MAX;
            }
        } else {
            rounding = 0;
        }
    } else {
        output = price;
        if up != 0 {
            rounding = 99999;
        } else {
            rounding = 0;
        }
    }
    // amount = hi*HALF + lo. Keep only the low 256 product bits,
    // including carry from the rounding addition. Each partial product
    // plus carry/rounding is below 2^192, never a wrapping expression.
    // Eight locals, at parse.tl's eight-local limit.
    let hi = amount / HALF;
    let lo = amount - hi * HALF;
    let low = lo * output + rounding;
    let carry = low / HALF;
    let low_part = low - carry * HALF;
    let high = hi * output + carry;
    let high_part = high - (high / HALF) * HALF;
    let denominator = price;
    if quote_to_base != 0 {
        // w_div writes zero on denominator zero, not a ledger fault.
        if denominator > 0 {
            output = (high_part * HALF + low_part) / denominator;
        } else {
            output = 0;
        }
    } else {
        output = (high_part * HALF + low_part) / 100000;
    }
    if output <= max_u128 {
        fits = true;
    } else {
        fits = false;
    }
}

// No node bindings or ABI entry: the isolated native test supplies get/put
// for these four scalar scratch cells. Its adapter passes four complete
// 32-byte LE argument words directly to the generated convert operation.
// This is not activated in the node, nor claimed accepted by the checker.
