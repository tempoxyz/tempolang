// A voting Simplex validator over src-tl/net: joins a Tempo validator set
// under one committee member's keys and votes with its BLS share.
//
//   sx_validator PORT SK SHARE GENESIS [SECONDS [JOURNAL [TMO_MS]]]
//
// PORT is the member's registered consensus address (the others dial it),
// SK its ed25519 secret (hex), SHARE its signing.share file ("0x" index
// scalar), GENESIS the chain's genesis.json: the DKG polynomial and the
// players' keys come from its extraData (net_devnet ident shows them).
//
// Network (net/peers.tl): every member dials us; each connection is
// authenticated with SAKE against the committee's keys. Channel 0 votes,
// 1 certificates (epoch-muxed), 3 broadcaster (proposed blocks).
//
// Consensus (consensus/simplex.tl, one instance, elector V1): starts
// passive and follows certificates until the first finalization, then
// votes. Incoming votes count for the sender only (the signer field must be
// the authenticated sender's index); each is BLS-checked against the
// sender's share key while the loop is idle (a vote that fails marks the
// sender faulty and its later votes are dropped). Certificates are
// BLS-checked against the network identity before the voter sees them
// (once per view and kind). Own votes are signed with the share
// (consensus/sign.tl: vote and seed signatures) and journaled to JOURNAL
// (fdatasync) before they are sent, so a restart never votes twice in one
// view.
//
// Node hooks: node_verify checks the proposed block (from channel 3): its
// hash is the digest, its parent hash is the parent's digest and its
// TempoConsensusContext is (epoch, view, parent view, leader key); pending
// until the block arrives. node_certify accepts. node_propose builds
// nothing (no execution here: a view we lead times out and is nullified).
// node_finalized prints "F <view> <digest>".
//
// Prints "V <kind> <view>" per own vote sent and a stats line on stderr
// every 10 s; exits 0 after SECONDS (default 60) when at least one view was
// finalized with our finalize vote in it.

var vd_hexd: [u8; 16] = "0123456789abcdef";
var vd_m_stat: [u8; 16] = "sx_validator:";
var vd_m_conn: [u8; 8] = " conn ";
var vd_m_view: [u8; 8] = " view ";
var vd_m_fin: [u8; 8] = " fin ";
var vd_m_out: [u8; 16] = " sent n/z/f ";
var vd_m_in: [u8; 16] = " votes in ";
var vd_m_bls: [u8; 16] = " bls ok/bad ";
var vd_m_cert: [u8; 16] = " certs ok/bad ";
var vd_m_blk: [u8; 16] = " blocks ";
var vd_m_ver: [u8; 16] = " verify ok/no ";
var vd_m_ch: [u8; 16] = " ch3/ch4/oth ";
var vd_m_seed: [u8; 16] = " seeds ";
var vd_m_die: [u8; 32] = "sx_validator: fail ";
var vd_m_me: [u8; 32] = "sx_validator: participant ";
var vd_m_of: [u8; 8] = " of ";
var vd_m_act: [u8; 32] = "sx_validator: voting from view ";
var vd_extra: [u8; 16] = "extraData";
var vd_0x: [u8; 8] = "0x";
var vd_ns: [u8; 8] = "TEMPO";
var vd_nsp: [u8; 32];

var vd_me: u64;
var vd_n: u64;
var vd_keys: u64;
var vd_spk: u64;
var vd_ident: u64;
var vd_faulty: [u64; 16];
var vd_epoch: u64;

var vd_m_use: [u8; 96] = "usage: sx_validator PORT SK SHARE GENESIS [SECONDS [JOURNAL [TMO_MS]]]";
var vd_sent: [u64; 3];
var vd_vin: u64;
var vd_bls_ok: u64;
var vd_bls_bad: u64;
var vd_bls_skip: u64;
var vd_cert_ok: u64;
var vd_cert_bad: u64;
var vd_cert_dup: u64;
var vd_fin: u64;
var vd_fin_mine: u64;
var vd_ch3: u64;
var vd_ch4: u64;
var vd_choth: u64;
var vd_blocks: u64;
var vd_ver_ok: u64;
var vd_ver_no: u64;
var vd_active_from: u64;
var vd_verbose: u64;

