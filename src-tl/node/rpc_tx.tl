// Transaction objects of the node's Ethereum JSON-RPC (eth_getTransactionBy*,
// eth_getBlockBy*(full=true)) exactly as the Rust tempo node serves them:
// alloy_rpc_types_eth::Transaction<TempoTxEnvelope> through serde_json, over
// a decoded tx pool slot (codec.tl, tempo.tl). Written with node/rpc_json.tl's
// rj_* writer as one value at its current position.
//
// The shapes (tempoxyz/tempo crates/primitives/src/transaction, alloy):
// - every type: the envelope's fields, then hash, blockHash, blockNumber,
//   transactionIndex, from, gasPrice (the effective price, only for types
//   without a gasPrice of their own: min(maxFeePerGas, baseFee +
//   maxPriorityFeePerGas)) and blockTimestamp;
// - legacy: chainId only with EIP-155, v as encoded (no yParity); 0x1, 0x2,
//   0x4: yParity and v (both the parity); 0x4: authorizationList entries
//   {chainId, address, nonce, yParity, r, s};
// - integers (U256 r and s included) are quantities; B256, addresses and bytes
//   are data;
// - 0x76: calls ({to, value, input, data: null}), nonceKey, feeToken,
//   feePayerSignature ({r, s, yParity, v}), validBefore / validAfter (null for
//   none), keyAuthorization (KeyAuthorization flattened with its signature;
//   limits / allowedCalls / witness / account null when absent, period 0x0
//   when absent, empty selectorRules and recipients omitted),
//   aaAuthorizationList ({chainId, address, nonce, signature}) and signature;
// - signatures: secp256k1 {type, r, s, yParity, v} (r, s quantities); p256
//   {type, r, s, pubKeyX, pubKeyY, preHash}; webAuthn {type, r, s, pubKeyX,
//   pubKeyY, webauthnData}; keychain {userAddress, signature, version: v1|v2,
//   keyId}; a configurable account signature is the hex of its RLP (without
//   the 0x05 type byte). keyId is KeychainSignature's cached access key: the
//   recovered key for the transaction's own signature (recovering the sender
//   computes it), null inside aaAuthorizationList (what a block read back from
//   storage serves: a node that validated the transaction in its own pool
//   serves the key it cached there until it restarts) and for a V1 keychain
//   over a configurable account (key_id() refuses it).
//
// Needs codec.tl, tempo.tl, sig.tl, sighash.tl (tx_sighash, p256_address),
// the crypto hooks (secp256k1_recover, keccak256) and rpc_json.tl.

var rx_k_type: [u8; 8] = "type";
var rx_k_chainid: [u8; 8] = "chainId";
var rx_k_nonce: [u8; 8] = "nonce";
var rx_k_gasprice: [u8; 16] = "gasPrice";
var rx_k_gas: [u8; 8] = "gas";
var rx_k_maxfee: [u8; 16] = "maxFeePerGas";
var rx_k_maxprio: [u8; 24] = "maxPriorityFeePerGas";
var rx_k_to: [u8; 8] = "to";
var rx_k_value: [u8; 8] = "value";
var rx_k_input: [u8; 8] = "input";
var rx_k_data: [u8; 8] = "data";
var rx_k_accesslist: [u8; 16] = "accessList";
var rx_k_address: [u8; 8] = "address";
var rx_k_storagekeys: [u8; 16] = "storageKeys";
var rx_k_authlist: [u8; 24] = "authorizationList";
var rx_k_r: [u8; 8] = "r";
var rx_k_s: [u8; 8] = "s";
var rx_k_v: [u8; 8] = "v";
var rx_k_yparity: [u8; 8] = "yParity";
var rx_k_hash: [u8; 8] = "hash";
var rx_k_blockhash: [u8; 16] = "blockHash";
var rx_k_blocknumber: [u8; 16] = "blockNumber";
var rx_k_txindex: [u8; 24] = "transactionIndex";
var rx_k_from: [u8; 8] = "from";
var rx_k_blockts: [u8; 16] = "blockTimestamp";
var rx_k_feetoken: [u8; 16] = "feeToken";
var rx_k_calls: [u8; 8] = "calls";
var rx_k_noncekey: [u8; 16] = "nonceKey";
var rx_k_feepayersig: [u8; 24] = "feePayerSignature";
var rx_k_validbefore: [u8; 16] = "validBefore";
var rx_k_validafter: [u8; 16] = "validAfter";
var rx_k_keyauth: [u8; 24] = "keyAuthorization";
var rx_k_aaauthlist: [u8; 24] = "aaAuthorizationList";
var rx_k_signature: [u8; 16] = "signature";
var rx_k_keytype: [u8; 8] = "keyType";
var rx_k_keyid: [u8; 8] = "keyId";
var rx_k_expiry: [u8; 8] = "expiry";
var rx_k_limits: [u8; 8] = "limits";
var rx_k_token: [u8; 8] = "token";
var rx_k_limit: [u8; 8] = "limit";
var rx_k_period: [u8; 8] = "period";
var rx_k_allowedcalls: [u8; 16] = "allowedCalls";
var rx_k_target: [u8; 8] = "target";
var rx_k_selrules: [u8; 16] = "selectorRules";
var rx_k_selector: [u8; 16] = "selector";
var rx_k_recipients: [u8; 16] = "recipients";
var rx_k_witness: [u8; 8] = "witness";
var rx_k_isadmin: [u8; 8] = "isAdmin";
var rx_k_account: [u8; 8] = "account";
var rx_k_pubkeyx: [u8; 8] = "pubKeyX";
var rx_k_pubkeyy: [u8; 8] = "pubKeyY";
var rx_k_prehash: [u8; 8] = "preHash";
var rx_k_wadata: [u8; 16] = "webauthnData";
var rx_k_useraddr: [u8; 16] = "userAddress";
var rx_k_version: [u8; 8] = "version";
// SignatureType names (serde camelCase): secp256k1, p256, webAuthn,
// configurableAccount.
var rx_ty_secp: [u8; 16] = "secp256k1";
var rx_ty_p256: [u8; 8] = "p256";
var rx_ty_wa: [u8; 16] = "webAuthn";
var rx_ty_ca: [u8; 24] = "configurableAccount";
var rx_v1: [u8; 4] = "v1";
var rx_v2: [u8; 4] = "v2";

