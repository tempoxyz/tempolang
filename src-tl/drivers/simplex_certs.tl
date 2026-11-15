// Certificate assembly (consensus/certs.tl) against commonware's own output:
// the recorded run in consensus/fixtures/cw_simplex_2026_10_0.txt (n = 4,
// t = 3; M votes in delivery order, each group followed by the K
// certificate commonware built from it).
//   stream   every M vote through one assembler: each K must be the
//            certificate it emitted, byte for byte
//   subsets  each group again without one vote (every t-subset of a group
//            larger than t): the same bytes (Lagrange at 0 is unique)
//   partial  a notarize vote with a wrong (valid-point) partial: no
//            certificate leaves (cwv_cert rejects the recovery), a later
//            vote with the same first t signers adds nothing, cct_drop of
//            the bad signer recovers from the others: K's bytes
//   seeds    every certificate's seed signature verifies alone for its
//            round (cwv_seed) and fails for the next view
//   far      a vote 6400 views ahead, then a group: still its certificate
// Prints counts and "ok"; exits 1 on failure.

var tc_tempo: [u8; 5] = "TEMPO";
var tc_buf: u64;
var tc_len: u64;
var tc_pos: u64;
var tc_ident: u64;
var tc_fail: u64;
// parsed lines: type 0 vote, 1 cert, 2 group break (F); bytes at tc_mb
const TC_L = 256;
var tc_ty: [u64; TC_L];
var tc_off: [u64; TC_L];
var tc_ml: [u64; TC_L];
@capacity(TC_L, drop) var tc_n: u64;
var tc_mb: u64;
var tc_mbn: u64;
// emitted certificates
var tc_em: u64;
var tc_eml: [u64; 64];
var tc_emn: u64;
var tc_tmp: u64;

fn tc_hexv(c: u64) -> u64 {
    if c >= '0' && c <= '9' {
        return c - '0';
    }
    if c >= 'a' && c <= 'f' {
        return c - 'a' + 10;
    }
    return 16;
}

fn tc_hex(dst: u64) -> u64 {
    while tc_pos < tc_len && load8(tc_buf + tc_pos) == 32 fuel 64 {
        tc_pos = tc_pos + 1;
    }
    let n = 0;
    while tc_pos + 1 < tc_len && tc_hexv(load8(tc_buf + tc_pos)) < 16 && tc_hexv(load8(tc_buf + tc_pos + 1)) < 16 fuel 1048576 {
        store8(dst + n, tc_hexv(load8(tc_buf + tc_pos)) * 16 + tc_hexv(load8(tc_buf + tc_pos + 1)));
        n = n + 1;
        tc_pos = tc_pos + 2;
    }
    return n;
}

fn tc_eol() -> u64 {
    while tc_pos < tc_len && load8(tc_buf + tc_pos) != 10 fuel 1048576 {
        tc_pos = tc_pos + 1;
    }
    tc_pos = tc_pos + 1;
    return 0;
}

fn cert_send(buf: u64, len: u64) -> u64 {
    if tc_emn < 64 && len <= 256 {
        let j = 0;
        while j < len fuel 256 {
            store8(tc_em + 256 * tc_emn + j, load8(buf + j));
            j = j + 1;
        }
        tc_eml[tc_emn] = len;
        tc_emn = tc_emn + 1;
    }
    return 0;
}

fn tc_eq(a: u64, b: u64, n: u64) -> u64 {
    let j = 0;
    while j < n fuel 4096 {
        if load8(a + j) != load8(b + j) {
            return 0;
        }
        j = j + 1;
    }
    return 1;
}

// Line l (a certificate) among the emitted ones.
fn tc_emitted(l: u64) -> u64 {
    let k = 0;
    while k < tc_emn fuel 64 {
        if tc_eml[k] == tc_ml[l] && tc_eq(tc_em + 256 * k, tc_mb + tc_off[l], tc_ml[l]) == 1 {
            return 1;
        }
        k = k + 1;
    }
    return 0;
}

fn tc_bad(code: u64, l: u64) -> u64 {
    tc_fail = tc_fail + 1;
    put('f'); put('a'); put('i'); put('l'); put(' ');
    put_num(code); put(' '); put_num(l); put(10);
    return 0;
}

fn tc_reset() -> u64 {
    cct_init(tc_ident, 3, 1);
    tc_emn = 0;
    return 0;
}

