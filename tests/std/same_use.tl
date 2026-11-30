// The byte-identity test (tests/std/run.sh): this program, which names its
// modules with use, builds to the same ELF bytes as same_plain.tl, the same
// program with the modules listed by hand (rt.tl, std/ring.tl, std/sort.tl,
// std/table.tl, std/hex.tl, std/fmt.tl, same_plain.tl) and no use line.
use std::{ring, sort};
use std::table;
use std::fmt;

var r: [u64; 10];
var a: [u64; 8];
var t: [u64; 32];

fn main() -> u64 {
    std_ring_init(r, 10);
    let i = 0;
    while i < 8 fuel 8 {
        if std_ring_push(r, 10, (i * 5) % 8) == 0 {
            return 1;
        }
        i = i + 1;
    }
    i = 0;
    while i < 8 fuel 8 {
        a[i] = std_ring_pop(r, 10);
        i = i + 1;
    }
    std_sort_u64(a, 8);
    std_table_zero(t, 16);
    i = 0;
    while i < 8 fuel 8 {
        if std_table_put(t, 16, wadd(a[i], 1), i) == 0 {
            return 2;
        }
        i = i + 1;
    }
    std_fmt_hex(std_table_get(t, 16, 8, 99), 2);
    put('\n');
    flush();
    return 0;
}
