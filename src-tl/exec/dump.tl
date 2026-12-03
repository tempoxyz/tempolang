// tl-exec dump.tl: the differential's tl0 side (oracle/evm-ref is the other).
// One line protocol feeds both EVMs (spec in oracle/evm-ref/src/main.rs):
//   case <label..> / fork F / acct a nonce bal code / slot a k v / env k v /
//   tx field v / run
// dp_emit_case writes it for a GeneralStateTests case (statetest.tl's json
// state); dp_exec runs it on the tl0 EVM and prints the canonical dump:
//   case <label..>
//   invalid | unsupported <n> | status <0|1|2> / gas <dec> / logs <dec>
//   log <addr40> <topic64..> : <data hex>             (receipt order)
//   acct <addr40> <nonce dec> <balance 0x> <codehash64>   (live, address order)
//   slot <addr40> <key 0x> <value 0x>                     (non-zero, key order)
//   end
// Tempo forks (Genesis, T0..T15) run as Osaka with tx_set_tempo(Fork).
// dp_emit_case zeroes the fees of Tempo-fork cases (base fee, gas price, max
// fees): Tempo charges fees in TIP-20 tokens, which state tests do not set up
// and the exec build's fee seam (tempo_tx_pre/post) does not settle. Fee mode
// (dp_fee_mode = DpFee.Keep, "statedump proto FORK fee") keeps them and seeds the
// sender's pathUSD balance (dp_emit_fee_bal); diff.sh FEES=1 adds the static
// genesis (tests/evm/genesis/tempo_fee.txt) and runs the build that links
// node handler.tl (drivers/diff_fee.tl) instead of drivers/diff_nofee.tl.
// EIP-7702: "tx auth <chain> <addr> <nonce> <y> <r> <s>" per tuple (type 4).
// "tx raw <hex>": a signed 0x76 envelope that replaces the tx fields, run by
// the fee hook's dp_raw_run (drivers/diff_fee.tl: handler.tl's hd_aa).

@deterministic;

var dp_pool: [u8; 512] = "case|fork|env|acct|slot|tx|run|coinbase|number|timestamp|gaslimit|basefee|prevrandao|difficulty|excessblobgas|type|from|to|value|gas|gasprice|maxfee|maxprio|nonce|maxblobfee|data|access|key|blob|Cancun|Prague|Osaka|auth|chainid|raw|";
// The line protocol's words, in dp_pool's order (dp_id: index + 1;
// Unknown: a word not in the pool).
enum Dp {
    Case = 0,
    Fork = 1,
    Env = 2,
    Acct = 3,
    Slot = 4,
    Tx = 5,
    Run = 6,
    Env0 = 7, // coinbase .. excessblobgas = 7 + ENV_x (same order as abi.tl)
    Type = 15,
    From = 16,
    To = 17,
    Value = 18,
    Gas = 19,
    Gasprice = 20,
    Maxfee = 21,
    Maxprio = 22,
    Nonce = 23,
    Maxblobfee = 24,
    Data = 25,
    Access = 26,
    Key = 27,
    Blob = 28,
    Cancun = 29,
    Prague = 30,
    Osaka = 31,
    Auth = 32,
    Chainid = 33, // "tx chainid <v>": the tx names chain v; "env chainid <v>": the case's chain (default 1)
    Raw = 34, // "tx raw <hex>": a signed 0x76 envelope (dp_raw_run)
    Unknown = 35,
}

// The word dp_id gave (0: none) as a Dp.
@total fn dp_kwid(id: u64) -> Dp {
    if id == 0 || id > 35 {
        return Dp.Unknown;
    }
    return Dp(id - 1);
}
const DP_MAXTOK = 8;
const DP_SORT = 1048576;

var dp_ts: [Off; DP_MAXTOK];
var dp_tl: [u64; DP_MAXTOK];
@capacity(DP_MAXTOK, drop) var dp_nt: u64;
var dp_blen: u64;
@span(32 * ENV_N) @range(140737488355328) var dp_env: u64;          // ENV_N words
var dp_lastj: u64;
const DP_RAWCAP = 16384;
var dp_rawb: [u8; 16384]; // "tx raw": its envelope as an RLP string and that string's length (0: none)
@range(16384) var dp_rawn: u64;
var dp_fork: u64;
var dp_tempo: Fork;       // the Fork of the case (Fork.None on Ethereum forks)
var dp_ls: u64;           // label bytes of the current case
var dp_ll: u64;
var dp_kw: u64;           // scratch words for dumps
var dp_vw: [u8; 32];
@span(32) @range(140737488355328) var dp_hash: CodeHash;         // 32-byte digest buffer
var dp_inited: u64;
// Keep Tempo-fork fees and seed the pathUSD balance (Keep), or drop them
// (Free).
machine DpFee {
    Free, Keep;
    Free -> Keep;
    Keep -> Keep;
}
var dp_fee_mode: DpFee;     // 1: keep Tempo-fork fees, seed the pathUSD balance
@span(32 * TX_N) @range(140737488355328) var dp_txw: u64;          // TX_N words: the protocol's tx fields (fee hook reads them)
var dp_xcode: u64;          // the first internal bound that did not hold, as the command's exit code (0: none)

// An internal bound that does not hold: the command goes on with a default value
// and exits with c when it ends, where it used to stop at the bound.
fn dp_bad(c: u64) -> u64 {
    if dp_xcode == 0 {
        dp_xcode = c;
    }
    return 0;
}

fn dp_init() -> u64 {
    if dp_inited {
        return 0;
    }
    dp_inited = 1;
    let e = rt_alloc(32 * ENV_N);
    if e >= 140737488355328 { dp_bad(99); return 0; }
    dp_env = e;
    dp_kw = w_new();
    let h = rt_alloc(32);
    if h >= 140737488355328 { dp_bad(99); return 0; }
    dp_hash = h;
    let t = rt_alloc(32 * TX_N);
    if t >= 140737488355328 { dp_bad(99); return 0; }
    dp_txw = t;
    return 0;
}

