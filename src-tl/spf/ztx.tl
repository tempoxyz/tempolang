// ztx.tl: decoding and signature recovery of every transaction a Tempo Zone
// block accepts, byte for byte like the Rust reference (tempo-primitives at
// tempo 446e948: TempoTxEnvelope::decode_2718_exact, is_system_tx,
// try_into_recovered; alloy-consensus 2.5 / alloy-rlp 0.3.16; the TempoTxEnv
// fields crates/revm/src/tx.rs derives). Zone EVM lane. Prefix ztx_.
//
// Build after the exec list (tests/evm/files.sh: rt.tl, abi.tl, keccak,
// word.tl, secp256k1.tl, ecrecover.tl, sha256.tl, p256.tl, rlp.tl, ...) and
// src-tl/crypto/webauthn.tl. No syscalls. Tested by
// src-tl/spf/drivers/zevm_ztx_test.tl against vectors from tempo-primitives.
//
// ---- calls ----
//   ztx_init() -> 0                 once (arena scratch; grows on demand)
//   ztx_decode(buf, len) -> 0 ok | 1 decode error (anything decode_2718_exact
//       rejects: empty, a 0x00/0x03/unknown type byte, non-canonical RLP,
//       trailing bytes, a 0x76 tx failing TempoTransaction::validate, a bad
//       TempoSignature / PrimitiveSignature / KeyAuthorization encoding, ...)
//       | 2 decoded but is_system_tx (legacy, r = s = 0, y_parity false; the
//       fields below are still set). buf is copied: pointers point into ztx_raw.
//   ztx_recover() -> 0 ok | 1 signature error (exactly when try_into_recovered
//       fails). Call only after ztx_decode returned 0.
//
// ---- after ztx_decode (globals; WORD = 32-byte LE-limb arena word, abi.tl;
//      every WORD global is allocated once by ztx_init) ----
//   ztx_type              0, 1, 2, 4 or 0x76
//   ztx_chain_id_set      0 only for a pre-EIP-155 legacy tx; ztx_chain_id u64
//   ztx_nonce, ztx_gas_limit   u64
//   ztx_gas_price         WORD: TxEnv.gas_price (legacy/2930 gas_price,
//                         1559/7702/0x76 max_fee_per_gas)
//   ztx_max_fee           WORD: Transaction::max_fee_per_gas (legacy/2930: gas_price)
//   ztx_has_prio          0 for legacy/2930 (max_priority_fee_per_gas() = None)
//   ztx_max_priority      WORD: max_priority_fee_per_gas (0 when absent)
//   ztx_to, ztx_is_create TxEnv.kind (0x76: the first call's)
//   ztx_value             WORD: TxEnv.value (0x76: the first call's value)
//   ztx_input, ztx_input_len  TxEnv.data (0x76: the first call's input)
//   ztx_nal               access list entries; ztx_al_keys_total all keys
//     ztx_al_addr(j) -> WORD   ztx_al_nkeys(j)   ztx_al_key(j, q) -> WORD
//     (the returned WORDs are scratch, rewritten by the next call)
//   ztx_nauth             7702 authorization_list length (type 4) or the
//                         tempo_authorization_list length (0x76)
//   ztx_auth_n            EIP-7702 authorization_list length
//     ztx_auth_fields(i, chain_w, addr_w) -> nonce; ztx_auth_yparity(i)
//     ztx_auth_recover(i, out_w) -> 0 authority in out_w | 1 invalid
//                         (SignedAuthorization::recover_authority)
//   ztx_raw, ztx_raw_len  Rust's encoded_2718() of the decoded tx: the input,
//                         except that a 0x76 tx's TempoSignature bytes are
//                         re-encoded (secp256k1 v byte -> 27/28, P256 pre_hash
//                         byte -> 0/1), as AASigned re-encodes them
//   ztx_hash              32 bytes: tx_hash = keccak256(ztx_raw)
//   ztx_sig_hash          32 bytes: signature_hash (what the sender signed)
//   ztx_sp, ztx_sp_len    the encode_for_signing bytes it hashes
//   0x76 only:
//   ztx_ncalls; ztx_call_create(k) -> 0/1; ztx_call_to(k) -> WORD;
//     ztx_call_value(k) -> WORD (scratch WORDs); ztx_call_input(k) -> ptr;
//     ztx_call_input_len(k)
//   ztx_nonce_key         WORD; ztx_is_expiring (nonce_key == U256::MAX)
//   ztx_valid_before, ztx_valid_after   u64, 0 = None
//   ztx_fee_token_set, ztx_fee_token (WORD)
//   ztx_has_fee_payer_sig
//   ztx_tauth_n           tempo_authorization_list length
//     ztx_tauth_fields(i, chain_w, addr_w) -> nonce
//     ztx_tauth_sig(i) -> 0: parses its signature into ztx_ps_kind (ZTX_SIG_*),
//       ztx_ps_inner, ztx_ps_gas (signature gas), ztx_ps_user (ptr), ...
//     ztx_tauth_recover(i, out_w) -> 0 authority | 1 invalid
//       (TempoSignedAuthorization::recover_authority)
//   ztx_has_key_auth      SignedKeyAuthorization present:
//     ztx_ka_p, ztx_ka_len           its whole RLP item
//     ztx_ka_auth_p, ztx_ka_auth_len the KeyAuthorization item (its signature
//                                    hash is keccak256 of these bytes)
//     ztx_ka_chain_id, ztx_ka_key_type (0 secp256k1, 1 P256, 2 WebAuthn),
//     ztx_ka_key_id (WORD), ztx_ka_expiry (0 = None),
//     ztx_ka_has_limits, ztx_ka_limits_n,
//       ztx_ka_limit(i, token_w, limit_w) -> period (0 = none)
//     ztx_ka_has_calls, ztx_ka_calls_n, ztx_ka_call(i, target_w) -> rule count,
//       ztx_ka_rule(i, j) -> selector (big-endian u32), sets ztx_ka_rule_nrecip;
//       ztx_ka_recipient(i, j, k, w)
//     ztx_ka_has_witness, ztx_ka_witness (WORD), ztx_ka_is_admin,
//     ztx_ka_has_account, ztx_ka_account (WORD),
//     ztx_ka_sig_p, ztx_ka_sig_len, ztx_ka_sig_kind (0/1/2)
//     ztx_ka_recover(out_w) -> 0 signer | 1 invalid
//       (SignedKeyAuthorization::recover_signer)
//   The tx signature (TempoSignature):
//   ztx_sig_kind          ZTX_SIG_SECP 0, ZTX_SIG_P256 1, ZTX_SIG_WEBAUTHN 2,
//                         ZTX_SIG_KEYCHAIN_V1 3, ZTX_SIG_KEYCHAIN_V2 4
//   ztx_sig_inner_kind    0/1/2: the primitive signature (keychain: the inner)
//   ztx_sig_user          WORD: keychain user_address
//   ztx_sig_raw, ztx_sig_raw_len  the signature bytes (in ztx_raw); the length
//                         is TempoSignature::encoded_length()
//   ztx_sig_wa (= ztx_sig_wa_p), ztx_sig_wa_len  webauthn_data of a WebAuthn (inner) signature
//   ztx_sig_gas           tempo_signature_verification_gas (revm
//                         signature_gas.rs): P256 5000, WebAuthn 5000 + 4 *
//                         istanbul tokens of webauthn_data, keychain + 3000
//
// ---- after ztx_recover ----
//   ztx_sender            WORD (keychain: the user_address)
//   ztx_fee_payer_state   0 no fee payer signature (fee payer = sender),
//                         1 recovered (ztx_fee_payer), 2 recovery failed
//                         (TempoTxEnv.fee_payer = Some(None): the handler
//                         rejects with InvalidFeePayerSignature)
//   ztx_fee_payer         WORD
//   ztx_key_id_ok, ztx_key_id (WORD)  keychain access key id, recovered from
//                         the inner signature over sig_hash (V1) or
//                         keccak256(0x04 || sig_hash || user) (V2)
//   ztx_unique_id         32 bytes: unique_tx_identifier =
//                         keccak256(encode_for_signing || sender), every type
//                         (for 0x76 this is expiring_nonce_hash(sender))
//
//   ztx_encode_system(chain_id, to_w, data, dlen, out) -> len: the EIP-2718
//   bytes of a Tempo system tx (legacy, nonce/gas/value 0, EIP-155 v =
//   2 chain_id + 35, r = s = 0). out needs dlen + 64 bytes.

const ZTX_SIG_SECP = 0;
const ZTX_SIG_P256 = 1;
const ZTX_SIG_WEBAUTHN = 2;
const ZTX_SIG_KEYCHAIN_V1 = 3;
const ZTX_SIG_KEYCHAIN_V2 = 4;

