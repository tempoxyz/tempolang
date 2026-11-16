// Long-horizon DST over the real Simplex voter (src-tl/consensus/simplex.tl)
// alone, without the model: hundreds of views (past the voter's SX_W view
// window, which the model-bounded simplex_dst never leaves), crash-restart
// with long downtime, partitions, message drop / duplication / delay /
// reordering before GST, and a byzantine node 3 whose behaviour is a seed
// bitmask (adv): 1 random votes near its target's view, 2 votes at the edges
// of the target's view window (60..63 views away), 4 equivocating
// proposals when it leads, 8 votes for unknown blocks, 16 silence in one
// run of four, 32 (with fetch mode 1) a lagging leader: when it leads, one
// valid proposal on the oldest parent the rules allow (the lowest view
// some honest node held notarized, every view after it up to the proposal
// held nullified), which differs from an honest node's anchor exactly when
// a view between is both notarized and nullified, and may be any distance
// back.
//
// Build: rt.tl crypto/sha256.tl consensus/simplex.tl consensus/codec.tl
// drivers/simplex_long_dst.tl. argv: seeds (50), views (200), base seed,
// byzantine (1: node 3 is byzantine, 0: four honest voters, 2: both, by
// seed), adversary mask (31), catch-up (1: a certificate at least SX_W views
// ahead is applied passively, as sx_validator does), max steps (2000000),
// probe (1: one more timeout on node 2 before the dump), trace node + 1
// (its view changes and resolver traffic), voter mutant (sx_mutant, 0: the
// voter as written; the SXM_* planted bugs must fail), fetch mode (0: the
// resolver also hands a peer's later anchor to a node behind it; 1: it does
// not, and a node fetches what a leader's proposal needs instead, as
// sx_validator does: the parent view's notarization (resolver Notarized
// key) and the nullifications of the views between, from one peer's
// certificate store, which survives its restarts); 2: as 1, but every
// nullification is fetched over Simplex's own resolver (net/sxres.tl, the
// channel-2 wire sx_validator speaks): a proposal's missing nullifications
// (the lagging leader asked first, which serves what an honest node held)
// and, in the background, the views after the node's nullified run, each
// request and answer encoded, decoded and validated (sq_check) and served
// by the peer's sq store (produce: a finalization, the view's
// notarization, its nullification, the floor's notarization, else Error);
// 3: as 2 without the proposal's nullification fetch (the voter before
// it), which fails check 13. With seeds = 1 a failing run dumps every
// node's state (views around its own, votes, proposals).
//
// Blocks are a table (view, parent, height); a digest holds its block id.
// Honest leaders build on the voter's chosen parent; certificates are
// gossiped by the harness from what an honest voter holds (a certificate is
// 2f+1 signed votes, so only an honest holder's are real), once when they
// form and again for the last views on each timeout, as commonware does.
// Every vote goes through cw_encode_vote / cw_decode_vote first.
//
// Checks (fail codes): 1 an honest node notarizes two blocks in one view,
// 2 a vote for a block of another view or parent, 3 nullify and finalize in
// one view, 4 two finalizes in one view, 5 finalize of a block other than
// its own notarize, 6 a retransmission that is not a journaled vote, 7 the
// codec round trip changed a vote, 8 a node_finalized digest of the wrong
// view, 9 two finalized blocks at one height (any nodes), 10 a node reports
// a finalized view twice without a restart, 11 node_propose on a parent of
// the wrong view or not as the view's leader, 12 (adversary 32, fetch mode
// 1) an honest node in the view of a lagging leader's proposal holds its
// vote and, from a fetch answer, the parent's notarization and every
// nullification between, yet votes neither notarize nor nullify there;
// 13 (adversary 32, fetch mode 2 or 3) after GST an honest node nullifies
// the view of a lagging leader's valid proposal it got at least 3 network
// delays (plus 10) before, holding its parent's notarization, while some
// view between is not nullified to it (every one was at some honest node);
// liveness after GST: 20 once
// every honest node is up after GST (time tg), some honest node did not
// itself finalize a block of the target view (the larger of argv views and
// the highest view at tg + 2 LK) within the budget.
//
// Prints one line per byzantine mode and a total, with the first failing
// seed and code; exits 1 on any failure.

const NN = 4;
const LBYZ = 3;
const LQ = 65536;
const LB = 262144;
const VCAP = 4096;
const LNONE = 18446744073709551615;
const LT = 100;
const LK = 8;

var lrng: u64;
var lprng: u64;
var lq_to: [u64; LQ];
var lq_from: [u64; LQ];
var lq_kind: [u64; LQ];
var lq_view: [u64; LQ];
var lq_parent: [u64; LQ];
var lq_blk: [u64; LQ];
var lq_due: [u64; LQ];
var lq_n: u64;
var lnow: u64;

var bl_view: [u64; LB];
var bl_parent: [u64; LB];
var bl_height: [u64; LB];
var bl_lag: [u8; LB];
var g_lag: [u8; VCAP];
var l_lag: u64;
var l_lagfar: u64;
var l_lagok: u64;
var bl_n: u64;

var g_notar: [u64; 16384];
var g_null: [u8; 16384];
var g_fin: [u64; 16384];
var g_cert: [u8; 16384];
var fin_at: [u64; LB];
var lastrep: [u64; NN];
var fin_view: [u64; NN];

var lbyz: u64;
var l_silent: u64;
var ladv: u64;
var lcatch: u64;
var lviews: u64;
var p_drop: u64;
var p_dup: u64;
var max_delay: u64;
var p_crash: u64;
var p_pend: u64;
var p_byz: u64;
var long_down: u64;
var down_until: [u64; NN];
var part_mask: u64;
var part_until: u64;
var gst: u64;
var post: u64;
var tg: u64;
var tg_budget: u64;
var ltarget: u64;

var l_fail: u64;
var l_code: u64;
var l_fin: u64;
var l_msgs: u64;
var l_crash: u64;
var l_far: u64;
// fetch mode 1: certificates each node held (1 nullification, 2
// notarization), the notarized block of each view, proposals fetched for,
// and counts: parent fetches, answered, out-of-window parents
var lfmode: u64;
var g_held: [u8; 16384];
var g_nb: [u64; VCAP];
var g_freq: [u8; 16384];
var l_pf: u64;
var l_pfok: u64;
var l_pffar: u64;
var l_skip: u64;
var l_maxv: u64;
// fetch modes 2 and 3: the proposals a node's ancestry fetch serves (view,
// parent view, block, leader), the time each node got a lagging proposal,
// the answers in flight (LPOOL bytes each), and counts: wanted, fed from
// the store, refusals (13)
const LSP = 4;
const LPOOL = 4096;
var lsp_v: [u64; 16];
var lsp_pv: [u64; 16];
var lsp_b: [u64; 16];
var lsp_ld: [u64; 16];
var lsp_next: [u64; NN];
var g_lagt: [u64; 16384];
var lpool: u64;
var lpool_n: u64;
var lsq_buf: u64;
var lsq_z: u64;
var l_sqw: u64;
var l_sqfed: u64;
var l_refuse: u64;
var l_steps: u64;
var ldig: u64;
var lgen: u64;
var lenc: u64;
var lab: [u8; 24];