fn vd_die(code: u64) -> u64 {
    na_eputs(bufaddr(vd_m_die));
    na_enum(code);
    na_eput(10);
    na_eflush();
    exit(1);
    return 0;
}

fn vd_puthex(a: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 1048576 {
        put(vd_hexd[load8(a + i) >> 4]);
        put(vd_hexd[load8(a + i) & 15]);
        i = i + 1;
    }
    return 0;
}

fn vd_find(buf: u64, n: u64, from: u64, lit: u64) -> u64 {
    let m = 0;
    while load8(lit + m) != 0 fuel 256 {
        m = m + 1;
    }
    let i = from;
    while i + m <= n fuel 16777216 {
        let j = 0;
        while j < m && load8(buf + i + j) == load8(lit + j) fuel 256 {
            j = j + 1;
        }
        if j == m {
            return i;
        }
        i = i + 1;
    }
    return U64_ALL;
}

fn vd_unhex(s: u64, n: u64, dst: u64) -> u64 {
    let k = 0;
    while k < n / 2 fuel 1048576 {
        store8(dst + k, na_nib(load8(s + 2 * k)) * 16 + na_nib(load8(s + 2 * k + 1)));
        k = k + 1;
    }
    return n / 2;
}

// --- blocks (channel 3): the RLP execution block, TempoHeader ---------------

const VD_NB = 64;
var sb_len: [u64; VD_NB];
var sb_epoch: [u64; VD_NB];
var sb_view: [u64; VD_NB];
var sb_pview: [u64; VD_NB];
var sb_ctx: [u64; VD_NB];
var sb_dig: u64;
var sb_parent: u64;
var sb_prop: u64;
var sb_next: u64;

// Parse block bytes into cache entry e; 1 ok.
fn sb_parse(e: u64, b: u64, n: u64) -> u64 {
    if rlp_list(b, b + n) != 0 {
        return 0;
    }
    let lim = rd_end;
    let hs = rd_off;
    if rlp_list(hs, lim) != 0 {
        return 0;
    }
    let he = rd_end;
    keccak256(hs, he - hs, sb_dig + 32 * e);
    let p = rd_off;
    let f = 0;
    while f < 3 fuel 3 {
        if rlp_uint(p, he, 32) != 0 {
            return 0;
        }
        p = rd_end;
        f = f + 1;
    }
    if rlp_list(p, he) != 0 {
        return 0;
    }
    let ee = rd_end;
    if rlp_fixed(rd_off, ee, 32) != 0 {
        return 0;
    }
    rlp_copy(sb_parent + 32 * e, rd_off, 32);
    p = ee;
    sb_ctx[e] = 0;
    if p < he {
        if rlp_list(p, he) != 0 {
            return 0;
        }
        let ce = rd_end;
        p = rd_off;
        if rlp_u64(p, ce) != 0 {
            return 0;
        }
        sb_epoch[e] = rd_val;
        p = rd_end;
        if rlp_u64(p, ce) != 0 {
            return 0;
        }
        sb_view[e] = rd_val;
        p = rd_end;
        if rlp_u64(p, ce) != 0 {
            return 0;
        }
        sb_pview[e] = rd_val;
        p = rd_end;
        if rlp_fixed(p, ce, 32) != 0 {
            return 0;
        }
        rlp_copy(sb_prop + 32 * e, rd_off, 32);
        sb_ctx[e] = 1;
    }
    sb_len[e] = n;
    return 1;
}

fn sb_find(d: u64) -> u64 {
    let e = 0;
    while e < VD_NB fuel VD_NB {
        if sb_len[e] != 0 && ns_eq(sb_dig + 32 * e, d, 32) == 1 {
            return e;
        }
        e = e + 1;
    }
    return U64_ALL;
}

// --- node hooks ---------------------------------------------------------------

var vd_lpk: [u8; 32];

fn node_propose(parent: u64, view: u64, ts_ms: u64, out: u64) -> u64 {
    return 0;
}

