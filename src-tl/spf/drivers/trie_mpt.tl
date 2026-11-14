// Test driver for the trie/header lane (agent 2): runs the line vectors
// spfvec (a throwaway Rust generator over reth-trie-sparse 42fa3c5 and
// tempo-primitives 446e948e) prints, and reports mismatches.
// Build: rt.tl crypto/keccak.tl crypto/keccak_f.tl crypto/sha512.tl
// crypto/ed25519.tl rlp.tl spf/rlp.tl spf/header.tl spf/input.tl spf/mpt.tl
// spf/zone_db.tl spf/tempo_db.tl spf/drivers/trie_mpt.tl
// Lines: T case | P hex | R root code | A addr exp | S addr slot exp |
// D addr (N | nonce bal codehash) | K addr slot value | X (E<code> | root) |
// H hex code hash case.

const TV_CAP = 268435456;
var tv_in: [u8; TV_CAP];
var tv_len: u64;
var tv_p: u64;
var tv_base: u64;
var tv_line: u64;
var tv_ok: u64;
var tv_fail: u64;
var tv_pool: u64;     // vector of (addr, len) pair records
var tv_trie: u64;
var tv_built: u64;
var tv_diff: u64;
var tv_tok: u64;
var tv_zok: u64;      // the zone_db copy is in step (no diff applied yet or roots matched)
var tv_zpre: u64;     // no diff since R
var tv_tlen: u64;

fn tv_read() -> u64 {
    while 1 fuel 1099511627776 {
        let r = read(0, tv_in, tv_len, TV_CAP - tv_len);
        if r == 0 {
            break;
        }
        if r > TV_CAP {
            exit(2);
        }
        tv_len = tv_len + r;
        if tv_len == TV_CAP {
            exit(3);
        }
    }
    tv_base = bufaddr(tv_in);
    return 0;
}

// Next token on the current line (tv_tok address, tv_tlen); 0 at line end.
fn tv_next() -> u64 {
    while tv_p < tv_len && tv_in[tv_p] == ' ' fuel 1099511627776 {
        tv_p = tv_p + 1;
    }
    if tv_p >= tv_len || tv_in[tv_p] == 10 {
        tv_tlen = 0;
        return 0;
    }
    let s = tv_p;
    while tv_p < tv_len && tv_in[tv_p] != ' ' && tv_in[tv_p] != 10 fuel 1099511627776 {
        tv_p = tv_p + 1;
    }
    tv_tok = tv_base + s;
    tv_tlen = tv_p - s;
    return 1;
}

fn tv_eol() -> u64 {
    while tv_p < tv_len && tv_in[tv_p] != 10 fuel 1099511627776 {
        tv_p = tv_p + 1;
    }
    if tv_p < tv_len {
        tv_p = tv_p + 1;
    }
    tv_line = tv_line + 1;
    return 0;
}

fn tv_hexv(c: u64) -> u64 {
    if c >= '0' && c <= '9' {
        return c - '0';
    }
    return c - 'a' + 10;
}

// The current token's hex bytes in a fresh buffer; length in tv_hl ('-' = empty).
var tv_hl: u64;

fn tv_hex() -> u64 {
    tv_next();
    if tv_tlen == 1 && load8(tv_tok) == '-' {
        tv_hl = 0;
        return arena_alloc(8);
    }
    let n = tv_tlen / 2;
    let b = arena_alloc(n + 8);
    let i = 0;
    while i < n fuel 1099511627776 {
        store8(b + i, tv_hexv(load8(tv_tok + 2 * i)) * 16 + tv_hexv(load8(tv_tok + 2 * i + 1)));
        i = i + 1;
    }
    tv_hl = n;
    return b;
}

fn tv_dec() -> u64 {
    tv_next();
    let v = 0;
    let i = 0;
    while i < tv_tlen fuel 32 {
        v = v * 10 + (load8(tv_tok + i) - '0');
        i = i + 1;
    }
    return v;
}

// Expected code token: "E<n>" -> n, "0" etc for R lines.
fn tv_is_err_tok() -> u64 {
    if tv_tlen > 0 && load8(tv_tok) == 'E' {
        return 1;
    }
    return 0;
}

fn tv_tok_dec(off: u64) -> u64 {
    let v = 0;
    let i = off;
    while i < tv_tlen fuel 32 {
        v = v * 10 + (load8(tv_tok + i) - '0');
        i = i + 1;
    }
    return v;
}

fn tv_failed(what: u64, got: u64, want: u64) -> u64 {
    tv_fail = tv_fail + 1;
    if tv_fail < 40 {
        put('F');
        put(' ');
        put_num(tv_line + 1);
        put(' ');
        put(what);
        put(' ');
        put_num(got);
        put(' ');
        put_num(want);
        put(10);
    }
    return 0;
}

fn tv_check(what: u64, got: u64, want: u64) -> u64 {
    if got == want {
        tv_ok = tv_ok + 1;
        return 1;
    }
    tv_failed(what, got, want);
    return 0;
}

