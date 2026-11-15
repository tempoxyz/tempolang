// commonware-stream 2026.10.0 in tl0: the SAKE handshake (commonware-
// cryptography handshake::sake, framed as stream/src/sake/protocol.rs) and
// the CUPS record layer (stream/src/cups/protocol.rs) over ChaCha20-Poly1305,
// for both dialer and listener. Tempo's consensus p2p pins SAKE V0 + CUPS V0
// (tempoxyz/tempo crates/consensus/src/network.rs); V1 of both is here too.
//
// Build: crypto/blake3.tl crypto/transcript.tl crypto/sha512.tl
//        crypto/ed25519.tl crypto/x25519.tl crypto/chacha20poly1305.tl
//        net/stream.tl YOURS.tl
//
// Wire (every handshake frame is varint_u32(len) || bytes, len exactly the
// message's fixed size, canonical varint):
//   dialer -> listener  prelude: dialer ed25519 public key (32)
//   dialer -> listener  Syn    = time_ms BE8 || epk 32 || sig 64      (104)
//   listener -> dialer  SynAck = time_ms BE8 || epk 32 || sig 64 || conf 32 (136)
//   dialer -> listener  Ack    = conf 32
// Transcript T (crypto/transcript.tl; version = SAKE version):
//   T = new(ns).fork(V0 "_COMMONWARE_CRYPTOGRAPHY_HANDSHAKE" |
//                    V1 "_COMMONWARE_CRYPTOGRAPHY_SAKE"); V1: commit([1])
//   commit(time_d BE8), commit(pk_l), [V1 commit(pk_d)], commit(epk_d);
//   dialer signs summarize() (ed25519 over 0x00 || summary: namespace "")
//   [V0 commit(pk_d)]; commit(time_l BE8), commit(epk_l); listener signs
//   commit(x25519 shared secret, all-zero rejected)
//   conf_l2d = fork("confirmation_l2d").summarize(), conf_d2l likewise.
// CUPS: V1 T = T.fork("_COMMONWARE_STREAM_CUPS"), commit([1]); keys =
//   first 32 bytes of T.noise("cipher_l2d") / ("cipher_d2l"); the dialer
//   sends with d2l. Nonce = 96-bit little-endian counter per direction from
//   0, empty AAD, 16-byte tag appended. Record:
//   V0: varint_u32(n + 16) || seal(m)             (one nonce)
//   V1: seal(BE32(n)) (20 bytes) || seal(m)       (two nonces)
// Timestamps: a peer's time must lie in [lo, hi) (the caller computes
//   now - max_handshake_age .. now + synchrony_bound, saturating).
//
// API: a connection lives in NS_BYTES of arena at c (arena_alloc(NS_BYTES)).
//   ns_init(c, sv, cv, sk32, time_ms, lo, hi, esk32)   keys and versions
//   ns_dial_start(c, ns, nsn, peer32, out) -> 104      Syn into out
//   ns_dial_end(c, synack, out) -> 0 | NS_E_*          Ack (32) into out
//   ns_listen_start(c, ns, nsn, peer32, syn, out) -> 0 | NS_E_*  SynAck (136)
//   ns_listen_end(c, ack) -> 0 | NS_E_*
//   ns_frame(out, msg, n) -> framed length              varint(n) || msg
//   ns_unframe(buf, n, want) -> offset of the message, or NS_FAIL
//   ns_seal(c, pt, n, out) -> record length (out may not overlap pt)
//   ns_hdr_len(c) -> bytes of record header to read first (V0: read the
//     varint byte by byte with ns_v0_len; V1: 20)
//   ns_v1_open_hdr(c, hdr) -> body length n (without tag) or NS_FAIL
//   ns_open_body(c, body, n16, out) -> plaintext length or NS_FAIL (n16
//     counts the tag)
//   ns_open(c, rec, n, out) -> plaintext length or NS_FAIL (a whole record)
// After any failed open the connection is dead (every later call fails),
// as CUPS requires. Names ns_ / NS_.

