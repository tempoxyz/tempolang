// Transaction load generator for the mixed devnet (scripts/mixnet/load.sh).
// Built from rt.tl node/hex.tl crypto/keccak.tl crypto/keccak_f.tl
// crypto/sha256.tl crypto/secp256k1.tl crypto/secp256k1_sign.tl
// drivers/node_load.tl. One run signs one tick's transactions: stdin is
//
//   C <chain id> <max fee> <gas> <now> <count> <first> <valid secs>
//     <w1559> <wproto> <w2d> <wfresh> <wexp> <wfee> <token> <fee token>
//   K <key, 64 hex> <address, 40 hex> <nonce> <n1> <n2> <n3> <n4> <fresh>
//   ... (one K line per sender)
//
// and for each of the <count> transactions it prints
//
//   X <sender index> <kind> 0x<signed EIP-2718 bytes>
//
// then "S <sender index> <nonce> <n1> <n2> <n3> <n4> <fresh>" per sender: the
// state the next tick starts from. Transaction t has the global index
// <first> + t: senders go round robin by it, and the kind is drawn with the
// six weights:
//   0 EIP-1559 TIP-20 transfer of <token> (protocol nonce)
//   1 0x76 (Tempo) transfer on the protocol nonce, one or two calls
//   2 0x76 on 2D nonce key 1..4 (reused keys, nonces n1..n4)
//   3 0x76 on a fresh 2D nonce key (<fresh>, then counted up), nonce 0
//   4 0x76 expiring nonce (key 2^256-1, nonce 0, valid_before now + <valid secs>)
//   5 0x76 on the protocol nonce paying its fee in <fee token>
// Every transaction transfers 1 + its global index units of <token> to
// another sender, so no two are equal. Priority fee 0, max fee <max fee>,
// gas limit <gas>; 0x76 signatures are 65 bytes r || s || 27 + parity.

const LD_MAXK = 256;
var ld_key: [u64; LD_MAXK];     // arena: private key (32 bytes)
var ld_addr: [u64; LD_MAXK];    // arena: address (20 bytes)
var ld_nonce: [u64; LD_MAXK];
var ld_nk: [u64; 1280];         // 2D nonces: [k * 5 + j], j = 1..4
var ld_fresh: [u64; LD_MAXK];
var ld_n: u64;
var ld_pos: u64;
var ld_chain: u64;
var ld_maxfee: u64;
var ld_gas: u64;
var ld_now: u64;
var ld_count: u64;
var ld_first: u64;
var ld_vsecs: u64;
var ld_w: [u64; 6];
var ld_token: u64;              // arena: 20 bytes
var ld_ftok: u64;               // arena: 20 bytes
var ld_rng: u64;

// Encoder buffer (arena) and position; scratch for hashing and signing.
const LD_CAP = 65536;
var eb: u64;
var ep: u64;
var ld_hash: u64;
var ld_sig: u64;
var ld_data: u64;

fn ld_die(c: u64) -> u64 {
    flush();
    exit(c);
    return 0;
}

// ---- input ----

fn ld_skip() -> u64 {
    while ld_pos < len && (src[ld_pos] == ' ' || src[ld_pos] == '\t') fuel MAX_SRC {
        ld_pos = ld_pos + 1;
    }
    return 0;
}

fn ld_num() -> u64 {
    ld_skip();
    let v = 0;
    let n = 0;
    while ld_pos < len && src[ld_pos] >= '0' && src[ld_pos] <= '9' fuel 20 {
        v = v * 10 + (src[ld_pos] - '0');
        ld_pos = ld_pos + 1;
        n = n + 1;
    }
    if n == 0 {
        ld_die(2);
    }
    return v;
}

// n bytes of hex (an optional 0x first) into a fresh arena block.
fn ld_hex(n: u64) -> u64 {
    ld_skip();
    if ld_pos + 1 < len && src[ld_pos] == '0' && src[ld_pos + 1] == 'x' {
        ld_pos = ld_pos + 2;
    }
    let a = arena_alloc(n + 8);
    if ld_pos + 2 * n > len {
        ld_die(3);
    }
    if hex_decode(bufaddr(src) + ld_pos, 2 * n, a) != n {
        ld_die(3);
    }
    ld_pos = ld_pos + 2 * n;
    return a;
}

fn ld_eol() -> u64 {
    while ld_pos < len && src[ld_pos] != '\n' fuel MAX_SRC {
        ld_pos = ld_pos + 1;
    }
    if ld_pos < len {
        ld_pos = ld_pos + 1;
    }
    return 0;
}