fn lrnd() -> u64 {
    lrng = wadd(lrng, 0x9e3779b97f4a7c15);
    let z = lrng;
    z = wmul(z ^ (z >> 30), 0xbf58476d1ce4e5b9);
    z = wmul(z ^ (z >> 27), 0x94d049bb133111eb);
    return z ^ (z >> 31);
}

fn lbelow(n: u64) -> u64 {
    return lrnd() % n;
}

// Pending answers come from their own stream (the voter's re-asks must not
// shift the schedule).
fn lpend() -> u64 {
    lprng = wadd(lprng, 0x9e3779b97f4a7c15);
    let z = lprng;
    z = wmul(z ^ (z >> 30), 0xbf58476d1ce4e5b9);
    z = wmul(z ^ (z >> 27), 0x94d049bb133111eb);
    z = z ^ (z >> 31);
    if z % 1000 < p_pend {
        return 1;
    }
    return 0;
}

fn lfail(code: u64) -> u64 {
    if l_fail == 0 {
        l_code = code;
    }
    l_fail = l_fail + 1;
    return 0;
}

fn ldig_of(b: u64) -> u64 {
    let i = 0;
    while i < 32 fuel 32 {
        store8(ldig + i, 0);
        i = i + 1;
    }
    mem_put_le64(ldig, b);
    store8(ldig + 8, 0x7e);
    return ldig;
}

fn lblk(dig: u64) -> u64 {
    if load8(dig + 8) != 0x7e {
        return LNONE;
    }
    return mem_get_le64(dig);
}

fn new_block(view: u64, parent: u64) -> u64 {
    if bl_n >= LB {
        return LNONE;
    }
    let b = bl_n;
    bl_view[b] = view;
    bl_parent[b] = parent;
    bl_height[b] = bl_height[parent] + 1;
    bl_lag[b] = 0;
    bl_n = b + 1;
    return b;
}

// --- voter hooks ---------------------------------------------------------

fn node_propose(parent: u64, view: u64, ts_ms: u64, out: u64) -> u64 {
    let p = lblk(parent);
    if p >= bl_n || bl_view[p] != sx_hook_parent_view || sx_hook_view != view || (view + sx_loff[sx_inst]) % NN != sx_me[sx_inst] {
        lfail(11);
        return 0;
    }
    let b = new_block(view, p);
    if b == LNONE {
        return 0;
    }
    sx_copy(out, ldig_of(b), 32);
    return 1;
}

fn node_verify(parent: u64, digest: u64) -> u64 {
    let b = lblk(digest);
    if (b >= bl_n || bl_lag[b] == 0) && lpend() == 1 {
        return 2;
    }
    let p = lblk(parent);
    if b >= bl_n || p >= bl_n || b == 0 {
        return 0;
    }
    if bl_parent[b] != p || bl_view[b] != sx_hook_view || bl_view[p] != sx_hook_parent_view {
        return 0;
    }
    return 1;
}

fn node_certify(digest: u64) -> u64 {
    if lpend() == 1 {
        return 2;
    }
    return 1;
}

fn node_block(digest: u64, bytes: u64, len: u64) -> u64 {
    return 0;
}

fn node_finalized(digest: u64, epoch: u64, view: u64, cert: u64, certlen: u64) -> u64 {
    let j = sx_inst;
    l_fin = l_fin + 1;
    let b = lblk(digest);
    if b >= bl_n || bl_view[b] != view {
        lfail(8);
        return 0;
    }
    if view <= lastrep[j] {
        lfail(10);
    }
    lastrep[j] = view;
    if view > fin_view[j] {
        fin_view[j] = view;
    }
    let x = b;
    while x != 0 fuel LB {
        let h = bl_height[x];
        if fin_at[h] == x + 1 {
            return 0;
        }
        if fin_at[h] != 0 {
            lfail(9);
            return 0;
        }
        fin_at[h] = x + 1;
        x = bl_parent[x];
    }
    return 0;
}

fn journal_persist(addr: u64, len: u64) -> u64 {
    return 0;
}

// --- network -------------------------------------------------------------

fn cut(a: u64, b: u64) -> u64 {
    if lnow >= part_until {
        return 0;
    }
    if ((part_mask >> a) & 1) != ((part_mask >> b) & 1) {
        return 1;
    }
    return 0;
}

fn lenq(to: u64, from: u64, kind: u64, v: u64, parent: u64, b: u64) -> u64 {
    if lq_n >= LQ {
        return 0;
    }
    let k = lq_n;
    lq_to[k] = to;
    lq_from[k] = from;
    lq_kind[k] = kind;
    lq_view[k] = v;
    lq_parent[k] = parent;
    lq_blk[k] = b;
    lq_due[k] = lnow + 1 + lbelow(max_delay);
    lq_n = k + 1;
    l_msgs = l_msgs + 1;
    return 0;
}

// Send over one link: drops, partitions and duplicates before GST.
fn lsend(to: u64, from: u64, kind: u64, v: u64, parent: u64, b: u64) -> u64 {
    if post == 0 {
        if lbelow(1000) < p_drop || cut(to, from) == 1 {
            return 0;
        }
        if lbelow(1000) < p_dup {
            lenq(to, from, kind, v, parent, b);
        }
    }
    lenq(to, from, kind, v, parent, b);
    return 0;
}

fn lbcast(from: u64, kind: u64, v: u64, parent: u64, b: u64) -> u64 {
    let j = 0;
    while j < NN fuel NN {
        if j != from {
            lsend(j, from, kind, v, parent, b);
        }
        j = j + 1;
    }
    return 0;
}

// The vote's wire bytes must decode to the same vote.
fn lcodec(kind: VoteKind, v: u64, parent: u64, dig: u64, signer: u64) -> u64 {
    let n = cw_encode_vote(lenc, kind, 0, v, parent, dig, signer, lgen, lgen);
    if cw_decode_vote(lenc, n) != 1 || cw_kind != kind || cw_view != v || cw_signer != signer || cw_epoch != 0 {
        lfail(7);
        return 0;
    }
    if kind != VoteKind.Nullify && (cw_parent != parent || sx_eq(cw_payload, dig, 32) == 0) {
        lfail(7);
    }
    return 0;
}

// Check and send honest node j's outbound votes.
fn lout(j: u64) -> u64 {
    let o = 0;
    while o < sx_ob_n fuel SX_OBMAX {
        let kind = VoteKind(sx_ob_kind[o]);
        let v = sx_ob_view[o];
        let parent = sx_ob_parent[o];
        let b = 0;
        if kind != VoteKind.Nullify {
            b = lblk(sx_ob_dig + o * 32);
            lcodec(kind, v, parent, sx_ob_dig + o * 32, j);
        } else {
            lcodec(kind, v, 0, lgen, j);
        }
        if v < VCAP {
            let key = j * VCAP + v;
            if kind != VoteKind.Nullify && (b >= bl_n || bl_view[b] != v || bl_view[bl_parent[b]] != parent) {
                lfail(2);
            } else if sx_ob_re[o] == 1 {
                if kind == VoteKind.Notarize && g_notar[key] != b + 1 {
                    lfail(6);
                } else if kind == VoteKind.Nullify && g_null[key] != 1 {
                    lfail(6);
                } else if kind == VoteKind.Finalize && g_fin[key] != b + 1 {
                    lfail(6);
                }
            } else if kind == VoteKind.Notarize {
                if g_notar[key] != 0 && g_notar[key] != b + 1 {
                    lfail(1);
                }
                g_notar[key] = b + 1;
            } else if kind == VoteKind.Nullify {
                if g_fin[key] != 0 {
                    lfail(3);
                }
                g_null[key] = 1;
                if lfmode >= 2 {
                    lsq_refuse(j, v);
                }
            } else {
                if g_null[key] != 0 {
                    lfail(3);
                }
                if g_fin[key] != 0 && g_fin[key] != b + 1 {
                    lfail(4);
                }
                if g_notar[key] != 0 && g_notar[key] != b + 1 {
                    lfail(5);
                }
                g_fin[key] = b + 1;
            }
        }
        lbcast(j, kind, v, parent, b);
        o = o + 1;
    }
    return 0;
}

