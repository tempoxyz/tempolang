// The deadline is lowered to a pending deadline, then raised again: the
// wait no longer holds the wrapper's own timeout or less.
// Expected: tl0c: error 228 line 18
var waits: u64;
var dl: u64;

@blocks(ms) fn sk_wait(fd: u64, ms: u64) -> u64 {
    waits = waits | 1;
    return fd & ms & 0;
}

@blocks(ms) fn np_poll(fd: u64, ms: u64) -> u64 {
    let wait = ms;
    if dl < wait {
        wait = dl;
    }
    wait = wadd(wait, 5);
    return sk_wait(fd, wait);
}

@stage_root("the main loop")
fn main_loop() -> u64 {
    return np_poll(3, 18446744073709551615);
}

fn main() -> u64 {
    return main_loop();
}
