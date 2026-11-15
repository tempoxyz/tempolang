// Simplex's own resolver: commonware-consensus 2026.10.0
// simplex/actors/resolver over commonware-resolver's p2p wire on channel 2
// (Tempo's RESOLVER_CHANNEL_IDENT, epoch-muxed like votes and
// certificates: one resolver per epoch). It fetches the certificates a
// proposal's ancestry needs (above all the nullifications of the views
// between its parent and its view) and serves the ones held.
// Build after consensus/codec.tl. Names sq_. No I/O: the caller sends what
// it returns (the validator over net/peers.tl, the DST over its queue).
//
// Wire (commonware_resolver::p2p::wire, key commonware_utils U64):
//   Message = id: u64 big-endian || payload
//   payload = 0x00 view: u64 big-endian (Request)
//           | 0x01 varint_u32(len) || Certificate (Response)
//           | 0x02 (Error: the peer has nothing to serve)
// The Certificate is the channel-1 encoding: tag (0 notarization, 1
// nullification, 2 finalization), then the proposal (or round) and the two
// signatures.
//
// Serving (State::produce): the highest finalization when the view is at or
// below it; else the notarization of exactly that view; else its
// nullification (Tempo's elector::Random allows only single-view terms, so
// a nullification covers its own view alone); else, at or below the floor
// (the highest notarization held), the floor's notarization; else Error
// (commonware drops the response and its engine sends Error).
// Validation (Actor::validate): the response decodes, a nullification is of
// the requested view, a notarization or finalization at or above it, of the
// requested epoch; the caller then checks its signatures. Only a
// nullification of the view or a finalization at or above it settles a
// request (State::settled for a nullification ask); any other valid
// answer is taken (the caller feeds it to the voter) and the next member
// is asked.
//
// Fetching: at most SQ_INF requests in flight per instance, each to one
// member: the first to the request's target (the proposal's leader) when
// given and connected, then the others in turn; a member is asked again
// only after every connected one was. A request times out after sq_tmo ms
// (Tempo's fetch_timeout, 2 s) and is retried sq_retry ms after a timeout,
// an Error or an answer that does not settle it (fetch_retry_delay, 100
// ms); it is dropped once settled (sq_cert of its nullification, a
// finalization at or above it), finalized (sq_tick's finv) or after SQ_AGE.
//
//   sq_init()                        buffers for SQ_NI instances
//   sq_select(i)                     the instance the calls below act on
//   sq_reset(ep) / sq_forget()       empty the store (a new epoch) / drop
//                                    the requests (a restart)
//   sq_cert(m, n)                    a verified certificate (tag and body)
//                                    to serve; settles requests it answers
//   sq_held(ep, v) -> address        the nullification of (ep, v) held, its
//                                    length in sq_hlen; 0 none
//   sq_want(ep, v, target, at) -> 1  fetch the certificate of view v from
//                                    time at on (target: a member to ask
//                                    first, SQ_NONE none)
//   sq_tick(now, finv, up, me, n) -> k  the next request due in sq_tx (k
//                                    bytes) for member sq_to, 0 none; up:
//                                    bitmask of connected members
//   sq_decode(m, n) -> 1 ok          sq_id, sq_kind (0 request, 1 response,
//                                    2 error); sq_kview; sq_off, sq_len
//   sq_answer(ep, m) -> k            the answer to the request sq_decode
//                                    read, in sq_tx: Response or Error
//   sq_on_resp(from, now) -> 3       a decoded Response or Error from from:
//                                    3 when a Response answers a request in
//                                    flight (certificate at m + sq_off,
//                                    sq_len bytes; the request's sq_cep,
//                                    sq_cview)
//   sq_check(c, cl, ep, v) -> 1      c decodes (cw_* set) and may answer v
//   sq_result(now, ok) -> 1 settled  the caller's verdict on that answer
//                                    (ok: sq_check and the signatures
//                                    passed)
//   sq_req / sq_resp / sq_err        encoders; their lengths

const SQ_NI = 4;
const SQ_N = 1024;
const SQ_CMAX = 256;
const SQ_W = 64;
const SQ_INF = 16;
const SQ_AGE = 30000;
const SQ_NONE = 18446744073709551615;

var sq_inst: u64;
var sq_tmo: u64;
var sq_retry: u64;

