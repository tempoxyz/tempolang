// v2_bench.tl: datadir v2's per-block engine cost on an imported store
// (store/v2.tl over a file, store/v2_file.tl), the shape of a TIP-20
// transfer block: per block N transfers, each two balance slots of one
// token owner (random existing or new holders) and one new slot of another
// owner (the nonce ring), plus the sender's account; then v2_root_pending
// and v2_commit. Prints per block the ms of staging, root and commit and
// the page reads, page writes and rehashes they made.
//
//   v2_bench <state.v2> <blocks> <transfers per block> <seed> <token addr> <ring addr> <sender addr>
// (addresses as 40 hex digits, the owners of the store's slots)

var vb_path: [u8; 4096];
var vb_arg: [u8; 128];
var vb_a: [u8; 32];
var vb_b: [u8; 32];
var vb_c: [u8; 32];
var vb_slot: [u8; 32];
var vb_val: [u8; 32];
var vb_bal: [u8; 32];
var vb_ch: [u8; 32];
var vb_cc: [u8; 32];
var vb_acc: [u8; 136];
var vb_root: [u8; 32];
var vb_ts: [u8; 16];
var vb_rng: u64;

fn vb_ms() -> u64 {
    syscall6(228, 1, bufaddr(vb_ts), 0, 0, 0, 0);
    return load64(bufaddr(vb_ts)) * 1000 + load64(bufaddr(vb_ts) + 8) / 1000000;
}

fn vb_r() -> u64 {
    let x = vb_rng;
    x = x ^ (x << 13);
    x = x ^ (x >> 7);
    x = x ^ (x << 17);
    vb_rng = x;
    return x;
}

fn vb_num(i: u64) -> u64 {
    let n = argv(i, vb_arg, 0, 64);
    let v = 0;
    let j = 0;
    while j < n fuel 64 {
        let c = vb_arg[j];
        if c >= '0' && c <= '9' {
            v = v * 10 + c - '0';
        }
        j = j + 1;
    }
    return v;
}

fn vb_hex(c: u64) -> u64 {
    if c >= '0' && c <= '9' {
        return c - '0';
    }
    if c >= 'a' && c <= 'f' {
        return c - 'a' + 10;
    }
    return c - 'A' + 10;
}

fn vb_addr(i: u64, dst: u64) -> u64 {
    let n = argv(i, vb_arg, 0, 64);
    let o = 0;
    if n >= 2 && vb_arg[1] == 'x' {
        o = 2;
    }
    let j = 0;
    while j < 20 fuel 20 {
        store8(dst + j, vb_hex(vb_arg[o + 2 * j]) * 16 + vb_hex(vb_arg[o + 2 * j + 1]));
        j = j + 1;
    }
    return 0;
}

fn vb_rand32(p: u64) -> u64 {
    let i = 0;
    while i < 32 fuel 4 {
        store64(p + i, vb_r());
        i = i + 8;
    }
    return 0;
}

fn main() -> u64 {
    let n = argv(1, vb_path, 0, 4000);
    vb_path[n] = 0;
    let blocks = vb_num(2);
    let per = vb_num(3);
    vb_rng = vb_num(4) * 2654435761 + 7;
    vb_addr(5, bufaddr(vb_a));
    vb_addr(6, bufaddr(vb_b));
    vb_addr(7, bufaddr(vb_c));
    let t0 = vb_ms();
    let rc = v2_open(bufaddr(vb_path));
    put('o'); put('p'); put('e'); put('n'); put(' '); put_num(rc); put(' '); put_num(vb_ms() - t0); put(' '); put('m'); put('s'); put(' ');
    put('r'); put(' '); put_num(v2_stat(0)); put(10);
    flush();
    if rc != 0 {
        exit(1);
    }
    let k = 0;
    while k < blocks fuel 1000000 {
        let r0 = v2_stat(0);
        let w0 = v2_stat(1);
        let h0 = v2_stat(2);
        let a = vb_ms();
        let i = 0;
        while i < per fuel 100000000 {
            // two balance slots of the token, one new ring slot
            vb_rand32(bufaddr(vb_slot));
            vb_rand32(bufaddr(vb_val));
            store64(bufaddr(vb_val), 0);
            store64(bufaddr(vb_val) + 8, 0);
            store64(bufaddr(vb_val) + 16, 0);
            v2_put_slot(bufaddr(vb_a), bufaddr(vb_slot), bufaddr(vb_val));
            vb_rand32(bufaddr(vb_slot));
            v2_put_slot(bufaddr(vb_a), bufaddr(vb_slot), bufaddr(vb_val));
            vb_rand32(bufaddr(vb_slot));
            v2_put_slot(bufaddr(vb_b), bufaddr(vb_slot), bufaddr(vb_val));
            i = i + 1;
        }
        v2_account(bufaddr(vb_c), bufaddr(vb_acc));
        v2_put_account(bufaddr(vb_c), load64(bufaddr(vb_acc)) + 1, bufaddr(vb_acc) + 8, bufaddr(vb_acc) + 40, bufaddr(vb_acc) + 104);
        let b = vb_ms();
        let rr = v2_root_pending(bufaddr(vb_root));
        let c = vb_ms();
        let rmid = v2_stat(0);
        let hmid = v2_stat(2);
        let rr2 = v2_commit(k + 1);
        let d = vb_ms();
        put('b'); put(' '); put_num(k); put(' ');
        put('s'); put('t'); put('a'); put('g'); put('e'); put('='); put_num(b - a); put(' ');
        put('r'); put('o'); put('o'); put('t'); put('='); put_num(c - b); put(' ');
        put('c'); put('o'); put('m'); put('m'); put('i'); put('t'); put('='); put_num(d - c); put(' ');
        put('r'); put('e'); put('a'); put('d'); put('s'); put('='); put_num(v2_stat(0) - r0); put(' ');
        put('w'); put('r'); put('i'); put('t'); put('e'); put('s'); put('='); put_num(v2_stat(1) - w0); put(' ');
        put('h'); put('a'); put('s'); put('h'); put('='); put_num(v2_stat(2) - h0); put(' ');
        put('r'); put('r'); put('='); put_num(rmid - r0); put(' ');
        put('r'); put('h'); put('='); put_num(hmid - h0); put(' ');
        put('r'); put('c'); put('='); put_num(rr); put('/'); put_num(rr2); put(10);
        flush();
        k = k + 1;
    }
    return 0;
}
@legacy;