// dp_hash as a 32-byte span.
@span(return, 32) fn dp_hb() -> u64 {
    if dp_hash == 0 { rt_fatal(99); return 0; }
    return dp_hash;
}

// The "0x.." node n's bytes as an m-byte span.
@span(return, m) fn dp_hexb(n: u64, m: u64) -> u64 {
    let d = j_hex_digits(n);
    if m == 0 || d > JS_CAP || (d + 1) / 2 != m { rt_fatal(99); return 0; }
    let buf = rt_alloc(m);
    let s = j_sptr(n, 2, d);
    let i = 0;
    let o = 0;
    if d % 2 == 1 && d > 0 {
        span_st8(buf, m, 0, js_hexval(span_ld8(s, d, 0)) & 15);
        i = 1;
        o = 1;
    }
    while i < d fuel J_STEPS {
        let i1 = i + 1;
        if i1 >= d || o >= m { break; }
        span_st8(buf, m, o, (js_hexval(span_ld8(s, d, i)) & 15) * 16 + (js_hexval(span_ld8(s, d, i1)) & 15));
        i = i + 2;
        o = o + 1;
    }
    return buf;
}

// ---- output helpers ----

@total fn dp_puts(k: u64) -> u64 {
    // the k-th pool word
    let i = 0;
    let n = 0;
    while i < 512 fuel 600 {
        let c = dp_pool[i];
        if c == 0 {
            break;
        }
        if c == '|' {
            n = wadd(n, 1);
        } else if n == k {
            put(c);
        }
        i = i + 1;
    }
    return 0;
}

fn dp_put_byte(b: u64) -> u64 {
    put_hex_digit(b >> 4);
    put_hex_digit(b & 15);
    return 0;
}

// The low 20 bytes of WORD w as 40 hex digits, no prefix.
fn dp_put_addr(w: u64) -> u64 {
    let j = 0;
    while j < 40 fuel 40 {
        let k = 39 - j;
        j = j + 1;
        put_hex_digit((w_ld(w, k / 16) >> ((k % 16) * 4)) & 15);
    }
    return 0;
}

@span(buf, n) fn dp_put_bytes(buf: u64, n: u64) -> u64 {
    if n > J_STEPS { dp_bad(99); return 0; }
    put('0');
    put('x');
    let i = 0;
    while i < n fuel J_STEPS {
        dp_put_byte(span_ld8(buf, n, i));
        i = i + 1;
    }
    return 0;
}

@total fn dp_kv(k: u64, sub: u64) -> u64 {
    dp_puts(k);
    put(' ');
    if sub != 1000 {
        dp_puts(sub);
        put(' ');
    }
    return 0;
}

// Receipt logs use logs.tl's journal-synchronized survivors, not ev_logs
// (the number of LOG opcodes attempted, including reverted ones). tx_run
// syncs before sx_tx_end clears the journal; do not sync again after it.
// Log k's n-byte data slice inside lg_h().
@span(return, n) fn dp_lgdata(k: u64, n: u64) -> u64 {
    if k >= lg_count() || k > LG_MAX || n == 0 || n != lg_dlen(k) { rt_fatal(99); return 0; }
    let o = lg_ro(k);
    let nt = lg_ntop(k);
    if nt > 4 || o >= LG_RTOP { rt_fatal(99); return 0; }
    return mem_sl(lg_h(), LG_HEAP, o + 44 + 32 * nt, n);
}

// Protocol hex has no 0x prefix (unlike input byte strings).
@span(buf, n) fn dp_log_hex(buf: u64, n: u64) -> u64 {
    if n > LG_HEAP { dp_bad(99); return 0; }
    let i = 0;
    while i < n fuel LG_HEAP {
        dp_put_byte(span_ld8(buf, n, i));
        i = i + 1;
    }
    return 0;
}

@span(a, 20) fn dp_log_address_topic(a: u64) -> u64 {
    let i = 0;
    while i < 24 fuel 24 {
        put('0');
        i = i + 1;
    }
    return dp_log_hex(a, 20);
}

fn dp_dump_logs() -> u64 {
    let n = lg_count();
    if n > LG_MAX { dp_bad(99); return 0; }
    let k = 0;
    while k < n fuel LG_MAX {
        put_s('l', 'o', 'g', ' ');
        dp_log_hex(lg_addr(k), 20);
        let nt = lg_ntop(k);
        if nt > 4 { dp_bad(99); return 0; }
        let t = 0;
        while t < nt fuel 4 {
            put(' ');
            dp_log_hex(lg_topic(k, t), 32);
            t = t + 1;
        }
        put_s(' ', ':', ' ', 0);
        let dl = lg_dlen(k);
        if dl != 0 {
            dp_log_hex(dp_lgdata(k, dl), dl);
        }
        put('\n');
        k = k + 1;
    }
    // handler.tl's hd_logs_build appends the actual settled fee Transfer
    // after these logs, including when the transaction itself reverted.
    return dp_fee_dump_logs();
}

// ---- protocol emitter (GeneralStateTests JSON -> protocol) ----

fn dp_emit_word(k: u64, sub: u64, n: u64) -> u64 {
    // "<k> <sub> 0x.." from a JSON hex node (absent: 0x0)
    dp_kv(k, sub);
    if n == 0 {
        w_zero(dp_vw);
    } else {
        j_hex_word(n, dp_vw);
    }
    put_word(dp_vw);
    put('\n');
    return 0;
}

fn dp_emit_addr_node(n: u64) -> u64 {
    j_hex_word(n, dp_vw);
    put('0');
    put('x');
    dp_put_addr(dp_vw);
    return 0;
}

// A JSON hex node as a 0x word (absent: 0x0).
fn dp_emit_hex(n: u64) -> u64 {
    if n == 0 {
        w_zero(dp_vw);
    } else {
        j_hex_word(n, dp_vw);
    }
    put_word(dp_vw);
    return 0;
}