fn node_verify(parent: u64, digest: u64) -> u64 {
    let e = sb_find(digest);
    if e == U64_ALL {
        return 2;
    }
    let ok = 1;
    if ns_eq(sb_parent + 32 * e, parent, 32) == 0 {
        ok = 0;
    }
    if sb_ctx[e] == 0 {
        ok = 0;
    } else {
        if sb_epoch[e] != sx_hook_epoch || sb_view[e] != sx_hook_view || sb_pview[e] != sx_hook_parent_view {
            ok = 0;
        }
        if sx_participant_pk(sx_hook_leader, bufaddr(vd_lpk)) != 1 || ns_eq(bufaddr(vd_lpk), sb_prop + 32 * e, 32) == 0 {
            ok = 0;
        }
    }
    if ok == 1 {
        vd_ver_ok = vd_ver_ok + 1;
    } else {
        vd_ver_no = vd_ver_no + 1;
    }
    return ok;
}

fn node_certify(digest: u64) -> u64 {
    return 1;
}

fn node_block(digest: u64, bytes: u64, len: u64) -> u64 {
    return 0;
}

fn node_finalized(digest: u64, epoch: u64, view: u64, cert: u64, certlen: u64) -> u64 {
    vd_fin = vd_fin + 1;
    let s = sx_slot(view);
    let mine = 0;
    if s != SX_W * SX_NI && sv_myfin[s] != 0 {
        mine = 1;
        vd_fin_mine = vd_fin_mine + 1;
    }
    put('F');
    put(' ');
    put_num(view);
    put(' ');
    vd_puthex(digest, 32);
    if mine == 1 {
        put(' ');
        put('*');
    }
    put(10);
    flush();
    return 0;
}

// The file at path into dst (at most cap bytes), or U64_ALL when absent.
fn vd_read_opt(path: u64, dst: u64, cap: u64) -> u64 {
    let fd = syscall6(SYS_OPEN, path, 0, 0, 0, 0, 0);
    if sk_bad(fd) {
        return U64_ALL;
    }
    let n = 0;
    while n < cap fuel 1048576 {
        let r = syscall6(SYS_READ, fd, dst + n, cap - n, 0, 0, 0);
        if sk_bad(r) || r == 0 {
            break;
        }
        n = n + r;
    }
    sys_close(fd);
    return n;
}

// --- journal ------------------------------------------------------------------

var jr_fd: u64;

fn journal_persist(addr: u64, len: u64) -> u64 {
    if jr_fd == 0 {
        return 0;
    }
    let k = 0;
    while k < len fuel 1024 {
        let r = syscall6(SYS_WRITE, jr_fd, addr + k, len - k, 0, 0, 0);
        if sk_bad(r) || r == 0 {
            vd_die(40);
        }
        k = k + r;
    }
    // fdatasync
    syscall6(75, jr_fd, 0, 0, 0, 0, 0);
    return 0;
}

// Keep only the records of views at or after v - SX_W (in memory and on disk).
fn jr_compact(path: u64) -> u64 {
    let base = sx_jbuf;
    let jl = sx_jlen[0];
    let v0 = 0;
    if sx_view[0] > SX_W {
        v0 = sx_view[0] - SX_W;
    }
    let w = 0;
    let j = 0;
    while j < jl fuel 16384 {
        if sx_get64(base + j + 16) >= v0 {
            if w != j {
                sx_copy(base + w, base + j, SX_JREC);
            }
            w = w + SX_JREC;
        }
        j = j + SX_JREC;
    }
    sx_jlen[0] = w;
    sys_close(jr_fd);
    // O_WRONLY|O_CREAT|O_TRUNC, then reopen for append
    let fd = syscall6(SYS_OPEN, path, 577, 420, 0, 0, 0);
    if sk_bad(fd) {
        vd_die(41);
    }
    jr_fd = fd;
    journal_persist(base, w);
    return w;
}

// --- votes --------------------------------------------------------------------

// Ring of received votes awaiting their BLS check: signer + bytes.
const VD_VQ = 256;
const VD_VREC = 192;
var vq_len: [u64; VD_VQ];
var vq_from: [u64; VD_VQ];
var vq_buf: u64;
var vq_head: u64;
var vq_tail: u64;