var ztx_ready: u64;
var ztx_nauth: u64;        // 7702 authorization_list length, or 0x76 tempo_authorization_list length
var ztx_gw_a: u64;         // getter scratch words
var ztx_gw_k: u64;
var ztx_gw_t: u64;
var ztx_gw_v: u64;
var ztx_cap: u64;         // byte capacity of ztx_raw / ztx_sp / ztx_fp
var ztx_tcap: u64;        // entries per table
var ztx_sp: u64;          // signing payload (+ 20 bytes of sender for the uid)
var ztx_fp: u64;          // fee payer payload
var ztx_tmp: u64;         // 512 bytes of scratch
var ztx_h: u64;           // 32-byte hash scratch
var ztx_h2: u64;
var ztx_rb: u64;          // 32-byte r scratch
var ztx_sb: u64;          // 32-byte s scratch
var ztx_ab: u64;          // 20-byte address scratch

var ztx_type: u64;
var ztx_chain_id_set: u64;
var ztx_chain_id: u64;
var ztx_nonce: u64;
var ztx_gas_limit: u64;
var ztx_gas_price: u64;
var ztx_max_fee: u64;
var ztx_max_priority: u64;
var ztx_has_prio: u64;
var ztx_to: u64;
var ztx_is_create: u64;
var ztx_value: u64;
var ztx_input: u64;
var ztx_input_len: u64;
var ztx_nal: u64;
var ztx_al_keys_total: u64;
var ztx_al_addr_t: u64;   // table: address pointer per entry
var ztx_al_key_t: u64;    // table: pointer to the first key's 32 bytes
var ztx_al_nk_t: u64;     // table: key count
var ztx_auth_n: u64;
var ztx_auth_t: u64;      // table: item start per 7702 authorization
var ztx_raw: u64;
var ztx_raw_len: u64;
var ztx_hash: u64;
var ztx_sig_hash: u64;
var ztx_sp_len: u64;

// legacy / typed ECDSA signature
var ztx_yparity: u64;
var ztx_r_p: u64;
var ztx_r_n: u64;
var ztx_s_p: u64;
var ztx_s_n: u64;

// 0x76
var ztx_ncalls: u64;
var ztx_call_to_t: u64;   // address pointer, 0 for CREATE
var ztx_call_v_t: u64;    // value payload pointer
var ztx_call_vn_t: u64;   // value payload length
var ztx_call_in_t: u64;
var ztx_call_inn_t: u64;
var ztx_nonce_key: u64;
var ztx_is_expiring: u64;
var ztx_valid_before: u64;
var ztx_valid_after: u64;
var ztx_fee_token_set: u64;
var ztx_fee_token: u64;
var ztx_has_fee_payer_sig: u64;
var ztx_fps_y: u64;
var ztx_fps_r_p: u64;
var ztx_fps_r_n: u64;
var ztx_fps_s_p: u64;
var ztx_fps_s_n: u64;
var ztx_tauth_n: u64;
var ztx_tauth_t: u64;     // item start per tempo authorization
var ztx_has_key_auth: u64;
var ztx_ka_p: u64;
var ztx_ka_len: u64;
var ztx_ka_auth_p: u64;
var ztx_ka_auth_len: u64;
var ztx_ka_chain_id: u64;
var ztx_ka_key_type: u64;
var ztx_ka_key_id: u64;
var ztx_ka_expiry: u64;
var ztx_ka_has_limits: u64;
var ztx_ka_limits_n: u64;
var ztx_ka_limits_p: u64;  // payload start of the limits list
var ztx_ka_has_calls: u64;
var ztx_ka_calls_n: u64;
var ztx_ka_calls_p: u64;
var ztx_ka_rule_nrecip: u64;
var ztx_ka_has_witness: u64;
var ztx_ka_witness: u64;
var ztx_ka_is_admin: u64;
var ztx_ka_has_account: u64;
var ztx_ka_account: u64;
var ztx_ka_sig_p: u64;
var ztx_ka_sig_len: u64;
var ztx_ka_sig_kind: u64;

// field spans of a 0x76 tx in ztx_raw (encode_for_signing / fee payer hash)
var ztx_f_start: u64;     // chain_id (first field)
var ztx_f_fee_token: u64; // fee_token field start
var ztx_f_fps: u64;       // fee_payer_signature field start
var ztx_f_auth: u64;      // tempo_authorization_list start
var ztx_f_end: u64;       // end of key_authorization (or of the auth list)

var ztx_sig_kind: u64;
var ztx_sig_inner_kind: u64;
var ztx_sig_user: u64;
var ztx_sig_raw: u64;
var ztx_sig_raw_len: u64;
var ztx_sig_wa: u64;       // webauthn_data of the (inner) WebAuthn signature
var ztx_sig_wa_p: u64;     // same as ztx_sig_wa
var ztx_sig_wa_len: u64;
var ztx_sig_gas: u64;

// the last parsed signature (ztx_psig)
var ztx_ps_kind: u64;      // 0..4 as ZTX_SIG_*
var ztx_ps_inner: u64;     // 0/1/2
var ztx_ps_user: u64;      // pointer to the keychain user address (20 bytes)
var ztx_ps_ip: u64;        // inner primitive signature pointer
var ztx_ps_in: u64;        // and length
var ztx_ps_wa_p: u64;
var ztx_ps_wa_len: u64;
var ztx_ps_gas: u64;

var ztx_sender: u64;
var ztx_fee_payer_state: u64;
var ztx_fee_payer: u64;
var ztx_key_id_ok: u64;
var ztx_key_id: u64;
var ztx_unique_id: u64;

// decoder cursor results
var ztx_q: u64;           // next item
var ztx_v: u64;           // integer value (when it fits u64)
var ztx_bp: u64;          // byte string payload
var ztx_bn: u64;
var ztx_lo: u64;          // list payload start / end
var ztx_le: u64;

fn ztx_init() -> u64 {
    if ztx_ready == 1 {
        return 0;
    }
    ztx_tmp = arena_alloc(512);
    ztx_h = arena_alloc(32);
    ztx_h2 = arena_alloc(32);
    ztx_rb = arena_alloc(32);
    ztx_sb = arena_alloc(32);
    ztx_ab = arena_alloc(32);
    ztx_hash = arena_alloc(32);
    ztx_sig_hash = arena_alloc(32);
    ztx_unique_id = arena_alloc(32);
    ztx_gas_price = w_new();
    ztx_max_fee = w_new();
    ztx_max_priority = w_new();
    ztx_to = w_new();
    ztx_value = w_new();
    ztx_nonce_key = w_new();
    ztx_fee_token = w_new();
    ztx_ka_key_id = w_new();
    ztx_ka_witness = w_new();
    ztx_ka_account = w_new();
    ztx_sig_user = w_new();
    ztx_sender = w_new();
    ztx_fee_payer = w_new();
    ztx_key_id = w_new();
    ztx_gw_a = w_new();
    ztx_gw_k = w_new();
    ztx_gw_t = w_new();
    ztx_gw_v = w_new();
    ztx_tw = w_new();
    ztx_ah = arena_alloc(32);
    ztx_reserve(4096);
    ztx_ready = 1;
    return 0;
}

fn ztx_tab(n: u64) -> u64 {
    return arena_alloc(8 * n);
}

// Buffers for a tx of n bytes.
fn ztx_reserve(n: u64) -> u64 {
    if n <= ztx_cap && ztx_cap != 0 {
        return 0;
    }
    let c = n;
    if c < 2 * ztx_cap {
        c = 2 * ztx_cap;
    }
    ztx_cap = c;
    ztx_raw = arena_alloc(c + 8);
    ztx_sp = arena_alloc(c + 160);
    ztx_fp = arena_alloc(c + 160);
    ztx_tcap = c / 4 + 8;
    ztx_al_addr_t = ztx_tab(ztx_tcap);
    ztx_al_key_t = ztx_tab(ztx_tcap);
    ztx_al_nk_t = ztx_tab(ztx_tcap);
    ztx_auth_t = ztx_tab(ztx_tcap);
    ztx_call_to_t = ztx_tab(ztx_tcap);
    ztx_call_v_t = ztx_tab(ztx_tcap);
    ztx_call_vn_t = ztx_tab(ztx_tcap);
    ztx_call_in_t = ztx_tab(ztx_tcap);
    ztx_call_inn_t = ztx_tab(ztx_tcap);
    ztx_tauth_t = ztx_tab(ztx_tcap);
    return 0;
}

fn ztx_tget(t: u64, i: u64) -> u64 {
    return load64(t + 8 * i);
}

fn ztx_tset(t: u64, i: u64, v: u64) -> u64 {
    store64(t + 8 * i, v);
    return 0;
}

fn ztx_copy(dst: u64, src: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 1099511627776 {
        store8(dst + i, load8(src + i));
        i = i + 1;
    }
    return n;
}

