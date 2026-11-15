// Signs Ethereum and Tempo transactions for tests (tests/node/tlnet/rpc.sh),
// so they need no cast. Built from rt.tl node/hex.tl crypto/keccak.tl
// crypto/keccak_f.tl crypto/sha256.tl crypto/secp256k1.tl
// crypto/secp256k1_sign.tl drivers/tx_sign.tl. Each stdin line is one
// transaction; numbers are decimal (u64), key the sender's secret (64 hex),
// to an address (40 hex, or "0x" for a contract creation), data hex ("0x" for none), every hex field with or
// without 0x:
//
//   L <key> <chain> <nonce> <gas price> <gas> <to> <value> <data>
//       legacy, EIP-155 (v = 35 + 2 chain + parity)
//   A <key> <chain> <nonce> <gas price> <gas> <to> <value> <data>
//       EIP-2930 (0x1), empty access list
//   E <key> <chain> <nonce> <priority fee> <max fee> <gas> <to> <value> <data>
//       EIP-1559 (0x2), empty access list
//   T <key> <chain> <nonce key> <nonce> <priority fee> <max fee> <gas>
//     <fee token> <valid before> <to> <value> <data>
//       Tempo (0x76), one call: nonce key "max" is the expiring nonce key
//       2^256-1, 0 the protocol nonce; fee token "-" for none; valid before
//       0 for none; no access list, fee payer or authorizations; the
//       signature 65 bytes r || s || 27 + parity
//
// and prints "0x<signed EIP-2718 bytes>" per line (signatures are RFC 6979,
// so the bytes are cast mktx's for the same fields). Exit 2 on a bad line.

const TS_CAP = 65536;
var ts_pos: u64;
var eb: u64;
@capacity(TS_CAP, trusted) var ep: u64;   // trusted: lists rewind it to a saved mark (eend), like node/rlp.tl wp
var ts_hash: u64;
var ts_sig: u64;

fn ts_die(c: u64) -> u64 {
    flush();
    exit(c);
    return 0;
}

fn ts_skip() -> u64 {
    while ts_pos < len && (src[ts_pos] == ' ' || src[ts_pos] == '\t') fuel MAX_SRC {
        ts_pos = ts_pos + 1;
    }
    return 0;
}

fn ts_num() -> u64 {
    ts_skip();
    let v = 0;
    let n = 0;
    while ts_pos < len && src[ts_pos] >= '0' && src[ts_pos] <= '9' fuel 20 {
        v = v * 10 + (src[ts_pos] - '0');
        ts_pos = ts_pos + 1;
        n = n + 1;
    }
    if n == 0 {
        ts_die(2);
    }
    return v;
}

// 1 (and skips it) when the next field is the word w (n bytes).
fn ts_word(w: u64, n: u64) -> u64 {
    ts_skip();
    if ts_pos + n > len {
        return 0;
    }
    let i = 0;
    while i < n fuel 8 {
        if src[ts_pos + i] != load8(w + i) {
            return 0;
        }
        i = i + 1;
    }
    ts_pos = ts_pos + n;
    return 1;
}

// A hex field into a fresh arena block; its byte count in ts_hn.
var ts_hn: u64;
fn ts_hex() -> u64 {
    ts_skip();
    if ts_pos + 1 < len && src[ts_pos] == '0' && src[ts_pos + 1] == 'x' {
        ts_pos = ts_pos + 2;
    }
    let s = ts_pos;
    while ts_pos < len && src[ts_pos] != ' ' && src[ts_pos] != '\t' && src[ts_pos] != '\n' && src[ts_pos] != 13 fuel MAX_SRC {
        ts_pos = ts_pos + 1;
    }
    let d = ts_pos - s;
    if (d & 1) != 0 {
        ts_die(2);
    }
    let a = arena_alloc(d / 2 + 8);
    if d > 0 && hex_decode(bufaddr(src) + s, d, a) != d / 2 {
        ts_die(2);
    }
    ts_hn = d / 2;
    return a;
}

fn ts_hexn(n: u64) -> u64 {
    let a = ts_hex();
    if ts_hn != n {
        ts_die(2);
    }
    return a;
}

