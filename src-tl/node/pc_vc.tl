// node pc_vc.tl: the Validator Config (V1) precompile 0xcccccccc00.. as a
// callable contract at the node level. Reference: tempoxyz/tempo
// crates/precompiles/src/validator_config/{mod.rs,dispatch.rs}, storage
// layout from precompiles-macros (#[contract], Storable) and
// storage/types/{vec.rs,bytes_like.rs}.
//
// Layout (#[contract] ValidatorConfig): owner 0 (full slot), validators_array
// 1 (Vec<Address>: length at 1, element i at keccak(1) + i, one per slot),
// validators 2 (Mapping<Address, Validator>), next_dkg_ceremony 3 (full
// slot). A Validator at base b = keccak(pad(addr) . 2):
//   b + 0  public_key (B256: not packable, stored alone, no group load)
//   b + 1  active byte 31, index bytes 23..30, validator_address 3..22
//          (one packed group: before T4 the store loads it first and keeps
//          bytes 0..2; from T4 it starts from zero)
//   b + 2  inbound_address, b + 3 outbound_address (Solidity strings: short
//          inline with len * 2 in byte 31, long len * 2 + 1 with the data at
//          keccak(slot) + i; a store from T5 loads the old head first and
//          zeroes a longer old tail)
// A struct read loads every slot (strings with their data slots), so
// validator_exists costs the whole record. No events.
//
// ensure_address_is_ip_port is Rust's SocketAddr::from_str (pc_ip.tl's
// ip_sock, IPv4 and IPv6). A string argument that is not UTF-8 is
// String::from_utf8_lossy before T11 (the NotHostPort / NotIpPort echo shows
// it; such a string never parses) and a decode error from T11. Strings are
// at most VC_STRCAP bytes: calldata bounds them, and 8 MiB of calldata is
// past the 30M transaction gas cap.

const VC_E_UNAUTH = 0x82b42900;      // Unauthorized()
const VC_E_EXISTS = 0x8d09a73e;      // ValidatorAlreadyExists()
const VC_E_NOT_FOUND = 0x580e542f;   // ValidatorNotFound()
const VC_E_PUBKEY = 0xa2d0fee8;      // InvalidPublicKey()
const VC_E_HOSTPORT = 0xad764df2;    // NotHostPort(string,string,string)
const VC_E_IPPORT = 0x89ac2be7;      // NotIpPort(string,string,string)
const VC_STRCAP = 8388608;           // longest string (calldata-bounded)
const VC_NCH = 262145;               // VC_STRCAP / 32 + 1
const VC_MSG_LEN = 97;

var vc_msgs: [u8; VC_MSG_LEN] = "inboundAddressoutboundAddressinput was not of the form `<ip>:<port>`Parse(AddrParseError(Socket))";
var vc_inited: u64;
var vc_a: u64;           // 0xcccccccc00..: bufaddr(vc_ab)
var vc_ab: [u8; 32];
var vc_b: u64;           // scratch words vc_b + 32k, k < 32
var vc_pk: u64;          // loaded record: public key (32): bufaddr(vc_pkb)
var vc_s1: u64;          // loaded record: packed slot 1 (32): bufaddr(vc_s1b)
var vc_in: u64;          // loaded record: inbound address bytes: bufaddr(vc_inb)
var vc_in_len: u64;
var vc_out: u64;         // loaded record: outbound address bytes: bufaddr(vc_outb)
var vc_out_len: u64;
const VC_STRBUF = 8388672;           // VC_STRCAP + 64
var vc_pkb: [u8; 32];
var vc_s1b: [u8; 32];
var vc_inb: [u8; 8388672];
var vc_outb: [u8; 8388672];
var vc_sl: u64;          // vc_load_str: length
var vc_sp: u64;          // vc_arg_str: data pointer / length
var vc_sn: u64;
var vc_lz0: u64;         // from_utf8_lossy of string arguments 0 and 1 (3 VC_STRCAP each)
var vc_lz1: u64;

@once @total fn vc_init() -> u64 {
    if vc_inited == 1 {
        return 0;
    }
    vc_inited = 1;
    hd_copy(bufaddr(vc_ab), np_c20(0xcccccccc), 32);
    vc_a = bufaddr(vc_ab);
    vc_b = nd_alloc(32 * 32);
    vc_pk = bufaddr(vc_pkb);
    vc_s1 = bufaddr(vc_s1b);
    vc_in = bufaddr(vc_inb);
    vc_out = bufaddr(vc_outb);
    vc_lz0 = nd_mmap(3 * VC_STRCAP + 64);
    vc_lz1 = nd_mmap(3 * VC_STRCAP + 64);
    return 0;
}