var rx_buf: u64;      // arena 160: hashes and keyId scratch
var rx_kid_ok: u64;   // the keyId of the tx signature in rx_buf + 128 is known

@total @once fn rx_init() -> u64 {
    if rx_buf == 0 {
        rx_buf = nd_alloc(160);
    }
    return 0;
}

// Pool span slot f as a quantity / as data.
fn rx_q(f: u64) -> u64 {
    return rj_qty_be(po[f], pl[f]);
}
fn rx_d(f: u64) -> u64 {
    return rj_hex(po[f], pl[f]);
}
// K_OPTFIX address slot: data or null.
fn rx_addr_opt(f: u64) -> u64 {
    if pp[f] == 0 {
        return rj_null();
    }
    return rj_hex(po[f], pl[f]);
}

// Child k of struct slot s when the struct decoded that far (trailing
// options past pl[s] were never decoded) and it is present (a K_TOPT's
// inner slot); else POOL.
fn rx_opt(s: u64, k: u64) -> u64 {
    if k >= pl[s] {
        return POOL;
    }
    let f = fld(s, k);
    if pp[f] == 0 {
        return POOL;
    }
    if pk[f] == K_TOPT {
        return pv[f];
    }
    return f;
}

@total fn rx_sigty_name(t: u64) -> u64 {
    if t == 0 {
        return rj_strz(rx_ty_secp);
    }
    if t == 1 {
        return rj_strz(rx_ty_p256);
    }
    if t == 2 {
        return rj_strz(rx_ty_wa);
    }
    return rj_strz(rx_ty_ca);
}

// [{address, storageKeys}] from an S_ACCESS_LIST slot.
fn rx_access_list(l: u64) -> u64 {
    rj_arr();
    let i = 0;
    while i < pl[l] fuel 16777216 {
        let it = pv[l] + i;
        rj_obj();
        rj_key(rx_k_address);
        rx_d(fld(it, 0));
        rj_key(rx_k_storagekeys);
        rj_arr();
        let ks = fld(it, 1);
        let j = 0;
        while j < pl[ks] fuel 16777216 {
            rx_d(pv[ks] + j);
            j = j + 1;
        }
        rj_end_arr();
        rj_end_obj();
        i = i + 1;
    }
    return rj_end_arr();
}

// r, s (quantities) and the parity as yParity and v (alloy Signature).
fn rx_rsv(r: u64, rn: u64, s: u64, sn: u64, par: u64) -> u64 {
    rj_key(rx_k_r);
    rj_qty_be(r, rn);
    rj_key(rx_k_s);
    rj_qty_be(s, sn);
    rj_key(rx_k_yparity);
    rj_qty(par);
    rj_key(rx_k_v);
    return rj_qty(par);
}