const NS_FAIL = 18446744073709551615;
const NS_E_TIME = 1;
const NS_E_SIG = 2;
const NS_E_EPK = 3;
const NS_E_CONF = 4;
const NS_E_FRAME = 5;
const NS_E_PEER = 6;

const NS_SYN = 104;
const NS_SYNACK = 136;
const NS_ACK = 32;
const NS_MAXMSG = 4294967279;

// connection layout
const NS_TR = 0;
const NS_SV = 4160;
const NS_CV = 4168;
const NS_TIME = 4176;
const NS_LO = 4184;
const NS_HI = 4192;
const NS_SCTR = 4200;
const NS_RCTR = 4208;
const NS_DEAD = 4216;
const NS_ROLE = 4224;
const NS_SK = 4256;
const NS_PK = 4288;
const NS_PEER = 4320;
const NS_ESK = 4352;
const NS_EPK = 4384;
const NS_SKEY = 4416;
const NS_RKEY = 4448;
const NS_SUM = 4480;
const NS_CONF = 4512;
const NS_SS = 4544;
const NS_BYTES = 4608;

var ns_l_hs: [u8; 40] = "_COMMONWARE_CRYPTOGRAPHY_HANDSHAKE";
var ns_l_sake: [u8; 32] = "_COMMONWARE_CRYPTOGRAPHY_SAKE";
var ns_l_cups: [u8; 24] = "_COMMONWARE_STREAM_CUPS";
var ns_l_cl2d: [u8; 16] = "confirmation_l2d";
var ns_l_cd2l: [u8; 16] = "confirmation_d2l";
var ns_l_kl2d: [u8; 16] = "cipher_l2d";
var ns_l_kd2l: [u8; 16] = "cipher_d2l";
var ns_one: [u8; 8];
var ns_be: [u8; 8];
var ns_nonce: [u8; 16];
var ns_hdr: [u8; 32];
var ns_tmp: [u8; 4160];
var ns_sum2: [u8; 32];

fn ns_put_be64(a: u64, v: u64) -> u64 {
    let i = 0;
    while i < 8 fuel 8 {
        store8(a + i, (v >> (56 - 8 * i)) & 255);
        i = i + 1;
    }
    return 0;
}

fn ns_get_be64(a: u64) -> u64 {
    let v = 0;
    let i = 0;
    while i < 8 fuel 8 {
        v = (v << 8) | load8(a + i);
        i = i + 1;
    }
    return v;
}

fn ns_copy(d: u64, s: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 4294967296 {
        store8(d + i, load8(s + i));
        i = i + 1;
    }
    return 0;
}

// 1 when the n bytes at a and b are equal (constant time in the data).
@trusted("raw memory compare: load8 of a[0..n) and b[0..n), constant time") fn ns_eq(a: u64, b: u64, n: u64) -> u64 {
    let d = 0;
    let i = 0;
    while i < n fuel 4294967296 {
        d = d | (load8(a + i) ^ load8(b + i));
        i = i + 1;
    }
    return d == 0;
}

@total fn ns_tr(c: u64) -> u64 {
    return c + NS_TR;
}

fn ns_commit_u64(c: u64, v: u64) -> u64 {
    ns_put_be64(bufaddr(ns_be), v);
    return tr_commit(ns_tr(c), bufaddr(ns_be), 8);
}

// --- the key schedule, step by step (shared by both roles; the fixed.txt
// check drives these directly) ----------------------------------------------

// T = new(ns, sv).fork(label); V1: commit([1]).
fn ns_ks_start(c: u64, ns: u64, nsn: u64) -> u64 {
    let sv = load64(c + NS_SV);
    let t = ns_tr(c);
    tr_new(t, ns, nsn, sv);
    if sv == 1 {
        tr_fork(t, bufaddr(ns_l_sake), 29, t);
        ns_one[0] = 1;
        tr_commit(t, bufaddr(ns_one), 1);
    } else {
        tr_fork(t, bufaddr(ns_l_hs), 34, t);
    }
    return 0;
}

