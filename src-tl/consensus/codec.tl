// commonware_consensus::simplex 2026.10.0 wire codec (tl0), as Tempo uses it:
// bls12381_threshold::vrf over MinSig, sha256-sized (32-byte) digests.
//
//   UInt         LEB128, canonical: no zero continuation byte after the
//                first, no bits beyond the type (u64 views/epochs, u32 signers)
//   Round        epoch UInt, view UInt
//   Proposal     Round, parent view UInt, payload 32 bytes
//   Attestation  signer UInt(u32), vote signature 48, seed signature 48
//   Vote         tag u8 (0 Notarize, 1 Nullify, 2 Finalize), then
//                Notarize = Proposal Attestation, Nullify = Round
//                Attestation, Finalize = Proposal Attestation
//   Certificate  tag u8 (0 Notarization, 1 Nullification, 2 Finalization),
//                then Proposal (or Round for a nullification) and the
//                recovered vote signature 48, seed signature 48
// Signed messages (verify.tl): the vote signature covers
// union_unique(ns || suffix, Proposal or Round bytes) with suffix _NOTARIZE,
// _NULLIFY or _FINALIZE; the seed signature covers the Round bytes under
// ns || _SEED (ns = "TEMPO" in Tempo).
//
// cw_decode_vote / cw_decode_cert parse a whole message (trailing bytes are
// an error) into the cw_* fields below, with the message slices the
// signatures cover; they return 1 on success, 0 on any malformed input.


var cw_kind: VoteKind;
var cw_cert: u64;
var cw_epoch: u64;
var cw_view: u64;
var cw_parent: u64;
var cw_signer: u64;
// Addresses into the decoded buffer.
var cw_payload: u64;
var cw_vsig: u64;
var cw_ssig: u64;
var cw_msg: u64;
var cw_msglen: u64;
var cw_round: u64;
var cw_roundlen: u64;
var cw_zero: u64;

var cw_pos: u64;
var cw_end: u64;
var cw_err: u64;

fn cw_init() -> u64 {
    if cw_zero == 0 {
        cw_zero = arena_alloc(64);
    }
    return 0;
}

// Canonical LEB128 of at most bits (64 or 32) bits at cw_pos.
fn cw_uint(buf: u64, bits: u64) -> u64 {
    let v = 0;
    let sh = 0;
    let i = 0;
    while i < 10 fuel 10 {
        if cw_pos >= cw_end {
            cw_err = 1;
            return 0;
        }
        let b = load8(buf + cw_pos);
        cw_pos = cw_pos + 1;
        if b == 0 && i > 0 {
            cw_err = 1;
            return 0;
        }
        let rem = bits - sh;
        if rem <= 7 && (b >> rem) != 0 {
            cw_err = 1;
            return 0;
        }
        v = v | ((b & 127) << sh);
        if (b & 128) == 0 {
            return v;
        }
        sh = sh + 7;
        i = i + 1;
    }
    cw_err = 1;
    return 0;
}

fn cw_take(n: u64) -> u64 {
    let p = cw_pos;
    // n past the end, or cw_pos + n past 2^64, is a malformed message
    let x = wadd(p, n);
    if x >= p && x <= cw_end {
        cw_pos = x;
        return 1;
    }
    cw_err = 1;
    return 0;
}

fn cw_read_round(buf: u64) -> u64 {
    cw_round = buf + cw_pos;
    let p0 = cw_pos;
    cw_epoch = cw_uint(buf, 64);
    cw_view = cw_uint(buf, 64);
    cw_roundlen = cw_pos - p0;
    return 0;
}

fn cw_read_proposal(buf: u64) -> u64 {
    let p0 = cw_pos;
    cw_read_round(buf);
    cw_parent = cw_uint(buf, 64);
    cw_payload = buf + cw_pos;
    cw_take(32);
    cw_msg = buf + p0;
    cw_msglen = cw_pos - p0;
    return 0;
}

fn cw_read_sigs(buf: u64) -> u64 {
    cw_vsig = buf + cw_pos;
    cw_take(48);
    cw_ssig = buf + cw_pos;
    cw_take(48);
    return 0;
}

