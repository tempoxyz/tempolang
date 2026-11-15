// Tempo devnet tooling over src-tl/net, in tl (replaces the voter lane's
// consensus/fixtures/devnet_replay.py):
//   net_devnet ident GENESIS
//       print "I <network identity>": the constant term of the DKG public
//       polynomial in genesis extraData (bytes 39..135: after a 1-byte
//       tag, a 32-byte digest, 4 bytes, the player count and the
//       polynomial's coefficient count), a compressed G2 point; then
//       "P <polynomial>" (every coefficient) and "K <keys>" (the players'
//       ed25519 keys, in participant order)
//   net_devnet share GENESIS SHAREFILE
//       check a validator's signing.share ("0x" index scalar) against the
//       genesis polynomial: its share key evaluated from the polynomial
//       equals scalar * G2; prints "share <index> ok"
//   net_devnet check RPCPORT  < capture
//       for every finalization certificate in a net_observe capture ("1
//       <hex>" lines), ask the node's JSON-RPC on 127.0.0.1:RPCPORT for
//       eth_getBlockByHash(digest) and print "<view> <digest> <height>"
//       (the expected file of the replay gate); exit 0 when every one is
//       a block
//   net_devnet replay CAPTURE EXPECTED
//       offline gate: every certificate in CAPTURE verifies with BLS
//       (consensus/verify.tl, namespace TEMPO) against its "I" line, every
//       vote decodes, and every finalization's view and digest is a line of
//       EXPECTED; a certificate with one flipped signature byte must fail.
//       With a "P" line, every vote is BLS-checked against its signer's
//       share key (consensus/sign.tl evaluates the polynomial), a vote
//       signed by consensus/sign.tl under a test share verifies against
//       that share's key, and a vote with a flipped byte must fail.

var nd_ns: [u8; 8] = "TEMPO";
var nd_ex: [u8; 16] = "extraData";
var nd_0x: [u8; 8] = "0x";
var nd_hexd: [u8; 16] = "0123456789abcdef";
var nd_req1: [u8; 128] = "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"eth_getBlockByHash\",\"params\":[\"0x";
var nd_req2: [u8; 16] = "\",false]}";
var nd_h1: [u8; 64] = "POST / HTTP/1.0";
var nd_h2: [u8; 64] = "Host: 127.0.0.1";
var nd_h3: [u8; 64] = "Content-Type: application/json";
var nd_h4: [u8; 64] = "Content-Length: ";
var nd_num: [u8; 16] = "\"number\":\"0x";
var nd_lab: [u8; 16] = "net_devnet";

var nd_buf: u64;
var nd_n: u64;
var nd_p: u64;
var nd_e: u64;

fn nd_puts(a: u64) -> u64 {
    let i = 0;
    while load8(a + i) != 0 fuel 4096 {
        put(load8(a + i));
        i = i + 1;
    }
    return 0;
}

fn nd_puthex(a: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 1048576 {
        put(nd_hexd[load8(a + i) >> 4]);
        put(nd_hexd[load8(a + i) & 15]);
        i = i + 1;
    }
    return 0;
}

fn nd_line() -> u64 {
    if nd_e >= nd_n {
        return 0;
    }
    if nd_e > 0 || nd_p > 0 {
        nd_p = nd_e + 1;
    }
    if nd_p >= nd_n {
        nd_e = nd_n;
        return 0;
    }
    nd_e = nd_p;
    while nd_e < nd_n && load8(nd_buf + nd_e) != 10 fuel 16777216 {
        nd_e = nd_e + 1;
    }
    return 1;
}

fn nd_nib(c: u64) -> u64 {
    if c >= 97 {
        return c - 87;
    }
    if c >= 65 {
        return c - 55;
    }
    return c - 48;
}

// hex at s (n chars) into dst; returns bytes
fn nd_unhex(s: u64, n: u64, dst: u64) -> u64 {
    let k = 0;
    while k < n / 2 fuel 1048576 {
        store8(dst + k, nd_nib(load8(s + 2 * k)) * 16 + nd_nib(load8(s + 2 * k + 1)));
        k = k + 1;
    }
    return n / 2;
}