// The Syn part up to the signed summary (into c + NS_SUM).
fn ns_ks_syn(c: u64, td: u64, pkl: u64, pkd: u64, epkd: u64) -> u64 {
    let t = ns_tr(c);
    ns_commit_u64(c, td);
    tr_commit(t, pkl, 32);
    if load64(c + NS_SV) == 1 {
        tr_commit(t, pkd, 32);
    }
    tr_commit(t, epkd, 32);
    return tr_summarize(t, c + NS_SUM);
}

// After the Syn signature: V0 binds the dialer identity here.
fn ns_ks_syn_post(c: u64, pkd: u64) -> u64 {
    if load64(c + NS_SV) == 0 {
        tr_commit(ns_tr(c), pkd, 32);
    }
    return 0;
}

// The SynAck part up to the signed summary (into c + NS_SUM).
fn ns_ks_synack(c: u64, tl: u64, epkl: u64) -> u64 {
    ns_commit_u64(c, tl);
    tr_commit(ns_tr(c), epkl, 32);
    return tr_summarize(ns_tr(c), c + NS_SUM);
}

// commit(shared secret); conf_l2d into l2d, conf_d2l into d2l.
fn ns_ks_secret(c: u64, ss: u64, l2d: u64, d2l: u64) -> u64 {
    let t = ns_tr(c);
    let tmp = bufaddr(ns_tmp);
    tr_commit(t, ss, 32);
    tr_fork(t, bufaddr(ns_l_cl2d), 16, tmp);
    tr_summarize(tmp, l2d);
    tr_fork(t, bufaddr(ns_l_cd2l), 16, tmp);
    tr_summarize(tmp, d2l);
    return 0;
}

// The CUPS keys into kl2d and kd2l (T is forked in place for V1).
fn ns_ks_cups(c: u64, kl2d: u64, kd2l: u64) -> u64 {
    let t = ns_tr(c);
    if load64(c + NS_CV) == 1 {
        tr_fork(t, bufaddr(ns_l_cups), 23, t);
        ns_one[0] = 1;
        tr_commit(t, bufaddr(ns_one), 1);
    }
    tr_noise(t, bufaddr(ns_l_kl2d), 10, kl2d, 32);
    tr_noise(t, bufaddr(ns_l_kd2l), 10, kd2l, 32);
    return 0;
}

// --- handshake --------------------------------------------------------------

fn ns_init(c: u64, sv: u64, cv: u64, sk: u64, time: u64, lo: u64, hi: u64, esk: u64) -> u64 {
    store64(c + NS_SV, sv);
    store64(c + NS_CV, cv);
    store64(c + NS_TIME, time);
    store64(c + NS_LO, lo);
    store64(c + NS_HI, hi);
    store64(c + NS_SCTR, 0);
    store64(c + NS_RCTR, 0);
    store64(c + NS_DEAD, 1);
    ns_copy(c + NS_SK, sk, 32);
    ns_copy(c + NS_ESK, esk, 32);
    ed25519_pubkey(c + NS_SK, c + NS_PK);
    x25519_base(c + NS_EPK, c + NS_ESK);
    return 0;
}

fn ns_time_ok(c: u64, t: u64) -> u64 {
    return t >= load64(c + NS_LO) && t < load64(c + NS_HI);
}

fn ns_dial_start(c: u64, ns: u64, nsn: u64, peer: u64, out: u64) -> u64 {
    store64(c + NS_ROLE, 0);
    ns_copy(c + NS_PEER, peer, 32);
    ns_ks_start(c, ns, nsn);
    let td = load64(c + NS_TIME);
    ns_ks_syn(c, td, c + NS_PEER, c + NS_PK, c + NS_EPK);
    ns_put_be64(out, td);
    ns_copy(out + 8, c + NS_EPK, 32);
    ed25519_sign_ns(c + NS_SK, 0, 0, c + NS_SUM, 32, out + 40);
    ns_ks_syn_post(c, c + NS_PK);
    return NS_SYN;
}