// Fee mode: "slot <pathUSD> <balances[sender]> <v>", the TIP-20 balance
// mapping (slot 9) of the sender in pathUSD 0x20c0..00, v the sender's
// native pre-state balance (0 when absent from pre).
fn dp_emit_fee_bal(sender_node: u64, pre: u64) -> u64 {
    let sw = w_new();
    j_hex_word(sender_node, sw);
    let bal = w_new();
    let n = j_len(pre);
    if n > ST_ACCTS { dp_bad(99); return 0; }
    let k = 0;
    while k < n fuel ST_ACCTS {
        j_hex_word(j_key(pre, k), dp_vw);
        if w_eq(dp_vw, sw) {
            j_hex_word(j_get(j_val(pre, k), K_BALANCE), bal);
        }
        k = k + 1;
    }
    return dp_put_fee_bal(sw, bal);
}

// "slot 0x20c0..00 keccak(pad32(addr) || pad32(9)) <bal>\n" (words).
fn dp_put_fee_bal(addr_w: u64, bal: u64) -> u64 {
    dp_init();
    let b = rt_alloc(64);
    w_to_be(b, 0, addr_w);
    let i = 32;
    while i < 64 fuel 64 {
        span_st8(b, 64, i, 0);
        i = i + 1;
    }
    span_st8(b, 64, 63, 9);
    let kw = w_new();
    w_keccak(kw, b, 0, 64);
    dp_puts(Dp.Slot);
    put(' ');
    put_s('0', 'x', '2', '0');
    put_s('c', '0', '0', '0');
    i = 0;
    while i < 34 fuel 64 {
        put('0');
        i = i + 1;
    }
    put(' ');
    put_word(kw);
    put(' ');
    put_word(bal);
    put('\n');
    return 0;
}

// A fee node, or 0 (printed 0x0) for Tempo-fork cases.
@total fn dp_fee(free: u64, n: u64) -> u64 {
    if free {
        return 0;
    }
    return n;
}

