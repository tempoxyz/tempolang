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

// RX_SIZE / 8: the connection's words
const RX_WORDS = 321;
// The largest 3-byte frame header size, and the old frame length bound
// (rx_body_len's arithmetic overflowed, and trapped, past it).
const RX_SZMAX = 18446744073709551584;

var rx_pb: [u8; 1024];
var rx_h: [u8; 128];
var rx_sd: [u8; 32];
var rx_sig: [u8; 65];

// --- crypto calls (crypto/*.tl is not checked) -------------------------------

// An AES-256 context under key (IV zero) in x, or a new one when x is 0.
@trusted("call into crypto/aes_ctr.tl: an AES-256 context under a 32-byte key") fn rx_ax(x: u64, key: u64) -> u64 {
    if x == 0 {
        return ax_new(key, 32, 0);
    }
    return ax_init(x, key, 32, 0);
}

@trusted("call into crypto/aes_ctr.tl: one AES block, 16 bytes in and out") fn rx_ecb(x: u64, src: u64, dst: u64) -> u64 {
    return ax_ecb(x, src, dst);
}

// A keccak stream state at k, reset, or a new one when k is 0.
@trusted("call into crypto/keccak_stream.tl: a new or reset state") fn rx_kx(k: u64) -> u64 {
    if k == 0 {
        return kx_new();
    }
    kx_init(k);
    return k;
}

@trusted("call into crypto/keccak_stream.tl: absorb n caller bytes") fn rx_kxu(k: u64, a: u64, n: u64) -> u64 {
    return kx_update(k, a, n);
}

@trusted("call into crypto/keccak_stream.tl: the 32-byte digest") fn rx_kxd(k: u64, out: u64) -> u64 {
    return kx_digest(k, out);
}

@trusted("call into crypto/secp256k1_sign.tl: sign a 32-byte hash") fn rx_sign(h: u64, k: u64, out: u64) -> u64 {
    return sign_hash(h, k, out);
}

@trusted("call into crypto/secp256k1.tl: recover from ec_in into ec_out") fn rx_recover(v: u64) -> u64 {
    return ecrecover_bytes(v);
}

@trusted("arena allocation of n bytes (a connection, devp2p's frame buffers)") fn rx_alloc(n: u64) -> u64 {
    return arena_alloc(n);
}

// --- rlp.tl's writers (rlp.tl is not checked) ---------------------------------

@trusted("call into rlp.tl: the list header length for len bytes") fn rx_hdr_len(len: u64) -> u64 {
    return rlp_put_hdr_len(len);
}

@trusted("call into rlp.tl: a list header of at most 3 bytes at out") fn rx_hdr(out: u64, len: u64) -> u64 {
    return rlp_put_hdr(out, 0xc0, len);
}

@trusted("call into rlp.tl: the string src[0..n] at out, n + 2 bytes at most") fn rx_put_bytes(out: u64, src: u64, n: u64) -> u64 {
    return rlp_put_bytes(out, src, n);
}

@trusted("call into rlp.tl: the integer v at out, 9 bytes at most") fn rx_put_u64(out: u64, v: u64) -> u64 {
    return rlp_put_u64(out, v);
}

// --- the connection's fields and bytes ---------------------------------------

@pre(off < 2568) fn rx_ld(c: u64, off: u64) -> u64 {
    return mem_ld64(c, RX_WORDS, off / 8);
}

@pre(off < 2568) fn rx_st(c: u64, off: u64, v: u64) -> u64 {
    return mem_st64(c, RX_WORDS, off / 8, v);
}

// The address of byte off of connection c.
@pre(off <= 2568) fn rx_at(c: u64, off: u64) -> u64 {
    return mem_at(c, RX_SIZE, off);
}

fn rx_cp(dst: u64, src: u64, n: u64) -> u64 {
    if n > EI_MAX {
        // the old loop ran out of fuel (trapped)
        rt_fatal(70);
        return 0;
    }
    let i = 0;
    while i < n fuel 1099511627776 {
        mem_st8(dst, n, i, mem_ld8(src, n, i) & 255);
        i = i + 1;
    }
    return 0;
}