// The to field of L, A, E and T: an address (40 hex) or "0x" (none: a
// contract creation); its byte count (20 or 0) in ts_ton.
var ts_ton: u64;
fn ts_to() -> u64 {
    let a = ts_hex();
    if ts_hn != 20 && ts_hn != 0 {
        ts_die(2);
    }
    ts_ton = ts_hn;
    return a;
}

fn ts_eol() -> u64 {
    while ts_pos < len && src[ts_pos] != '\n' fuel MAX_SRC {
        ts_pos = ts_pos + 1;
    }
    if ts_pos < len {
        ts_pos = ts_pos + 1;
    }
    return 0;
}

// ---- RLP into eb ----

fn e8(b: u64) -> u64 {
    if ep >= TS_CAP {
        ts_die(4);
    }
    store8(eb + ep, b);
    ep = ep + 1;
    return 0;
}

fn ecopy(a: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel TS_CAP {
        e8(load8(a + i));
        i = i + 1;
    }
    return 0;
}

fn ts_belen(v: u64) -> u64 {
    let n = 0;
    while v > 0 fuel 8 {
        n = n + 1;
        v = v >> 8;
    }
    return n;
}

fn ehdr(base: u64, l: u64) -> u64 {
    if l <= 55 {
        return e8(base + l);
    }
    let n = ts_belen(l);
    e8(base + 55 + n);
    while n > 0 fuel 8 {
        n = n - 1;
        e8((l >> (n * 8)) & 255);
    }
    return 0;
}

fn eu64(v: u64) -> u64 {
    if v == 0 {
        return e8(0x80);
    }
    if v < 0x80 {
        return e8(v);
    }
    let n = ts_belen(v);
    e8(0x80 + n);
    while n > 0 fuel 8 {
        n = n - 1;
        e8((v >> (n * 8)) & 255);
    }
    return 0;
}

fn estr(a: u64, n: u64) -> u64 {
    if n == 1 && load8(a) < 0x80 {
        return e8(load8(a));
    }
    ehdr(0x80, n);
    return ecopy(a, n);
}

fn eint32(a: u64) -> u64 {
    let i = 0;
    while i < 32 && load8(a + i) == 0 fuel 32 {
        i = i + 1;
    }
    return estr(a + i, 32 - i);
}

// Lists: begin reserves 3 header bytes (payloads under 65536); end writes
// the header and moves the payload down.
fn ebegin() -> u64 {
    let s = ep;
    e8(0); e8(0); e8(0);
    return s;
}

fn eend(s: u64) -> u64 {
    let pay = ep - s - 3;
    ep = s;
    ehdr(0xc0, pay);
    let h = ep - s;
    let i = 0;
    while i < pay fuel TS_CAP {
        store8(eb + s + h + i, load8(eb + s + 3 + i));
        i = i + 1;
    }
    ep = s + h + pay;
    return 0;
}

// eend's inverse for the outermost list at s, so fields can be appended.
fn ereopen(s: u64) -> u64 {
    let b = load8(eb + s);
    let h = 1;
    if b > 0xf7 {
        h = 1 + b - 0xf7;
    }
    let pay = ep - s - h;
    let i = pay;
    while i > 0 fuel TS_CAP {
        i = i - 1;
        store8(eb + s + 3 + i, load8(eb + s + h + i));
    }
    ep = s + 3 + pay;
    return 0;
}

// Signs keccak256(eb[0..ep]) with key32; returns the y parity.
fn ts_sign(key32: u64) -> u64 {
    keccak256(eb, ep, ts_hash);
    if sign_hash(ts_hash, key32, ts_sig) != 0 {
        ts_die(5);
    }
    return load8(ts_sig + 64) & 1;
}

fn ts_out() -> u64 {
    put('0'); put('x');
    put_hex(eb, ep);
    put('\n');
    return 0;
}

