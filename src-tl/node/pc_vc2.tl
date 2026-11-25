// node pc_vc2.tl: the Validator Config V2 precompile 0xcccccccc00..01 (T2+)
// as a callable contract at the node level. Reference: tempoxyz/tempo
// crates/precompiles/src/validator_config_v2/{mod.rs,dispatch.rs}, ip.rs,
// storage layout from precompiles-macros (#[contract], Storable) and
// storage/types/{vec.rs,bytes_like.rs}; the V1 reads of the migration go
// through pc_vc.tl's record loader.
//
// Layout (#[contract] ValidatorConfigV2):
//   0  config: owner bytes 12..31 | is_init byte 11 | init_at_height
//      bytes 3..10 | migration_skipped_count byte 2 | v1_validator_count
//      byte 1 (big-endian byte indexes of the one packed slot)
//   1  validators: Vec<ValidatorRecord>, length at 1, record i at
//      keccak(1) + 6 i:
//        +0 public_key, +1 validator_address (bytes 12..31), +2 ingress,
//        +3 egress (Solidity strings), +4 fee_recipient bytes 12..31 |
//        index bytes 4..11, +5 active_idx bytes 24..31 | added_at_height
//        bytes 16..23 | deactivated_at_height bytes 8..15
//   2  address_to_index (Mapping<Address, u64>, 1-indexed)
//   3  pubkey_to_index (Mapping<B256, u64>, 1-indexed)
//   4  next_network_identity_rotation_epoch (full slot)
//   5  active_ingress_ips (Mapping<B256, bool>), keyed by ingress_key:
//      keccak(octets(ip) || port u16 be) for IPv4, keccak(octets(ip) ||
//      scope_id u32 be || port u16 be) for IPv6
//   6  active_indices: Vec<u64> packed four per slot at keccak(6) + i / 4,
//      element i at low-order byte offset 8 (i % 4)
// A record read loads all six slots (strings with their data slots); a
// record store writes them in field order, loading each packed group
// (+1, +4, +5) first before T4; a push stores with INIT (no T5 head read
// of the strings), a write with FULL. A single packed field write is a
// read-modify-write of its slot.
//
// Before T2 every call succeeds with empty output. Signatures (addValidator,
// rotateValidator) are ed25519 over commonware's union_unique(namespace,
// keccak(chainId || contract || validator || len || ingress || len ||
// egress [|| feeRecipient])), verified by crypto/ed25519.tl. Endpoints
// are parsed by pc_ip.tl (std's SocketAddr / IpAddr, IPv4 and IPv6); string
// arguments decode as in pc_vc.tl (vc_arg_str, vc_str_utf8).

const V2_E_ALREADY_INIT = 0x0dc149f0;    // AlreadyInitialized()
const V2_E_INGRESS = 0x8591b353;         // IngressAlreadyExists(string)
const V2_E_EMPTY_V1 = 0x77c218dd;        // EmptyV1ValidatorSet()
const V2_E_MIG_INDEX = 0x34e4bb70;       // InvalidMigrationIndex()
const V2_E_PUBKEY = 0xa2d0fee8;          // InvalidPublicKey()
const V2_E_SIG = 0x8baa579f;             // InvalidSignature()
const V2_E_SIG_FMT = 0x8529df1f;         // InvalidSignatureFormat()
const V2_E_VADDR = 0x713ce511;           // InvalidValidatorAddress()
const V2_E_MIG_INCOMPLETE = 0xcf45835b;  // MigrationNotComplete()
const V2_E_NOT_INIT = 0x87138d5c;        // NotInitialized()
const V2_E_NOT_IP = 0xda00093e;          // NotIp(string,string)
const V2_E_NOT_IPPORT = 0x443ba5f5;      // NotIpPort(string,string)
const V2_E_INVALID_IP = 0xc87d8830;      // InvalidIp(string,string)
const V2_E_PK_EXISTS = 0xbfa96094;       // PublicKeyAlreadyExists()
const V2_E_UNAUTH = 0x82b42900;          // Unauthorized()
const V2_E_ADDR_HAS = 0x77a6ca7e;        // AddressAlreadyHasValidator()
const V2_E_DEACTIVATED = 0xfb1ba7c3;     // ValidatorAlreadyDeactivated()
const V2_E_NOT_FOUND = 0x580e542f;       // ValidatorNotFound()

// Event topics: ValidatorAdded, ValidatorDeactivated, FeeRecipientUpdated,
// IpAddressesUpdated, ValidatorOwnershipTransferred, OwnershipTransferred,
// ValidatorMigrated, NetworkIdentityRotationEpochSet, Initialized,
// SkippedValidatorMigration, ValidatorRotated.
const V2_T_ADDED = 0;
const V2_T_DEACT = 1;
const V2_T_FEE = 2;
const V2_T_IP = 3;
const V2_T_VOWN = 4;
const V2_T_OWN = 5;
const V2_T_MIGRATED = 6;
const V2_T_EPOCH = 7;
const V2_T_INIT = 8;
const V2_T_SKIP = 9;
const V2_T_ROTATED = 10;
const V2_NT = 11;
var v2_th: [u8; 704] = "2f013b45d5e1f23545bf878cd3fd902f5a327541c96f83fc826a2d9bb25d79a167d2695de7744d47781e04f4e6e3c98540bd3efdf5eba283c32734701cf0d24022b6921469e5c41d4013782fda1738d3f501be71802a08377c25987f0a2a68c0241dec1e5ad7db0fa5d3d80c9fb8362e665dd623a4453decff244990e5db64b4424eaa11c8177b4916856bb34ad6fb8843c76b6c3a3ef340925dc733e3203fac8be0079c531659141344cd1fd0a4f28419497f9722a3daafe3b4186f6b6457e02e1e3dd2e695e031b81bb15d615eed5ff5ccd3f3334a6181e52dc878473b859c713bea732fe97c115b54c1b99ac96d7439806000ff4970322cc60f240180e3d0c7f505b2f371ae2175ee4913f4499e1f2633a7b5936321eed1cdaeb6115181d2acac4fb2a24744049568d5be18ddc954871a3c8e805ee63a438e15e7490b908d1068b9f6c5935b37af967e63040bf1a8540171c0bd0255180625784b00f5dd3b";
// The two signature namespaces (39 + 42 bytes) and the four parse errors'
// Display texts (input was not of the form <ip>:<port> in backquotes: 39,
// input was not a valid IP address: 32, IP address exceeds 255 bytes: 28,
// IPv4-mapped IPv6 address; use the IPv4 form: 43).
const V2_TXT_LEN = 223;
var v2_txt: [u8; V2_TXT_LEN] = "TEMPO_VALIDATOR_CONFIG_V2_ADD_VALIDATORTEMPO_VALIDATOR_CONFIG_V2_ROTATE_VALIDATORinput was not of the form `<ip>:<port>`input was not a valid IP addressIP address exceeds 255 bytesIPv4-mapped IPv6 address; use the IPv4 form";
// v2_rev_parse messages
const V2_M_IPPORT = 0;
const V2_M_IP = 1;
const V2_M_LONG = 2;
const V2_M_MAPPED = 3;