// the line's second token (after one space): address in nd_ts, length nd_tl
var nd_ts: u64;
var nd_tl: u64;
fn nd_tok2() -> u64 {
    let q = nd_p;
    while q < nd_e && load8(nd_buf + q) != 32 fuel 16777216 {
        q = q + 1;
    }
    q = q + 1;
    let s = q;
    while q < nd_e && load8(nd_buf + q) != 32 fuel 16777216 {
        q = q + 1;
    }
    nd_ts = nd_buf + s;
    nd_tl = q - s;
    return 0;
}

// first offset of the NUL-terminated literal lit in buf[0..n] at or after from, or U64_ALL
fn nd_find(buf: u64, n: u64, from: u64, lit: u64) -> u64 {
    let m = 0;
    while load8(lit + m) != 0 fuel 256 {
        m = m + 1;
    }
    let i = from;
    while i + m <= n fuel 16777216 {
        let j = 0;
        while j < m && load8(buf + i + j) == load8(lit + j) fuel 256 {
            j = j + 1;
        }
        if j == m {
            return i;
        }
        i = i + 1;
    }
    return U64_ALL;
}

fn nd_load(path: u64) -> u64 {
    nd_buf = arena_alloc(16777216);
    nd_n = sys_read_file(path, nd_buf, 16777216);
    if nd_n == U64_ALL {
        exit(2);
    }
    nd_p = 0;
    nd_e = 0;
    return 0;
}

fn nd_ident(path: u64) -> u64 {
    nd_load(path);
    let k = nd_find(nd_buf, nd_n, 0, bufaddr(nd_ex));
    if k == U64_ALL {
        return 1;
    }
    // "extraData": "0x...
    k = nd_find(nd_buf, nd_n, k, bufaddr(nd_0x));
    if k == U64_ALL {
        return 1;
    }
    let x = nd_buf + k + 2;
    put('I');
    put(' ');
    let i = 78;
    while i < 78 + 192 fuel 192 {
        put(load8(x + i));
        i = i + 1;
    }
    put(10);
    // "P <coefficients>": the whole public polynomial (byte 38 counts its
    // coefficients), then "K <keys>": the players' ed25519 keys (a count
    // byte after the polynomial, 32 bytes each, sorted)
    let t = nd_nib(load8(x + 76)) * 16 + nd_nib(load8(x + 77));
    put('P');
    put(' ');
    i = 78;
    while i < 78 + 192 * t fuel 16384 {
        put(load8(x + i));
        i = i + 1;
    }
    put(10);
    let kp = 78 + 192 * t;
    let n = nd_nib(load8(x + kp)) * 16 + nd_nib(load8(x + kp + 1));
    put('K');
    put(' ');
    i = kp + 2;
    while i < kp + 2 + 64 * n fuel 16384 {
        put(load8(x + i));
        i = i + 1;
    }
    put(10);
    flush();
    return 0;
}

// --- check: JSON-RPC over HTTP/1.0 -------------------------------------------

var nd_req: [u8; 1024];
var nd_rn: u64;
fn nd_add(lit: u64) -> u64 {
    let i = 0;
    while load8(lit + i) != 0 fuel 1024 {
        nd_req[nd_rn] = load8(lit + i);
        nd_rn = nd_rn + 1;
        i = i + 1;
    }
    return 0;
}
fn nd_addc(c: u64) -> u64 {
    nd_req[nd_rn] = c;
    nd_rn = nd_rn + 1;
    return 0;
}
fn nd_crlf() -> u64 {
    nd_addc(13);
    nd_addc(10);
    return 0;
}

var nd_body: [u8; 512];
var nd_resp: u64;

