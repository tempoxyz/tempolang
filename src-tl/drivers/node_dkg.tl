// T15 boundary DKG check driver (node/dkg.tl), for tests/node/dkg/run.sh.
// Build: rt.tl node/hex.tl crypto/keccak.tl crypto/keccak_f.tl
// crypto/sha512.tl crypto/ed25519.tl, the BLS12-381 MinSig files,
// node/iface.tl node/dkg.tl drivers/node_dkg.tl.
//
// Reads vectors on stdin, one case per V line:
//   V <name> <number> <epoch length>
//   E <extra data hex>
//   S <address> <slot> <value>     ValidatorConfigV2 storage at number - 1
//   M <mutation>                   applied to the extra data before the
//                                  check: epoch (epoch + 1), drop (the last
//                                  next player removed), flip (bit 7 of byte
//                                  31 of the first next player: the same
//                                  point with x negated), swap (the first
//                                  two next players swapped), full
//                                  (is_next_full_dkg flipped), trail (a zero
//                                  byte appended), trunc (the last byte
//                                  removed), g2 (bit 0 of x.c1's last byte
//                                  of the first polynomial coefficient)
//   P <sock|ip> <0|1> <text>       a SocketAddr / IpAddr parse and its
//                                  expected result
// and prints per case
//   dkg <name> number=<N> epoch=<E> players=<P> expected=<X> full=<F>
//     result=ok|skip|unavailable|reject:<decode|epoch|players|full|state>
// (E, P and F as decoded, X the expected next players; skip: not a
// boundary, or V2 not initialized at the parent), per P line that fails
// "parse <sock|ip> <text> FAIL", and at the end
// "dkg cases=<n> parse=<n> parse_fail=<n>". A slot the case lacks reads as
// unavailable; with the argument need it reads as zero and prints
// "N <slot>" instead (tests/node/dkg/fetch.sh fetches those).

const ND_MAXS = 8192;
var nd_arg: [u8; 64];
var nd_need: u64;
var nd_st: u64;          // stored slots: 32-byte slot, 32-byte value
@capacity(ND_MAXS, fatal) var nd_ns: u64;
var nd_extra: u64;
var nd_xl: u64;
var nd_tmp: u64;
var nd_name: u64;        // case name: start in src
var nd_namee: u64;       // and end
var nd_num: u64;
var nd_el: u64;
var nd_have: u64;
var nd_mut: u64;         // mutation: start in src (0: none)
var nd_mute: u64;
var nd_cases: u64;
var nd_parse: u64;
var nd_parse_bad: u64;
var nd_p: u64;           // input position
var nd_lbl: [u8; 128] = "number epoch players expected full result decode epoch players full state ok skip unavailable dkg cases parse parse_fail ";
const NDL_REJ = 6;
const NDL_OK = 11;

fn nd_word(k: u64) -> u64 {
    let i = 0;
    while k > 0 fuel 128 {
        if nd_lbl[i] == ' ' {
            k = k - 1;
        }
        i = i + 1;
    }
    while nd_lbl[i] != ' ' fuel 128 {
        put(nd_lbl[i]);
        i = i + 1;
    }
    return 0;
}

// " <label k>=<v>"
fn nd_kv(k: u64, v: u64) -> u64 {
    put(' ');
    nd_word(k);
    put('=');
    put_num(v);
    return 0;
}

// node/dkg.tl reads state through exec/tempo.tl's tp_if_sload, which this
// build does not link.
@trusted("the test driver's stand-in for exec/tempo.tl's tp_if_sload: this file's state_sload over the vector's slot table") fn tp_if_sload(addr20: u64, slot32: u64, out32: u64) -> u64 {
    return state_sload(addr20, slot32, out32);
}

fn state_sload(addr20: u64, slot32: u64, out32: u64) -> u64 {
    let i = 0;
    while i < nd_ns fuel ND_MAXS {
        if dkg_cmp(nd_st + 64 * i, slot32) == 1 {
            hd_copy(out32, nd_st + 64 * i + 32, 32);
            return IF_OK;
        }
        i = i + 1;
    }
    dkg_u64_32(out32, 0);
    if nd_need == 1 {
        put('N');
        put(' ');
        put('0');
        put('x');
        put_hex(slot32, 32);
        put(10);
        return IF_OK;
    }
    return IF_UNAVAILABLE;
}

