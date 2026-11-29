// A for loop's variable is not seen after the loop: tl0.bind scopes it
// to the body, as Rust does.
// tl0c: accepts it: ds0_for (src-tl/tl0c/lex.tl) declares the variable
// with a let in the enclosing block, so it outlives the loop.
#![legacy]
fn main() -> u64 {
    let s = 0;
    for i in 0..4 {
        s += i;
    }
    return s + i;
}
