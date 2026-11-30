// std::table unit test: put, replace, get, the full answer.
use std::table;

var t: [u64; 16];

fn main() -> u64 {
    std_table_zero(t, 8);
    if std_table_put(t, 8, 5, 50) != 1 { return 1; }
    if std_table_put(t, 8, 13, 130) != 1 { return 2; }
    if std_table_get(t, 8, 5, 0) != 50 || std_table_get(t, 8, 13, 0) != 130 { return 3; }
    if std_table_get(t, 8, 6, 77) != 77 || std_table_has(t, 8, 6) != 0 { return 4; }
    if std_table_put(t, 8, 5, 51) != 1 || std_table_get(t, 8, 5, 0) != 51 { return 5; }
    if std_table_len(t, 8) != 2 { return 6; }
    let k = 100;
    while k < 106 fuel 6 {
        if std_table_put(t, 8, k, k) != 1 { return 7; }
        k = k + 1;
    }
    if std_table_len(t, 8) != 8 { return 8; }
    if std_table_put(t, 8, 999, 1) != 0 { return 9; }
    if std_table_put(t, 8, 103, 4) != 1 || std_table_get(t, 8, 103, 0) != 4 { return 10; }
    if std_table_has(t, 8, 999) != 0 || std_table_get(t, 8, 999, 3) != 3 { return 11; }
    return 0;
}
