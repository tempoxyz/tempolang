// RLP vector driver: reads lines on stdin
//   T <name>   names the next vector
//   V <hex>    valid canonical RLP: must decode (rlp_check) and re-encode
//              to the same bytes through the encoders
//   X <hex>    invalid RLP: rlp_check must reject it
//   I <tree>   the encoder input of the next V line: hex byte strings ('-'
//              empty) and '[' ... ']' lists; the encoders must produce V
// Prints "FAIL <name> ..." per failure and "rlp passed=<p> of=<n>".

var rv_tmp: u64;
var rv_tp: u64;

// Re-encode the item buf[off..end) at out from its decoded parts.
fn rv_reenc(buf: u64, off: u64, end: u64, out: u64, cap: u64) -> u64 {
    if rlp_hdr(buf + off, buf + end) != 0 {
        exit(20);
    }
    if rd_list == 0 {
        return rlp_put_bytes_s(out, cap, 0, rd_off, rd_len);
    }
    let p = rd_off - buf;
    let pe = rd_end - buf;
    let save = rv_tp;
    let pay = rv_tp;
    let pcap = (pe - p) + 16;
    rv_tp = rv_tp + pcap;
    let w = 0;
    while p < pe fuel 1099511627776 {
        if rlp_hdr(buf + p, buf + pe) != 0 {
            exit(21);
        }
        let nx = rd_end - buf;
        if w > pcap {
            exit(24);
        }
        w = w + rv_reenc(buf, p, nx, pay + w, pcap - w);
        p = nx;
    }
    let h = rlp_put_hdr_s(out, cap, 0, 0xc0, w);
    rlp_copy(out + h, pay, w);
    rv_tp = save;
    return h + w;
}

var rv_ienc: u64;
var rv_il: u64;
var rv_have_i: u64;

// Encode the tree whose first token is current (mv_tok_s..mv_tok_e) at out.
fn rv_enc_tree(out: u64, cap: u64, depth: u64) -> u64 {
    if depth > 1024 {
        exit(22);
    }
    if mv_tok_e - mv_tok_s == 1 && mv_in[mv_tok_s] == '[' {
        let save = rv_tp;
        let pay = rv_tp;
        rv_tp = rv_tp + 1048576;
        let w = 0;
        while 1 fuel 1099511627776 {
            if mv_tok() == 0 {
                exit(23);
            }
            if mv_tok_e - mv_tok_s == 1 && mv_in[mv_tok_s] == ']' {
                break;
            }
            if w > 1048576 {
                exit(24);
            }
            w = w + rv_enc_tree(pay + w, 1048576 - w, depth + 1);
        }
        let h = rlp_put_hdr_s(out, cap, 0, 0xc0, w);
        rlp_copy(out + h, pay, w);
        rv_tp = save;
        return h + w;
    }
    let save2 = rv_tp;
    let b = rv_tp;
    let n = mv_unhex(b);
    rv_tp = rv_tp + n + 8;
    let w2 = rlp_put_bytes_s(out, cap, 0, b, n);
    rv_tp = save2;
    return w2;
}

fn main() -> u64 {
    mv_kb = arena_alloc(4194304);
    mv_vb = arena_alloc(4194304);
    rv_tmp = arena_alloc(67108864);
    rv_ienc = arena_alloc(4194304);
    mv_read_all();
    let pass = 0;
    let total = 0;
    while mv_pos < mv_len fuel 1099511627776 {
        let n = mv_tok();
        if n == 0 {
            mv_eol();
            continue;
        }
        let c = mv_in[mv_tok_s];
        if c == 'T' {
            mv_skip_sp();
            mv_name_s = mv_pos;
            mv_eol();
            mv_name_e = mv_pos - 1;
            continue;
        }
        mv_tok();
        if c == 'I' {
            rv_tp = rv_tmp;
            rv_il = rv_enc_tree(rv_ienc, 4194304, 0);
            rv_have_i = 1;
            mv_eol();
            continue;
        }
        let l = mv_unhex(mv_kb);
        let e = rlp_check(mv_kb, 0, l);
        let ok = 0;
        if c == 'V' {
            if e == 0 {
                rv_tp = rv_tmp;
                let w = rv_reenc(mv_kb, 0, l, mv_vb, 4194304);
                if rv_have_i == 1 {
                    if rv_il != l {
                        w = l + 1;
                    } else {
                        let k = 0;
                        while k < l fuel 1099511627776 {
                            if load8(rv_ienc + k) != load8(mv_kb + k) {
                                w = l + 1;
                            }
                            k = k + 1;
                        }
                    }
                }
                if w == l {
                    ok = 1;
                    let i = 0;
                    while i < l fuel 1099511627776 {
                        if load8(mv_kb + i) != load8(mv_vb + i) {
                            ok = 0;
                        }
                        i = i + 1;
                    }
                }
            }
        } else if c == 'X' {
            if e != 0 {
                ok = 1;
            }
        } else {
            exit(10);
        }
        rv_have_i = 0;
        total = total + 1;
        if ok == 1 {
            pass = pass + 1;
        } else {
            mv_put('F'); mv_put('A'); mv_put('I'); mv_put('L'); mv_put(' ');
            mv_puts(mv_name_s, mv_name_e);
            mv_put(' '); mv_put(c); mv_put(' '); mv_put('e'); mv_put('=');
            mv_num(e);
            mv_put('\n');
        }
        mv_eol();
    }
    mv_put('r'); mv_put('l'); mv_put('p'); mv_put(' ');
    mv_put('p'); mv_put('a'); mv_put('s'); mv_put('s'); mv_put('e'); mv_put('d'); mv_put('=');
    mv_num(pass);
    mv_put(' '); mv_put('o'); mv_put('f'); mv_put('=');
    mv_num(total);
    mv_put('\n');
    mv_flush();
    if pass == total {
        return 0;
    }
    return 1;
}

@legacy;
