// Stateless state root check: replays each block's
// state diff onto the parent's witness trie and compares the root with the
// header. Built from rt.tl node/hex.tl, crypto (keccak256), node/vectors.tl,
// node/iface.tl, node/witness.tl, node/state_store.tl, this file. Reads the
// lines of node/fetch_state.sh on stdin:
//   B <number> <hash> <ntx>      starts a block (T/F/A/S lines are skipped
//                                or loaded as prestate)
//   W <rlp node hex>             witness trie node (parent state)
//   H <parent state root> <state root> <parent hash>
//   X <addr> <balance32> <nonce> <code hex>   account after the block
//   Y <addr> <slot32> <value32>                slot after the block
//   Z <addr>                                   account destroyed
//   R <raw block>                end of the block: root check
// plus the EIP-2935 history write (slot (N-1) % 8191 := parent hash) that
// system calls make and traces do not show. Prints "state_bad <n>" for a
// mismatch and a summary line.

var sr_num: u64;
var sr_have_h: u64;
var sr_proot: u64;
var sr_root: u64;
var sr_phash: u64;
var sr_out: u64;
var sr_a: u64;
var sr_b: u64;
var sr_c: u64;
var sr_h2935: u64;
var n_st_blocks: u64;
var n_st_ok: u64;
var n_st_bad: u64;
var n_st_unavail: u64;
var n_st_noh: u64;
var sr_hs: [u8; 48] = "0000f90827f1c53a10cb7a02335b175320002935";

fn sr_put_hex(p: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 64 {
        let b = load8(p + i);
        put(hex_digit(b >> 4));
        put(hex_digit(b & 15));
        i = i + 1;
    }
    return 0;
}

fn hex_digit(v: u64) -> u64 {
    if v < 10 {
        return '0' + v;
    }
    return 'a' + v - 10;
}

fn sr_begin() -> u64 {
    state_begin_block(sr_num, sr_proot);
    // EIP-2935: history storage slot (N-1) % 8191 := parent hash
    sv_zero(sr_c, 32);
    let k = (sr_num - 1) % 8191;
    store8(sr_c + 30, (k >> 8) & 255);
    store8(sr_c + 31, k & 255);
    state_sstore(sr_h2935, sr_c, sr_phash);
    return 0;
}

