//! Zone EVM fidelity scenarios (zevm lane): witnesses that are incomplete or adversarial in the
//! ways revm reads lazily (warm-only accounts, cold loads skipped for lack of gas, nested code
//! loads, EXTCODEHASH without code), EIP-161 empty accounts in the trie, the 0xef opcode at T14,
//! EIP-6110 deposit requests, the per-fork blob base fee and WebAuthn / call-scope key
//! authorization gas.
//!
//! zevm_* names: scenario_zevm_* (valid batches, minimal witnesses) and mut_zevm_* (their
//! single-node / single-bytecode drops and corrupted inputs).
//!
//! `explore` is local tooling only: with SPF_ZEVM_EXPLORE=<dir> it writes every single-node /
//! single-bytecode drop of every valid scenario to <dir> (never to the fixtures directory).

use std::collections::BTreeSet;

use alloy_consensus::{SignableTransaction as _, TxEip2930};
use alloy_eips::eip2718::Encodable2718 as _;
use alloy_genesis::{Genesis, GenesisAccount};
use alloy_primitives::{Address, B256, Bytes, TxKind, U256, address, keccak256};
use alloy_signer::SignerSync as _;
use alloy_sol_types::SolValue as _;
use tempo_precompiles::PATH_USD_ADDRESS;
use tempo_primitives::{
    TempoTxEnvelope,
    transaction::{
        CallScope, KeyAuthorization, SelectorRule, SignatureType,
        tt_signature::{KeychainSignature, PrimitiveSignature, TempoSignature},
    },
};
use zone_spf::{BatchWitness, SpfConfig, prove_zone_batch};

use crate::{
    expected,
    scenario::*,
    spfw,
    world::Mode,
};

const T: u64 = 1_700_000_000;

// Probe contracts (code in genesis; zones reject contract creation).
const CBAL: Address = address!("00000000000000000000000000000000ba1a0001");
const CCALL: Address = address!("00000000000000000000000000000000ca110001");
const CSTATIC: Address = address!("00000000000000000000000000000000ca110002");
const CHASH: Address = address!("00000000000000000000000000000000c0de0001");
const CSIZE: Address = address!("00000000000000000000000000000000c0de0002");
const CCOPY: Address = address!("00000000000000000000000000000000c0de0003");
const CSLOAD: Address = address!("00000000000000000000000000000000510a0001");
const CSLOAD2: Address = address!("00000000000000000000000000000000510a0002");
const CBALLOW: Address = address!("00000000000000000000000000000000ba1a0002");
const CBLOB: Address = address!("00000000000000000000000000000000b10b0001");
const K: Address = address!("00000000000000000000000000000000cafe0001");
const K2: Address = address!("00000000000000000000000000000000cafe0002");
const EF: Address = address!("00000000000000000000000000000000000000ef");
const E1: Address = address!("00000000000000000000000000000000e0e00001");
const E2: Address = address!("00000000000000000000000000000000e0e00002");
const E3: Address = address!("00000000000000000000000000000000e0e00003");
const E4: Address = address!("00000000000000000000000000000000e0e00004");
const RICH: Address = address!("00000000000000000000000000000000a1c00001");
const RICH2: Address = address!("00000000000000000000000000000000a1c00002");
const BEN: Address = address!("00000000000000000000000000000000be0e0001");
const DC: Address = address!("00000000000000000000000000000000dcdc0001");

fn word(a: Address) -> [u8; 32] {
    let mut w = [0u8; 32];
    w[12..].copy_from_slice(a.as_slice());
    w
}

fn args(a: Address, gas: u64) -> Bytes {
    let mut v = word(a).to_vec();
    v.extend_from_slice(&B256::from(U256::from(gas)).0);
    v.into()
}

fn push20(code: &mut Vec<u8>, a: Address) {
    code.push(0x73);
    code.extend_from_slice(a.as_slice());
}

fn push32(code: &mut Vec<u8>, w: B256) {
    code.push(0x7f);
    code.extend_from_slice(w.as_slice());
}

