// net/p2p.tl: commonware-p2p lookup messages and the muxer prefix.
// Encodings are commonware_p2p 2026.10.0's (authenticated/lookup/types.rs,
// authenticated/data.rs EncodedData, utils/mux.rs); the vote below is a
// commonware-consensus 2026.10.0 Notarize from consensus/fixtures, wrapped
// as Tempo's votes channel carries it (subchannel = epoch 1).

var tp_pass: u64;
var tp_fail: u64;
var tp_lab: [u8; 16] = "net_p2p";
var tp_abc: [u8; 8] = "abc";
var tp_hexd: [u8; 16] = "0123456789abcdef";
// fixture: the first M line of consensus/fixtures/cw_simplex_2026_10_0.txt
var tp_vote: [u8; 512] = "00010100cd2662154e6d76b2b2b92e70c0cac3ccf534f9b74eb5b89819ec509083d00a5001999cff7183a0a379f7a56701414f519d4d8cff41ab3d63bc6ac5d8a046b53d58c1b3ae94ccf42539fdd82a7ca13555758e7d5871529d2ffb84a0f9176d6ae9f072722ef9eb28bf7df3296976e4f3ed42eeb0889ef1715658a688d8d2d49b52ae";

fn tp_check(ok: u64, id: u64) -> u64 {
    if ok != 0 {
        tp_pass = tp_pass + 1;
        return 0;
    }
    tp_fail = tp_fail + 1;
    put('F');
    put(' ');
    put_num(id);
    put(10);
    return 0;
}

fn tp_bytes(a: u64, s: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 64 {
        if load8(a + i) != load8(s + i) {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

fn main() -> u64 {
    let b = arena_alloc(4096);
    let w = arena_alloc(64);
    // Data { channel 3, "abc" } = 00 03 03 61 62 63
    let n = pp_data_s(b, 4096, 3, bufaddr(tp_abc), 3);
    store8(w, 0); store8(w + 1, 3); store8(w + 2, 3); store8(w + 3, 97); store8(w + 4, 98); store8(w + 5, 99);
    tp_check(n == 6 && tp_bytes(b, w, 6), 1);
    tp_check(pp_decode(b, n, 1024) == 1 && pp_kind == 0 && pp_ch == 3 && pp_off == 3 && pp_len == 3, 2);
    // channel 300 -> ac 02; u64::MAX channel -> 10 bytes
    n = pp_data_s(b, 4096, 300, bufaddr(tp_abc), 0);
    tp_check(n == 4 && load8(b + 1) == 172 && load8(b + 2) == 2 && load8(b + 3) == 0, 3);
    tp_check(pp_decode(b, n, 1024) == 1 && pp_ch == 300 && pp_len == 0, 4);
    n = pp_data_s(b, 4096, 18446744073709551615, bufaddr(tp_abc), 1);
    tp_check(n == 13 && pp_decode(b, n, 1024) == 1 && pp_ch == 18446744073709551615, 5);
    // ping
    n = pp_ping(b);
    tp_check(n == 1 && pp_decode(b, 1, 1024) == 1 && pp_kind == 1, 6);
    tp_check(pp_decode(b, 0, 1024) == 0, 7);
    store8(b + 1, 0);
    tp_check(pp_decode(b, 2, 1024) == 0, 8);
    // unknown tag, non-canonical channel, length mismatch, too long, over max
    store8(b, 2);
    tp_check(pp_decode(b, 1, 1024) == 0, 9);
    store8(b, 0); store8(b + 1, 131); store8(b + 2, 0); store8(b + 3, 0);
    tp_check(pp_decode(b, 4, 1024) == 0, 10);
    n = pp_data_s(b, 4096, 3, bufaddr(tp_abc), 3);
    tp_check(pp_decode(b, n - 1, 1024) == 0, 11);
    tp_check(pp_decode(b, n, 2) == 0, 12);
    // an 11-byte channel varint
    store8(b, 0);
    let i = 1;
    while i < 11 fuel 10 {
        store8(b + i, 255);
        i = i + 1;
    }
    store8(b + 11, 1);
    store8(b + 12, 0);
    tp_check(pp_decode(b, 13, 1024) == 0, 13);
    // a 33-bit length
    store8(b, 0); store8(b + 1, 0); store8(b + 2, 128); store8(b + 3, 128); store8(b + 4, 128); store8(b + 5, 128); store8(b + 6, 16);
    tp_check(pp_decode(b, 7, 4294967295) == 0, 14);
    // a vote on the votes channel: Data(0, varint(epoch 1) || vote) -> codec
    let v = arena_alloc(512);
    let vn = 0;
    while tp_vote[2 * vn] != 0 fuel 256 {
        let hi = tp_vote[2 * vn];
        let lo = tp_vote[2 * vn + 1];
        let h = hi - 48;
        if hi >= 97 { h = hi - 87; }
        let l = lo - 48;
        if lo >= 97 { l = lo - 87; }
        store8(v + 1 + vn, h * 16 + l);
        vn = vn + 1;
    }
    store8(v, 1);
    n = pp_data_s(b, 4096, 0, v, vn + 1);
    tp_check(pp_decode(b, n, 1048576) == 1 && pp_ch == 0, 15);
    let p = b + pp_off;
    tp_check(pp_mux(p, pp_len) == 1 && pp_sub == 1 && pp_len == vn, 16);
    tp_check(cw_decode_vote(p + pp_off, pp_len) == 1 && cw_epoch == 1 && cw_view == 1, 17);
    tp_check(cw_decode_vote(p + pp_off, pp_len - 1) == 0, 18);
    put('n'); put('e'); put('t'); put('_'); put('p'); put('2'); put('p'); put(' ');
    put_num(tp_pass);
    put('/');
    put_num(tp_pass + tp_fail);
    put(10);
    flush();
    return tp_fail != 0;
}
@legacy;