// Writes the protocol for one case (st_name, st_d, st_g, st_v set); returns 1
// when the harness cannot express it (EIP-7702 authorizations), 0 otherwise.
@span(fork_buf, fork_len) fn dp_emit_case(test: u64, fork_buf: u64, fork_len: Len) -> u64 {
    if fork_len > 64 { dp_bad(99); return 0; }
    let tx = j_get(test, K_TX);
    let tempo = fork_len > 0 && (st_b(fork_buf, fork_len, 0) == 'T' || st_b(fork_buf, fork_len, 0) == 'G');
    let free = 0;
    if tempo && dp_fee_mode == DpFee.Free {
        free = 1;
    }
    dp_puts(Dp.Case);
    put(' ');
    let i = 0;
    while i < fork_len fuel 64 {
        put(span_ld8(fork_buf, fork_len, i));
        i = i + 1;
    }
    put(' ');
    st_put_name();
    put(' ');
    put_num(st_d);
    put(' ');
    put_num(st_g);
    put(' ');
    put_num(st_v);
    put('\n');
    dp_puts(Dp.Fork);
    put(' ');
    i = 0;
    while i < fork_len fuel 64 {
        put(span_ld8(fork_buf, fork_len, i));
        i = i + 1;
    }
    put('\n');
    let pre = j_get(test, K_PRE);
    let n = j_len(pre);
    if n > ST_ACCTS { dp_bad(99); return 0; }
    let k = 0;
    while k < n fuel ST_ACCTS {
        let acct = j_val(pre, k);
        dp_puts(Dp.Acct);
        put(' ');
        dp_emit_addr_node(j_key(pre, k));
        put(' ');
        j_hex_word(j_get(acct, K_NONCE), dp_vw);
        put_word(dp_vw);
        put(' ');
        j_hex_word(j_get(acct, K_BALANCE), dp_vw);
        put_word(dp_vw);
        put(' ');
        let code = j_get(acct, K_CODE);
        let cl = j_hex_len(code);
        if cl == 0 {
            put('-');
        } else {
            dp_put_bytes(dp_hexb(code, cl), cl);
        }
        put('\n');
        k = k + 1;
    }
    k = 0;
    while k < n fuel ST_ACCTS {
        let sto = j_get(j_val(pre, k), K_STORAGE);
        let m = j_len(sto);
        if m > J_STEPS { dp_bad(99); return 0; }
        let s = 0;
        while s < m fuel J_STEPS {
            dp_puts(Dp.Slot);
            put(' ');
            dp_emit_addr_node(j_key(pre, k));
            put(' ');
            j_hex_word(j_key(sto, s), dp_vw);
            put_word(dp_vw);
            put(' ');
            j_hex_word(j_val(sto, s), dp_vw);
            put_word(dp_vw);
            put('\n');
            s = s + 1;
        }
        k = k + 1;
    }
    let env = j_get(test, K_ENV);
    dp_kv(Dp.Env, Dp.Env0 + ENV_COINBASE);
    if j_get(env, K_COINBASE) == 0 {
        put('0');
        put('x');
        put('0');
    } else {
        dp_emit_addr_node(j_get(env, K_COINBASE));
    }
    put('\n');
    dp_emit_word(Dp.Env, Dp.Env0 + ENV_NUMBER, j_get(env, K_NUMBER));
    dp_emit_word(Dp.Env, Dp.Env0 + ENV_TIMESTAMP, j_get(env, K_TIMESTAMP));
    dp_emit_word(Dp.Env, Dp.Env0 + ENV_GASLIMIT, j_get(env, K_GASLIMIT_ENV));
    dp_emit_word(Dp.Env, Dp.Env0 + ENV_BASEFEE, dp_fee(free, j_get(env, K_BASEFEE)));
    dp_emit_word(Dp.Env, Dp.Env0 + ENV_PREVRANDAO, j_get(env, K_RANDOM));
    dp_emit_word(Dp.Env, Dp.Env0 + ENV_DIFFICULTY, j_get(env, K_DIFFICULTY));
    dp_emit_word(Dp.Env, Dp.Env0 + ENV_EXCESS_BLOB_GAS, j_get(env, K_EXCESS_BLOB));
    // transaction, typed as statetest.tl's st_load_tx types it
    let ty = 0;
    let al = j_at(j_get(tx, K_ACCESS), st_d);
    if j_kind(al) == JNode.Arr {
        ty = 1;
    }
    if j_get(tx, K_MAXFEE) != 0 {
        ty = 2;
    }
    let bh = j_get(tx, K_BLOBHASHES);
    if bh != 0 {
        ty = 3;
    }
    let au = j_get(tx, K_AUTHS);
    if au != 0 {
        ty = 4;
    }
    dp_kv(Dp.Tx, Dp.Type);
    put('0');
    put('x');
    put_num(ty);
    put('\n');
    dp_kv(Dp.Tx, Dp.From);
    dp_emit_addr_node(j_get(tx, K_SENDER));
    put('\n');
    dp_kv(Dp.Tx, Dp.To);
    let to = j_get(tx, K_TO);
    if j_len(to) == 0 {
        put('-');
    } else {
        dp_emit_addr_node(to);
    }
    put('\n');
    dp_emit_word(Dp.Tx, Dp.Nonce, j_get(tx, K_NONCE));
    dp_emit_word(Dp.Tx, Dp.Value, j_at(j_get(tx, K_VALUE), st_v));
    dp_emit_word(Dp.Tx, Dp.Gas, j_at(j_get(tx, K_GASLIMIT), st_g));
    if j_get(tx, K_GASPRICE) != 0 {
        dp_emit_word(Dp.Tx, Dp.Gasprice, dp_fee(free, j_get(tx, K_GASPRICE)));
    }
    if j_get(tx, K_MAXFEE) != 0 {
        dp_emit_word(Dp.Tx, Dp.Maxfee, dp_fee(free, j_get(tx, K_MAXFEE)));
    }
    if j_get(tx, K_MAXPRIO) != 0 {
        dp_emit_word(Dp.Tx, Dp.Maxprio, dp_fee(free, j_get(tx, K_MAXPRIO)));
    }
    if j_get(tx, K_MAXBLOBFEE) != 0 {
        dp_emit_word(Dp.Tx, Dp.Maxblobfee, dp_fee(free, j_get(tx, K_MAXBLOBFEE)));
    }
    let data = j_at(j_get(tx, K_DATA), st_d);
    let dl = j_hex_len(data);
    dp_kv(Dp.Tx, Dp.Data);
    if dl == 0 {
        put('-');
    } else {
        dp_put_bytes(dp_hexb(data, dl), dl);
    }
    put('\n');
    if ty >= 1 && j_kind(al) == JNode.Arr {
        let na = j_len(al);
        if na > J_STEPS { dp_bad(99); return 0; }
        let a = 0;
        while a < na fuel J_STEPS {
            let e = j_at(al, a);
            dp_kv(Dp.Tx, Dp.Access);
            dp_emit_addr_node(j_get(e, K_ADDRESS));
            put('\n');
            let keys = j_get(e, K_KEYS);
            let m = j_len(keys);
            if m > J_STEPS { dp_bad(99); return 0; }
            let q = 0;
            while q < m fuel J_STEPS {
                dp_emit_word(Dp.Tx, Dp.Key, j_at(keys, q));
                q = q + 1;
            }
            a = a + 1;
        }
    }
    if au != 0 {
        let na = j_len(au);
        if na > J_STEPS { dp_bad(99); return 0; }
        let a = 0;
        while a < na fuel J_STEPS {
            let e = j_at(au, a);
            let y = j_get(e, K_YPARITY);
            if y == 0 {
                y = j_get(e, K_V);
            }
            dp_kv(Dp.Tx, Dp.Auth);
            dp_emit_hex(j_get(e, K_CHAINID));
            put(' ');
            dp_emit_addr_node(j_get(e, K_ADDRESS));
            put(' ');
            dp_emit_hex(j_get(e, K_NONCE));
            put(' ');
            dp_emit_hex(y);
            put(' ');
            dp_emit_hex(j_get(e, K_R));
            put(' ');
            dp_emit_hex(j_get(e, K_S));
            put('\n');
            a = a + 1;
        }
    }
    if tempo && dp_fee_mode == DpFee.Keep {
        dp_emit_fee_bal(j_get(tx, K_SENDER), pre);
    }
    if bh != 0 {
        let nb = j_len(bh);
        if nb > J_STEPS { dp_bad(99); return 0; }
        let b = 0;
        while b < nb fuel J_STEPS {
            dp_emit_word(Dp.Tx, Dp.Blob, j_at(bh, b));
            b = b + 1;
        }
    }
    dp_puts(Dp.Run);
    put('\n');
    return 0;
}

// ---- protocol executor ----

@span(ib, inl) fn dp_word_id(ib: u64, inl: u64, p: u64, n: u64) -> u64 {
    let i = 0;
    let s = 0;
    let k = 0;
    while i < 512 fuel 600 {
        let c = dp_pool[i];
        if c == 0 {
            break;
        }
        if c == '|' {
            if s > i { dp_bad(99); return 0; }
            let wl = i - s;
            if wl == n {
                let j = 0;
                let ok = 1;
                while j < wl fuel 512 {
                    let q = s + j;
                    if q >= 512 { dp_bad(99); return 0; }
                    if dp_pool[q] != dp_at(ib, inl, p, j) {
                        ok = 0;
                        break;
                    }
                    j = j + 1;
                }
                if ok {
                    return wadd(k, 1);
                }
            }
            k = wadd(k, 1);
            s = i + 1;
        }
        i = i + 1;
    }
    return 0;
}

// Splits [ls, le) at spaces into dp_ts / dp_tl (at most DP_MAXTOK tokens).
@span(ib, inl) fn dp_split(ib: u64, inl: u64, ls: u64, le: u64) -> u64 {
    dp_nt = 0;
    if le < ls { dp_bad(99); return 0; }
    let len = le - ls;
    if len > J_STEPS { dp_bad(99); return 0; }
    let o = 0;          // the offset of i = ls + o
    let it = 0;         // each pass moves o on by one or more
    while it < len fuel J_STEPS {
        if o >= len || dp_nt >= DP_MAXTOK {
            break;
        }
        if dp_at(ib, inl, ls, o) == ' ' {
            o = o + 1;
        } else {
            let s = o;
            while o < len fuel J_STEPS {
                if dp_at(ib, inl, ls, o) == ' ' {
                    break;
                }
                o = o + 1;
            }
            if o < s { dp_bad(99); return 0; }
            let nt = dp_nt;
            if nt >= DP_MAXTOK { dp_bad(99); return 0; }
            dp_ts[nt] = wadd(ls, s);
            dp_tl[nt] = o - s;
            dp_nt = nt + 1;
        }
        it = it + 1;
    }
    return dp_nt;
}