var v2_inited: u64;
var v2_a: u64;           // 0xcccccccc00..01
var v2_topics: u64;      // V2_NT topics, 32 bytes each
var v2_txb: u64;         // v2_txt copied to the arena
var v2_b: u64;           // scratch words v2_b + 32k, k < 40
var v2_ev: u64;          // event data / signed message (two strings and a head)
var v2_evt: u64;         // event topics buffer (4 words)
var v2_cfg: u64;         // config slot as read (32)
// the loaded record (v2_rec_load), also the record v2_rec_store writes
var v2_pk: u64;
var v2_ad: u64;          // validator address (20)
var v2_in: u64;
var v2_inl: u64;
var v2_eg: u64;
var v2_egl: u64;
var v2_fee: u64;         // fee recipient (20)
var v2_idx: u64;
var v2_aidx: u64;
var v2_added: u64;
var v2_deact: u64;
var v2_sl: u64;          // v2_load_str: length
var v2_ip: u64;          // ingress_key preimage (at most 22)

@once fn v2_init() -> u64 {
    if v2_inited == 1 {
        return 0;
    }
    v2_inited = 1;
    v2_a = np_c20(0xcccccccc);
    store8(v2_a + 19, 1);
    v2_topics = nd_alloc(32 * V2_NT);
    let i = 0;
    while i < 32 * V2_NT fuel 352 {
        store8(v2_topics + i, hex_val(v2_th[2 * i]) * 16 + hex_val(v2_th[2 * i + 1]));
        i = i + 1;
    }
    v2_txb = nd_alloc(V2_TXT_LEN + 1);
    i = 0;
    while i < V2_TXT_LEN fuel V2_TXT_LEN {
        store8(v2_txb + i, v2_txt[i]);
        i = i + 1;
    }
    v2_b = nd_alloc(32 * 40);
    v2_ev = nd_mmap(2 * VC_STRCAP + 1024);
    v2_evt = nd_alloc(128);
    v2_cfg = nd_alloc(32);
    v2_pk = nd_alloc(32);
    v2_ad = nd_alloc(32);
    v2_in = nd_mmap(VC_STRCAP + 64);
    v2_eg = nd_mmap(VC_STRCAP + 64);
    v2_fee = nd_alloc(32);
    v2_ip = nd_alloc(32);
    return 0;
}

@trusted("word k of v2_b, its init: arena_alloc(32 * 40); k <= 38; before the init v2_b is 0 and the word is below 64 KiB, so a use faults") @span(return, 32) @pre(k <= 38) fn v2_w(k: u64) -> u64 {
    return v2_b + 32 * k;
}

@total @pre(t <= 10) fn v2_topic(t: u64) -> u64 {
    return v2_topics + 32 * t;
}

// ---- slots ---------------------------------------------------------------

// Base slot of validators[i]: keccak(pad(1)) + 6 i.
@total fn v2_rec_base(i: u64, out32: u64) -> u64 {
    let k = v2_w(0);
    let d = v2_w(1);
    np_u64_32(k, 1);
    keccak256(k, 32, d);
    return vc_slot(out32, d, wmul(6, i));
}

// Slot of active_indices element i into out32 (byte offset 8 (i % 4)).
@total fn v2_ai_slot(i: u64, out32: u64) -> u64 {
    let k = v2_w(0);
    let d = v2_w(1);
    np_u64_32(k, 6);
    keccak256(k, 32, d);
    return vc_slot(out32, d, i / 4);
}

// Big-endian byte index of active_indices element i inside its slot.
@total fn v2_ai_off(i: u64) -> u64 {
    return 24 - 8 * (i % 4);
}

// The length of the Vec at slot 'slot' into np_pid (UnderOverflow past u32).
fn v2_vlen(slot: u64) -> u64 {
    let k = v2_w(2);
    let v = v2_w(3);
    np_u64_32(k, slot);
    let r = np_sload(v2_a, k, v);
    if r != NP_OK {
        return r;
    }
    if hd_iszero(v, 28) == 0 {
        return np_uns(141);                     // unreachable: Rust Panic(0x11) past u32; vecs only grow by push
    }
    np_pid = np_be(v + 24, 8);
    return NP_OK;
}

fn v2_set_len(slot: u64, len: u64) -> u64 {
    let k = v2_w(2);
    let v = v2_w(3);
    np_u64_32(k, slot);
    np_u64_32(v, len);
    return np_sstore(v2_a, k, v);
}

// config.read(): slot 0 into v2_cfg.
fn v2_cfg_read() -> u64 {
    let k = v2_w(4);
    np_u64_32(k, 0);
    return np_sload(v2_a, k, v2_cfg);
}

// config.write(v2_cfg): before T4 the packed group is loaded first.
fn v2_cfg_write() -> u64 {
    let k: Packed = v2_w(4);
    np_u64_32(k, 0);
    return np_group_store(v2_a, k, v2_cfg);
}

fn v2_cfg_init() -> u64 {
    return load8(v2_cfg + 11) != 0;
}

// A u64 mapping value (address_to_index 2 / pubkey_to_index 3) into np_pid.
fn v2_map_u64(key: u64, klen: u64, slot: u64) -> u64 {
    let k = v2_w(5);
    let v = v2_w(6);
    hd_map(k, key, klen, slot);
    let r = np_sload(v2_a, k, v);
    if r != NP_OK {
        return r;
    }
    np_pid = np_be(v + 24, 8);
    return NP_OK;
}

fn v2_map_put(key: u64, klen: u64, slot: u64, val: u64) -> u64 {
    let k = v2_w(5);
    let v = v2_w(6);
    hd_map(k, key, klen, slot);
    np_u64_32(v, val);
    return np_sstore(v2_a, k, v);
}