fn vq_push(from: u64, m: u64, n: u64) -> u64 {
    if n > VD_VREC {
        return 0;
    }
    if vq_head - vq_tail >= VD_VQ {
        vq_tail = vq_tail + 1;
        vd_bls_skip = vd_bls_skip + 1;
    }
    let e = vq_head % VD_VQ;
    sx_copy(vq_buf + VD_VREC * e, m, n);
    vq_len[e] = n;
    vq_from[e] = from;
    vq_head = vq_head + 1;
    return 1;
}

// BLS-check the oldest queued vote; 1 when one was checked.
fn vq_check() -> u64 {
    if vq_tail == vq_head {
        return 0;
    }
    let e = vq_tail % VD_VQ;
    vq_tail = vq_tail + 1;
    if cw_decode_vote(vq_buf + VD_VREC * e, vq_len[e]) == 0 {
        return 1;
    }
    if cwv_vote(vd_spk + 96 * cw_signer) == 1 {
        vd_bls_ok = vd_bls_ok + 1;
    } else {
        vd_bls_bad = vd_bls_bad + 1;
        vd_faulty[vq_from[e]] = 1;
    }
    return 1;
}

var vd_vbuf: [u8; 256];

// Seeds from votes: every vote carries its signer's partial signature of
// the round (the seed); t of them recover the view's seed signature
// (threshold_recover_bytes, Lagrange at 0), which elects the next view's
// leader as soon as the votes arrive, without waiting for a certificate.
// Recovered from partials that are BLS-checked only later (idle), so a bad
// partial can only cost liveness: a certificate's verified seed is then
// the one that differs. Skipped once the next view's leader is known.
const PS_W = 64;
const VD_SEED = 8175;
var ps_view: [u64; PS_W];
var ps_mask: [u64; PS_W];
var ps_n: [u64; PS_W];
var ps_done: [u64; PS_W];
var ps_buf: u64;
var ps_out: [u8; 48];
var vd_seeds: u64;

fn ps_add(now: u64, view: u64, signer: u64, seed: u64) -> u64 {
    if signer >= 16 || cws_t == 0 {
        return 0;
    }
    let e = view % PS_W;
    if ps_view[e] != view {
        ps_view[e] = view;
        ps_mask[e] = 0;
        ps_n[e] = 0;
        ps_done[e] = 0;
    }
    if ps_done[e] == 1 || ((ps_mask[e] >> signer) & 1) == 1 {
        return 0;
    }
    sx_copy(ps_buf + (e * 16 + signer) * 48, seed, 48);
    ps_mask[e] = ps_mask[e] | (1 << signer);
    ps_n[e] = ps_n[e] + 1;
    if ps_n[e] < cws_t {
        return 0;
    }
    ps_done[e] = 1;
    let s1 = sx_slot(view + 1);
    if s1 != SX_W * SX_NI && sv_leader[s1] != 0 {
        return 0;
    }
    let k = 0;
    let i = 0;
    while i < 16 && k < cws_t fuel 16 {
        if ((ps_mask[e] >> i) & 1) == 1 {
            cwv_load(TH_CSIG + k, ps_buf + (e * 16 + i) * 48, 48);
            th_idx[k] = i;
            k = k + 1;
        }
        i = i + 1;
    }
    if threshold_recover_bytes(VD_SEED, k) != 1 {
        return 0;
    }
    cws_raw_bytes(VD_SEED, bufaddr(ps_out), 48);
    vd_seeds = vd_seeds + 1;
    sx_on_seed(now, view, bufaddr(ps_out));
    return 1;
}

// Sign and send the voter's outbound queue.
fn vd_flush() -> u64 {
    let o = 0;
    while o < sx_ob_n fuel SX_OBMAX {
        let kind = sx_ob_kind[o];
        let k = cws_vote(bufaddr(vd_vbuf), kind, vd_epoch, sx_ob_view[o], sx_ob_parent[o], sx_ob_dig + 32 * o, vd_me);
        if k != 0 {
            np_bcast(0, vd_epoch, bufaddr(vd_vbuf), k);
            ps_add(sx_now[0], sx_ob_view[o], vd_me, cws_msg + 176);
            vd_sent[kind] = vd_sent[kind] + 1;
            put('V');
            put(' ');
            put_num(kind);
            put(' ');
            put_num(sx_ob_view[o]);
            if sx_ob_re[o] == 1 {
                put(' ');
                put('r');
            }
            put(10);
        }
        o = o + 1;
    }
    sx_ob_n = 0;
    flush();
    return 0;
}