@span(ib, inl) fn dp_id(ib: u64, inl: u64, t: u64) -> u64 {
    if t >= dp_nt {
        return 0;
    }
    return dp_word_id(ib, inl, dp_ts[t], dp_tl[t]);
}

@total fn dp_hexv(c: u64) -> u64 {
    if c >= '0' && c <= '9' {
        return c - '0';
    }
    if c >= 'a' && c <= 'f' {
        return c - 'a' + 10;
    }
    if c >= 'A' && c <= 'F' {
        return c - 'A' + 10;
    }
    return 0;
}

// Token t as a WORD (0x hex; "-" or absent: 0) into a fresh word.
@span(ib, inl, return, 32) fn dp_word(ib: u64, inl: u64, t: u64) -> u64 {
    let w = w_new();
    if t >= dp_nt {
        return w;
    }
    let p = dp_ts[t];
    let n = dp_tl[t];
    if n > J_STEPS { dp_bad(99); return w; }
    let i = 0;
    if n >= 2 && dp_at(ib, inl, p, 0) == '0' && dp_at(ib, inl, p, 1) == 'x' {
        i = 2;
    }
    while i < n fuel J_STEPS {
        let c = dp_at(ib, inl, p, i);
        if c == '-' {
            break;
        }
        let l0 = w_ld(w, 0);
        let l1 = w_ld(w, 1);
        let l2 = w_ld(w, 2);
        let l3 = w_ld(w, 3);
        w_st(w, 3, (l3 << 4) | (l2 >> 60));
        w_st(w, 2, (l2 << 4) | (l1 >> 60));
        w_st(w, 1, (l1 << 4) | (l0 >> 60));
        w_st(w, 0, (l0 << 4) | dp_hexv(c));
        i = i + 1;
    }
    return w;
}

// Token t as bytes: returns the buffer, length in dp_blen.
@span(ib, inl) fn dp_bytes(ib: u64, inl: u64, t: u64) -> u64 {
    let m = dp_tok_blen(ib, inl, t);
    dp_blen = m;
    return dp_bytes_m(ib, inl, t, m, m + 8);
}

// The byte count of token t ("0x" hex or bare hex; 0 for "-" or no token).
@span(ib, inl) fn dp_tok_blen(ib: u64, inl: u64, t: u64) -> u64 {
    if t >= dp_nt {
        return 0;
    }
    let p = dp_ts[t];
    let n = dp_tl[t];
    if n > J_STEPS { dp_bad(99); return 0; }
    let i = 0;
    if n >= 2 && dp_at(ib, inl, p, 0) == '0' && dp_at(ib, inl, p, 1) == 'x' {
        i = 2;
    }
    if n == 1 && dp_at(ib, inl, p, 0) == '-' {
        return 0;
    }
    if i > n { dp_bad(99); return 0; }
    return (n - i) / 2;
}

// Token t's m bytes (m = dp_tok_blen(t)) decoded into a fresh nb = m + 8 byte buffer.
@span(ib, inl, return, nb) fn dp_bytes_m(ib: u64, inl: u64, t: u64, m: u64, nb: u64) -> u64 {
    // rt_fatal does not return; no early return, so every return is the nb-byte span
    if m > J_STEPS || nb != m + 8 || dp_tok_blen(ib, inl, t) != m {
        rt_fatal(99);
    }
    let p = 0;
    let i = 0;
    if m > 0 && t < dp_nt {
        p = dp_ts[t];
        let n = dp_tl[t];
        if n >= 2 && dp_at(ib, inl, p, 0) == '0' && dp_at(ib, inl, p, 1) == 'x' {
            i = 2;
        }
    }
    return dp_hexfill(ib, inl, rt_alloc(nb), nb, p, i, m);
}

// b[k] = the byte of hex digits i + 2k, i + 2k + 1 of the token at p, for k < m.
@span(ib, inl, b, nb, return, nb) fn dp_hexfill(ib: u64, inl: u64, b: u64, nb: u64, p: u64, i: u64, m: u64) -> u64 {
    let k = 0;
    while k < m && k < nb fuel J_STEPS {
        span_st8(b, nb, k, wadd(wmul(dp_hexv(dp_at(ib, inl, p, i + 2 * k)), 16), dp_hexv(dp_at(ib, inl, p, i + 2 * k + 1))) & 255);
        k = k + 1;
    }
    return mem_sl(b, nb, 0, nb);
}

@total fn dp_case_start(ls: u64, le: u64) -> u64 {
    sx_reset();
    tx_reset();
    if dp_env == 0 || dp_txw == 0 {
        dp_bad(99); return 0;        // dp_init made them
    }
    let i = 0;
    while i < ENV_N fuel 64 {
        w_zero(dp_env + 32 * i);
        i = i + 1;
    }
    w_set64(dp_env + 32 * ENV_CHAINID, 1);
    dp_lastj = 0;
    dp_rawn = 0;
    i = 0;
    while i < TX_N fuel 64 {
        w_zero(dp_txw + 32 * i);
        i = i + 1;
    }
    dp_fork = FORK_CANCUN;
    dp_tempo = Fork.None;
    // label: the line after "case "
    dp_ls = ls;
    dp_ll = 0;
    if dp_nt > 1 {
        dp_ls = dp_ts[1];
        dp_ll = wsub(le, dp_ls);
    }
    return 0;
}

