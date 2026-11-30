// std::fixed_vec: an index past the length halts with STD_FV_BAD. Exits: 71
use std::fixed_vec;

var v: [u64; 4];

fn main() -> u64 {
    std_fixed_vec_init(v, 4);
    if std_fixed_vec_push(v, 4, 5) != 1 {
        return 1;
    }
    return std_fixed_vec_get(v, 4, 1);
}