fn tv_pool_tbl() -> u64 {
    let n = smv_len(tv_pool);
    let t = arena_alloc(16 * n + 16);
    let i = 0;
    while i < n fuel 1099511627776 {
        let r = smv_get(tv_pool, i);
        store64(t + 16 * i, load64(r));
        store64(t + 16 * i + 8, load64(r + 8));
        i = i + 1;
    }
    return t;
}

fn tv_line_r() -> u64 {
    let root = tv_hex();
    let want = tv_dec();
    let n = smv_len(tv_pool);
    let pool = smt_pool(tv_pool_tbl(), n);
    let e = smt_err;
    if e == 0 {
        tv_trie = smt_new();
        e = smt_build(tv_trie, root, pool);
    }
    tv_built = 0;
    if tv_check('R', e, want) == 1 && e == 0 {
        tv_built = 1;
    }
    // the same witness through WitnessDatabase::from_zone_state_witness
    let ze = zdb_init(root, tv_pool_tbl(), n, 0, 0);
    tv_check('W', ze, want);
    tv_zok = 0;
    tv_zpre = 0;
    if ze == 0 {
        tv_zok = 1;
        tv_zpre = 1;
    }
    return 0;
}

fn tv_line_a() -> u64 {
    let a = tv_hex();
    if tv_built == 0 {
        return 0;
    }
    let e = smt_account(tv_trie, a);
    if tv_zpre == 1 {
        let ze = zdb_basic(a);
        if e == 0 {
            if tv_check('w', ze, 0) == 1 {
                tv_check('y', zdb_exists, smt_acc_exists);
            }
        } else {
            tv_check('w', ze, ZDB_E_MPT + e);
        }
        e = smt_account(tv_trie, a);
    }
    tv_next();
    if tv_is_err_tok() == 1 {
        tv_check('A', e, tv_tok_dec(1));
        return 0;
    }
    if tv_tlen == 1 && load8(tv_tok) == 'N' {
        if tv_check('A', e, 0) == 1 {
            tv_check('a', smt_acc_exists, 0);
        }
        return 0;
    }
    let nonce = tv_tok_dec(0);
    let bal = tv_hex();
    let sr = tv_hex();
    let ch = tv_hex();
    if tv_check('A', e, 0) == 1 && tv_check('a', smt_acc_exists, 1) == 1 {
        tv_check('n', smt_acc_nonce, nonce);
        tv_check('b', srlp_eq(smt_acc_balance, bal, 32), 1);
        tv_check('r', srlp_eq(smt_acc_sroot, sr, 32), 1);
        tv_check('c', srlp_eq(smt_acc_code_hash, ch, 32), 1);
    }
    return 0;
}

fn tv_line_s() -> u64 {
    let a = tv_hex();
    let s = tv_hex();
    if tv_built == 0 {
        return 0;
    }
    let out = arena_alloc(32);
    let e = smt_storage(tv_trie, a, s, out);
    if tv_zpre == 1 {
        let zo = arena_alloc(32);
        let ze = zdb_storage(a, s, zo);
        if e == 0 {
            if tv_check('u', ze, 0) == 1 {
                tv_check('U', srlp_eq(zo, out, 32), 1);
            }
        } else {
            tv_check('u', ze, ZDB_E_MPT + e);
        }
    }
    tv_next();
    if tv_is_err_tok() == 1 {
        tv_check('S', e, tv_tok_dec(1));
        return 0;
    }
    tv_p = tv_p - tv_tlen;
    let v = tv_hex();
    if tv_check('S', e, 0) == 1 {
        tv_check('v', srlp_eq(out, v, 32), 1);
    }
    return 0;
}

fn tv_line_d() -> u64 {
    let a = tv_hex();
    if tv_built == 0 {
        return 0;
    }
    if tv_diff == 0 {
        smt_upd_begin(tv_trie);
        if tv_zok == 1 {
            zdb_diff_begin();
        }
        tv_diff = 1;
    }
    tv_zpre = 0;
    tv_next();
    if tv_tlen == 1 && load8(tv_tok) == 'N' {
        smt_upd_account(tv_trie, a, 0, 0, 0, 0);
        if tv_zok == 1 {
            let z = arena_alloc(32);
            zdb_diff_account(a, 0, 0, z, z, 0);
        }
        return 0;
    }
    let nonce = tv_tok_dec(0);
    let bal = tv_hex();
    let ch = tv_hex();
    smt_upd_account(tv_trie, a, 1, nonce, bal, ch);
    if tv_zok == 1 {
        zdb_diff_account(a, 1, nonce, bal, ch, 0);
    }
    return 0;
}

fn tv_line_k() -> u64 {
    let a = tv_hex();
    let s = tv_hex();
    let v = tv_hex();
    if tv_built == 0 {
        return 0;
    }
    smt_upd_storage(tv_trie, a, s, v);
    if tv_zok == 1 {
        zdb_diff_storage(a, s, v);
    }
    return 0;
}