fn ztx_zero(dst: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 1099511627776 {
        store8(dst + i, 0);
        i = i + 1;
    }
    return 0;
}

// n <= 32 big-endian bytes at p, left-padded to 32 bytes at dst.
fn ztx_pad32(dst: u64, p: u64, n: u64) -> u64 {
    ztx_zero(dst, 32 - n);
    ztx_copy(dst + 32 - n, p, n);
    return 0;
}

// ---- strict RLP readers (alloy-rlp semantics; results in ztx_q, ztx_v, ...) ----

// Canonical unsigned integer of at most maxb bytes; w (if nonzero) gets it.
fn ztx_uint(p: u64, lim: u64, maxb: u64, w: u64) -> u64 {
    if rlp_uint(p, lim, maxb) != 0 {
        return 1;
    }
    ztx_bp = rd_off;
    ztx_bn = rd_len;
    ztx_v = rd_val;
    ztx_q = rd_end;
    if w != 0 {
        w_from_be(w, rd_off, 0, rd_len);
    }
    return 0;
}

// A 20-byte address; ztx_bp points at it.
fn ztx_addr(p: u64, lim: u64, w: u64) -> u64 {
    if rlp_fixed(p, lim, 20) != 0 {
        return 1;
    }
    ztx_bp = rd_off;
    ztx_q = rd_end;
    if w != 0 {
        w_from_be(w, rd_off, 0, 20);
    }
    return 0;
}

// A 32-byte string (B256).
fn ztx_b256(p: u64, lim: u64, w: u64) -> u64 {
    if rlp_fixed(p, lim, 32) != 0 {
        return 1;
    }
    ztx_bp = rd_off;
    ztx_q = rd_end;
    if w != 0 {
        w_from_be(w, rd_off, 0, 32);
    }
    return 0;
}

// TxKind: 0x80 is CREATE (ztx_v = 1), else a 20-byte address (ztx_v = 0).
fn ztx_kind(p: u64, lim: u64, w: u64) -> u64 {
    if p >= lim {
        return 1;
    }
    if load8(p) == 0x80 {
        ztx_v = 1;
        ztx_bp = 0;
        ztx_q = p + 1;
        if w != 0 {
            w_zero(w);
        }
        return 0;
    }
    if ztx_addr(p, lim, w) != 0 {
        return 1;
    }
    ztx_v = 0;
    return 0;
}

fn ztx_bytes(p: u64, lim: u64) -> u64 {
    if rlp_str(p, lim) != 0 {
        return 1;
    }
    ztx_bp = rd_off;
    ztx_bn = rd_len;
    ztx_q = rd_end;
    return 0;
}

fn ztx_list(p: u64, lim: u64) -> u64 {
    if rlp_list(p, lim) != 0 {
        return 1;
    }
    ztx_lo = rd_off;
    ztx_le = rd_end;
    ztx_q = rd_end;
    return 0;
}

// Vec<Address>: returns the count in ztx_v.
fn ztx_addr_list(p: u64, lim: u64) -> u64 {
    if ztx_list(p, lim) != 0 {
        return 1;
    }
    let q = ztx_lo;
    let e = ztx_le;
    let n = 0;
    while q < e fuel 1099511627776 {
        if ztx_addr(q, e, 0) != 0 {
            return 1;
        }
        q = ztx_q;
        n = n + 1;
    }
    ztx_q = e;
    ztx_v = n;
    return 0;
}

// AccessList: Vec<{address, storage_keys: Vec<B256>}>.
fn ztx_access_list(p: u64, lim: u64) -> u64 {
    if ztx_list(p, lim) != 0 {
        return 1;
    }
    let q = ztx_lo;
    let e = ztx_le;
    let n = 0;
    while q < e fuel 1099511627776 {
        if ztx_list(q, e) != 0 {
            return 1;
        }
        let ie = ztx_le;
        let nx = ztx_le;
        if ztx_addr(ztx_lo, ie, 0) != 0 {
            return 1;
        }
        let ap = ztx_bp;
        if ztx_list(ztx_q, ie) != 0 {
            return 1;
        }
        if ztx_le != ie {
            return 1;
        }
        let kq = ztx_lo;
        let ke = ztx_le;
        let kp = ztx_lo + 1;
        let nk = 0;
        while kq < ke fuel 1099511627776 {
            if ztx_b256(kq, ke, 0) != 0 {
                return 1;
            }
            kq = ztx_q;
            nk = nk + 1;
        }
        ztx_tset(ztx_al_addr_t, n, ap);
        ztx_tset(ztx_al_key_t, n, kp);
        ztx_tset(ztx_al_nk_t, n, nk);
        ztx_al_keys_total = ztx_al_keys_total + nk;
        n = n + 1;
        q = nx;
    }
    ztx_nal = n;
    ztx_q = e;
    return 0;
}

fn ztx_al_addr(i: u64) -> u64 {
    w_from_be(ztx_gw_a, ztx_tget(ztx_al_addr_t, i), 0, 20);
    return ztx_gw_a;
}

fn ztx_al_nkeys(i: u64) -> u64 {
    return ztx_tget(ztx_al_nk_t, i);
}

fn ztx_al_key(i: u64, k: u64) -> u64 {
    w_from_be(ztx_gw_k, ztx_tget(ztx_al_key_t, i) + 33 * k, 0, 32);
    return ztx_gw_k;
}

// ---- signatures ----

// istanbul calldata tokens: zero bytes + 4 * non-zero bytes.
fn ztx_tokens(p: u64, n: u64) -> u64 {
    let z = 0;
    let i = 0;
    while i < n fuel 1099511627776 {
        if load8(p + i) == 0 {
            z = z + 1;
        }
        i = i + 1;
    }
    return z + 4 * (n - z);
}

// PrimitiveSignature::from_bytes on p[0..n] (in ztx_raw), re-encoding it in
// place as to_bytes() would (secp256k1 v -> 27 + parity, P256 pre_hash -> 0/1).
// Fills ztx_ps_inner, ztx_ps_ip, ztx_ps_in, ztx_ps_wa_*, ztx_ps_gas.
fn ztx_prim_parse(p: u64, n: u64) -> u64 {
    ztx_ps_ip = p;
    ztx_ps_in = n;
    ztx_ps_wa_p = 0;
    ztx_ps_wa_len = 0;
    if n == 0 {
        return 1;
    }
    if n == 65 {
        let v = load8(p + 64);
        let ok = 0;
        if v <= 1 || v == 27 || v == 28 || v >= 35 {
            ok = 1;
        }
        if ok == 0 {
            return 1;
        }
        let parity = 0;
        if v <= 1 {
            parity = v;
        } else if v % 2 == 0 {
            parity = 1;
        }
        store8(p + 64, 27 + parity);
        ztx_ps_inner = ZTX_SIG_SECP;
        ztx_ps_gas = 0;
        return 0;
    }
    if n < 2 {
        return 1;
    }
    let t = load8(p);
    if t == 1 {
        if n - 1 != 129 {
            return 1;
        }
        if load8(p + 129) != 0 {
            store8(p + 129, 1);
        }
        ztx_ps_inner = ZTX_SIG_P256;
        ztx_ps_gas = 5000;
        return 0;
    }
    if t == 2 {
        let l = n - 1;
        if l < 128 || l > 2048 {
            return 1;
        }
        ztx_ps_wa_p = p + 1;
        ztx_ps_wa_len = l - 128;
        ztx_ps_inner = ZTX_SIG_WEBAUTHN;
        ztx_ps_gas = 5000 + 4 * ztx_tokens(ztx_ps_wa_p, ztx_ps_wa_len);
        return 0;
    }
    return 1;
}

// TempoSignature::from_bytes (kc = 1) or PrimitiveSignature::from_bytes (kc = 0).
fn ztx_psig(p: u64, n: u64, kc: u64) -> u64 {
    ztx_ps_user = 0;
    if n == 0 {
        return 1;
    }
    let b0 = load8(p);
    if kc == 1 && n > 1 && n != 65 && (b0 == 3 || b0 == 4) {
        if n - 1 < 20 {
            return 1;
        }
        ztx_ps_user = p + 1;
        if ztx_prim_parse(p + 21, n - 21) != 0 {
            return 1;
        }
        ztx_ps_kind = b0;
        ztx_ps_gas = ztx_ps_gas + 3000;
        return 0;
    }
    if ztx_prim_parse(p, n) != 0 {
        return 1;
    }
    ztx_ps_kind = ztx_ps_inner;
    return 0;
}