// Certificates held, per instance at sq_inst * SQ_N + view % SQ_N:
// notarizations (z) and nullifications (x); the store's epoch, its highest
// finalization and its floor (the highest notarization's view).
var sq_zv: [u64; 4096];
var sq_zl: [u64; 4096];
var sq_xv: [u64; 4096];
var sq_xl: [u64; 4096];
var sq_zbuf: u64;
var sq_xbuf: u64;
var sq_ep: [u64; 4];
var sq_fv: [u64; 4];
var sq_fl: [u64; 4];
var sq_fbuf: u64;
var sq_floor: [u64; 4];

// Requests, per instance at sq_inst * SQ_W + e: state (0 free, 1 waiting
// from sq_at, 2 in flight until sq_dl), epoch, view, first member to ask,
// members asked (bitmask), the request's id and member.
var sq_st: [u64; 256];
var sq_at: [u64; 256];
var sq_born: [u64; 256];
var sq_dl: [u64; 256];
var sq_we: [u64; 256];
var sq_wv: [u64; 256];
var sq_tgt: [u64; 256];
var sq_tried: [u64; 256];
var sq_rid: [u64; 256];
var sq_peer: [u64; 256];
var sq_rr: [u64; 4];
var sq_nid: u64;

var sq_tx: u64;
var sq_to: u64;
var sq_id: u64;
var sq_kind: u64;
var sq_kview: u64;
var sq_off: u64;
var sq_len: u64;
var sq_pos: u64;
var sq_bad_rd: u64;
var sq_ce: u64;
var sq_cep: u64;
var sq_cview: u64;
var sq_ckind: u64;
var sq_cv: u64;
var sq_hlen: u64;

// Counts (all instances): requests sent, responses, Errors, timeouts,
// invalid answers, settled, valid but unsettled, unmatched; requests in,
// answered, Error.
var sq_reqs: u64;
var sq_resps: u64;
var sq_errs: u64;
var sq_tmos: u64;
var sq_bad: u64;
var sq_got: u64;
var sq_unres: u64;
var sq_late: u64;
var sq_inreq: u64;
var sq_served: u64;
var sq_serr: u64;

fn sq_init() -> u64 {
    sq_zbuf = arena_alloc(SQ_NI * SQ_N * SQ_CMAX);
    sq_xbuf = arena_alloc(SQ_NI * SQ_N * SQ_CMAX);
    sq_fbuf = arena_alloc(SQ_NI * SQ_CMAX);
    sq_tx = arena_alloc(SQ_CMAX + 64);
    if sq_tmo == 0 {
        sq_tmo = 2000;
    }
    if sq_retry == 0 {
        sq_retry = 100;
    }
    return 0;
}

@total fn sq_select(i: u64) -> u64 {
    sq_inst = i;
    return 0;
}

fn sq_cpy(dst: u64, src: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 4294967296 {
        store8(dst + i, load8(src + i));
        i = i + 1;
    }
    return n;
}

fn sq_forget() -> u64 {
    let i = 0;
    while i < SQ_W fuel SQ_W {
        sq_st[sq_inst * SQ_W + i] = 0;
        i = i + 1;
    }
    return 0;
}

fn sq_reset(ep: u64) -> u64 {
    let b = sq_inst * SQ_N;
    let i = 0;
    while i < SQ_N fuel SQ_N {
        sq_zl[b + i] = 0;
        sq_xl[b + i] = 0;
        i = i + 1;
    }
    sq_ep[sq_inst] = ep;
    sq_fl[sq_inst] = 0;
    sq_fv[sq_inst] = 0;
    sq_floor[sq_inst] = 0;
    sq_forget();
    return 0;
}

// --- codec ----------------------------------------------------------------------

fn sq_put64(out: u64, x: u64) -> u64 {
    let i = 0;
    while i < 8 fuel 8 {
        store8(out + i, (x >> (56 - 8 * i)) & 255);
        i = i + 1;
    }
    return 8;
}

fn sq_get64(m: u64) -> u64 {
    let x = 0;
    let i = 0;
    while i < 8 fuel 8 {
        x = (x << 8) | load8(m + i);
        i = i + 1;
    }
    return x;
}