fn rx_new(priv: u64, rpub: u64) -> u64 {
    let c = rx_alloc(RX_SIZE);
    let i = 0;
    while i < RX_AUTH fuel RX_AUTH {
        mem_st8(c, RX_SIZE, i, 0);
        i = i + 1;
    }
    rx_cp(rx_at(c, RX_PRIV), priv, 32);
    ei_pub(rx_at(c, RX_PRIV), rx_at(c, RX_PUB));
    if rpub != 0 {
        rx_cp(rx_at(c, RX_RPUB), rpub, 64);
    }
    return c;
}

fn rx_set_eph(c: u64, eph: u64, nonce: u64) -> u64 {
    rx_cp(rx_at(c, RX_EPRIV), eph, 32);
    ei_pub(rx_at(c, RX_EPRIV), rx_at(c, RX_EPUB));
    rx_cp(rx_at(c, RX_NONCE), nonce, 32);
    return 0;
}

// rx_sd = static-shared-secret ^ nonce (the 32 bytes the auth signature
// signs); 0 when the remote key is bad.
fn rx_sigmsg(c: u64, nonce: u64) -> u64 {
    if ei_ecdh(rx_at(c, RX_PRIV), rx_at(c, RX_RPUB), bufaddr(rx_sd)) == 0 {
        return 0;
    }
    let i = 0;
    while i < 32 fuel 32 {
        rx_sd[i] = rx_sd[i] ^ mem_ld8(nonce, 32, i);
        i = i + 1;
    }
    return 1;
}

// Write the 2-byte size prefix and the ECIES body of plain[0..n] to the
// remote static key at pkt; returns the packet's length.
fn rx_wrap(c: u64, plain: u64, n: u64, rnd: u64, pkt: u64) -> u64 {
    if n > EI_MAX {
        // ei_encrypt's copy loop ran out of fuel (trapped)
        rt_fatal(70);
        return 0;
    }
    let sz = n + EI_OVER;
    let pn = sz + 2;
    mem_st8(pkt, pn, 0, (sz >> 8) & 255);
    mem_st8(pkt, pn, 1, sz & 255);
    if ei_encrypt(rx_at(c, RX_RPUB), plain, n, pkt, 2, rnd, mem_at(pkt, pn, 2)) == 0 {
        return 0;
    }
    return pn;
}

// The handshake body in rx_pb: an RLP list of the ln payload bytes at
// rx_pb[3..3 + ln] then pad bytes from rnd + 48, ECIES-wrapped into the
// packet at c + at; returns the packet's length.
fn rx_hs_end(c: u64, ln: u64, rnd: u64, pad: u64, at: u64) -> u64 {
    let b = bufaddr(rx_pb);
    let h = rx_hdr_len(ln);
    if h > 3 || ln > RX_PKT - 3 || pad > RX_PKT - 3 - ln {
        // past rx_pb (the old code wrote past its 1024 bytes)
        rt_fatal(70);
        return 0;
    }
    let off = 3 - h;
    rx_hdr(mem_at(b, RX_PKT, off), ln);
    rx_cp(mem_at(b, RX_PKT, 3 + ln), mem_at(rnd, 48, 48), pad);
    if at != RX_AUTH && at != RX_ACK {
        rt_fatal(70);
        return 0;
    }
    return rx_wrap(c, mem_at(b, RX_PKT, off), ln + h + pad, rnd, rx_at(c, at));
}