// Gossip the certificates of slot s held by node j: new ones only (all = 0)
// or every one (all = 1).
fn lcert_slot(j: u64, s: u64, all: u64) -> u64 {
    let v = sv_view[s];
    if v == 0 || v >= VCAP {
        return 0;
    }
    let key = j * VCAP + v;
    let have = g_cert[key];
    if lfmode >= 2 {
        lsq_hold(j, s, key);
    }
    if sv_cnull[s] != 0 {
        g_held[key] = g_held[key] | 1;
    }
    if sv_cnotar[s] != 0 {
        g_held[key] = g_held[key] | 2;
        if g_nb[v] == 0 {
            g_nb[v] = lblk(sx_pdig(s, sv_cnotar[s] - 1)) + 1;
        }
    }
    if sv_cnull[s] != 0 && (all == 1 || (have & 1) == 0) {
        lbcast(j, 3 + VoteKind.Nullify, v, 0, 0);
        have = have | 1;
    }
    if sv_cnotar[s] != 0 && (all == 1 || (have & 2) == 0) {
        let k = sv_cnotar[s] - 1;
        lbcast(j, 3 + VoteKind.Notarize, v, sp_parent[s * SX_P + k], lblk(sx_pdig(s, k)));
        have = have | 2;
    }
    if sv_cfin[s] != 0 && (all == 1 || (have & 4) == 0) {
        let k = sv_cfin[s] - 1;
        lbcast(j, 3 + VoteKind.Finalize, v, sp_parent[s * SX_P + k], lblk(sx_pdig(s, k)));
        have = have | 4;
    }
    g_cert[key] = have;
    return 0;
}

fn lcerts(j: u64) -> u64 {
    let s = 0;
    while s < SX_W fuel SX_W {
        lcert_slot(j, j * SX_W + s, 0);
        s = s + 1;
    }
    return 0;
}

// After a handler on node j: its votes, new certificates, progress.
var ltrace: u64;
var ltrv: [u64; NN];
fn lafter(j: u64) -> u64 {
    if ltrace == j + 1 && sx_view[j] != ltrv[j] {
        put('t'); put_num(lnow); put(' '); put_num(ltrv[j]); put('>'); put_num(sx_view[j]); put(' '); put('f'); put_num(sx_finv[j]); put(10);
        ltrv[j] = sx_view[j];
    }
    lout(j);
    lcerts(j);
    if sx_view[j] > l_maxv {
        l_maxv = sx_view[j];
    }
    return 0;
}

fn honest(j: u64) -> u64 {
    if lbyz == 1 && j == LBYZ {
        return 0;
    }
    return 1;
}

fn ldeliver(k: u64) -> u64 {
    let j = lq_to[k];
    let from = lq_from[k];
    let kind = lq_kind[k];
    let v = lq_view[k];
    let parent = lq_parent[k];
    let b = lq_blk[k];
    lq_n = lq_n - 1;
    lq_to[k] = lq_to[lq_n];
    lq_from[k] = lq_from[lq_n];
    lq_kind[k] = lq_kind[lq_n];
    lq_view[k] = lq_view[lq_n];
    lq_parent[k] = lq_parent[lq_n];
    lq_blk[k] = lq_blk[lq_n];
    lq_due[k] = lq_due[lq_n];
    if kind == 8 && j == LBYZ && honest(j) == 0 {
        lsq_lagserve(from, v, parent);
        return 0;
    }
    if honest(j) == 0 || lnow < down_until[j] {
        return 0;
    }
    if kind == 8 {
        lsq_serve(j, from, v, parent);
        return 0;
    }
    if kind == 9 {
        lsq_answer(j, from, v, parent);
        return 0;
    }
    if kind == 6 {
        lfetched(j, from, v, parent);
        return 0;
    }
    if kind == 7 {
        lparent_fetched(j, from, v, parent, b);
        return 0;
    }
    sx_select(j);
    if kind < 3 {
        if kind == VoteKind.Notarize && from == LBYZ && b < bl_n && bl_lag[b] != 0 && v < VCAP && g_lagt[j * VCAP + v] == 0 && post == 1 {
            g_lagt[j * VCAP + v] = lnow + 1;
        }
        sx_on_vote(lnow, VoteKind(kind), from, 0, v, parent, ldig_of(b));
        if lfmode >= 1 && kind == VoteKind.Notarize {
            if lparent_want(j, from, v, parent, b) == 2 {
                llag_check(j, v, b);
            }
        }
    } else {
        let pas = sx_passive[j];
        if lcatch == 1 && v >= sx_view[j] + SX_W {
            l_far = l_far + 1;
            sx_passive[j] = 1;
        }
        sx_on_cert(lnow, VoteKind(kind - 3), 0, v, parent, ldig_of(b), 0, 0);
        sx_passive[j] = pas;
    }
    lafter(j);
    return 0;
}

// Resolver: node j asks a random peer for the certificates of the views
// after its anchor's nullified run (sx_null_to), or from its own view when
// that is not past the run (a restarted node can sit in a view it knows
// nothing of but its anchor); the peer answers with one message (kind 6:
// views w .. w + n - 1, n <= SX_W) holding, in view order, what it knows of
// each (a slot's certificates, or a view inside its own anchor run, whose
// nullification certificates the node retains), as commonware's resolver
// backfills missing nullifications. A peer whose anchor is past the gap, or
// later than j's own anchor, sends its anchor's notarization first: a view
// can be both notarized and nullified, and a node that saw only the
// nullification keeps an older anchor and would refuse every proposal on
// the newer one (commonware's verifier fetches the parent's notarization).
fn lfetch(j: u64) -> u64 {
    let i = lbelow(NN);
    if i == j || honest(i) == 0 || lnow < down_until[i] {
        return 0;
    }
    let w = sx_null_to[j] + 1;
    if sx_view[j] < w {
        w = sx_view[j];
    }
    if lfmode == 0 && sx_anc_v[i] > sx_anc_v[j] && sx_anc_v[i] < w {
        let a0 = lblk(sx_anc_dig + i * 32);
        if a0 < bl_n {
            lsend(j, i, 3 + VoteKind.Notarize, sx_anc_v[i], bl_view[bl_parent[a0]], a0);
        }
    }
    if ltrace == j + 1 {
        put('R'); put_num(lnow); put(' '); put_num(i); put(' '); put_num(w); put(' '); put_num(sx_view[j]);
        put(' '); put_num(sx_anc_v[i]); put('~'); put_num(sx_null_to[i]); put(10);
    }
    if lfmode == 0 && w <= sx_anc_v[i] {
        let a = lblk(sx_anc_dig + i * 32);
        if a < bl_n {
            lsend(j, i, 3 + VoteKind.Notarize, sx_anc_v[i], bl_view[bl_parent[a]], a);
        }
        w = sx_anc_v[i] + 1;
    }
    if lfmode >= 2 {
        // commonware's background repair: the views after the run
        sx_select(j);
        sq_select(j);
        let n = 0;
        while w < sx_view[j] && n < 16 fuel 16 {
            if sx_nullified(w) == 0 && sq_want(0, w, LNONE, lnow) == 1 {
                l_sqw = l_sqw + 1;
            }
            w = w + 1;
            n = n + 1;
        }
        return 0;
    }
    if w < sx_view[i] {
        lsend(j, i, 6, w, SX_W, 0);
    }
    return 0;
}