@span(ib, inl) fn dp_set_fork(ib: u64, inl: u64) -> u64 {
    let id = dp_id(ib, inl, 1);
    dp_tempo = Fork.None;
    if dp_kwid(id) == Dp.Cancun {
        dp_fork = FORK_CANCUN;
    } else if dp_kwid(id) == Dp.Prague {
        dp_fork = FORK_PRAGUE;
    } else if dp_kwid(id) == Dp.Osaka {
        dp_fork = FORK_OSAKA;
    } else {
        dp_fork = FORK_OSAKA;
        dp_tempo = dp_tempo_id(ib, inl, dp_ts[1], dp_tl[1]);
    }
    tx_set_tempo(dp_tempo);
    return 0;
}

// Fork (gas.tl) for a fork name: T0, T1, T1A..T1C, T2..T15; Genesis runs as T0.
@span(ib, inl) fn dp_tempo_id(ib: u64, inl: u64, p: u64, n: u64) -> Fork {
    if n == 0 || dp_at(ib, inl, p, 0) != 'T' {
        return Fork.T0;
    }
    let v = 0;
    let i = 1;
    let it = 0;
    while it < 8 fuel 8 {
        if i >= n {
            break;
        }
        let c = dp_at(ib, inl, p, i);
        if c < '0' || c > '9' {
            break;
        }
        v = wadd(wmul(v, 10), c - '0');
        i = wadd(i, 1);
        it = it + 1;
    }
    if it >= 8 { dp_bad(99); return Fork.T0; }
    if v == 0 {
        return Fork.T0;
    }
    if v == 1 {
        if i < n {
            let c = dp_at(ib, inl, p, i);
            if c < 'A' { dp_bad(99); return Fork.T0; }
            return Fork(Fork.T1 + (c - 'A') + 1);
        }
        return Fork.T1;
    }
    if v < 2 { dp_bad(99); return Fork.T0; }
    return Fork(wadd(Fork.T2, v - 2));
}

fn dp_txset(f: u64, w: u64) -> u64 {
    if f >= TX_N { dp_bad(99); return 0; }
    w_copy(dp_txw + 32 * f, w);
    return tx_set(f, w);
}

@span(ib, inl) fn dp_tx_field(ib: u64, inl: u64) -> u64 {
    let id = dp_id(ib, inl, 1);
    if id == 0 { dp_bad(99); return 0; }
    let f = id - 1;
    if Dp(f) == Dp.Auth {
        tx_add_auth(dp_word(ib, inl, 2), dp_word(ib, inl, 3), dp_word(ib, inl, 4), dp_word(ib, inl, 5), dp_word(ib, inl, 6), dp_word(ib, inl, 7));
        return 0;
    }
    if Dp(f) == Dp.To {
        let c = w_new();
        if dp_tl[2] == 1 && dp_at(ib, inl, dp_ts[2], 0) == '-' {
            w_set64(c, 1);
        } else {
            dp_txset(TX_TO, dp_word(ib, inl, 2));
        }
        dp_txset(TX_IS_CREATE, c);
    } else if Dp(f) == Dp.Data {
        let b = dp_bytes(ib, inl, 2);
        tx_set_data(b, 0, dp_blen);
    } else if Dp(f) == Dp.Access {
        dp_lastj = tx_add_access(dp_word(ib, inl, 2));
    } else if Dp(f) == Dp.Key {
        tx_add_access_key(dp_lastj, dp_word(ib, inl, 2));
    } else if Dp(f) == Dp.Blob {
        tx_add_blob_hash(dp_word(ib, inl, 2));
    } else if Dp(f) == Dp.Type {
        dp_txset(TX_TYPE, dp_word(ib, inl, 2));
    } else if Dp(f) == Dp.From {
        dp_txset(TX_SENDER, dp_word(ib, inl, 2));
    } else if Dp(f) == Dp.Value {
        dp_txset(TX_VALUE, dp_word(ib, inl, 2));
    } else if Dp(f) == Dp.Gas {
        dp_txset(TX_GASLIMIT, dp_word(ib, inl, 2));
    } else if Dp(f) == Dp.Gasprice {
        dp_txset(TX_GASPRICE, dp_word(ib, inl, 2));
    } else if Dp(f) == Dp.Maxfee {
        dp_txset(TX_MAX_FEE, dp_word(ib, inl, 2));
    } else if Dp(f) == Dp.Maxprio {
        dp_txset(TX_MAX_PRIORITY, dp_word(ib, inl, 2));
    } else if Dp(f) == Dp.Nonce {
        dp_txset(TX_NONCE, dp_word(ib, inl, 2));
    } else if Dp(f) == Dp.Maxblobfee {
        dp_txset(TX_MAX_BLOB_FEE, dp_word(ib, inl, 2));
    } else if Dp(f) == Dp.Raw {
        // kept as a block body carries it: an RLP string of the envelope
        let m = dp_tok_blen(ib, inl, 2);
        if m > DP_RAWCAP - 3 { dp_bad(99); return 0; }
        let nb = m + 8;
        let raw = mem_sl(dp_bytes_m(ib, inl, 2, m, nb), nb, 0, m);
        let h = 1;
        if m < 56 {
            span_st8(bufaddr(dp_rawb), DP_RAWCAP, 0, 128 + m);
        } else if m < 256 {
            span_st8(bufaddr(dp_rawb), DP_RAWCAP, 0, 184);
            span_st8(bufaddr(dp_rawb), DP_RAWCAP, 1, m);
            h = 2;
        } else {
            span_st8(bufaddr(dp_rawb), DP_RAWCAP, 0, 185);
            span_st8(bufaddr(dp_rawb), DP_RAWCAP, 1, (m >> 8) & 255);
            span_st8(bufaddr(dp_rawb), DP_RAWCAP, 2, m & 255);
            h = 3;
        }
        let k = 0;
        while k < m fuel DP_RAWCAP {
            span_st8(bufaddr(dp_rawb), DP_RAWCAP, h + k, span_ld8(raw, m, k) & 255);
            k = k + 1;
        }
        dp_rawn = h + m;
    } else if Dp(f) == Dp.Chainid {
        dp_txset(TX_CHAIN, dp_word(ib, inl, 2));
        let one = w_new();
        w_set64(one, 1);
        dp_txset(TX_HAS_CHAIN, one);
    }
    return 0;
}

