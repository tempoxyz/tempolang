// ndb_scale.tl: T11-scale capacity, scan-pause headroom, and wipe regression
// test for store/ndb.tl (6,000,001 live keys = 3M ring + 3M seen + pointer).

const NS_LIVE = 6000001;
const NS_CHURN = 100000;
const NS_EPS = 15;

var ns_k: [u8; 32];
var ns_v: [u8; 32];
var ns_r: [u8; 32];
var ns_bad: u64;
var ns_lost: u64;
var ns_end_live: u64;

fn ns_mix(a: u64, b: u64) -> u64 {
    let z = wadd(wmul(a, 0x9E3779B97F4A7C15), wmul(b, 0xBF58476D1CE4E5B9));
    z = wmul(z ^ (z >> 30), 0xBF58476D1CE4E5B9);
    z = wmul(z ^ (z >> 27), 0x94D049BB133111EB);
    return z ^ (z >> 31);
}

@span(p, 32) fn ns_key(p: u64, grp: u64, id: u64) -> u64 {
    pf_w64(p, 32, 0, ns_mix(grp, id));
    pf_w64(p, 32, 8, ns_mix(id, wadd(grp, 31)));
    pf_w64(p, 32, 16, grp);
    pf_w64(p, 32, 24, id);
    return 0;
}

@span(p, 32) fn ns_val(p: u64, v: u64) -> u64 {
    pf_zero(p, 32);
    if v != 0 {
        pf_w64(p, 32, 24, v);
    }
    return 0;
}

fn ns_fail(tag: u64, a: u64, b: u64, c: u64) -> u64 {
    put('F'); put('A'); put('I'); put('L'); put(' ');
    put_num(tag); put(' '); put_num(a); put(' ');
    put_num(b); put(' '); put_num(c); put(10);
    flush();
    ns_bad = wadd(ns_bad, 1);
    return 0;
}

fn ns_fill(base_grp: u64, ep: u64) -> u64 {
    let i = 0;
    while i < NS_LIVE fuel 8388608 {
        ns_key(bufaddr(ns_k), base_grp, i);
        ns_val(bufaddr(ns_v), wadd(i, 1));
        let rc = ndb_put(bufaddr(ns_k), bufaddr(ns_v), ep);
        if rc != 0 {
            ns_fail(100, base_grp, i, rc);
            return rc;
        }
        i = i + 1;
    }
    ndb_publish(ep, ep, bufaddr(ns_r));
    return 0;
}

fn ns_test_scan() -> u64 {
    if ns_fill(1, 0) != 0 {
        return 1;
    }
    ndb_scan_set(r3s_now());
    let e = 1;
    let ok = 1;
    while e <= NS_EPS && ok == 1 fuel 32 {
        let j = 0;
        while j < NS_CHURN fuel 131072 {
            let old_id = wadd(wmul(wsub(e, 1), NS_CHURN), j);
            let new_id = wadd(NS_LIVE, old_id);
            ns_key(bufaddr(ns_k), 1, old_id);
            ns_val(bufaddr(ns_v), 0);
            let rc1 = ndb_put(bufaddr(ns_k), bufaddr(ns_v), e);
            if rc1 != 0 {
                ns_fail(201, e, ndb_live(), rc1);
                ok = 0;
                break;
            }
            ns_key(bufaddr(ns_k), 1, new_id);
            ns_val(bufaddr(ns_v), wadd(new_id, 1));
            let rc2 = ndb_put(bufaddr(ns_k), bufaddr(ns_v), e);
            if rc2 != 0 {
                ns_fail(202, e, ndb_live(), rc2);
                ok = 0;
                break;
            }
            j = j + 1;
        }
        if ok == 1 {
            ndb_publish(e, e, bufaddr(ns_r));
            if ndb_reap(e) != 0 {
                exit(5);
            }
        }
        e = e + 1;
    }
    ndb_scan_set(0);
    return 0;
}

fn ns_test_wipe() -> u64 {
    if ndb_clear() != 0 {
        exit(4);
    }
    if ns_fill(2, 1) != 0 {
        return 1;
    }
    let wrc = ndb_wipe(2);
    if wrc != 0 {
        ns_fail(301, wrc, ndb_live(), ndb_rstat(2));
    }
    ndb_publish(2, 2, bufaddr(ns_r));
    let e = 3;
    while e <= 20 fuel 64 {
        ndb_publish(e, e, bufaddr(ns_r));
        if ndb_reap(e) != 0 {
            exit(6);
        }
        e = e + 1;
    }
    ns_lost = ndb_rstat(2);
    ns_end_live = ndb_live();
    if ns_lost != 0 || ns_end_live != 0 {
        ns_fail(302, ns_lost, ns_end_live, ndb_nonzero());
    }
    if ns_lost == 0 && ns_end_live == 0 && ns_fill(3, e) != 0 {
        ns_fail(303, ndb_live(), ns_lost, 0);
    }
    return 0;
}

fn main() -> u64 {
    if ndb_init() != 0 {
        exit(3);
    }
    ns_test_scan();
    ns_test_wipe();
    put('n'); put('d'); put('b'); put('_'); put('s'); put('c'); put('a'); put('l'); put('e');
    put(' '); put('b'); put('a'); put('d'); put('='); put_num(ns_bad);
    put(' '); put('l'); put('o'); put('s'); put('t'); put('='); put_num(ns_lost);
    put(' '); put('l'); put('i'); put('v'); put('e'); put('='); put_num(ns_end_live); put(10);
    flush();
    if ns_bad != 0 {
        exit(1);
    }
    return 0;
}
