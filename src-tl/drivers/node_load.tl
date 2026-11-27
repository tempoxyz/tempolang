// Transaction load generator for the mixed devnet (scripts/mixnet/load.sh).
// Built from rt.tl node/hex.tl crypto/keccak.tl crypto/keccak_f.tl
// crypto/sha256.tl crypto/secp256k1.tl crypto/secp256k1_sign.tl
// drivers/node_load.tl. One run signs one tick's transactions: stdin is
//
//   C <chain id> <max fee> <gas> <now> <count> <first> <valid secs>
//     <w1559> <wproto> <w2d> <wfresh> <wexp> <wfee> <token> <fee token>
//     [<wkey> <wsponsor> [<wexpfee> [<valid after> <prio> <value> [<wtwins>]]]]
//   K <key, 64 hex> <address, 40 hex> <nonce> <n1> <n2> <n3> <n4> <fresh>
//     [<access key, 64 hex> <its address, 40 hex> <access key state>]
//   ... (one K line per sender)
//
// and for each of the <count> transactions it prints
//
//   X <sender index> <kind> 0x<signed EIP-2718 bytes>
//   H <its hash's first 8 bytes, hex>   (TL_TRACE joins: scripts/mixnet/trace.sh)
//
// then "S <sender index> <nonce> <n1> <n2> <n3> <n4> <fresh>[ <access key
// state>]" per sender (the state only for a sender with an access key): the
// state the next tick starts from. Transaction t has the global index
// <first> + t: senders go round robin by it, and the kind is drawn with the
// weights (the last three 0 when the C line leaves them out):
//   0 EIP-1559 TIP-20 transfer of <token> (protocol nonce)
//   1 0x76 (Tempo) transfer on the protocol nonce, one or two calls
//   2 0x76 on 2D nonce key 1..4 (reused keys, nonces n1..n4)
//   3 0x76 on a fresh 2D nonce key (<fresh>, then counted up), nonce 0
//   4 0x76 expiring nonce (key 2^256-1, nonce 0, valid_before now + <valid secs>)
//   5 0x76 on the protocol nonce paying its fee in <fee token>
//   6 0x76 on the protocol nonce paying its fee in <fee token>, by the
//     sender's access key (AccountKeychain): with access key state 0 (not
//     authorized) the sender signs one carrying a key authorization it
//     signed itself (secp256k1 key, expiry LD_KEY_EXPIRY, spending limits
//     of 2^100 units on <token> and <fee token>; gas <gas> + LD_KEY_GAS)
//     and the state becomes 1
//     (sent; scripts/mixnet/load.sh makes it 2 once the chain has the key,
//     0 again when it does not after a resync period); with state 2 the
//     access key signs it, a V2 keychain signature (0x04 || sender ||
//     r || s || v over keccak(0x04 || signature hash || sender)); with
//     state 1 the transaction is a kind 1 instead (printed as such)
//   7 0x76 on the protocol nonce sponsored: another sender (drawn) signs the
//     fee payer signature (over 0x78 || the fields with the sender in its
//     place) and pays the fee in <fee token>; the sender's signature hash
//     leaves the fee token out
//   8 0x76 expiring nonce paying its fee in <fee token>, as txgen's tip20
//     preset signs it (contrib/bench/txgen, nonce: expiring, fee_token:
//     pathusd): key 2^256-1, a drawn 64-bit nonce, priority fee = max fee,
//     valid_before now + <valid secs> (scripts/engine/decode_bench.sh)
//   9 twins: a 0x76 expiring nonce (as 4) sponsored as 7, the sender's
//     signature once, its fee payer signature by the next sender and, on
//     a second line "X <sender> 10 ...", by the one after: one replay hash
//     (keccak(the sender's signing payload || sender)), two transaction
//     hashes, as a malleated copy has (tests/node/build_bench's seen run)
// The optional <valid after> (0 none), <prio> (kind 8's priority fee + 1;
// 0: the max fee) and <value> (each 0x76 call's value, default 0) shape
// tests/node/adm_fast's mutations.
// A sender without an access key makes kind 6 a usage error (exit 7).
// Every transaction transfers 1 + its global index units of <token> to
// another sender, so no two are equal. Priority fee 0, max fee <max fee>,
// gas limit <gas>; 0x76 signatures are 65 bytes r || s || 27 + parity.
//
// A payments mix (scripts/node-replay/synth.sh), when the input also has
//
//   Z <seed> <wxfer> <wmemo> <wmint> <wburn> <hot %> <hot sender %>
//   M <address, 40 hex>   (hot merchants, most popular first; up to LD_MAXM)
//
// draws each transaction's call with the weights: transfer(to, amount),
// transferWithMemo(to, amount, memo: "tl" || its global index),
// mint(to, 1000000 + amount) or burn(amount), the last two
// signed by sender 0 (the group's issuer, which holds ISSUER_ROLE on
// <token>) whatever the round robin says. With <hot sender %> the sender is
// instead drawn Zipf-like over the senders (most often sender 0, then 1,
// ...), and with <hot %> the recipient Zipf-like over the M lines; Zipf-like
// here: a power-of-two bucket b uniformly, then a rank in [2^b - 1,
// 2^(b+1) - 1), a frequency about 1 / rank. <seed> joins the global index
// in the draws. Without a Z line every transaction is a transfer, drawn as
// before.