// Sorts n u64 keys at arr by the WORD each one names, via key(i) -> word.
// mode 0: account indices by address; mode 1: slot words (key at +0, value at +32).
// 1 when word j of arr sorts before word j - 1: mode 0 compares the
// accounts' addresses (arr holds account indexes), mode 1 the slots' keys
// (arr is dp_dump_slots' table, read through dp_slot_kv).
@span(arr, nb, kv, kvb) @pre(j >= 1) fn dp_lt(mode: u64, arr: u64, nb: u64, kv: u64, kvb: u64, j: u64) -> u64 {
    if mode == 0 {
        let a = dp_ld64(arr, nb, j);
        let b = dp_ld64(arr, nb, j - 1);
        if a >= SX_MAXA || b >= SX_MAXA { dp_bad(99); return 0; }
        return w_lt(acct_addr(a), acct_addr(b));
    }
    return w_lt(dp_slot_kv(kv, kvb, arr, nb, j), dp_slot_kv(kv, kvb, arr, nb, j - 1));
}

// Sorts the first n words of the nb-byte buffer arr (insertion sort by
// adjacent swaps, stable).
@span(arr, nb, kv, kvb) fn dp_sort(arr: u64, nb: u64, n: u64, mode: u64, kv: u64, kvb: u64) -> u64 {
    if n > DP_SORT { dp_bad(99); return 0; }
    let i = 1;
    while i < n fuel DP_SORT {
        let j = i;
        let it = 0;     // j drops by one a pass, from i
        while it < i fuel DP_SORT {
            if j == 0 {
                break;
            }
            if !dp_lt(mode, arr, nb, kv, kvb, j) {
                break;
            }
            let t = dp_ld64(arr, nb, j - 1);
            dp_st64(arr, nb, j - 1, dp_ld64(arr, nb, j));
            dp_st64(arr, nb, j, t);
            j = j - 1;
            it = it + 1;
        }
        i = i + 1;
    }
    return 0;
}

// Prints the canonical state dump (accounts and storage) then "end".
@grant(cachescan) fn dp_dump_state() -> u64 {
    let c = acct_count();
    if c > SX_MAXA { dp_bad(99); return 0; }
    let nb = 8 * c + 8;
    dp_dump_accts(rt_alloc(nb), nb, c);
    put('e');
    put('n');
    put('d');
    put('\n');
    return 0;
}

// The account lines, sorted by address, through the nb = 8 * c + 8 byte index idx.
@span(idx, nb) fn dp_dump_accts(idx: u64, nb: u64, c: u64) -> u64 {
    if c > SX_MAXA || nb != 8 * c + 8 { dp_bad(99); return 0; }
    let n = 0;
    let i = 0;
    while i < c fuel ST_ACCTS {
        if acct_live(i) {
            dp_st64(idx, nb, n, i);
            n = wadd(n, 1);
        }
        i = i + 1;
    }
    if n > c { dp_bad(99); return 0; }
    dp_sort(idx, nb, n, 0, idx, nb);
    let k = 0;
    while k < n fuel ST_ACCTS {
        let a = dp_ld64(idx, nb, k);
        if a >= SX_MAXA { dp_bad(99); return 0; }
        dp_puts(Dp.Acct);
        put(' ');
        dp_put_addr(acct_addr(a));
        put(' ');
        put_num(acct_nonce(a));
        put(' ');
        put_word(acct_balance(a));
        put(' ');
        keccak256(acct_code(a), acct_code_len(a), dp_hash);
        let h = 0;
        while h < 32 fuel 32 {
            dp_put_byte(span_ld8(dp_hb(), 32, h));
            h = h + 1;
        }
        put('\n');
        let m = sto_count_nonzero(a);
        if m > J_STEPS { dp_bad(99); return 0; }
        if m > 0 {
            let snb = 8 * m + 8;
            let kvb = 64 * m;
            dp_dump_slots(a, rt_alloc(snb), snb, rt_alloc(kvb), kvb, m);
        }
        k = k + 1;
    }
    return 0;
}

// Entry r of dp_dump_slots' table sl: index into the contiguous kv buffer.
@span(kv, kvb, sl, snb, return, 64) fn dp_slot_kv(kv: u64, kvb: u64, sl: u64, snb: u64, r: u64) -> u64 {
    let idx = dp_ld64(sl, snb, r);
    if idx >= J_STEPS { rt_fatal(99); return 0; }
    return mem_sl(kv, kvb, 64 * idx, 64);
}

// Key and value of a slot line.
@span(kv, 64) fn dp_put_kv(kv: u64) -> u64 {
    put_word(kv);
    put(' ');
    put_word(kv + 32);
    return 0;
}

// Account a's m nonzero slot lines, sorted by key, through the snb = 8 * m + 8 byte table sl.
@span(sl, snb, kv, kvb) fn dp_dump_slots(a: u64, sl: u64, snb: u64, kv: u64, kvb: u64, m: u64) -> u64 {
    if a >= SX_MAXA || m > J_STEPS || snb != 8 * m + 8 || kvb != 64 * m { dp_bad(99); return 0; }
    let q = 0;
    while q < m fuel J_STEPS {
        let kw = mem_sl(kv, kvb, 64 * q, 64);
        if sto_slot(a, q, kw, kw + 32) == 0 {
            break;
        }
        dp_st64(sl, snb, q, q);
        q = q + 1;
    }
    if q > m { dp_bad(99); return 0; }
    dp_sort(sl, snb, q, 1, kv, kvb);
    let r = 0;
    while r < q fuel J_STEPS {
        dp_puts(Dp.Slot);
        put(' ');
        dp_put_addr(acct_addr(a));
        put(' ');
        dp_put_kv(dp_slot_kv(kv, kvb, sl, snb, r));
        put('\n');
        r = r + 1;
    }
    return 0;
}

