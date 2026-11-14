// tl-store trie driver: reads the line format of src-tl/store/drivers/
// trie_vec.tl and genesis_vec.tl on stdin and checks every root.
//
//   T <name>        start a test (entries reset)
//   S               secure trie: keys are hashed with keccak-256
//   P <key> <val>   put (hex, optional 0x; an empty value deletes)
//   D <key>         delete
//   A <addr> <nonce> <balance> <code|->   an account (hex); K lines follow
//   K <slot> <value>                      a storage slot of the last account
//   R <root>        compute the root and compare (32-byte hex)
//
// Prints "FAIL <name> got <root> want <root>" per mismatch and a final
// "trie passed=<p> of=<n>". Exit 0 iff every root matched.

var mv_secure: u64;
var mv_mark: u64;
var mv_acct: u64;
var mv_pass: u64;
var mv_total: u64;
var mv_hb: u64;
var mv_ab: u64;
var mv_ekh: u64;

fn mv_add(kl: u64, vl: u64) -> u64 {
    if mv_secure == 1 {
        st_keccak256(mv_kb, kl, mv_hb);
        mpt_put(mv_hb, 32, mv_vb, vl);
    } else {
        mpt_put(mv_kb, kl, mv_vb, vl);
    }
    return 0;
}

// Left-pad the current hex token into a 32-byte big-endian word at dst.
fn mv_word(dst: u64) -> u64 {
    let n = mv_unhex(mv_ab + 3072);
    if n > 32 {
        exit(6);
    }
    let i = 0;
    while i < 32 fuel 32 {
        store8(dst + i, 0);
        i = i + 1;
    }
    rlp_copy(dst + 32 - n, mv_ab + 3072, n);
    return 0;
}

fn mv_start(s: u64, e: u64) -> u64 {
    mpt_truncate(0);
    mv_name_s = s;
    mv_name_e = e;
    mv_secure = 0;
    mv_acct = 0;
    mv_mark = mpt_mark();
    return 0;
}

fn main() -> u64 {
    sr_init();
    mv_kb = arena_alloc(4194304);
    mv_vb = arena_alloc(4194304);
    mv_hb = arena_alloc(64);
    mv_ab = arena_alloc(4096);
    mv_read_all();
    mv_start(0, 0);
    while mv_pos < mv_len fuel 1099511627776 {
        let ls = mv_pos;
        let n = mv_tok();
        if n == 0 {
            mv_eol();
            continue;
        }
        let c = mv_in[mv_tok_s];
        if c == 'T' {
            mv_skip_sp();
            let s = mv_pos;
            mv_eol();
            let e = mv_pos;
            while e > s fuel 1099511627776 {
                if mv_in[e - 1] != '\n' && mv_in[e - 1] != '\r' {
                    break;
                }
                e = e - 1;
            }
            mv_start(s, e);
            continue;
        }
        if c == 'S' {
            mv_secure = 1;
        } else if c == 'P' {
            mv_tok();
            let kl = mv_unhex(mv_kb);
            mv_tok();
            let vl = mv_unhex(mv_vb);
            mv_add(kl, vl);
        } else if c == 'D' {
            mv_tok();
            let kl = mv_unhex(mv_kb);
            mv_add(kl, 0);
        } else if c == 'A' {
            if mv_acct == 0 {
                sr_begin();
                mv_acct = 1;
            }
            mv_tok();
            if mv_unhex(mv_ab) != 20 {
                exit(5);
            }
            mv_tok();
            mv_word(mv_ab + 32);
            let i = 0;
            while i < 24 fuel 24 {
                if load8(mv_ab + 32 + i) != 0 {
                    exit(6);
                }
                i = i + 1;
            }
            let nonce = load8(mv_ab + 56);
            i = 1;
            while i < 8 fuel 8 {
                nonce = (nonce << 8) | load8(mv_ab + 56 + i);
                i = i + 1;
            }
            mv_tok();
            mv_word(mv_ab + 64);
            mv_tok();
            let cl = mv_unhex(mv_kb);
            if cl == 0 && mv_ekh == 1 {
                rlp_copy(mv_ab + 96, mv_ab + 224, 32);
            } else {
                st_keccak256(mv_kb, cl, mv_ab + 96);
            }
            if cl == 0 && mv_ekh == 0 {
                // keccak of empty code, kept for the next code-less account
                rlp_copy(mv_ab + 224, mv_ab + 96, 32);
                mv_ekh = 1;
            }
            sr_account(mv_ab, nonce, mv_ab + 64, mv_ab + 96);
        } else if c == 'K' {
            if mv_acct == 0 {
                exit(7);
            }
            mv_tok();
            mv_word(mv_ab + 128);
            mv_tok();
            mv_word(mv_ab + 160);
            sr_slot(mv_ab + 128, mv_ab + 160);
        } else if c == 'R' {
            mv_tok();
            let wl = mv_unhex(mv_kb);
            if mv_acct == 1 {
                sr_root(mv_hb);
                mv_acct = 0;
            } else {
                mpt_root(mv_mark, mv_hb);
            }
            mv_total = mv_total + 1;
            let ok = 0;
            if wl == 32 {
                ok = 1;
                let i = 0;
                while i < 32 fuel 32 {
                    if load8(mv_kb + i) != load8(mv_hb + i) {
                        ok = 0;
                    }
                    i = i + 1;
                }
            }
            if ok == 1 {
                mv_pass = mv_pass + 1;
            } else {
                mv_put('F'); mv_put('A'); mv_put('I'); mv_put('L'); mv_put(' ');
                mv_puts(mv_name_s, mv_name_e);
                mv_put(' '); mv_put('g'); mv_put('o'); mv_put('t'); mv_put(' ');
                mv_hexout(mv_hb, 32);
                mv_put(' '); mv_put('w'); mv_put('a'); mv_put('n'); mv_put('t'); mv_put(' ');
                mv_hexout(mv_kb, wl);
                mv_put('\n');
            }
            mpt_truncate(0);
            mv_mark = mpt_mark();
        } else {
            exit(10);
        }
        mv_eol();
    }
    mv_put('t'); mv_put('r'); mv_put('i'); mv_put('e'); mv_put(' ');
    mv_put('p'); mv_put('a'); mv_put('s'); mv_put('s'); mv_put('e'); mv_put('d'); mv_put('=');
    mv_num(mv_pass);
    mv_put(' '); mv_put('o'); mv_put('f'); mv_put('=');
    mv_num(mv_total);
    mv_put('\n');
    mv_flush();
    if mv_pass == mv_total {
        return 0;
    }
    return 1;
}

@legacy;
