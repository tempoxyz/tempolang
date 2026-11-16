// Golden test of Tempo's Simplex leader election (consensus/simplex.tl:
// sx_leader, sx_elect_seed, sx_on_cert's seed) against commonware-consensus
// 2026.10.0 elector::Random<Sha256>, V0 and V1, as Tempo builds it
// (crates/consensus/src/epoch/manager/actor.rs). Fixtures:
// consensus/cw_elect_fixtures.tl, the output of
// a commonware program not kept in the tree (bls12381_threshold::vrf over MinSig,
// namespace TEMPO, n = 4, commonware_utils::test_rng). Lines:
//   G e n l0 l1                  view 1's leader of epoch e (no seed)
//   E e v l0 l1 cert             view v's nullification and the leader of
//                                v + 1 commonware elects from it (n = 4)
//   S n l0 l1 seed               select_leader(n, seed) for other n
//   Z e v p l0 l1 payload cert   a finalization certificate
// Checks: the elected leaders, byte for byte from the certificate's seed;
// for views below SX_W, active voters in V0 and V1 mode fed the
// certificates in order enter v + 1 with that leader, and propose in v + 1
// exactly when they lead it (never before the seed is known); a
// finalization certificate reaches node_finalized intact (epoch, view,
// bytes); node_propose sees the hook context (view, the voter as leader)
// and its key through sx_participant_pk. Prints counts and "ok"; exits 1 on
// any mismatch.
// Build: rt.tl crypto/sha256.tl consensus/simplex.tl consensus/codec.tl
// consensus/cw_elect_fixtures.tl drivers/simplex_elect.tl

var ce_buf: u64;
var ce_pos: u64;
var ce_line: u64;
var ce_fail: u64;
var ce_tmp: u64;
var ce_gen: u64;
var ce_n_g: u64;
var ce_n_e: u64;
var ce_n_s: u64;
var ce_n_z: u64;
var ce_n_run: u64;
var ce_n_prop: u64;
var ce_epoch: [u64; 4];
var ce_fin_n: u64;
var ce_fin_epoch: u64;
var ce_fin_view: u64;
var ce_fin_cert: u64;
var ce_fin_len: u64;
var ce_fin_dig: u64;
var ce_pks: u64;
var ce_pk: u64;
var ce_n_hook: u64;

fn ce_bad(code: u64) -> u64 {
    ce_fail = ce_fail + 1;
    put('f'); put('a'); put('i'); put('l'); put(' ');
    put_num(ce_line); put(' '); put_num(code); put(10);
    return 0;
}

fn ce_sp() -> u64 {
    while ce_pos < cwe_len && load8(ce_buf + ce_pos) == ' ' fuel 64 {
        ce_pos = ce_pos + 1;
    }
    return 0;
}

fn ce_num() -> u64 {
    ce_sp();
    let v = 0;
    while ce_pos < cwe_len fuel 24 {
        let c = load8(ce_buf + ce_pos);
        if c < '0' || c > '9' {
            return v;
        }
        v = wadd(wmul(v, 10), c - '0');
        ce_pos = ce_pos + 1;
    }
    return v;
}

fn ce_nib(c: u64) -> u64 {
    if c >= 'a' {
        return c - 'a' + 10;
    }
    return c - '0';
}

// Hex bytes at ce_pos into dst; returns their count.
fn ce_hex(dst: u64) -> u64 {
    ce_sp();
    let n = 0;
    while ce_pos + 1 < cwe_len fuel 4096 {
        let c = load8(ce_buf + ce_pos);
        if c == ' ' || c == 10 {
            return n;
        }
        store8(dst + n, ce_nib(c) * 16 + ce_nib(load8(ce_buf + ce_pos + 1)));
        n = n + 1;
        ce_pos = ce_pos + 2;
    }
    return n;
}

fn ce_eol() -> u64 {
    while ce_pos < cwe_len && load8(ce_buf + ce_pos) != 10 fuel 8192 {
        ce_pos = ce_pos + 1;
    }
    ce_pos = ce_pos + 1;
    return 0;
}

// --- hooks ---------------------------------------------------------------------

fn node_propose(parent: u64, view: u64, ts_ms: u64, out: u64) -> u64 {
    // Hook context: this view, the voter as leader, its key from the table.
    ce_n_hook = ce_n_hook + 1;
    if sx_hook_view != view || sx_hook_leader != 0 || sx_hook_epoch != sx_epoch[sx_inst] || sx_participant_pk(sx_hook_leader, ce_pk) != 1 || load8(ce_pk) != 1 || load8(ce_pk + 31) != 1 {
        ce_bad(60);
    }
    let i = 0;
    while i < 32 fuel 32 {
        store8(out + i, 0);
        i = i + 1;
    }
    mem_put_le64(out, view);
    store8(out + 31, 0xe1);
    return 1;
}

