// expect: error error 60
// A name in an @insns form that is neither a parameter nor a scalar
// global (here an array) is no size (60).
var tab: [u64; 64];

@insns(30 + 12 * tab)
fn walk() -> u64 {
    return tab[0];
}

fn main() -> u64 {
    return walk();
}