// The primitive approval of the last sig_parse (sg_prim; not a configurable
// account) as its tagged object.
fn rx_prim_json() -> u64 {
    rj_obj();
    rj_key(rx_k_type);
    rx_sigty_name(sg_prim);
    if sg_prim == SG_SECP {
        rx_rsv(sg_r, 32, sg_s, 32, sg_par);
    } else {
        rj_key(rx_k_r);
        rj_hex(sg_r, 32);
        rj_key(rx_k_s);
        rj_hex(sg_s, 32);
        rj_key(rx_k_pubkeyx);
        rj_hex(sg_x, 32);
        rj_key(rx_k_pubkeyy);
        rj_hex(sg_y, 32);
        if sg_prim == SG_P256 {
            rj_key(rx_k_prehash);
            rj_bool(sg_pre);
        } else {
            rj_key(rx_k_wadata);
            rj_hex(sg_wa, sg_wa_len);
        }
    }
    return rj_end_obj();
}

// Signature bytes [a, a + n) in mode SIGM_* as serde writes them; with_kid:
// a keychain's keyId is rx_buf + 128 when rx_kid_ok (else null).
fn rx_sig_json(a: u64, n: u64, mode: u64, with_kid: u64) -> u64 {
    let e = sig_parse(DEC_DEP, a, n, mode);
    if e != 0 {
        return rj_null();
    }
    if sg_user == 0 {
        if sg_prim == SG_CONFIG {
            return rj_hex(a + 1, n - 1);
        }
        return rx_prim_json();
    }
    rj_obj();
    rj_key(rx_k_useraddr);
    rj_hex(sg_user, 20);
    rj_key(rx_k_signature);
    if sg_prim == SG_CONFIG {
        rj_hex(a + 22, n - 22);
    } else {
        rx_prim_json();
    }
    rj_key(rx_k_version);
    if sg_type == SG_KEYCHAIN2 {
        rj_strz(rx_v2);
    } else {
        rj_strz(rx_v1);
    }
    rj_key(rx_k_keyid);
    if with_kid == 1 && rx_kid_ok == 1 {
        rj_hex(rx_buf + 128, 20);
    } else {
        rj_null();
    }
    return rj_end_obj();
}

// keyId of tx t's keychain signature (KeychainSignature::key_id) into
// rx_buf + 128: the access key that signed the signing hash (V1) or
// keccak256(0x04 || hash || user) (V2): recovered for secp256k1, the address
// of the public key for P256 / WebAuthn, the account for a configurable
// account (V2 only). Sets rx_kid_ok.
fn rx_keyid(t: u64) -> u64 {
    rx_kid_ok = 0;
    let f = fld(pv[t], T_SIG);
    if tx_sighash(t, rx_buf) != 0 {
        return 0;
    }
    if sig_parse(DEC_DEP, po[f], pl[f], SIGM_TEMPO) != 0 || sg_user == 0 {
        return 0;
    }
    let h = rx_buf;
    if sg_type == SG_KEYCHAIN2 {
        store8(rx_buf + 32, SG_KEYCHAIN2);
        mem_copy(rx_buf + 33, rx_buf, 32);
        mem_copy(rx_buf + 65, sg_user, 20);
        keccak256(rx_buf + 32, 53, rx_buf + 96);
        h = rx_buf + 96;
    }
    if sg_prim == SG_SECP {
        if secp256k1_recover(h, sg_par, sg_r, sg_s, rx_buf + 128) != 0 {
            return 0;
        }
    } else if sg_prim == SG_P256 || sg_prim == SG_WEBAUTHN {
        p256_address(sg_x, sg_y, rx_buf + 128);
    } else {
        if sg_type != SG_KEYCHAIN2 {
            return 0;
        }
        mem_copy(rx_buf + 128, po[fld(sg_ca, 0)], 20);
    }
    rx_kid_ok = 1;
    return 0;
}

// Big-endian integer span (at most 32 bytes) left-padded into dst32.
@span(a, n, dst, 32) @pre(n <= 32) fn rtx_pad(a: u64, n: u64, dst: u64) -> u64 {
    let i = 0;
    while i < 32 fuel 32 {
        store8(dst + i, 0);
        i = i + 1;
    }
    mem_copy(dst + (32 - n), a, n);
    return 0;
}