fn node_verify(parent: u64, digest: u64) -> u64 {
    return 1;
}

fn node_certify(digest: u64) -> u64 {
    return 1;
}

fn node_block(digest: u64, bytes: u64, len: u64) -> u64 {
    return 0;
}

fn node_finalized(digest: u64, epoch: u64, view: u64, cert: u64, certlen: u64) -> u64 {
    ce_fin_n = ce_fin_n + 1;
    ce_fin_epoch = epoch;
    ce_fin_view = view;
    ce_fin_len = certlen;
    sx_copy(ce_fin_dig, digest, 32);
    if cert != 0 && certlen <= 512 {
        sx_copy(ce_fin_cert, cert, certlen);
    }
    return 0;
}

fn journal_persist(addr: u64, len: u64) -> u64 {
    return 0;
}

// --- checks --------------------------------------------------------------------

// Voter instance i (1: V0, 2: V1), active, me = 0 of n = 4, at epoch e.
fn ce_voter(i: u64, e: u64, mode: u64) -> u64 {
    sxv_init(i, 4, 0, 0, e, 0, 1000, ce_gen);
    sx_elector(i, mode);
    sx_participants(i, ce_pks, 4 * 32);
    ce_epoch[i] = e;
    return 0;
}

// Own notarize votes for view w in the last handler's outbound queue.
fn ce_props(w: u64) -> u64 {
    let c = 0;
    let o = 0;
    while o < sx_ob_n fuel SX_OBMAX {
        if sx_ob_kind[o] == VoteKind.Notarize && sx_ob_view[o] == w && sx_ob_re[o] == 0 {
            c = c + 1;
        }
        o = o + 1;
    }
    return c;
}

// Feed view v's certificate to voter i and check it enters v + 1 led by l,
// proposing there exactly when it leads it.
fn ce_run(i: u64, kind: VoteKind, e: u64, v: u64, parent: u64, dig: u64, len: u64, l: u64) -> u64 {
    sx_select(i);
    if sx_leader(v + 1) != SX_NOLEADER {
        return ce_bad(20 + i);
    }
    sx_on_cert(ce_line, kind, e, v, parent, dig, ce_tmp, len);
    if sx_leader(v + 1) != l {
        return ce_bad(30 + i);
    }
    if kind == VoteKind.Nullify && sx_view[i] != v + 1 {
        return ce_bad(40 + i);
    }
    let want = 0;
    if l == 0 {
        want = 1;
    }
    if ce_props(v + 1) != want {
        return ce_bad(50 + i);
    }
    ce_n_prop = ce_n_prop + want;
    ce_n_run = ce_n_run + 1;
    return 0;
}

fn ce_line_g() -> u64 {
    let e = ce_num();
    let n = ce_num();
    let l0 = ce_num();
    let l1 = ce_num();
    sxv_init(0, n, 0, 1, e, 0, 1000, ce_gen);
    sx_elector(0, SX_EL_V0);
    sx_select(0);
    if sx_leader(1) != l0 {
        return ce_bad(1);
    }
    sx_elector(0, SX_EL_V1);
    if sx_leader(1) != l1 {
        return ce_bad(2);
    }
    ce_n_g = ce_n_g + 1;
    return 0;
}

fn ce_line_e() -> u64 {
    let e = ce_num();
    let v = ce_num();
    let l0 = ce_num();
    let l1 = ce_num();
    let n = ce_hex(ce_tmp);
    if cw_decode_cert(ce_tmp, n) != 1 || cw_kind != VoteKind.Nullify || cw_epoch != e || cw_view != v {
        return ce_bad(3);
    }
    if sx_elect_seed(SX_EL_V0, cw_ssig, 4) != l0 || sx_elect_seed(SX_EL_V1, cw_ssig, 4) != l1 {
        return ce_bad(4);
    }
    ce_n_e = ce_n_e + 1;
    if v + 2 < SX_W {
        if v == 1 || ce_epoch[1] != e {
            ce_voter(1, e, SX_EL_V0);
            ce_voter(2, e, SX_EL_V1);
        }
        ce_run(1, VoteKind.Nullify, e, v, 0, 0, n, l0);
        ce_run(2, VoteKind.Nullify, e, v, 0, 0, n, l1);
    }
    return 0;
}

