// std::sort unit test: sorted, a permutation (same sum and xor), search.
use std::sort;

var a: [u64; 100];

fn main() -> u64 {
    let x = 88172645463325252;
    let s = 0;
    let q = 0;
    let i = 0;
    while i < 100 fuel 100 {
        x = x ^ (x << 13);
        x = x ^ (x >> 7);
        x = x ^ (x << 17);
        a[i] = x % 1000;
        s = wadd(s, a[i]);
        q = q ^ a[i];
        i = i + 1;
    }
    a[5] = 0;
    a[6] = 999;
    s = 0;
    q = 0;
    i = 0;
    while i < 100 fuel 100 {
        s = wadd(s, a[i]);
        q = q ^ a[i];
        i = i + 1;
    }
    if std_sort_is_sorted(a, 100) != 0 { return 1; }
    std_sort_u64(a, 100);
    if std_sort_is_sorted(a, 100) != 1 { return 2; }
    let s2 = 0;
    let q2 = 0;
    i = 0;
    while i < 100 fuel 100 {
        s2 = wadd(s2, a[i]);
        q2 = q2 ^ a[i];
        i = i + 1;
    }
    if s != s2 || q != q2 { return 3; }
    if a[0] != 0 || a[99] != 999 { return 4; }
    if std_sort_find(a, 100, 0) != 0 { return 5; }
    if std_sort_find(a, 100, 1000) != 100 { return 6; }
    let k = std_sort_find(a, 100, 500);
    if k > 100 { return 7; }
    if k > 0 && a[k - 1] >= 500 { return 7; }
    if k < 100 && a[k] < 500 { return 8; }
    std_sort_u64(a, 1);
    std_sort_u64(a, 0);
    return 0;
}
