// Scenario regressions for the Simplex voter (src-tl/consensus/simplex.tl),
// each a minimal deterministic repro of a bug the long-horizon DST
// (drivers/simplex_long_dst.tl) found. Build: rt.tl crypto/sha256.tl
// consensus/simplex.tl drivers/simplex_regress.tl. Prints "ok N" or
// "FAIL N" per scenario and exits 1 on any failure (the last scenario
// traps the process on a voter without the view bound):
//   1 a view finalized while certification is pending is left
//   2 certification pending, then a timeout nullify: the view is left once
//     certification answers
//   3 after 70 nullified views (past the view window) the leader proposes
//     on the last notarized view, and the parent check accepts it
//   4 a voter far behind skips ahead on a nullification certificate
//   5 no finalize in an equivocated view
//   6 a restart keeps the anchor and its nullified run
//   7 votes, certificates and seeds at any u64 view are refused, not a trap
// n = 4, node 0 under test, round-robin leaders (view v: v mod 4).

var rg_ver: u64;
var rg_cert: u64;
var rg_prop: u64;
var rg_fin: u64;
var rg_bad: u64;
var rg_d: u64;
var rg_g: u64;

fn node_propose(parent: u64, view: u64, ts_ms: u64, out: u64) -> u64 {
    rg_prop = view;
    sx_copy(out, rg_dig(1000 + view), 32);
    return 1;
}

fn node_verify(parent: u64, digest: u64) -> u64 {
    return rg_ver;
}

fn node_certify(digest: u64) -> u64 {
    return rg_cert;
}

fn node_block(digest: u64, bytes: u64, len: u64) -> u64 {
    return 0;
}

fn node_finalized(digest: u64, epoch: u64, view: u64, cert: u64, certlen: u64) -> u64 {
    rg_fin = rg_fin + 1;
    return 0;
}

fn journal_persist(addr: u64, len: u64) -> u64 {
    return 0;
}

// A digest naming x.
fn rg_dig(x: u64) -> u64 {
    let a = rg_d + (x % 2048) * 32;
    sx_put64(a, x);
    store8(a + 8, 0x7e);
    return a;
}

fn rg_init() -> u64 {
    rg_ver = 1;
    rg_cert = 1;
    rg_prop = 0;
    rg_fin = 0;
    sx_init(0, 4, 0, 0, 0, 0, 100, rg_g);
    return 0;
}

// Whether the last handler sent a vote of kind at view v.
fn rg_sent(kind: u64, v: u64) -> u64 {
    let o = 0;
    while o < sx_ob_n fuel SX_OBMAX {
        if sx_ob_kind[o] == kind && sx_ob_view[o] == v {
            return 1;
        }
        o = o + 1;
    }
    return 0;
}

fn rg_report(n: u64, ok: u64) -> u64 {
    if ok == 1 {
        put('o');
        put('k');
    } else {
        put('F');
        put('A');
        put('I');
        put('L');
        rg_bad = rg_bad + 1;
    }
    put(' ');
    put_num(n);
    put(10);
    flush();
    return 0;
}

// View 1's proposal (leader 1, parent genesis) notarized by votes 1, 2, 3.
fn rg_notarize_v1(x: u64) -> u64 {
    sx_on_vote(1, SX_NOTARIZE, 1, 0, 1, 0, rg_dig(x));
    sx_on_vote(2, SX_NOTARIZE, 2, 0, 1, 0, rg_dig(x));
    sx_on_vote(3, SX_NOTARIZE, 3, 0, 1, 0, rg_dig(x));
    return 0;
}

fn sc_fin_pending() -> u64 {
    rg_init();
    rg_cert = 2;
    rg_notarize_v1(11);
    let ok = 1;
    if sx_view[0] != 1 {
        ok = 0;
    }
    sx_on_vote(4, SX_FINALIZE, 1, 0, 1, 0, rg_dig(11));
    sx_on_vote(5, SX_FINALIZE, 2, 0, 1, 0, rg_dig(11));
    sx_on_vote(6, SX_FINALIZE, 3, 0, 1, 0, rg_dig(11));
    sx_on_timeout(300);
    if sx_view[0] < 2 || rg_fin != 1 || sx_deadline[0] < 300 {
        ok = 0;
    }
    return rg_report(1, ok);
}