var vd_t48: u64;
fn arena_tmp48() -> u64 {
    if vd_t48 == 0 {
        vd_t48 = arena_alloc(48);
    }
    return vd_t48;
}

fn vd_on_vote(now: u64) -> u64 {
    if cw_decode_vote(np_msg, np_len) == 0 {
        return 0;
    }
    if cw_signer != np_from || vd_faulty[np_from] == 1 {
        return 0;
    }
    vd_vin = vd_vin + 1;
    vq_push(np_from, np_msg, np_len);
    if vd_verbose == 1 && cw_kind == CW_NOTARIZE {
        put('N');
        put(' ');
        put_num(cw_view);
        put(' ');
        put_num(cw_signer);
        put(' ');
        put_num(sx_leader(cw_view));
        put(10);
    }
    let v = cw_view;
    let sg = cw_signer;
    let seed = arena_tmp48();
    sx_copy(seed, cw_ssig, 48);
    sx_on_vote(now, cw_kind, cw_signer, cw_epoch, cw_view, cw_parent, cw_payload);
    ps_add(now, v, sg, seed);
    return 0;
}

fn vd_on_cert(now: u64) -> u64 {
    if cw_decode_cert(np_msg, np_len) == 0 {
        vd_cert_bad = vd_cert_bad + 1;
        return 0;
    }
    let s = sx_slot(cw_view);
    // a certificate whose seed already set the next view's leader adds
    // nothing once its kind is known for the view
    let s1 = sx_slot(cw_view + 1);
    let seeded = 0;
    if s1 != SX_W * SX_NI && sv_leader[s1] != 0 {
        seeded = 1;
    }
    if s != SX_W * SX_NI && seeded == 1 {
        if cw_kind == CW_NULLIFY && sv_cnull[s] != 0 {
            vd_cert_dup = vd_cert_dup + 1;
            return 0;
        }
        if cw_kind == CW_NOTARIZE && sv_cnotar[s] != 0 {
            vd_cert_dup = vd_cert_dup + 1;
            return 0;
        }
        if cw_kind == CW_FINALIZE && sv_cfin[s] != 0 {
            vd_cert_dup = vd_cert_dup + 1;
            return 0;
        }
    } else if cw_view < sx_view[0] {
        vd_cert_dup = vd_cert_dup + 1;
        return 0;
    }
    if cwv_cert(vd_ident) != 1 {
        vd_cert_bad = vd_cert_bad + 1;
        return 0;
    }
    vd_cert_ok = vd_cert_ok + 1;
    // far ahead (joining, or after a stall): skip there as an observer does
    let pas = sx_passive[0];
    if cw_view >= sx_view[0] + SX_W {
        sx_passive[0] = 1;
    }
    sx_on_cert(now, cw_kind, cw_epoch, cw_view, cw_parent, cw_payload, np_msg, np_len);
    sx_passive[0] = pas;
    return 0;
}

fn vd_on_block(now: u64) -> u64 {
    let e = sb_next % VD_NB;
    sb_len[e] = 0;
    if sb_parse(e, np_msg, np_len) == 0 {
        return 0;
    }
    sb_next = sb_next + 1;
    vd_blocks = vd_blocks + 1;
    if vd_verbose == 1 {
        put('B');
        put(' ');
        put_num(sb_view[e]);
        put(' ');
        put_num(np_from);
        put(10);
    }
    sx_on_block(now, sb_dig + 32 * e, np_msg, np_len);
    return 0;
}

