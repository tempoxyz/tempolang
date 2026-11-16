// net/sxres.tl: Simplex's own resolver (channel 2) wire, validation,
// serving and fetching.
//
//   net_sxres codec CAPTURE   the certificates of a live Tempo capture
//       (tests/net/devnet_p2p.txt: "I" the network identity, "1 HEX"
//       channel-1 certificates of epoch 0) wrapped in Responses: the
//       request, Error and Response bytes as commonware-resolver's wire
//       writes them (hex printed, pinned by the expected file), decoded
//       back, every certificate BLS-checked against the identity (and a
//       tampered one refused), validate()'s rules per kind and view
//       (nullification: its own view only; notarization and finalization:
//       at or above the requested view; the epoch), malformed messages
//       refused, and produce()'s choices from a store of some of them.
//   net_sxres loop            two forked tl peers dial a tl validator's
//       resolver over loopback TCP (SAKE + CUPS, channel 2 with the epoch
//       prefix): peer 1 answers Error (and nothing for one view), peer 2
//       answers one nullification, then a wrong view's, then the right one,
//       and a notarization for a third view; the resolver asks the target
//       first, settles two views, refuses the wrong answer, times out on
//       peer 1, keeps asking after the notarization, and serves peer 1's two
//       requests (a finalization, then Error).

var tr_pass: u64;
var tr_fail: u64;
var tr_sa: [u8; 16];
var tr_len: [u8; 8];
var tr_ns: [u8; 8] = "tl-sr";
var tr_tempo: [u8; 8] = "TEMPO";
var tr_hexd: [u8; 16] = "0123456789abcdef";

fn tr_check(ok: u64, id: u64) -> u64 {
    if ok != 0 {
        tr_pass = tr_pass + 1;
        return 0;
    }
    tr_fail = tr_fail + 1;
    put('F');
    put(' ');
    put_num(id);
    put(10);
    flush();
    return 0;
}

fn tr_hexval(c: u64) -> u64 {
    if c >= 48 && c <= 57 {
        return c - 48;
    }
    if c >= 97 && c <= 102 {
        return c - 87;
    }
    return 255;
}

fn tr_hex(m: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 4096 {
        put(tr_hexd[load8(m + i) >> 4]);
        put(tr_hexd[load8(m + i) & 15]);
        i = i + 1;
    }
    put(10);
    return 0;
}