fn sq_req(out: u64, id: u64, view: u64) -> u64 {
    sq_put64(out, id);
    store8(out + 8, 0);
    sq_put64(out + 9, view);
    return 17;
}

fn sq_resp(out: u64, id: u64, c: u64, cl: u64) -> u64 {
    sq_put64(out, id);
    store8(out + 8, 1);
    let k = cw_put_uint(out, 9, cl);
    sq_cpy(out + k, c, cl);
    return k + cl;
}

fn sq_err(out: u64, id: u64) -> u64 {
    sq_put64(out, id);
    store8(out + 8, 2);
    return 9;
}

// Canonical LEB128 of at most bits bits at m[sq_pos..n); sq_bad_rd = 1 when
// bad (truncated, too long, a bit past the type, a zero continuation).
fn sq_uint(m: u64, n: u64, bits: u64) -> u64 {
    sq_bad_rd = 1;
    let v = 0;
    let sh = 0;
    let i = 0;
    while i < 10 fuel 10 {
        if sq_pos >= n || sh >= bits {
            return 0;
        }
        let b = load8(m + sq_pos);
        sq_pos = sq_pos + 1;
        let x = b & 127;
        if bits - sh < 7 && (x >> (bits - sh)) != 0 {
            return 0;
        }
        v = v | (x << sh);
        if (b & 128) == 0 {
            if i > 0 && b == 0 {
                return 0;
            }
            sq_bad_rd = 0;
            return v;
        }
        sh = sh + 7;
        i = i + 1;
    }
    return 0;
}

fn sq_decode(m: u64, n: u64) -> u64 {
    if n < 9 {
        return 0;
    }
    sq_id = sq_get64(m);
    sq_kind = load8(m + 8);
    if sq_kind == 0 {
        if n != 17 {
            return 0;
        }
        sq_kview = sq_get64(m + 9);
        return 1;
    }
    if sq_kind == 2 {
        return n == 9;
    }
    if sq_kind != 1 {
        return 0;
    }
    sq_pos = 9;
    let len = sq_uint(m, n, 32);
    if sq_bad_rd == 1 || sq_pos + len != n {
        return 0;
    }
    sq_off = sq_pos;
    sq_len = len;
    return 1;
}

// --- the store (served) -----------------------------------------------------------

// Tag, epoch and view of certificate m[0..n) into sq_ckind, sq_cep, sq_cv.
fn sq_head(m: u64, n: u64) -> u64 {
    if n < 3 || n > SQ_CMAX {
        return 0;
    }
    sq_ckind = load8(m);
    if sq_ckind > 2 {
        return 0;
    }
    sq_pos = 1;
    sq_cep = sq_uint(m, n, 64);
    if sq_bad_rd == 1 {
        return 0;
    }
    sq_cv = sq_uint(m, n, 64);
    if sq_bad_rd == 1 {
        return 0;
    }
    return 1;
}

// Requests for view v of epoch ep (all = 1: every view at or below v) are
// settled.
fn sq_settle(ep: u64, v: u64, all: u64) -> u64 {
    let i = 0;
    while i < SQ_W fuel SQ_W {
        let e = sq_inst * SQ_W + i;
        if sq_st[e] != 0 && sq_we[e] == ep && (sq_wv[e] == v || (all == 1 && sq_wv[e] <= v)) {
            sq_st[e] = 0;
        }
        i = i + 1;
    }
    return 0;
}

fn sq_cert(m: u64, n: u64) -> u64 {
    if sq_head(m, n) == 0 || sq_cv == 0 {
        return 0;
    }
    let i = sq_inst;
    if sq_cep > sq_ep[i] {
        sq_reset(sq_cep);
    }
    if sq_cep != sq_ep[i] {
        return 0;
    }
    let v = sq_cv;
    let e = i * SQ_N + v % SQ_N;
    if sq_ckind == VoteKind.Nullify {
        sq_xv[e] = v;
        sq_xl[e] = n;
        sq_cpy(sq_xbuf + e * SQ_CMAX, m, n);
        sq_settle(sq_cep, v, 0);
        return 1;
    }
    if sq_ckind == VoteKind.Finalize {
        if sq_fl[i] == 0 || v > sq_fv[i] {
            sq_fv[i] = v;
            sq_fl[i] = n;
            sq_cpy(sq_fbuf + i * SQ_CMAX, m, n);
        }
        sq_settle(sq_cep, v, 1);
        return 1;
    }
    sq_zv[e] = v;
    sq_zl[e] = n;
    sq_cpy(sq_zbuf + e * SQ_CMAX, m, n);
    if v > sq_floor[i] {
        sq_floor[i] = v;
    }
    return 1;
}

