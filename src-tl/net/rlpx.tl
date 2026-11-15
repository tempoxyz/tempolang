// RLPx (devp2p rlpx.md, EIP-8): the auth / auth-ack handshake, the session
// secrets and the frame codec. Both roles: the initiator is what a tl node
// uses to dial a reth-based tempo node; the recipient side reads auth and
// writes ack (the EIP-8 vectors and loopback tests).
//
// Build: rt.tl crypto/sha256.tl crypto/hmac_sha256.tl crypto/aes.tl
// crypto/aes_ctr.tl crypto/keccak.tl crypto/keccak_f.tl
// crypto/keccak_stream.tl crypto/secp256k1.tl crypto/secp256k1_sign.tl
// rlp.tl net/ecies.tl net/rlpx.tl.
//
// A connection is an arena block of RX_SIZE bytes (rx_new; a block whose
// RX_ENC..RX_IMAC context pointers are kept reuses them when it derives
// again, net/dpeers.tl's slots): the keys and
// nonces at the RX_* offsets, the handshake packets, then the session: two
// AES-256-CTR streams under aes-secret (egress, ingress, IV zero), AES-256
// under mac-secret for the MAC updates and the two running keccak MACs.
//   rx_new(priv32, remote_pub64 or 0) -> c
//   rx_set_eph(c, eph32, nonce32)      the ephemeral key and nonce (random
//                                      in a client, fixed in tests)
//   rx_auth(c, rnd, pad) -> length     initiator: the auth packet at
//       c + RX_AUTH (rnd: 48 ECIES bytes then pad bytes of padding)
//   rx_read_ack(c, pkt, n) -> 0 | RX_E_*   initiator: takes ack, derives
//   rx_read_auth(c, pkt, n) -> 0 | RX_E_*  recipient: takes auth
//   rx_ack(c, rnd, pad) -> length      recipient: the ack packet at
//       c + RX_ACK, and derives
//   rx_seal(c, data, n, out) -> length  one frame of frame-data
//       (msg-id || msg-data): header, header-mac, body, frame-mac
//   rx_open_hdr(c, in32) -> frame-size | U64_ALL (bad MAC or header)
//   rx_body_len(size) -> bytes that follow the 32-byte header (padded
//       size + 16)
//   rx_open_body(c, in, size) -> 0 | U64_ALL   checks the frame MAC and
//       decrypts in place (frame-data at in[0..size])

const RX_E_ECIES = 1;
const RX_E_RLP = 2;
const RX_E_SIG = 3;
const RX_E_KEY = 4;

const RX_PRIV = 0;       // 32 static private key
const RX_PUB = 32;       // 64 static public key
const RX_RPUB = 96;      // 64 remote static public key
const RX_EPRIV = 160;    // 32 ephemeral private key
const RX_EPUB = 192;     // 64
const RX_NONCE = 256;    // 32 our nonce
const RX_REPUB = 288;    // 64 remote ephemeral public key
const RX_RNONCE = 352;   // 32 remote nonce
const RX_AESS = 384;     // 32 aes-secret
const RX_MACS = 416;     // 32 mac-secret
const RX_ENC = 448;      // u64 egress AES-CTR context
const RX_DEC = 456;      // u64 ingress AES-CTR context
const RX_MACC = 464;     // u64 AES context under mac-secret
const RX_EMAC = 472;     // u64 egress keccak
const RX_IMAC = 480;     // u64 ingress keccak
const RX_INIT = 488;     // u64 1 initiator, 0 recipient
const RX_AUTHN = 496;    // u64 auth packet length
const RX_ACKN = 504;     // u64 ack packet length
const RX_SNAPPY = 512;   // u64 messages after Hello are snappy-compressed
const RX_AUTH = 520;     // auth packet (at most RX_PKT bytes)
const RX_ACK = 1544;     // ack packet
const RX_PKT = 1024;
const RX_SIZE = 2568;

var rx_pb: [u8; 1024];
var rx_h: [u8; 128];
var rx_sd: [u8; 32];
var rx_sig: [u8; 65];

fn rx_cp(dst: u64, src: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 1099511627776 {
        store8(dst + i, load8(src + i));
        i = i + 1;
    }
    return 0;
}

fn rx_new(priv: u64, rpub: u64) -> u64 {
    let c = arena_alloc(RX_SIZE);
    let i = 0;
    while i < RX_AUTH fuel RX_AUTH {
        store8(c + i, 0);
        i = i + 1;
    }
    rx_cp(c + RX_PRIV, priv, 32);
    ei_pub(c + RX_PRIV, c + RX_PUB);
    if rpub != 0 {
        rx_cp(c + RX_RPUB, rpub, 64);
    }
    return c;
}