// ---- RLP into eb ----

fn e8(b: u64) -> u64 {
    if ep >= LD_CAP {
        ld_die(4);
    }
    store8(eb + ep, b);
    ep = ep + 1;
    return 0;
}

fn ecopy(a: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel LD_CAP {
        e8(load8(a + i));
        i = i + 1;
    }
    return 0;
}

fn ld_belen(v: u64) -> u64 {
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
    let n = ld_belen(l);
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
    let n = ld_belen(v);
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

// A 32-byte big-endian integer, minimal (signature r and s).
fn eint32(a: u64) -> u64 {
    let i = 0;
    while i < 32 && load8(a + i) == 0 fuel 32 {
        i = i + 1;
    }
    return estr(a + i, 32 - i);
}

// Lists: begin reserves 3 header bytes (payloads stay under 65536); end
// writes the header and moves the payload down.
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
    while i < pay fuel LD_CAP {
        store8(eb + s + h + i, load8(eb + s + 3 + i));
        i = i + 1;
    }
    ep = s + h + pay;
    return 0;
}

// eend's inverse for the outermost list at s: moves its payload back behind
// a 3-byte reservation, so fields can be appended and eend called again.
fn ereopen(s: u64) -> u64 {
    let b = load8(eb + s);
    let h = 1;
    if b > 0xf7 {
        h = 1 + b - 0xf7;
    }
    let pay = ep - s - h;
    let i = pay;
    while i > 0 fuel LD_CAP {
        i = i - 1;
        store8(eb + s + 3 + i, load8(eb + s + h + i));
    }
    ep = s + 3 + pay;
    return 0;
}

// ---- transactions ----

fn ld_next() -> u64 {
    let x = ld_rng;
    x = x ^ (x << 13);
    x = x ^ (x >> 7);
    x = x ^ (x << 17);
    ld_rng = x;
    return wmul(x, 0x2545F4914F6CDD1D) >> 11;
}

// transfer(to, amount) calldata into ld_data (68 bytes).
fn ld_calldata(to: u64, amount: u64) -> u64 {
    let i = 0;
    while i < 68 fuel 68 {
        store8(ld_data + i, 0);
        i = i + 1;
    }
    store8(ld_data, 0xa9); store8(ld_data + 1, 0x05);
    store8(ld_data + 2, 0x9c); store8(ld_data + 3, 0xbb);
    i = 0;
    while i < 20 fuel 20 {
        store8(ld_data + 16 + i, load8(to + i));
        i = i + 1;
    }
    i = 0;
    while i < 8 fuel 8 {
        store8(ld_data + 67 - i, (amount >> (i * 8)) & 255);
        i = i + 1;
    }
    return 0;
}

fn ld_put_tx() -> u64 {
    put('0'); put('x');
    put_hex(eb, ep);
    put('\n');
    return 0;
}

// Signs keccak256(eb[0..ep]) with sender k's key; returns the y parity.
fn ld_sign(k: u64) -> u64 {
    keccak256(eb, ep, ld_hash);
    if sign_hash(ld_hash, ld_key[k], ld_sig) != 0 {
        ld_die(5);
    }
    return load8(ld_sig + 64) & 1;
}

fn ld_1559(k: u64, to: u64, amount: u64) -> u64 {
    ld_calldata(to, amount);
    ep = 0;
    e8(2);
    let s = ebegin();
    eu64(ld_chain); eu64(ld_nonce[k]); eu64(0); eu64(ld_maxfee); eu64(ld_gas);
    estr(ld_token, 20); eu64(0); estr(ld_data, 68); e8(0xc0);
    eend(s);
    let par = ld_sign(k);
    ereopen(s);
    eu64(par); eint32(ld_sig); eint32(ld_sig + 32);
    eend(s);
    ld_nonce[k] = ld_nonce[k] + 1;
    return ld_put_tx();
}

// A Tempo transaction: nonce key (nmax 1: the expiring key 2^256-1, else
// nkey, 0 the protocol nonce), nonce, valid_before (0: none), the fee
// token (0: none) and one or two transfer calls.
fn ld_tempo(k: u64, to: u64, amount: u64, nkey: u64, nmax: u64, nonce: u64, vb: u64, ftok: u64, ncalls: u64) -> u64 {
    ld_calldata(to, amount);
    ep = 0;
    e8(0x76);
    let s = ebegin();
    eu64(ld_chain); eu64(0); eu64(ld_maxfee); eu64(ld_gas);
    let c = ebegin();
    let j = 0;
    while j < ncalls fuel 4 {
        let ci = ebegin();
        estr(ld_token, 20); eu64(0); estr(ld_data, 68);
        eend(ci);
        j = j + 1;
    }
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
    let par = ld_sign(k);
    ereopen(s);
    store8(ld_sig + 64, 27 + par);
    estr(ld_sig, 65);
    eend(s);
    return ld_put_tx();
}

