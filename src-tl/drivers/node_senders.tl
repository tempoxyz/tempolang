// Sender recovery worker for the replay (scripts/node-replay/run.sh with
// SENDERS=<n>): n of these run beside the follower, each on every n-th
// "R <raw block hex>" line of the stream, and print for each one
//
//   N <hints hex> <raw block hex>
//
// hints: per tx, a status byte (0: recovered, 1: recover_sender failed or
// gave unavailable here) and the 20-byte sender recover_sender gave (zero
// unless the status is 0). drivers/node_follow.tl takes a block's senders
// from its N line instead of recovering them (import.tl imp_hint) and
// recovers every tx whose status is not 0 itself. A block that does not
// decode, or has no txs or more than MAX_TX, passes through as its R line;
// so do all other lines. Built from the follower's codec and crypto (rt,
// hex, crypto, rlp, node/rlp, codec, tempo, sig, vectors, sighash, authhash)
// by scripts/node-replay/run.sh.

// A decoded block's txs: its field 1 (import.tl B_TXS).
const SW_TXS = 1;

var hints: u64;
var w_eof: u64;

// inb[ip..] up to its newline (or to EOF): returns the line's end, or
// in_len + 1 at EOF with nothing left. Consumed input is compacted away so
// a stream of any length fits in inb.
fn w_line() -> u64 {
    let e = ip;
    while 1 fuel 1000000000 {
        while e < in_len fuel IN_CAP {
            if inb[e] == '\n' {
                return e;
            }
            e = e + 1;
        }
        if w_eof == 1 {
            if ip < in_len {
                return in_len;
            }
            return in_len + 1;
        }
        if ip > 0 {
            let n = in_len - ip;
            let i = 0;
            while i < n fuel IN_CAP {
                inb[i] = inb[ip + i];
                i = i + 1;
            }
            e = e - ip;
            in_len = n;
            ip = 0;
        }
        if in_len == IN_CAP {
            exit(3);
        }
        let r = read(0, inb, in_len, IN_CAP - in_len);
        if r == 0 || r > IN_CAP {
            w_eof = 1;
        } else {
            in_len = in_len + r;
        }
    }
    return in_len + 1;
}

fn do_r(n: u64) -> u64 {
    pn = 1;
    codec_err = 0;
    let e = dec_field(DEC_DEP, K_STRUCT, S_BLOCK, 0, raw, n);
    let nt = 0;
    if e == 0 && rd_end == raw + n {
        nt = pl[fld(0, SW_TXS)];
    }
    if nt == 0 || nt > MAX_TX {
        put('R');
        put(' ');
        put_hex(raw, n);
        put('\n');
        return 0;
    }
    let txs = fld(0, SW_TXS);
    let k = 0;
    while k < nt fuel MAX_TX {
        let o = hints + k * 21;
        store8(o, 0);
        if recover_sender(pv[txs] + k, o + 1) != 0 {
            let i = 0;
            while i < 21 fuel 21 {
                store8(o + i, 0);
                i = i + 1;
            }
            store8(o, 1);
        }
        k = k + 1;
    }
    put('N');
    put(' ');
    put_hex(hints, nt * 21);
    put(' ');
    put_hex(raw, n);
    put('\n');
    return 0;
}

fn main() -> u64 {
    hash_use_jit();                  // crypto/hash_jit.tl: generated keccak and sha256
    tempo_schemas();
    raw = arena_alloc(RAW_CAP);
    tmp = arena_alloc(64);
    hints = arena_alloc(MAX_TX * 21);
    while 1 fuel 1000000000 {
        skip_sp();
        let e = w_line();
        if e > in_len {
            break;
        }
        if inb[ip] == 'R' {
            ip = ip + 1;
            let n = get_hex(raw, RAW_CAP);
            ip = e;
            do_r(n);
        } else {
            while ip < e fuel IN_CAP {
                put(inb[ip]);
                ip = ip + 1;
            }
            put('\n');
        }
        flush();
    }
    flush();
    return 0;
}
@legacy;