/// CALL / STATICCALL to calldata word 0 with the gas in calldata word 1, no data; stores the
/// success flag in slot 1 (CALL) or 2 (STATICCALL).
fn call_probe(op: u8) -> Vec<u8> {
    let mut c = vec![0x60, 0x00, 0x60, 0x00, 0x60, 0x00, 0x60, 0x00];
    if op == 0xf1 {
        c.extend_from_slice(&[0x60, 0x00]);
    }
    c.extend_from_slice(&[0x60, 0x00, 0x35, 0x60, 0x20, 0x35, op, 0x60, if op == 0xf1 { 1 } else { 2 }, 0x55, 0x00]);
    c
}

fn alloc_code(g: &mut Genesis, a: Address, code: Vec<u8>, storage: &[(u8, u8)]) {
    let storage = storage.iter().map(|(k, v)| (B256::with_last_byte(*k), B256::with_last_byte(*v))).collect();
    g.alloc.insert(a, GenesisAccount { code: Some(code.into()), nonce: Some(1), storage: Some(storage), ..Default::default() });
}

fn alloc_plain(g: &mut Genesis, a: Address, balance: u64, storage: &[(u8, u8)]) {
    let storage = if storage.is_empty() {
        None
    } else {
        Some(storage.iter().map(|(k, v)| (B256::with_last_byte(*k), B256::with_last_byte(*v))).collect())
    };
    g.alloc.insert(a, GenesisAccount { balance: U256::from(balance), storage, ..Default::default() });
}

fn probes(g: &mut Genesis) {
    alloc_code(g, CBAL, vec![0x60, 0x00, 0x35, 0x31, 0x60, 0x00, 0x55, 0x00], &[]);
    alloc_code(g, CCALL, call_probe(0xf1), &[]);
    alloc_code(g, CSTATIC, call_probe(0xfa), &[]);
    alloc_code(g, CHASH, vec![0x60, 0x00, 0x35, 0x3f, 0x60, 0x04, 0x55, 0x00], &[]);
    alloc_code(g, CSIZE, vec![0x60, 0x00, 0x35, 0x3b, 0x60, 0x03, 0x55, 0x00], &[]);
    // EXTCODECOPY(addr, 0, 0, 8); slot 5 = mload(0)
    alloc_code(g, CCOPY, vec![0x60, 0x08, 0x60, 0x00, 0x60, 0x00, 0x60, 0x00, 0x35, 0x3c, 0x60, 0x00, 0x51, 0x60, 0x05, 0x55, 0x00], &[]);
    // slot 2 = sload(calldata word 0)
    alloc_code(g, CSLOAD, vec![0x60, 0x00, 0x35, 0x54, 0x60, 0x02, 0x55, 0x00], &[(0, 7), (1, 9)]);
    alloc_code(g, CSLOAD2, vec![0x60, 0x00, 0x35, 0x54, 0x60, 0x02, 0x55, 0x00], &[(0, 3)]);
    let mut c = vec![];
    push20(&mut c, RICH2);
    c.extend_from_slice(&[0x31, 0x60, 0x00, 0x55, 0x00]);
    alloc_code(g, CBALLOW, c, &[]);
    alloc_code(g, CBLOB, vec![0x4a, 0x60, 0x00, 0x55, 0x00], &[]);
    alloc_code(g, K, vec![0x60, 0x01, 0x60, 0x00, 0x55, 0x00], &[]);
    alloc_code(g, K2, vec![0x60, 0x02, 0x60, 0x00, 0x55, 0x00, 0xaa, 0xbb], &[]);
    alloc_code(g, EF, vec![0xef], &[]);
    alloc_plain(g, E1, 0, &[]);
    alloc_plain(g, E2, 0, &[]);
    alloc_plain(g, E3, 0, &[]);
    alloc_plain(g, E4, 0, &[(1, 5)]);
    alloc_plain(g, RICH, 1_000_000_000_000_000_000, &[]);
    alloc_plain(g, RICH2, 2_000_000_000_000_000_000, &[]);
    alloc_plain(g, BEN, 1, &[]);
}