@trusted("word k of vc_b, its init: arena_alloc(32 * 32); k <= 26; before the init vc_b is 0 and the word is below 64 KiB, so a use faults") @span(return, 32) @pre(k <= 26) fn vc_w(k: u64) -> u64 {
    return vc_b + 32 * k;
}

// out32 = base32 + k (256-bit).
@total fn vc_slot(out32: u64, base32: u64, k: u64) -> u64 {
    let a = np_tw(40);
    let b = np_tw(41);
    w_from_be(a, base32, 0, 32);
    w_set64(b, k);
    w_add(a, a, b);
    w_to_be(out32, 0, a);
    return 0;
}

// validators[a20] base slot.
@total @span(a20, 20, out32, 32) fn vc_base(a20: u64, out32: u64) -> u64 {
    return hd_map(out32, a20, 20, 2);
}

// Stored long-string length of head word v, or U64_MAX past u32 (the
// reference's UnderOverflow).
@total @span(v, 32) fn vc_long_len(v: u64) -> u64 {
    if hd_iszero(v, 24) == 0 {
        return 0xffffffffffffffff;
    }
    let l = wsub(np_be(v + 24, 8), 1) >> 1;
    if l > 0xffffffff {
        return 0xffffffffffffffff;
    }
    return l;
}

// load_bytes_like of the string at slot s32 into dst; length into vc_sl.
@total @span(s32, 32, dst, VC_STRBUF) fn vc_load_str(s32: u64, dst: u64) -> u64 {
    let v = vc_w(20);
    let r = np_sload(bufaddr(vc_ab), s32, v);
    if r != NP_OK {
        return r;
    }
    if (load8(v + 31) & 1) == 0 {
        let l = load8(v + 31) / 2;
        if l > 31 {
            return np_uns(121);                 // unreachable: Rust Fatal (short string length); only this precompile writes heads
        }
        hd_copy(dst, v, l);
        vc_sl = l;
        return NP_OK;
    }
    let l = vc_long_len(v);
    if l == 0xffffffffffffffff {
        return np_uns(122);                     // unreachable: Rust Panic(0x11) past u32; lengths are calldata-bounded
    }
    if l > VC_STRCAP {
        return np_uns(123);                     // unreachable: only calldata-bounded strings are stored
    }
    let ds = vc_w(21);
    keccak256(s32, 32, ds);
    let ck = vc_w(22);
    let nch = (l + 31) / 32;
    let i = 0;
    while i < nch fuel VC_NCH {
        vc_slot(ck, ds, i);
        r = np_sload(bufaddr(vc_ab), ck, v);
        if r != NP_OK {
            return r;
        }
        let o = 32 * i;
        if o >= l {
            return np_uns(123);                 // unreachable: i < nch = (l + 31) / 32
        }
        if l - o >= 32 {
            hd_copy(mem_sl(dst, VC_STRBUF, o, 32), v, 32);
        } else {
            let c = l - o;
            if c > 31 {
                return np_uns(123);             // unreachable: l - o < 32
            }
            hd_copy(mem_sl(dst, VC_STRBUF, o, c), v, c);
        }
        i = i + 1;
    }
    vc_sl = l;
    return NP_OK;
}

// Validator::load at base32 into vc_pk, vc_s1, vc_in, vc_out.
@total @span(base32, 32) fn vc_load(base32: u64) -> u64 {
    let s = vc_w(10);
    let r = np_sload(bufaddr(vc_ab), base32, bufaddr(vc_pkb));
    if r != NP_OK {
        return r;
    }
    vc_slot(s, base32, 1);
    r = np_sload(bufaddr(vc_ab), s, bufaddr(vc_s1b));
    if r != NP_OK {
        return r;
    }
    vc_slot(s, base32, 2);
    r = vc_load_str(s, bufaddr(vc_inb));
    if r != NP_OK {
        return r;
    }
    vc_in_len = vc_sl;
    vc_slot(s, base32, 3);
    r = vc_load_str(s, bufaddr(vc_outb));
    if r != NP_OK {
        return r;
    }
    vc_out_len = vc_sl;
    return NP_OK;
}