fn nd_sp() -> u64 {
    while nd_p < len && src[nd_p] == ' ' fuel MAX_SRC {
        nd_p = nd_p + 1;
    }
    return 0;
}

fn nd_eol() -> u64 {
    while nd_p < len && src[nd_p] != 10 fuel MAX_SRC {
        nd_p = nd_p + 1;
    }
    return 0;
}

fn nd_dec() -> u64 {
    nd_sp();
    let v = 0;
    let n = 0;
    while n < 21 && nd_p < len && src[nd_p] >= '0' && src[nd_p] <= '9' fuel 21 {
        v = v * 10 + src[nd_p] - '0';
        nd_p = nd_p + 1;
        n = n + 1;
    }
    return v;
}

// A token's start; nd_p ends past it.
fn nd_tok() -> u64 {
    nd_sp();
    let s = nd_p;
    while nd_p < len && src[nd_p] != ' ' && src[nd_p] != 10 fuel MAX_SRC {
        nd_p = nd_p + 1;
    }
    return s;
}

// A hex token (optional 0x) into dst: right-aligned in a zeroed 32-byte
// word when word = 1. Returns its byte count.
fn nd_hex(dst: u64, word: u64) -> u64 {
    let s = nd_tok();
    if nd_p - s >= 2 && src[s] == '0' && src[s + 1] == 'x' {
        s = s + 2;
    }
    let nb = (nd_p - s) / 2;
    if word == 1 {
        dkg_u64_32(dst, 0);
        if nb > 32 {
            exit(5);
        }
        dst = dst + 32 - nb;
    }
    let i = 0;
    while i < nb fuel 16777216 {
        let h = hex_val(src[s + 2 * i]);
        let l = hex_val(src[s + 2 * i + 1]);
        if h > 15 || l > 15 {
            exit(5);
        }
        store8(dst + i, h * 16 + l);
        i = i + 1;
    }
    return nb;
}

// UInt LEB128 of v at p: its length.
fn nd_leb(p: u64, v: u64) -> u64 {
    let n = 0;
    while 1 fuel 10 {
        let b = v & 127;
        v = v >> 7;
        if v == 0 {
            store8(p + n, b);
            return n + 1;
        }
        store8(p + n, b | 128);
        n = n + 1;
    }
    return n;
}

// The M mutation (src[nd_mut..nd_mute]) on nd_extra.
fn nd_mutate() -> u64 {
    if nd_mut == 0 {
        return 0;
    }
    let c = src[nd_mut];
    let d = src[nd_mut + 1];
    let e = src[nd_mut + 2];
    if c == 't' && e == 'a' {
        store8(nd_extra + nd_xl, 0);
        nd_xl = nd_xl + 1;
        return 0;
    }
    if c == 't' && e == 'u' {
        nd_xl = nd_xl - 1;
        return 0;
    }
    if dkg_decode(nd_extra, nd_xl) != 0 {
        exit(6);
    }
    if c == 'e' {
        let n = nd_leb(nd_tmp, dkg_epoch + 1);
        hd_copy(nd_tmp + n, nd_extra + dkg_ep_len, nd_xl - dkg_ep_len);
        nd_xl = nd_xl - dkg_ep_len + n;
        hd_copy(nd_extra, nd_tmp, nd_xl);
        return 0;
    }
    if c == 'd' {
        hd_copy(nd_tmp, nd_extra, dkg_np_cnt_at);
        let at = dkg_np_cnt_at + nd_leb(nd_tmp + dkg_np_cnt_at, dkg_np - 1);
        hd_copy(nd_tmp + at, nd_extra + dkg_np_at, 32 * (dkg_np - 1));
        at = at + 32 * (dkg_np - 1);
        hd_copy(nd_tmp + at, nd_extra + dkg_full_at, nd_xl - dkg_full_at);
        nd_xl = at + nd_xl - dkg_full_at;
        hd_copy(nd_extra, nd_tmp, nd_xl);
        return 0;
    }
    if c == 'f' && d == 'l' {
        let a = nd_extra + dkg_np_at + 31;
        store8(a, load8(a) ^ 128);
        return 0;
    }
    if c == 's' {
        let a = nd_extra + dkg_np_at;
        hd_copy(nd_tmp, a, 32);
        hd_copy(a, a + 32, 32);
        hd_copy(a + 32, nd_tmp, 32);
        return 0;
    }
    if c == 'g' {
        // the last byte of x.c1 of the first public polynomial coefficient
        // (count < 128: one varint byte)
        let a = nd_extra + dkg_ep_len + 32 + 1 + 4 + 1 + 47;
        store8(a, load8(a) ^ 1);
        return 0;
    }
    if c == 'f' && d == 'u' {
        store8(nd_extra + dkg_full_at, load8(nd_extra + dkg_full_at) ^ 1);
        return 0;
    }
    exit(7);
    return 0;
}