fn vd_stats() -> u64 {
    na_eputs(bufaddr(vd_m_stat));
    na_eputs(bufaddr(vd_m_conn));
    na_enum(np_connected());
    na_eputs(bufaddr(vd_m_view));
    na_enum(sx_view[0]);
    na_eputs(bufaddr(vd_m_fin));
    na_enum(vd_fin);
    na_eput(47);
    na_enum(vd_fin_mine);
    na_eputs(bufaddr(vd_m_out));
    na_enum(vd_sent[0]);
    na_eput(47);
    na_enum(vd_sent[1]);
    na_eput(47);
    na_enum(vd_sent[2]);
    na_eputs(bufaddr(vd_m_in));
    na_enum(vd_vin);
    na_eputs(bufaddr(vd_m_bls));
    na_enum(vd_bls_ok);
    na_eput(47);
    na_enum(vd_bls_bad);
    na_eputs(bufaddr(vd_m_cert));
    na_enum(vd_cert_ok);
    na_eput(47);
    na_enum(vd_cert_bad);
    na_eputs(bufaddr(vd_m_blk));
    na_enum(vd_blocks);
    na_eputs(bufaddr(vd_m_ver));
    na_enum(vd_ver_ok);
    na_eput(47);
    na_enum(vd_ver_no);
    na_eputs(bufaddr(vd_m_seed));
    na_enum(vd_seeds);
    na_eputs(bufaddr(vd_m_ch));
    na_enum(vd_ch3);
    na_eput(47);
    na_enum(vd_ch4);
    na_eput(47);
    na_enum(vd_choth);
    na_eput(10);
    na_eflush();
    return 0;
}