@span(ib, inl) fn dp_run(ib: u64, inl: u64) -> u64 {
    let i = 0;
    while i < ENV_N fuel 64 {
        env_set(i, dp_env + 32 * i);
        i = i + 1;
    }
    tx_set_fork(dp_fork);
    tx_set_tempo(dp_tempo);
    evm_unsupported = 0;
    lg_reset();
    // fee hook (drivers/diff_fee.tl: node handler.tl's fee payer and token;
    // drivers/diff_nofee.tl: nothing); non-zero = the tx is invalid
    let r = 0;
    if dp_rawn != 0 {
        let rn = dp_rawn;
        r = dp_raw_run(mem_sl(bufaddr(dp_rawb), DP_RAWCAP, 0, rn), rn);
    } else {
        r = dp_fee_before();
        if r == 0 {
            r = tx_run();
        }
    }
    dp_puts(Dp.Case);
    put(' ');
    let ll = dp_ll;
    if ll > J_STEPS { dp_bad(99); return 0; }
    i = 0;
    while i < ll fuel J_STEPS {
        put(dp_at(ib, inl, dp_ls, i));
        i = i + 1;
    }
    put('\n');
    if evm_unsupported != 0 {
        put_s('u', 'n', 's', 'u');
        put_s('p', 'p', 'o', 'r');
        put_s('t', 'e', 'd', ' ');
        put_num(evm_unsupported);
        put('\n');
    } else if r != 0 {
        put_s('i', 'n', 'v', 'a');
        put_s('l', 'i', 'd', '\n');
    } else {
        put_s('s', 't', 'a', 't');
        put_s('u', 's', ' ', 0);
        put_num(tz_status);
        put('\n');
        dp_puts(Dp.Gas);
        put(' ');
        put_num(tz_gas_used);
        put('\n');
        put_s('l', 'o', 'g', 's');
        put(' ');
        put_num(wadd(lg_count(), dp_fee_logs()));
        put('\n');
        dp_dump_logs();
    }
    dp_dump_state();
    flush();
    return 0;
}

// Runs every protocol line in [p, p + n); returns the number of cases run.
@unspecced("test driver: loads a dumped prestate nonce through acct_set_nonce") @grant(rawstate) @span(p, n) fn dp_exec(p: u64, n: u64) -> u64 {
    if p >= 140737488355328 || n >= 140737488355328 { dp_bad(99); return 0; }
    let cases = 0;
    let ls = p;
    let e = p + n;
    let lines = 0;
    while lines < J_STEPS fuel J_STEPS {
        if ls >= e {
            return cases;
        }
        lines = lines + 1;
        let le = ls;
        let it = 0;
        while it < J_STEPS fuel J_STEPS {
            if le >= e {
                break;
            }
            if dp_at(p, n, le, 0) == '\n' {
                break;
            }
            le = wadd(le, 1);
            it = it + 1;
        }
        if it >= J_STEPS { dp_bad(99); return 0; }
        dp_split(p, n, ls, le);
        let id = dp_id(p, n, 0);
        if dp_kwid(id) == Dp.Case {
            dp_case_start(ls, le);
        } else if dp_kwid(id) == Dp.Fork {
            dp_set_fork(p, n);
        } else if dp_kwid(id) == Dp.Acct {
            let i = acct_get(dp_word(p, n, 1));
            if i >= SX_MAXA { dp_bad(99); return 0; }
            acct_set_nonce(i, w_low64(dp_word(p, n, 2)));
            w_copy(acct_balance(i), dp_word(p, n, 3));
            let m = dp_tok_blen(p, n, 4);
            dp_blen = m;
            let nb = m + 8;
            if m > 0 {
                acct_set_code(i, mem_sl(dp_bytes_m(p, n, 4, m, nb), nb, 0, m), m);
            } else {
                dp_bytes_m(p, n, 4, 0, 8);
            }
        } else if dp_kwid(id) == Dp.Slot {
            sto_set(acct_get(dp_word(p, n, 1)), dp_word(p, n, 2), dp_word(p, n, 3));
        } else if dp_kwid(id) == Dp.Env {
            let k = dp_id(p, n, 1);
            let ei = wsub(k, Dp.Env0 + 1);     // k in Dp.Env0 + 1 .. Dp.Env0 + 8
            if ei < 8 {
                w_copy(dp_env + 32 * ei, dp_word(p, n, 2));
            } else if dp_kwid(k) == Dp.Chainid {
                w_copy(dp_env + 32 * ENV_CHAINID, dp_word(p, n, 2));
            }
        } else if dp_kwid(id) == Dp.Tx {
            dp_tx_field(p, n);
        } else if dp_kwid(id) == Dp.Run {
            dp_run(p, n);
            cases = wadd(cases, 1);
        }
        ls = wadd(le, 1);
    }
    dp_bad(99);
    return 0;
}

// Byte j of the input [ib, ib + inl) from address q, recording dp_bad outside it.
@span(ib, inl) fn dp_at(ib: u64, inl: u64, q: u64, j: u64) -> u64 {
    if q < ib { dp_bad(99); return 0; }
    let o0 = q - ib;
    let o = wadd(o0, j);
    if o < o0 || o >= inl { dp_bad(99); return 0; }
    return span_ld8(ib, inl, o);
}

// Word i of the nb-byte buffer at a (bytes 8i .. 8i + 7), halting outside it.
@span(a, nb) fn dp_ld64(a: u64, nb: u64, i: u64) -> u64 {
    if i >= 2147483648 { dp_bad(99); return 0; }
    let o = 8 * i;
    if o > nb { dp_bad(99); return 0; }
    if nb - o < 8 { dp_bad(99); return 0; }
    return load64(a + o);
}

@span(a, nb) fn dp_st64(a: u64, nb: u64, i: u64, v: u64) -> u64 {
    if i >= 2147483648 { dp_bad(99); return 0; }
    let o = 8 * i;
    if o > nb { dp_bad(99); return 0; }
    if nb - o < 8 { dp_bad(99); return 0; }
    store64(a + o, v);
    return 0;
}
@kinds("compares DP_ kinds as numbers: those families are not enums yet");