fn sq_held(ep: u64, v: u64) -> u64 {
    let e = sq_inst * SQ_N + v % SQ_N;
    if ep != sq_ep[sq_inst] || sq_xl[e] == 0 || sq_xv[e] != v {
        return 0;
    }
    sq_hlen = sq_xl[e];
    return sq_xbuf + e * SQ_CMAX;
}

// The certificate to serve for view v of epoch ep: its address (length in
// sq_hlen), 0 none.
fn sq_produce(ep: u64, v: u64) -> u64 {
    let i = sq_inst;
    if ep != sq_ep[i] || v == 0 {
        return 0;
    }
    if sq_fl[i] != 0 && v <= sq_fv[i] {
        sq_hlen = sq_fl[i];
        return sq_fbuf + i * SQ_CMAX;
    }
    let e = i * SQ_N + v % SQ_N;
    if sq_zl[e] != 0 && sq_zv[e] == v {
        sq_hlen = sq_zl[e];
        return sq_zbuf + e * SQ_CMAX;
    }
    if sq_xl[e] != 0 && sq_xv[e] == v {
        sq_hlen = sq_xl[e];
        return sq_xbuf + e * SQ_CMAX;
    }
    let f = sq_floor[i];
    if f == 0 || v > f {
        return 0;
    }
    e = i * SQ_N + f % SQ_N;
    if sq_zl[e] != 0 && sq_zv[e] == f {
        sq_hlen = sq_zl[e];
        return sq_zbuf + e * SQ_CMAX;
    }
    return 0;
}

fn sq_answer(ep: u64, m: u64) -> u64 {
    sq_inreq = sq_inreq + 1;
    let c = sq_produce(ep, sq_kview);
    if c == 0 {
        sq_serr = sq_serr + 1;
        return sq_err(sq_tx, sq_id);
    }
    sq_served = sq_served + 1;
    return sq_resp(sq_tx, sq_id, c, sq_hlen);
}

// --- fetching -------------------------------------------------------------------

fn sq_find(ep: u64, v: u64) -> u64 {
    let i = 0;
    while i < SQ_W fuel SQ_W {
        let e = sq_inst * SQ_W + i;
        if sq_st[e] != 0 && sq_we[e] == ep && sq_wv[e] == v {
            return e;
        }
        i = i + 1;
    }
    return SQ_NONE;
}

fn sq_want(ep: u64, v: u64, target: u64, at: u64) -> u64 {
    if sq_held(ep, v) != 0 {
        return 0;
    }
    let e = sq_find(ep, v);
    if e != SQ_NONE {
        if sq_st[e] == 1 && at < sq_at[e] {
            sq_at[e] = at;
        }
        return 0;
    }
    // a free entry, else the waiting one of the highest view above v (a
    // proposal's ancestry is applied lowest view first)
    let hi = SQ_NONE;
    let i = 0;
    while i < SQ_W fuel SQ_W {
        let x = sq_inst * SQ_W + i;
        if sq_st[x] == 0 {
            e = x;
            break;
        }
        if sq_st[x] == 1 && sq_wv[x] > v && (hi == SQ_NONE || sq_wv[x] > sq_wv[hi]) {
            hi = x;
        }
        i = i + 1;
    }
    if e == SQ_NONE {
        if hi == SQ_NONE {
            return 0;
        }
        e = hi;
    }
    sq_st[e] = 1;
    sq_at[e] = at;
    sq_born[e] = at;
    sq_we[e] = ep;
    sq_wv[e] = v;
    sq_tgt[e] = target;
    sq_tried[e] = 0;
    return 1;
}

