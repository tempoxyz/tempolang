// @input marks a run-phase entry: it goes beside @run or @run(report),
// alone it is an attribute error (60).
// Expected: tl0c: error 60 line 4 (@input without @run)
@input fn on_req(n: u64) -> u64 {
    return n;
}

fn main() -> u64 {
    return on_req(0);
}