fn rx_auth(c: u64, rnd: u64, pad: u64) -> u64 {
    rx_st(c, RX_INIT, 1);
    if rx_sigmsg(c, rx_at(c, RX_NONCE)) == 0 {
        return 0;
    }
    if rx_sign(bufaddr(rx_sd), rx_at(c, RX_EPRIV), bufaddr(rx_sig)) != 0 {
        return 0;
    }
    let b = bufaddr(rx_pb);
    let p = 3;
    let w = 0;
    w = rx_put_bytes(mem_at(b, RX_PKT, p), bufaddr(rx_sig), 65);
    if w > RX_PKT {
        rt_fatal(70);
        return 0;
    }
    w = p + w;
    if w > RX_PKT {
        rt_fatal(70);
        return 0;
    }
    p = w;
    w = rx_put_bytes(mem_at(b, RX_PKT, p), rx_at(c, RX_PUB), 64);
    if w > RX_PKT {
        rt_fatal(70);
        return 0;
    }
    w = p + w;
    if w > RX_PKT {
        rt_fatal(70);
        return 0;
    }
    p = w;
    w = rx_put_bytes(mem_at(b, RX_PKT, p), rx_at(c, RX_NONCE), 32);
    if w > RX_PKT {
        rt_fatal(70);
        return 0;
    }
    w = p + w;
    if w > RX_PKT {
        rt_fatal(70);
        return 0;
    }
    p = w;
    w = rx_put_u64(mem_at(b, RX_PKT, p), 4);
    if w > RX_PKT {
        rt_fatal(70);
        return 0;
    }
    w = p + w;
    if w > RX_PKT {
        rt_fatal(70);
        return 0;
    }
    p = w;
    let n = rx_hs_end(c, p - 3, rnd, pad, RX_AUTH);
    rx_st(c, RX_AUTHN, n);
    return n;
}

fn rx_ack(c: u64, rnd: u64, pad: u64) -> u64 {
    let b = bufaddr(rx_pb);
    let p = 3;
    let w = 0;
    w = rx_put_bytes(mem_at(b, RX_PKT, p), rx_at(c, RX_EPUB), 64);
    if w > RX_PKT {
        rt_fatal(70);
        return 0;
    }
    w = p + w;
    if w > RX_PKT {
        rt_fatal(70);
        return 0;
    }
    p = w;
    w = rx_put_bytes(mem_at(b, RX_PKT, p), rx_at(c, RX_NONCE), 32);
    if w > RX_PKT {
        rt_fatal(70);
        return 0;
    }
    w = p + w;
    if w > RX_PKT {
        rt_fatal(70);
        return 0;
    }
    p = w;
    w = rx_put_u64(mem_at(b, RX_PKT, p), 4);
    if w > RX_PKT {
        rt_fatal(70);
        return 0;
    }
    w = p + w;
    if w > RX_PKT {
        rt_fatal(70);
        return 0;
    }
    p = w;
    let n = rx_hs_end(c, p - 3, rnd, pad, RX_ACK);
    rx_st(c, RX_ACKN, n);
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
    let sz = (mem_ld8(pkt, n, 0) << 8) | mem_ld8(pkt, n, 1);
    if sz + 2 != n {
        return U64_ALL;
    }
    return ei_decrypt(rx_at(c, RX_PRIV), mem_at(pkt, n, 2), sz, pkt, 2, bufaddr(rx_pb));
}

// rlp_list over the m plaintext bytes in rx_pb (m from rx_unwrap: at most
// RX_PKT).
fn rx_list(m: u64) -> u64 {
    if m > RX_PKT {
        rt_fatal(70);
        return 0;
    }
    let b = bufaddr(rx_pb);
    return rlp_list(b, mem_at(b, RX_PKT, m));
}

fn rx_read_ack(c: u64, pkt: u64, n: u64) -> u64 {
    let m = rx_unwrap(c, pkt, n);
    if m == U64_ALL {
        return RX_E_ECIES;
    }
    if n > RX_PKT {
        rt_fatal(70);
        return 0;
    }
    rx_cp(rx_at(c, RX_ACK), pkt, n);
    rx_st(c, RX_ACKN, n);
    if rx_list(m) != 0 {
        return RX_E_RLP;
    }
    let q = rd_off;
    let e = rd_end;
    if rlp_fixed(q, e, 64) != 0 {
        return RX_E_RLP;
    }
    rx_cp(rx_at(c, RX_REPUB), rd_off, 64);
    q = rd_end;
    if rlp_fixed(q, e, 32) != 0 {
        return RX_E_RLP;
    }
    rx_cp(rx_at(c, RX_RNONCE), rd_off, 32);
    return rx_derive(c);
}