// Zeroes the data slots [from, to) of the string at slot s32.
@total @span(s32, 32) fn vc_clear_chunks(s32: u64, from: u64, to: u64) -> u64 {
    let v = vc_w(23);
    let ds = vc_w(24);
    let ck = vc_w(25);
    if to > VC_NCH {
        return np_uns(123);                     // unreachable: as in vc_load_str
    }
    keccak256(s32, 32, ds);
    hd_zero(v, 32);
    let i = from;
    while i < to fuel VC_NCH {
        vc_slot(ck, ds, i);
        let r = np_sstore(bufaddr(vc_ab), ck, v);
        if r != NP_OK {
            return r;
        }
        i = i + 1;
    }
    return NP_OK;
}

// delete_bytes_like at slot s32.
@total @span(s32, 32) fn vc_delete_str(s32: u64) -> u64 {
    let v = vc_w(26);
    let r = np_sload(bufaddr(vc_ab), s32, v);
    if r != NP_OK {
        return r;
    }
    if (load8(v + 31) & 1) != 0 {
        let pl = vc_long_len(v);
        if pl == 0xffffffffffffffff {
            return np_uns(122);             // unreachable: as above
        }
        r = vc_clear_chunks(s32, 0, wadd(pl, 31) / 32);     // pl <= 0xffffffff: no wrap
        if r != NP_OK {
            return r;
        }
    }
    hd_zero(v, 32);
    return np_sstore(bufaddr(vc_ab), s32, v);
}

// Validator::store at base32 (FULL context).
@total @span(base32, 32, pk, 32, addr20, 20, ip, il, op, ol) fn vc_store(base32: u64, pk: u64, active: u64, index: u64, addr20: u64, ip: u64, il: u64, op: u64, ol: u64) -> u64 {
    let s = vc_w(12);
    let v = vc_w(13);
    let r = np_sstore(bufaddr(vc_ab), base32, pk);
    if r != NP_OK {
        return r;
    }
    vc_slot(s, base32, 1);
    hd_zero(v, 32);
    if gas_tempo < Fork.T4 {
        r = np_sload(bufaddr(vc_ab), s, v);
        if r != NP_OK {
            return r;
        }
    }
    store8(v + 31, active & 255);               // active is 0 or 1
    hd_put64be(v + 23, index);
    hd_copy(v + 3, addr20, 20);
    r = np_sstore(bufaddr(vc_ab), s, v);
    if r != NP_OK {
        return r;
    }
    vc_slot(s, base32, 2);
    r = np_store_str(bufaddr(vc_ab), s, ip, il, 1);
    if r != NP_OK {
        return r;
    }
    vc_slot(s, base32, 3);
    return np_store_str(bufaddr(vc_ab), s, op, ol, 1);
}

// Validator::delete at base32: the strings, then slots 0 and 1.
@total @span(base32, 32) fn vc_delete(base32: u64) -> u64 {
    let s = vc_w(12);
    let z = vc_w(13);
    vc_slot(s, base32, 2);
    let r = vc_delete_str(s);
    if r != NP_OK {
        return r;
    }
    vc_slot(s, base32, 3);
    r = vc_delete_str(s);
    if r != NP_OK {
        return r;
    }
    hd_zero(z, 32);
    r = np_sstore(bufaddr(vc_ab), base32, z);
    if r != NP_OK {
        return r;
    }
    vc_slot(s, base32, 1);
    return np_sstore(bufaddr(vc_ab), s, z);
}

// validators_array.len() into np_pid.
@total fn vc_len() -> u64 {
    let k = vc_w(2);
    let v = vc_w(3);
    np_u64_32(k, 1);
    let r = np_sload(bufaddr(vc_ab), k, v);
    if r != NP_OK {
        return r;
    }
    if hd_iszero(v, 28) == 0 {
        return np_uns(124);                     // unreachable: Rust Panic(0x11) past u32; the array only grows by push
    }
    np_pid = np_be(v + 24, 8);
    return NP_OK;
}

// validators_array element i slot into out32.
@total fn vc_elem_slot(i: u64, out32: u64) -> u64 {
    let k = vc_w(4);
    let d = vc_w(5);
    np_u64_32(k, 1);
    keccak256(k, 32, d);
    return vc_slot(out32, d, i);
}

// String argument i of the calldata: 1 with vc_sp / vc_sn set, 0 on a
// decode error, 2 longer than VC_STRCAP (unreachable: past the gas cap).
fn vc_arg_str(inp: u64, n: u64, i: u64) -> u64 {
    let o = np_arg(inp, i);
    if hd_iszero(o, 24) == 0 {
        return 0;
    }
    let off = np_be(o + 24, 8);
    if off > n || 4 + off + 32 > n {
        return 0;
    }
    let lp = inp + 4 + off;
    if hd_iszero(lp, 24) == 0 {
        return 0;
    }
    let l = np_be(lp + 24, 8);
    if l > n || 4 + off + 32 + l > n {
        return 0;
    }
    if l > VC_STRCAP {
        return 2;
    }
    vc_sp = lp + 32;
    vc_sn = l;
    return 1;
}