// gasPrice of a dynamic-fee tx: min(maxFee, baseFee + maxPriority), from the
// spans of maxFee (mf) and maxPriority (mp), 32-byte arithmetic in rx_buf.
fn rx_eff_price(mf: u64, mp: u64, basefee: u64) -> u64 {
    rtx_pad(po[mf], pl[mf], rx_buf);
    rtx_pad(po[mp], pl[mp], rx_buf + 32);
    let i = 0;
    while i < 32 fuel 32 {
        store8(rx_buf + 64 + i, 0);
        i = i + 1;
    }
    i = 0;
    while i < 8 fuel 8 {
        store8(rx_buf + 88 + i, (basefee >> (56 - 8 * i)) & 255);
        i = i + 1;
    }
    // rx_buf + 64 += maxPriority
    let c = 0;
    i = 32;
    while i > 0 fuel 32 {
        i = i - 1;
        let x = load8(rx_buf + 64 + i) + load8(rx_buf + 32 + i) + c;
        store8(rx_buf + 64 + i, x & 255);
        c = x >> 8;
    }
    if mem_cmp(rx_buf + 64, rx_buf, 32) == 0 {
        return rj_qty_be(rx_buf + 64, 32);
    }
    return rj_qty_be(rx_buf, 32);
}

// KeyAuthorization (S_SKA slot ska) with its signature.
fn rx_keyauth_json(ska: u64) -> u64 {
    let ka = fld(ska, 0);
    rj_obj();
    rj_key(rx_k_chainid);
    rj_qty(pv[fld(ka, 0)]);
    rj_key(rx_k_keytype);
    rx_sigty_name(pv[fld(ka, 1)]);
    rj_key(rx_k_keyid);
    rx_d(fld(ka, 2));
    rj_key(rx_k_expiry);
    let f = rx_opt(ka, 3);
    if f == POOL {
        rj_null();
    } else {
        rj_qty(pv[f]);
    }
    rj_key(rx_k_limits);
    f = rx_opt(ka, 4);
    if f == POOL {
        rj_null();
    } else {
        rj_arr();
        let i = 0;
        while i < pl[f] fuel 65536 {
            let tl = pv[f] + i;
            rj_obj();
            rj_key(rx_k_token);
            rx_d(fld(tl, 0));
            rj_key(rx_k_limit);
            rx_q(fld(tl, 1));
            rj_key(rx_k_period);
            let p = rx_opt(tl, 2);
            if p == POOL {
                rj_qty(0);
            } else {
                rj_qty(pv[p]);
            }
            rj_end_obj();
            i = i + 1;
        }
        rj_end_arr();
    }
    rj_key(rx_k_allowedcalls);
    f = rx_opt(ka, 5);
    if f == POOL {
        rj_null();
    } else {
        rj_arr();
        let i2 = 0;
        while i2 < pl[f] fuel 65536 {
            let cs = pv[f] + i2;
            rj_obj();
            rj_key(rx_k_target);
            rx_d(fld(cs, 0));
            let rules = fld(cs, 1);
            if pl[rules] > 0 {
                rj_key(rx_k_selrules);
                rj_arr();
                let j = 0;
                while j < pl[rules] fuel 65536 {
                    let sr = pv[rules] + j;
                    rj_obj();
                    rj_key(rx_k_selector);
                    rx_d(fld(sr, 0));
                    let rc = fld(sr, 1);
                    if pl[rc] > 0 {
                        rj_key(rx_k_recipients);
                        rj_arr();
                        let m = 0;
                        while m < pl[rc] fuel 65536 {
                            rx_d(pv[rc] + m);
                            m = m + 1;
                        }
                        rj_end_arr();
                    }
                    rj_end_obj();
                    j = j + 1;
                }
                rj_end_arr();
            }
            rj_end_obj();
            i2 = i2 + 1;
        }
        rj_end_arr();
    }
    rj_key(rx_k_witness);
    f = rx_opt(ka, 6);
    if f == POOL {
        rj_null();
    } else {
        rx_d(f);
    }
    rj_key(rx_k_isadmin);
    rj_bool(rx_opt(ka, 7) != POOL);
    rj_key(rx_k_account);
    f = rx_opt(ka, 8);
    if f == POOL {
        rj_null();
    } else {
        rx_d(f);
    }
    rj_key(rx_k_signature);
    let sf = fld(ska, 1);
    rx_sig_json(po[sf], pl[sf], SIGM_ACCOUNT, 0);
    return rj_end_obj();
}

