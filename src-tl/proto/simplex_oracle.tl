// Differential oracle for the Simplex model against commonware (tl0).
//
// All comparison logic is here; oracle-simplex/ (Rust) only executes events
// on a commonware_consensus::simplex Engine (2026.10.0) playing participant
// 0 and reports what it sent. proto_ext_dst.tl's simulation runs as usual
// (kmode 1) with node 0 as the node under comparison; every event that
// reaches node 0 (a delivered vote, its view timer, the start) is also sent
// to the shim, and after it the votes node 0 emitted for the first time in
// the tl model are compared, as a set, with the votes the engine emitted for
// the first time. Byzantine and honest peers exist on the commonware side
// only as keys: the shim signs and delivers whatever vote the tl network
// delivers to node 0.
//
// Pipe protocol (tl stdout -> shim stdin, shim stdout -> tl stdin), one
// session per seed:
//   blk <id> <view> <parent> <payload>   the tl block table (digest = id)
//   init <leader_offset> <certfail> <seed>   start the engine; it replies
//   v n|z|f <signer> <block|view>        deliver a signed vote to node 0
//   t                                    advance time past node 0's timers
//   q                                    end the session
// Each command except q is answered by lines "o n <block>", "o z <view>",
// "o f <block>" (votes the engine sent), "F <block>" (finalizations it
// reported), "# ..." (notes), then ".".
// Reports go to stderr. Configurations: one epoch, term length 1 (Tempo's),
// certify failure on (cfg 2) or off (cfg 0).

var or_on: u64;
var or_beyond: u64;
var or_seed: u64;
var or_ev: u64;
var or_div: u64;
var or_runs_div: u64;
var or_total_div: u64;
var or_total_ev: u64;
var or_notes: u64;
var or_cw_fin: u64;
var or_kind: u64;
var or_src: u64;
var or_arg: u64;
var t_seen: [u8; 2400];
var c_seen: [u8; 2400];
var t_new: [u64; 256];
var t_nn: u64;
var c_new: [u64; 256];
var c_nn: u64;
var ob: [u8; 65536];
var ob_n: u64;
var eb: [u8; 4096];
var eb_n: u64;
var ib: [u8; 65536];
var ib_pos: u64;
var ib_len: u64;
var lb: [u8; 512];
var lb_n: u64;
var or_sum_t: u64;
var or_sum_c: u64;
var or_only_t: u64;
var or_only_c: u64;

fn ob_flush() -> u64 {
    if ob_n > 0 {
        write(1, ob, 0, ob_n);
    }
    ob_n = 0;
    return 0;
}

fn ob_put(c: u64) -> u64 {
    if ob_n == 65536 {
        ob_flush();
    }
    ob[ob_n] = c;
    ob_n = ob_n + 1;
    return 0;
}

fn ob_num(v: u64) -> u64 {
    if v >= 10 {
        ob_num(v / 10);
    }
    ob_put('0' + v % 10);
    return 0;
}

fn e_flush() -> u64 {
    if eb_n > 0 {
        write(2, eb, 0, eb_n);
    }
    eb_n = 0;
    return 0;
}

fn e_put(c: u64) -> u64 {
    if eb_n == 4096 {
        e_flush();
    }
    eb[eb_n] = c;
    eb_n = eb_n + 1;
    return 0;
}

fn e_num(v: u64) -> u64 {
    if v >= 10 {
        e_num(v / 10);
    }
    e_put('0' + v % 10);
    return 0;
}

fn e_word(w: u64) -> u64 {
    let x = w;
    while x != 0 fuel 8 {
        e_put(x & 255);
        x = x >> 8;
    }
    return 0;
}

// Read one line from stdin into lb; returns 0 at end of input.
fn read_line() -> u64 {
    lb_n = 0;
    while 1 fuel 1048576 {
        if ib_pos == ib_len {
            ib_len = read(0, ib, 0, 65536);
            ib_pos = 0;
            if ib_len == 0 {
                return lb_n;
            }
        }
        let c = ib[ib_pos];
        ib_pos = ib_pos + 1;
        if c == '\n' {
            return lb_n + 1;
        }
        if lb_n < 512 {
            lb[lb_n] = c;
            lb_n = lb_n + 1;
        }
    }
    return 0;
}

fn lb_num(at: u64) -> u64 {
    let v = 0;
    let k = at;
    while k < lb_n && lb[k] >= '0' && lb[k] <= '9' fuel 512 {
        v = v * 10 + lb[k] - '0';
        k = k + 1;
    }
    return v;
}

// A vote as one number: kind * MAXB + arg (arg a block id or a view).
fn vote_code(kind: u64, arg: u64) -> u64 {
    return kind * MAXB + arg;
}