fn tr_eq(a: u64, b: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 4096 {
        if load8(a + i) != load8(b + i) {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

// The capture's certificates (epoch 0): bytes, lengths, kinds, views.
const TC_N = 64;
var tc_len: [u64; TC_N];
var tc_kind: [u64; TC_N];
var tc_view: [u64; TC_N];
var tc_buf: u64;
@capacity(TC_N, drop) var tc_n: u64;
var tc_ident: u64;

fn tc_load(path: u64) -> u64 {
    let cap = 16777216;
    let f = arena_alloc(cap);
    let n = sys_read_file(path, f, cap);
    if n == U64_ALL {
        exit(2);
    }
    tc_buf = arena_alloc(TC_N * 256);
    tc_ident = arena_alloc(96);
    let p = 0;
    while p < n fuel 1048576 {
        let e = p;
        while e < n && load8(f + e) != 10 fuel 16777216 {
            e = e + 1;
        }
        let a = load8(f + p);
        if a == 'I' && e - p == 2 + 192 {
            let i = 0;
            while i < 96 fuel 96 {
                store8(tc_ident + i, tr_hexval(load8(f + p + 2 + 2 * i)) * 16 + tr_hexval(load8(f + p + 3 + 2 * i)));
                i = i + 1;
            }
        }
        if a == '1' && e > p + 2 && load8(f + p + 1) == ' ' && tc_n < TC_N {
            let h = p + 2;
            let k = (e - h) / 2;
            if k <= 256 {
                let b = tc_buf + 256 * tc_n;
                let i = 0;
                while i < k fuel 256 {
                    store8(b + i, tr_hexval(load8(f + h + 2 * i)) * 16 + tr_hexval(load8(f + h + 1 + 2 * i)));
                    i = i + 1;
                }
                if cw_decode_cert(b, k) == 1 && cw_epoch == 0 {
                    tc_len[tc_n] = k;
                    tc_kind[tc_n] = cw_kind;
                    tc_view[tc_n] = cw_view;
                    tc_n = tc_n + 1;
                }
            }
        }
        p = e + 1;
    }
    let nsb = bufaddr(tr_tempo);
    cwv_init(nsb, 5);
    return tc_n;
}

// The capture certificate of kind k at view v (U64_ALL none).
fn tc_find(k: u64, v: u64) -> u64 {
    let i = 0;
    while i < tc_n fuel TC_N {
        if tc_kind[i] == k && tc_view[i] == v {
            return i;
        }
        i = i + 1;
    }
    return U64_ALL;
}

var tr_m_certs: [u8; 16] = "certs ";
var tr_m_bls: [u8; 16] = "bls_ok ";
var tr_m_kinds: [u8; 16] = "n/x/f ";

fn tr_puts(s: u64) -> u64 {
    let i = 0;
    while load8(s + i) != 0 fuel 64 {
        put(load8(s + i));
        i = i + 1;
    }
    return 0;
}

fn tr_codec(path: u64) -> u64 {
    tc_load(path);
    tr_check(tc_n >= 10, 1);
    let out = arena_alloc(1024);
    let ref = arena_alloc(1024);
    // fixed vectors: Request, Error, Response headers
    let k = sq_req(out, 0x0102030405060708, 300);
    tr_hex(out, k);
    tr_check(k == 17 && load8(out) == 1 && load8(out + 7) == 8 && load8(out + 8) == 0 && load8(out + 15) == 1 && load8(out + 16) == 44, 2);
    tr_check(sq_decode(out, k) == 1 && sq_kind == 0 && sq_id == 0x0102030405060708 && sq_kview == 300, 3);
    k = sq_err(out, 7);
    tr_hex(out, k);
    tr_check(k == 9 && load8(out + 7) == 7 && load8(out + 8) == 2 && sq_decode(out, k) == 1 && sq_kind == 2 && sq_id == 7, 4);
    let nk = 0;
    let nx = 0;
    let nf = 0;
    let bls = 0;
    let i = 0;
    while i < tc_n fuel TC_N {
        let c = tc_buf + 256 * i;
        let cl = tc_len[i];
        let v = tc_view[i];
        let kd = tc_kind[i];
        if kd == VoteKind.Notarize {
            nk = nk + 1;
        } else if kd == VoteKind.Nullify {
            nx = nx + 1;
        } else {
            nf = nf + 1;
        }
        k = sq_resp(out, v, c, cl);
        if i < 3 || (kd == VoteKind.Nullify && nx == 1) {
            tr_hex(out, k);
        }
        // id, 0x01, varint length (100 and 134 bytes: 0x64, 0x86 0x01)
        let hl = 10;
        if cl >= 128 {
            hl = 11;
        }
        tr_check(k == hl + cl && load8(out + 8) == 1 && mem_get_be64(out) == v && tr_eq(out + hl, c, cl) == 1, 10);
        tr_check(load8(out + 9) == (cl & 127) | ((cl >= 128) << 7), 11);
        tr_check(sq_decode(out, k) == 1 && sq_kind == 1 && sq_id == v && sq_off == hl && sq_len == cl, 12);
        // validate(): kind, view and epoch rules, then BLS
        tr_check(sq_check(out + sq_off, sq_len, 0, v) == 1, 13);
        if cwv_cert(tc_ident) == 1 {
            bls = bls + 1;
        }
        tr_check(sq_check(c, cl, 0, v + 1) == 0, 14);
        tr_check(sq_check(c, cl, 0, v - 1) == (kd != VoteKind.Nullify), 15);
        tr_check(sq_check(c, cl, 1, v) == 0, 16);
        tr_check(sq_check(c, cl - 1, 0, v) == 0, 17);
        // truncated or padded Response
        tr_check(sq_decode(out, k - 1) == 0 && sq_decode(out, k + 1) == 0, 18);
        i = i + 1;
    }
    tr_check(bls == tc_n, 19);
    // a tampered vote signature fails BLS
    sq_cpy(ref, tc_buf, tc_len[0]);
    store8(ref + tc_len[0] - 60, load8(ref + tc_len[0] - 60) ^ 1);
    tr_check(sq_check(ref, tc_len[0], 0, tc_view[0]) == 1 && cwv_cert(tc_ident) == 0, 20);
    // malformed: request length, unknown kind, Error with a body,
    // non-canonical and overlong length varints
    k = sq_req(out, 1, 5);
    tr_check(sq_decode(out, 16) == 0 && sq_decode(out, 18) == 0, 21);
    store8(out + 8, 3);
    tr_check(sq_decode(out, 17) == 0, 22);
    k = sq_err(out, 1);
    tr_check(sq_decode(out, 10) == 0, 23);
    store8(out + 8, 1);
    store8(out + 9, 0x81);
    store8(out + 10, 0);
    store8(out + 11, 0);
    tr_check(sq_decode(out, 12) == 0, 24);
    store8(out + 9, 0xff);
    store8(out + 10, 0xff);
    store8(out + 11, 0xff);
    store8(out + 12, 0xff);
    store8(out + 13, 0x7f);
    tr_check(sq_decode(out, 14) == 0, 25);
    store8(out + 9, 0);
    tr_check(sq_decode(out, 10) == 1 && sq_len == 0 && sq_check(out + 10, 0, 0, 1) == 0, 26);
    // produce(): a store of the finalization of the lowest notarized view,
    // every nullification and every notarization but one
    sq_init();
    sq_select(0);
    let vlo = U64_ALL;
    let vhi = 0;
    i = 0;
    while i < tc_n fuel TC_N {
        if tc_kind[i] == VoteKind.Notarize && tc_view[i] < vlo {
            vlo = tc_view[i];
        }
        if tc_view[i] > vhi {
            vhi = tc_view[i];
        }
        i = i + 1;
    }
    let fi = tc_find(VoteKind.Finalize, vlo);
    tr_check(fi != U64_ALL, 30);
    let skip = U64_ALL;
    let floor = 0;
    i = 0;
    while i < tc_n fuel TC_N {
        let kd = tc_kind[i];
        if kd == VoteKind.Nullify || i == fi {
            tr_check(sq_cert(tc_buf + 256 * i, tc_len[i]) == 1, 31);
        } else if kd == VoteKind.Notarize {
            if skip == U64_ALL && tc_view[i] > vlo + 2 && tc_find(VoteKind.Nullify, tc_view[i]) == U64_ALL {
                skip = i;
            } else {
                tr_check(sq_cert(tc_buf + 256 * i, tc_len[i]) == 1, 32);
                if tc_view[i] > floor {
                    floor = tc_view[i];
                }
            }
        }
        i = i + 1;
    }
    tr_check(skip != U64_ALL && floor > tc_view[skip], 33);
    let served = 0;
    let errs = 0;
    let v = vlo - 2;
    while v <= vhi + 2 fuel 64 {
        k = sq_req(out, 1000 + v, v);
        tr_check(sq_decode(out, k) == 1, 34);
        k = sq_answer(0, out);
        // what produce() must choose
        let want = U64_ALL;
        let z = tc_find(VoteKind.Notarize, v);
        if v <= vlo {
            want = fi;
        } else if z != U64_ALL && z != skip {
            want = z;
        } else if tc_find(VoteKind.Nullify, v) != U64_ALL {
            want = tc_find(VoteKind.Nullify, v);
        } else if v <= floor {
            want = tc_find(VoteKind.Notarize, floor);
        }
        if want == U64_ALL {
            tr_check(k == 9 && sq_decode(sq_tx, k) == 1 && sq_kind == 2 && sq_id == 1000 + v, 35);
            errs = errs + 1;
        } else {
            let rk = sq_resp(ref, 1000 + v, tc_buf + 256 * want, tc_len[want]);
            tr_check(k == rk && tr_eq(sq_tx, ref, k) == 1, 36);
            served = served + 1;
        }
        v = v + 1;
    }
    tr_check(served >= 8 && errs >= 2 && sq_served == served && sq_serr == errs, 37);
    // another epoch: Error
    k = sq_req(out, 9, vlo + 1);
    sq_decode(out, k);
    k = sq_answer(1, out);
    tr_check(k == 9 && load8(sq_tx + 8) == 2, 38);
    tr_puts(bufaddr(tr_m_certs));
    put_num(tc_n);
    put(' ');
    tr_puts(bufaddr(tr_m_kinds));
    put_num(nk);
    put('/');
    put_num(nx);
    put('/');
    put_num(nf);
    put(' ');
    tr_puts(bufaddr(tr_m_bls));
    put_num(bls);
    put(' ');
    put_num(served);
    put('/');
    put_num(errs);
    put(10);
    return 0;
}

// --- loopback --------------------------------------------------------------------

fn tr_key(dst: u64, seed: u64) -> u64 {
    let i = 0;
    while i < 32 fuel 32 {
        store8(dst + i, (seed * 53 + i * 7 + 3) & 255);
        i = i + 1;
    }
    return 0;
}

var tl_c: u64;
var tl_fd: u64;
var tl_buf: u64;
var tl_tx: u64;
var tl_mx: u64;

// Send sr message m[0..n) on channel 2 with epoch 0's prefix.
fn tl_send(m: u64, n: u64) -> u64 {
    store8(tl_mx, 0);
    sq_cpy(tl_mx + 1, m, n);
    let k = pp_data_s(tl_tx, 1048576, 2, tl_mx, n + 1);
    return nc_send(tl_c, tl_fd, tl_tx, k);
}

// The next channel-2 message within ms (pp_off, pp_len: after the epoch
// prefix, in tl_buf); 0 none.
fn tl_recv(ms: u64) -> u64 {
    let t0 = sk_now_ms();
    while sk_now_ms() < t0 + ms fuel 1000 {
        let n = nc_recv(tl_c, tl_fd, tl_buf, 1048576, 200);
        if n == NS_FAIL {
            return 0;
        }
        if n != NC_TIMEOUT && pp_decode(tl_buf, n, 1048576) == 1 && pp_kind == 0 && pp_ch == 2 {
            let off = pp_off;
            if pp_mux(tl_buf + off, pp_len) == 1 && pp_sub == 0 {
                pp_off = off + pp_off;
                return 1;
            }
        }
    }
    return 0;
}

var tl_vn1: u64;
var tl_vn2: u64;
var tl_vz: u64;
var tl_vf: u64;

fn tr_child(who: u64, port: u64, sk: u64, lpk: u64) -> u64 {
    tl_c = arena_alloc(NS_BYTES);
    tl_buf = arena_alloc(1048576);
    tl_tx = arena_alloc(1048576);
    tl_mx = arena_alloc(4096);
    tl_fd = sk_connect(2130706433, port);
    if nc_dial(tl_c, tl_fd, 0, 0, sk, bufaddr(tr_ns), 5, lpk) != 0 {
        exit(20);
    }
    let out = arena_alloc(4096);
    let rc = 0;
    let fi = tc_find(VoteKind.Finalize, tl_vf);
    if who == 1 {
        sk_sleep_ms(200);
        tl_send(out, sq_req(out, 500, tl_vf));
        tl_send(out, sq_req(out, 501, 5000000));
    }
    let got_f = 0;
    let got_e = 0;
    let n2 = 0;
    let t0 = sk_now_ms();
    while sk_now_ms() < t0 + 4500 fuel 100000 {
        if tl_recv(300) == 1 {
            let m = tl_buf + pp_off;
            let n = pp_len;
            if sq_decode(m, n) == 1 {
                if sq_kind == 0 {
                    let v = sq_kview;
                    let id = sq_id;
                    if who == 1 {
                        if v != tl_vn2 {
                            tl_send(out, sq_err(out, id));
                        }
                    } else if v == tl_vn1 {
                        let x = tc_find(VoteKind.Nullify, tl_vn1);
                        tl_send(out, sq_resp(out, id, tc_buf + 256 * x, tc_len[x]));
                    } else if v == tl_vn2 {
                        let x = tc_find(VoteKind.Nullify, tl_vn1);
                        if n2 > 0 {
                            x = tc_find(VoteKind.Nullify, tl_vn2);
                        }
                        n2 = n2 + 1;
                        tl_send(out, sq_resp(out, id, tc_buf + 256 * x, tc_len[x]));
                    } else if v == tl_vz {
                        let x = tc_find(VoteKind.Notarize, tl_vz);
                        tl_send(out, sq_resp(out, id, tc_buf + 256 * x, tc_len[x]));
                    }
                } else if sq_id == 500 && sq_kind == 1 && sq_len == tc_len[fi] && tr_eq(m + sq_off, tc_buf + 256 * fi, sq_len) == 1 {
                    got_f = 1;
                } else if sq_id == 501 && sq_kind == 2 {
                    got_e = 1;
                }
            }
        }
    }
    if who == 1 && (got_f == 0 || got_e == 0) {
        rc = 30 + got_f + 2 * got_e;
    }
    exit(rc);
    return 0;
}

fn tr_loop(path: u64) -> u64 {
    tc_load(path);
    // the two nullified views, a notarized view, the lowest finalization
    let i = 0;
    while i < tc_n fuel TC_N {
        let v = tc_view[i];
        if tc_kind[i] == VoteKind.Nullify {
            if tl_vn1 == 0 {
                tl_vn1 = v;
            } else if v != tl_vn1 && tl_vn2 == 0 {
                tl_vn2 = v;
            }
        }
        if tc_kind[i] == VoteKind.Finalize && (tl_vf == 0 || v < tl_vf) {
            tl_vf = v;
        }
        i = i + 1;
    }
    i = 0;
    while i < tc_n fuel TC_N {
        if tc_kind[i] == VoteKind.Notarize && tc_view[i] > tl_vf && tc_find(VoteKind.Nullify, tc_view[i]) == U64_ALL && tl_vz == 0 {
            tl_vz = tc_view[i];
        }
        i = i + 1;
    }
    tr_check(tl_vn1 != 0 && tl_vn2 != 0 && tl_vz != 0 && tl_vf != 0, 100);
    let sks = arena_alloc(96);
    let keys = arena_alloc(32 * NP_MAX);
    let j = 0;
    while j < 3 fuel 3 {
        tr_key(sks + 32 * j, j + 1);
        ed25519_pubkey(sks + 32 * j, keys + 32 * j);
        j = j + 1;
    }
    npv_init(sks, bufaddr(tr_ns), 5, keys, 3, 0);
    np_lfd = sk_listen(2130706433, 0);
    store64(bufaddr(tr_len), 16);
    syscall6(51, np_lfd, bufaddr(tr_sa), bufaddr(tr_len), 0, 0, 0);
    let port = tr_sa[2] * 256 + tr_sa[3];
    flush();
    let pid1 = syscall6(SYS_FORK, 0, 0, 0, 0, 0, 0);
    if pid1 == 0 {
        tr_child(1, port, sks + 32, keys);
    }
    let pid2 = syscall6(SYS_FORK, 0, 0, 0, 0, 0, 0);
    if pid2 == 0 {
        tr_child(2, port, sks + 64, keys);
    }
    sq_tmo = 500;
    sq_init();
    sq_select(0);
    let fi = tc_find(VoteKind.Finalize, tl_vf);
    sq_cert(tc_buf + 256 * fi, tc_len[fi]);
    let now = sk_now_ms();
    let t0 = now;
    while np_connected() < 2 && now < t0 + 3000 fuel 100000 {
        np_poll(50);
        now = sk_now_ms();
    }
    tr_check(np_connected() == 2, 110);
    // view vn1: peer 1 first (Error), then peer 2; vn2: peer 2 first (the
    // wrong view's nullification), peer 1 (silent), peer 2 again; vz: a
    // notarization, which settles no nullification ask
    sq_want(0, tl_vn1, 1, now);
    sq_want(0, tl_vn2, 2, now);
    sq_want(0, tl_vz, 2, now);
    let got = 0;
    t0 = now;
    while now < t0 + 4000 fuel 1000000 {
        let up = 0;
        j = 0;
        while j < 3 fuel 3 {
            if np_fd[j] != U64_ALL {
                up = up | (1 << j);
            }
            j = j + 1;
        }
        let k = sq_tick(now, 0, up, 0, 3);
        while k > 0 fuel 16 {
            np_send(sq_to, 2, 0, sq_tx, k);
            k = sq_tick(now, 0, up, 0, 3);
        }
        if np_poll(20) == 1 && np_ch == 2 && sq_decode(np_msg, np_len) == 1 {
            if sq_kind == 0 {
                k = sq_answer(np_epoch, np_msg);
                np_send(np_from, 2, np_epoch, sq_tx, k);
            } else if sq_on_resp(np_from, sk_now_ms()) == 3 {
                let c = np_msg + sq_off;
                let cl = sq_len;
                let ok = 0;
                if sq_check(c, cl, sq_cep, sq_cview) == 1 && cwv_cert(tc_ident) == 1 {
                    ok = 1;
                }
                if sq_result(sk_now_ms(), ok) == 1 {
                    sq_cert(c, cl);
                    got = got + 1;
                }
            }
        }
        now = sk_now_ms();
    }
    tr_check(got == 2 && sq_got == 2, 111);
    tr_check(sq_held(0, tl_vn1) != 0 && sq_held(0, tl_vn2) != 0, 112);
    tr_check(sq_errs >= 1, 113);
    tr_check(sq_bad >= 1, 114);
    tr_check(sq_tmos >= 1, 115);
    tr_check(sq_unres >= 1, 116);
    tr_check(sq_served == 1 && sq_serr == 1 && sq_inreq == 2, 117);
    tr_check(sys_wait(pid1) == 0, 118);
    tr_check(sys_wait(pid2) == 0, 119);
    return 0;
}

var tr_m_codec: [u8; 8] = "codec";

fn main() -> u64 {
    keccak_init();
    fr_init();
    if argc() > 2 && tr_eq(sys_argv(1), bufaddr(tr_m_codec), 6) == 1 {
        tr_codec(sys_argv(2));
    } else if argc() > 2 {
        tr_loop(sys_argv(2));
    } else {
        exit(2);
    }
    put('n'); put('e'); put('t'); put('_'); put('s'); put('x'); put('r'); put('e'); put('s'); put(' ');
    put_num(tr_pass);
    put('/');
    put_num(tr_pass + tr_fail);
    put(10);
    flush();
    return tr_fail != 0;
}
@legacy;