// The block height of digest (32 bytes at d), or U64_ALL when the node has no such block.
fn nd_height(port: u64, d: u64) -> u64 {
    // body
    nd_rn = 0;
    nd_add(bufaddr(nd_req1));
    let i = 0;
    while i < 32 fuel 32 {
        nd_addc(nd_hexd[load8(d + i) >> 4]);
        nd_addc(nd_hexd[load8(d + i) & 15]);
        i = i + 1;
    }
    nd_add(bufaddr(nd_req2));
    let bn = nd_rn;
    i = 0;
    while i < bn fuel 512 {
        nd_body[i] = nd_req[i];
        i = i + 1;
    }
    // head + body
    nd_rn = 0;
    nd_add(bufaddr(nd_h1));
    nd_crlf();
    nd_add(bufaddr(nd_h2));
    nd_crlf();
    nd_add(bufaddr(nd_h3));
    nd_crlf();
    nd_add(bufaddr(nd_h4));
    if bn >= 100 {
        nd_addc(48 + bn / 100);
    }
    nd_addc(48 + (bn / 10) % 10);
    nd_addc(48 + bn % 10);
    nd_crlf();
    nd_crlf();
    i = 0;
    while i < bn fuel 512 {
        nd_addc(nd_body[i]);
        i = i + 1;
    }
    let fd = sk_connect(2130706433, port);
    if fd == U64_ALL {
        exit(3);
    }
    sk_write_all(fd, bufaddr(nd_req), nd_rn);
    if nd_resp == 0 {
        nd_resp = arena_alloc(1048576);
    }
    let n = 0;
    while n < 1048576 fuel 100000 {
        if sk_wait(fd, 10000) != 1 {
            break;
        }
        let r = syscall6(SYS_READ, fd, nd_resp + n, 1048576 - n, 0, 0, 0);
        if sk_bad(r) || r == 0 {
            break;
        }
        n = n + r;
    }
    sys_close(fd);
    let k = nd_find(nd_resp, n, 0, bufaddr(nd_num));
    if k == U64_ALL {
        return U64_ALL;
    }
    k = k + 12;
    let h = 0;
    while k < n && load8(nd_resp + k) != 34 fuel 16 {
        h = h * 16 + nd_nib(load8(nd_resp + k));
        k = k + 1;
    }
    return h;
}

fn nd_check(port: u64) -> u64 {
    read_all();
    nd_buf = bufaddr(src);
    nd_n = len;
    let msg = arena_alloc(1048576);
    let fins = 0;
    let bad = 0;
    while nd_line() == 1 fuel 16777216 {
        if nd_e - nd_p < 3 || load8(nd_buf + nd_p) != 49 {
            continue;
        }
        nd_tok2();
        let mn = nd_unhex(nd_ts, nd_tl, msg);
        if cw_decode_cert(msg, mn) == 0 || cw_kind != VoteKind.Finalize {
            continue;
        }
        let h = nd_height(port, cw_payload);
        fins = fins + 1;
        if h == U64_ALL {
            bad = bad + 1;
            continue;
        }
        put_num(cw_view);
        put(' ');
        nd_puthex(cw_payload, 32);
        put(' ');
        put_num(h);
        put(10);
    }
    flush();
    na_eputs(bufaddr(nd_lab), 16);
    na_eput(32);
    na_enum(fins);
    na_eput(32);
    na_enum(bad);
    na_eput(10);
    na_eflush();
    if fins == 0 || bad != 0 {
        return 1;
    }
    return 0;
}

// --- replay gate ---------------------------------------------------------------

var nd_exp: u64;
var nd_expn: u64;

// 1 when "<view> <digest hex>" starts a line of the expected file.
fn nd_expected(view: u64, d: u64) -> u64 {
    let line = arena_alloc(128);
    let k = 0;
    let v = view;
    let digits = arena_alloc(24);
    let nd = 0;
    if v == 0 {
        store8(digits, 48);
        nd = 1;
    }
    while v > 0 fuel 24 {
        store8(digits + nd, 48 + v % 10);
        v = v / 10;
        nd = nd + 1;
    }
    // newline-anchored: "\n<view> <hex>"
    store8(line, 10);
    k = 1;
    while nd > 0 fuel 24 {
        nd = nd - 1;
        store8(line + k, load8(digits + nd));
        k = k + 1;
    }
    store8(line + k, 32);
    k = k + 1;
    let i = 0;
    while i < 32 fuel 32 {
        store8(line + k, nd_hexd[load8(d + i) >> 4]);
        store8(line + k + 1, nd_hexd[load8(d + i) & 15]);
        k = k + 2;
        i = i + 1;
    }
    store8(line + k, 0);
    return nd_find(nd_exp, nd_expn, 0, line) != U64_ALL;
}