const LD_MAXK = 1024;
var ld_key: [u64; LD_MAXK];     // arena: private key (32 bytes)
var ld_addr: [u64; LD_MAXK];    // arena: address (20 bytes)
var ld_nonce: [u64; LD_MAXK];
var ld_nk: [u64; 5120];         // 2D nonces: [k * 5 + j], j = 1..4
var ld_fresh: [u64; LD_MAXK];
var ld_akey: [u64; LD_MAXK];    // arena: access key (32 bytes), 0 = none
var ld_aaddr: [u64; LD_MAXK];   // arena: its address (20 bytes)
var ld_akst: [u64; LD_MAXK];    // 0 not authorized, 1 sent, 2 authorized
@capacity(LD_MAXK, fatal) var ld_n: u64;
var ld_pos: u64;
var ld_chain: u64;
var ld_maxfee: u64;
var ld_gas: u64;
var ld_now: u64;
var ld_count: u64;
var ld_first: u64;
var ld_vsecs: u64;
var ld_prio: u64;               // the priority fee (kind 8: max fee, else 0)
var ld_va: u64;                 // 0x76 valid_after (C line, default 0)
var ld_pset: u64;               // kind 8's priority fee + 1 (0: the max fee)
var ld_value: u64;              // 0x76 calls' value (default 0)
const LD_NKIND = 10;
var ld_w: [u64; LD_NKIND];
// The key authorization's expiry (2100-01-01), and the gas its transaction
// gets on top of <gas> (tempo v1.18.3 asks about 1.53M of intrinsic gas
// for the key and its two limits, new state at 250k a slot).
const LD_KEY_EXPIRY = 4102444800;
const LD_KEY_GAS = 2000000;
var ld_token: u64;              // arena: 20 bytes
var ld_ftok: u64;               // arena: 20 bytes
var ld_rng: u64;
// The payments mix (Z and M lines): call weights (transfer, memo, mint,
// burn), the hot shares in percent, the merchants and the calldata length.
const LD_MAXM = 4096;
var ld_cw: [u64; 4];
var ld_zmix: u64;               // 1: a Z line came
var ld_seed: u64;
var ld_hot: u64;
var ld_hs: u64;
var ld_m: [u64; LD_MAXM];       // arena: merchant address (20 bytes)
@capacity(LD_MAXM, fatal) var ld_nm: u64;
var ld_call: u64;               // 0 transfer, 1 transferWithMemo, 2 mint, 3 burn
var ld_g: u64;                  // the transaction's global index (the memo)
var ld_dlen: u64;               // calldata bytes in ld_data

// Encoder buffer (arena) and position; scratch for hashing and signing.
const LD_CAP = 65536;
var eb: u64;
// trusted: a byte cursor moved by variable lengths
@capacity(LD_CAP, trusted) var ep: u64;
var ld_hash: u64;
var ld_sig: u64;
var ld_data: u64;
var ld_ksig: u64;   // 86: a keychain signature; also the V2 hash input (53)
var ld_usig: u64;   // 65: the sender's signature of a sponsored transaction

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
    while n < 20 && ld_pos < len && src[ld_pos] >= '0' && src[ld_pos] <= '9' fuel 20 {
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
    if hex_decode(bufaddr(src) + ld_pos, 2 * n, a, n) != n {
        ld_die(3);
    }
    ld_pos = ld_pos + 2 * n;
    return a;
}

