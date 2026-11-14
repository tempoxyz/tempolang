// commonware-p2p 2026.10.0 authenticated::lookup wire messages (the
// payloads of each CUPS record once a peer connection is up) and the
// muxer's subchannel prefix (commonware_p2p::utils::mux), as Tempo's
// consensus network uses them. Build after rt.tl. Names pp_.
// (The stream handshake under lookup uses the configured namespace with
// "_STREAM" appended.)
//
//   Message = 0x00 Data: varint_u64(channel) || varint_u32(len) || payload
//           | 0x01 Ping (no payload; each side sends one every ping_frequency
//             when idle, and rate limits received pings to two per period)
//   Tempo channels (crates/consensus/src/config.rs): 0 votes, 1
//   certificates, 2 resolver, 3 broadcaster, 4 marshal, 5 dkg. Simplex's
//   votes, certificates and resolver channels (and DKG) run on per-epoch
//   muxers: their payload is varint_u64(epoch) || the consensus message
//   (consensus/codec.tl decodes the rest).
// Varints are canonical LEB128 (commonware_codec::varint: no trailing zero
// byte, no bits past the type).
//   pp_data(out, ch, msg, n) -> length          pp_ping(out) -> 1
//   pp_decode(buf, n, max) -> 1 ok / 0 malformed; pp_kind (0 data, 1 ping),
//     pp_ch, pp_off (payload offset in buf), pp_len
//   pp_mux(buf, n) -> 1 ok; pp_sub (the subchannel), pp_off, pp_len

var pp_kind: u64;
var pp_ch: u64;
var pp_off: u64;
var pp_len: u64;
var pp_sub: u64;
var pp_pos: u64;
var pp_err: u64;

fn pp_put_varint(out: u64, v: u64) -> u64 {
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

fn pp_data(out: u64, ch: u64, msg: u64, n: u64) -> u64 {
    store8(out, 0);
    let k = 1 + pp_put_varint(out + 1, ch);
    k = k + pp_put_varint(out + k, n);
    let i = 0;
    while i < n fuel 4294967296 {
        store8(out + k + i, load8(msg + i));
        i = i + 1;
    }
    return k + n;
}

fn pp_ping(out: u64) -> u64 {
    store8(out, 1);
    return 1;
}

// Canonical varint of at most bits bits at buf[pp_pos..n]; pp_err = 1 when bad.
fn pp_varint(buf: u64, n: u64, bits: u64) -> u64 {
    pp_err = 1;
    let v = 0;
    let shift = 0;
    while pp_pos < n fuel 10 {
        let b = load8(buf + pp_pos);
        pp_pos = pp_pos + 1;
        if shift > 0 && b == 0 {
            return 0;
        }
        let room = bits - shift;
        if room < 7 && (b & 127) >= (1 << room) {
            return 0;
        }
        v = v | ((b & 127) << shift);
        if b < 128 {
            pp_err = 0;
            return v;
        }
        shift = shift + 7;
        if shift >= bits {
            return 0;
        }
    }
    return 0;
}

fn pp_decode(buf: u64, n: u64, max: u64) -> u64 {
    if n == 0 {
        return 0;
    }
    let t = load8(buf);
    if t == 1 {
        pp_kind = 1;
        return n == 1;
    }
    if t != 0 {
        return 0;
    }
    pp_kind = 0;
    pp_pos = 1;
    let ch = pp_varint(buf, n, 64);
    if pp_err != 0 {
        return 0;
    }
    let len = pp_varint(buf, n, 32);
    if pp_err != 0 || len > max || n - pp_pos != len {
        return 0;
    }
    pp_ch = ch;
    pp_off = pp_pos;
    pp_len = len;
    return 1;
}

fn pp_mux(buf: u64, n: u64) -> u64 {
    pp_pos = 0;
    let s = pp_varint(buf, n, 64);
    if pp_err != 0 {
        return 0;
    }
    pp_sub = s;
    pp_off = pp_pos;
    pp_len = n - pp_pos;
    return 1;
}
@legacy;
