// std::os: two monotonic readings in order, and the seconds field the
// kernel wrote. Exits 0.
use std::os;

var t_ts: [u8; 16];

fn main() -> u64 {
    let a = std_os_clock_ns(1, bufaddr(t_ts));
    let b = std_os_clock_ns(1, bufaddr(t_ts));
    if a == 0 || b < a {
        return 1;
    }
    if load64(bufaddr(t_ts)) != b / 1000000000 {
        return 2;
    }
    if std_os_clock_ns(0, bufaddr(t_ts)) / 1000000000 < 1700000000 {
        return 3;
    }
    return 0;
}