// The fields of a Tempo (0x76) transaction struct s.
fn rx_tempo_fields(t: u64, s: u64) -> u64 {
    rj_key(rx_k_chainid);
    rj_qty(pv[fld(s, 0)]);
    rj_key(rx_k_feetoken);
    rx_addr_opt(fld(s, T_FEE_TOKEN));
    rj_key(rx_k_maxprio);
    rx_q(fld(s, 1));
    rj_key(rx_k_maxfee);
    rx_q(fld(s, 2));
    rj_key(rx_k_gas);
    rj_qty(pv[fld(s, 3)]);
    rj_key(rx_k_calls);
    rj_arr();
    let cl = fld(s, 4);
    let i = 0;
    while i < pl[cl] fuel 1048576 {
        let c = pv[cl] + i;
        rj_obj();
        rj_key(rx_k_to);
        rx_addr_opt(fld(c, 0));
        rj_key(rx_k_value);
        rx_q(fld(c, 1));
        rj_key(rx_k_input);
        rx_d(fld(c, 2));
        rj_key(rx_k_data);
        rj_null();
        rj_end_obj();
        i = i + 1;
    }
    rj_end_arr();
    rj_key(rx_k_accesslist);
    rx_access_list(fld(s, 5));
    rj_key(rx_k_noncekey);
    rx_q(fld(s, 6));
    rj_key(rx_k_nonce);
    rj_qty(pv[fld(s, 7)]);
    rj_key(rx_k_feepayersig);
    let fp = fld(s, T_FEE_PAYER);
    if pp[fp] == 0 {
        rj_null();
    } else {
        rj_obj();
        let fr = fld(fp, 1);
        let fs = fld(fp, 2);
        rx_rsv(po[fr], pl[fr], po[fs], pl[fs], pv[fld(fp, 0)]);
        rj_end_obj();
    }
    rj_key(rx_k_validbefore);
    let vb = pv[fld(s, 8)];
    if vb == 0 {
        rj_null();
    } else {
        rj_qty(vb);
    }
    rj_key(rx_k_validafter);
    let va = pv[fld(s, 9)];
    if va == 0 {
        rj_null();
    } else {
        rj_qty(va);
    }
    rj_key(rx_k_keyauth);
    let ka = fld(s, T_KEYAUTH);
    if pp[ka] == 0 {
        rj_null();
    } else {
        rx_keyauth_json(ka);
    }
    rj_key(rx_k_aaauthlist);
    rj_arr();
    let al = fld(s, T_AUTHS);
    let j = 0;
    while j < pl[al] fuel 65536 {
        let a = pv[al] + j;
        rj_obj();
        rj_key(rx_k_chainid);
        rx_q(fld(a, 0));
        rj_key(rx_k_address);
        rx_d(fld(a, 1));
        rj_key(rx_k_nonce);
        rj_qty(pv[fld(a, 2)]);
        rj_key(rx_k_signature);
        let sf = fld(a, 3);
        rx_sig_json(po[sf], pl[sf], SIGM_TEMPO, 0);
        rj_end_obj();
        j = j + 1;
    }
    rj_end_arr();
    rx_keyid(t);
    rj_key(rx_k_signature);
    let tf = fld(s, T_SIG);
    return rx_sig_json(po[tf], pl[tf], SIGM_TEMPO, 1);
}

