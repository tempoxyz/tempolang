// Every blocking wait carries a deadline: sk_wait's timeout is its ms
// parameter (@blocks(ms)); a caller passes a bounded number of
// milliseconds, a wrapper with its own @blocks parameter passes it on, and
// only the declared stage root (the main loop) may wait with no timeout;
// a wrapper may lower its timeout (if E < w { w = E; }) and pass that on.
// Runs: exit 0
const NO_TIMEOUT = 18446744073709551615;
const IDLE_MS = 50;
var waits: u64;

@blocks(ms) fn sk_wait(fd: u64, ms: u64) -> u64 {
    if waits < 1000 {
        waits = waits + 1;
    }
    return fd & ms & 0;
}

var pend_dl: u64;

// never waits past a pending deadline: the min idiom keeps ms or less
@blocks(ms) fn rd_wait(fd: u64, ms: u64) -> u64 {
    let wait = ms;
    if pend_dl < wait {
        wait = pend_dl;
    }
    return sk_wait(fd, wait);
}

fn rd_body(fd: u64, left: u64) -> u64 {
    let ms = left;
    if ms > 2000 {
        ms = 2000;
    }
    return rd_wait(fd, ms);
}

@stage_root("the main loop sleeps until a socket is ready")
fn main_loop() -> u64 {
    sk_wait(3, NO_TIMEOUT);
    rd_wait(3, NO_TIMEOUT);
    return rd_body(3, argc());
}

fn main() -> u64 {
    sk_wait(3, IDLE_MS);
    return main_loop();
}