// alloy secp256k1::recover_signer (low s enforced): address -> out_w.
fn ztx_secp(hash32: u64, recid: u64, r32: u64, s32: u64, out_w: u64) -> u64 {
    if recid > 1 {
        return 1;
    }
    let i = 0;
    while i < 32 fuel 32 {
        ec_in[i] = load8(hash32 + i);
        ec_in[32 + i] = load8(r32 + i);
        ec_in[64 + i] = load8(s32 + i);
        i = i + 1;
    }
    if ecrecover_address(recid) == 0 {
        return 1;
    }
    if ec_low_s != 1 {
        return 1;
    }
    i = 0;
    while i < 20 fuel 20 {
        store8(ztx_ab + i, ec_addr[i]);
        i = i + 1;
    }
    w_from_be(out_w, ztx_ab, 0, 20);
    return 0;
}

// keccak256(x || y)[12..32] -> out_w.
fn ztx_pub_addr(xy: u64, out_w: u64) -> u64 {
    keccak256(xy, 64, ztx_h2);
    w_from_be(out_w, ztx_h2, 12, 20);
    return 0;
}

// PrimitiveSignature::recover_signer over hash32 (never ztx_h2).
fn ztx_prim_recover(p: u64, n: u64, inner: u64, hash32: u64, out_w: u64) -> u64 {
    if inner == ZTX_SIG_SECP {
        return ztx_secp(hash32, load8(p + 64) - 27, p, p + 32, out_w);
    }
    if inner == ZTX_SIG_P256 {
        let msg = hash32;
        if load8(p + 129) != 0 {
            sha256_to(hash32, 32, ztx_h2);
            msg = ztx_h2;
        }
        if p256_verify(msg, p + 1, p + 33, p + 65, p + 97) != 0 {
            return 1;
        }
        return ztx_pub_addr(p + 65, out_w);
    }
    let wl = n - 1 - 128;
    let t = p + 1 + wl;
    if webauthn_verify(p + 1, wl, hash32, t, t + 32, t + 64, t + 96) != 0 {
        return 1;
    }
    return ztx_pub_addr(t + 64, out_w);
}

// TempoSignature::recover_signer over hash32 for the signature ztx_psig last
// parsed: out_w gets the signer (keychain: the user address, key_w the key id).
fn ztx_tsig_recover(hash32: u64, out_w: u64, key_w: u64) -> u64 {
    if ztx_ps_kind == ZTX_SIG_KEYCHAIN_V1 || ztx_ps_kind == ZTX_SIG_KEYCHAIN_V2 {
        let eff = hash32;
        if ztx_ps_kind == ZTX_SIG_KEYCHAIN_V2 {
            store8(ztx_tmp, 4);
            ztx_copy(ztx_tmp + 1, hash32, 32);
            ztx_copy(ztx_tmp + 33, ztx_ps_user, 20);
            keccak256(ztx_tmp, 53, ztx_h);
            eff = ztx_h;
        }
        if ztx_prim_recover(ztx_ps_ip, ztx_ps_in, ztx_ps_inner, eff, key_w) != 0 {
            return 1;
        }
        w_from_be(out_w, ztx_ps_user, 0, 20);
        return 0;
    }
    return ztx_prim_recover(ztx_ps_ip, ztx_ps_in, ztx_ps_inner, hash32, out_w);
}

// ---- transaction decoders ----

var ztx_tw: u64;           // WORD scratch
var ztx_ah: u64;           // 32-byte authorization hash
var ztx_is_system: u64;

fn ztx_reset() -> u64 {
    ztx_type = 0;
    ztx_chain_id_set = 0;
    ztx_chain_id = 0;
    ztx_nonce = 0;
    ztx_gas_limit = 0;
    w_zero(ztx_gas_price);
    w_zero(ztx_max_fee);
    w_zero(ztx_max_priority);
    ztx_has_prio = 0;
    w_zero(ztx_to);
    ztx_is_create = 0;
    w_zero(ztx_value);
    ztx_input = 0;
    ztx_input_len = 0;
    ztx_nal = 0;
    ztx_al_keys_total = 0;
    ztx_auth_n = 0;
    ztx_nauth = 0;
    ztx_raw_len = 0;
    ztx_sp_len = 0;
    ztx_yparity = 0;
    ztx_r_p = 0;
    ztx_r_n = 0;
    ztx_s_p = 0;
    ztx_s_n = 0;
    ztx_ncalls = 0;
    w_zero(ztx_nonce_key);
    ztx_is_expiring = 0;
    ztx_valid_before = 0;
    ztx_valid_after = 0;
    ztx_fee_token_set = 0;
    w_zero(ztx_fee_token);
    ztx_has_fee_payer_sig = 0;
    ztx_fps_y = 0;
    ztx_tauth_n = 0;
    ztx_has_key_auth = 0;
    ztx_ka_p = 0;
    ztx_ka_len = 0;
    ztx_ka_auth_p = 0;
    ztx_ka_auth_len = 0;
    ztx_ka_chain_id = 0;
    ztx_ka_key_type = 0;
    w_zero(ztx_ka_key_id);
    ztx_ka_expiry = 0;
    ztx_ka_has_limits = 0;
    ztx_ka_limits_n = 0;
    ztx_ka_limits_p = 0;
    ztx_ka_has_calls = 0;
    ztx_ka_calls_n = 0;
    ztx_ka_calls_p = 0;
    ztx_ka_has_witness = 0;
    w_zero(ztx_ka_witness);
    ztx_ka_is_admin = 0;
    ztx_ka_has_account = 0;
    w_zero(ztx_ka_account);
    ztx_ka_sig_p = 0;
    ztx_ka_sig_len = 0;
    ztx_ka_sig_kind = 0;
    ztx_sig_kind = 0;
    ztx_sig_inner_kind = 0;
    w_zero(ztx_sig_user);
    ztx_sig_raw = 0;
    ztx_sig_raw_len = 0;
    ztx_sig_wa_p = 0;
    ztx_sig_wa = 0;
    ztx_sig_wa_len = 0;
    ztx_sig_gas = 0;
    w_zero(ztx_sender);
    ztx_fee_payer_state = 0;
    w_zero(ztx_fee_payer);
    ztx_key_id_ok = 0;
    w_zero(ztx_key_id);
    ztx_is_system = 0;
    ztx_zero(ztx_hash, 32);
    ztx_zero(ztx_sig_hash, 32);
    ztx_zero(ztx_unique_id, 32);
    return 0;
}

// The ECDSA tail v-less: y_parity (bool), r, s (alloy decode_rlp_vrs(bool)).
fn ztx_vrs_bool(p: u64, lim: u64) -> u64 {
    if ztx_uint(p, lim, 1, 0) != 0 {
        return 1;
    }
    if ztx_v > 1 {
        return 1;
    }
    ztx_yparity = ztx_v;
    if ztx_uint(ztx_q, lim, 32, 0) != 0 {
        return 1;
    }
    ztx_r_p = ztx_bp;
    ztx_r_n = ztx_bn;
    if ztx_uint(ztx_q, lim, 32, 0) != 0 {
        return 1;
    }
    ztx_s_p = ztx_bp;
    ztx_s_n = ztx_bn;
    return 0;
}

// Legacy: rlp([nonce, gas_price, gas_limit, to, value, input, v, r, s]).
fn ztx_dec_legacy(p: u64, lim: u64) -> u64 {
    if ztx_list(p, lim) != 0 {
        return 1;
    }
    if ztx_le != lim {
        return 1;
    }
    let f0 = ztx_lo;
    let e = ztx_le;
    if ztx_uint(f0, e, 8, 0) != 0 {
        return 1;
    }
    ztx_nonce = ztx_v;
    if ztx_uint(ztx_q, e, 16, ztx_gas_price) != 0 {
        return 1;
    }
    w_copy(ztx_max_fee, ztx_gas_price);
    if ztx_uint(ztx_q, e, 8, 0) != 0 {
        return 1;
    }
    ztx_gas_limit = ztx_v;
    if ztx_kind(ztx_q, e, ztx_to) != 0 {
        return 1;
    }
    ztx_is_create = ztx_v;
    if ztx_uint(ztx_q, e, 32, ztx_value) != 0 {
        return 1;
    }
    if ztx_bytes(ztx_q, e) != 0 {
        return 1;
    }
    ztx_input = ztx_bp;
    ztx_input_len = ztx_bn;
    let fe = ztx_q;
    // v: u128, EIP-155 (from_eip155_value)
    if ztx_uint(fe, e, 16, ztx_tw) != 0 {
        return 1;
    }
    let lo = load64(ztx_tw);
    let hi = load64(ztx_tw + 8);
    if hi == 0 && lo == 27 {
        ztx_yparity = 0;
    } else if hi == 0 && lo == 28 {
        ztx_yparity = 1;
    } else if hi > 0 || lo >= 35 {
        let lo2 = 0;
        let hi2 = hi;
        if lo >= 35 {
            lo2 = lo - 35;
        } else {
            lo2 = 0xffffffffffffffdd + lo;
            hi2 = hi - 1;
        }
        if hi2 > 1 {
            return 1;
        }
        ztx_yparity = lo2 & 1;
        ztx_chain_id_set = 1;
        ztx_chain_id = (lo2 >> 1) | (hi2 << 63);
    } else {
        return 1;
    }
    if ztx_uint(ztx_q, e, 32, 0) != 0 {
        return 1;
    }
    ztx_r_p = ztx_bp;
    ztx_r_n = ztx_bn;
    if ztx_uint(ztx_q, e, 32, 0) != 0 {
        return 1;
    }
    ztx_s_p = ztx_bp;
    ztx_s_n = ztx_bn;
    if ztx_q != e {
        return 1;
    }
    if ztx_r_n == 0 && ztx_s_n == 0 && ztx_yparity == 0 {
        ztx_is_system = 1;
    }
    // encode_for_signing: rlp([fields.., (chain_id, 0, 0)])
    let fl = fe - f0;
    let pl = fl;
    if ztx_chain_id_set == 1 {
        pl = pl + ztx_u64_len(ztx_chain_id) + 2;
    }
    let spcap = ztx_cap + 160;
    let o = rlp_put_hdr_s(ztx_sp, spcap, 0, 0xc0, pl);
    ztx_copy(ztx_sp + o, f0, fl);
    o = o + fl;
    if ztx_chain_id_set == 1 {
        o = o + rlp_put_u64_s(ztx_sp, spcap, o, ztx_chain_id);
        store8(ztx_sp + o, 0x80);
        store8(ztx_sp + o + 1, 0x80);
        o = o + 2;
    }
    ztx_sp_len = o;
    ztx_type = 0;
    return 0;
}