fn cw_begin(buf: u64, len: u64) -> u64 {
    cw_init();
    cw_pos = 0;
    cw_end = len;
    cw_err = 0;
    cw_parent = 0;
    cw_signer = 0;
    cw_payload = cw_zero;
    if len == 0 {
        cw_err = 1;
        return 0;
    }
    cw_kind = VoteKind(load8(buf));
    cw_pos = 1;
    if cw_kind > VoteKind.Finalize {
        cw_err = 1;
    }
    return 0;
}

fn cw_finish() -> u64 {
    if cw_err != 0 || cw_pos != cw_end {
        return 0;
    }
    return 1;
}

fn cw_decode_vote(buf: u64, len: u64) -> u64 {
    cw_begin(buf, len);
    cw_cert = 0;
    if cw_err != 0 {
        return 0;
    }
    if cw_kind == VoteKind.Nullify {
        cw_read_round(buf);
        cw_msg = cw_round;
        cw_msglen = cw_roundlen;
    } else {
        cw_read_proposal(buf);
    }
    cw_signer = cw_uint(buf, 32);
    cw_read_sigs(buf);
    return cw_finish();
}

// The bytes of the last cw_decode_cert'd certificate (cwv_cert keeps them
// once they verify, for cwv_known).
var cw_cbuf: u64;
var cw_clen: u64;

fn cw_decode_cert(buf: u64, len: u64) -> u64 {
    cw_cbuf = buf;
    cw_clen = len;
    cw_begin(buf, len);
    cw_cert = 1;
    if cw_err != 0 {
        return 0;
    }
    if cw_kind == VoteKind.Nullify {
        cw_read_round(buf);
        cw_msg = cw_round;
        cw_msglen = cw_roundlen;
    } else {
        cw_read_proposal(buf);
    }
    cw_read_sigs(buf);
    return cw_finish();
}

// --- encoding --------------------------------------------------------------

fn cw_put_uint(out: u64, pos: u64, v: u64) -> u64 {
    let p = pos;
    let x = v;
    while x >= 128 fuel 10 {
        store8(out + p, (x & 127) | 128);
        x = x >> 7;
        p = p + 1;
    }
    store8(out + p, x);
    return p + 1;
}

fn cw_put_bytes(out: u64, pos: u64, src: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 4096 {
        store8(out + pos + i, load8(src + i));
        i = i + 1;
    }
    return pos + n;
}

fn cw_encode_round(out: u64, pos: u64, epoch: u64, view: u64) -> u64 {
    let p = cw_put_uint(out, pos, epoch);
    return cw_put_uint(out, p, view);
}

fn cw_encode_proposal(out: u64, pos: u64, epoch: u64, view: u64, parent: u64, payload: u64) -> u64 {
    let p = cw_encode_round(out, pos, epoch, view);
    p = cw_put_uint(out, p, parent);
    return cw_put_bytes(out, p, payload, 32);
}

// Vote bytes into out; returns the length. parent/payload unused for nullify.
fn cw_encode_vote(out: u64, kind: VoteKind, epoch: u64, view: u64, parent: u64, payload: u64, signer: u64, vsig: u64, ssig: u64) -> u64 {
    store8(out, kind);
    let p = 1;
    if kind == VoteKind.Nullify {
        p = cw_encode_round(out, p, epoch, view);
    } else {
        p = cw_encode_proposal(out, p, epoch, view, parent, payload);
    }
    p = cw_put_uint(out, p, signer);
    p = cw_put_bytes(out, p, vsig, 48);
    return cw_put_bytes(out, p, ssig, 48);
}

fn cw_encode_cert(out: u64, kind: VoteKind, epoch: u64, view: u64, parent: u64, payload: u64, vsig: u64, ssig: u64) -> u64 {
    store8(out, kind);
    let p = 1;
    if kind == VoteKind.Nullify {
        p = cw_encode_round(out, p, epoch, view);
    } else {
        p = cw_encode_proposal(out, p, epoch, view, parent, payload);
    }
    p = cw_put_bytes(out, p, vsig, 48);
    return cw_put_bytes(out, p, ssig, 48);
}
@legacy;