// L and A: legacy (ty 0) or 0x1 (ty 1).
fn ts_legacy(ty: u64) -> u64 {
    let key = ts_hexn(32);
    let chain = ts_num(); let nonce = ts_num(); let gp = ts_num(); let gas = ts_num();
    let to = ts_to(); let ton = ts_ton;
    let value = ts_num();
    let data = ts_hex();
    let dn = ts_hn;
    ep = 0;
    if ty == 1 {
        e8(1);
    }
    let s = ebegin();
    if ty == 1 {
        eu64(chain);
    }
    eu64(nonce); eu64(gp); eu64(gas); estr(to, ton); eu64(value); estr(data, dn);
    if ty == 1 {
        e8(0xc0);
    } else {
        eu64(chain); eu64(0); eu64(0);
    }
    eend(s);
    let par = ts_sign(key);
    if ty == 1 {
        ereopen(s);
        eu64(par);
    } else {
        // without EIP-155's (chain, 0, 0), signed with v
        ep = 0;
        s = ebegin();
        eu64(nonce); eu64(gp); eu64(gas); estr(to, ton); eu64(value); estr(data, dn);
        eu64(35 + 2 * chain + par);
    }
    eint32(ts_sig); eint32(ts_sig + 32);
    eend(s);
    return ts_out();
}

fn ts_1559() -> u64 {
    let key = ts_hexn(32);
    let chain = ts_num(); let nonce = ts_num(); let prio = ts_num(); let mf = ts_num(); let gas = ts_num();
    let to = ts_to(); let ton = ts_ton;
    let value = ts_num();
    let data = ts_hex();
    let dn = ts_hn;
    ep = 0;
    e8(2);
    let s = ebegin();
    eu64(chain); eu64(nonce); eu64(prio); eu64(mf); eu64(gas);
    estr(to, ton); eu64(value); estr(data, dn); e8(0xc0);
    eend(s);
    let par = ts_sign(key);
    ereopen(s);
    eu64(par); eint32(ts_sig); eint32(ts_sig + 32);
    eend(s);
    return ts_out();
}

var ts_w_max: [u8; 8] = "max";
var ts_w_none: [u8; 8] = "-";

fn ts_tempo() -> u64 {
    let key = ts_hexn(32);
    let chain = ts_num();
    let nmax = ts_word(bufaddr(ts_w_max), 3);
    let nkey = 0;
    if nmax == 0 {
        nkey = ts_num();
    }
    let nonce = ts_num(); let prio = ts_num(); let mf = ts_num(); let gas = ts_num();
    let ftok = 0;
    if ts_word(bufaddr(ts_w_none), 1) == 0 {
        ftok = ts_hexn(20);
    }
    let vb = ts_num();
    let to = ts_to(); let ton = ts_ton;
    let value = ts_num();
    let data = ts_hex();
    let dn = ts_hn;
    ep = 0;
    e8(0x76);
    let s = ebegin();
    eu64(chain); eu64(prio); eu64(mf); eu64(gas);
    let c = ebegin();
    let ci = ebegin();
    estr(to, ton); eu64(value); estr(data, dn);
    eend(ci);
    eend(c);
    e8(0xc0);
    if nmax == 1 {
        e8(0xa0);
        let i = 0;
        while i < 32 fuel 32 {
            e8(0xff);
            i = i + 1;
        }
    } else {
        eu64(nkey);
    }
    eu64(nonce); eu64(vb); eu64(0);
    if ftok != 0 {
        estr(ftok, 20);
    } else {
        e8(0x80);
    }
    e8(0x80);     // no fee payer signature
    e8(0xc0);     // no authorizations
    eend(s);
    let par = ts_sign(key);
    ereopen(s);
    store8(ts_sig + 64, 27 + par);
    estr(ts_sig, 65);
    eend(s);
    return ts_out();
}

fn main() -> u64 {
    read_all();
    eb = arena_alloc(TS_CAP);
    ts_hash = arena_alloc(32);
    ts_sig = arena_alloc(72);
    ts_pos = 0;
    while ts_pos < len fuel 100000 {
        ts_skip();
        if ts_pos >= len {
            break;
        }
        let c = src[ts_pos];
        ts_pos = ts_pos + 1;
        if c == 'L' {
            ts_legacy(0);
        } else if c == 'A' {
            ts_legacy(1);
        } else if c == 'E' {
            ts_1559();
        } else if c == 'T' {
            ts_tempo();
        } else if c != '\n' && c != '#' {
            ts_die(2);
        }
        if c != '\n' {
            ts_eol();
        }
    }
    flush();
    return 0;
}
@legacy;
