// kv_scen.tl: deterministic corruption scenarios for kv.tl's detection
// (tests/store/kv_keys.sh). Each scenario builds a store on a fresh
// simdisk, damages the durable image in one precise way, reopens, and
// checks the outcome; run with a canary argument the matching scenario must
// instead recover silently to a wrong or older state.
//   1 newest superblock rotted, one commit of its gen in the log -> 3
//     (gen marker and the scan past the stop point)
//   2 newest commit damaged in both log copies -> 4 (canary 9 rolls back)
//   3 newest commit damaged in copy A only -> exact recovery from copy B
//   5 the checksum and gen fields of the newest commit rotted in both
//     copies -> exact recovery (tags name the checksum; the gen is known)
//   4 a stale but valid page image (older gen) at a live page -> 2
//     (gen-bound page refs; canary 7 accepts it)
//   6 a checkpoint's superblock durable but its gen marker never written
//     (power loss between them), then that superblock rotted: recovery
//     falls back exactly to the older gen and the store goes on
//     committing under it; then the rotted slot reverts to its once-valid
//     image -> 3 (a commit of an older gen with a seq past the superblock's
//     proves it stale; canary 6, no scan past the stop point, rolls back)
//   7 an acknowledged commit mid-log lost in both copies -> 3 (the next
//     commit past the stop point proves it; canary 6 rolls back)
var sc_arg: [u8; 8];
var sc_key: u64;
var sc_val: u64;
var sc_buf: u64;
var sc_img: u64;
var sc_bad: u64;
var sc_vx: u64;
var sc_cn: u64;
var sc_cb: u64;
var sc_cvx: u64;

fn sc_puts(n: u64, base: u64) -> u64 {
    let i = 0;
    while i < n fuel 100000 {
        store64(sc_key, kv_mix(base + i));
        store64(sc_key + 8, i);
        store64(sc_val, base + i + sc_vx);
        kv_putk(1 + i % 2, sc_key, 9 + i % 50, sc_val, 8 + i % 300);
        i = i + 1;
    }
    return 0;
}