// Node j applies peer i's resolver answer for views w .. w + n - 1.
fn lfetched(j: u64, i: u64, w0: u64, n: u64) -> u64 {
    let w = w0;
    while w < w0 + n fuel SX_W {
        sx_select(i);
        let s = sxv_slot(w);
        let kind = 9;
        let parent = 0;
        let b = 0;
        if s != SX_W * SX_NI && sv_cnull[s] != 0 {
            kind = VoteKind.Nullify;
        } else if s != SX_W * SX_NI && sv_cnotar[s] != 0 {
            let k = sv_cnotar[s] - 1;
            kind = VoteKind.Notarize;
            parent = sp_parent[s * SX_P + k];
            b = lblk(sx_pdig(s, k));
        } else if w > sx_anc_v[i] && w <= sx_null_to[i] {
            kind = VoteKind.Nullify;
        }
        if ltrace == j + 1 {
            put('A'); put_num(w); put(' '); put_num(kind); put(' '); put_num(sx_null_to[j]); put(10);
        }
        if kind != 9 {
            sx_select(j);
            sx_on_cert(lnow, VoteKind(kind), 0, w, parent, ldig_of(b), 0, 0);
            lafter(j);
        }
        w = w + 1;
    }
    return 0;
}

// Fetch mode 1: node j got the notarize vote of view v's leader for a
// proposal on parent view pv; when it holds no notarization for pv, or
// some view between is not known nullified to it, it asks one random peer
// (once per view) for them (kind 7).
// Returns 2 when nothing is missing.
fn lparent_want(j: u64, from: u64, v: u64, pv: u64, b: u64) -> u64 {
    if (v + sx_loff[j]) % NN != from || pv >= v || v >= VCAP {
        return 0;
    }
    if pv < sx_finv[j] {
        return 0;
    }
    if lfmode >= 2 {
        return lsq_need(j, from, v, pv, b);
    }
    let need = 0;
    if sx_have_notar(pv) == 0 {
        need = 1;
    }
    let w = pv + 1;
    while w < v && need == 0 fuel VCAP {
        if sx_nullified(w) == 0 {
            need = 1;
        }
        w = w + 1;
    }
    if need == 0 {
        return 2;
    }
    if g_freq[j * VCAP + v] != 0 {
        return 0;
    }
    let i = lbelow(NN);
    if i == j || honest(i) == 0 || lnow < down_until[i] {
        return 0;
    }
    g_freq[j * VCAP + v] = 1;
    l_pf = l_pf + 1;
    if v - pv > SX_W {
        l_pffar = l_pffar + 1;
    }
    lsend(j, i, 7, v, pv, b);
    return 0;
}

// Peer i answers node j's fetch for view v's parent pv from its store: the
// notarization of pv, then the nullifications it holds of the views
// between that j does not know (commonware's resolver serves both).
fn lparent_fetched(j: u64, i: u64, v: u64, pv: u64, pb: u64) -> u64 {
    let key = i * VCAP;
    let full = 1;
    if pv != 0 && (g_held[key + pv] & 2) == 0 {
        full = 0;
    }
    if pv != 0 && (g_held[key + pv] & 2) != 0 && g_nb[pv] != 0 {
        let b = g_nb[pv] - 1;
        sx_select(j);
        if sx_have_notar(pv) == 0 {
            l_pfok = l_pfok + 1;
            sx_on_cert(lnow, VoteKind.Notarize, 0, pv, bl_view[bl_parent[b]], ldig_of(b), 0, 0);
            lafter(j);
            if lfmode >= 2 {
                sq_select(j);
                sq_cert(lsq_buf, lsq_enc(VoteKind.Notarize, pv, bl_view[bl_parent[b]], b));
            }
        }
    }
    if lfmode >= 2 {
        lsq_apply_all(j);
        return 0;
    }
    let w = pv + 1;
    while w < v fuel VCAP {
        sx_select(j);
        if (g_held[key + w] & 1) == 0 {
            full = 0;
        } else if sx_nullified(w) == 0 {
            sx_on_cert(lnow, VoteKind.Nullify, 0, w, 0, ldig_of(0), 0, 0);
            lafter(j);
        }
        w = w + 1;
    }
    if full == 1 {
        llag_check(j, v, pb);
    }
    return 0;
}

// --- fetch modes 2 and 3: Simplex's resolver (net/sxres.tl) -------------------

var lrq: u64;

// Certificate bytes (epoch 0, zero signatures) of kind at view v (parent
// view pv, block b) into lsq_buf; its length.
fn lsq_enc(kind: VoteKind, v: u64, pv: u64, b: u64) -> u64 {
    if kind == VoteKind.Nullify {
        return cw_encode_cert(lsq_buf, kind, 0, v, 0, lgen, lsq_z, lsq_z);
    }
    return cw_encode_cert(lsq_buf, kind, 0, v, pv, ldig_of(b), lsq_z, lsq_z);
}

// Node j's store keeps the certificates slot s just gained (g_held[key]
// before the update; bit 4 a finalization).
fn lsq_hold(j: u64, s: u64, key: u64) -> u64 {
    let v = sv_view[s];
    sq_select(j);
    if sv_cnull[s] != 0 && (g_held[key] & 1) == 0 {
        sq_cert(lsq_buf, lsq_enc(VoteKind.Nullify, v, 0, 0));
    }
    if sv_cnotar[s] != 0 && (g_held[key] & 2) == 0 {
        let k = sv_cnotar[s] - 1;
        let b = lblk(sx_pdig(s, k));
        if b < bl_n {
            sq_cert(lsq_buf, lsq_enc(VoteKind.Notarize, v, sp_parent[s * SX_P + k], b));
        }
    }
    if sv_cfin[s] != 0 && (g_held[key] & 4) == 0 {
        g_held[key] = g_held[key] | 4;
        let k = sv_cfin[s] - 1;
        let b = lblk(sx_pdig(s, k));
        if b < bl_n {
            sq_cert(lsq_buf, lsq_enc(VoteKind.Finalize, v, sp_parent[s * SX_P + k], b));
        }
    }
    return 0;
}

// Node i's answer (sq_tx, n bytes) to node j, through the pool.
fn lsq_reply(j: u64, i: u64, n: u64) -> u64 {
    let slot = lpool_n % LPOOL;
    lpool_n = lpool_n + 1;
    sx_copy(lpool + 256 * slot, sq_tx, n);
    lsend(j, i, 9, slot, n, 0);
    return 0;
}

