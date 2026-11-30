fn main() -> u64 {
    tvt_reset();
    let x = tvt_param(0);
    let a = tvt_add(tvt_mul(x, tvt_k(2)), tvt_k(3));
    let b = tvt_add(tvt_shl(x, tvt_k(1)), tvt_k(3));
    let c = tvt_add(tvt_add(x, x), tvt_k(3));
    put_num(a); put(' '); put_num(b); put(' '); put_num(c); put(10);
    flush();
    return 0;
}
