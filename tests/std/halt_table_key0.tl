// std::table: key 0 (the empty mark) halts with STD_TABLE_BAD. Exits: 74
use std::table;

var t: [u64; 8];

fn main() -> u64 {
    std_table_zero(t, 4);
    return std_table_get(t, 4, 0, 9);
}