var nd_m_sum: [u8; 64] = "net_devnet replay: certs verified ";
var nd_m_vs: [u8; 16] = ", vote sigs ";
var nd_m_sg: [u8; 16] = ", signed ";
var nd_m_vt: [u8; 16] = ", vote tamper ";
var nd_m_sh: [u8; 8] = "share ";
var nd_m_ok: [u8; 8] = " ok";
var nd_m_bad: [u8; 8] = " BAD";

// share GENESIS SHAREFILE: the share's key from the polynomial == scalar * G2.
fn nd_share(gpath: u64, spath: u64) -> u64 {
    nd_load(gpath);
    let k = nd_find(nd_buf, nd_n, 0, bufaddr(nd_ex));
    if k == U64_ALL {
        return 1;
    }
    k = nd_find(nd_buf, nd_n, k, bufaddr(nd_0x));
    if k == U64_ALL {
        return 1;
    }
    let x = nd_buf + k + 2;
    let t = nd_nib(load8(x + 76)) * 16 + nd_nib(load8(x + 77));
    let poly = arena_alloc(96 * t + 8);
    nd_unhex(x + 78, 192 * t, poly);
    let sh = arena_alloc(256);
    let sn = sys_read_file(spath, sh, 255);
    if sn == U64_ALL || sn < 68 {
        return 2;
    }
    let raw = arena_alloc(40);
    nd_unhex(sh + 2, 66, raw);
    let idx = load8(raw);
    let nsb = arena_alloc(8);
    let i = 0;
    while i < 5 fuel 5 {
        store8(nsb + i, nd_ns[i]);
        i = i + 1;
    }
    cwv_init(nsb, 5);
    cws_poly(poly, 96 * t, t);
    let a = arena_alloc(96);
    let b = arena_alloc(96);
    cws_share_pk(idx, a);
    cws_set_share(raw + 1);
    cws_my_pk(b);
    nd_puts(bufaddr(nd_m_sh));
    put_num(idx);
    let ok = 1;
    i = 0;
    while i < 96 fuel 96 {
        if load8(a + i) != load8(b + i) {
            ok = 0;
        }
        i = i + 1;
    }
    if ok == 1 {
        nd_puts(bufaddr(nd_m_ok));
    } else {
        nd_puts(bufaddr(nd_m_bad));
    }
    put(10);
    flush();
    return 1 - ok;
}