fn rx_set_eph(c: u64, eph: u64, nonce: u64) -> u64 {
    rx_cp(c + RX_EPRIV, eph, 32);
    ei_pub(c + RX_EPRIV, c + RX_EPUB);
    rx_cp(c + RX_NONCE, nonce, 32);
    return 0;
}

// rx_sd = static-shared-secret ^ nonce (the 32 bytes the auth signature
// signs); 0 when the remote key is bad.
fn rx_sigmsg(c: u64, nonce: u64) -> u64 {
    if ei_ecdh(c + RX_PRIV, c + RX_RPUB, bufaddr(rx_sd)) == 0 {
        return 0;
    }
    let i = 0;
    while i < 32 fuel 32 {
        rx_sd[i] = rx_sd[i] ^ load8(nonce + i);
        i = i + 1;
    }
    return 1;
}

// Write the 2-byte size prefix and the ECIES body of plain[0..n] to the
// remote static key at pkt; returns the packet's length.
fn rx_wrap(c: u64, plain: u64, n: u64, rnd: u64, pkt: u64) -> u64 {
    let sz = n + EI_OVER;
    store8(pkt, sz >> 8);
    store8(pkt + 1, sz & 255);
    if ei_encrypt(c + RX_RPUB, plain, n, pkt, 2, rnd, pkt + 2) == 0 {
        return 0;
    }
    return sz + 2;
}

fn rx_auth(c: u64, rnd: u64, pad: u64) -> u64 {
    store64(c + RX_INIT, 1);
    if rx_sigmsg(c, c + RX_NONCE) == 0 {
        return 0;
    }
    if sign_hash(bufaddr(rx_sd), c + RX_EPRIV, bufaddr(rx_sig)) != 0 {
        return 0;
    }
    let b = bufaddr(rx_pb);
    let p = b + 3;
    p = p + rlp_put_bytes(p, bufaddr(rx_sig), 65);
    p = p + rlp_put_bytes(p, c + RX_PUB, 64);
    p = p + rlp_put_bytes(p, c + RX_NONCE, 32);
    p = p + rlp_put_u64(p, 4);
    let ln = p - b - 3;
    let h = rlp_put_hdr_len(ln);
    let off = 3 - h;
    rlp_put_hdr(b + off, 0xc0, ln);
    rx_cp(p, rnd + 48, pad);
    let n = rx_wrap(c, b + off, ln + h + pad, rnd, c + RX_AUTH);
    store64(c + RX_AUTHN, n);
    return n;
}

fn rx_ack(c: u64, rnd: u64, pad: u64) -> u64 {
    let b = bufaddr(rx_pb);
    let p = b + 3;
    p = p + rlp_put_bytes(p, c + RX_EPUB, 64);
    p = p + rlp_put_bytes(p, c + RX_NONCE, 32);
    p = p + rlp_put_u64(p, 4);
    let ln = p - b - 3;
    let h = rlp_put_hdr_len(ln);
    let off = 3 - h;
    rlp_put_hdr(b + off, 0xc0, ln);
    rx_cp(p, rnd + 48, pad);
    let n = rx_wrap(c, b + off, ln + h + pad, rnd, c + RX_ACK);
    store64(c + RX_ACKN, n);
    if n == 0 {
        return 0;
    }
    rx_derive(c);
    return n;
}

// Decrypt a handshake packet (size prefix and ECIES body) into rx_pb;
// returns the plaintext length or U64_ALL.
fn rx_unwrap(c: u64, pkt: u64, n: u64) -> u64 {
    if n < 2 + EI_OVER || n > RX_PKT {
        return U64_ALL;
    }
    let sz = (load8(pkt) << 8) | load8(pkt + 1);
    if sz + 2 != n {
        return U64_ALL;
    }
    return ei_decrypt(c + RX_PRIV, pkt + 2, sz, pkt, 2, bufaddr(rx_pb));
}