fn eip2930_al(
    signer: &alloy_signer_local::PrivateKeySigner,
    chain_id: u64,
    nonce: u64,
    to: Address,
    input: Bytes,
    al: Vec<(Address, Vec<u8>)>,
) -> Bytes {
    let tx = TxEip2930 {
        chain_id,
        nonce,
        gas_price: T0_BASE_FEE,
        gas_limit: 400_000,
        to: TxKind::Call(to),
        value: U256::ZERO,
        access_list: alloy_eips::eip2930::AccessList(
            al.into_iter()
                .map(|(address, keys)| alloy_eips::eip2930::AccessListItem {
                    address,
                    storage_keys: keys.into_iter().map(B256::with_last_byte).collect(),
                })
                .collect(),
        ),
        input,
    };
    let sig = signer.sign_hash_sync(&tx.signature_hash()).unwrap();
    TempoTxEnvelope::Eip2930(tx.into_signed(sig)).encoded_2718().into()
}

fn finalize_last(env: &mut Env) {
    env.blocks.last_mut().unwrap().finalize = Some(U256::ZERO);
}

pub fn all(out: &mut Out<'_>) {
    explore(out);
    lazy_reads(out);
    deposit_requests(out);
    blob_base_fee(out);
    key_auth_gas(out);
    genesis_gas(out);
}

/// Pre-T0 (Genesis) zone: an AA transaction with a new 2D nonce key whose gas limit covers the
/// intrinsic gas but not the nonce-key gas added after the check (revm runs it with a u64::MAX
/// budget, tempo-revm initial_gas_and_reservoir).
fn genesis_gas(out: &mut Out<'_>) {
    let d = dev();
    let r9 = key(9).address();
    for (gl, to_k) in [(30_000u64, false), (40_000, false), (43_000, false), (60_000, false), (30_000, true), (60_000, true)] {
        let mut g = genesis();
        probes(&mut g);
        let big = U256::from(10u64).pow(U256::from(24));
        for a in funded_accounts() {
            fund_genesis(&mut g, PATH_USD_ADDRESS, a, big);
        }
        let w = crate::world::World::from_genesis(&g, 42431, 3);
        let mut env = Env::new(w, true, T);
        let id = env.chain_id;
        let c = if to_k { call(K, Bytes::new()) } else { call(PATH_USD_ADDRESS, transfer_input(r9, 5)) };
        let mut aa = aa_tx(id, 0, vec![c]);
        aa.nonce_key = U256::from(7);
        aa.gas_limit = gl;
        let sig = sign_secp(&aa, &d);
        env.full(vec![aa_bytes(aa, sig)], vec![], vec![]);
        finalize_last(&mut env);
        let k = if to_k { "_contract" } else { "" };
        let _ = out.any(&format!("scenario_zevm_genesis_nonce_key_gas_{gl}{k}"), &env, 0, Mode::Minimal);
    }
}

