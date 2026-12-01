// expect: exit 42
// calldepth() inside an inlined body (tl0c/gen.tl S_CALLDEPTH): small()
// is inlined into main, big() is too large to inline; both are called
// from main at depth 1, so each reads 2, as a real call does. main
// returns 2 * 16 + 2 = 34 (18 when the inlined read gave main's depth).
// Also through two inline levels: inner() inlined into mid() inlined
// into main reads 3. Exit 34 + 3 - 37 + 42 = 42.
@legacy;
fn small() -> u64 { return calldepth(); }
fn big() -> u64 {
    let a = 1; let b = 2; let c = 3; let d = 4; let e = 5; let f = 6; let g = 7; let h = 8;
    let i = 9; let j = 10; let k = 11; let l = 12; let m = 13; let n = 14; let o = 15; let p = 16;
    let q = a + b + c + d + e + f + g + h + i + j + k + l + m + n + o + p;
    let r = q + a + b + c + d + e + f + g + h + i + j + k + l + m + n + o + p;
    return calldepth() + 0 * r;
}
fn inner() -> u64 { return calldepth(); }
fn mid() -> u64 { return inner(); }
fn main() -> u64 { return small() * 16 + big() + mid() + 5; }
