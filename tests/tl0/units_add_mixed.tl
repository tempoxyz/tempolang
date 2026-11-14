// expect: error 111
unit Gas;
unit Wei;
fn main() -> u64 {
    let g: Gas = 21;
    let w: Wei = 5;
    return g + w;
}