/// Every read revm makes lazily, in one batch; then every single-node and single-bytecode drop
/// of its minimal witness (each is the Rust's error, or ok when the dropped node is not read).
fn lazy_reads(out: &mut Out<'_>) {
    let d = dev();
    let mut env = Env::new(dev_world(probes), true, T);
    let id = env.chain_id;
    let l = |n: u64, to: Address, input: Bytes| legacy(&d, id, n, TxKind::Call(to), input, 300_000);
    let txs = vec![
        l(0, CBAL, word(BEN).to_vec().into()),               // the beneficiary, warm-only until read
        l(1, CBAL, word(Address::with_last_byte(2)).to_vec().into()), // a warm precompile account
        eip2930_al(&d, id, 2, CBAL, word(RICH).to_vec().into(), vec![(RICH, vec![]), (CSLOAD, vec![0])]),
        eip2930_al(&d, id, 3, CSLOAD, Bytes::from(vec![0u8; 32]), vec![(CSLOAD, vec![0])]),
        l(4, CCALL, args(K, 100_000)),                       // nested CALL loads K's code
        l(5, CHASH, word(K2).to_vec().into()),               // EXTCODEHASH reads no code
        l(6, CSIZE, word(K).to_vec().into()),                // EXTCODESIZE loads code
        l(7, CCOPY, word(K2).to_vec().into()),               // EXTCODECOPY loads code
        l(8, CCALL, args(EF, 100_000)),                      // 0xef: not an opcode on a zone
        l(9, EF, Bytes::new()),
        l(10, CCALL, args(E1, 50_000)),                      // EIP-161: touched empty accounts go
        l(11, E2, Bytes::new()),
        l(12, CSTATIC, args(E3, 50_000)),
        l(13, CCALL, args(E4, 50_000)),
        l(14, CCALL, args(CSLOAD2, 2_050)),                  // cold SLOAD skipped: out of gas, no read
        l(15, CCALL, args(CBALLOW, 2_000)),                  // cold BALANCE skipped
        l(16, CCALL, args(CHASH, 2_000)),                    // CALL with gas left for nothing
    ];
    env.full(txs, vec![], vec![]);
    env.blocks.last_mut().unwrap().beneficiary = BEN;
    // A later block reads the empty accounts again (gone now) and K's code once more.
    let txs = vec![l(17, CBAL, word(E1).to_vec().into()), l(18, CCALL, args(K, 100_000)), l(19, CHASH, word(E2).to_vec().into())];
    env.full(txs, vec![], vec![]);
    finalize_last(&mut env);
    out.ok("scenario_zevm_lazy_reads", &env, 0, Mode::Minimal);
    drops(out, "scenario_zevm_lazy_reads", "lazy", false);

    // EIP-161 in the full witness (every account present): the empty accounts are proven.
    out.ok("scenario_zevm_lazy_reads_full_witness", &env, 0, Mode::Full);
}

/// Every zone-node / bytecode drop of a valid scenario (all of them, or one per distinct line).
fn drops(out: &mut Out<'_>, base: &str, short: &str, distinct: bool) {
    let (config, w) = out.valid.get(base).expect("valid scenario").clone();
    let mut seen = BTreeSet::new();
    for i in 0..w.zone_state_witness.node_pool.len() {
        let mut m = w.clone();
        m.zone_state_witness.node_pool.remove(i);
        let line = expected::line(&prove_zone_batch(&config, m.clone()));
        if !distinct || seen.insert(line) {
            out.fx.add(&format!("mut_zevm_{short}_zn{i}"), &config, m);
        }
    }
    for i in 0..w.zone_state_witness.bytecodes.len() {
        let mut m = w.clone();
        m.zone_state_witness.bytecodes.remove(i);
        let line = expected::line(&prove_zone_batch(&config, m.clone()));
        if !distinct || seen.insert(line) {
            out.fx.add(&format!("mut_zevm_{short}_bc{i}"), &config, m);
        }
    }
}

/// EIP-6110: a contract at the configured deposit contract logs DepositEvent-shaped data.
/// Calldata word 0 picks the log: 0 LOG1(sig), 1 LOG2(sig, sig), 2 LOG1(other topic); the rest of
/// the calldata is the log data.
fn deposit_contract_code() -> Vec<u8> {
    let sig = keccak256("DepositEvent(bytes,bytes,bytes,bytes,bytes)");
    let other = keccak256("NotADeposit()");
    let mut c = vec![0x60, 0x20, 0x36, 0x03, 0x80, 0x60, 0x20, 0x60, 0x00, 0x37, 0x60, 0x00, 0x35];
    // [size, mode]: mode == 0 -> L0, mode == 1 -> L1, else other topic
    c.extend_from_slice(&[0x80, 0x15, 0x61, 0x00, 0x00, 0x57]);
    let j0 = c.len() - 3;
    c.extend_from_slice(&[0x60, 0x01, 0x14, 0x61, 0x00, 0x00, 0x57]);
    let j1 = c.len() - 3;
    push32(&mut c, other);
    c.extend_from_slice(&[0x81, 0x60, 0x00, 0xa1, 0x00]);
    let l0 = c.len();
    c.extend_from_slice(&[0x5b, 0x50]);
    push32(&mut c, sig);
    c.extend_from_slice(&[0x81, 0x60, 0x00, 0xa1, 0x00]);
    let l1 = c.len();
    c.push(0x5b);
    push32(&mut c, sig);
    push32(&mut c, sig);
    c.extend_from_slice(&[0x82, 0x60, 0x00, 0xa2, 0x00]);
    c[j0] = (l0 >> 8) as u8;
    c[j0 + 1] = l0 as u8;
    c[j1] = (l1 >> 8) as u8;
    c[j1 + 1] = l1 as u8;
    c
}