// Honest node i serves node j's request id for view w from its store; the
// request goes through the wire codec first.
fn lsq_serve(i: u64, j: u64, w: u64, id: u64) -> u64 {
    let k = sq_req(lrq, id, w);
    if sq_decode(lrq, k) != 1 || sq_kind != 0 || sq_kview != w || sq_id != id {
        lfail(7);
        return 0;
    }
    sq_select(i);
    lsq_reply(j, i, sq_answer(0, lrq));
    return 0;
}

// The lagging leader (adversary 32) serves the nullifications its proposal
// rests on: any an honest node held.
fn lsq_lagserve(j: u64, w: u64, id: u64) -> u64 {
    if (ladv & 32) == 0 || lfmode < 2 {
        return 0;
    }
    let n = 0;
    if w < VCAP && lheld_any(w, 1) == 1 {
        n = sq_resp(sq_tx, id, lsq_buf, lsq_enc(VoteKind.Nullify, w, 0, 0));
    } else {
        n = sq_err(sq_tx, id);
    }
    lsq_reply(j, LBYZ, n);
    return 0;
}

// Node j gets node i's answer (pool slot, n bytes): validated as
// sx_validator does, kept, fed to its voter.
fn lsq_answer(j: u64, i: u64, slot: u64, n: u64) -> u64 {
    let m = lpool + 256 * slot;
    sq_select(j);
    if sq_decode(m, n) != 1 || sq_kind == 0 {
        lfail(7);
        return 0;
    }
    if sq_on_resp(i, lnow) != 3 {
        return 0;
    }
    let c = m + sq_off;
    let cl = sq_len;
    let ok = sq_check(c, cl, sq_cep, sq_cview);
    sq_result(lnow, ok);
    if ok == 0 {
        lfail(7);
        return 0;
    }
    let kind = cw_kind;
    let v = cw_view;
    let par = cw_parent;
    let b = lblk(cw_payload);
    sq_cert(c, cl);
    sx_select(j);
    let pas = sx_passive[j];
    if lcatch == 1 && v >= sx_view[j] + SX_W {
        sx_passive[j] = 1;
    }
    if kind == VoteKind.Nullify {
        sx_on_cert(lnow, kind, 0, v, 0, ldig_of(0), 0, 0);
    } else {
        sx_on_cert(lnow, kind, 0, v, par, ldig_of(b), 0, 0);
    }
    sx_passive[j] = pas;
    lafter(j);
    lsq_apply_all(j);
    return 0;
}

// Node j's pending proposal x: feed the nullifications it holds, ask for
// the ones it lacks (mode 2), lowest view first; 2 when it holds all the
// proposal needs (chk: then check 12).
fn lsq_apply(j: u64, x: u64, chk: u64) -> u64 {
    let v = lsp_v[x];
    if v == 0 {
        return 0;
    }
    sx_select(j);
    sq_select(j);
    let pv = lsp_pv[x];
    if v < sx_view[j] || pv < sx_finv[j] {
        lsp_v[x] = 0;
        return 0;
    }
    let full = sx_have_notar(pv);
    let w = pv + 1;
    while w < v fuel VCAP {
        if sx_nullified(w) == 0 {
            let c = sq_held(0, w);
            if c != 0 {
                l_sqfed = l_sqfed + 1;
                sx_on_cert(lnow, VoteKind.Nullify, 0, w, 0, ldig_of(0), 0, 0);
                lafter(j);
                sx_select(j);
                sq_select(j);
            }
            if sx_nullified(w) == 0 {
                full = 0;
                if lfmode == 2 && c == 0 && sq_want(0, w, lsp_ld[x], lnow) == 1 {
                    l_sqw = l_sqw + 1;
                }
            }
        }
        w = w + 1;
    }
    if full == 1 {
        if chk == 1 {
            llag_check(j, v, lsp_b[x]);
        }
        return 2;
    }
    return 0;
}

fn lsq_apply_all(j: u64) -> u64 {
    let e = 0;
    while e < LSP fuel LSP {
        lsq_apply(j, j * LSP + e, 1);
        e = e + 1;
    }
    return 0;
}

// Node j got the leader's proposal b of view v on parent view pv: fetch
// the parent's notarization (Notarized key, as mode 1) and keep the
// proposal for its nullifications; 2 when nothing is missing.
fn lsq_need(j: u64, from: u64, v: u64, pv: u64, b: u64) -> u64 {
    sx_select(j);
    if sx_have_notar(pv) == 0 && g_freq[j * VCAP + v] == 0 {
        let i = lbelow(NN);
        if i != j && honest(i) == 1 && lnow >= down_until[i] {
            g_freq[j * VCAP + v] = 1;
            l_pf = l_pf + 1;
            if v - pv > SX_W {
                l_pffar = l_pffar + 1;
            }
            lsend(j, i, 7, v, pv, b);
        }
    }
    let x = LNONE;
    let e = 0;
    while e < LSP fuel LSP {
        if lsp_v[j * LSP + e] == v && lsp_pv[j * LSP + e] == pv {
            x = j * LSP + e;
        }
        e = e + 1;
    }
    if x == LNONE {
        x = j * LSP + lsp_next[j] % LSP;
        lsp_next[j] = lsp_next[j] + 1;
    }
    lsp_v[x] = v;
    lsp_pv[x] = pv;
    lsp_b[x] = b;
    lsp_ld[x] = from;
    return lsq_apply(j, x, 0);
}

// Node j's requests due, each through the wire codec onto the network.
fn lsq_tick(j: u64) -> u64 {
    sq_select(j);
    let k = sq_tick(lnow, sx_finv[j], 15, j, NN);
    while k > 0 fuel 16 {
        if sq_decode(sq_tx, k) != 1 || sq_kind != 0 {
            lfail(7);
            return 0;
        }
        lsend(sq_to, j, 8, sq_kview, sq_id, 0);
        k = sq_tick(lnow, sx_finv[j], 15, j, NN);
    }
    return 0;
}

// Check 13: honest node j nullifies view v (its own vote, not a
// retransmission) of a lagging proposal it got long enough before, holding
// its parent's notarization, while some view between is not nullified to it.
fn lsq_refuse(j: u64, v: u64) -> u64 {
    if (ladv & 32) == 0 || v >= VCAP {
        return 0;
    }
    let t = g_lagt[j * VCAP + v];
    if t == 0 {
        return 0;
    }
    let s = sxv_slot(v);
    if s == SX_W * SX_NI {
        return 0;
    }
    let k1 = vt_notar[s * SX_NMAX + LBYZ];
    if k1 == 0 {
        return 0;
    }
    let b = lblk(sx_pdig(s, k1 - 1));
    if b >= bl_n || bl_lag[b] == 0 {
        return 0;
    }
    let pv = bl_view[bl_parent[b]];
    if pv < sx_finv[j] || sx_have_notar(pv) == 0 {
        return 0;
    }
    // every missing view is one request to the leader, at most SQ_INF at once
    if lnow < t - 1 + 3 * max_delay + 10 + ((v - pv) / SQ_INF) * (2 * max_delay + 4) {
        return 0;
    }
    let w = pv + 1;
    while w < v fuel VCAP {
        if sx_nullified(w) == 0 {
            l_refuse = l_refuse + 1;
            if ltrace == j + 1 {
                put('X'); put_num(lnow); put(' '); put_num(v); put(' '); put_num(pv); put(' '); put_num(w); put(10);
            }
            lfail(13);
            return 0;
        }
        w = w + 1;
    }
    return 0;
}