fn sc_null_then_certify() -> u64 {
    rg_init();
    rg_cert = 2;
    rg_notarize_v1(12);
    sx_on_timeout(150);
    let ok = rg_sent(SX_NULLIFY, 1);
    rg_cert = 1;
    sx_on_timeout(160);
    if sx_view[0] < 2 {
        ok = 0;
    }
    return rg_report(2, ok);
}

// Views 2 .. last nullified by certificates.
fn rg_nullify_to(last: u64) -> u64 {
    let v = 2;
    while v <= last fuel 4096 {
        sx_on_cert(v * 10, SX_NULLIFY, 0, v, 0, rg_g, 0, 0);
        v = v + 1;
    }
    return 0;
}

fn sc_long_null_run() -> u64 {
    rg_init();
    rg_notarize_v1(13);
    // View 72 is led by node 0: entering it, it proposes on view 1.
    rg_nullify_to(71);
    let ok = 1;
    if sx_view[0] != 72 || rg_prop != 72 || rg_sent(SX_NOTARIZE, 72) == 0 {
        ok = 0;
    }
    // View 73 (leader 1) on view 1 too, once 72 is nullified.
    sx_on_cert(800, SX_NULLIFY, 0, 72, 0, rg_g, 0, 0);
    sx_on_vote(801, SX_NOTARIZE, 1, 0, 73, 1, rg_dig(14));
    if sx_view[0] != 73 || rg_sent(SX_NOTARIZE, 73) == 0 {
        ok = 0;
    }
    return rg_report(3, ok);
}

fn sc_far_null() -> u64 {
    rg_init();
    sx_on_cert(10, SX_NULLIFY, 0, 200, 0, rg_g, 0, 0);
    let ok = 1;
    if sx_view[0] != 201 {
        ok = 0;
    }
    return rg_report(4, ok);
}

fn sc_equivocation() -> u64 {
    rg_init();
    // Leader 1 proposes A to us; B is notarized by the others.
    sx_on_vote(1, SX_NOTARIZE, 1, 0, 1, 0, rg_dig(15));
    let ok = rg_sent(SX_NOTARIZE, 1);
    sx_on_cert(2, SX_NOTARIZE, 0, 1, 0, rg_dig(16), 0, 0);
    if rg_sent(SX_FINALIZE, 1) == 1 || sx_view[0] != 2 {
        ok = 0;
    }
    return rg_report(5, ok);
}

fn sc_restore_anchor() -> u64 {
    rg_init();
    rg_notarize_v1(17);
    rg_nullify_to(70);
    sx_restore(900);
    let ok = 1;
    if sx_anc_v[0] != 1 || sx_null_to[0] != 70 || sx_view[0] < 71 {
        ok = 0;
    }
    return rg_report(6, ok);
}

fn sc_huge_view() -> u64 {
    rg_init();
    let top = 18446744073709551615;
    sx_on_vote(1, SX_NULLIFY, 1, 0, top, 0, rg_g);
    sx_on_vote(2, SX_NOTARIZE, 2, 0, top - 10, top - 11, rg_dig(18));
    sx_on_cert(3, SX_FINALIZE, 0, top, top - 1, rg_dig(18), 0, 0);
    sx_elector(0, SX_EL_V0);
    sx_on_seed(4, top, rg_d);
    sx_on_cert(5, SX_NOTARIZE, 0, top - 1, 0, rg_dig(18), rg_d, 2 * SX_SEEDLEN);
    let ok = 1;
    if sx_view[0] != 1 {
        ok = 0;
    }
    return rg_report(7, ok);
}

fn main() -> u64 {
    rg_d = arena_alloc(2048 * 32);
    rg_g = arena_alloc(64);
    sc_fin_pending();
    sc_null_then_certify();
    sc_long_null_run();
    sc_far_null();
    sc_equivocation();
    sc_restore_anchor();
    sc_huge_view();
    if rg_bad != 0 {
        return 1;
    }
    return 0;
}