// 1 when the sc_cn keys of base sc_cb hold values base + i + sc_cvx.
fn sc_vals_ok() -> u64 {
    let i = 0;
    while i < sc_cn fuel 100000 {
        store64(sc_key, kv_mix(sc_cb + i));
        store64(sc_key + 8, i);
        let r = kv_getk(1 + i % 2, sc_key, 9 + i % 50, sc_buf);
        if r != 9 + i % 300 || load64(sc_buf) != sc_cb + i + sc_cvx {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

// Flips one bit of the durable byte at off.
fn sc_flip(off: u64) -> u64 {
    let a = off / 512 * 512;
    sd_read(a, sc_buf, 512);
    store8(sc_buf + off - a, load8(sc_buf + off - a) ^ 16);
    sd_write(a, sc_buf, 512);
    sd_fsync();
    return 0;
}

fn sc_fresh() -> u64 {
    sd_init(KV_DISK, 99);
    sd_faults = 0;
    kv_open();
    return 0;
}

fn sc_expect(id: u64, got: u64, want: u64) -> u64 {
    put('s'); put('c'); put('e'); put('n'); put(' '); put_num(id); put(' ');
    put('r'); put('c'); put('='); put_num(got); put(' ');
    put('w'); put('a'); put('n'); put('t'); put('='); put_num(want);
    if got != want {
        put(' '); put('F'); put('A'); put('I'); put('L');
        sc_bad = sc_bad + 1;
    }
    put(10);
    return 0;
}

// rc of kv_open, or 100 + 0/1 (0: state exact at seq want_seq, 1: other).
fn sc_open(want_seq: u64) -> u64 {
    let rc = kv_open();
    if rc != 0 {
        return rc;
    }
    if kv_seq == want_seq && kv_verify() == 0 && sc_vals_ok() == 1 {
        return 100;
    }
    return 101;
}

fn main() -> u64 {
    let canary = 0;
    if argc() > 1 {
        let n = argv(1, sc_arg, 0, 8);
        canary = sc_arg[0] - '0';
    }
    sc_key = arena_alloc(128);
    sc_val = arena_alloc(2048);
    sc_buf = arena_alloc(1024);
    sc_img = arena_alloc(KV_DISK);
    kv_init();
    // 1: S2 rotted, one gen-2 commit at log offset 0.
    sc_fresh();
    kv_canary = canary;
    sc_puts(50, 0); kv_commit(1); kv_checkpoint();
    sc_puts(50, 100); kv_commit(2); kv_checkpoint();
    sc_puts(5, 200); kv_commit(3);
    sc_flip(16 + 3);
    sc_expect(1, sc_open(3), 3);
    // 2: newest commit damaged in both copies.
    sc_fresh();
    kv_canary = canary;
    sc_puts(50, 0); kv_commit(1); kv_checkpoint();
    sc_puts(5, 300); kv_commit(2);
    let off = kv_tail;
    sc_puts(5, 400); kv_commit(3);
    // The same body word in both copies: no combination of the copies
    // restores it. (Rot in header fields recovery knows is repaired.)
    sc_flip(KV_LOG_OFF + off + 200);
    sc_flip(KV_LOG_OFF + kv_half + off + 201);
    let w = 4;
    if canary == 9 { w = 101; }
    sc_expect(2, sc_open(3), w);
    // 3: newest commit damaged in copy A only.
    sc_fresh();
    kv_canary = canary;
    sc_puts(50, 0); kv_commit(1); kv_checkpoint();
    off = kv_tail;
    sc_puts(5, 400); kv_commit(2);
    sc_flip(KV_LOG_OFF + off + 100);
    sc_expect(3, sc_open(2), 100);
    // 5: the checksum field and the gen field of the newest commit rotted
    // in both copies: the sector tags name the checksum and recovery knows
    // the gen, so it recovers exactly.
    sc_fresh();
    kv_canary = canary;
    sc_puts(50, 0); kv_commit(1); kv_checkpoint();
    sc_puts(5, 300); kv_commit(2);
    off = kv_tail;
    sc_puts(5, 400); kv_commit(3);
    sc_flip(KV_LOG_OFF + off + 50);
    sc_flip(KV_LOG_OFF + kv_half + off + 53);
    sc_flip(KV_LOG_OFF + off + 9);
    sc_flip(KV_LOG_OFF + kv_half + off + 10);
    sc_cn = 5;
    sc_cb = 400;
    sc_expect(5, sc_open(3), 100);
    sc_cn = 0;
    // 4: stale page image of an older gen put back at a live page.
    sc_fresh();
    kv_canary = canary;
    sc_puts(400, 0); kv_commit(1); kv_checkpoint();
    sd_read(0, sc_img, KV_DISK);
    sc_vx = 1000000;
    sc_puts(400, 0); kv_commit(2); kv_checkpoint();
    sc_vx = 2000000;
    sc_puts(400, 0); kv_commit(3); kv_checkpoint();
    sc_vx = 0;
    // Find a page now holding a gen-3 image that held a valid gen-1 image.
    let p = 1;
    let done = 0;
    while p < kv_npages && done == 0 fuel 100000 {
        sd_read(kv_pgoff(p), sc_buf, 512);
        let o = sc_img + kv_pgoff(p);
        if load64(sc_buf + 16) == p && load64(sc_buf + 32) == 3 && load64(o + 16) == p && load64(o + 32) == 1 {
            sd_write(kv_pgoff(p), o, KV_PAGE);
            sd_fsync();
            done = 1;
        }
        p = p + 1;
    }
    if done == 0 { put('n'); put('o'); put(' '); put('p'); put('a'); put('g'); put('e'); put(10); sc_bad = sc_bad + 1; }
    w = 2;
    if canary == 7 { w = 101; }
    sc_cn = 400;
    sc_cb = 0;
    sc_cvx = 2000000;
    sc_expect(4, sc_open(3), w);
    sc_cn = 0;
    // 6: stale superblock behind commits of the older gen.
    sc_fresh();
    kv_canary = canary;
    sc_puts(50, 0); kv_commit(1);
    sd_read(KV_LOG_OFF, sc_buf, 512);
    sd_copy(sc_img, sc_buf, 512);
    sc_puts(50, 100); kv_commit(2); kv_checkpoint();
    // Power lost before the marker: the marker sector as it was.
    sd_write(KV_LOG_OFF, sc_img, 512);
    sd_fsync();
    sd_read(512, sc_img + 512, 512);
    sc_flip(512 + 40);
    sc_expect(61, sc_open(2), 100);
    sc_puts(5, 600); kv_commit(3);
    sc_puts(5, 700); kv_commit(4);
    sd_write(512, sc_img + 512, 512);
    sd_fsync();
    w = 3;
    if canary == 6 { w = 101; }
    sc_expect(6, sc_open(4), w);
    // 7: an acknowledged commit mid-log lost in both copies.
    sc_fresh();
    kv_canary = canary;
    sc_puts(50, 0); kv_commit(1); kv_checkpoint();
    sc_puts(5, 300); kv_commit(2);
    off = kv_tail;
    sc_puts(5, 400); kv_commit(3);
    sc_puts(5, 500); kv_commit(4);
    sd_zero(sc_buf, 512);
    sd_write(KV_LOG_OFF + off, sc_buf, 512);
    sd_write(KV_LOG_OFF + kv_half + off, sc_buf, 512);
    sd_fsync();
    w = 3;
    if canary == 6 { w = 101; }
    sc_expect(7, sc_open(4), w);
    flush();
    if sc_bad != 0 { return 1; }
    return 0;
}
@legacy;
