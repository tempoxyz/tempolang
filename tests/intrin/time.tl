// tests/intrin/time.tl: clock_gettime (228), nanosleep (35) and futex
// (202) against their contracts (src-tl/tl0c/intrinsics.tl).
@trusted("differential tests of the kernel's syscall contracts: raw sites on purpose");

fn main() -> u64 {
    // clock_gettime(clk, ts): 16 bytes at ts, all written.
    let t = gbuf(16);
    eq_(228, 1, syscall6(228, 1, t, 0, 0, 0, 0), 0);
    yes(228, 2, load64(t) != 0 || load64(t + 8) != 0, load64(t));
    tight(228, 3, syscall6(228, 1, t + 1, 0, 0, 0, 0));
    // nanosleep(req, rem): 16 bytes at req, all read; rem 0 or 16 bytes.
    let q = gbuf(16);
    store64(q + 8, 1000);
    eq_(35, 1, syscall6(35, q, 0, 0, 0, 0, 0), 0);
    let m = gbuf(16);
    eq_(35, 2, syscall6(35, q, m, 0, 0, 0, 0), 0);
    tight(35, 3, syscall6(35, q + 1, 0, 0, 0, 0, 0));
    // futex(w, op, v, ts, 0, 0): the word is 4 of the contract's 8 bytes.
    let w = gbuf(8);
    store64(w, 5);
    // wait on a value that differs: -EAGAIN after reading the word
    eq_(202, 1, syscall6(202, w, 128, 6, 0, 0, 0), EAGAIN);
    eq_(202, 2, syscall6(202, w, 0, 6, 0, 0, 0), EAGAIN);
    // wake, private and shared
    eq_(202, 3, syscall6(202, w, 129, 1, 0, 0, 0), 0);
    eq_(202, 4, syscall6(202, w, 1, 1, 0, 0, 0), 0);
    // the word read is the 4 aligned bytes at w (the contract allows 8): the
    // last 4 before the page hold, the next aligned word is the page and
    // faults (a word not 4-aligned is -EINVAL before any read)
    let w4 = w + 4;
    store8(w4, 7);
    eq_(202, 5, syscall6(202, w4, 128, 8, 0, 0, 0), EAGAIN);
    tight(202, 6, syscall6(202, w4 + 4, 128, 8, 0, 0, 0));
    // a wait with a timeout: 16 bytes of timespec, all read
    let ts = gbuf(16);
    store64(ts + 8, 1000);
    eq_(202, 7, syscall6(202, w, 128, 5, ts, 0, 0), ETIMEDOUT);
    tight(202, 8, syscall6(202, w, 128, 5, ts + 1, 0, 0));
    return finish();
}
