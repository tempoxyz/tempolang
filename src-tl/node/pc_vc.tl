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
var vc_a: u64;           // 0xcccccccc00..
var vc_b: u64;           // scratch words vc_b + 32k, k < 32
var vc_pk: u64;          // loaded record: public key (32)
var vc_s1: u64;          // loaded record: packed slot 1 (32)
var vc_in: u64;          // loaded record: inbound address bytes
var vc_in_len: u64;
var vc_out: u64;         // loaded record: outbound address bytes
var vc_out_len: u64;
var vc_sl: u64;          // vc_load_str: length
var vc_sp: u64;          // vc_arg_str: data pointer / length
var vc_sn: u64;
var vc_lz0: u64;         // from_utf8_lossy of string arguments 0 and 1 (3 VC_STRCAP each)
var vc_lz1: u64;

@once fn vc_init() -> u64 {
    if vc_inited == 1 {
        return 0;
    }
    vc_inited = 1;
    vc_a = np_c20(0xcccccccc);
    vc_b = nd_alloc(32 * 32);
    vc_pk = nd_alloc(32);
    vc_s1 = nd_alloc(32);
    vc_in = nd_mmap(VC_STRCAP + 64);
    vc_out = nd_mmap(VC_STRCAP + 64);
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
fn vc_base(a20: u64, out32: u64) -> u64 {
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
fn vc_load_str(s32: u64, dst: u64) -> u64 {
    let v = vc_w(20);
    let r = np_sload(vc_a, s32, v);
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
    let i = 0;
    while i * 32 < l fuel VC_NCH {
        vc_slot(ck, ds, i);
        r = np_sload(vc_a, ck, v);
        if r != NP_OK {
            return r;
        }
        let c = l - i * 32;
        if c > 32 {
            c = 32;
        }
        hd_copy(dst + i * 32, v, c);
        i = i + 1;
    }
    vc_sl = l;
    return NP_OK;
}

// Validator::load at base32 into vc_pk, vc_s1, vc_in, vc_out.
fn vc_load(base32: u64) -> u64 {
    let s = vc_w(10);
    let r = np_sload(vc_a, base32, vc_pk);
    if r != NP_OK {
        return r;
    }
    vc_slot(s, base32, 1);
    r = np_sload(vc_a, s, vc_s1);
    if r != NP_OK {
        return r;
    }
    vc_slot(s, base32, 2);
    r = vc_load_str(s, vc_in);
    if r != NP_OK {
        return r;
    }
    vc_in_len = vc_sl;
    vc_slot(s, base32, 3);
    r = vc_load_str(s, vc_out);
    if r != NP_OK {
        return r;
    }
    vc_out_len = vc_sl;
    return NP_OK;
}

// validator_exists(a20) into np_flag (the whole record is read).
fn vc_exists(a20: u64) -> u64 {
    let b = vc_w(11);
    vc_base(a20, b);
    let r = vc_load(b);
    if r != NP_OK {
        return r;
    }
    np_flag = hd_iszero(vc_pk, 32) == 0;
    return NP_OK;
}

// Zeroes the data slots [from, to) of the string at slot s32.
fn vc_clear_chunks(s32: u64, from: u64, to: u64) -> u64 {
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
        let r = np_sstore(vc_a, ck, v);
        if r != NP_OK {
            return r;
        }
        i = i + 1;
    }
    return NP_OK;
}

// store_bytes_like(p[0..l]) at slot s32 (FULL context).
fn vc_store_str(s32: u64, p: u64, l: u64) -> u64 {
    let v = vc_w(23);
    let ds = vc_w(24);
    let ck = vc_w(25);
    let r = NP_OK;
    let nch = 0;
    if l > 31 {
        nch = (l + 31) / 32;
    }
    if gas_tempo >= Fork.T5 {
        r = np_sload(vc_a, s32, v);
        if r != NP_OK {
            return r;
        }
        if (load8(v + 31) & 1) != 0 {
            let pl = vc_long_len(v);
            if pl == 0xffffffffffffffff {
                return np_uns(122);             // unreachable: as above
            }
            let pch = wadd(pl, 31) / 32;    // pl <= 0xffffffff: no wrap
            if pch > nch {
                r = vc_clear_chunks(s32, nch, pch);
                if r != NP_OK {
                    return r;
                }
            }
        }
    }
    hd_zero(v, 32);
    if l <= 31 {
        hd_copy(v, p, l);
        store8(v + 31, l * 2);
        return np_sstore(vc_a, s32, v);
    }
    hd_put64be(v + 24, l * 2 + 1);
    r = np_sstore(vc_a, s32, v);
    if r != NP_OK {
        return r;
    }
    keccak256(s32, 32, ds);
    let i = 0;
    while i < nch fuel 16777216 {
        vc_slot(ck, ds, i);
        hd_zero(v, 32);
        let c = l - i * 32;
        if c > 32 {
            c = 32;
        }
        hd_copy(v, p + i * 32, c);
        r = np_sstore(vc_a, ck, v);
        if r != NP_OK {
            return r;
        }
        i = i + 1;
    }
    return NP_OK;
}

// delete_bytes_like at slot s32.
fn vc_delete_str(s32: u64) -> u64 {
    let v = vc_w(26);
    let r = np_sload(vc_a, s32, v);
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
    return np_sstore(vc_a, s32, v);
}

// Validator::store at base32 (FULL context).
fn vc_store(base32: u64, pk: u64, active: u64, index: u64, addr20: u64, ip: u64, il: u64, op: u64, ol: u64) -> u64 {
    let s = vc_w(12);
    let v = vc_w(13);
    let r = np_sstore(vc_a, base32, pk);
    if r != NP_OK {
        return r;
    }
    vc_slot(s, base32, 1);
    hd_zero(v, 32);
    if gas_tempo < Fork.T4 {
        r = np_sload(vc_a, s, v);
        if r != NP_OK {
            return r;
        }
    }
    store8(v + 31, active);
    hd_put64be(v + 23, index);
    hd_copy(v + 3, addr20, 20);
    r = np_sstore(vc_a, s, v);
    if r != NP_OK {
        return r;
    }
    vc_slot(s, base32, 2);
    r = vc_store_str(s, ip, il);
    if r != NP_OK {
        return r;
    }
    vc_slot(s, base32, 3);
    return vc_store_str(s, op, ol);
}

// Validator::delete at base32: the strings, then slots 0 and 1.
fn vc_delete(base32: u64) -> u64 {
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
    r = np_sstore(vc_a, base32, z);
    if r != NP_OK {
        return r;
    }
    vc_slot(s, base32, 1);
    return np_sstore(vc_a, s, z);
}

// check_owner(caller): owner slot 0.
fn vc_check_owner(caller20: u64) -> u64 {
    let k = vc_w(0);
    let v = vc_w(1);
    np_u64_32(k, 0);
    let r = np_sload(vc_a, k, v);
    if r != NP_OK {
        return r;
    }
    if hd_eq(v + 12, caller20, 20) == 0 {
        return np_rev(VC_E_UNAUTH);
    }
    return NP_OK;
}

// validators_array.len() into np_pid.
fn vc_len() -> u64 {
    let k = vc_w(2);
    let v = vc_w(3);
    np_u64_32(k, 1);
    let r = np_sload(vc_a, k, v);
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

// A uint64 / bool argument word as alloy decodes it: before T11 any word
// (detokenize keeps the low 8 bytes; a bool is word != 0), from T11 only a
// canonical one (strict: upper 24 bytes zero; 0 or 1), which pc_abi.tl's
// np_abi_ok has already required by then.
@total fn vc_u64_ok(inp: u64, i: u64) -> u64 {
    return gas_tempo < Fork.T11 || hd_iszero(np_arg(inp, i), 24);
}

fn vc_bool_ok(inp: u64, i: u64) -> u64 {
    return gas_tempo < Fork.T11 || np_arg_bool_ok(inp, i);
}

@total fn vc_bool(inp: u64, i: u64) -> u64 {
    return hd_iszero(np_arg(inp, i), 32) == 0;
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
fn vc_put_str(at: u64, p: u64, l: u64) -> u64 {
    np_u64_32(np_out + at, l);
    let w = (l + 31) / 32 * 32;
    hd_zero(np_out + at + 32, w);
    hd_copy(np_out + at + 32, p, l);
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

// The two address checks of add_validator / update_validator.
fn vc_check_addrs(ip: u64, il: u64, op: u64, ol: u64) -> u64 {
    if ip_sock(ip, il) == 0 {
        return vc_err_addr(VC_E_HOSTPORT, 0, 14, ip, il);
    }
    if ip_sock(op, ol) == 0 {
        return vc_err_addr(VC_E_IPPORT, 14, 15, op, ol);
    }
    return NP_OK;
}

fn vc_panic(code: u64) -> u64 {
    np_rev(0x4e487b71);
    hd_zero(np_out + 4, 32);
    store8(np_out + 35, code);
    np_out_len = 36;
    return NP_REV;
}

// The loaded record as an ABI Validator tuple at np_out + at, with
// validatorAddress a20; returns the bytes written.
fn vc_put_val(at: u64, a20: u64) -> u64 {
    let d = np_o() + at;
    hd_copy(d, vc_pk, 32);
    hd_zero(d + 32, 32);
    store8(d + 63, load8(vc_s1 + 31) != 0);
    hd_zero(d + 64, 24);
    hd_copy(d + 88, vc_s1 + 23, 8);
    hd_zero(d + 96, 12);
    hd_copy(d + 108, a20, 20);
    np_u64_32(d + 128, 192);
    let w = 192 + vc_put_str(at + 192, vc_in, vc_in_len);
    np_u64_32(d + 160, w);
    return w + vc_put_str(at + w, vc_out, vc_out_len);
}

// addValidator(newValidatorAddress, publicKey, active, inbound, outbound)
fn vc_add(caller20: u64, inp: u64, n: u64) -> u64 {
    if np_need(n, 5) == 0 || np_arg_addr_ok(inp, 0) == 0 || vc_bool_ok(inp, 2) == 0 {
        return np_rev_empty();
    }
    let k = vc_arg_str(inp, n, 3);
    if k == 1 {
        k = vc_str_utf8(vc_lz0);
    }
    let ip = vc_sp;
    let il = vc_sn;
    let k2 = vc_arg_str(inp, n, 4);
    if k2 == 1 {
        k2 = vc_str_utf8(vc_lz1);
    }
    if k == 0 || k2 == 0 {
        return np_rev_empty();
    }
    if k == 2 || k2 == 2 {
        return np_uns(127);                     // unreachable: see vc_arg_str
    }
    let op = vc_sp;
    let ol = vc_sn;
    let r = np_mut();
    if r != NP_OK {
        return r;
    }
    let nv = np_arg_addr(inp, 0);
    let pk = np_arg(inp, 1);
    if hd_iszero(pk, 32) {
        return np_rev(VC_E_PUBKEY);
    }
    r = vc_check_owner(caller20);
    if r != NP_OK {
        return r;
    }
    r = vc_exists(nv);
    if r != NP_OK {
        return r;
    }
    if np_flag {
        return np_rev(VC_E_EXISTS);
    }
    r = vc_check_addrs(ip, il, op, ol);
    if r != NP_OK {
        return r;
    }
    r = vc_len();
    if r != NP_OK {
        return r;
    }
    let count = np_pid;
    let b = vc_w(14);
    vc_base(nv, b);
    r = vc_store(b, pk, vc_bool(inp, 2), count, nv, ip, il, op, ol);
    if r != NP_OK {
        return r;
    }
    // validators_array.push(newValidatorAddress)
    r = vc_len();
    if r != NP_OK {
        return r;
    }
    let len = np_pid;
    let es = vc_w(15);
    vc_elem_slot(len, es);
    let v = vc_w(16);
    hd_zero(v, 12);
    hd_copy(v + 12, nv, 20);
    r = np_sstore(vc_a, es, v);
    if r != NP_OK {
        return r;
    }
    np_u64_32(es, 1);
    np_u64_32(v, wadd(len, 1));     // len < 2^32 (a Vec length)
    r = np_sstore(vc_a, es, v);
    np_out_len = 0;
    return r;
}

// updateValidator(newValidatorAddress, publicKey, inbound, outbound)
fn vc_update(caller20: u64, inp: u64, n: u64) -> u64 {
    if np_need(n, 4) == 0 || np_arg_addr_ok(inp, 0) == 0 {
        return np_rev_empty();
    }
    let k = vc_arg_str(inp, n, 2);
    if k == 1 {
        k = vc_str_utf8(vc_lz0);
    }
    let ip = vc_sp;
    let il = vc_sn;
    let k2 = vc_arg_str(inp, n, 3);
    if k2 == 1 {
        k2 = vc_str_utf8(vc_lz1);
    }
    if k == 0 || k2 == 0 {
        return np_rev_empty();
    }
    if k == 2 || k2 == 2 {
        return np_uns(127);                     // unreachable: see vc_arg_str
    }
    let op = vc_sp;
    let ol = vc_sn;
    let r = np_mut();
    if r != NP_OK {
        return r;
    }
    let nv = np_arg_addr(inp, 0);
    let pk = np_arg(inp, 1);
    if hd_iszero(pk, 32) {
        return np_rev(VC_E_PUBKEY);
    }
    r = vc_exists(caller20);
    if r != NP_OK {
        return r;
    }
    if np_flag == 0 {
        return np_rev(VC_E_NOT_FOUND);
    }
    let b = vc_w(14);
    vc_base(caller20, b);
    r = vc_load(b);
    if r != NP_OK {
        return r;
    }
    let active = load8(vc_s1 + 31) != 0;
    let index = np_be(vc_s1 + 23, 8);
    if hd_eq(nv, caller20, 20) == 0 {
        r = vc_exists(nv);
        if r != NP_OK {
            return r;
        }
        if np_flag {
            return np_rev(VC_E_EXISTS);
        }
        let es = vc_w(15);
        vc_elem_slot(index, es);
        let v = vc_w(16);
        hd_zero(v, 12);
        hd_copy(v + 12, nv, 20);
        r = np_sstore(vc_a, es, v);
        if r != NP_OK {
            return r;
        }
        vc_base(caller20, b);
        r = vc_delete(b);
        if r != NP_OK {
            return r;
        }
    }
    r = vc_check_addrs(ip, il, op, ol);
    if r != NP_OK {
        return r;
    }
    vc_base(nv, b);
    r = vc_store(b, pk, active, index, nv, ip, il, op, ol);
    np_out_len = 0;
    return r;
}

// Sets the active flag of the record at base32 (read, then the whole
// record written back).
fn vc_set_active(base32: u64, active: u64) -> u64 {
    let r = vc_load(base32);
    if r != NP_OK {
        return r;
    }
    let a20 = vc_w(17);
    hd_copy(a20, vc_s1 + 3, 20);
    r = vc_store(base32, vc_pk, active, np_be(vc_s1 + 23, 8), a20, vc_in, vc_in_len, vc_out, vc_out_len);
    np_out_len = 0;
    return r;
}

fn np_valconf(caller20: u64, inp: u64, n: u64) -> u64 {
    vc_init();
    let r = np_use(np_input_cost(n));
    if r != NP_OK {
        return r;
    }
    if n < 4 {
        if gas_tempo >= Fork.T1 {
            return np_rev_empty();
        }
        return NP_OOG;
    }
    let sel = np_be(inp, 4);
    if np_abi_ok(PA_VC, inp, n) == 0 {
        return np_rev_empty();
    }
    let k = vc_w(6);
    let v = vc_w(7);
    if sel == 0x8da5cb5b || sel == 0x281a69ec {
        // owner() / getNextFullDkgCeremony()
        if sel == 0x8da5cb5b {
            np_u64_32(k, 0);
        } else {
            np_u64_32(k, 3);
        }
        r = np_sload(vc_a, k, v);
        if r != NP_OK {
            return r;
        }
        if sel == 0x8da5cb5b {
            return np_ret_addr(v + 12);
        }
        return np_ret64(np_be(v + 24, 8));
    }
    if sel == 0x0f43a677 {
        // validatorCount()
        r = vc_len();
        if r != NP_OK {
            return r;
        }
        return np_ret64(np_pid);
    }
    if sel == 0x031fadbd {
        // validatorsArray(uint256 index)
        if np_need(n, 1) == 0 {
            return np_rev_empty();
        }
        if hd_iszero(np_arg(inp, 0), 24) == 0 {
            return vc_panic(0x32);
        }
        let i = np_be(np_arg(inp, 0) + 24, 8);
        r = vc_len();
        if r != NP_OK {
            return r;
        }
        if i >= np_pid {
            return vc_panic(0x32);
        }
        vc_elem_slot(i, k);
        r = np_sload(vc_a, k, v);
        if r != NP_OK {
            return r;
        }
        return np_ret_addr(v + 12);
    }
    if sel == 0xfa52c7d8 {
        // validators(address)
        if np_need(n, 1) == 0 || np_arg_addr_ok(inp, 0) == 0 {
            return np_rev_empty();
        }
        vc_base(np_arg_addr(inp, 0), k);
        r = vc_load(k);
        if r != NP_OK {
            return r;
        }
        let a20 = vc_w(17);
        hd_copy(a20, vc_s1 + 3, 20);
        np_u64_32(np_o(), 32);
        np_out_len = 32 + vc_put_val(32, a20);
        return NP_OK;
    }
    if sel == 0xb7ab4db5 {
        // getValidators()
        r = vc_len();
        if r != NP_OK {
            return r;
        }
        let cnt = np_pid;
        if 64 + 32 * cnt > NP_OUTCAP {
            return np_uns(128);                 // unreachable: 524k validators cost more gas than exists
        }
        let npo1 = np_o();
        np_u64_32(npo1, 32);
        np_u64_32(npo1 + 32, cnt);
        let at = 64 + 32 * cnt;
        let i = 0;
        let a20 = vc_w(17);
        while i < cnt fuel 4294967296 {
            vc_elem_slot(i, k);
            r = np_sload(vc_a, k, v);
            if r != NP_OK {
                return r;
            }
            hd_copy(a20, v + 12, 20);
            let b = vc_w(8);
            vc_base(a20, b);
            r = vc_load(b);
            if r != NP_OK {
                return r;
            }
            if at + 192 + 64 + vc_in_len + vc_out_len + 64 > NP_OUTCAP {
                return np_uns(128);             // unreachable: 16 MiB of records read costs over 1G gas
            }
            np_u64_32(np_o() + 64 + 32 * i, at - 64);
            at = at + vc_put_val(at, a20);
            i = i + 1;
        }
        np_out_len = at;
        return NP_OK;
    }
    if sel == 0xffb4822e {
        return vc_add(caller20, inp, n);
    }
    if sel == 0x09970c76 {
        return vc_update(caller20, inp, n);
    }
    if sel == 0xa1b3f4a9 {
        // changeValidatorStatus(address validator, bool active)
        if np_need(n, 2) == 0 || np_arg_addr_ok(inp, 0) == 0 || vc_bool_ok(inp, 1) == 0 {
            return np_rev_empty();
        }
        r = np_mut();
        if r != NP_OK {
            return r;
        }
        r = vc_check_owner(caller20);
        if r != NP_OK {
            return r;
        }
        let a = np_arg_addr(inp, 0);
        r = vc_exists(a);
        if r != NP_OK {
            return r;
        }
        if np_flag == 0 {
            return np_rev(VC_E_NOT_FOUND);
        }
        let b = vc_w(14);
        vc_base(a, b);
        return vc_set_active(b, vc_bool(inp, 1));
    }
    if sel == 0x5aa3d0e1 && gas_tempo >= Fork.T1 {
        // changeValidatorStatusByIndex(uint64 index, bool active)
        if np_need(n, 2) == 0 || vc_u64_ok(inp, 0) == 0 || vc_bool_ok(inp, 1) == 0 {
            return np_rev_empty();
        }
        r = np_mut();
        if r != NP_OK {
            return r;
        }
        r = vc_check_owner(caller20);
        if r != NP_OK {
            return r;
        }
        let i = np_be(np_arg(inp, 0) + 24, 8);
        r = vc_len();
        if r != NP_OK {
            return r;
        }
        if i >= np_pid {
            return np_rev(VC_E_NOT_FOUND);
        }
        vc_elem_slot(i, k);
        r = np_sload(vc_a, k, v);
        if r != NP_OK {
            return r;
        }
        let b = vc_w(14);
        vc_base(v + 12, b);
        return vc_set_active(b, vc_bool(inp, 1));
    }
    if sel == 0xa6f9dae1 || sel == 0xc3576d46 {
        // changeOwner(address) / setNextFullDkgCeremony(uint64)
        if np_need(n, 1) == 0 {
            return np_rev_empty();
        }
        if sel == 0xa6f9dae1 && np_arg_addr_ok(inp, 0) == 0 {
            return np_rev_empty();
        }
        if sel == 0xc3576d46 && vc_u64_ok(inp, 0) == 0 {
            return np_rev_empty();
        }
        r = np_mut();
        if r != NP_OK {
            return r;
        }
        r = vc_check_owner(caller20);
        if r != NP_OK {
            return r;
        }
        // the decoded Address (low 20 bytes) / u64, stored canonical
        if sel == 0xa6f9dae1 {
            np_u64_32(k, 0);
            hd_zero(v, 12);
            hd_copy(v + 12, np_arg_addr(inp, 0), 20);
        } else {
            np_u64_32(k, 3);
            np_u64_32(v, np_be(np_arg(inp, 0) + 24, 8));
        }
        r = np_sstore(vc_a, k, v);
        np_out_len = 0;
        return r;
    }
    return np_unknown_sel(sel);
}
@legacy;