fn put_vote(code: u64) -> u64 {
    let kind = code / MAXB;
    if kind == K_NOTAR {
        e_put('n');
    } else if kind == K_NULL {
        e_put('z');
    } else {
        e_put('f');
    }
    e_num(code % MAXB);
    if kind != K_NULL {
        e_put('v');
        e_num(b_view[code % MAXB]);
    }
    return 0;
}

// Hook: node j emitted a vote in the tl model.
fn or_emit(j: u64, kind: u64, arg: u64) -> u64 {
    if or_on == 0 || j != 0 {
        return 0;
    }
    let c = vote_code(kind, arg);
    if t_seen[c] == 0 {
        t_seen[c] = 1;
        or_sum_t = or_sum_t + 1;
        if t_nn < 256 {
            t_new[t_nn] = c;
            t_nn = t_nn + 1;
        }
    }
    return 0;
}

fn or_begin_start() -> u64 {
    if or_on == 0 {
        return 0;
    }
    or_kind = 9;
    t_nn = 0;
    return 0;
}

fn or_begin_vote(kind: u64, src: u64, arg: u64) -> u64 {
    if or_on == 0 {
        return 0;
    }
    or_kind = kind;
    or_src = src;
    or_arg = arg;
    t_nn = 0;
    ob_put('v');
    ob_put(' ');
    if kind == K_NOTAR {
        ob_put('n');
    } else if kind == K_NULL {
        ob_put('z');
    } else {
        ob_put('f');
    }
    ob_put(' ');
    ob_num(src);
    ob_put(' ');
    if kind == K_NULL {
        ob_num(arg % VS);
    } else {
        ob_num(arg);
    }
    ob_put('\n');
    return 0;
}

fn or_begin_timer() -> u64 {
    if or_on == 0 {
        return 0;
    }
    or_kind = 8;
    t_nn = 0;
    ob_put('t');
    ob_put('\n');
    return 0;
}

fn in_list(c: u64, which: u64) -> u64 {
    let k = 0;
    if which == 0 {
        while k < t_nn fuel 256 {
            if t_new[k] == c {
                return 1;
            }
            k = k + 1;
        }
        return 0;
    }
    while k < c_nn fuel 256 {
        if c_new[k] == c {
            return 1;
        }
        k = k + 1;
    }
    return 0;
}

fn put_event() -> u64 {
    if or_kind == 9 {
        e_word(0x7472617473);
    } else if or_kind == 8 {
        e_word(0x74756f656d6974);
    } else {
        e_word(0x20726576696c6564);
        put_vote(vote_code(or_kind, or_arg % MAXB));
        e_word(0x2079622820);
        e_num(or_src);
        e_put(')');
    }
    return 0;
}

// Read the shim's reply to the current event and compare.
fn or_end() -> u64 {
    if or_on == 0 {
        return 0;
    }
    ob_flush();
    c_nn = 0;
    while 1 fuel 1048576 {
        if read_line() == 0 {
            e_word(0x2065706970206f6e);
            e_put('\n');
            e_flush();
            exit(4);
        }
        if lb_n >= 1 && lb[0] == '.' {
            break;
        }
        if lb_n >= 5 && lb[0] == 'o' {
            let kind = K_NOTAR;
            if lb[2] == 'z' {
                kind = K_NULL;
            } else if lb[2] == 'f' {
                kind = K_FIN;
            }
            let arg = lb_num(4);
            let vw = arg;
            if kind != K_NULL && arg < nblocks {
                vw = b_view[arg];
            }
            if arg >= nblocks || vw > nv {
                or_beyond = or_beyond + 1;
            } else {
                let c = vote_code(kind, arg);
                if c_seen[c] == 0 {
                    c_seen[c] = 1;
                    or_sum_c = or_sum_c + 1;
                    if c_nn < 256 {
                        c_new[c_nn] = c;
                        c_nn = c_nn + 1;
                    }
                }
            }
        } else if lb_n >= 1 && lb[0] == 'F' {
            or_cw_fin = or_cw_fin + 1;
        } else if lb_n >= 1 && lb[0] == '#' {
            or_notes = or_notes + 1;
            if or_notes <= 8 {
                e_word(0x2065746f6e2020);
                let k = 0;
                while k < lb_n fuel 512 {
                    e_put(lb[k]);
                    k = k + 1;
                }
                e_put('\n');
            }
        }
    }
    or_ev = or_ev + 1;
    let same = 1;
    let k = 0;
    while k < t_nn fuel 256 {
        if in_list(t_new[k], 1) == 0 {
            same = 0;
        }
        k = k + 1;
    }
    k = 0;
    while k < c_nn fuel 256 {
        if in_list(c_new[k], 0) == 0 {
            same = 0;
        }
        k = k + 1;
    }
    if same == 0 {
        or_div = or_div + 1;
        if or_div <= 6 {
            e_word(0x6465657320766964);
            e_put(' ');
            e_num(or_seed);
            e_word(0x207665202020);
            e_num(or_ev);
            e_put(' ');
            put_event();
            e_word(0x205b6c7420);
            k = 0;
            while k < t_nn fuel 256 {
                put_vote(t_new[k]);
                e_put(' ');
                k = k + 1;
            }
            e_word(0x5b776320205d);
            k = 0;
            while k < c_nn fuel 256 {
                put_vote(c_new[k]);
                e_put(' ');
                k = k + 1;
            }
            e_put(']');
            e_put('\n');
            e_flush();
        }
    }
    return 0;
}