fn nd_run() -> u64 {
    if nd_have == 0 {
        return 0;
    }
    nd_have = 0;
    nd_mutate();
    let r = dkg_boundary_check(nd_num, nd_el, nd_extra, nd_xl);
    nd_ns = 0;
    nd_mut = 0;
    if nd_need == 1 {
        return 0;
    }
    nd_cases = nd_cases + 1;
    nd_word(14);
    put(' ');
    put_src(nd_name, nd_namee);
    nd_kv(0, nd_num);
    nd_kv(1, dkg_epoch);
    nd_kv(2, dkg_np);
    nd_kv(3, dkg_exp_n);
    nd_kv(4, dkg_full);
    put(' ');
    nd_word(5);
    put('=');
    if r == DKG_OK {
        if dkg_ran == 1 {
            nd_word(NDL_OK);
        } else {
            nd_word(NDL_OK + 1);
        }
    } else if r == DKG_REJECT {
        put('r');
        put('e');
        put('j');
        put('e');
        put('c');
        put('t');
        put(':');
        nd_word(NDL_REJ + dkg_reason - 1);
    } else {
        nd_word(NDL_OK + 2);
    }
    put(10);
    return r;
}

// P <sock|ip> <0|1> <text>
fn nd_parse_line() -> u64 {
    let k = nd_tok();
    let want = nd_dec();
    let s = nd_tok();
    let got = 0;
    if src[k] == 's' {
        got = dkg_sock_ok(bufaddr(src) + s, nd_p - s);
    } else {
        got = dkg_ip_ok(bufaddr(src) + s, nd_p - s);
    }
    nd_parse = nd_parse + 1;
    if got != want {
        nd_parse_bad = nd_parse_bad + 1;
        if nd_need == 0 {
            put_src(k, k + 3);
            put(' ');
            put_src(s, nd_p);
            put(' ');
            put('F');
            put('A');
            put('I');
            put('L');
            put(10);
        }
    }
    return 0;
}

fn main() -> u64 {
    if argc() > 1 {
        argv(1, nd_arg, 0, 63);
        if nd_arg[0] == 'n' {
            nd_need = 1;
        }
    }
    dkg_init();
    nd_st = arena_alloc(64 * ND_MAXS);
    nd_extra = arena_alloc(1048576);
    nd_tmp = arena_alloc(1048576);
    read_all();
    nd_p = 0;
    while nd_p < len fuel 16777216 {
        nd_sp();
        if nd_p >= len {
            break;
        }
        let c = src[nd_p];
        nd_p = nd_p + 1;
        if c == 'V' {
            nd_run();
            nd_name = nd_tok();
            nd_namee = nd_p;
            nd_num = nd_dec();
            nd_el = nd_dec();
            nd_have = 1;
            nd_xl = 0;
        } else if c == 'E' {
            nd_xl = nd_hex(nd_extra, 0);
        } else if c == 'S' {
            nd_tok();
            if nd_ns >= ND_MAXS {
                exit(8);
            }
            nd_hex(nd_st + 64 * nd_ns, 1);
            nd_hex(nd_st + 64 * nd_ns + 32, 1);
            nd_ns = nd_ns + 1;
        } else if c == 'M' {
            nd_mut = nd_tok();
            nd_mute = nd_p;
        } else if c == 'P' {
            nd_parse_line();
        }
        nd_eol();
        if nd_p < len {
            nd_p = nd_p + 1;
        }
    }
    nd_run();
    if nd_need == 0 {
        nd_word(14);
        nd_kv(15, nd_cases);
        nd_kv(16, nd_parse);
        nd_kv(17, nd_parse_bad);
        put(10);
    }
    flush();
    if nd_parse_bad != 0 {
        return 1;
    }
    return 0;
}
@legacy;