// Adversary 32: node j holds everything the lagging leader's proposal b of
// view v needs; when it sits in v, its vote from the leader is for b and it
// has not voted nullify, it must have voted notarize for b (fail 12).
fn llag_check(j: u64, v: u64, b: u64) -> u64 {
    if (ladv & 32) == 0 || b >= bl_n || bl_lag[b] == 0 {
        return 0;
    }
    sx_select(j);
    let s = sxv_slot(v);
    if s == SX_W * SX_NI || sx_view[j] != v || sv_mynull[s] != 0 {
        return 0;
    }
    let k1 = vt_notar[s * SX_NMAX + LBYZ];
    if k1 == 0 || lblk(sx_pdig(s, k1 - 1)) != b {
        return 0;
    }
    if sv_mynotar[s] == k1 {
        l_lagok = l_lagok + 1;
        return 0;
    }
    if ltrace == j + 1 {
        put('L'); put_num(lnow); put(' '); put_num(v); put(' '); put_num(bl_view[bl_parent[b]]); put(' ');
        put_num(sx_anc_v[j]); put('~'); put_num(sx_null_to[j]); put(10);
    }
    lfail(12);
    return 0;
}

// Some honest node held view w's certificate of kind bit (1 nullification,
// 2 notarization).
fn lheld_any(w: u64, bit: u64) -> u64 {
    let j = 0;
    while j < NN fuel NN {
        if honest(j) == 1 && (g_held[j * VCAP + w] & bit) != 0 {
            return 1;
        }
        j = j + 1;
    }
    return 0;
}

// The oldest valid parent of a proposal at view tv (LNONE: none).
fn llag_parent(tv: u64) -> u64 {
    let best = LNONE;
    let w = tv - 1;
    while w < VCAP fuel VCAP {
        if w == 0 {
            return 0;
        }
        if g_nb[w] != 0 && lheld_any(w, 2) == 1 {
            best = w;
        }
        if lheld_any(w, 1) == 0 {
            return best;
        }
        w = w - 1;
    }
    return best;
}

// Node j's view timer: the voter's timeout, then the certificates of its
// last views again (commonware rebroadcasts its latest certificates).
fn ltimer(j: u64) -> u64 {
    lfetch(j);
    sx_select(j);
    sx_on_timeout(lnow);
    lafter(j);
    let v = sx_view[j];
    let w = 1;
    if v > 4 {
        w = v - 4;
    }
    while w <= v fuel 8 {
        let s = sxv_slot(w);
        if s != SX_W * SX_NI {
            lcert_slot(j, s, 1);
        }
        w = w + 1;
    }
    let sf = sxv_slot(sx_finv[j]);
    if sf != SX_W * SX_NI {
        lcert_slot(j, sf, 1);
    }
    return 0;
}

fn lcrash() -> u64 {
    let j = lbelow(NN);
    if honest(j) == 0 || lnow < down_until[j] {
        return 0;
    }
    l_crash = l_crash + 1;
    let d = 1 + lbelow(3 * LT);
    if long_down == 1 && lbelow(3) == 0 {
        d = LT * (10 + lbelow(120));
    }
    down_until[j] = lnow + d;
    return 0;
}

// A crashed node whose downtime ended restarts from its journal.
fn lrestart(j: u64) -> u64 {
    sx_select(j);
    sx_restore(lnow);
    lastrep[j] = 0;
    let v = 0;
    while v < VCAP fuel VCAP {
        g_cert[j * VCAP + v] = 0;
        v = v + 1;
    }
    down_until[j] = 0;
    if lfmode >= 2 {
        sq_select(j);
        sq_forget();
        let e = 0;
        while e < LSP fuel LSP {
            lsp_v[j * LSP + e] = 0;
            e = e + 1;
        }
        v = 0;
        while v < VCAP fuel VCAP {
            g_lagt[j * VCAP + v] = 0;
            v = v + 1;
        }
    }
    sx_select(j);
    sx_on_timeout(lnow);
    lafter(j);
    return 0;
}

// --- byzantine node 3 ------------------------------------------------------

// A block of view v: a random known one, or a fresh one on a random parent.
fn byz_block(v: u64) -> u64 {
    if (ladv & 8) != 0 && lbelow(4) == 0 {
        return bl_n + lbelow(1000);
    }
    let p = lbelow(bl_n);
    let tries = 0;
    while tries < 8 fuel 8 {
        if bl_view[p] < v {
            break;
        }
        p = lbelow(bl_n);
        tries = tries + 1;
    }
    if bl_view[p] >= v {
        p = 0;
    }
    let b = new_block(v, p);
    if b == LNONE {
        return 0;
    }
    return b;
}

fn byz_vote(to: u64, kind: u64, v: u64) -> u64 {
    if v == 0 {
        return 0;
    }
    if kind == VoteKind.Nullify {
        lsend(to, LBYZ, kind, v, 0, 0);
        return 0;
    }
    let b = byz_block(v);
    let pv = 0;
    if b < bl_n {
        pv = bl_view[bl_parent[b]];
    } else {
        pv = lbelow(v);
    }
    lsend(to, LBYZ, kind, v, pv, b);
    return 0;
}

fn byz_step() -> u64 {
    if l_silent == 1 {
        return 0;
    }
    let to = lbelow(NN - 1);
    let tv = sx_view[to];
    let r = lbelow(100);
    if (ladv & 2) != 0 && r < 25 {
        // The edges of the target's view window.
        l_skip = l_skip + 1;
        let d = SX_W - 1 - lbelow(4);
        if lbelow(2) == 0 {
            byz_vote(to, lbelow(3), tv + d);
        } else if tv > d {
            byz_vote(to, lbelow(3), tv - d);
        }
        return 0;
    }
    if (ladv & 32) != 0 && lfmode >= 1 && tv < VCAP && tv > 0 && (tv + sx_loff[to]) % NN == LBYZ {
        if g_lag[tv] != 0 {
            return 0;
        }
        g_lag[tv] = 1;
        let x = llag_parent(tv);
        if x != LNONE {
            let p = 0;
            if x != 0 {
                p = g_nb[x] - 1;
            }
            let b = new_block(tv, p);
            if b != LNONE {
                bl_lag[b] = 1;
                l_lag = l_lag + 1;
                if tv - x > SX_W {
                    l_lagfar = l_lagfar + 1;
                }
                let i = 0;
                while i < NN - 1 fuel NN {
                    lsend(i, LBYZ, VoteKind.Notarize, tv, x, b);
                    i = i + 1;
                }
            }
        }
        return 0;
    }
    if (ladv & 4) != 0 && r < 60 {
        // As the leader of the target's view: a valid proposal to some, a
        // conflicting one to others.
        if (tv + sx_loff[to]) % NN == LBYZ {
            sx_select(to);
            let pv = sx_pick_parent(tv);
            if pv < tv {
                let pd = sx_notarized_dig(pv);
                if pd != 0 {
                    let p = lblk(pd);
                    if p < bl_n {
                        let b1 = new_block(tv, p);
                        let b2 = new_block(tv, p);
                        if b2 != LNONE {
                            let i = 0;
                            while i < NN - 1 fuel NN {
                                if lbelow(2) == 0 {
                                    lsend(i, LBYZ, VoteKind.Notarize, tv, pv, b1);
                                } else {
                                    lsend(i, LBYZ, VoteKind.Notarize, tv, pv, b2);
                                }
                                i = i + 1;
                            }
                        }
                    }
                }
            }
            return 0;
        }
    }
    if (ladv & 1) != 0 {
        let v = tv + lbelow(4);
        if tv > 3 && lbelow(2) == 0 {
            v = tv - lbelow(4);
        }
        byz_vote(to, lbelow(3), v);
    }
    return 0;
}