fn or_run_begin(seed: u64) -> u64 {
    or_seed = seed;
    or_ev = 0;
    or_div = 0;
    or_notes = 0;
    or_cw_fin = 0;
    or_sum_t = 0;
    or_sum_c = 0;
    let x = 0;
    while x < 2400 fuel 2400 {
        t_seen[x] = 0;
        c_seen[x] = 0;
        x = x + 1;
    }
    let b = 0;
    while b < nblocks fuel MAXB {
        ob_word(0x206b6c62);
        ob_num(b);
        ob_put(' ');
        ob_num(b_view[b]);
        ob_put(' ');
        ob_num(b_parent[b]);
        ob_put(' ');
        ob_num(b_payload[b]);
        ob_put('\n');
        b = b + 1;
    }
    ob_word(0x2074696e69);
    ob_num(loff);
    ob_put(' ');
    ob_num(x_cf);
    ob_put(' ');
    ob_num(seed);
    ob_put('\n');
    return 0;
}

fn ob_word(w: u64) -> u64 {
    let x = w;
    while x != 0 fuel 8 {
        ob_put(x & 255);
        x = x >> 8;
    }
    return 0;
}

fn or_run_end() -> u64 {
    ob_put('q');
    ob_put('\n');
    ob_flush();
    let only_t = 0;
    let only_c = 0;
    let x = 0;
    while x < 2400 fuel 2400 {
        if t_seen[x] == 1 && c_seen[x] == 0 {
            only_t = only_t + 1;
        }
        if c_seen[x] == 1 && t_seen[x] == 0 {
            only_c = only_c + 1;
        }
        x = x + 1;
    }
    let tfin = 0;
    let b = 0;
    while b < nblocks fuel MAXB {
        tfin = tfin + dfin[b];
        b = b + 1;
    }
    or_only_t = or_only_t + only_t;
    or_only_c = or_only_c + only_c;
    or_total_ev = or_total_ev + or_ev;
    or_total_div = or_total_div + or_div;
    if or_div > 0 {
        or_runs_div = or_runs_div + 1;
    }
    e_word(0x64656573206e7572);
    e_put(' ');
    e_num(or_seed);
    e_word(0x2073747665202020);
    e_num(or_ev);
    e_word(0x2076696420);
    e_num(or_div);
    e_word(0x207365746f767420);
    e_num(or_sum_t);
    e_word(0x207365746f766320);
    e_num(or_sum_c);
    e_word(0x20742d796c6e6f20);
    e_num(only_t);
    e_word(0x20632d796c6e6f20);
    e_num(only_c);
    e_word(0x206e69667420);
    e_num(tfin);
    e_word(0x206e69666320);
    e_num(or_cw_fin);
    e_word(0x20686d20);
    e_num(d_fin_height);
    e_put('\n');
    e_flush();
    return 0;
}

fn or_main(seeds: u64, views: u64, base: u64, cfg: u64) -> u64 {
    if cfg == 2 {
        ext_config(1, 1, 1, 1);
    } else {
        ext_config(1, 1, 0, 1);
    }
    or_on = 1;
    let s = 0;
    while s < seeds fuel 1048576 {
        dst_run(base + s, views, 0, 20000);
        s = s + 1;
    }
    e_word(0x20656c6361726f);
    e_word(0x2073747665202020);
    e_num(or_total_ev);
    e_word(0x2076696420);
    e_num(or_total_div);
    e_word(0x207669646e757220);
    e_num(or_runs_div);
    e_word(0x20742d796c6e6f20);
    e_num(or_only_t);
    e_word(0x20632d796c6e6f20);
    e_num(or_only_c);
    e_word(0x20646e6f79656220);
    e_num(or_beyond);
    e_put('\n');
    e_flush();
    if or_total_div > 0 {
        return 3;
    }
    return 0;
}
@legacy;