fn ns_dial_end(c: u64, m: u64, out: u64) -> u64 {
    let tl = ns_get_be64(m);
    if ns_time_ok(c, tl) == 0 {
        return NS_E_TIME;
    }
    ns_ks_synack(c, tl, m + 8);
    if ed25519_verify_ns(c + NS_PEER, 0, 0, c + NS_SUM, 32, m + 40) != 0 {
        return NS_E_SIG;
    }
    if x25519(c + NS_SS, c + NS_ESK, m + 8) != 0 {
        return NS_E_EPK;
    }
    ns_ks_secret(c, c + NS_SS, bufaddr(ns_sum2), out);
    if ns_eq(bufaddr(ns_sum2), m + 104, 32) == 0 {
        return NS_E_CONF;
    }
    // dialer: receives l2d, sends d2l
    ns_ks_cups(c, c + NS_RKEY, c + NS_SKEY);
    store64(c + NS_DEAD, 0);
    return 0;
}

fn ns_listen_start(c: u64, ns: u64, nsn: u64, peer: u64, m: u64, out: u64) -> u64 {
    store64(c + NS_ROLE, 1);
    ns_copy(c + NS_PEER, peer, 32);
    let td = ns_get_be64(m);
    if ns_time_ok(c, td) == 0 {
        return NS_E_TIME;
    }
    ns_ks_start(c, ns, nsn);
    ns_ks_syn(c, td, c + NS_PK, c + NS_PEER, m + 8);
    if ed25519_verify_ns(c + NS_PEER, 0, 0, c + NS_SUM, 32, m + 40) != 0 {
        return NS_E_SIG;
    }
    ns_ks_syn_post(c, c + NS_PEER);
    let tl = load64(c + NS_TIME);
    ns_ks_synack(c, tl, c + NS_EPK);
    ns_put_be64(out, tl);
    ns_copy(out + 8, c + NS_EPK, 32);
    ed25519_sign_ns(c + NS_SK, 0, 0, c + NS_SUM, 32, out + 40);
    if x25519(c + NS_SS, c + NS_ESK, m + 8) != 0 {
        return NS_E_EPK;
    }
    ns_ks_secret(c, c + NS_SS, out + 104, c + NS_CONF);
    return 0;
}

fn ns_listen_end(c: u64, ack: u64) -> u64 {
    if ns_eq(c + NS_CONF, ack, 32) == 0 {
        return NS_E_CONF;
    }
    // listener: sends l2d, receives d2l
    ns_ks_cups(c, c + NS_SKEY, c + NS_RKEY);
    store64(c + NS_DEAD, 0);
    return 0;
}

// --- framing ------------------------------------------------------------------

fn ns_varint(out: u64, v: u64) -> u64 {
    let k = 0;
    let x = v;
    while x >= 128 fuel 10 {
        store8(out + k, (x & 127) | 128);
        x = x >> 7;
        k = k + 1;
    }
    store8(out + k, x);
    return k + 1;
}

fn ns_frame(out: u64, msg: u64, n: u64) -> u64 {
    let k = ns_varint(out, n);
    ns_copy(out + k, msg, n);
    return k + n;
}

// Canonical u32 LEB128 decoding, fed a byte at a time: ns_vstate tracks it.
var ns_vval: u64;
var ns_vshift: u64;
// 0 feed more, 1 done (value in ns_vval), 2 invalid
fn ns_vfeed(b: u64) -> u64 {
    if ns_vshift == 28 && b > 15 {
        return 2;
    }
    if ns_vshift > 0 && b == 0 {
        return 2;
    }
    ns_vval = ns_vval | ((b & 127) << ns_vshift);
    if b < 128 {
        return 1;
    }
    ns_vshift = ns_vshift + 7;
    return 0;
}
@total fn ns_vreset() -> u64 {
    ns_vval = 0;
    ns_vshift = 0;
    return 0;
}

// Offset of the message in buf[0..n] framed with length exactly want, or NS_FAIL.
fn ns_unframe(buf: u64, n: u64, want: u64) -> u64 {
    ns_vreset();
    let i = 0;
    while i < n && i < 5 fuel 5 {
        let r = ns_vfeed(load8(buf + i));
        i = i + 1;
        if r == 2 {
            return NS_FAIL;
        }
        if r == 1 {
            if ns_vval != want || n - i != want {
                return NS_FAIL;
            }
            return i;
        }
    }
    return NS_FAIL;
}