// --- one run ---------------------------------------------------------------

fn all_up() -> u64 {
    let j = 0;
    while j < NN fuel NN {
        if honest(j) == 1 && down_until[j] != 0 {
            return 0;
        }
        j = j + 1;
    }
    return 1;
}

// Every honest node finalized a block of the target view or later itself.
fn all_past() -> u64 {
    let j = 0;
    while j < NN fuel NN {
        if honest(j) == 1 && fin_view[j] < ltarget {
            return 0;
        }
        j = j + 1;
    }
    return 1;
}

fn lclear() -> u64 {
    let x = 0;
    while x < 16384 fuel 16384 {
        g_notar[x] = 0;
        g_null[x] = 0;
        g_fin[x] = 0;
        g_cert[x] = 0;
        g_held[x] = 0;
        g_freq[x] = 0;
        g_lagt[x] = 0;
        x = x + 1;
    }
    x = 0;
    while x < VCAP fuel VCAP {
        g_nb[x] = 0;
        g_lag[x] = 0;
        x = x + 1;
    }
    x = 0;
    while x < LB fuel LB {
        fin_at[x] = 0;
        x = x + 1;
    }
    return 0;
}

fn lrun(seed: u64, views: u64, max_steps: u64) -> u64 {
    lrng = seed;
    lprng = seed ^ 0x5bd1e9955bd1e995;
    lviews = views;
    lclear();
    l_fail = 0;
    l_code = 0;
    lq_n = 0;
    lnow = 0;
    bl_n = 1;
    bl_view[0] = 0;
    bl_parent[0] = 0;
    bl_height[0] = 0;
    let sel = lbelow(4);
    p_drop = 0;
    if sel == 1 {
        p_drop = 30;
    } else if sel == 2 {
        p_drop = 150;
    } else if sel == 3 {
        p_drop = 350;
    }
    p_dup = lbelow(2) * 100;
    max_delay = 1 + lbelow(LT / 4);
    p_crash = lbelow(3) * 3;
    long_down = lbelow(2);
    p_pend = lbelow(3) * 100;
    p_byz = 50 + lbelow(400);
    part_mask = 0;
    part_until = 0;
    l_silent = 0;
    if (ladv & 16) != 0 && lbelow(4) == 0 {
        l_silent = 1;
    }
    gst = lbelow(views * LT / 2);
    post = 0;
    tg = LNONE;
    let loff = seed % NN;
    sx_copy(lgen, ldig_of(0), 32);
    sq_tmo = 2 * max_delay + 4;
    sq_retry = 2;
    let x = 0;
    while x < 16 fuel 16 {
        lsp_v[x] = 0;
        x = x + 1;
    }
    let j = 0;
    while j < NN fuel NN {
        sq_select(j);
        sq_reset(0);
        lsp_next[j] = 0;
        sxv_init(j, NN, j, 0, 0, loff, LT, lgen);
        down_until[j] = 0;
        lastrep[j] = 0;
        fin_view[j] = 0;
        j = j + 1;
    }
    j = 0;
    while j < NN fuel NN {
        if honest(j) == 1 {
            sx_select(j);
            sx_on_timeout(0);
            lafter(j);
        }
        j = j + 1;
    }
    let st = 0;
    let live = 0;
    while st < max_steps fuel 1073741824 {
        st = st + 1;
        if post == 0 && lnow >= gst {
            post = 1;
            part_until = 0;
        }
        if post == 1 && tg == LNONE && all_up() == 1 {
            tg = lnow;
            ltarget = views;
            if l_maxv + 2 * LK > ltarget {
                ltarget = l_maxv + 2 * LK;
            }
            tg_budget = lnow + (ltarget + 2 * SX_W) * LT * 6;
        }
        if tg != LNONE && all_past() == 1 {
            live = 1;
            break;
        }
        if tg != LNONE && lnow > tg_budget {
            break;
        }
        // Restarts, then timers.
        j = 0;
        while j < NN fuel NN {
            if honest(j) == 1 && down_until[j] != 0 && lnow >= down_until[j] {
                lrestart(j);
            }
            j = j + 1;
        }
        j = 0;
        while j < NN fuel NN {
            if honest(j) == 1 && down_until[j] == 0 && lnow >= sx_deadline[j] {
                ltimer(j);
            }
            j = j + 1;
        }
        if post == 0 {
            if lbelow(10000) < p_crash {
                lcrash();
            }
            if lnow >= part_until && lbelow(20000) < 3 {
                part_mask = 1 + lbelow(14);
                part_until = lnow + LT * (1 + lbelow(20));
                if lbelow(4) == 0 {
                    // Longer than the voter's view window of timeouts.
                    part_until = lnow + LT * (SX_W + lbelow(2 * SX_W));
                }
            }
        }
        if lbyz == 1 && lbelow(1000) < p_byz {
            byz_step();
        }
        // A due message: any of them before GST (reordering), the earliest
        // after.
        let due = LNONE;
        let k = 0;
        if post == 0 && lq_n > 0 {
            let tries = 0;
            while tries < 4 && due == LNONE fuel 4 {
                k = lbelow(lq_n);
                if lq_due[k] <= lnow {
                    due = k;
                }
                tries = tries + 1;
            }
        } else {
            let best = LNONE;
            k = 0;
            while k < lq_n fuel LQ {
                if lq_due[k] <= lnow && lq_due[k] < best {
                    best = lq_due[k];
                    due = k;
                }
                k = k + 1;
            }
        }
        if due != LNONE {
            ldeliver(due);
        } else {
            lnow = lnow + 1;
            if lfmode >= 2 {
                j = 0;
                while j < NN fuel NN {
                    if honest(j) == 1 && down_until[j] == 0 {
                        lsq_tick(j);
                    }
                    j = j + 1;
                }
            }
        }
    }
    l_steps = l_steps + st;
    if live == 0 {
        lfail(20);
    }
    if l_fail != 0 {
        return 1;
    }
    return 0;
}

fn larg(i: u64, dflt: u64) -> u64 {
    if argc() <= i {
        return dflt;
    }
    let n = argv(i, lab, 0, 24);
    let v = 0;
    let k = 0;
    while k < n fuel 24 {
        v = v * 10 + lab[k] - '0';
        k = k + 1;
    }
    return v;
}

fn lput(c: u64) -> u64 {
    put(c);
    return 0;
}

fn lkey(a: u64, b: u64, c: u64) -> u64 {
    put(' ');
    put(a);
    put(b);
    put(c);
    put('=');
    return 0;
}

