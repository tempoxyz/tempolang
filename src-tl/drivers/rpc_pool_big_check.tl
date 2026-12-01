// tests/node/rpc_shed: the RPC pool's budget for its longer transactions'
// pages (node/rpc_pool.tl pl_bigtake), lowered to four slots' whole
// PL_MAXIN. Four entries of PL_MAXIN bytes take it; a fifth is refused and
// changes nothing; one entry leaves and the next takes the room its pages
// leave (released: they read as zero again); a live entry that is shorter
// than its slot's counted pages gives up the rest for a newcomer. Built
// with the full-state follower (DRIVER=). Prints "pool big ..." and exits 1
// on any disagreement.
var pb_bad: u64;
var pb_k: [u8; 32] = "pool big refused=";
var pb_kt: [u8; 16] = " taken=";
var pb_kr: [u8; 16] = " released=";
var pb_kb: [u8; 16] = " bytes=";
var pb_kz: [u8; 16] = " zero=";

fn pb_fail(ok: u64) -> u64 {
    if ok == 0 {
        pb_bad = 1;
    }
    return 0;
}

@span(s, n) @pre(n <= 32) fn pb_puts(s: u64, n: u64) -> u64 {
    let i = 0;
    while i < n && load8(s + i) != 0 fuel 32 {
        put(load8(s + i));
        i = i + 1;
    }
    return 0;
}

// pl_bigm as a span (pl_maps mapped it).
@span(return, PL_BIGB) fn pb_big() -> u64 {
    if pl_bigm == 0 {
        exit(1);
    }
    return pl_bigm;
}

// Entry of n bytes live at slot i, after pl_bigtake counted its pages.
fn pb_live(i: u64, n: u64) -> u64 {
    if i >= PL_N {
        exit(1);
    }
    pl_used[i] = 1;
    pl_len[i] = n;
    return 0;
}

fn main() -> u64 {
    pl_maps();
    pl_hw = 8;
    pl_biglim = 4 * PL_MAXIN;
    let taken = 0;
    let i = 0;
    while i < 4 fuel 4 {
        let r = pl_bigtake(i, PL_MAXIN);
        taken = wadd(taken, r);
        pb_live(i, PL_MAXIN);
        i = i + 1;
    }
    pb_fail(taken == 4);
    pb_fail(pl_bigb == 4 * PL_MAXIN);
    // slot 1's bytes, written as an entry's would be
    span_st8(pb_big(), PL_BIGB, PL_MAXIN + 100, 7);
    // full, every slot live: a fifth is refused, nothing released
    let refused = wsub(1, pl_bigtake(4, PL_MAXIN));
    pb_fail(refused == 1);
    pb_fail(pl_n_bigrel == 0);
    pb_fail(pl_bigb == 4 * PL_MAXIN);
    // entry 1 leaves: its pages are released for the next
    pl_used[1] = 0;
    let t5 = pl_bigtake(4, PL_MAXIN);
    pb_fail(t5 == 1);
    pb_live(4, PL_MAXIN);
    pb_fail(pl_n_bigrel == 1);
    pb_fail(pl_bigt[1] == 0);
    let zero = span_ld8(pb_big(), PL_BIGB, PL_MAXIN + 100) == 0;
    pb_fail(zero);
    // entry 2 is replaced by a 1,500-byte one in place: its pages past the
    // first one make room for a 2-page newcomer at slot 5
    pl_len[2] = 1500;
    let t6 = pl_bigtake(5, 8000);
    pb_fail(t6 == 1);
    pb_fail(pl_bigt[2] == 4096);
    pb_fail(pl_bigt[5] == 8192);
    pb_fail(pl_n_bigrel == 2);
    pb_fail(pl_bigb == 3 * PL_MAXIN + 4096 + 8192);
    taken = wadd(wadd(taken, t5), t6);
    pb_puts(bufaddr(pb_k), 32);
    put_num(refused);
    pb_puts(bufaddr(pb_kt), 16);
    put_num(taken);
    pb_puts(bufaddr(pb_kr), 16);
    put_num(pl_n_bigrel);
    pb_puts(bufaddr(pb_kb), 16);
    put_num(pl_bigb);
    pb_puts(bufaddr(pb_kz), 16);
    put_num(zero);
    put(10);
    flush();
    if pb_bad != 0 {
        exit(1);
    }
    return 0;
}