fn tc_feed(l: u64) -> u64 {
    cct_vote(tc_mb + tc_off[l], tc_ml[l]);
    cct_qn = 0;
    return 0;
}

fn node_block(digest: u64, bytes: u64, len: u64) -> u64 {
    return 0;
}

fn node_propose(parent: u64, view: u64, ts_ms: u64, out: u64) -> u64 {
    return 0;
}

fn node_verify(parent: u64, digest: u64) -> u64 {
    return 1;
}

fn node_certify(digest: u64) -> u64 {
    return 1;
}

fn node_finalized(digest: u64, epoch: u64, view: u64, cert: u64, certlen: u64) -> u64 {
    return 0;
}

fn journal_persist(addr: u64, len: u64) -> u64 {
    return 0;
}

fn main() -> u64 {
    tc_buf = arena_alloc(1048576);
    tc_len = cwf_load(tc_buf, 1048576);
    tc_ident = arena_alloc(128);
    tc_mb = arena_alloc(TC_L * 300);
    tc_em = arena_alloc(64 * 256);
    tc_tmp = arena_alloc(512);
    let nsb = arena_alloc(8);
    let i = 0;
    while i < 5 fuel 5 {
        store8(nsb + i, tc_tempo[i]);
        i = i + 1;
    }
    cwv_init(nsb, 5);
    fr_init();
    while tc_pos < tc_len fuel 65536 {
        let op = load8(tc_buf + tc_pos);
        tc_pos = tc_pos + 1;
        if op == 'I' {
            tc_hex(tc_ident);
        } else if (op == 'M' || op == 'K' || op == 'F') && tc_n < TC_L {
            tc_ty[tc_n] = 2;
            if op == 'M' {
                tc_ty[tc_n] = 0;
            } else if op == 'K' {
                tc_ty[tc_n] = 1;
            }
            tc_off[tc_n] = tc_mbn;
            tc_ml[tc_n] = 0;
            if op != 'F' {
                tc_ml[tc_n] = tc_hex(tc_mb + tc_mbn);
            }
            tc_mbn = tc_mbn + tc_ml[tc_n];
            tc_n = tc_n + 1;
        }
        tc_eol();
    }
    // stream
    tc_reset();
    let certs = 0;
    let streamed = 0;
    let l = 0;
    while l < tc_n fuel TC_L {
        if tc_ty[l] == 0 {
            tc_feed(l);
        } else if tc_ty[l] == 1 {
            certs = certs + 1;
            if tc_emitted(l) == 1 {
                streamed = streamed + 1;
            } else {
                tc_bad(1, l);
            }
        }
        l = l + 1;
    }
    let made = cct_made[0] + cct_made[1] + cct_made[2];
    if made != certs {
        tc_bad(2, made);
    }
    let byk0 = cct_made[0];
    let byk1 = cct_made[1];
    let byk2 = cct_made[2];
    // subsets: group = the votes since the last K or F line
    let subs = 0;
    let subok = 0;
    let g0 = 0;
    l = 0;
    while l < tc_n fuel TC_L {
        if tc_ty[l] == 1 {
            let gn = l - g0;
            if gn > 3 {
                let skip = 0;
                while skip < gn fuel 16 {
                    tc_reset();
                    let j = 0;
                    while j < gn fuel 16 {
                        if j != skip {
                            tc_feed(g0 + j);
                        }
                        j = j + 1;
                    }
                    subs = subs + 1;
                    if tc_emn == 1 && tc_emitted(l) == 1 {
                        subok = subok + 1;
                    } else {
                        tc_bad(3, l);
                    }
                    skip = skip + 1;
                }
            }
        }
        if tc_ty[l] != 0 {
            g0 = l + 1;
        }
        l = l + 1;
    }
    // partial: the first group of four notarize votes, vote 0's vote
    // signature replaced by vote 1's
    let part = 0;
    l = 3;
    while l < tc_n fuel TC_L {
        if part == 0 && tc_ty[l] == 0 && tc_ty[l - 1] == 0 && tc_ty[l - 2] == 0 && tc_ty[l - 3] == 0 && tc_ty[l + 1] == 1 && load8(tc_mb + tc_off[l]) == 0 {
            part = 1;
            let a = l - 3;
            let n0 = tc_ml[a];
            let j = 0;
            while j < n0 fuel 512 {
                store8(tc_tmp + j, load8(tc_mb + tc_off[a] + j));
                j = j + 1;
            }
            j = 0;
            while j < 48 fuel 48 {
                store8(tc_tmp + n0 - 96 + j, load8(tc_mb + tc_off[a + 1] + tc_ml[a + 1] - 96 + j));
                j = j + 1;
            }
            tc_reset();
            let bad0 = cct_vbad;
            cw_decode_vote(tc_tmp, n0);
            let sg = cw_signer;
            cct_vote(tc_tmp, n0);
            tc_feed(a + 1);
            tc_feed(a + 2);
            if tc_emn != 0 || cct_vbad != bad0 + 1 {
                tc_bad(4, l);
                part = 2;
            }
            tc_feed(a + 3);
            if tc_emn != 0 {
                tc_bad(5, l);
                part = 2;
            }
            cct_drop(sg);
            cct_qn = 0;
            if tc_emn != 1 || tc_emitted(l + 1) != 1 {
                tc_bad(6, l);
                part = 2;
            }
        }
        l = l + 1;
    }
    if part != 1 {
        tc_bad(7, part);
    }
    // seeds: each certificate's seed verifies alone (cwv_seed) for its own
    // round and not for the next view's (as a wrong recovered seed)
    let seedn = 0;
    let seedok = 0;
    l = 0;
    while l < tc_n fuel TC_L {
        if tc_ty[l] == 1 && cw_decode_cert(tc_mb + tc_off[l], tc_ml[l]) == 1 {
            seedn = seedn + 1;
            let good = cwv_seed(tc_ident, cw_epoch, cw_view, cw_ssig);
            let other = cwv_seed(tc_ident, cw_epoch, cw_view + 1, cw_ssig);
            if good == 1 && other == 0 {
                seedok = seedok + 1;
            } else {
                tc_bad(9, l);
            }
        }
        l = l + 1;
    }
    // far: one vote 6400 views ahead (the same slot) from a group's first
    // signer, then the group: its certificate still leaves (a far vote
    // must not take the slot)
    let far = 0;
    g0 = 0;
    l = 0;
    while l < tc_n && far == 0 fuel TC_L {
        if tc_ty[l] == 1 && l - g0 >= 3 {
            far = 2;
            tc_reset();
            cw_decode_vote(tc_mb + tc_off[g0], tc_ml[g0]);
            let n1 = cw_encode_vote(tc_tmp, cw_kind, cw_epoch, cw_view + 6400, cw_parent, cw_payload, cw_signer, cw_vsig, cw_ssig);
            cct_vote(tc_tmp, n1);
            let j = g0;
            while j < l fuel 16 {
                tc_feed(j);
                j = j + 1;
            }
            if tc_emn == 1 && tc_emitted(l) == 1 {
                far = 1;
            } else {
                tc_bad(8, l);
            }
        }
        if tc_ty[l] != 0 {
            g0 = l + 1;
        }
        l = l + 1;
    }
    put('c'); put('e'); put('r'); put('t'); put('s'); put(' ');
    put_num(streamed); put('/'); put_num(certs);
    put(' '); put('n'); put('/'); put('z'); put('/'); put('f'); put(' ');
    put_num(byk0); put('/'); put_num(byk1); put('/'); put_num(byk2);
    put(' '); put('s'); put('u'); put('b'); put('s'); put('e'); put('t'); put('s'); put(' ');
    put_num(subok); put('/'); put_num(subs);
    put(' '); put('p'); put('a'); put('r'); put('t'); put('i'); put('a'); put('l'); put(' ');
    if part == 1 {
        put('o'); put('k');
    } else {
        put('n'); put('o');
    }
    put(' '); put('s'); put('e'); put('e'); put('d'); put('s'); put(' ');
    put_num(seedok); put('/'); put_num(seedn);
    put(' '); put('f'); put('a'); put('r'); put(' ');
    if far == 1 {
        put('o'); put('k');
    } else {
        put('n'); put('o');
    }
    put(' '); put('v'); put('e'); put('r'); put('i'); put('f'); put('y'); put(' ');
    put_num(cct_vok); put('/'); put_num(cct_vok + cct_vbad);
    if tc_fail == 0 {
        put(' '); put('o'); put('k');
    }
    put(10);
    flush();
    if tc_fail != 0 {
        return 1;
    }
    return 0;
}
@legacy;
