// A key-length form of node/rpc_json.tl's rq_get for checked callers whose
// key is written at run time (a @cstr key is proven only for constant
// strings). A file of its own: tl0c emits every function it is given, so it
// stays out of the node builds (which link rpc_json.tl) and leaves their
// ELFs unchanged. It walks the object with rpc_json.tl's own scanners
// (rq_ws_i, rq_str_end_i, rq_skip_i) and sets rq_vo/rq_vn/rq_voff as
// rq_get does.
@deterministic;

// Whether a[0..l] equals k[0..kl].
@span(a, l, k, kl) fn rq_eqn_s(a: u64, l: u64, k: u64, kl: u64) -> u64 {
    if l != kl {
        return 0;
    }
    let i = 0;
    while i < l && i < kl fuel 268435456 {
        if load8(a + i) != load8(k + i) {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

// Whether b[o..o+l] equals k[0..kl] (0 when o..o+l is not inside b[0..n]).
@span(b, n, k, kl) fn rq_eqn_at(b: u64, n: u64, o: u64, l: u64, k: u64, kl: u64) -> u64 {
    if o > n || l > n - o {
        return 0;
    }
    return rq_eqn_s(b + o, l, k, kl);
}

// rq_getn(o, n, k, kl): rq_get with the key k[0..kl] (no NUL needed): in
// the object at o[0..n], the value of the first key equal to k; sets
// rq_vo/rq_vn/rq_voff and returns 1, or 0 when absent or malformed.
@span(o, n, k, kl) fn rq_getn(o: u64, n: u64, k: u64, kl: u64) -> u64 {
    if n == 0 || n > 268435456 {
        return 0;
    }
    let p = rq_ws_i(o, n, 0);
    if p >= n || load8(o + p) != '{' {
        return 0;
    }
    p = rq_ws_i(o, n, p + 1);
    if p < n && load8(o + p) == '}' {
        return 0;
    }
    let it = 0;                  // iterations: each takes at least one byte of o
    while it < n && p < n fuel 268435456 {
        it = it + 1;
        p = rq_ws_i(o, n, p);
        if p >= n || load8(o + p) != '"' {
            return 0;
        }
        let ke = rq_str_end_i(o, n, p);
        if ke <= p || ke > n {
            return 0;
        }
        let ql = ke - p;         // the key with its quotes
        if ql < 2 {
            return 0;
        }
        let hit = rq_eqn_at(o, n, p + 1, ql - 2, k, kl);
        p = rq_ws_i(o, n, ke);
        if p >= n || load8(o + p) != ':' {
            return 0;
        }
        let vs = rq_ws_i(o, n, p + 1);
        let ve = rq_skip_i(o, n, vs);
        if ve == 0 || ve < vs {
            return 0;
        }
        if hit == 1 {
            rq_vo = rq_at(o, vs);
            rq_vn = ve - vs;
            rq_voff = vs;
            return 1;
        }
        p = rq_ws_i(o, n, ve);
        if p >= n || load8(o + p) != ',' {
            return 0;
        }
        p = p + 1;
    }
    return 0;
}