// The decoded String of the argument at vc_sp / vc_sn: invalid UTF-8 is
// from_utf8_lossy into buf before T11 (vc_sp / vc_sn moved there), a decode
// error (0) from T11 (String::valid_token under strict decoding).
fn vc_str_utf8(buf: u64) -> u64 {
    if ip_utf8(vc_sp, vc_sn) {
        return 1;
    }
    if gas_tempo >= Fork.T11 {
        return 0;
    }
    vc_sn = ip_lossy(vc_sp, vc_sn, buf);
    vc_sp = buf;
    return 1;
}

// One ABI string at np_out + at: length word, padded bytes; returns the
// bytes written.
// at and l stay far below NP_OUTCAP: offsets in a revert, a string from calldata.
@total @span(p, l) @pre(at <= 1048576 && l <= 1048576) fn vc_put_str(at: u64, p: u64, l: u64) -> u64 {
    let o = np_o();
    np_u64_32(o + at, l);
    let w = (l + 31) / 32 * 32;
    hd_zero(o + at + 32, w);
    hd_copy(o + at + 32, p, l);
    return wadd(32, w);
}

fn vc_put_msg(at: u64, o: u64, l: u64) -> u64 {
    let t = np_b + 2048;
    let i = 0;
    while i < l fuel VC_MSG_LEN {
        store8(t + i, vc_msgs[o + i]);
        i = i + 1;
    }
    return vc_put_str(at, t, l);
}

// NotHostPort / NotIpPort(field, input, err): T2+ Display, before T2 Debug.
fn vc_err_addr(sel: u64, fo: u64, fl: u64, ip: u64, il: u64) -> u64 {
    if 4 + 96 + 3 * 64 + il + 32 > NP_OUTCAP {
        return np_uns(125);                     // unreachable: a lossy echo past 16 MiB needs over 5 MiB of calldata
    }
    np_rev(sel);
    let at = 4 + 96;
    let npo1 = np_o();
    np_u64_32(npo1 + 4, 96);
    at = at + vc_put_msg(at, fo, fl);
    np_u64_32(npo1 + 36, at - 4);
    at = at + vc_put_str(at, ip, il);
    np_u64_32(npo1 + 68, at - 4);
    if gas_tempo >= Fork.T2 {
        at = at + vc_put_msg(at, 29, 39);
    } else {
        at = at + vc_put_msg(at, 68, 29);
    }
    np_out_len = at;
    return NP_REV;
}

@total fn vc_panic(code: u64) -> u64 {
    np_rev(0x4e487b71);
    let o = np_o();
    hd_zero(o + 4, 32);
    store8(o + 35, code & 255);
    np_out_len = 36;
    return NP_REV;
}

// The record of the generated V1 ops (node record 2 vc_rload vc_rstore in
// examples/precompiles/validator_config.tl): the validator at a20 loaded
// whole (vc_load) as its four words at w, a string's word its id (keccak256
// of its bytes, 0 when empty), and stored whole (vc_store) from them, a
// string from the bytes the load read when the op copied its word, or from
// the string argument whose marker the op wrote (addValidator's).
@total @span(a20, 20, w, 128) fn vc_rload(a20: u64, w: u64) -> u64 {
    vc_init();
    let b = vc_w(14);
    vc_base(a20, b);
    let r = vc_load(b);
    if r != NP_OK {
        return r;
    }
    hd_copy(w, bufaddr(vc_pkb), 32);
    hd_copy(w + 32, bufaddr(vc_s1b), 32);
    vc_sid(bufaddr(vc_inb), vc_in_len, w + 64);
    vc_sid(bufaddr(vc_outb), vc_out_len, w + 96);
    return NP_OK;
}
@total @span(out, 32) fn vc_sid(p: u64, n: u64, out: u64) -> u64 {
    if n == 0 {
        hd_zero(out, 32);
        return 0;
    }
    keccak256(p, n, out);
    return 0;
}
fn vc_rstore(a20: u64, w: u64) -> u64 {
    vc_init();
    let b = vc_w(14);
    vc_base(a20, b);
    let a = vc_w(17);
    hd_copy(a, w + 35, 20);
    let ip = vc_in;
    let il = vc_in_len;
    let op = vc_out;
    let ol = vc_out_len;
    let k = vc_mark(w + 64);
    if k == 0 && vc_ssame(vc_in, vc_in_len, w + 64) == 0 {
        return np_uns(129);                     // unreachable: an op copies a string's word to itself, from the record it loaded last (vc_in), or writes an argument's marker
    }
    if k != 0 {
        ip = vc_ap[(k - 1) & 1];
        il = vc_an[(k - 1) & 1];
    }
    let k2 = vc_mark(w + 96);
    if k2 == 0 && vc_ssame(vc_out, vc_out_len, w + 96) == 0 {
        return np_uns(129);                     // unreachable: as above
    }
    if k2 != 0 {
        op = vc_ap[(k2 - 1) & 1];
        ol = vc_an[(k2 - 1) & 1];
    }
    if (k | k2) != 0 && vc_big != 0 {
        return np_uns(127);                     // unreachable: see vc_arg_str (vc_ip_bad passes it)
    }
    return vc_store(b, w, load8(w + 63), np_be(w + 55, 8), a, ip, il, op, ol);
}