fn rx_read_ack(c: u64, pkt: u64, n: u64) -> u64 {
    let m = rx_unwrap(c, pkt, n);
    if m == U64_ALL {
        return RX_E_ECIES;
    }
    rx_cp(c + RX_ACK, pkt, n);
    store64(c + RX_ACKN, n);
    let b = bufaddr(rx_pb);
    if rlp_list(b, b + m) != 0 {
        return RX_E_RLP;
    }
    let q = rd_off;
    let e = rd_end;
    if rlp_fixed(q, e, 64) != 0 {
        return RX_E_RLP;
    }
    rx_cp(c + RX_REPUB, rd_off, 64);
    q = rd_end;
    if rlp_fixed(q, e, 32) != 0 {
        return RX_E_RLP;
    }
    rx_cp(c + RX_RNONCE, rd_off, 32);
    return rx_derive(c);
}

fn rx_read_auth(c: u64, pkt: u64, n: u64) -> u64 {
    store64(c + RX_INIT, 0);
    let m = rx_unwrap(c, pkt, n);
    if m == U64_ALL {
        return RX_E_ECIES;
    }
    rx_cp(c + RX_AUTH, pkt, n);
    store64(c + RX_AUTHN, n);
    let b = bufaddr(rx_pb);
    if rlp_list(b, b + m) != 0 {
        return RX_E_RLP;
    }
    let q = rd_off;
    let e = rd_end;
    if rlp_fixed(q, e, 65) != 0 {
        return RX_E_RLP;
    }
    rx_cp(bufaddr(rx_sig), rd_off, 65);
    q = rd_end;
    if rlp_fixed(q, e, 64) != 0 {
        return RX_E_RLP;
    }
    rx_cp(c + RX_RPUB, rd_off, 64);
    q = rd_end;
    if rlp_fixed(q, e, 32) != 0 {
        return RX_E_RLP;
    }
    rx_cp(c + RX_RNONCE, rd_off, 32);
    if rx_sigmsg(c, c + RX_RNONCE) == 0 {
        return RX_E_KEY;
    }
    // recover the initiator's ephemeral key from the signature
    let i = 0;
    while i < 32 fuel 32 {
        ec_in[i] = rx_sd[i];
        i = i + 1;
    }
    i = 0;
    while i < 64 fuel 64 {
        ec_in[32 + i] = rx_sig[i];
        i = i + 1;
    }
    if rx_sig[64] > 1 || ecrecover_bytes(rx_sig[64]) == 0 {
        return RX_E_SIG;
    }
    i = 0;
    while i < 64 fuel 64 {
        store8(c + RX_REPUB + i, ec_out[i]);
        i = i + 1;
    }
    return 0;
}

// keccak256 of rx_h[0..n] into dst.
@total fn rx_kh(n: u64, dst: u64) -> u64 {
    keccak256(bufaddr(rx_h), n, dst);
    return 0;
}

// A MAC state: keccak.init((mac-secret ^ nonce) || pkt), in the state at
// k (0: a new one).
fn rx_macinit(c: u64, k: u64, nonce: u64, pkt: u64, n: u64) -> u64 {
    if k == 0 {
        k = kx_new();
    } else {
        kx_init(k);
    }
    let i = 0;
    while i < 32 fuel 32 {
        rx_sd[i] = load8(c + RX_MACS + i) ^ load8(nonce + i);
        i = i + 1;
    }
    kx_update(k, bufaddr(rx_sd), 32);
    kx_update(k, pkt, n);
    return k;
}

// An AES-256 context under key (IV zero) in x, or a new one when x is 0.
fn rx_ax(x: u64, key: u64) -> u64 {
    if x == 0 {
        return ax_new(key, 32, 0);
    }
    return ax_init(x, key, 32, 0);
}

fn rx_derive(c: u64) -> u64 {
    let h = bufaddr(rx_h);
    if ei_ecdh(c + RX_EPRIV, c + RX_REPUB, h) == 0 {
        return RX_E_KEY;
    }
    // h = ephemeral-key || keccak(recipient-nonce || initiator-nonce)
    let rn = c + RX_RNONCE;
    let inn = c + RX_NONCE;
    if load64(c + RX_INIT) == 0 {
        rn = c + RX_NONCE;
        inn = c + RX_RNONCE;
    }
    rx_cp(h + 64, rn, 32);
    rx_cp(h + 96, inn, 32);
    keccak256(h + 64, 64, h + 32);
    rx_kh(64, h + 32);             // shared-secret
    rx_kh(64, c + RX_AESS);        // aes-secret
    rx_cp(h + 32, c + RX_AESS, 32);
    rx_kh(64, c + RX_MACS);        // mac-secret
    store64(c + RX_ENC, rx_ax(load64(c + RX_ENC), c + RX_AESS));
    store64(c + RX_DEC, rx_ax(load64(c + RX_DEC), c + RX_AESS));
    store64(c + RX_MACC, rx_ax(load64(c + RX_MACC), c + RX_MACS));
    let a = rx_macinit(c, load64(c + RX_EMAC), rn, c + RX_AUTH, load64(c + RX_AUTHN));
    let k = rx_macinit(c, load64(c + RX_IMAC), inn, c + RX_ACK, load64(c + RX_ACKN));
    if load64(c + RX_INIT) == 1 {
        store64(c + RX_EMAC, a);
        store64(c + RX_IMAC, k);
    } else {
        store64(c + RX_EMAC, k);
        store64(c + RX_IMAC, a);
    }
    return 0;
}