fn nd_replay(cap: u64, expf: u64) -> u64 {
    // the expected file, with a leading newline for anchoring
    let e = arena_alloc(1048577);
    store8(e, 10);
    let en = sys_read_file(expf, e + 1, 1048576);
    if en == U64_ALL {
        exit(2);
    }
    nd_exp = e;
    nd_expn = en + 1;
    nd_load(cap);
    let ident = arena_alloc(96);
    let have_ident = 0;
    let nsb = arena_alloc(8);
    let i = 0;
    while i < 5 fuel 5 {
        store8(nsb + i, nd_ns[i]);
        i = i + 1;
    }
    cwv_init(nsb, 5);
    let msg = arena_alloc(1048576);
    let certs = 0;
    let certs_ok = 0;
    let fins = 0;
    let fins_ok = 0;
    let votes = 0;
    let votes_ok = 0;
    let tampered = 0;
    let poly = arena_alloc(16384);
    let have_poly = 0;
    let spk = arena_alloc(96 * 16);
    let spk_ok = arena_alloc(16);
    let vsig_ok = 0;
    let vtamper = 0;
    let signed = 0;
    let mine = arena_alloc(96);
    let out = arena_alloc(512);
    i = 0;
    while i < 32 fuel 32 {
        store8(out + i, (17 * i + 3) & 255);
        i = i + 1;
    }
    store8(out, 0);
    cws_set_share(out);
    cws_my_pk(mine);
    while nd_line() == 1 fuel 16777216 {
        let t = load8(nd_buf + nd_p);
        if t == 73 {
            nd_tok2();
            nd_unhex(nd_ts, nd_tl, ident);
            have_ident = 1;
            continue;
        }
        if t == 80 {
            nd_tok2();
            let pn = nd_unhex(nd_ts, nd_tl, poly);
            cws_poly(poly, 96 * (pn / 96), pn / 96);
            have_poly = 1;
            continue;
        }
        if t != 48 && t != 49 {
            continue;
        }
        nd_tok2();
        let mn = nd_unhex(nd_ts, nd_tl, msg);
        if t == 48 {
            votes = votes + 1;
            let dv = cw_decode_vote(msg, mn);
            votes_ok = votes_ok + dv;
            if dv == 1 && have_poly == 1 && cw_signer < 16 {
                let pk = spk + 96 * cw_signer;
                if load8(spk_ok + cw_signer) == 0 {
                    cws_share_pk(cw_signer, pk);
                    store8(spk_ok + cw_signer, 1);
                }
                let sv = cwv_vote(pk);
                vsig_ok = vsig_ok + sv;
                if sv == 1 && vtamper == 0 {
                    store8(cw_ssig + 11, load8(cw_ssig + 11) ^ 4);
                    if cwv_vote(pk) == 0 {
                        vtamper = 1;
                    } else {
                        vtamper = 2;
                    }
                    // sign the same vote under the test share
                    let sl = cws_vote(out, cw_kind, cw_epoch, cw_view, cw_parent, cw_payload, 9);
                    if cw_decode_vote(out, sl) == 1 && cw_signer == 9 {
                        signed = cwv_vote(mine);
                    }
                }
            }
            continue;
        }
        certs = certs + 1;
        if cw_decode_cert(msg, mn) == 0 || have_ident == 0 {
            continue;
        }
        let ok = cwv_cert(ident);
        certs_ok = certs_ok + ok;
        if cw_kind == VoteKind.Finalize {
            fins = fins + 1;
            fins_ok = fins_ok + nd_expected(cw_view, cw_payload);
        }
        if tampered == 0 && ok == 1 {
            // one flipped bit in the vote signature must fail
            store8(cw_vsig + 7, load8(cw_vsig + 7) ^ 1);
            if cwv_cert(ident) == 0 {
                tampered = 1;
            } else {
                tampered = 2;
            }
        }
    }
    nd_puts(bufaddr(nd_m_sum));
    put_num(certs_ok);
    put('/');
    put_num(certs);
    put(',');
    put(' ');
    put('f');
    put('i');
    put('n');
    put(' ');
    put_num(fins_ok);
    put('/');
    put_num(fins);
    put(',');
    put(' ');
    put('v');
    put('o');
    put('t');
    put('e');
    put('s');
    put(' ');
    put_num(votes_ok);
    put('/');
    put_num(votes);
    if have_poly == 1 {
        nd_puts(bufaddr(nd_m_vs));
        put_num(vsig_ok);
        put('/');
        put_num(votes);
        nd_puts(bufaddr(nd_m_sg));
        put_num(signed);
        nd_puts(bufaddr(nd_m_vt));
        put_num(vtamper);
    }
    put(',');
    put(' ');
    put('t');
    put('a');
    put('m');
    put('p');
    put('e');
    put('r');
    put(' ');
    put_num(tampered);
    put(10);
    flush();
    if have_poly == 1 && (vsig_ok != votes || signed != 1 || vtamper != 1) {
        return 1;
    }
    if certs == 0 || certs_ok != certs || fins == 0 || fins_ok != fins || votes_ok != votes || tampered != 1 {
        return 1;
    }
    return 0;
}

fn main() -> u64 {
    let n = argv(1, na_a, 0, 4095);
    let c = na_a[0];
    if c == 105 {
        let p = sys_argv(2);
        return nd_ident(p);
    }
    if c == 99 {
        return nd_check(na_num(2));
    }
    if c == 115 {
        return nd_share(sys_argv(2), sys_argv(3));
    }
    if c == 114 {
        let cp = sys_argv(2);
        let ep = sys_argv(3);
        return nd_replay(cp, ep);
    }
    return 2;
}
@legacy;