// --- records ------------------------------------------------------------------

@total fn ns_mknonce(ctr: u64) -> u64 {
    let i = 0;
    while i < 12 fuel 12 {
        ns_nonce[i] = 0;
        i = i + 1;
    }
    i = 0;
    while i < 8 fuel 8 {
        ns_nonce[i] = (ctr >> (8 * i)) & 255;
        i = i + 1;
    }
    return bufaddr(ns_nonce);
}

// seal n bytes at pt into out (ciphertext || tag) with the next send nonce.
fn ns_seal1(c: u64, pt: u64, n: u64, out: u64) -> u64 {
    let ctr = load64(c + NS_SCTR);
    store64(c + NS_SCTR, ctr + 1);
    return cp_seal(c + NS_SKEY, ns_mknonce(ctr), 0, 0, pt, n, out);
}

fn ns_open1(c: u64, ct: u64, n16: u64, out: u64) -> u64 {
    if load64(c + NS_DEAD) != 0 || n16 < 16 {
        store64(c + NS_DEAD, 1);
        return NS_FAIL;
    }
    let ctr = load64(c + NS_RCTR);
    store64(c + NS_RCTR, ctr + 1);
    let r = cp_open(c + NS_RKEY, ns_mknonce(ctr), 0, 0, ct, n16, out);
    if r == CP_FAIL {
        store64(c + NS_DEAD, 1);
        return NS_FAIL;
    }
    return r;
}

fn ns_seal(c: u64, pt: u64, n: u64, out: u64) -> u64 {
    if load64(c + NS_CV) == 0 {
        let k = ns_varint(out, n + 16);
        return k + ns_seal1(c, pt, n, out + k);
    }
    ns_put_be64(bufaddr(ns_be), n);
    ns_seal1(c, bufaddr(ns_be) + 4, 4, out);
    return 20 + ns_seal1(c, pt, n, out + 20);
}

fn ns_hdr_len(c: u64) -> u64 {
    if load64(c + NS_CV) == 0 {
        return 0;
    }
    return 20;
}

// V0's prefix: the frame length (with tag) of buf[0..n] and its varint size
// in ns_vlen; NS_FAIL when invalid or incomplete.
var ns_vlen: u64;
fn ns_v0_len(buf: u64, n: u64) -> u64 {
    ns_vreset();
    let i = 0;
    while i < n && i < 5 fuel 5 {
        let r = ns_vfeed(load8(buf + i));
        i = i + 1;
        if r == 2 {
            return NS_FAIL;
        }
        if r == 1 {
            ns_vlen = i;
            return ns_vval;
        }
    }
    return NS_FAIL;
}

fn ns_v1_open_hdr(c: u64, hdr: u64) -> u64 {
    if ns_open1(c, hdr, 20, bufaddr(ns_hdr)) == NS_FAIL {
        return NS_FAIL;
    }
    let n = (ns_hdr[0] << 24) | (ns_hdr[1] << 16) | (ns_hdr[2] << 8) | ns_hdr[3];
    return n;
}

fn ns_open_body(c: u64, body: u64, n16: u64, out: u64) -> u64 {
    return ns_open1(c, body, n16, out);
}

// A whole record in rec[0..n] (exactly one record) into out.
fn ns_open(c: u64, rec: u64, n: u64, out: u64) -> u64 {
    if load64(c + NS_CV) == 0 {
        let fl = ns_v0_len(rec, n);
        if fl == NS_FAIL || fl < 16 || n - ns_vlen != fl {
            store64(c + NS_DEAD, 1);
            return NS_FAIL;
        }
        return ns_open1(c, rec + ns_vlen, fl, out);
    }
    if n < 36 {
        store64(c + NS_DEAD, 1);
        return NS_FAIL;
    }
    let bl = ns_v1_open_hdr(c, rec);
    if bl == NS_FAIL || n - 20 != bl + 16 {
        store64(c + NS_DEAD, 1);
        return NS_FAIL;
    }
    return ns_open1(c, rec + 20, bl + 16, out);
}
@legacy;