fn main() -> u64 {
    if argc() < 5 {
        na_eputs(bufaddr(vd_m_use));
        na_eput(10);
        na_eflush();
        return 2;
    }
    let port = na_num(1);
    let sk = arena_alloc(32);
    na_hex(2, sk);
    let sharep = sys_argv(3);
    let genp = sys_argv(4);
    let secs = 60;
    if argc() > 5 {
        secs = na_num(5);
    }
    let jpath = 0;
    if argc() > 6 {
        jpath = sys_argv(6);
    }
    let tmo = 2000;
    if argc() > 7 {
        tmo = na_num(7);
    }
    if argc() > 8 {
        vd_verbose = na_num(8);
    }
    // genesis: polynomial and players
    let g = arena_alloc(16777216);
    let gn = sys_read_file(genp, g, 16777216);
    let k = vd_find(g, gn, 0, bufaddr(vd_extra));
    if k == U64_ALL {
        vd_die(2);
    }
    k = vd_find(g, gn, k, bufaddr(vd_0x));
    let x = g + k + 2;
    let t = na_nib(load8(x + 76)) * 16 + na_nib(load8(x + 77));
    let poly = arena_alloc(96 * t + 8);
    vd_unhex(x + 78, 192 * t, poly);
    let kp = 78 + 192 * t;
    vd_n = na_nib(load8(x + kp)) * 16 + na_nib(load8(x + kp + 1));
    if vd_n == 0 || vd_n > 16 {
        vd_die(3);
    }
    vd_keys = arena_alloc(32 * vd_n);
    vd_unhex(x + kp + 2, 64 * vd_n, vd_keys);
    vd_ident = poly;
    // our key and index
    let c0 = arena_alloc(NS_BYTES);
    nc_init(c0, 0, 0, sk);
    vd_me = U64_ALL;
    let i = 0;
    while i < vd_n fuel 16 {
        if ns_eq(vd_keys + 32 * i, c0 + NS_PK, 32) == 1 {
            vd_me = i;
        }
        i = i + 1;
    }
    if vd_me == U64_ALL {
        vd_die(4);
    }
    // share
    let sh = arena_alloc(256);
    let shn = sys_read_file(sharep, sh, 255);
    if shn < 68 {
        vd_die(5);
    }
    let raw = arena_alloc(40);
    vd_unhex(sh + 2, 66, raw);
    if load8(raw) != vd_me {
        vd_die(6);
    }
    let nsb = bufaddr(vd_ns);
    cwv_init(nsb, 5);
    cws_poly(poly, t);
    cws_set_share(raw + 1);
    vd_spk = arena_alloc(96 * vd_n);
    i = 0;
    while i < vd_n fuel 16 {
        cws_share_pk(i, vd_spk + 96 * i);
        i = i + 1;
    }
    let mine = arena_alloc(96);
    cws_my_pk(mine);
    if ns_eq(mine, vd_spk + 96 * vd_me, 96) == 0 {
        vd_die(7);
    }
    na_eputs(bufaddr(vd_m_me));
    na_enum(vd_me);
    na_eputs(bufaddr(vd_m_of));
    na_enum(vd_n);
    na_eput(10);
    na_eflush();
    // stream namespace: union_unique("TEMPO", "_P2P") || "_STREAM"
    let ns = bufaddr(vd_nsp);
    store8(ns, 5);
    i = 0;
    while i < 5 fuel 5 {
        store8(ns + 1 + i, vd_ns[i]);
        i = i + 1;
    }
    let suf = arena_alloc(16);
    store8(suf, 95);
    store8(suf + 1, 80);
    store8(suf + 2, 50);
    store8(suf + 3, 80);
    store8(suf + 4, 95);
    store8(suf + 5, 83);
    store8(suf + 6, 84);
    store8(suf + 7, 82);
    store8(suf + 8, 69);
    store8(suf + 9, 65);
    store8(suf + 10, 77);
    i = 0;
    while i < 11 fuel 11 {
        store8(ns + 6 + i, load8(suf + i));
        i = i + 1;
    }
    np_init(sk, ns, 17, vd_keys, vd_n, vd_me);
    if np_listen(port) == 0 {
        vd_die(8);
    }
    // blocks and votes
    sb_dig = arena_alloc(32 * VD_NB);
    sb_parent = arena_alloc(32 * VD_NB);
    sb_prop = arena_alloc(32 * VD_NB);
    vq_buf = arena_alloc(VD_VREC * VD_VQ);
    ps_buf = arena_alloc(PS_W * 16 * 48);
    fr_init();
    keccak_init();
    // voter: passive until the first finalization
    let gen = arena_alloc(32);
    let now = sk_now_ms();
    sx_init(0, vd_n, vd_me, 1, 0, 0, tmo, gen);
    sx_elector(0, SX_EL_V1);
    sx_participants(0, vd_keys, vd_n);
    sx_now[0] = now;
    sx_deadline[0] = now + tmo;
    if jpath != 0 {
        let jn = vd_read_opt(jpath, sx_jbuf, SX_JCAP);
        if jn != U64_ALL && jn >= SX_JREC {
            sx_jlen[0] = jn - jn % SX_JREC;
            sx_restore(now);
        }
        // O_WRONLY|O_CREAT|O_APPEND
        let fd = syscall6(SYS_OPEN, jpath, 1089, 420, 0, 0, 0);
        if sk_bad(fd) {
            vd_die(9);
        }
        jr_fd = fd;
    }
    let start = now;
    let last_stat = now;
    let last_tick = now;
    while now < start + secs * 1000 fuel 4294967296 {
        let got = np_poll(20);
        now = sk_now_ms();
        if got == 1 {
            if np_ch == 0 {
                vd_on_vote(now);
            } else if np_ch == 1 {
                vd_on_cert(now);
            } else if np_ch == 3 {
                vd_ch3 = vd_ch3 + 1;
                vd_on_block(now);
            } else if np_ch == 4 {
                vd_ch4 = vd_ch4 + 1;
            } else {
                vd_choth = vd_choth + 1;
            }
            vd_flush();
        } else {
            vq_check();
        }
        if sx_passive[0] == 1 && vd_fin > 0 && vd_active_from == 0 {
            sx_passive[0] = 0;
            sx_deadline[0] = now + tmo;
            vd_active_from = sx_view[0];
            na_eputs(bufaddr(vd_m_act));
            na_enum(vd_active_from);
            na_eput(10);
            na_eflush();
        }
        if now >= last_tick + 50 {
            last_tick = now;
            sx_on_timeout(now);
            vd_flush();
        }
        if jpath != 0 && sx_jlen[0] > SX_JCAP / 2 {
            jr_compact(jpath);
        }
        if now >= last_stat + 10000 {
            last_stat = now;
            vd_stats();
        }
    }
    vd_stats();
    flush();
    if vd_fin_mine == 0 {
        return 1;
    }
    return 0;
}
