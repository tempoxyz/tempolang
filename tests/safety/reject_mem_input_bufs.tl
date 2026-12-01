// What ok_mem_input_bufs fixed: save takes its PATH.tmp name from the
// arena on every call (consensus/epoch.tl ep_save before: 4104 bytes an
// epoch transition, never freed), and win guards its first use with
// "if on == 1 && ot == 0", which no first-use rule reads, so its tables
// count once per window (node/handler_par_tail.tl exec_par_oclear before:
// 6 MiB a TL_PARX window in the follower). Over a budget of 0 each: error
// 212 at the allocation.
// Expected (check0 and tlc mem0; build0 builds it): violation 212 line 19, violation 212 line 26
const PN = 4096;
const OTB = 4194304;
var ot: u64;
var olg: u64;
var wins: u64;
@mem_budget(0) fn save(tl: u64) -> u64 {
    if tl > PN {
        return 0;
    }
    let tn = tl + 8;
    let tmp = arena_alloc(tn);
    store8(tmp + tl, 0);
    return 1;
}
@mem_budget(0) fn win(on: u64) -> u64 {
    if on == 1 && ot == 0 {
        ot = arena_alloc(OTB);
        olg = arena_alloc(OTB);
    }
    wins = wins + 1;
    return 0;
}
fn main() -> u64 {
    let i = 0;
    while i < 1000000 fuel 1000000 {
        save(i % 5000);
        win(i & 1);
        i = i + 1;
    }
    return 0;
}
@legacy;