// The member to ask for entry e: the target first, then the next connected
// member not asked yet (all asked: start over); SQ_NONE none.
fn sq_pick(e: u64, up: u64, me: u64, n: u64) -> u64 {
    let t = sq_tgt[e];
    if sq_tried[e] == 0 && t < n && t != me && ((up >> t) & 1) == 1 {
        return t;
    }
    let pass = 0;
    while pass < 2 fuel 2 {
        let j = 0;
        while j < n fuel 64 {
            let p = (sq_rr[sq_inst] + j) % n;
            if p != me && ((up >> p) & 1) == 1 && ((sq_tried[e] >> p) & 1) == 0 {
                sq_rr[sq_inst] = p + 1;
                return p;
            }
            j = j + 1;
        }
        sq_tried[e] = 0;
        pass = pass + 1;
    }
    return SQ_NONE;
}

fn sq_tick(now: u64, finv: u64, up: u64, me: u64, n: u64) -> u64 {
    let fl = 0;
    let i = 0;
    while i < SQ_W fuel SQ_W {
        let e = sq_inst * SQ_W + i;
        if sq_st[e] != 0 && (sq_wv[e] <= finv || now >= sq_born[e] + SQ_AGE) {
            sq_st[e] = 0;
        }
        if sq_st[e] == 2 {
            if now >= sq_dl[e] {
                sq_tmos = sq_tmos + 1;
                sq_st[e] = 1;
                sq_at[e] = now + sq_retry;
            } else {
                fl = fl + 1;
            }
        }
        i = i + 1;
    }
    if fl >= SQ_INF {
        return 0;
    }
    // the earliest due, lowest view first
    let b = SQ_NONE;
    i = 0;
    while i < SQ_W fuel SQ_W {
        let e = sq_inst * SQ_W + i;
        if sq_st[e] == 1 && now >= sq_at[e] {
            if b == SQ_NONE || sq_at[e] < sq_at[b] || (sq_at[e] == sq_at[b] && sq_wv[e] < sq_wv[b]) {
                b = e;
            }
        }
        i = i + 1;
    }
    if b == SQ_NONE {
        return 0;
    }
    let p = sq_pick(b, up, me, n);
    if p == SQ_NONE {
        sq_at[b] = now + sq_retry;
        return 0;
    }
    sq_tried[b] = sq_tried[b] | (1 << p);
    sq_nid = sq_nid + 1;
    sq_st[b] = 2;
    sq_rid[b] = sq_nid;
    sq_peer[b] = p;
    sq_dl[b] = now + sq_tmo;
    sq_to = p;
    sq_reqs = sq_reqs + 1;
    return sq_req(sq_tx, sq_nid, sq_wv[b]);
}

fn sq_on_resp(from: u64, now: u64) -> u64 {
    let e = SQ_NONE;
    let i = 0;
    while i < SQ_W fuel SQ_W {
        let x = sq_inst * SQ_W + i;
        if sq_st[x] == 2 && sq_rid[x] == sq_id && sq_peer[x] == from {
            e = x;
            break;
        }
        i = i + 1;
    }
    if e == SQ_NONE {
        sq_late = sq_late + 1;
        return 0;
    }
    if sq_kind == 2 {
        sq_errs = sq_errs + 1;
        sq_st[e] = 1;
        sq_at[e] = now + sq_retry;
        return 0;
    }
    sq_resps = sq_resps + 1;
    sq_ce = e;
    sq_cep = sq_we[e];
    sq_cview = sq_wv[e];
    return 3;
}

fn sq_check(c: u64, cl: u64, ep: u64, v: u64) -> u64 {
    if cw_decode_cert(c, cl) == 0 || cw_epoch != ep {
        return 0;
    }
    if cw_kind == VoteKind.Nullify {
        return cw_view == v;
    }
    return cw_view >= v;
}

fn sq_result(now: u64, ok: u64) -> u64 {
    let e = sq_ce;
    if ok == 0 {
        sq_bad = sq_bad + 1;
    } else if (cw_kind == VoteKind.Nullify && cw_view == sq_wv[e]) || (cw_kind == VoteKind.Finalize && cw_view >= sq_wv[e]) {
        sq_got = sq_got + 1;
        if sq_st[e] == 2 {
            sq_st[e] = 0;
        }
        return 1;
    } else {
        sq_unres = sq_unres + 1;
    }
    if sq_st[e] == 2 {
        sq_st[e] = 1;
        sq_at[e] = now + sq_retry;
    }
    return 0;
}
@legacy;