fn tv_line_x() -> u64 {
    if tv_built == 0 {
        return 0;
    }
    if tv_diff == 0 {
        smt_upd_begin(tv_trie);
    }
    tv_diff = 0;
    let out = arena_alloc(32);
    let e = smt_upd_root(tv_trie, out);
    if tv_zok == 1 {
        let zo = arena_alloc(32);
        let ze = zdb_state_root(zo);
        tv_check('Z', ze, e);
        if ze == 0 && e == 0 {
            tv_check('z', srlp_eq(zo, out, 32), 1);
        } else {
            tv_zok = 0;
        }
    }
    tv_next();
    if tv_is_err_tok() == 1 {
        tv_check('X', e, tv_tok_dec(1));
        tv_built = 0;
        return 0;
    }
    tv_p = tv_p - tv_tlen;
    let r = tv_hex();
    if tv_check('X', e, 0) == 1 {
        if tv_check('x', srlp_eq(out, r, 32), 1) == 0 {
            tv_built = 0;
        }
    } else {
        tv_built = 0;
    }
    return 0;
}

fn tv_line_h() -> u64 {
    let h = tv_hex();
    let hl = tv_hl;
    let want = tv_dec();
    let hash = tv_hex();
    let rec = sh_new();
    let e = sh_decode(h, hl, rec);
    let got = 0;
    if e != 0 {
        got = 1;
    }
    if tv_check('H', got, want) == 1 && got == 0 {
        let out = arena_alloc(32);
        sh_hash(rec, out);
        tv_check('h', srlp_eq(out, hash, 32), 1);
        let enc = arena_alloc(sh_max_len(rec));
        let n = sh_encode(rec, enc);
        if tv_check('l', n, hl) == 1 {
            tv_check('e', srlp_eq(enc, h, hl), 1);
        }
    }
    return 0;
}

fn main() -> u64 {
    tv_read();
    tv_pool = smv_new();
    while tv_p < tv_len fuel 1099511627776 {
        let c = tv_in[tv_p];
        tv_p = tv_p + 1;
        if c == 'T' {
            tv_pool = smv_new();
            tv_built = 0;
            tv_diff = 0;
        } else if c == 'P' {
            let b = tv_hex();
            let r = arena_alloc(16);
            store64(r, b);
            store64(r + 8, tv_hl);
            smv_push(tv_pool, r);
        } else if c == 'R' {
            tv_line_r();
        } else if c == 'A' {
            tv_line_a();
        } else if c == 'S' {
            tv_line_s();
        } else if c == 'D' {
            tv_line_d();
        } else if c == 'K' {
            tv_line_k();
        } else if c == 'X' {
            tv_line_x();
        } else if c == 'Z' {
            tv_dump();
        } else if c == 'H' {
            tv_line_h();
        }
        tv_eol();
    }
    put('o');
    put('k');
    put(' ');
    put_num(tv_ok);
    put(' ');
    put('f');
    put('a');
    put('i');
    put('l');
    put(' ');
    put_num(tv_fail);
    put(10);
    flush();
    return 0;
}

fn tv_dump_node(n: u64, depth: u64) -> u64 {
    let i = 0;
    while i < depth fuel 200 {
        put(' ');
        i = i + 1;
    }
    let t = load64(n + SMN_TYPE);
    put('0' + t);
    put(' ');
    put('0' + load64(n + SMN_STATE));
    put(' ');
    put_num(load64(n + SMN_RLEN));
    put(' ');
    let kl = load64(n + SMN_KLEN);
    put_num(kl);
    put(':');
    i = 0;
    while i < kl fuel 200 {
        let c = load8(n + SMN_KEY + i);
        if c < 10 {
            put('0' + c);
        } else {
            put('a' + c - 10);
        }
        i = i + 1;
    }
    if t == SMT_T_LEAF {
        put(' ');
        put('v');
        put_num(load64(n + SMN_VLEN));
    }
    put(10);
    if t == SMT_T_BRANCH {
        i = 0;
        while i < 16 fuel 16 {
            let c = smt_child(n, i);
            if c != 0 {
                let j = 0;
                while j < depth + 1 fuel 200 {
                    put(' ');
                    j = j + 1;
                }
                put('[');
                if i < 10 {
                    put('0' + i);
                } else {
                    put('a' + i - 10);
                }
                put(']');
                put(10);
                tv_dump_node(c, depth + 2);
            }
            i = i + 1;
        }
    }
    return 0;
}

fn tv_dump() -> u64 {
    if tv_built == 0 {
        return 0;
    }
    put('=');
    put(10);
    tv_dump_node(load64(tv_trie), 0);
    let m = load64(tv_trie + 8);
    let cap = shm_cap(m);
    let i = 0;
    while i < cap fuel 1099511627776 {
        let e = shm_entry(m, i);
        if e != 0 && load64(e + 16) == 1 {
            put('s');
            put(' ');
            put_num(load8(e + 24));
            put(10);
            tv_dump_node(load64(e + 8), 1);
        }
        i = i + 1;
    }
    return 0;
}
@legacy;