fn ld_parse() -> u64 {
    ld_pos = 0;
    ld_n = 0;
    while ld_pos < len fuel 100000 {
        let c = src[ld_pos];
        ld_pos = ld_pos + 1;
        if c == 'C' {
            ld_chain = ld_num(); ld_maxfee = ld_num(); ld_gas = ld_num();
            ld_now = ld_num(); ld_count = ld_num(); ld_first = ld_num();
            ld_vsecs = ld_num();
            let i = 0;
            while i < 6 fuel 6 {
                ld_w[i] = ld_num();
                i = i + 1;
            }
            ld_token = ld_hex(20);
            ld_ftok = ld_hex(20);
        } else if c == 'K' {
            if ld_n >= LD_MAXK {
                ld_die(6);
            }
            let k = ld_n;
            ld_key[k] = ld_hex(32);
            ld_addr[k] = ld_hex(20);
            ld_nonce[k] = ld_num();
            let j = 1;
            while j <= 4 fuel 4 {
                ld_nk[k * 5 + j] = ld_num();
                j = j + 1;
            }
            ld_fresh[k] = ld_num();
            ld_n = ld_n + 1;
        }
        ld_eol();
    }
    if ld_n < 2 || ld_chain == 0 {
        ld_die(2);
    }
    return 0;
}

fn main() -> u64 {
    read_all();
    eb = arena_alloc(LD_CAP);
    ld_hash = arena_alloc(32);
    ld_sig = arena_alloc(72);
    ld_data = arena_alloc(72);
    ld_parse();
    let wt = 0;
    let i = 0;
    while i < 6 fuel 6 {
        wt = wt + ld_w[i];
        i = i + 1;
    }
    if wt == 0 {
        ld_die(2);
    }
    let base = ld_first;
    ld_rng = wadd(wmul(base, 0x9E3779B97F4A7C15), 0x1234567);
    if ld_rng == 0 {
        ld_rng = 1;
    }
    let t = 0;
    while t < ld_count fuel 1000000 {
        let g = base + t;
        let k = g % ld_n;
        let r = ld_next();
        let to = ld_addr[(k + 1 + r % (ld_n - 1)) % ld_n];
        let amount = g + 1;
        let x = ld_next() % wt;
        let kind = 0;
        while kind < 5 && x >= ld_w[kind] fuel 6 {
            x = x - ld_w[kind];
            kind = kind + 1;
        }
        put('X'); put(' '); put_num(k); put(' '); put_num(kind); put(' ');
        if kind == 0 {
            ld_1559(k, to, amount);
        } else if kind == 1 {
            ld_tempo(k, to, amount, 0, 0, ld_nonce[k], 0, 0, 1 + r % 2);
            ld_nonce[k] = ld_nonce[k] + 1;
        } else if kind == 2 {
            let j = 1 + (r >> 8) % 4;
            ld_tempo(k, to, amount, j, 0, ld_nk[k * 5 + j], 0, 0, 1);
            ld_nk[k * 5 + j] = ld_nk[k * 5 + j] + 1;
        } else if kind == 3 {
            ld_tempo(k, to, amount, ld_fresh[k], 0, 0, 0, 0, 1);
            ld_fresh[k] = ld_fresh[k] + 1;
        } else if kind == 4 {
            ld_tempo(k, to, amount, 0, 1, 0, ld_now + ld_vsecs, 0, 1);
        } else {
            ld_tempo(k, to, amount, 0, 0, ld_nonce[k], 0, ld_ftok, 1);
            ld_nonce[k] = ld_nonce[k] + 1;
        }
        t = t + 1;
    }
    let k = 0;
    while k < ld_n fuel LD_MAXK {
        put('S'); put(' '); put_num(k); put(' '); put_num(ld_nonce[k]);
        let j = 1;
        while j <= 4 fuel 4 {
            put(' ');
            put_num(ld_nk[k * 5 + j]);
            j = j + 1;
        }
        put(' '); put_num(ld_fresh[k]); put('\n');
        k = k + 1;
    }
    flush();
    return 0;
}