fn main() -> u64 {
    read_in();
    sr_proot = arena_alloc(32);
    sr_root = arena_alloc(32);
    sr_phash = arena_alloc(32);
    sr_out = arena_alloc(32);
    sr_a = arena_alloc(64);
    sr_b = arena_alloc(64);
    sr_c = arena_alloc(1048576);
    sr_h2935 = arena_alloc(32);
    tmp = arena_alloc(64);
    // 0x0000F90827F1C53a10cb7A02335B175320002935
    let i = 0;
    while i < 20 fuel 20 {
        store8(sr_h2935 + i, hex_val(sr_hs[2 * i]) * 16 + hex_val(sr_hs[2 * i + 1]));
        i = i + 1;
    }
    let begun = 0;
    while 1 fuel 100000000 {
        let tag = get_tag();
        if tag == 0 {
            break;
        }
        if tag == 'B' {
            sr_num = get_dec();
            get_hex(tmp, 64);
            get_dec();
            prestate_reset();
            sr_have_h = 0;
            begun = 0;
        } else if tag == 'A' {
            get_hex(sr_a, 64);
            get_hex(sr_b, 64);
            let nn = get_dec();
            let cl = get_hex(sr_c, 1048576);
            prestate_account(sr_a, sr_b, nn, sr_c, cl);
        } else if tag == 'S' {
            get_hex(sr_a, 64);
            get_hex(sr_b, 64);
            get_hex(sr_c, 1048576);
            prestate_slot(sr_a, sr_b, sr_c);
        } else if tag == 'W' {
            let n = get_hex(sr_c, 1048576);
            witness_node(sr_c, n);
        } else if tag == 'H' {
            get_hex(sr_proot, 32);
            get_hex(sr_root, 32);
            get_hex(sr_phash, 32);
            sr_have_h = 1;
            sr_begin();
            begun = 1;
        } else if tag == 'X' {
            get_hex(sr_a, 64);
            get_hex(sr_b, 64);
            let nn = get_dec();
            let cl = get_hex(sr_c, 1048576);
            keccak256(sr_c, cl, tmp);
            state_set_account(sr_a, nn, sr_b, tmp);
        } else if tag == 'Y' {
            get_hex(sr_a, 64);
            get_hex(sr_b, 64);
            get_hex(tmp, 64);
            state_sstore(sr_a, sr_b, tmp);
        } else if tag == 'Z' {
            get_hex(sr_a, 64);
            state_destroy(sr_a);
        } else if tag == 'R' {
            skip_line();
            n_st_blocks = n_st_blocks + 1;
            if begun == 0 {
                n_st_noh = n_st_noh + 1;
            } else {
                let r = state_root(sr_out);
                if r != IF_OK {
                    // one line per missing collapse sibling (or one bare
                    // line): "state_unavailable <n> <misses> <addr> <1 storage
                    // | 0 account trie> <nibble path>"
                    n_st_unavail = n_st_unavail + 1;
                    let nk = wt_need_n;
                    if nk > WT_NEEDS {
                        nk = WT_NEEDS;
                    }
                    let k = 0;
                    while k < nk || (k == 0 && nk == 0) fuel WT_NEEDS {
                        put_str_unavail();
                        put_num(sr_num);
                        put(' ');
                        put_num(wt_missing);
                        if nk > 0 {
                            put(' ');
                            sr_put_hex(sv_addr + (wt_need_t[k] / 2) * 20, 20);
                            put(' ');
                            put_num(wt_need_t[k] % 2);
                            put(' ');
                            let np = wt_need + 64 * k;
                            let q = 0;
                            while q < wt_need_l[k] fuel 64 {
                                put(hex_digit(load8(np + q)));
                                q = q + 1;
                            }
                        }
                        put('\n');
                        k = k + 1;
                    }
                } else if mem_eq(sr_out, sr_root, 32) == 1 {
                    n_st_ok = n_st_ok + 1;
                } else {
                    n_st_bad = n_st_bad + 1;
                    put_str_bad();
                    put_num(sr_num);
                    put(' ');
                    sr_put_hex(sr_out, 32);
                    put(' ');
                    sr_put_hex(sr_root, 32);
                    put('\n');
                }
            }
            flush();
        } else {
            skip_line();
        }
    }
    put_str_sum();
    put_num(n_st_blocks);
    put_str_ok();
    put_num(n_st_ok);
    put_str_bad2();
    put_num(n_st_bad);
    put_str_un2();
    put_num(n_st_unavail);
    put_str_noh();
    put_num(n_st_noh);
    put('\n');
    flush();
    return 0;
}

var sr_words: [u8; 128] = "state_bad |state_unavailable |state blocks=| matched=| bad=| unavailable=| no_header=|";

fn sr_word(k: u64) -> u64 {
    let i = 0;
    while k > 0 fuel 128 {
        if sr_words[i] == '|' {
            k = k - 1;
        }
        i = i + 1;
    }
    while sr_words[i] != '|' fuel 128 {
        put(sr_words[i]);
        i = i + 1;
    }
    return 0;
}

fn put_str_bad() -> u64 { return sr_word(0); }
fn put_str_unavail() -> u64 { return sr_word(1); }
fn put_str_sum() -> u64 { return sr_word(2); }
fn put_str_ok() -> u64 { return sr_word(3); }
fn put_str_bad2() -> u64 { return sr_word(4); }
fn put_str_un2() -> u64 { return sr_word(5); }
fn put_str_noh() -> u64 { return sr_word(6); }

@legacy;