fn ce_line_s() -> u64 {
    let n = ce_num();
    let l0 = ce_num();
    let l1 = ce_num();
    if ce_hex(ce_tmp) != SX_SEEDLEN {
        return ce_bad(5);
    }
    if sx_elect_seed(SX_EL_V0, ce_tmp, n) != l0 || sx_elect_seed(SX_EL_V1, ce_tmp, n) != l1 {
        return ce_bad(6);
    }
    ce_n_s = ce_n_s + 1;
    return 0;
}

fn ce_line_z() -> u64 {
    let e = ce_num();
    let v = ce_num();
    let p = ce_num();
    let l0 = ce_num();
    let l1 = ce_num();
    let pay = ce_tmp + 2048;
    ce_hex(pay);
    let n = ce_hex(ce_tmp);
    if cw_decode_cert(ce_tmp, n) != 1 || cw_kind != VoteKind.Finalize || cw_view != v || cw_parent != p || sx_eq(cw_payload, pay, 32) != 1 {
        return ce_bad(7);
    }
    ce_voter(3, e, SX_EL_V1);
    ce_fin_n = 0;
    ce_run(3, VoteKind.Finalize, e, v, p, pay, n, l1);
    if ce_fin_n != 1 || ce_fin_epoch != e || ce_fin_view != v || ce_fin_len != n || sx_eq(ce_fin_cert, ce_tmp, n) != 1 || sx_eq(ce_fin_dig, pay, 32) != 1 {
        return ce_bad(8);
    }
    // Finalized by votes: node_finalized gets cert = 0 (the node fetches it).
    ce_voter(3, e, SX_EL_V1);
    sx_select(3);
    ce_fin_n = 0;
    sx_on_vote(1, VoteKind.Finalize, 1, e, v, p, pay);
    sx_on_vote(2, VoteKind.Finalize, 2, e, v, p, pay);
    sx_on_vote(3, VoteKind.Finalize, 3, e, v, p, pay);
    if ce_fin_n != 1 || ce_fin_len != 0 || ce_fin_view != v {
        return ce_bad(9);
    }
    if sx_elect_seed(SX_EL_V0, cw_ssig, 4) != l0 {
        return ce_bad(10);
    }
    ce_n_z = ce_n_z + 1;
    return 0;
}

fn ce_kv(a: u64, b: u64, v: u64) -> u64 {
    put(' '); put(a); put(b); put('='); put_num(v);
    return 0;
}

fn main() -> u64 {
    ce_tmp = arena_alloc(8192);
    ce_gen = arena_alloc(32);
    ce_fin_cert = arena_alloc(512);
    ce_fin_dig = arena_alloc(32);
    ce_pk = arena_alloc(32);
    // Participant table: key j is 32 bytes of j + 1.
    ce_pks = arena_alloc(4 * 32);
    let j = 0;
    while j < 128 fuel 128 {
        store8(ce_pks + j, j / 32 + 1);
        j = j + 1;
    }
    ce_buf = arena_alloc(1048576);
    cwe_load(ce_buf, 1048576);
    let i = 0;
    cw_init();
    sxv_init(0, 4, 0, 1, 0, 0, 1000, ce_gen);
    ce_epoch[1] = 18446744073709551615;
    while ce_pos < cwe_len fuel 1048576 {
        ce_line = ce_line + 1;
        let op = load8(ce_buf + ce_pos);
        ce_pos = ce_pos + 1;
        if op == 'G' {
            ce_line_g();
        } else if op == 'E' {
            ce_line_e();
        } else if op == 'S' {
            ce_line_s();
        } else if op == 'Z' {
            ce_line_z();
        }
        ce_eol();
    }
    put('e'); put('l'); put('e'); put('c'); put('t');
    ce_kv('g', '1', ce_n_g);
    ce_kv('e', 'c', ce_n_e);
    ce_kv('s', 'n', ce_n_s);
    ce_kv('f', 'z', ce_n_z);
    ce_kv('r', 'n', ce_n_run);
    ce_kv('p', 'r', ce_n_prop);
    ce_kv('h', 'k', ce_n_hook);
    sx_select(1);
    if sx_participant_pk(4, ce_pk) != 0 || sx_participant_pk(3, ce_pk) != 1 || load8(ce_pk) != 4 {
        ce_bad(61);
    }
    if ce_fail == 0 {
        put(' '); put('o'); put('k');
    }
    put(10);
    flush();
    if ce_fail != 0 || ce_n_e == 0 || ce_n_z == 0 {
        return 1;
    }
    return 0;
}

@legacy;