// Read-modify-write of nb bytes at big-endian index off of slot s32.
fn v2_put_packed(s32: u64, off: u64, nb: u64, val: u64) -> u64 {
    let v = v2_w(7);
    let r = np_sload(v2_a, s32, v);
    if r != NP_OK {
        return r;
    }
    if off > 24 || nb > 8 {
        return np_uns(122);     // unreachable: callers pass off <= 24, nb <= 8
    }
    let i = 0;
    while i < nb fuel 32 {
        let j = nb - i;                 // i < nb: j >= 1
        store8(v + off + j - 1, (val >> (8 * i)) & 255);
        i = i + 1;
    }
    return np_sstore(v2_a, s32, v);
}

// ---- strings (bytes_like.rs) -----------------------------------------------

fn v2_load_str(s32: u64, dst: u64) -> u64 {
    let v = v2_w(8);
    let r = np_sload(v2_a, s32, v);
    if r != NP_OK {
        return r;
    }
    if (load8(v + 31) & 1) == 0 {
        let l = load8(v + 31) / 2;
        if l > 31 {
            return np_uns(142);         // unreachable: Rust Fatal (short string length); only this precompile writes heads
        }
        hd_copy(dst, v, l);
        v2_sl = l;
        return NP_OK;
    }
    let l = vc_long_len(v);
    if l == 0xffffffffffffffff || l > VC_STRCAP {
        return np_uns(143);                     // unreachable: only calldata-bounded strings are stored
    }
    let ds = v2_w(9);
    keccak256(s32, 32, ds);
    let ck = v2_w(10);
    let i = 0;
    while i * 32 < l fuel VC_NCH {
        vc_slot(ck, ds, i);
        r = np_sload(v2_a, ck, v);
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
    v2_sl = l;
    return NP_OK;
}

// ---- records ---------------------------------------------------------------

// validators[i].read() into the v2_* record.
fn v2_rec_load(i: u64) -> u64 {
    let b = v2_w(14);
    let s = v2_w(15);
    let v = v2_w(16);
    v2_rec_base(i, b);
    let r = np_sload(v2_a, b, v2_pk);
    if r != NP_OK {
        return r;
    }
    vc_slot(s, b, 1);
    r = np_sload(v2_a, s, v);
    if r != NP_OK {
        return r;
    }
    hd_copy(v2_ad, v + 12, 20);
    vc_slot(s, b, 2);
    r = v2_load_str(s, v2_in);
    if r != NP_OK {
        return r;
    }
    v2_inl = v2_sl;
    vc_slot(s, b, 3);
    r = v2_load_str(s, v2_eg);
    if r != NP_OK {
        return r;
    }
    v2_egl = v2_sl;
    vc_slot(s, b, 4);
    r = np_sload(v2_a, s, v);
    if r != NP_OK {
        return r;
    }
    hd_copy(v2_fee, v + 12, 20);
    v2_idx = np_be(v + 4, 8);
    vc_slot(s, b, 5);
    r = np_sload(v2_a, s, v);
    if r != NP_OK {
        return r;
    }
    v2_aidx = np_be(v + 24, 8);
    v2_added = np_be(v + 16, 8);
    v2_deact = np_be(v + 8, 8);
    return NP_OK;
}

// The packed group at slot s32 as the struct store starts it: its old value
// before T4, zero from T4.
fn v2_group(s32: u64, v: u64) -> u64 {
    hd_zero(v, 32);
    if gas_tempo < Fork.T4 {
        return np_sload(v2_a, s32, v);
    }
    return NP_OK;
}

// validators[i].write(record) (init = 1: the push's INIT store).
fn v2_rec_store(i: u64, init: u64) -> u64 {
    let b = v2_w(14);
    let s = v2_w(15);
    let v = v2_w(16);
    v2_rec_base(i, b);
    let r = np_sstore(v2_a, b, v2_pk);
    if r != NP_OK {
        return r;
    }
    vc_slot(s, b, 1);
    r = v2_group(s, v);
    if r != NP_OK {
        return r;
    }
    hd_copy(v + 12, v2_ad, 20);
    r = np_sstore(v2_a, s, v);
    if r != NP_OK {
        return r;
    }
    vc_slot(s, b, 2);
    r = np_store_str(v2_a, s, v2_in, v2_inl, 1 - init);
    if r != NP_OK {
        return r;
    }
    vc_slot(s, b, 3);
    r = np_store_str(v2_a, s, v2_eg, v2_egl, 1 - init);
    if r != NP_OK {
        return r;
    }
    vc_slot(s, b, 4);
    r = v2_group(s, v);
    if r != NP_OK {
        return r;
    }
    hd_copy(v + 12, v2_fee, 20);
    hd_put64be(v + 4, v2_idx);
    r = np_sstore(v2_a, s, v);
    if r != NP_OK {
        return r;
    }
    vc_slot(s, b, 5);
    r = v2_group(s, v);
    if r != NP_OK {
        return r;
    }
    hd_put64be(v + 24, v2_aidx);
    hd_put64be(v + 16, v2_added);
    hd_put64be(v + 8, v2_deact);
    return np_sstore(v2_a, s, v);
}

// validators[i].deactivated_at_height into np_pid.
fn v2_deact_of(i: u64) -> u64 {
    let b = v2_w(17);
    let v = v2_w(18);
    v2_rec_base(i, b);
    vc_slot(b, b, 5);
    let r = np_sload(v2_a, b, v);
    if r != NP_OK {
        return r;
    }
    np_pid = np_be(v + 8, 8);
    return NP_OK;
}

// get_active_validator(idx): the record into v2_*.
fn v2_get_active(idx: u64) -> u64 {
    let r = v2_vlen(1);
    if r != NP_OK {
        return r;
    }
    if idx >= np_pid {
        return np_rev(V2_E_NOT_FOUND);
    }
    r = v2_rec_load(idx);
    if r != NP_OK {
        return r;
    }
    if v2_deact != 0 {
        return np_rev(V2_E_DEACTIVATED);
    }
    return NP_OK;
}

// config.read() then require_init (need_init) and require_owner_or_validator
// (val20 = 0: require_owner).
fn v2_auth(caller20: u64, need_init: u64, val20: u64) -> u64 {
    let r = v2_cfg_read();
    if r != NP_OK {
        return r;
    }
    if need_init == 1 && v2_cfg_init() == 0 {
        return np_rev(V2_E_NOT_INIT);
    }
    if hd_eq(v2_cfg + 12, caller20, 20) {
        return NP_OK;
    }
    if val20 != 0 {
        if hd_eq(val20, caller20, 20) {
            return NP_OK;
        }
    }
    return np_rev(V2_E_UNAUTH);
}

// ---- endpoints (ip.rs, std SocketAddr / IpAddr parsing) --------------------

// NotIpPort / NotIp / InvalidIp(input, Display of the parse error m, a
// V2_M_*).
fn v2_rev_parse(sel: u64, p: u64, l: u64, m: u64) -> u64 {
    if 4 + 64 + 32 + l + 32 + 64 + 32 > NP_OUTCAP {
        return np_uns(144);                     // unreachable: a lossy echo past 16 MiB needs over 5 MiB of calldata
    }
    np_rev(sel);
    let npo1 = np_o();
    np_u64_32(npo1 + 4, 64);
    let at = 4 + 64;
    at = at + vc_put_str(at, p, l);
    np_u64_32(npo1 + 36, at - 4);
    if m == V2_M_IPPORT {
        at = at + vc_put_str(at, v2_txb + 81, 39);
    } else if m == V2_M_IP {
        at = at + vc_put_str(at, v2_txb + 120, 32);
    } else if m == V2_M_LONG {
        at = at + vc_put_str(at, v2_txb + 152, 28);
    } else {
        at = at + vc_put_str(at, v2_txb + 180, 43);
    }
    np_out_len = at;
    return NP_REV;
}

// IngressAlreadyExists(ingress)
fn v2_rev_ingress(p: u64, l: u64) -> u64 {
    np_rev(V2_E_INGRESS);
    np_u64_32(np_out + 4, 32);
    np_out_len = wadd(36, vc_put_str(36, p, l));
    return NP_REV;
}

// validate_endpoints(ingress, egress): IpAddrWithPort::parse(ingress), then
// IpAddr::parse(egress); from T14 each is InvalidIp when longer than 255
// bytes (before parsing) or when it parses as an IPv4-mapped IPv6 address.
fn v2_validate(ip: u64, il: u64, ep: u64, el: u64) -> u64 {
    if gas_tempo >= Fork.T14 && il > 255 {
        return v2_rev_parse(V2_E_INVALID_IP, ip, il, V2_M_LONG);
    }
    let k = ip_sock(ip, il);
    if k == 0 {
        return v2_rev_parse(V2_E_NOT_IPPORT, ip, il, V2_M_IPPORT);
    }
    if gas_tempo >= Fork.T14 && k == 6 && ip_mapped() {
        return v2_rev_parse(V2_E_INVALID_IP, ip, il, V2_M_MAPPED);
    }
    if gas_tempo >= Fork.T14 && el > 255 {
        return v2_rev_parse(V2_E_INVALID_IP, ep, el, V2_M_LONG);
    }
    k = ip_addr(ep, el);
    if k == 0 {
        return v2_rev_parse(V2_E_NOT_IP, ep, el, V2_M_IP);
    }
    if gas_tempo >= Fork.T14 && k == 6 && ip_mapped() {
        return v2_rev_parse(V2_E_INVALID_IP, ep, el, V2_M_MAPPED);
    }
    return NP_OK;
}

// ingress_key(p[0..l]) into out32 (NotIpPort when not a socket address).
fn v2_ingress_key(p: u64, l: u64, out32: u64) -> u64 {
    let k = ip_sock(p, l);
    if k == 0 {
        return v2_rev_parse(V2_E_NOT_IPPORT, p, l, V2_M_IPPORT);
    }
    keccak256(v2_ip, ip_key_pre(v2_ip, k), out32);
    return NP_OK;
}

// active_ingress_ips[key32] into np_flag.
fn v2_ingress_used(key32: u64) -> u64 {
    let k = v2_w(19);
    let v = v2_w(20);
    hd_map(k, key32, 32, 5);
    let r = np_sload(v2_a, k, v);
    if r != NP_OK {
        return r;
    }
    np_flag = hd_iszero(v, 32) == 0;
    return NP_OK;
}

fn v2_ingress_set(key32: u64, on: u64) -> u64 {
    let k = v2_w(19);
    let v = v2_w(20);
    hd_map(k, key32, 32, 5);
    np_u64_32(v, on);
    return np_sstore(v2_a, k, v);
}

// require_unique_ingress(p[0..l]): the key into out32.
fn v2_unique_ingress(p: u64, l: u64, out32: u64) -> u64 {
    let r = v2_ingress_key(p, l, out32);
    if r != NP_OK {
        return r;
    }
    r = v2_ingress_used(out32);
    if r != NP_OK {
        return r;
    }
    if np_flag {
        return v2_rev_ingress(p, l);
    }
    return NP_OK;
}

// update_ingress_ip_tracking(old, new).
fn v2_track_ingress(op: u64, ol: u64, np: u64, nl: u64) -> u64 {
    let ok = v2_w(21);
    let nk = v2_w(22);
    let r = v2_ingress_key(op, ol, ok);
    if r != NP_OK {
        return r;
    }
    r = v2_ingress_key(np, nl, nk);
    if r != NP_OK {
        return r;
    }
    if hd_eq(ok, nk, 32) {
        return NP_OK;
    }
    r = v2_ingress_used(nk);
    if r != NP_OK {
        return r;
    }
    if np_flag {
        return v2_rev_ingress(np, nl);
    }
    r = v2_ingress_set(ok, 0);
    if r != NP_OK {
        return r;
    }
    return v2_ingress_set(nk, 1);
}

// ---- keys and signatures -----------------------------------------------------

// PublicKey::decode: 1 when pk32 is a valid ed25519 point encoding.
fn v2_pk_ok(pk32: u64) -> u64 {
    ed_setup();
    return ed_decode(ED_PA, pk32);
}

// require_new_pubkey(pk32)
fn v2_new_pubkey(pk32: u64) -> u64 {
    if hd_iszero(pk32, 32) {
        return np_rev(V2_E_PUBKEY);
    }
    let r = v2_map_u64(pk32, 32, 3);
    if r != NP_OK {
        return r;
    }
    if np_pid != 0 {
        return np_rev(V2_E_PK_EXISTS);
    }
    return NP_OK;
}

// require_new_address(a20)
fn v2_new_address(a20: u64) -> u64 {
    if hd_iszero(a20, 20) {
        return np_rev(V2_E_VADDR);
    }
    let r = v2_map_u64(a20, 20, 2);
    if r != NP_OK {
        return r;
    }
    if np_pid != 0 {
        r = v2_deact_of(np_pid - 1);
        if r != NP_OK {
            return r;
        }
        if np_pid == 0 {
            return np_rev(V2_E_ADDR_HAS);
        }
    }
    return NP_OK;
}

// verify_validator_signature: fee20 = 0 for a rotation.
fn v2_verify(pk32: u64, sig: u64, sl: u64, val20: u64, ip: u64, il: u64, ep: u64, el: u64, fee20: u64) -> u64 {
    if sl != 64 {
        return np_rev(V2_E_SIG_FMT);
    }
    if il > 255 || el > 255 {
        // Rust panics here (IpAddrWithPort::len expect); unreachable: no
        // valid block has it
        return np_uns(147);
    }
    let m = v2_ev;
    hd_put64be(m, load64(np_env + BE_CHAIN_ID));
    hd_copy(m + 8, v2_a, 20);
    hd_copy(m + 28, val20, 20);
    store8(m + 48, il);
    hd_copy(m + 49, ip, il);
    let at = 49 + il;
    store8(m + at, el);
    hd_copy(m + at + 1, ep, el);
    at = at + 1 + el;
    let ns = v2_txb + 39;
    let nsl = 42;
    if fee20 != 0 {
        hd_copy(m + at, fee20, 20);
        at = at + 20;
        ns = v2_txb;
        nsl = 39;
    }
    let msg = v2_w(23);
    keccak256(m, at, msg);
    if v2_pk_ok(pk32) == 0 {
        return np_rev(V2_E_PUBKEY);
    }
    let sg = v2_w(24);
    hd_copy(sg, sig, 64);
    let pk = v2_w(26);
    hd_copy(pk, pk32, 32);
    if ed25519_verify_ns(pk, ns, nsl, msg, 32, sg) != 0 {
        return np_rev(V2_E_SIG);
    }
    return NP_OK;
}

// ---- events -----------------------------------------------------------------

fn v2_t_u64(k: u64, v: u64) -> u64 {
    return np_u64_32(v2_evt + 32 * k, v);
}

fn v2_t_addr(k: u64, a20: u64) -> u64 {
    hd_zero(v2_evt + 32 * k, 12);
    hd_copy(v2_evt + 32 * k + 12, a20, 20);
    return 0;
}

fn v2_d_addr(at: u64, a20: u64) -> u64 {
    hd_zero(v2_ev + at, 12);
    hd_copy(v2_ev + at + 12, a20, 20);
    return 0;
}

// An ABI string at v2_ev + at; returns the bytes written.
fn v2_d_str(at: u64, p: u64, l: u64) -> u64 {
    np_u64_32(v2_ev + at, l);
    let w = (l + 31) / 32 * 32;
    hd_zero(v2_ev + at + 32, w);
    hd_copy(v2_ev + at + 32, p, l);
    return wadd(32, w);
}

fn v2_emit(t: u64, ntop: u64, n: u64) -> u64 {
    hd_copy(v2_evt, v2_topic(t), 32);
    return np_emit(v2_a, ntop, v2_evt, v2_ev, n);
}

// The (ingress, egress) string pair after a data head of nh words whose
// string offsets sit at words oi and oe; returns the data size.
fn v2_d_strs(nh: u64, oi: u64, oe: u64, ip: u64, il: u64, ep: u64, el: u64) -> u64 {
    let at = 32 * nh;
    np_u64_32(v2_ev + 32 * oi, at);
    at = wadd(at, v2_d_str(at, ip, il));
    np_u64_32(v2_ev + 32 * oe, at);
    return wadd(at, v2_d_str(at, ep, el));
}

// ---- mutators ------------------------------------------------------------------

// append_validator(the record in v2_*; index and active_idx set here): the
// index into np_pid.
fn v2_append() -> u64 {
    let r = v2_vlen(1);
    if r != NP_OK {
        return r;
    }
    let count = np_pid;
    v2_aidx = 0;
    if v2_deact == 0 {
        // active_indices.push(count + 1)
        r = v2_vlen(6);
        if r != NP_OK {
            return r;
        }
        let al = np_pid;
        let s = v2_w(25);
        v2_ai_slot(al, s);
        r = v2_put_packed(s, v2_ai_off(al), 8, wadd(count, 1));     // count < 2^32
        if r != NP_OK {
            return r;
        }
        r = v2_set_len(6, wadd(al, 1));     // al < 2^32
        if r != NP_OK {
            return r;
        }
        r = v2_vlen(6);
        if r != NP_OK {
            return r;
        }
        v2_aidx = np_pid;
    }
    v2_idx = count;
    // validators.push(v)
    r = v2_vlen(1);
    if r != NP_OK {
        return r;
    }
    let len = np_pid;
    r = v2_rec_store(len, 1);
    if r != NP_OK {
        return r;
    }
    r = v2_set_len(1, wadd(len, 1));        // len < 2^32
    if r != NP_OK {
        return r;
    }
    r = v2_map_put(v2_pk, 32, 3, wadd(count, 1));
    if r != NP_OK {
        return r;
    }
    r = v2_map_put(v2_ad, 20, 2, wadd(count, 1));
    if r != NP_OK {
        return r;
    }
    np_pid = count;
    return NP_OK;
}

// require_migration_owner(caller): v2_cfg updated.
fn v2_mig_owner(caller20: u64) -> u64 {
    let r = v2_cfg_read();
    if r != NP_OK {
        return r;
    }
    if v2_cfg_init() {
        return np_rev(V2_E_ALREADY_INIT);
    }
    if hd_iszero(v2_cfg + 12, 20) {
        vc_init();
        let k = v2_w(26);
        let v = v2_w(27);
        np_u64_32(k, 0);
        r = np_sload(vc_a, k, v);           // v1.owner()
        if r != NP_OK {
            return r;
        }
        r = vc_len();                        // v1.validator_count()
        if r != NP_OK {
            return r;
        }
        if np_pid == 0 {
            return np_rev(V2_E_EMPTY_V1);
        }
        hd_zero(v2_cfg, 32);
        hd_copy(v2_cfg + 12, v + 12, 20);
        store8(v2_cfg + 1, np_pid & 255);
        r = v2_cfg_write();
        if r != NP_OK {
            return r;
        }
    }
    if hd_eq(v2_cfg + 12, caller20, 20) == 0 {
        return np_rev(V2_E_UNAUTH);
    }
    return NP_OK;
}

// migrateValidator(uint64 idx)
fn v2_migrate(caller20: u64, idx: u64) -> u64 {
    let r = v2_mig_owner(caller20);
    if r != NP_OK {
        return r;
    }
    vc_init();
    let h = load64(np_env + BE_NUMBER);
    let v1n = load8(v2_cfg + 1);
    let skipped = load8(v2_cfg + 2);
    r = v2_vlen(1);
    if r != NP_OK {
        return r;
    }
    let total = np_pid + skipped;
    if total >= v1n {
        return np_rev(V2_E_MIG_INDEX);
    }
    if idx != v1n - total - 1 {
        return np_rev(V2_E_MIG_INDEX);
    }
    // v1.validators(v1.validators_array(idx))
    r = vc_len();
    if r != NP_OK {
        return r;
    }
    if idx >= np_pid {
        return vc_panic(0x32);
    }
    let k = v2_w(26);
    let v = v2_w(27);
    vc_elem_slot(idx, k);
    r = np_sload(vc_a, k, v);
    if r != NP_OK {
        return r;
    }
    let b = v2_w(28);
    vc_base(v + 12, b);
    r = vc_load(b);
    if r != NP_OK {
        return r;
    }
    hd_copy(v2_pk, vc_pk, 32);
    hd_copy(v2_ad, vc_s1 + 3, 20);
    let active = load8(vc_s1 + 31) != 0;
    let skip = 0;
    if v2_pk_ok(v2_pk) == 0 {
        skip = 1;
    }
    let el = 0;
    if skip == 0 {
        let s = ip_sock(vc_out, vc_out_len);
        if s == 0 {
            skip = 1;
        } else {
            el = ip_fmt(v2_eg, s);               // SocketAddr::ip().to_string()
        }
    }
    if skip == 0 {
        r = v2_map_u64(v2_pk, 32, 3);
        if r != NP_OK {
            return r;
        }
        if np_pid != 0 {
            skip = 1;
        }
    }
    if skip == 0 {
        r = v2_map_u64(v2_ad, 20, 2);
        if r != NP_OK {
            return r;
        }
        if np_pid != 0 {
            r = v2_deact_of(np_pid - 1);
            if r != NP_OK {
                return r;
            }
            if np_pid == 0 {
                return np_rev(V2_E_ADDR_HAS);
            }
        }
    }
    let ik = v2_w(29);
    if skip == 0 {
        r = v2_ingress_key(vc_in, vc_in_len, ik);
        if r != NP_OK {
            return r;
        }
        if active {
            r = v2_ingress_used(ik);
            if r != NP_OK {
                return r;
            }
            if np_flag {
                skip = 1;
            }
        }
    }
    if skip == 1 {
        v2_t_u64(1, idx);
        v2_t_addr(2, v2_ad);
        hd_copy(v2_ev, v2_pk, 32);
        r = v2_emit(V2_T_SKIP, 3, 32);
        if r != NP_OK {
            return r;
        }
        np_u64_32(k, 0);
        np_out_len = 0;
        let ns = skipped + 1;
        if ns > 255 {
            ns = 255;
        }
        return v2_put_packed(k, 2, 1, ns);
    }
    hd_copy(v2_in, vc_in, vc_in_len);
    v2_inl = vc_in_len;
    v2_egl = el;
    hd_zero(v2_fee, 20);
    v2_added = h;
    v2_deact = 0;
    if active == 0 {
        v2_deact = h;
    }
    r = v2_append();
    if r != NP_OK {
        return r;
    }
    let mi = np_pid;
    if active {
        r = v2_ingress_set(ik, 1);
        if r != NP_OK {
            return r;
        }
    }
    v2_t_u64(1, mi);
    v2_t_addr(2, v2_ad);
    hd_copy(v2_ev, v2_pk, 32);
    np_out_len = 0;
    return v2_emit(V2_T_MIGRATED, 3, 32);
}

// initializeIfMigrated()
fn v2_init_migrated(caller20: u64) -> u64 {
    let r = v2_mig_owner(caller20);
    if r != NP_OK {
        return r;
    }
    vc_init();
    let v1n = load8(v2_cfg + 1);
    if v1n == 0 {
        return np_rev(V2_E_MIG_INCOMPLETE);
    }
    r = v2_vlen(1);
    if r != NP_OK {
        return r;
    }
    if np_pid + load8(v2_cfg + 2) < v1n {
        return np_rev(V2_E_MIG_INCOMPLETE);
    }
    let k = v2_w(26);
    let v = v2_w(27);
    np_u64_32(k, 3);
    r = np_sload(vc_a, k, v);               // v1.get_next_full_dkg_ceremony()
    if r != NP_OK {
        return r;
    }
    np_u64_32(k, 4);
    np_u64_32(v, np_be(v + 24, 8));
    r = np_sstore(v2_a, k, v);
    if r != NP_OK {
        return r;
    }
    let h = load64(np_env + BE_NUMBER);
    hd_put64be(v2_cfg + 3, h);
    store8(v2_cfg + 11, 1);
    r = v2_cfg_write();
    if r != NP_OK {
        return r;
    }
    np_u64_32(v2_ev, h);
    np_out_len = 0;
    return v2_emit(V2_T_INIT, 1, 32);
}

// addValidator(validatorAddress, publicKey, ingress, egress, feeRecipient, signature)
fn v2_add(caller20: u64, inp: u64, n: u64) -> u64 {
    if np_need(n, 6) == 0 {
        return np_rev_empty();
    }
    let k1 = vc_arg_str(inp, n, 2);
    if k1 == 1 {
        k1 = vc_str_utf8(vc_lz0);
    }
    let ip = vc_sp;
    let il = vc_sn;
    let k2 = vc_arg_str(inp, n, 3);
    if k2 == 1 {
        k2 = vc_str_utf8(vc_lz1);
    }
    let ep = vc_sp;
    let el = vc_sn;
    if k1 == 0 || k2 == 0 {
        return np_rev_empty();
    }
    if np_arg_bytes(inp, n, 5) == 0 {
        return np_rev_empty();
    }
    if k1 == 2 || k2 == 2 {
        return np_uns(149);                     // unreachable: see vc_arg_str
    }
    let sig = np_dp;
    let sl = np_dn;
    let r = np_mut();
    if r != NP_OK {
        return r;
    }
    let va = np_arg_addr(inp, 0);
    let pk = np_arg(inp, 1);
    let fee = np_arg_addr(inp, 4);
    r = v2_auth(caller20, 1, 0);
    if r != NP_OK {
        return r;
    }
    r = v2_new_pubkey(pk);
    if r != NP_OK {
        return r;
    }
    r = v2_new_address(va);
    if r != NP_OK {
        return r;
    }
    r = v2_validate(ip, il, ep, el);
    if r != NP_OK {
        return r;
    }
    let ik = v2_w(29);
    r = v2_unique_ingress(ip, il, ik);
    if r != NP_OK {
        return r;
    }
    r = v2_verify(pk, sig, sl, va, ip, il, ep, el, fee);
    if r != NP_OK {
        return r;
    }
    r = v2_ingress_set(ik, 1);
    if r != NP_OK {
        return r;
    }
    hd_copy(v2_pk, pk, 32);
    hd_copy(v2_ad, va, 20);
    hd_copy(v2_in, ip, il);
    v2_inl = il;
    hd_copy(v2_eg, ep, el);
    v2_egl = el;
    hd_copy(v2_fee, fee, 20);
    v2_added = load64(np_env + BE_NUMBER);
    v2_deact = 0;
    r = v2_append();
    if r != NP_OK {
        return r;
    }
    let index = np_pid;
    // ValidatorAdded(index, validatorAddress, publicKey, ingress, egress, feeRecipient)
    v2_t_u64(1, index);
    v2_t_addr(2, va);
    hd_copy(v2_ev, pk, 32);
    v2_d_addr(96, fee);
    let dn = v2_d_strs(4, 1, 2, ip, il, ep, el);
    r = v2_emit(V2_T_ADDED, 3, dn);
    if r != NP_OK {
        return r;
    }
    return np_ret64(index);
}

// deactivateValidator(uint64 idx)
fn v2_deactivate(caller20: u64, idx: u64) -> u64 {
    let r = v2_get_active(idx);
    if r != NP_OK {
        return r;
    }
    let va = v2_w(30);
    hd_copy(va, v2_ad, 20);
    r = v2_auth(caller20, 0, va);
    if r != NP_OK {
        return r;
    }
    let ik = v2_w(29);
    r = v2_ingress_key(v2_in, v2_inl, ik);
    if r != NP_OK {
        return r;
    }
    r = v2_ingress_set(ik, 0);
    if r != NP_OK {
        return r;
    }
    let h = load64(np_env + BE_NUMBER);
    let s = v2_w(31);
    v2_rec_base(idx, s);
    vc_slot(s, s, 5);
    r = v2_put_packed(s, 8, 8, h);
    if r != NP_OK {
        return r;
    }
    if v2_aidx == 0 {
        return np_uns(150);                     // unreachable: an active record has active_idx >= 1
    }
    let ai = v2_aidx - 1;
    r = v2_vlen(6);
    if r != NP_OK {
        return r;
    }
    if np_pid == 0 {
        return np_uns(150);                     // unreachable: active_indices holds the active record
    }
    let last = np_pid - 1;
    let as = v2_w(32);
    let v = v2_w(33);
    if ai != last {
        v2_ai_slot(last, as);
        r = np_sload(v2_a, as, v);
        if r != NP_OK {
            return r;
        }
        let moved = np_be(v + v2_ai_off(last), 8);
        v2_ai_slot(ai, as);
        r = v2_put_packed(as, v2_ai_off(ai), 8, moved);
        if r != NP_OK {
            return r;
        }
        if moved == 0 {
            return np_uns(150);             // unreachable: active_indices entries are 1-based
        }
        v2_rec_base(moved - 1, s);
        vc_slot(s, s, 5);
        r = v2_put_packed(s, 24, 8, ai + 1);
        if r != NP_OK {
            return r;
        }
    }
    // active_indices.pop()
    r = v2_vlen(6);
    if r != NP_OK {
        return r;
    }
    let pl = np_pid;
    if pl > 0 {
        v2_ai_slot(pl - 1, as);
        r = np_sload(v2_a, as, v);
        if r != NP_OK {
            return r;
        }
        r = v2_put_packed(as, v2_ai_off(pl - 1), 8, 0);
        if r != NP_OK {
            return r;
        }
        r = v2_set_len(6, pl - 1);
        if r != NP_OK {
            return r;
        }
    }
    v2_rec_base(idx, s);
    vc_slot(s, s, 5);
    r = v2_put_packed(s, 24, 8, 0);
    if r != NP_OK {
        return r;
    }
    v2_t_u64(1, idx);
    v2_t_addr(2, va);
    np_out_len = 0;
    return v2_emit(V2_T_DEACT, 3, 0);
}

// rotateValidator's signature (node abi .. arg signature bytes
// v2_sig_arg): its bytes as np_arg_bytes left them, kept for v2_rot_check
// (Signature::decode is a step of the verification there).
var v2_sgp: u64;
var v2_sgn: u64;

fn v2_sig_arg(d: u64) -> u64 {
    v2_sgp = np_dp;
    v2_sgn = np_dn;
    return NP_OK;
}

// rotateValidator's checks (node hook rotate_validator rot_check), given
// the record's address, after require_new_pubkey: validate_endpoints,
// require_unique_ingress, verify_validator_signature and
// update_ingress_ip_tracking(the record's ingress, the new one).
fn v2_rot_check(v: u64) -> u64 {
    if v2_big != 0 {
        return np_uns(149);                     // unreachable: see vc_arg_str
    }
    let op = tlg_validator_config_v2_node_vsp(2);
    if op == 0 {
        return np_uns(77);                      // unreachable: the op reads its record first
    }
    let va = v2_w(30);
    w_to_be(va, 0, v);
    let ip = v2_sp[0];
    let il = v2_sn[0];
    let r = v2_validate(ip, il, v2_sp[1], v2_sn[1]);
    if r != NP_OK {
        return r;
    }
    r = v2_unique_ingress(ip, il, v2_w(29));
    if r != NP_OK {
        return r;
    }
    r = v2_verify(np_arg(v2_inp, 1), v2_sgp, v2_sgn, va + 12, ip, il, v2_sp[1], v2_sn[1], 0);
    if r != NP_OK {
        return r;
    }
    return v2_track_ingress(op, tlg_validator_config_v2_node_vsn(2), ip, il);
}

// rotateValidator's push of the old identity (node hook rotate_validator
// rot_push), given the index: validators[idx].read() (the reference reads
// it after the push; every write here and after is apart from the others'
// slots, so reading it first leaves the gas as is), the record pushed with
// index validators.len() and deactivated at the block's height (INIT), and
// pubkey_to_index[old key] set to it. v2_rk_app and v2_w(34) (the old key)
// stay for the log.
var v2_rk_app: u64;

fn v2_rot_push(v: u64) -> u64 {
    let x = v2_w(31);
    w_to_be(x, 0, v);
    let r = v2_rec_load(np_be(x + 24, 8));
    if r != NP_OK {
        return r;
    }
    let opk = v2_w(34);
    hd_copy(opk, v2_pk, 32);
    r = v2_vlen(1);
    if r != NP_OK {
        return r;
    }
    let app = np_pid;
    r = v2_vlen(1);
    if r != NP_OK {
        return r;
    }
    v2_rk_app = app;
    v2_idx = app;
    v2_aidx = 0;
    v2_deact = load64(np_env + BE_NUMBER);
    r = v2_rec_store(app, 1);
    if r != NP_OK {
        return r;
    }
    r = v2_set_len(1, app + 1);
    if r != NP_OK {
        return r;
    }
    return v2_map_put(opk, 32, 3, app + 1);
}

// ValidatorRotated(index, deactivatedIndex, validatorAddress, oldPublicKey,
// newPublicKey, ingress, egress, caller), after a rotateValidator call
// (node emit); its arguments at a, the address v2_rot_check read.
fn v2_rot_log(a: u64) -> u64 {
    let c = v2_w(32);
    w_to_be(c, 0, a);
    let x = v2_w(31);
    w_to_be(x, 0, a + 32);
    v2_t_u64(1, np_be(x + 24, 8));
    v2_t_u64(2, v2_rk_app);
    v2_t_addr(3, v2_w(30) + 12);
    hd_copy(v2_ev, v2_w(34), 32);
    hd_copy(v2_ev + 32, np_arg(v2_inp, 1), 32);
    v2_d_addr(128, c + 12);
    let dn = v2_d_strs(5, 2, 3, v2_sp[0], v2_sn[0], v2_sp[1], v2_sn[1]);
    return v2_emit(V2_T_ROTATED, 4, dn);
}

// transferValidatorOwnership's require_new_address lookup (the generated
// module's host input addr_free; its op checks zero first): np_flag = 1
// when the address at key word k0 has no active validator: its
// address_to_index (a u64, Panic(0x11) past it), then, when set, that
// record's deactivated_at_height alone.
fn v2_addr_free_in(k0: u64) -> u64 {
    v2_init();
    let a = v2_w(35);
    let k = v2_w(5);
    let v = v2_w(6);
    w_to_be(a, 0, k0);
    hd_map(k, a + 12, 20, 2);
    let r = np_sload(v2_a, k, v);
    if r != NP_OK {
        return r;
    }
    if hd_iszero(v, 24) == 0 {
        return np_t20_ovf();
    }
    np_flag = 1;
    let i1 = np_be(v + 24, 8);
    if i1 != 0 {
        r = v2_deact_of(i1 - 1);
        if r != NP_OK {
            return r;
        }
        np_flag = np_pid != 0;
    }
    return NP_OK;
}

// String argument jj of a generated call (node abi .. arg P string
// v2_str_arg), the declaration's string k (0 or 1): 1 with its bytes'
// address at o and their count at o + 8, kept for the host steps
// (v2_sp, v2_sn), or 0 on a decode error (vc_arg_str; from T11 invalid
// UTF-8, vc_str_utf8, which before T11 replaces it in buffer k).
var v2_sp: [u64; 2];
var v2_sn: [u64; 2];
var v2_big: u64;         // a string past VC_STRCAP (unreachable: see vc_arg_str)
var v2_inp: u64;         // the call's input, for rotateValidator's host steps

fn v2_str_arg(inp: u64, n: u64, jj: u64, k: u64, o: u64) -> u64 {
    v2_init();
    vc_init();
    if k == 0 {
        v2_big = 0;
        v2_inp = inp;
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
        v2_big = 1;
        vc_sp = inp;
        vc_sn = 0;
    } else if r == 0 {
        return 0;
    }
    v2_sp[k & 1] = vc_sp;
    v2_sn[k & 1] = vc_sn;
    store64(o, vc_sp);
    store64(o + 8, vc_sn);
    return 1;
}

// setIpAddresses' host step (node hook set_ip_addresses ip_step), after
// its authorization: validate_endpoints(ingress, egress), then
// update_ingress_ip_tracking(the record's ingress, the new one).
fn v2_ip_step(v: u64) -> u64 {
    if v2_big != 0 {
        return np_uns(149);                     // unreachable: see vc_arg_str
    }
    let op = tlg_validator_config_v2_node_vsp(2);
    if op == 0 {
        return np_uns(77);                      // unreachable: the op reads its record first
    }
    let r = v2_validate(v2_sp[0], v2_sn[0], v2_sp[1], v2_sn[1]);
    if r != NP_OK {
        return r;
    }
    return v2_track_ingress(op, tlg_validator_config_v2_node_vsn(2), v2_sp[0], v2_sn[0]);
}

// IpAddressesUpdated(index, ingress, egress, caller), after a setIpAddresses
// call (node emit); its arguments at a.
fn v2_ip_log(a: u64) -> u64 {
    let c = v2_w(30);
    w_to_be(c, 0, a);
    let x = v2_w(31);
    w_to_be(x, 0, a + 32);
    v2_t_u64(1, np_be(x + 24, 8));
    v2_d_addr(64, c + 12);
    let dn = v2_d_strs(3, 0, 1, v2_sp[0], v2_sn[0], v2_sp[1], v2_sn[1]);
    return v2_emit(V2_T_IP, 2, dn);
}

// ---- dispatch -------------------------------------------------------------------

// The precompile's call: before T2 an empty contract (every call succeeds
// with empty output, the input charged); from T2 gen0's module
// (examples/precompiles/validator_config_v2_node.tl), which passes the
// selectors it does not run to np_vc2_rest.
var np_a_vc2: u64;        // 0xcccccccc00..01, the module's account

fn np_valconf2(caller20: u64, inp: u64, n: u64) -> u64 {
    if np_a_vc2 == 0 {
        np_a_vc2 = np_c20(0xcccccccc);
        store8(np_a_vc2 + 19, 1);
    }
    if gas_tempo < Fork.T2 {
        let r = np_use(np_input_cost(n));
        if r != NP_OK {
            return r;
        }
        np_out_len = 0;
        return NP_OK;
    }
    tlg_validator_config_v2_node_in_height = load64(np_env + BE_NUMBER);
    return tlg_validator_config_v2_node_abi(caller20, inp, n);
}

// The selectors gen0's module does not run, past its input charge and
// np_abi_ok.
fn np_vc2_rest(caller20: u64, inp: u64, n: u64, sel: u64) -> u64 {
    v2_init();
    vc_init();
    let r = NP_OK;
    if sel == 0x6dcf616a {
        return v2_add(caller20, inp, n);
    }
    if sel == 0x8f289544 || sel == 0xc8e73200 {
        // deactivateValidator / migrateValidator (uint64)
        if np_need(n, 1) == 0 {
            return np_rev_empty();
        }
        r = np_mut();
        if r != NP_OK {
            return r;
        }
        let x = np_be(np_arg(inp, 0) + 24, 8);
        if sel == 0x8f289544 {
            return v2_deactivate(caller20, x);
        }
        return v2_migrate(caller20, x);
    }
    if sel == 0x2f88bb4f {
        // initializeIfMigrated()
        r = np_mut();
        if r != NP_OK {
            return r;
        }
        return v2_init_migrated(caller20);
    }
    return np_unknown_sel(sel);
}
@legacy;