// ---- frames ----

var rx_seed: [u8; 32];
var rx_dg: [u8; 32];

// header-mac: update the state with aes(mac, digest[:16]) ^ header-ct;
// the new digest's first 16 bytes land in rx_dg.
fn rx_mac_hdr(c: u64, k: u64, ct: u64) -> u64 {
    kx_digest(k, bufaddr(rx_dg));
    ax_ecb(load64(c + RX_MACC), bufaddr(rx_dg), bufaddr(rx_seed));
    let i = 0;
    while i < 16 fuel 16 {
        rx_seed[i] = rx_seed[i] ^ load8(ct + i);
        i = i + 1;
    }
    kx_update(k, bufaddr(rx_seed), 16);
    kx_digest(k, bufaddr(rx_dg));
    return 0;
}

// frame-mac over the body ciphertext ct[0..n]; result in rx_dg[0..16].
fn rx_mac_body(c: u64, k: u64, ct: u64, n: u64) -> u64 {
    kx_update(k, ct, n);
    kx_digest(k, bufaddr(rx_dg));
    ax_ecb(load64(c + RX_MACC), bufaddr(rx_dg), bufaddr(rx_seed));
    let i = 0;
    while i < 16 fuel 16 {
        rx_seed[i] = rx_seed[i] ^ rx_dg[i];
        i = i + 1;
    }
    kx_update(k, bufaddr(rx_seed), 16);
    kx_digest(k, bufaddr(rx_dg));
    return 0;
}

fn rx_body_len(size: u64) -> u64 {
    return ((size + 15) / 16) * 16 + 16;
}

fn rx_seal(c: u64, data: u64, n: u64, out: u64) -> u64 {
    // header: frame-size (24-bit), [0, 0] as c2 80 80, zero padding
    let i = 0;
    while i < 16 fuel 16 {
        store8(out + i, 0);
        i = i + 1;
    }
    store8(out, (n >> 16) & 255);
    store8(out + 1, (n >> 8) & 255);
    store8(out + 2, n & 255);
    store8(out + 3, 0xc2);
    store8(out + 4, 0x80);
    store8(out + 5, 0x80);
    let enc = load64(c + RX_ENC);
    let k = load64(c + RX_EMAC);
    ax_ctr(enc, out, 16);
    rx_mac_hdr(c, k, out);
    rx_cp(out + 16, bufaddr(rx_dg), 16);
    let pn = ((n + 15) / 16) * 16;
    rx_cp(out + 32, data, n);
    i = n;
    while i < pn fuel 16 {
        store8(out + 32 + i, 0);
        i = i + 1;
    }
    ax_ctr(enc, out + 32, pn);
    rx_mac_body(c, k, out + 32, pn);
    rx_cp(out + 32 + pn, bufaddr(rx_dg), 16);
    return 32 + pn + 16;
}

fn rx_open_hdr(c: u64, in: u64) -> u64 {
    let k = load64(c + RX_IMAC);
    rx_mac_hdr(c, k, in);
    let d = 0;
    let i = 0;
    while i < 16 fuel 16 {
        d = d | (rx_dg[i] ^ load8(in + 16 + i));
        i = i + 1;
    }
    if d != 0 {
        return U64_ALL;
    }
    ax_ctr(load64(c + RX_DEC), in, 16);
    return (load8(in) << 16) | (load8(in + 1) << 8) | load8(in + 2);
}

fn rx_open_body(c: u64, in: u64, size: u64) -> u64 {
    let pn = ((size + 15) / 16) * 16;
    rx_mac_body(c, load64(c + RX_IMAC), in, pn);
    let d = 0;
    let i = 0;
    while i < 16 fuel 16 {
        d = d | (rx_dg[i] ^ load8(in + pn + i));
        i = i + 1;
    }
    if d != 0 {
        return U64_ALL;
    }
    ax_ctr(load64(c + RX_DEC), in, pn);
    return 0;
}
@legacy;
