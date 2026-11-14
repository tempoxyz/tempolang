// node pc_lgw.tl: the products and quotients of the tl-ledger modules
// (node/pc_lg.tl has the rest), over exec/word.tl's w_mulp and w_div. Not
// checked yet: exec/word.tl is legacy, so no checked module calls these
// (gen0's nonce and tip20 modules use none).

var lr_k: u64;      // one scratch word (constant operands)

// d = a * b; 1 on a product past 2^256 - 1.
fn lr_mul(d: u64, a: u64, b: u64) -> u64 {
    let p = w_mulp(a, b, 1);
    if (load64(p + 32) | load64(p + 40) | load64(p + 48) | load64(p + 56)) != 0 {
        return 1;
    }
    lr_copy(d, p);
    return 0;
}

fn lr_kw(c: u64) -> u64 {
    if lr_k == 0 {
        lr_k = arena_alloc(32);
    }
    lr_set(lr_k, c, 0, 0, 0);
    return lr_k;
}

// d = a * c for a constant c < 2^64.
fn lr_mulc(d: u64, a: u64, c: u64) -> u64 {
    return lr_mul(d, a, lr_kw(c));
}

// d = floor(a / b), b != 0 (the module checks it).
fn lr_div(d: u64, a: u64, b: u64) -> u64 {
    w_div(d, a, b);
    return 0;
}

// d = floor(a / c) for a constant c, 0 < c < 2^64.
fn lr_divc(d: u64, a: u64, c: u64) -> u64 {
    w_div(d, a, lr_kw(c));
    return 0;
}
@legacy;