// RLP length of a u64.
fn ztx_u64_len(v: u64) -> u64 {
    if v < 0x80 {
        return 1;
    }
    return 1 + rlp_be_len(v);
}

// EIP-7702 authorization_list: Vec<SignedAuthorization>.
fn ztx_auth_list(p: u64, lim: u64) -> u64 {
    if ztx_list(p, lim) != 0 {
        return 1;
    }
    let q = ztx_lo;
    let e = ztx_le;
    let n = 0;
    while q < e fuel 1099511627776 {
        if ztx_list(q, e) != 0 {
            return 1;
        }
        let ie = ztx_le;
        if ztx_uint(ztx_lo, ie, 32, 0) != 0 {
            return 1;
        }
        if ztx_addr(ztx_q, ie, 0) != 0 {
            return 1;
        }
        if ztx_uint(ztx_q, ie, 8, 0) != 0 {
            return 1;
        }
        if ztx_uint(ztx_q, ie, 1, 0) != 0 {
            return 1;
        }
        if ztx_uint(ztx_q, ie, 32, 0) != 0 {
            return 1;
        }
        if ztx_uint(ztx_q, ie, 32, 0) != 0 {
            return 1;
        }
        if ztx_q != ie {
            return 1;
        }
        ztx_tset(ztx_auth_t, n, q);
        n = n + 1;
        q = ie;
    }
    ztx_auth_n = n;
    ztx_q = e;
    return 0;
}

// Types 1, 2, 4 (p after the type byte).
fn ztx_dec_eth(ty: u64, p: u64, lim: u64) -> u64 {
    if ztx_list(p, lim) != 0 {
        return 1;
    }
    if ztx_le != lim {
        return 1;
    }
    let f0 = ztx_lo;
    let e = ztx_le;
    if ztx_uint(f0, e, 8, 0) != 0 {
        return 1;
    }
    ztx_chain_id_set = 1;
    ztx_chain_id = ztx_v;
    if ztx_uint(ztx_q, e, 8, 0) != 0 {
        return 1;
    }
    ztx_nonce = ztx_v;
    if ty == 1 {
        if ztx_uint(ztx_q, e, 16, ztx_gas_price) != 0 {
            return 1;
        }
        w_copy(ztx_max_fee, ztx_gas_price);
    } else {
        if ztx_uint(ztx_q, e, 16, ztx_max_priority) != 0 {
            return 1;
        }
        if ztx_uint(ztx_q, e, 16, ztx_max_fee) != 0 {
            return 1;
        }
        w_copy(ztx_gas_price, ztx_max_fee);
        ztx_has_prio = 1;
    }
    if ztx_uint(ztx_q, e, 8, 0) != 0 {
        return 1;
    }
    ztx_gas_limit = ztx_v;
    if ty == 4 {
        if ztx_addr(ztx_q, e, ztx_to) != 0 {
            return 1;
        }
        ztx_is_create = 0;
    } else {
        if ztx_kind(ztx_q, e, ztx_to) != 0 {
            return 1;
        }
        ztx_is_create = ztx_v;
    }
    if ztx_uint(ztx_q, e, 32, ztx_value) != 0 {
        return 1;
    }
    if ztx_bytes(ztx_q, e) != 0 {
        return 1;
    }
    ztx_input = ztx_bp;
    ztx_input_len = ztx_bn;
    if ztx_access_list(ztx_q, e) != 0 {
        return 1;
    }
    if ty == 4 {
        if ztx_auth_list(ztx_q, e) != 0 {
            return 1;
        }
    }
    let fe = ztx_q;
    if ztx_vrs_bool(fe, e) != 0 {
        return 1;
    }
    if ztx_q != e {
        return 1;
    }
    let fl = fe - f0;
    store8(ztx_sp, ty);
    let o = 1 + rlp_put_hdr_s(ztx_sp, ztx_cap + 160, 1, 0xc0, fl);
    ztx_copy(ztx_sp + o, f0, fl);
    ztx_sp_len = o + fl;
    ztx_type = ty;
    return 0;
}

// The optional trailing field at q of a #[rlp(trailing(canonical))] list
// ending at e: 0 absent, 1 a None placeholder (ztx_q past it), 2 present.
fn ztx_opt(q: u64, e: u64) -> u64 {
    if q >= e {
        ztx_q = q;
        return 0;
    }
    if load8(q) == 0x80 && q + 1 < e {
        ztx_q = q + 1;
        return 1;
    }
    return 2;
}

// SignedKeyAuthorization: rlp([KeyAuthorization, PrimitiveSignature]).
fn ztx_keyauth(p: u64, lim: u64) -> u64 {
    if ztx_list(p, lim) != 0 {
        return 1;
    }
    let e = ztx_le;
    let item = ztx_lo;
    ztx_ka_p = p;
    ztx_ka_len = e - p;
    if ztx_list(item, e) != 0 {
        return 1;
    }
    let ao = ztx_lo;
    let ae = ztx_le;
    ztx_ka_auth_p = item;
    ztx_ka_auth_len = ae - item;
    if ztx_uint(ao, ae, 8, 0) != 0 {
        return 1;
    }
    ztx_ka_chain_id = ztx_v;
    if ztx_uint(ztx_q, ae, 1, 0) != 0 {
        return 1;
    }
    if ztx_v > 2 {
        return 1;
    }
    ztx_ka_key_type = ztx_v;
    if ztx_addr(ztx_q, ae, ztx_ka_key_id) != 0 {
        return 1;
    }
    let q = ztx_q;
    // expiry: Option<NonZeroU64>
    let o = ztx_opt(q, ae);
    if o == 2 {
        if ztx_uint(q, ae, 8, 0) != 0 {
            return 1;
        }
        if ztx_v == 0 {
            return 1;
        }
        ztx_ka_expiry = ztx_v;
    }
    q = ztx_q;
    // limits: Option<Vec<TokenLimit>>
    o = ztx_opt(q, ae);
    if o == 2 {
        if ztx_list(q, ae) != 0 {
            return 1;
        }
        let lq = ztx_lo;
        let le = ztx_le;
        ztx_ka_has_limits = 1;
        ztx_ka_limits_p = ztx_lo;
        let n1 = 0;
        while lq < le fuel 1099511627776 {
            if ztx_list(lq, le) != 0 {
                return 1;
            }
            let te = ztx_le;
            if ztx_addr(ztx_lo, te, 0) != 0 {
                return 1;
            }
            if ztx_uint(ztx_q, te, 32, 0) != 0 {
                return 1;
            }
            if ztx_q < te {
                if ztx_uint(ztx_q, te, 8, 0) != 0 {
                    return 1;
                }
                if ztx_v == 0 {
                    return 1;
                }
            }
            if ztx_q != te {
                return 1;
            }
            n1 = n1 + 1;
            lq = te;
        }
        ztx_ka_limits_n = n1;
        ztx_q = le;
    }
    q = ztx_q;
    // allowed_calls: Option<Vec<CallScope>>
    o = ztx_opt(q, ae);
    if o == 2 {
        if ztx_list(q, ae) != 0 {
            return 1;
        }
        let cq = ztx_lo;
        let ce = ztx_le;
        ztx_ka_has_calls = 1;
        ztx_ka_calls_p = ztx_lo;
        let n2 = 0;
        while cq < ce fuel 1099511627776 {
            if ztx_list(cq, ce) != 0 {
                return 1;
            }
            let se = ztx_le;
            if ztx_addr(ztx_lo, se, 0) != 0 {
                return 1;
            }
            if ztx_list(ztx_q, se) != 0 {
                return 1;
            }
            if ztx_le != se {
                return 1;
            }
            let rq = ztx_lo;
            let re = ztx_le;
            while rq < re fuel 1099511627776 {
                if ztx_list(rq, re) != 0 {
                    return 1;
                }
                let xe = ztx_le;
                if rlp_fixed(ztx_lo, xe, 4) != 0 {
                    return 1;
                }
                if ztx_addr_list(rd_end, xe) != 0 {
                    return 1;
                }
                if ztx_q != xe {
                    return 1;
                }
                rq = xe;
            }
            n2 = n2 + 1;
            cq = se;
        }
        ztx_ka_calls_n = n2;
        ztx_q = ce;
    }
    q = ztx_q;
    // witness: Option<B256>
    o = ztx_opt(q, ae);
    if o == 2 {
        if ztx_b256(q, ae, ztx_ka_witness) != 0 {
            return 1;
        }
        ztx_ka_has_witness = 1;
    }
    q = ztx_q;
    // is_admin: Option<NonZeroU64>, only 1
    o = ztx_opt(q, ae);
    if o == 2 {
        if ztx_uint(q, ae, 8, 0) != 0 {
            return 1;
        }
        if ztx_v != 1 {
            return 1;
        }
        ztx_ka_is_admin = 1;
    }
    q = ztx_q;
    // account: Option<Address>
    o = ztx_opt(q, ae);
    if o == 2 {
        if ztx_addr(q, ae, ztx_ka_account) != 0 {
            return 1;
        }
        ztx_ka_has_account = 1;
    }
    if ztx_q != ae {
        return 1;
    }
    if ztx_bytes(ae, e) != 0 {
        return 1;
    }
    if ztx_q != e {
        return 1;
    }
    ztx_ka_sig_p = ztx_bp;
    ztx_ka_sig_len = ztx_bn;
    if ztx_psig(ztx_bp, ztx_bn, 0) != 0 {
        return 1;
    }
    ztx_ka_sig_kind = ztx_ps_inner;
    ztx_has_key_auth = 1;
    ztx_q = e;
    return 0;
}