fn deposit_data(seed: u8) -> Vec<u8> {
    (
        Bytes::from(vec![seed; 48]),
        Bytes::from(vec![seed ^ 1; 32]),
        Bytes::from(vec![seed ^ 2; 8]),
        Bytes::from(vec![seed ^ 3; 96]),
        Bytes::from(vec![seed ^ 4; 8]),
    )
        .abi_encode_params()
}

fn dep_input(mode: u8, data: &[u8]) -> Bytes {
    let mut v = vec![0u8; 32];
    v[31] = mode;
    v.extend_from_slice(data);
    v.into()
}

fn deposit_world() -> crate::world::World {
    dev_world(|g| {
        g.config.deposit_contract_address = Some(DC);
        alloc_code(g, DC, deposit_contract_code(), &[]);
    })
}

fn deposit_requests(out: &mut Out<'_>) {
    let d = dev();
    // Valid: two deposits, a non-canonical but decodable encoding (every field at one offset,
    // odd lengths, no padding), and a log with another topic (ignored).
    let mut lenient = vec![];
    for k in 0..5u8 {
        lenient.extend_from_slice(&B256::from(U256::from(160 + 64 * (k as u64 % 2))).0);
    }
    lenient.extend_from_slice(&B256::from(U256::from(3)).0);
    lenient.extend_from_slice(&[0xd1, 0xd2, 0xd3]);
    lenient.extend_from_slice(&[0u8; 29]);
    lenient.extend_from_slice(&B256::from(U256::from(0)).0);
    let mut env = Env::new(deposit_world(), true, T);
    let id = env.chain_id;
    let l = |n: u64, input: Bytes| legacy(&d, id, n, TxKind::Call(DC), input, 300_000);
    env.full(vec![l(0, dep_input(0, &deposit_data(0x10))), l(1, dep_input(2, &deposit_data(0x20))), l(2, dep_input(0, &lenient))], vec![], vec![]);
    env.full(vec![l(3, dep_input(0, &deposit_data(0x30)))], vec![], vec![]);
    finalize_last(&mut env);
    out.ok("scenario_zevm_deposit_requests", &env, 0, Mode::Minimal);
    // Empty byte strings everywhere: a deposit log that adds nothing (no request).
    let mut env = Env::new(deposit_world(), true, T);
    let empty = (Bytes::new(), Bytes::new(), Bytes::new(), Bytes::new(), Bytes::new()).abi_encode_params();
    env.full(vec![l(0, dep_input(0, &empty))], vec![], vec![]);
    finalize_last(&mut env);
    out.ok("scenario_zevm_deposit_request_empty_fields", &env, 0, Mode::Minimal);

    // Decode errors (BlockPostExecution).
    let good = deposit_data(0x40);
    let mut high = good.clone();
    high[0] = 1; // offset word with a nonzero high byte
    let mut long = good.clone();
    long[32 * 5 + 30] = 0xff; // first length past the data
    let mut inside = good.clone();
    inside[32 * 5 + 31] = 0xff; // a longer first field that still ends inside the data
    let mut past = good.clone();
    past[30] = 0x10; // first offset past the data
    for (name, input) in [
        ("two_topics", dep_input(1, &good)),
        ("truncated", dep_input(0, &good[..good.len() - 1])),
        ("short_head", dep_input(0, &good[..100])),
        ("offset_high_bytes", dep_input(0, &high)),
        ("length_past_end", dep_input(0, &long)),
        ("offset_past_end", dep_input(0, &past)),
        ("length_inside", dep_input(0, &inside)),
    ] {
        let mut env = Env::new(deposit_world(), true, T);
        env.full(vec![l(0, input)], vec![], vec![]);
        finalize_last(&mut env);
        let _ = out.any(&format!("mut_zevm_deposit_{name}"), &env, 0, Mode::Minimal);
    }
}