// The transaction object of the mined tx in pool slot t (po[t] its type, pv[t]
// its struct): hash32 its hash, from20 its sender, bhash32 / number / ts the
// block's hash, number and timestamp (seconds), idx its index in the block,
// basefee the block's base fee (for the effective gasPrice).
fn rpc_tx_json(t: u64, hash32: u64, from20: u64, bhash32: u64, number: u64, ts: u64, idx: u64, basefee: u64) -> u64 {
    rx_init();
    let ty = TxType(po[t]);
    let s = pv[t];
    rj_obj();
    rj_key(rx_k_type);
    rj_qty(ty);
    let dyn = 0;
    if ty == TxType.Legacy {
        let v = pv[fld(s, 6)];
        if v >= 35 {
            rj_key(rx_k_chainid);
            rj_qty((v - 35) / 2);
        }
        rj_key(rx_k_nonce);
        rj_qty(pv[fld(s, 0)]);
        rj_key(rx_k_gasprice);
        rx_q(fld(s, 1));
        rj_key(rx_k_gas);
        rj_qty(pv[fld(s, 2)]);
        rj_key(rx_k_to);
        rx_addr_opt(fld(s, 3));
        rj_key(rx_k_value);
        rx_q(fld(s, 4));
        rj_key(rx_k_input);
        rx_d(fld(s, 5));
        rj_key(rx_k_r);
        rx_q(fld(s, 7));
        rj_key(rx_k_s);
        rx_q(fld(s, 8));
        rj_key(rx_k_v);
        rj_qty(v);
    } else if ty == TxType.Eip2930 {
        rj_key(rx_k_chainid);
        rj_qty(pv[fld(s, 0)]);
        rj_key(rx_k_nonce);
        rj_qty(pv[fld(s, 1)]);
        rj_key(rx_k_gasprice);
        rx_q(fld(s, 2));
        rj_key(rx_k_gas);
        rj_qty(pv[fld(s, 3)]);
        rj_key(rx_k_to);
        rx_addr_opt(fld(s, 4));
        rj_key(rx_k_value);
        rx_q(fld(s, 5));
        rj_key(rx_k_accesslist);
        rx_access_list(fld(s, 7));
        rj_key(rx_k_input);
        rx_d(fld(s, 6));
        let r = fld(s, 9);
        let ss = fld(s, 10);
        rx_rsv(po[r], pl[r], po[ss], pl[ss], pv[fld(s, 8)]);
    } else if ty == TxType.Eip1559 || ty == TxType.Eip7702 {
        dyn = 1;
        rj_key(rx_k_chainid);
        rj_qty(pv[fld(s, 0)]);
        rj_key(rx_k_nonce);
        rj_qty(pv[fld(s, 1)]);
        rj_key(rx_k_gas);
        rj_qty(pv[fld(s, 4)]);
        rj_key(rx_k_maxfee);
        rx_q(fld(s, 3));
        rj_key(rx_k_maxprio);
        rx_q(fld(s, 2));
        rj_key(rx_k_to);
        if ty == TxType.Eip1559 {
            rx_addr_opt(fld(s, 5));
        } else {
            rx_d(fld(s, 5));
        }
        rj_key(rx_k_value);
        rx_q(fld(s, 6));
        rj_key(rx_k_accesslist);
        rx_access_list(fld(s, 8));
        let k = 9;
        if ty == TxType.Eip7702 {
            rj_key(rx_k_authlist);
            rj_arr();
            let al = fld(s, 9);
            let i = 0;
            while i < pl[al] fuel 65536 {
                let a = pv[al] + i;
                rj_obj();
                rj_key(rx_k_chainid);
                rx_q(fld(a, 0));
                rj_key(rx_k_address);
                rx_d(fld(a, 1));
                rj_key(rx_k_nonce);
                rj_qty(pv[fld(a, 2)]);
                rj_key(rx_k_yparity);
                rx_q(fld(a, 3));
                rj_key(rx_k_r);
                rx_q(fld(a, 4));
                rj_key(rx_k_s);
                rx_q(fld(a, 5));
                rj_end_obj();
                i = i + 1;
            }
            rj_end_arr();
            k = 10;
        }
        rj_key(rx_k_input);
        rx_d(fld(s, 7));
        let r2 = fld(s, k + 1);
        let s2 = fld(s, k + 2);
        rx_rsv(po[r2], pl[r2], po[s2], pl[s2], pv[fld(s, k)]);
    } else if ty == TxType.Tempo {
        dyn = 2;
        rx_tempo_fields(t, s);
    }
    rj_key(rx_k_hash);
    rj_hex(hash32, 32);
    rj_key(rx_k_blockhash);
    rj_hex(bhash32, 32);
    rj_key(rx_k_blocknumber);
    rj_qty(number);
    rj_key(rx_k_txindex);
    rj_qty(idx);
    rj_key(rx_k_from);
    rj_hex(from20, 20);
    if dyn == 1 {
        rj_key(rx_k_gasprice);
        rx_eff_price(fld(s, 3), fld(s, 2), basefee);
    } else if dyn == 2 {
        rj_key(rx_k_gasprice);
        rx_eff_price(fld(s, 2), fld(s, 1), basefee);
    }
    rj_key(rx_k_blockts);
    rj_qty(ts);
    return rj_end_obj();
}

// keccak256 of tx slot t's EIP-2718 bytes (its hash) into out32.
fn rpc_tx_hash(t: u64, out32: u64) -> u64 {
    enc_init();
    enc_tx_2718(t);
    return keccak256(wb, wp, out32);
}
@legacy;