// TempoTransaction (0x76) fields + TempoSignature (AASigned::rlp_decode).
fn ztx_dec_aa(p: u64, lim: u64) -> u64 {
    if ztx_list(p, lim) != 0 {
        return 1;
    }
    if ztx_le != lim {
        return 1;
    }
    let f0 = ztx_lo;
    let e = ztx_le;
    ztx_f_start = f0;
    if ztx_uint(f0, e, 8, 0) != 0 {
        return 1;
    }
    ztx_chain_id_set = 1;
    ztx_chain_id = ztx_v;
    if ztx_uint(ztx_q, e, 16, ztx_max_priority) != 0 {
        return 1;
    }
    ztx_has_prio = 1;
    if ztx_uint(ztx_q, e, 16, ztx_max_fee) != 0 {
        return 1;
    }
    w_copy(ztx_gas_price, ztx_max_fee);
    if ztx_uint(ztx_q, e, 8, 0) != 0 {
        return 1;
    }
    ztx_gas_limit = ztx_v;
    // calls: Vec<Call>, Call = rlp([to: TxKind, value: U256, input: Bytes])
    if ztx_list(ztx_q, e) != 0 {
        return 1;
    }
    let cq = ztx_lo;
    let ce = ztx_le;
    let n = 0;
    while cq < ce fuel 1099511627776 {
        if ztx_list(cq, ce) != 0 {
            return 1;
        }
        let ie = ztx_le;
        if ztx_kind(ztx_lo, ie, 0) != 0 {
            return 1;
        }
        if ztx_v == 1 {
            ztx_tset(ztx_call_to_t, n, 0);
        } else {
            ztx_tset(ztx_call_to_t, n, ztx_bp);
        }
        if ztx_uint(ztx_q, ie, 32, 0) != 0 {
            return 1;
        }
        ztx_tset(ztx_call_v_t, n, ztx_bp);
        ztx_tset(ztx_call_vn_t, n, ztx_bn);
        if ztx_bytes(ztx_q, ie) != 0 {
            return 1;
        }
        ztx_tset(ztx_call_in_t, n, ztx_bp);
        ztx_tset(ztx_call_inn_t, n, ztx_bn);
        if ztx_q != ie {
            return 1;
        }
        n = n + 1;
        cq = ie;
    }
    ztx_ncalls = n;
    if ztx_access_list(ce, e) != 0 {
        return 1;
    }
    if ztx_uint(ztx_q, e, 32, ztx_nonce_key) != 0 {
        return 1;
    }
    if ztx_bn == 32 {
        let all = 1;
        let j = 0;
        while j < 32 fuel 32 {
            if load8(ztx_bp + j) != 0xff {
                all = 0;
            }
            j = j + 1;
        }
        ztx_is_expiring = all;
    }
    if ztx_uint(ztx_q, e, 8, 0) != 0 {
        return 1;
    }
    ztx_nonce = ztx_v;
    if ztx_uint(ztx_q, e, 8, 0) != 0 {
        return 1;
    }
    ztx_valid_before = ztx_v;
    if ztx_uint(ztx_q, e, 8, 0) != 0 {
        return 1;
    }
    ztx_valid_after = ztx_v;
    // fee_token: 0x80 or a 20-byte address
    let q = ztx_q;
    ztx_f_fee_token = q;
    if q >= e {
        return 1;
    }
    if load8(q) == 0x80 {
        q = q + 1;
    } else {
        if ztx_addr(q, e, ztx_fee_token) != 0 {
            return 1;
        }
        ztx_fee_token_set = 1;
        q = ztx_q;
    }
    // fee_payer_signature: 0x80 or rlp([y_parity: bool, r, s])
    ztx_f_fps = q;
    if q >= e {
        return 1;
    }
    if load8(q) == 0x80 {
        q = q + 1;
    } else {
        if ztx_list(q, e) != 0 {
            return 1;
        }
        let se = ztx_le;
        if ztx_uint(ztx_lo, se, 1, 0) != 0 {
            return 1;
        }
        if ztx_v > 1 {
            return 1;
        }
        ztx_fps_y = ztx_v;
        if ztx_uint(ztx_q, se, 32, 0) != 0 {
            return 1;
        }
        ztx_fps_r_p = ztx_bp;
        ztx_fps_r_n = ztx_bn;
        if ztx_uint(ztx_q, se, 32, 0) != 0 {
            return 1;
        }
        ztx_fps_s_p = ztx_bp;
        ztx_fps_s_n = ztx_bn;
        if ztx_q != se {
            return 1;
        }
        ztx_has_fee_payer_sig = 1;
        q = se;
    }
    // tempo_authorization_list: Vec<rlp([chain_id: U256, address, nonce: u64, TempoSignature])>
    ztx_f_auth = q;
    if ztx_list(q, e) != 0 {
        return 1;
    }
    let aq = ztx_lo;
    let ae = ztx_le;
    n = 0;
    while aq < ae fuel 1099511627776 {
        if ztx_list(aq, ae) != 0 {
            return 1;
        }
        let ie = ztx_le;
        if ztx_uint(ztx_lo, ie, 32, 0) != 0 {
            return 1;
        }
        if ztx_addr(ztx_q, ie, 0) != 0 {
            return 1;
        }
        if ztx_uint(ztx_q, ie, 8, 0) != 0 {
            return 1;
        }
        if ztx_bytes(ztx_q, ie) != 0 {
            return 1;
        }
        if ztx_q != ie {
            return 1;
        }
        if ztx_psig(ztx_bp, ztx_bn, 1) != 0 {
            return 1;
        }
        ztx_tset(ztx_tauth_t, n, aq);
        n = n + 1;
        aq = ie;
    }
    ztx_tauth_n = n;
    q = ae;
    // key_authorization: present when the next byte starts a list
    if q < e && load8(q) >= 0xc0 {
        if ztx_keyauth(q, e) != 0 {
            return 1;
        }
        q = ztx_q;
    }
    ztx_f_end = q;
    // TempoTransaction::validate
    if ztx_ncalls == 0 {
        return 1;
    }
    if ztx_tauth_n > 0 && ztx_tget(ztx_call_to_t, 0) == 0 {
        return 1;
    }
    let i = 1;
    while i < ztx_ncalls fuel 1099511627776 {
        if ztx_tget(ztx_call_to_t, i) == 0 {
            return 1;
        }
        i = i + 1;
    }
    if ztx_valid_after != 0 && ztx_valid_before != 0 && ztx_valid_before <= ztx_valid_after {
        return 1;
    }
    // signature bytes, then the list must end
    if ztx_bytes(q, e) != 0 {
        return 1;
    }
    if ztx_q != e {
        return 1;
    }
    ztx_sig_raw = ztx_bp;
    ztx_sig_raw_len = ztx_bn;
    if ztx_psig(ztx_sig_raw, ztx_sig_raw_len, 1) != 0 {
        return 1;
    }
    ztx_sig_kind = ztx_ps_kind;
    ztx_sig_inner_kind = ztx_ps_inner;
    if ztx_ps_user != 0 {
        w_from_be(ztx_sig_user, ztx_ps_user, 0, 20);
    }
    ztx_sig_wa_p = ztx_ps_wa_p;
    ztx_sig_wa = ztx_ps_wa_p;
    ztx_sig_wa_len = ztx_ps_wa_len;
    ztx_sig_gas = ztx_ps_gas;
    // TxEnv: the first call
    let to = ztx_tget(ztx_call_to_t, 0);
    if to == 0 {
        ztx_is_create = 1;
    } else {
        w_from_be(ztx_to, to, 0, 20);
    }
    w_from_be(ztx_value, ztx_tget(ztx_call_v_t, 0), 0, ztx_tget(ztx_call_vn_t, 0));
    ztx_input = ztx_tget(ztx_call_in_t, 0);
    ztx_input_len = ztx_tget(ztx_call_inn_t, 0);
    // encode_for_signing: 0x76 || rlp(fields with fee_token skipped when a fee
    // payer signs, the fee payer signature as 0x00 / 0x80)
    let a = ztx_f_fee_token - ztx_f_start;
    let b = ztx_f_fps - ztx_f_fee_token;
    if ztx_has_fee_payer_sig == 1 {
        b = 1;
    }
    let c = ztx_f_end - ztx_f_auth;
    let pl = a + b + 1 + c;
    store8(ztx_sp, 0x76);
    let o = 1 + rlp_put_hdr_s(ztx_sp, ztx_cap + 160, 1, 0xc0, pl);
    ztx_copy(ztx_sp + o, ztx_f_start, a);
    o = o + a;
    if ztx_has_fee_payer_sig == 1 {
        store8(ztx_sp + o, 0x80);
        store8(ztx_sp + o + 1, 0x00);
    } else {
        ztx_copy(ztx_sp + o, ztx_f_fee_token, b);
        store8(ztx_sp + o + b, 0x80);
    }
    o = o + b + 1;
    ztx_copy(ztx_sp + o, ztx_f_auth, c);
    ztx_sp_len = o + c;
    ztx_type = 0x76;
    return 0;
}

