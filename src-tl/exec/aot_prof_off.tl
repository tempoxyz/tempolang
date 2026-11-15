// tl-exec aot_prof_off.tl: aot_prof.tl's hooks for builds that must not
// make system calls (the Zone SPF core lists): the profile is always off.
var ap_state: u64;

fn ap_enter(depth: u64) -> u64 {
    ap_state = 1;
    return 0;
}

fn ap_leave(depth: u64, code: u64, clen: u64, gin: Gas, left: Gas) -> u64 {
    return 0;
}