fn rx_read_auth(c: u64, pkt: u64, n: u64) -> u64 {
    rx_st(c, RX_INIT, 0);
    let m = rx_unwrap(c, pkt, n);
    if m == U64_ALL {
        return RX_E_ECIES;
    }
    if n > RX_PKT {
        rt_fatal(70);
        return 0;
    }
    rx_cp(rx_at(c, RX_AUTH), pkt, n);
    rx_st(c, RX_AUTHN, n);
    if rx_list(m) != 0 {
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
    rx_cp(rx_at(c, RX_RPUB), rd_off, 64);
    q = rd_end;
    if rlp_fixed(q, e, 32) != 0 {
        return RX_E_RLP;
    }
    rx_cp(rx_at(c, RX_RNONCE), rd_off, 32);
    if rx_sigmsg(c, rx_at(c, RX_RNONCE)) == 0 {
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
    if rx_sig[64] > 1 || rx_recover(rx_sig[64]) == 0 {
        return RX_E_SIG;
    }
    i = 0;
    while i < 64 fuel 64 {
        mem_st8(c, RX_SIZE, RX_REPUB + i, ec_out[i]);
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
    k = rx_kx(k);
    let i = 0;
    while i < 32 fuel 32 {
        rx_sd[i] = mem_ld8(c, RX_SIZE, RX_MACS + i) ^ mem_ld8(nonce, 32, i);
        i = i + 1;
    }
    rx_kxu(k, bufaddr(rx_sd), 32);
    rx_kxu(k, pkt, n);
    return k;
}

fn rx_derive(c: u64) -> u64 {
    let h = bufaddr(rx_h);
    if ei_ecdh(rx_at(c, RX_EPRIV), rx_at(c, RX_REPUB), h) == 0 {
        return RX_E_KEY;
    }
    // h = ephemeral-key || keccak(recipient-nonce || initiator-nonce)
    let rn = rx_at(c, RX_RNONCE);
    let inn = rx_at(c, RX_NONCE);
    if rx_ld(c, RX_INIT) == 0 {
        rn = rx_at(c, RX_NONCE);
        inn = rx_at(c, RX_RNONCE);
    }
    rx_cp(mem_at(h, 128, 64), rn, 32);
    rx_cp(mem_at(h, 128, 96), inn, 32);
    keccak256(mem_at(h, 128, 64), 64, mem_at(h, 128, 32));
    rx_kh(64, mem_at(h, 128, 32));        // shared-secret
    rx_kh(64, rx_at(c, RX_AESS));         // aes-secret
    rx_cp(mem_at(h, 128, 32), rx_at(c, RX_AESS), 32);
    rx_kh(64, rx_at(c, RX_MACS));         // mac-secret
    rx_st(c, RX_ENC, rx_ax(rx_ld(c, RX_ENC), rx_at(c, RX_AESS)));
    rx_st(c, RX_DEC, rx_ax(rx_ld(c, RX_DEC), rx_at(c, RX_AESS)));
    rx_st(c, RX_MACC, rx_ax(rx_ld(c, RX_MACC), rx_at(c, RX_MACS)));
    let a = rx_macinit(c, rx_ld(c, RX_EMAC), rn, rx_at(c, RX_AUTH), rx_ld(c, RX_AUTHN));
    let k = rx_macinit(c, rx_ld(c, RX_IMAC), inn, rx_at(c, RX_ACK), rx_ld(c, RX_ACKN));
    if rx_ld(c, RX_INIT) == 1 {
        rx_st(c, RX_EMAC, a);
        rx_st(c, RX_IMAC, k);
    } else {
        rx_st(c, RX_EMAC, k);
        rx_st(c, RX_IMAC, a);
    }
    return 0;
}

// ---- frames ----

var rx_seed: [u8; 32];
var rx_dg: [u8; 32];

// header-mac: update the state with aes(mac, digest[:16]) ^ header-ct;
// the new digest's first 16 bytes land in rx_dg.
fn rx_mac_hdr(c: u64, k: u64, ct: u64) -> u64 {
    rx_kxd(k, bufaddr(rx_dg));
    rx_ecb(rx_ld(c, RX_MACC), bufaddr(rx_dg), bufaddr(rx_seed));
    let i = 0;
    while i < 16 fuel 16 {
        rx_seed[i] = rx_seed[i] ^ mem_ld8(ct, 16, i);
        i = i + 1;
    }
    rx_kxu(k, bufaddr(rx_seed), 16);
    rx_kxd(k, bufaddr(rx_dg));
    return 0;
}

// frame-mac over the body ciphertext ct[0..n]; result in rx_dg[0..16].
fn rx_mac_body(c: u64, k: u64, ct: u64, n: u64) -> u64 {
    rx_kxu(k, ct, n);
    rx_kxd(k, bufaddr(rx_dg));
    rx_ecb(rx_ld(c, RX_MACC), bufaddr(rx_dg), bufaddr(rx_seed));
    let i = 0;
    while i < 16 fuel 16 {
        rx_seed[i] = rx_seed[i] ^ rx_dg[i];
        i = i + 1;
    }
    rx_kxu(k, bufaddr(rx_seed), 16);
    rx_kxd(k, bufaddr(rx_dg));
    return 0;
}

fn rx_body_len(size: u64) -> u64 {
    if size > RX_SZMAX {
        // the old arithmetic overflowed (trapped)
        rt_fatal(70);
        return 0;
    }
    return ((size + 15) / 16) * 16 + 16;
}

fn rx_seal(c: u64, data: u64, n: u64, out: u64) -> u64 {
    if n > EI_MAX {
        // the old body copy ran out of fuel (trapped)
        rt_fatal(70);
        return 0;
    }
    let pn = ((n + 15) / 16) * 16;
    let on = 32 + pn + 16;
    // header: frame-size (24-bit), [0, 0] as c2 80 80, zero padding
    let i = 0;
    while i < 16 fuel 16 {
        mem_st8(out, on, i, 0);
        i = i + 1;
    }
    mem_st8(out, on, 0, (n >> 16) & 255);
    mem_st8(out, on, 1, (n >> 8) & 255);
    mem_st8(out, on, 2, n & 255);
    mem_st8(out, on, 3, 0xc2);
    mem_st8(out, on, 4, 0x80);
    mem_st8(out, on, 5, 0x80);
    let enc = rx_ld(c, RX_ENC);
    let k = rx_ld(c, RX_EMAC);
    ei_ctr(enc, out, 16);
    rx_mac_hdr(c, k, out);
    rx_cp(mem_at(out, on, 16), bufaddr(rx_dg), 16);
    let body = mem_at(out, on, 32);
    rx_cp(body, data, n);
    i = 0;
    while i < 16 fuel 16 {
        let j = n + i;
        if j < pn {
            mem_st8(body, pn, j, 0);
        }
        i = i + 1;
    }
    ei_ctr(enc, body, pn);
    rx_mac_body(c, k, body, pn);
    let tp = 32 + pn;
    if tp > on {
        rt_fatal(70);
        return 0;
    }
    rx_cp(mem_at(out, on, tp), bufaddr(rx_dg), 16);
    return on;
}

fn rx_open_hdr(c: u64, in: u64) -> u64 {
    let k = rx_ld(c, RX_IMAC);
    rx_mac_hdr(c, k, in);
    let d = 0;
    let i = 0;
    while i < 16 fuel 16 {
        d = d | (rx_dg[i] ^ mem_ld8(in, 32, 16 + i));
        i = i + 1;
    }
    if d != 0 {
        return U64_ALL;
    }
    ei_ctr(rx_ld(c, RX_DEC), in, 16);
    return ((mem_ld8(in, 32, 0) & 255) << 16) | ((mem_ld8(in, 32, 1) & 255) << 8) | mem_ld8(in, 32, 2);
}

fn rx_open_body(c: u64, in: u64, size: u64) -> u64 {
    if size > RX_SZMAX {
        // the old arithmetic overflowed (trapped)
        rt_fatal(70);
        return 0;
    }
    let pn = ((size + 15) / 16) * 16;
    let e = pn + 16;
    rx_mac_body(c, rx_ld(c, RX_IMAC), in, pn);
    if pn > e {
        rt_fatal(70);
        return 0;
    }
    let t = mem_at(in, e, pn);
    let d = 0;
    let i = 0;
    while i < 16 fuel 16 {
        d = d | (rx_dg[i] ^ mem_ld8(t, 16, i));
        i = i + 1;
    }
    if d != 0 {
        return U64_ALL;
    }
    ei_ctr(rx_ld(c, RX_DEC), in, pn);
    return 0;
}