fn ztx_decode(buf: u64, len: u64) -> u64 {
    ztx_init();
    ztx_reset();
    if len == 0 {
        return 1;
    }
    ztx_reserve(len);
    ztx_copy(ztx_raw, buf, len);
    ztx_raw_len = len;
    let lim = ztx_raw + len;
    let b0 = load8(ztx_raw);
    let r = 1;
    if b0 >= 0x80 {
        r = ztx_dec_legacy(ztx_raw, lim);
    } else if b0 == 1 || b0 == 2 || b0 == 4 {
        r = ztx_dec_eth(b0, ztx_raw + 1, lim);
    } else if b0 == 0x76 {
        r = ztx_dec_aa(ztx_raw + 1, lim);
    }
    if r != 0 {
        ztx_reset();
        return 1;
    }
    ztx_nauth = ztx_auth_n + ztx_tauth_n;
    keccak256(ztx_raw, len, ztx_hash);
    keccak256(ztx_sp, ztx_sp_len, ztx_sig_hash);
    if ztx_is_system == 1 {
        return 2;
    }
    return 0;
}

fn ztx_recover() -> u64 {
    if ztx_type == 0x76 {
        if ztx_psig(ztx_sig_raw, ztx_sig_raw_len, 1) != 0 {
            return 1;
        }
        if ztx_tsig_recover(ztx_sig_hash, ztx_sender, ztx_key_id) != 0 {
            w_zero(ztx_key_id);
            return 1;
        }
        if ztx_sig_kind == ZTX_SIG_KEYCHAIN_V1 || ztx_sig_kind == ZTX_SIG_KEYCHAIN_V2 {
            ztx_key_id_ok = 1;
        }
        w_to_be(ztx_tmp, 0, ztx_sender);
        if ztx_has_fee_payer_sig == 1 {
            // 0x78 || rlp(fields, fee_token kept, sender in place of the signature)
            let a = ztx_f_fps - ztx_f_start;
            let c = ztx_f_end - ztx_f_auth;
            let pl = a + 21 + c;
            store8(ztx_fp, 0x78);
            let o = 1 + rlp_put_hdr_s(ztx_fp, ztx_cap + 160, 1, 0xc0, pl);
            ztx_copy(ztx_fp + o, ztx_f_start, a);
            o = o + a;
            store8(ztx_fp + o, 0x94);
            ztx_copy(ztx_fp + o + 1, ztx_tmp + 12, 20);
            o = o + 21;
            ztx_copy(ztx_fp + o, ztx_f_auth, c);
            o = o + c;
            keccak256(ztx_fp, o, ztx_h);
            ztx_pad32(ztx_rb, ztx_fps_r_p, ztx_fps_r_n);
            ztx_pad32(ztx_sb, ztx_fps_s_p, ztx_fps_s_n);
            if ztx_secp(ztx_h, ztx_fps_y, ztx_rb, ztx_sb, ztx_fee_payer) == 0 {
                ztx_fee_payer_state = 1;
            } else {
                ztx_fee_payer_state = 2;
                w_zero(ztx_fee_payer);
            }
        } else {
            ztx_fee_payer_state = 0;
            w_copy(ztx_fee_payer, ztx_sender);
        }
    } else {
        ztx_pad32(ztx_rb, ztx_r_p, ztx_r_n);
        ztx_pad32(ztx_sb, ztx_s_p, ztx_s_n);
        if ztx_secp(ztx_sig_hash, ztx_yparity, ztx_rb, ztx_sb, ztx_sender) != 0 {
            return 1;
        }
        ztx_fee_payer_state = 0;
        w_copy(ztx_fee_payer, ztx_sender);
        w_to_be(ztx_tmp, 0, ztx_sender);
    }
    // unique_tx_identifier = keccak256(encode_for_signing || sender)
    ztx_copy(ztx_sp + ztx_sp_len, ztx_tmp + 12, 20);
    keccak256(ztx_sp, ztx_sp_len + 20, ztx_unique_id);
    return 0;
}

// ---- 0x76 getters ----

fn ztx_call_create(i: u64) -> u64 {
    if ztx_tget(ztx_call_to_t, i) == 0 {
        return 1;
    }
    return 0;
}

// The call target as a WORD (scratch; zero for CREATE).
fn ztx_call_to(i: u64) -> u64 {
    let a = ztx_tget(ztx_call_to_t, i);
    if a == 0 {
        w_zero(ztx_gw_t);
    } else {
        w_from_be(ztx_gw_t, a, 0, 20);
    }
    return ztx_gw_t;
}

fn ztx_call_value(i: u64) -> u64 {
    w_from_be(ztx_gw_v, ztx_tget(ztx_call_v_t, i), 0, ztx_tget(ztx_call_vn_t, i));
    return ztx_gw_v;
}

fn ztx_call_input(i: u64) -> u64 {
    return ztx_tget(ztx_call_in_t, i);
}

fn ztx_call_input_len(i: u64) -> u64 {
    return ztx_tget(ztx_call_inn_t, i);
}

// Authorization fields at item q: chain_id -> chain_w, address -> addr_w,
// returns nonce; ztx_lo..ztx_q is the [chain_id, address, nonce] span.
fn ztx_auth_item(q: u64, chain_w: u64, addr_w: u64) -> u64 {
    ztx_list(q, ztx_raw + ztx_raw_len);
    let ie = ztx_le;
    let fo = ztx_lo;
    ztx_uint(fo, ie, 32, chain_w);
    ztx_addr(ztx_q, ie, addr_w);
    ztx_uint(ztx_q, ie, 8, 0);
    ztx_lo = fo;
    ztx_le = ie;
    return ztx_v;
}

// keccak256(0x05 || rlp([chain_id, address, nonce])) of the item at q -> ztx_ah;
// leaves ztx_q after the nonce.
fn ztx_auth_hash(q: u64) -> u64 {
    ztx_auth_item(q, ztx_tw, 0);
    let fo = ztx_lo;
    let fe = ztx_q;
    let ie = ztx_le;
    let fl = fe - fo;
    store8(ztx_fp, 0x05);
    let o = 1 + rlp_put_hdr_s(ztx_fp, ztx_cap + 160, 1, 0xc0, fl);
    ztx_copy(ztx_fp + o, fo, fl);
    keccak256(ztx_fp, o + fl, ztx_ah);
    ztx_q = fe;
    ztx_le = ie;
    return 0;
}