fn main() -> u64 {
    let seeds = larg(1, 50);
    let views = larg(2, 200);
    let base = larg(3, 1592590336);
    let bmode = larg(4, 2);
    ladv = larg(5, 31);
    lcatch = larg(6, 1);
    let max_steps = larg(7, 2000000);
    ltrace = larg(9, 0);
    sx_mutant = larg(10, 0);
    lfmode = larg(11, 0);
    if views + 2 * SX_W >= VCAP {
        views = VCAP - 2 * SX_W - 1;
    }
    ldig = arena_alloc(64);
    lgen = arena_alloc(64);
    lenc = arena_alloc(256);
    sq_init();
    lpool = arena_alloc(LPOOL * 256);
    lsq_buf = arena_alloc(256);
    lsq_z = arena_alloc(64);
    lrq = arena_alloc(64);
    let bad = 0;
    let first = LNONE;
    let fcode = 0;
    let fails = 0;
    let codes: u64 = 0;
    l_fin = 0;
    l_msgs = 0;
    l_crash = 0;
    l_far = 0;
    l_skip = 0;
    l_steps = 0;
    let s = 0;
    while s < seeds fuel 1073741824 {
        lbyz = bmode;
        if bmode == 2 {
            lbyz = (base + s) % 2;
        }
        l_maxv = 0;
        if lrun(base + s, views, max_steps) == 1 {
            bad = bad + 1;
            if l_code < 64 {
                codes = codes | (1 << l_code);
            }
            if first == LNONE {
                first = base + s;
                fcode = l_code;
            }
            put('F'); put(' '); put_num(base + s); put(' '); put('b'); put('='); put_num(lbyz);
            put(' '); put('c'); put('='); put_num(l_code); put(' '); put('v'); put('='); put_num(l_maxv);
            put(10);
            flush();
            if seeds == 1 {
                ldump();
            }
        }
        s = s + 1;
    }
    put('l'); put('o'); put('n'); put('g'); put(' ');
    put_num(bad); put('/'); put_num(seeds);
    lkey('f', 'i', 'n'); put_num(l_fin);
    lkey('m', 's', 'g'); put_num(l_msgs);
    lkey('c', 'r', 'a'); put_num(l_crash);
    lkey('f', 'a', 'r'); put_num(l_far);
    lkey('e', 'd', 'g'); put_num(l_skip);
    lkey('s', 't', 'p'); put_num(l_steps);
    lkey('c', 'o', 'd'); put_num(codes);
    if lfmode >= 2 {
        lkey('s', 'q', 'w'); put_num(l_sqw);
        lkey('s', 'q', 'r'); put_num(sq_reqs);
        lkey('s', 'q', 'g'); put_num(sq_got);
        lkey('s', 'q', 'u'); put_num(sq_unres);
        lkey('s', 'q', 'e'); put_num(sq_errs);
        lkey('s', 'q', 't'); put_num(sq_tmos);
        lkey('s', 'q', 's'); put_num(sq_served);
        lkey('f', 'e', 'd'); put_num(l_sqfed);
        lkey('r', 'e', 'f'); put_num(l_refuse);
    }
    if lfmode >= 1 {
        lkey('p', 'f', 'q'); put_num(l_pf);
        lkey('p', 'f', 'a'); put_num(l_pfok);
        lkey('p', 'f', 'w'); put_num(l_pffar);
        lkey('l', 'a', 'g'); put_num(l_lag);
        lkey('l', 'g', 'w'); put_num(l_lagfar);
        lkey('l', 'g', 'k'); put_num(l_lagok);
    }
    if first != LNONE {
        lkey('s', 'e', 'e'); put_num(first);
        lkey('f', 'c', 'o'); put_num(fcode);
    }
    put(10);
    flush();
    if bad != 0 {
        return 1;
    }
    return 0;
}


// Dump the run's end state (one seed runs with argv seeds = 1).
fn ldump() -> u64 {
    if larg(8, 0) == 1 {
        sx_select(2);
        put('T'); put_num(sx_on_timeout(lnow)); put(' '); put_num(sx_view[2]); put(' '); put_num(sx_deadline[2]); put(10);
    }
    put('n'); put('o'); put('w'); put('='); put_num(lnow);
    put(' '); put('g'); put('s'); put('t'); put('='); put_num(gst);
    put(' '); put('t'); put('g'); put('='); put_num(tg);
    put(' '); put('q'); put('='); put_num(lq_n);
    put(' '); put('d'); put('r'); put('o'); put('p'); put('='); put_num(p_drop);
    put(' '); put('d'); put('l'); put('y'); put('='); put_num(max_delay);
    put(' '); put('p'); put('e'); put('n'); put('d'); put('='); put_num(p_pend);
    put(10);
    let j = 0;
    while j < NN fuel NN {
        sx_select(j);
        put('j'); put_num(j); put(' '); put('v'); put('='); put_num(sx_view[j]);
        put(' '); put('r'); put('='); put_num(fin_view[j]);
        put(' '); put('a'); put_num(sx_anc_v[j]); put('~'); put_num(sx_null_to[j]); put('#'); put_num(lblk(sx_anc_dig + j * 32));
        put(' '); put('f'); put('='); put_num(sx_finv[j]);
        put(' '); put('d'); put('l'); put('='); put_num(sx_deadline[j]);
        put(' '); put('d'); put('n'); put('='); put_num(down_until[j]);
        put(' '); put('j'); put('l'); put('='); put_num(sx_jlen[j] / SX_JREC);
        put(' '); put('F'); put('['); put_num(sx_faults[j * SX_NF]); put(','); put_num(sx_faults[j * SX_NF + 1]);
        put(','); put_num(sx_faults[j * SX_NF + 2]); put(','); put_num(sx_faults[j * SX_NF + 3]); put(']');
        let v = sx_view[j];
        let w = 1;
        if v > 3 {
            w = v - 3;
        }
        while w <= v + 1 fuel 8 {
            let s = sxv_slot(w);
            put(' '); put_num(w); put(':');
            if s == SX_W * SX_NI {
                put('-');
            } else {
                put('p'); put_num(sv_np[s]); put('n'); put_num(sv_cnotar[s]); put('x'); put_num(sv_cnull[s]);
                put('f'); put_num(sv_cfin[s]); put('m'); put_num(sv_mynotar[s]); put('/'); put_num(sv_mynull[s]); put('/'); put_num(sv_myfin[s]);
                put('c'); put_num(sv_certify[s]);
                let i = 0;
                put('[');
                while i < NN fuel NN {
                    put_num(vt_notar[s * SX_NMAX + i]); put(vt_null[s * SX_NMAX + i] + '0'); put_num(vt_fin[s * SX_NMAX + i]); put(' ');
                    i = i + 1;
                }
                put(']');
                let k = 0;
                while k < sv_np[s] fuel SX_P {
                    put('<'); put_num(sp_parent[s * SX_P + k]); put(','); put_num(mem_get_le64(sx_pdig(s, k))); put(','); put_num(sp_ver[s * SX_P + k]); put('>');
                    k = k + 1;
                }
            }
            w = w + 1;
        }
        put(10);
        j = j + 1;
    }
    flush();
    return 0;
}

@legacy;
