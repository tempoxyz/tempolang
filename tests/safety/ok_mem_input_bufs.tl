// Input paths take nothing per input from the never-freeing arena
// (docs/ARCHITECTURE.md, "Memory bounds"). save is consensus/epoch.tl
// ep_save's shape: the PATH.tmp name goes into a fixed buffer, and a
// path over 4096 bytes is refused (0) rather than sized from the input.
// win is node/handler_par_tail.tl exec_par_oclear's: the tables a window
// takes on first use sit in a first-use block of their own ("if on == 1
// { if ot == 0 { ot = ...; } }"), which counts once, where "if on == 1 &&
// ot == 0" counted per call (reject_mem_input_bufs). A million epochs and
// windows: each per-input @mem_budget(0) holds, and main's 1 GiB.
// Runs: exit 0.
const PN = 4096;
const OTB = 4194304;
var tbuf: [u8; 4104];
var ot: u64;
var olg: u64;
var wins: u64;
@mem_budget(0) fn save(tl: u64) -> u64 {
    if tl > PN {
        return 0;
    }
    let tmp = bufaddr(tbuf);
    store8(tmp + tl, 0);
    return 1;
}
@mem_budget(0) fn win(on: u64) -> u64 {
    if on == 1 {
        if ot == 0 {
            ot = arena_alloc(OTB);
            olg = arena_alloc(OTB);
        }
    }
    wins = wins + 1;
    return 0;
}
@mem_budget(1073741824) fn main() -> u64 {
    let i = 0;
    while i < 1000000 fuel 1000000 {
        save(i % 5000);
        win(i & 1);
        i = i + 1;
    }
    return 0;
}
@legacy;