// 1 when the line has another field.
fn ld_more() -> u64 {
    ld_skip();
    if ld_pos < len && src[ld_pos] != '\n' && src[ld_pos] != 13 {
        return 1;
    }
    return 0;
}

// An optional trailing number: 0 when the line has no more fields.
fn ld_optnum() -> u64 {
    if ld_more() == 0 {
        return 0;
    }
    return ld_num();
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

@total fn ld_next() -> u64 {
    let x = ld_rng;
    x = x ^ (x << 13);
    x = x ^ (x >> 7);
    x = x ^ (x << 17);
    ld_rng = x;
    return wmul(x, 0x2545F4914F6CDD1D) >> 11;
}

fn ld_sel(a: u64, b: u64, c: u64, d: u64) -> u64 {
    store8(ld_data, a); store8(ld_data + 1, b);
    store8(ld_data + 2, c); store8(ld_data + 3, d);
    return 0;
}

// v as the 32-byte big-endian word at ld_data + o.
fn ld_word(o: u64, v: u64) -> u64 {
    let i = 0;
    while i < 8 fuel 8 {
        store8(ld_data + o + 31 - i, (v >> (i * 8)) & 255);
        i = i + 1;
    }
    return 0;
}

// ld_call's calldata into ld_data (ld_dlen bytes): transfer(to, amount)
// (68 bytes), transferWithMemo(to, amount, memo) (100), mint(to,
// 1000000 + amount) (68) or burn(amount) (36).
fn ld_calldata(to: u64, amount: u64) -> u64 {
    let i = 0;
    while i < 100 fuel 100 {
        store8(ld_data + i, 0);
        i = i + 1;
    }
    if ld_call == 3 {
        ld_sel(0x42, 0x96, 0x6c, 0x68);
        ld_word(4, amount);
        ld_dlen = 36;
        return 0;
    }
    if ld_call == 0 {
        ld_sel(0xa9, 0x05, 0x9c, 0xbb);
    } else if ld_call == 1 {
        ld_sel(0x95, 0x77, 0x7d, 0x59);
    } else {
        ld_sel(0x40, 0xc1, 0x0f, 0x19);
        amount = 1000000 + amount;
    }
    i = 0;
    while i < 20 fuel 20 {
        store8(ld_data + 16 + i, load8(to + i));
        i = i + 1;
    }
    ld_word(36, amount);
    ld_dlen = 68;
    if ld_call == 1 {
        store8(ld_data + 68, 't');
        store8(ld_data + 69, 'l');
        ld_word(68, ld_g);
        ld_dlen = 100;
    }
    return 0;
}

// A rank in [0, n) drawn Zipf-like (see the header).
fn ld_zipf(n: u64) -> u64 {
    let l = 0;
    while l < 62 && (2 << l) <= n fuel 64 {
        l = l + 1;
    }
    let b = ld_next() % (l + 1);
    let r = (1 << b) - 1 + ld_next() % (1 << b);
    return r % n;
}

var ld_th: [u8; 32];
fn ld_put_tx() -> u64 {
    put('0'); put('x');
    put_hex(eb, ep);
    put('\n');
    keccak256(eb, ep, bufaddr(ld_th));
    put('H'); put(' ');
    put_hex(bufaddr(ld_th), 8);
    put('\n');
    return 0;
}

// Signs ld_hash with the key at key32 into ld_sig; returns the y parity.
fn ld_signh(key32: u64) -> u64 {
    if sign_hash(ld_hash, key32, ld_sig) != 0 {
        ld_die(5);
    }
    return load8(ld_sig + 64) & 1;
}

// Signs keccak256(eb[0..ep]) with sender k's key; returns the y parity.
fn ld_sign(k: u64) -> u64 {
    keccak256(eb, ep, ld_hash);
    return ld_signh(ld_key[k]);
}

fn ld_copy(d: u64, a: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 128 {
        store8(d + i, load8(a + i));
        i = i + 1;
    }
    return 0;
}

fn ld_same(a: u64, b: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 128 {
        if load8(a + i) != load8(b + i) {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

fn ld_1559(k: u64, to: u64, amount: u64) -> u64 {
    ld_calldata(to, amount);
    ep = 0;
    e8(2);
    let s = ebegin();
    eu64(ld_chain); eu64(ld_nonce[k]); eu64(0); eu64(ld_maxfee); eu64(ld_gas);
    estr(ld_token, 20); eu64(0); estr(ld_data, ld_dlen); e8(0xc0);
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
// The fields from chain_id to valid_after (0: none): ncalls transfer calls
// of ld_data, no access list, the nonce key (nmax 1: 2^256-1) and nonce.
fn ld_fields(nkey: u64, nmax: u64, nonce: u64, vb: u64, ncalls: u64) -> u64 {
    return ld_fields_gas(nkey, nmax, nonce, vb, ncalls, ld_gas);
}

fn ld_fields_gas(nkey: u64, nmax: u64, nonce: u64, vb: u64, ncalls: u64, gas: u64) -> u64 {
    eu64(ld_chain); eu64(ld_prio); eu64(ld_maxfee); eu64(gas);
    let c = ebegin();
    let j = 0;
    while j < ncalls fuel 4 {
        let ci = ebegin();
        estr(ld_token, 20); eu64(ld_value); estr(ld_data, ld_dlen);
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
    eu64(nonce); eu64(vb); eu64(ld_va);
    return 0;
}

fn ld_tempo(k: u64, to: u64, amount: u64, nkey: u64, nmax: u64, nonce: u64, vb: u64, ftok: u64, ncalls: u64) -> u64 {
    ld_calldata(to, amount);
    ep = 0;
    e8(0x76);
    let s = ebegin();
    ld_fields(nkey, nmax, nonce, vb, ncalls);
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

// A TokenLimit [token, 2^100] (no period).
fn ld_elimit(tok: u64) -> u64 {
    let l = ebegin();
    estr(tok, 20);
    e8(0x8d);
    e8(0x10);
    let i = 0;
    while i < 12 fuel 12 {
        e8(0);
        i = i + 1;
    }
    eend(l);
    return 0;
}

// Sender k's SignedKeyAuthorization [[chain_id, key_type 0 (secp256k1),
// key_id, expiry, limits], signature]: the sender signs keccak256 of the
// inner list.
fn ld_keyauth(k: u64) -> u64 {
    let ska = ebegin();
    let ka = ebegin();
    eu64(ld_chain); eu64(0); estr(ld_aaddr[k], 20); eu64(LD_KEY_EXPIRY);
    let ls = ebegin();
    ld_elimit(ld_token);
    if ld_same(ld_ftok, ld_token, 20) == 0 {
        ld_elimit(ld_ftok);
    }
    eend(ls);
    eend(ka);
    keccak256(eb + ka, ep - ka, ld_hash);
    let par = ld_signh(ld_key[k]);
    store8(ld_sig + 64, 27 + par);
    estr(ld_sig, 65);
    eend(ska);
    return 0;
}

// Kind 6: a transfer on the protocol nonce paying in <fee token>, carrying
// the access key's authorization signed by the sender (state 0), or signed by
// the access key (state 2).
fn ld_keytx(k: u64, to: u64, amount: u64) -> u64 {
    let st = ld_akst[k];
    ld_calldata(to, amount);
    ep = 0;
    e8(0x76);
    let s = ebegin();
    let gas = ld_gas;
    if st == 0 {
        gas = ld_gas + LD_KEY_GAS;
    }
    ld_fields_gas(0, 0, ld_nonce[k], 0, 1, gas);
    estr(ld_ftok, 20);
    e8(0x80);     // no fee payer signature
    e8(0xc0);     // no authorizations
    if st == 0 {
        ld_keyauth(k);
    }
    eend(s);
    keccak256(eb, ep, ld_hash);
    if st == 0 {
        let par = ld_signh(ld_key[k]);
        ereopen(s);
        store8(ld_sig + 64, 27 + par);
        estr(ld_sig, 65);
        eend(s);
        ld_akst[k] = 1;
    } else {
        // V2: the access key signs keccak256(0x04 || hash || sender)
        store8(ld_ksig, 4);
        ld_copy(ld_ksig + 1, ld_hash, 32);
        ld_copy(ld_ksig + 33, ld_addr[k], 20);
        keccak256(ld_ksig, 53, ld_hash);
        let par = ld_signh(ld_akey[k]);
        ld_copy(ld_ksig + 1, ld_addr[k], 20);
        ld_copy(ld_ksig + 21, ld_sig, 64);
        store8(ld_ksig + 85, 27 + par);
        ereopen(s);
        estr(ld_ksig, 86);
        eend(s);
    }
    ld_nonce[k] = ld_nonce[k] + 1;
    return ld_put_tx();
}

// Kind 7: a transfer on the protocol nonce whose fee sender pk pays in
// <fee token>. The sender signs the fields without the fee token and with a
// 0x00 byte for the fee payer signature; the fee payer signs 0x78 || the
// fields with the fee token and the sender's address in that place.
fn ld_sponsored(k: u64, pk: u64, to: u64, amount: u64) -> u64 {
    ld_calldata(to, amount);
    ep = 0;
    e8(0x76);
    let s = ebegin();
    ld_fields(0, 0, ld_nonce[k], 0, 1);
    e8(0x80);
    e8(0x00);
    e8(0xc0);
    eend(s);
    let par = ld_sign(k);
    ld_copy(ld_usig, ld_sig, 64);
    store8(ld_usig + 64, 27 + par);
    ep = 0;
    e8(0x78);
    let sp = ebegin();
    ld_fields(0, 0, ld_nonce[k], 0, 1);
    estr(ld_ftok, 20);
    estr(ld_addr[k], 20);
    e8(0xc0);
    eend(sp);
    keccak256(eb, ep, ld_hash);
    let ppar = ld_signh(ld_key[pk]);
    ep = 0;
    e8(0x76);
    let st = ebegin();
    ld_fields(0, 0, ld_nonce[k], 0, 1);
    estr(ld_ftok, 20);
    let fp = ebegin();
    eu64(ppar); eint32(ld_sig); eint32(ld_sig + 32);
    eend(fp);
    e8(0xc0);
    estr(ld_usig, 65);
    eend(st);
    ld_nonce[k] = ld_nonce[k] + 1;
    return ld_put_tx();
}

// Kind 9: sender k's expiring transfer sponsored by sender k + 1, then
// (printed as kind 10) the same signed by sender k + 2 as fee payer.
fn ld_twins(k: u64, to: u64, amount: u64) -> u64 {
    let vb = ld_now + ld_vsecs;
    ld_calldata(to, amount);
    ep = 0;
    e8(0x76);
    let s = ebegin();
    ld_fields(0, 1, 0, vb, 1);
    e8(0x80);
    e8(0x00);
    e8(0xc0);
    eend(s);
    let par = ld_sign(k);
    ld_copy(ld_usig, ld_sig, 64);
    store8(ld_usig + 64, 27 + par);
    let j = 1;
    while j <= 2 fuel 2 {
        let pk = (k + j) % ld_n;
        if j == 2 {
            put('X'); put(' '); put_num(k); put(' '); put_num(10); put(' ');
        }
        ep = 0;
        e8(0x78);
        let sp = ebegin();
        ld_fields(0, 1, 0, vb, 1);
        estr(ld_ftok, 20);
        estr(ld_addr[k], 20);
        e8(0xc0);
        eend(sp);
        keccak256(eb, ep, ld_hash);
        let ppar = ld_signh(ld_key[pk]);
        ep = 0;
        e8(0x76);
        let st = ebegin();
        ld_fields(0, 1, 0, vb, 1);
        estr(ld_ftok, 20);
        let fp = ebegin();
        eu64(ppar); eint32(ld_sig); eint32(ld_sig + 32);
        eend(fp);
        e8(0xc0);
        estr(ld_usig, 65);
        eend(st);
        ld_put_tx();
        j = j + 1;
    }
    return 0;
}

fn ld_parse() -> u64 {
    ld_pos = 0;
    ld_n = 0;
    while ld_pos < len fuel MAX_SRC {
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
            ld_w[6] = ld_optnum();
            ld_w[7] = ld_optnum();
            ld_w[8] = ld_optnum();
            ld_va = ld_optnum();
            ld_pset = ld_optnum();
            ld_value = ld_optnum();
            ld_w[9] = ld_optnum();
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
            ld_akey[k] = 0;
            ld_akst[k] = 0;
            if ld_more() == 1 {
                ld_akey[k] = ld_hex(32);
                ld_aaddr[k] = ld_hex(20);
                ld_akst[k] = ld_num();
            }
            ld_n = ld_n + 1;
        } else if c == 'Z' {
            ld_zmix = 1;
            ld_seed = ld_num();
            let i = 0;
            while i < 4 fuel 4 {
                ld_cw[i] = ld_num();
                i = i + 1;
            }
            ld_hot = ld_num();
            ld_hs = ld_num();
            if ld_cw[0] + ld_cw[1] + ld_cw[2] + ld_cw[3] == 0 {
                ld_die(2);
            }
        } else if c == 'M' {
            if ld_nm >= LD_MAXM {
                ld_die(6);
            }
            ld_m[ld_nm] = ld_hex(20);
            ld_nm = ld_nm + 1;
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
    ld_data = arena_alloc(104);
    ld_ksig = arena_alloc(96);
    ld_usig = arena_alloc(72);
    ld_parse();
    let wt = 0;
    let i = 0;
    while i < LD_NKIND fuel LD_NKIND {
        wt = wt + ld_w[i];
        i = i + 1;
    }
    if wt == 0 {
        ld_die(2);
    }
    let base = ld_first;
    ld_rng = wadd(wmul(base, 0x9E3779B97F4A7C15), 0x1234567);
    if ld_zmix == 1 {
        ld_rng = ld_rng ^ wmul(wadd(ld_seed, 1), 0xBF58476D1CE4E5B9);
    }
    if ld_rng == 0 {
        ld_rng = 1;
    }
    let t = 0;
    while t < ld_count fuel 1000000 {
        let g = base + t;
        let k = g % ld_n;
        ld_g = g;
        ld_call = 0;
        if ld_zmix == 1 && ld_hs > 0 && ld_next() % 100 < ld_hs {
            k = ld_zipf(ld_n);
        }
        let r = ld_next();
        let to = ld_addr[(k + 1 + r % (ld_n - 1)) % ld_n];
        if ld_zmix == 1 {
            if ld_nm > 0 && ld_next() % 100 < ld_hot {
                to = ld_m[ld_zipf(ld_nm)];
            }
            let cx = ld_next() % (ld_cw[0] + ld_cw[1] + ld_cw[2] + ld_cw[3]);
            while ld_call < 3 && cx >= ld_cw[ld_call] fuel 4 {
                cx = cx - ld_cw[ld_call];
                ld_call = ld_call + 1;
            }
            if ld_call >= 2 {
                k = 0;
            }
        }
        let amount = g + 1;
        let x = ld_next() % wt;
        let kind = 0;
        while kind < LD_NKIND - 1 && x >= ld_w[kind] fuel LD_NKIND {
            x = x - ld_w[kind];
            kind = kind + 1;
        }
        if kind == 6 {
            if ld_akey[k] == 0 {
                ld_die(7);
            }
            if ld_akst[k] == 1 {
                kind = 1;
            }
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
        } else if kind == 8 {
            ld_prio = ld_maxfee;
            if ld_pset != 0 {
                ld_prio = ld_pset - 1;
            }
            ld_tempo(k, to, amount, 0, 1, ld_next(), ld_now + ld_vsecs, ld_ftok, 1);
            ld_prio = 0;
        } else if kind == 5 {
            ld_tempo(k, to, amount, 0, 0, ld_nonce[k], 0, ld_ftok, 1);
            ld_nonce[k] = ld_nonce[k] + 1;
        } else if kind == 6 {
            ld_keytx(k, to, amount);
        } else if kind == 9 {
            ld_twins(k, to, amount);
        } else {
            ld_sponsored(k, (k + 1 + (r >> 16) % (ld_n - 1)) % ld_n, to, amount);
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
        put(' '); put_num(ld_fresh[k]);
        if ld_akey[k] != 0 {
            put(' '); put_num(ld_akst[k]);
        }
        put('\n');
        k = k + 1;
    }
    flush();
    return 0;
}
@legacy;
