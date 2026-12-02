// p2p_fetch_det: the deterministic part of net/p2p_fetch.tl (an escape
// as a whole: it reads the clock, the sockets and its arguments): its
// checked arithmetic and the rule that drops a quiet peer, which takes the
// time as an argument. Built before net/p2p_fetch.tl (its .list).

const PF_REQ_MS = 10000;      // a request's deadline; no tip yet: the quiet wait
const PF_IDLE_MS = 30000;     // caught up: 3 * PF_REQ_MS without a new tip
const PF_IDLE_K = 3;          // the quiet waits double at most this often

var pf_up_at: u64;            // when the session came up (pf_quiet_up)
var pf_tip_at: u64;           // when a certificate last raised the tip
var pf_quiet: u64;            // quiet drops since the tip last rose
var pf_qk: u64;               // the quiet waits' doublings (<= PF_IDLE_K)
var pf_n_idle: u64;           // quiet drops (the stats line's idle=)

// Arithmetic on addresses, lengths, counters and times: each trapped on
// overflow before; each halts there now (rt_fatal(70)).
fn pf_add(a: u64, b: u64) -> u64 {
    let s = wadd(a, b);
    if s >= a {
        return s;
    }
    rt_fatal(70);
    return a;
}

fn pf_inc(v: u64) -> u64 {
    if v < U64_ALL {
        return v + 1;
    }
    rt_fatal(70);
    return v;
}

fn pf_sub(a: u64, b: u64) -> u64 {
    if b <= a {
        return a - b;
    }
    rt_fatal(70);
    return 0;
}

fn pf_mul(a: u64, b: u64) -> u64 {
    if mulhi(a, b) == 0 {
        return wmul(a, b);
    }
    rt_fatal(70);
    return 0;
}

// A session came up at now.
fn pf_quiet_up(now: u64) -> u64 {
    pf_up_at = now;
    return 0;
}

// A certificate raised the tip at now: the quiet count and waits start over.
fn pf_quiet_tip(now: u64) -> u64 {
    pf_tip_at = now;
    pf_quiet = 0;
    pf_qk = 0;
    return 0;
}

// The live session, caught up (or with no tip yet), at now, of np peers:
// 1 when it is quiet and pf_drop should replace it: up PF_REQ_MS with no
// tip at all (have_tip 0), or PF_IDLE_MS since it came up and since the
// tip last rose, each doubled pf_qk times. The drop that would end a full
// round of quiet peers keeps the session instead (its wait restarts,
// doubled once more) while pf_qk is below PF_IDLE_K; past it the round
// robin goes on at the longest wait.
fn pf_idle(now: u64, have_tip: u64, np: u64) -> u64 {
    let k = pf_qk;
    if k > PF_IDLE_K {
        k = PF_IDLE_K;
    }
    let since = pf_up_at;
    let wait = PF_REQ_MS;
    if have_tip == 1 {
        wait = PF_IDLE_MS;
        if pf_tip_at > since {
            since = pf_tip_at;
        }
    }
    if now < pf_add(since, pf_mul(wait, 1 << k)) {
        return 0;
    }
    if pf_inc(pf_quiet) >= np && k < PF_IDLE_K {
        pf_quiet = 0;
        pf_qk = k + 1;
        pf_up_at = now;
        return 0;
    }
    pf_quiet = pf_inc(pf_quiet);
    if pf_quiet >= np {
        pf_quiet = 0;
    }
    pf_n_idle = pf_inc(pf_n_idle);
    return 1;
}

@deterministic;