/// BLOBBASEFEE from the parent's blob fields and the fork's blob params.
fn blob_base_fee(out: &mut Out<'_>) {
    let d = dev();
    for (name, excess, used, base_fee) in [
        ("below_target", 100_000u64, 0u64, 7u64),
        ("above_target", 10_000_000, 393_216, 7),
        ("eip7918_reserve", 10_000_000, 393_216, 1_000_000_000_000),
        ("saturated", 4_000_000_000, 0, 7),
        ("custom_schedule", 10_000_000, 393_216, 7),
    ] {
        let custom = name == "custom_schedule";
        let mut env = Env::new(
            dev_world(|g| {
                probes(g);
                if custom {
                    g.config.blob_schedule.insert(
                        "osaka".into(),
                        alloy_eips::eip7840::BlobParams {
                            target_blob_count: 4,
                            max_blob_count: 10,
                            update_fraction: 2_000_000,
                            min_blob_fee: 3,
                            max_blobs_per_tx: 10,
                            blob_base_cost: 1 << 13,
                        },
                    );
                }
            }),
            true,
            T,
        );
        let id = env.chain_id;
        let h = &mut env.w.parent.inner;
        h.excess_blob_gas = Some(excess);
        h.blob_gas_used = Some(used);
        h.base_fee_per_gas = Some(base_fee);
        env.full(vec![legacy(&d, id, 0, TxKind::Call(CBLOB), Bytes::new(), 300_000)], vec![], vec![]);
        env.full(vec![legacy(&d, id, 1, TxKind::Call(CBLOB), Bytes::new(), 300_000)], vec![], vec![]);
        finalize_last(&mut env);
        out.ok(&format!("scenario_zevm_blob_base_fee_{name}"), &env, 0, Mode::Minimal);
    }
}

