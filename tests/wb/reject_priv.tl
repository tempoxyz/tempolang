// Two files (the 0x1c separator between them): the first file's priv
// helper is not seen from the second (src-tl/tl0c/scope.tl).
// tl0c: rejects
priv fn helper() -> u64 {
    return 1;
}

fn main() -> u64 {
    return helper();
}