// Whether the string id at id32 is that of the n bytes at p (vc_sid).
@total fn vc_ssame(p: u64, n: u64, id32: u64) -> u64 {
    let t = vc_w(19);
    vc_sid(p, n, t);
    return hd_eq(t, id32, 32);
}

// The record's delete (node record .. delete vc_rdel): updateValidator's
// rotation deletes the old record whole (Validator::delete) once it has
// zeroed its every field, before the address checks.
fn vc_rdel(a20: u64) -> u64 {
    vc_init();
    let b = vc_w(14);
    vc_base(a20, b);
    return vc_delete(b);
}

// addValidator's string arguments (node abi add_validator .. arg P string
// vc_str_arg; V2's through v2_str_arg): argument k (0 inbound, 1
// outbound) at calldata word jj, 1
// with its bytes' address at o and their count at o + 8, kept for the
// hosts below (vc_ap, vc_an), or 0 on a decode error (vc_arg_str; from
// T11 invalid UTF-8, vc_str_utf8, which before T11 replaces it in buffer
// k). The op's word for it is its marker (31 bytes 0xff, then 2 k + 1).
var vc_ap: [u64; 2];
var vc_an: [u64; 2];
var vc_big: u64;         // a string past VC_STRCAP (unreachable: see vc_arg_str)

fn vc_str_arg(inp: u64, n: u64, jj: u64, k: u64, o: u64) -> u64 {
    vc_init();
    if k == 0 {
        vc_big = 0;
    }
    let r = vc_arg_str(inp, n, jj);
    if r == 1 {
        if k == 0 {
            r = vc_str_utf8(vc_lz0);
        } else {
            r = vc_str_utf8(vc_lz1);
        }
    }
    if r == 2 {
        vc_big = 1;
        vc_sp = inp;
        vc_sn = 0;
    } else if r == 0 {
        return 0;
    }
    vc_ap[k & 1] = vc_sp;
    vc_an[k & 1] = vc_sn;
    store64(o, vc_sp);
    store64(o + 8, vc_sn);
    return 1;
}

// k + 1 when the word at w is string argument k's marker, else 0.
fn vc_mark(w: u64) -> u64 {
    let m = 0xffffffffffffffff;
    if (np_be(w, 8) & np_be(w + 8, 8) & np_be(w + 16, 8)) != m || (np_be(w + 24, 8) | 2) != 0xffffffffffffff03 {
        return 0;
    }
    return load8(w + 31) / 2 + 1;
}

// ip_port_invalid[s] (node input .. host): ensure_address_is_ip_port
// refuses string argument s (its marker at k0).
fn vc_ip_bad(k0: u64) -> u64 {
    let t = vc_w(18);
    w_to_be(t, 0, k0);
    let k = vc_mark(t);
    if k == 0 {
        return 1;                               // unreachable: the op keys it by its string arguments alone (gen0 checks)
    }
    return vc_big == 0 && ip_sock(vc_ap[(k - 1) & 1], vc_an[(k - 1) & 1]) == 0;
}

// NotHostPort / NotIpPort (node revert .. host): the refused argument.
fn vc_rev_inbound() -> u64 {
    return vc_err_addr(VC_E_HOSTPORT, 0, 14, vc_ap[0], vc_an[0]);
}

fn vc_rev_outbound() -> u64 {
    return vc_err_addr(VC_E_IPPORT, 14, 15, vc_ap[1], vc_an[1]);
}
@legacy;