fn ztx_auth_fields(i: u64, chain_w: u64, addr_w: u64) -> u64 {
    return ztx_auth_item(ztx_tget(ztx_auth_t, i), chain_w, addr_w);
}

fn ztx_auth_yparity(i: u64) -> u64 {
    ztx_auth_item(ztx_tget(ztx_auth_t, i), ztx_tw, 0);
    ztx_uint(ztx_q, ztx_le, 1, 0);
    return ztx_v;
}

// SignedAuthorization::recover_authority (y_parity <= 1, low s).
fn ztx_auth_recover(i: u64, out_w: u64) -> u64 {
    ztx_auth_hash(ztx_tget(ztx_auth_t, i));
    let ie = ztx_le;
    ztx_uint(ztx_q, ie, 1, 0);
    let y = ztx_v;
    ztx_uint(ztx_q, ie, 32, 0);
    ztx_pad32(ztx_rb, ztx_bp, ztx_bn);
    ztx_uint(ztx_q, ie, 32, 0);
    ztx_pad32(ztx_sb, ztx_bp, ztx_bn);
    if y > 1 {
        return 1;
    }
    return ztx_secp(ztx_ah, y, ztx_rb, ztx_sb, out_w);
}

fn ztx_tauth_fields(i: u64, chain_w: u64, addr_w: u64) -> u64 {
    return ztx_auth_item(ztx_tget(ztx_tauth_t, i), chain_w, addr_w);
}

// Parses the signature of tempo authorization i into ztx_ps_*.
fn ztx_tauth_sig(i: u64) -> u64 {
    ztx_auth_item(ztx_tget(ztx_tauth_t, i), ztx_tw, 0);
    ztx_bytes(ztx_q, ztx_le);
    ztx_psig(ztx_bp, ztx_bn, 1);
    return 0;
}

// TempoSignedAuthorization::recover_authority.
fn ztx_tauth_recover(i: u64, out_w: u64) -> u64 {
    ztx_auth_hash(ztx_tget(ztx_tauth_t, i));
    ztx_bytes(ztx_q, ztx_le);
    if ztx_psig(ztx_bp, ztx_bn, 1) != 0 {
        return 1;
    }
    return ztx_tsig_recover(ztx_ah, out_w, ztx_tw);
}

// SignedKeyAuthorization::recover_signer: over keccak256(rlp(KeyAuthorization)).
fn ztx_ka_recover(out_w: u64) -> u64 {
    if ztx_has_key_auth == 0 {
        return 1;
    }
    keccak256(ztx_ka_auth_p, ztx_ka_auth_len, ztx_ah);
    if ztx_psig(ztx_ka_sig_p, ztx_ka_sig_len, 0) != 0 {
        return 1;
    }
    return ztx_prim_recover(ztx_ps_ip, ztx_ps_in, ztx_ps_inner, ztx_ah, out_w);
}

// Token limit i: token -> token_w, limit -> limit_w; returns period (0 = none).
fn ztx_ka_limit(i: u64, token_w: u64, limit_w: u64) -> u64 {
    let q = ztx_ka_limits_p;
    let k = 0;
    while k < i fuel 1099511627776 {
        rlp_hdr(q, ztx_raw + ztx_raw_len);
        q = rd_end;
        k = k + 1;
    }
    ztx_list(q, ztx_raw + ztx_raw_len);
    let te = ztx_le;
    ztx_addr(ztx_lo, te, token_w);
    ztx_uint(ztx_q, te, 32, limit_w);
    if ztx_q < te {
        ztx_uint(ztx_q, te, 8, 0);
        return ztx_v;
    }
    return 0;
}

var ztx_ka_rules_p: u64;   // the selector_rules list payload of the last ztx_ka_call
var ztx_ka_rules_e: u64;
var ztx_ka_recip_p: u64;   // the recipients list payload of the last ztx_ka_rule
var ztx_ka_recip_e: u64;

// Call scope i: target -> target_w; returns its selector rule count.
fn ztx_ka_call(i: u64, target_w: u64) -> u64 {
    let q = ztx_ka_calls_p;
    let k = 0;
    while k < i fuel 1099511627776 {
        rlp_hdr(q, ztx_raw + ztx_raw_len);
        q = rd_end;
        k = k + 1;
    }
    ztx_list(q, ztx_raw + ztx_raw_len);
    let se = ztx_le;
    ztx_addr(ztx_lo, se, target_w);
    ztx_list(ztx_q, se);
    ztx_ka_rules_p = ztx_lo;
    ztx_ka_rules_e = ztx_le;
    let n = 0;
    q = ztx_lo;
    while q < ztx_ka_rules_e fuel 1099511627776 {
        rlp_hdr(q, ztx_ka_rules_e);
        q = rd_end;
        n = n + 1;
    }
    return n;
}

// Selector rule j of call scope i: returns the 4-byte selector as a
// big-endian u32 and sets ztx_ka_rule_nrecip.
fn ztx_ka_rule(i: u64, j: u64) -> u64 {
    ztx_ka_call(i, ztx_tw);
    let q = ztx_ka_rules_p;
    let k = 0;
    while k < j fuel 1099511627776 {
        rlp_hdr(q, ztx_ka_rules_e);
        q = rd_end;
        k = k + 1;
    }
    ztx_list(q, ztx_ka_rules_e);
    let xe = ztx_le;
    rlp_fixed(ztx_lo, xe, 4);
    let sp = rd_off;
    let sel = (load8(sp) << 24) | (load8(sp + 1) << 16) | (load8(sp + 2) << 8) | load8(sp + 3);
    ztx_list(rd_end, xe);
    ztx_ka_recip_p = ztx_lo;
    ztx_ka_recip_e = ztx_le;
    ztx_ka_rule_nrecip = (ztx_le - ztx_lo) / 21;
    return sel;
}

fn ztx_ka_recipient(i: u64, j: u64, k: u64, w: u64) -> u64 {
    ztx_ka_rule(i, j);
    return w_from_be(w, ztx_ka_recip_p + 21 * k + 1, 0, 20);
}

// ---- system transactions ----

// EIP-2718 bytes of TempoTxEnvelope::Legacy(Signed(TxLegacy{chain_id:
// Some(chain_id), nonce 0, gas_price 0, gas_limit 0, to, value 0, input},
// TEMPO_SYSTEM_TX_SIGNATURE)); returns the length written at out.
fn ztx_encode_system(chain_id: u64, to_w: u64, data: u64, dlen: u64, out: u64) -> u64 {
    ztx_init();
    // v = 2 chain_id + 35 as a u128 (hi:lo), big-endian into 16 scratch bytes
    let hi = chain_id >> 63;
    let lo = (chain_id & 0x7fffffffffffffff) << 1;
    if lo > 0xffffffffffffffff - 35 {
        hi = hi + 1;
        lo = lo - (0xffffffffffffffff - 35) - 1;
    } else {
        lo = lo + 35;
    }
    let vb = ztx_tmp + 64;
    let i = 0;
    while i < 8 fuel 8 {
        store8(vb + i, (hi >> (8 * (7 - i))) & 0xff);
        store8(vb + 8 + i, (lo >> (8 * (7 - i))) & 0xff);
        i = i + 1;
    }
    let vs = 0;
    while vs < 16 fuel 16 {
        if load8(vb + vs) != 0 {
            break;
        }
        vs = vs + 1;
    }
    let vl = 16 - vs;
    let vlen = vl + 1;
    if vl == 1 && load8(vb + 15) < 0x80 {
        vlen = 1;
    }
    let dl = dlen + rlp_put_hdr_len(dlen);
    if dlen == 1 && load8(data) < 0x80 {
        dl = 1;
    }
    let pl = 3 + 21 + 1 + dl + vlen + 2;
    // out has room for the encoding: its header and pl bytes
    let cap = rlp_put_hdr_len(pl) + pl;
    let o = rlp_put_hdr_s(out, cap, 0, 0xc0, pl);
    store8(out + o, 0x80);
    store8(out + o + 1, 0x80);
    store8(out + o + 2, 0x80);
    o = o + 3;
    store8(out + o, 0x94);
    w_to_be(ztx_tmp, 0, to_w);
    ztx_copy(out + o + 1, ztx_tmp + 12, 20);
    o = o + 21;
    store8(out + o, 0x80);
    o = o + 1;
    o = o + rlp_put_bytes_s(out, cap, o, data, dlen);
    o = o + rlp_put_bytes_s(out, cap, o, vb + vs, vl);
    store8(out + o, 0x80);
    store8(out + o + 1, 0x80);
    return o + 2;
}
@legacy;
