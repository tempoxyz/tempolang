// std::fixed_vec unit test: capacity n - 1, the full answer, pop order.
use std::fixed_vec;

var v: [u64; 5];

fn main() -> u64 {
    std_fixed_vec_init(v, 5);
    if std_fixed_vec_len(v, 5) != 0 { return 1; }
    let i = 0;
    while i < 4 fuel 4 {
        if std_fixed_vec_push(v, 5, 10 + i) != 1 { return 2; }
        i = i + 1;
    }
    if std_fixed_vec_push(v, 5, 99) != 0 { return 3; }
    if std_fixed_vec_len(v, 5) != 4 { return 4; }
    if std_fixed_vec_get(v, 5, 0) != 10 || std_fixed_vec_get(v, 5, 3) != 13 { return 5; }
    std_fixed_vec_set(v, 5, 1, 77);
    if std_fixed_vec_get(v, 5, 1) != 77 { return 6; }
    if std_fixed_vec_pop(v, 5) != 13 { return 7; }
    if std_fixed_vec_len(v, 5) != 3 { return 8; }
    std_fixed_vec_clear(v, 5);
    if std_fixed_vec_len(v, 5) != 0 { return 9; }
    return 0;
}