/// Key authorizations signed with WebAuthn (token gas of webauthn_data) and with call scopes.
fn key_auth_gas(out: &mut Out<'_>) {
    let d = dev();
    let da = d.address();
    let r9 = key(9).address();
    let mut env = Env::new(dev_world(|_| {}), true, T);
    let id = env.chain_id;
    let (sk5, x5, y5, a5) = p256_key(5);
    let ak = key(53);
    let auth = KeyAuthorization::unrestricted(id, SignatureType::Secp256k1, ak.address());
    let ka = auth.clone().into_signed(webauthn_primitive(auth.signature_hash(), &sk5, x5, y5));
    let mut aa = aa_tx(id, 0, vec![call(PATH_USD_ADDRESS, transfer_input(r9, 1))]);
    aa.key_authorization = Some(ka);
    let sig = TempoSignature::Primitive(webauthn_primitive(aa.signature_hash(), &sk5, x5, y5));
    env.full(vec![aa_bytes(aa, sig)], vec![], vec![]);
    let aa = aa_tx(id, 1, vec![call(PATH_USD_ADDRESS, transfer_input(r9, 2))]);
    let h = KeychainSignature::signing_hash(aa.signature_hash(), a5);
    let inner = PrimitiveSignature::Secp256k1(ak.sign_hash_sync(&h).unwrap());
    env.full(vec![aa_bytes(aa, keychain(a5, inner))], vec![], vec![]);
    finalize_last(&mut env);
    out.ok("scenario_zevm_webauthn_key_authorization", &env, 0, Mode::Minimal);

    // Call scopes: targets, selectors and recipients (T3+ storage slots, T4+ extra gas).
    let transfer_sel: [u8; 4] = transfer_input(r9, 0)[..4].try_into().unwrap();
    for (name, gas, scopes) in [
        ("empty", 2_000_000u64, vec![]),
        (
            "rules",
            12_000_000,
            vec![
                CallScope {
                    target: PATH_USD_ADDRESS,
                    selector_rules: vec![
                        SelectorRule { selector: transfer_sel, recipients: vec![r9, key(8).address()] },
                        SelectorRule { selector: [1, 2, 3, 4], recipients: vec![] },
                    ],
                },
                CallScope { target: CBAL, selector_rules: vec![] },
            ],
        ),
    ] {
        for (suffix, gl) in [("", gas), ("_low_gas", 2_000_000)] {
            if suffix == "_low_gas" && gl == gas {
                continue;
            }
        let mut env = Env::new(dev_world(|_| {}), true, T);
        let ak = key(54);
        let auth = KeyAuthorization::unrestricted(id, SignatureType::Secp256k1, ak.address()).with_allowed_calls(scopes.clone());
        let ka = auth.clone().into_signed(PrimitiveSignature::Secp256k1(d.sign_hash_sync(&auth.signature_hash()).unwrap()));
        let mut aa = aa_tx(id, 0, vec![call(PATH_USD_ADDRESS, transfer_input(r9, 1))]);
        aa.key_authorization = Some(ka);
        aa.gas_limit = gl;
        let sig = sign_secp(&aa, &d);
        env.full(vec![aa_bytes(aa, sig)], vec![], vec![]);
        let aa = aa_tx(id, 1, vec![call(PATH_USD_ADDRESS, transfer_input(r9, 2))]);
        let h = KeychainSignature::signing_hash(aa.signature_hash(), da);
        let inner = PrimitiveSignature::Secp256k1(ak.sign_hash_sync(&h).unwrap());
        env.full(vec![aa_bytes(aa, keychain(da, inner))], vec![], vec![]);
        finalize_last(&mut env);
        if suffix.is_empty() {
            out.ok(&format!("scenario_zevm_call_scope_key_authorization_{name}"), &env, 0, Mode::Minimal);
        } else {
            let _ = out.any(&format!("mut_zevm_call_scope_key_authorization_{name}{suffix}"), &env, 0, Mode::Minimal);
        }
        }
    }
}

fn explore(out: &mut Out<'_>) {
    let Ok(dir) = std::env::var("SPF_ZEVM_EXPLORE") else { return };
    let dir = std::path::PathBuf::from(dir);
    std::fs::create_dir_all(&dir).expect("explore dir");
    let only = std::env::var("SPF_ZEVM_EXPLORE_ONLY").ok();
    let mut n = 0usize;
    for (name, (config, w)) in out.valid.clone() {
        if let Some(o) = &only {
            if !name.contains(o.as_str()) {
                continue;
            }
        }
        let mut write = |tag: String, m: BatchWitness, config: &SpfConfig| {
            let enc = spfw::encode(config, &m);
            let line = expected::line(&prove_zone_batch(config, m));
            std::fs::write(dir.join(format!("{tag}.spfw")), enc).unwrap();
            std::fs::write(dir.join(format!("{tag}.expected")), format!("{line}\n")).unwrap();
            n += 1;
        };
        for i in 0..w.zone_state_witness.node_pool.len() {
            let mut m = w.clone();
            m.zone_state_witness.node_pool.remove(i);
            write(format!("x_{name}_zn{i}"), m, &config);
        }
        for i in 0..w.zone_state_witness.bytecodes.len() {
            let mut m = w.clone();
            m.zone_state_witness.bytecodes.remove(i);
            write(format!("x_{name}_bc{i}"), m, &config);
        }
    }
    eprintln!("explore: wrote {n} variants");
}
