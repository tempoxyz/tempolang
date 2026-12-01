// tests/suggest: in a @legacy; file, a function check0's inference proves
// total gets "@total" (one, get); a recursive one (down) and a caller of an
// unchecked function (main) do not.
@legacy;
var tb: [u64; 8];

fn one(x: u64) -> u64 {
    return 1;
}

fn get(i: u64) -> u64 {
    if i < 8 {
        return tb[i];
    }
    return 0;
}

fn down(i: u64) -> u64 {
    if i == 0 {
        return 0;
    }
    return down(i - 1);
}

fn main() -> u64 {
    tb[3] = 4;
    return one(0) + get(3) - 5 + down(2);
}
