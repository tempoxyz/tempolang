//! Access-key call scopes (zpc lane, call-scope sublane): setAllowedCalls, removeAllowedCalls,
//! getAllowedCalls, authorizeKey and inline key authorizations with allowedCalls, under T14 (dev
//! default), T11 (strict ABI, no trailing bytes), T10 (lenient ABI, incremental validation), T4
//! and T3 (inline validation, TIP20Factory::is_tip20, empty-set deletes).

use alloy_primitives::{Address, B256, Bytes, FixedBytes, TxKind, U256, address};
use alloy_signer::SignerSync as _;
use alloy_signer_local::PrivateKeySigner;
use alloy_sol_types::SolCall as _;
use alloy_primitives::keccak256;
use tempo_chainspec::hardfork::TempoHardfork;
use tempo_contracts::precompiles::{
    IAccountKeychain as KC, authorizeAdminKeyCall, authorizeKeyCall, authorizeKeyWithWitnessCall,
};
use tempo_precompiles::{
    ACCOUNT_KEYCHAIN_ADDRESS, PATH_USD_ADDRESS,
    storage::StorageKey as _,
};
use tempo_primitives::transaction::{
    KeyAuthorization,
    tt_signature::{KeychainSignature, PrimitiveSignature, TempoSignature},
};

use crate::{scenario::*, world::Mode};

const T: u64 = 1_700_000_000;
const FAR: u64 = 4_000_000_000;
const GAS: u64 = 8_000_000;

const TRANSFER: [u8; 4] = [0xa9, 0x05, 0x9c, 0xbb];
const APPROVE: [u8; 4] = [0x09, 0x5e, 0xa7, 0xb3];
const TWM: [u8; 4] = [0x95, 0x77, 0x7d, 0x59];
const BALANCE_OF: [u8; 4] = [0x70, 0xa0, 0x82, 0x31];

const COUNTER: Address = address!("00000000000000000000000000000000c0c0c0c0");
const PROBE: Address = address!("00000000000000000000000000000000c0de0001");

fn r(i: u8) -> Address {
    key(100 + i).address()
}

fn rule(sel: [u8; 4], recips: &[Address]) -> KC::SelectorRule {
    KC::SelectorRule { selector: FixedBytes(sel), recipients: recips.to_vec() }
}

fn scope(target: Address, rules: Vec<KC::SelectorRule>) -> KC::CallScope {
    KC::CallScope { target, selectorRules: rules }
}

fn set_calls(key_id: Address, scopes: Vec<KC::CallScope>) -> Bytes {
    KC::setAllowedCallsCall { keyId: key_id, scopes }.abi_encode().into()
}

fn remove_calls(key_id: Address, target: Address) -> Bytes {
    KC::removeAllowedCallsCall { keyId: key_id, target }.abi_encode().into()
}

fn get_calls(account: Address, key_id: Address) -> Bytes {
    KC::getAllowedCallsCall { account, keyId: key_id }.abi_encode().into()
}

fn restrictions(any: bool, scopes: Vec<KC::CallScope>) -> KC::KeyRestrictions {
    KC::KeyRestrictions { expiry: FAR, enforceLimits: false, limits: vec![], allowAnyCalls: any, allowedCalls: scopes }
}

fn authorize(key_id: Address, config: KC::KeyRestrictions) -> Bytes {
    authorizeKeyCall { keyId: key_id, signatureType: KC::SignatureType::Secp256k1, config }.abi_encode().into()
}

fn set_chain_id(id: u64) {
    CHAIN.with(|c| c.set(id));
}

thread_local!(static CHAIN: std::cell::Cell<u64> = const { std::cell::Cell::new(0) });

fn id() -> u64 {
    CHAIN.with(|c| c.get())
}

fn kc(nonce: u64, input: Bytes) -> Bytes {
    legacy(&dev(), id(), nonce, TxKind::Call(ACCOUNT_KEYCHAIN_ADDRESS), input, GAS)
}

fn to(nonce: u64, target: Address, input: Bytes) -> Bytes {
    legacy(&dev(), id(), nonce, TxKind::Call(target), input, GAS)
}

/// An AA transaction from the dev account signed by access key ak.
fn with_key(ak: &PrivateKeySigner, nonce: u64, calls: Vec<tempo_primitives::transaction::Call>) -> Bytes {
    let d = dev();
    let mut aa = aa_tx(id(), nonce, calls);
    aa.gas_limit = 3_000_000;
    let h = KeychainSignature::signing_hash(aa.signature_hash(), d.address());
    aa_bytes(aa, keychain(d.address(), PrimitiveSignature::Secp256k1(ak.sign_hash_sync(&h).unwrap())))
}

fn mock() -> TempoSignature {
    TempoSignature::Primitive(PrimitiveSignature::Secp256k1(alloy_primitives::Signature::test_signature()))
}

fn prim_scope(target: Address, rules: &[([u8; 4], &[Address])]) -> tempo_primitives::transaction::CallScope {
    tempo_primitives::transaction::CallScope {
        target,
        selector_rules: rules
            .iter()
            .map(|(s, rs)| tempo_primitives::transaction::SelectorRule { selector: *s, recipients: rs.to_vec() })
            .collect(),
    }
}

/// Probe runtime: forwards calldata to the keychain and logs the return data (topic = success).
fn probe_runtime() -> Vec<u8> {
    let mut c = vec![0x36, 0x60, 0x00, 0x60, 0x00, 0x37, 0x60, 0x00, 0x60, 0x00, 0x36, 0x60, 0x00, 0x60, 0x00, 0x73];
    c.extend_from_slice(ACCOUNT_KEYCHAIN_ADDRESS.as_slice());
    c.extend_from_slice(&[0x5a, 0xf1, 0x3d, 0x60, 0x00, 0x60, 0x00, 0x3e, 0x3d, 0x60, 0x00, 0xa1, 0x00]);
    c
}

/// Counter runtime (see scenario::counter_runtime) at COUNTER and the probe at PROBE.
fn with_contracts(g: &mut alloy_genesis::Genesis) {
    for (a, code) in [(COUNTER, counter_runtime()), (PROBE, probe_runtime())] {
        g.alloc.insert(a, alloy_genesis::GenesisAccount { code: Some(code.into()), nonce: Some(1), ..Default::default() });
    }
}

struct Fork {
    tag: &'static str,
    first_off: Option<&'static str>,
    spec: TempoHardfork,
}

fn forks() -> Vec<Fork> {
    vec![
        Fork { tag: "t14", first_off: None, spec: TempoHardfork::T14 },
        Fork { tag: "t11", first_off: Some("t12"), spec: TempoHardfork::T11 },
        Fork { tag: "t10", first_off: Some("t11"), spec: TempoHardfork::T10 },
        Fork { tag: "t4", first_off: Some("t5"), spec: TempoHardfork::T4 },
        Fork { tag: "t3", first_off: Some("t4"), spec: TempoHardfork::T3 },
    ]
}

fn world(f: &Fork, extra: impl Fn(&mut alloy_genesis::Genesis) + 'static) -> crate::world::World {
    match f.first_off {
        None => dev_world(extra),
        Some(first) => world_before_with(first, extra),
    }
}

fn world_before_with(first: &str, extra: impl Fn(&mut alloy_genesis::Genesis) + 'static) -> crate::world::World {
    const FORKS: [&str; 18] =
        ["t0", "t1", "t1a", "t1b", "t1c", "t2", "t3", "t4", "t5", "t6", "t7", "t8", "t9", "t10", "t11", "t12", "t13", "t14"];
    let i = FORKS.iter().position(|f| *f == first).unwrap();
    let off: Vec<String> = FORKS[i..].iter().map(|s| format!("{s}Time")).collect();
    dev_world(move |g| {
        for f in &off {
            g.config.extra_fields.insert_value(f.clone(), FAR).unwrap();
        }
        extra(g);
    })
}

fn finalize(env: &mut Env) {
    env.blocks.last_mut().unwrap().finalize = Some(U256::ZERO);
}

pub fn all(out: &mut Out<'_>) {
    for f in forks() {
        set_scenarios(out, &f);
        authorize_scenarios(out, &f);
        inline_scenarios(out, &f);
        get_scenarios(out, &f);
    }
    abi_scenarios(out);
}

/// Root-signed setAllowedCalls / removeAllowedCalls / getAllowedCalls, then the key in use, then
/// reverting error cases.
fn set_scenarios(out: &mut Out<'_>, f: &Fork) {
    let mut env = Env::new(world(f, with_contracts), true, T);
    set_chain_id(env.chain_id);
    let ak = key(70);
    let ak2 = key(71);
    let (a, a2) = (ak.address(), ak2.address());
    let usd = PATH_USD_ADDRESS;
    let mut n = 0u64;
    let mut next = || {
        n += 1;
        n - 1
    };
    env.full(
        vec![kc(next(), authorize(a, restrictions(true, vec![]))), kc(next(), authorize(a2, restrictions(true, vec![])))],
        vec![],
        vec![],
    );
    env.full(
        vec![kc(
            next(),
            set_calls(a, vec![scope(usd, vec![rule(TRANSFER, &[r(1), r(2)]), rule(APPROVE, &[])]), scope(COUNTER, vec![])]),
        )],
        vec![],
        vec![],
    );
    env.full(
        vec![
            kc(next(), set_calls(a, vec![scope(usd, vec![rule(TWM, &[r(3)]), rule(TRANSFER, &[r(1)])])])),
            kc(next(), remove_calls(a, COUNTER)),
            kc(next(), remove_calls(a, r(9))),
            kc(next(), remove_calls(a2, COUNTER)),
            kc(next(), get_calls(dev().address(), a)),
        ],
        vec![],
        vec![],
    );
    // the key in use: allowed transfer, disallowed recipient, removed target, allowed memo transfer
    let twm: Bytes = tempo_contracts::precompiles::ITIP20::transferWithMemoCall { to: r(3), amount: U256::from(3), memo: B256::ZERO }
        .abi_encode()
        .into();
    env.full(
        vec![
            with_key(&ak, next(), vec![call(usd, transfer_input(r(1), 1))]),
            with_key(&ak, next(), vec![call(usd, transfer_input(r(2), 1))]),
            with_key(&ak, next(), vec![call(COUNTER, Bytes::from(vec![0x11; 32]))]),
            with_key(&ak, next(), vec![call(usd, twm)]),
            with_key(&ak2, next(), vec![call(COUNTER, Bytes::from(vec![0x12; 32]))]),
        ],
        vec![],
        vec![],
    );
    // error cases (each tx reverts)
    let bad: Vec<Vec<KC::CallScope>> = vec![
        vec![],
        vec![scope(Address::ZERO, vec![])],
        vec![scope(COUNTER, vec![]), scope(COUNTER, vec![])],
        vec![scope(usd, vec![rule(TRANSFER, &[]), rule(TRANSFER, &[])])],
        vec![scope(usd, vec![rule(TRANSFER, &[r(1), r(1)])])],
        vec![scope(usd, vec![rule(TRANSFER, &[Address::ZERO])])],
        vec![scope(usd, vec![rule(BALANCE_OF, &[r(1)])])],
        vec![scope(COUNTER, vec![rule(TRANSFER, &[r(1)])])],
        vec![scope(usd, vec![rule(APPROVE, &[r(4)])]), scope(Address::ZERO, vec![])],
        vec![scope(r(5), vec![]), scope(usd, vec![rule(TRANSFER, &[r(2), r(1), r(2)])])],
        vec![scope(r(5), vec![]), scope(r(6), vec![]), scope(r(5), vec![])],
    ];
    let mut txs = vec![];
    for b in bad {
        txs.push(kc(next(), set_calls(a, b)));
    }
    env.full(txs, vec![], vec![]);
    // not-TIP-20 address with the TIP-20 prefix (no code): rejected only before T4
    let mut t9 = [0u8; 20];
    t9[0] = 0x20;
    t9[1] = 0xc0;
    t9[19] = 9;
    let t9 = Address::from(t9);
    let mut txs = vec![
        kc(next(), set_calls(a, vec![scope(t9, vec![rule(TRANSFER, &[r(1)]), rule(APPROVE, &[r(2)])])])),
        kc(next(), set_calls(key(72).address(), vec![scope(COUNTER, vec![])])), // key not found
        kc(next(), remove_calls(key(72).address(), COUNTER)),
        to(next(), PROBE, set_calls(a, vec![scope(COUNTER, vec![])])), // non-root caller (tx.origin != sender)
        with_key(&ak, next(), vec![call(ACCOUNT_KEYCHAIN_ADDRESS, set_calls(a, vec![scope(COUNTER, vec![])]))]),
        kc(next(), set_calls(a, vec![scope(COUNTER, vec![rule(BALANCE_OF, &[]), rule(TRANSFER, &[])]), scope(r(7), vec![])])),
    ];
    if f.spec >= TempoHardfork::T6 {
        let adm = key(73).address();
        txs.push(kc(
            next(),
            authorizeAdminKeyCall { keyId: adm, signatureType: KC::SignatureType::Secp256k1, witness: B256::ZERO }.abi_encode().into(),
        ));
        txs.push(kc(next(), set_calls(adm, vec![scope(COUNTER, vec![])])));
        txs.push(kc(next(), remove_calls(adm, COUNTER)));
    }
    // swap-remove: three targets, remove the first, then the middle one
    txs.push(kc(next(), set_calls(a, vec![scope(r(5), vec![]), scope(r(6), vec![rule(BALANCE_OF, &[])])])));
    txs.push(kc(next(), remove_calls(a, usd)));
    txs.push(kc(next(), remove_calls(a, r(5))));
    txs.push(kc(next(), KC::revokeKeyCall { keyId: a2 }.abi_encode().into()));
    txs.push(kc(next(), set_calls(a2, vec![scope(COUNTER, vec![])])));
    txs.push(kc(next(), get_calls(dev().address(), a)));
    env.full(txs, vec![], vec![]);
    finalize(&mut env);
    out.ok(&format!("scenario_zpc_scope_set_{}", f.tag), &env, 0, Mode::Minimal);
}

/// authorizeKey with allowedCalls (T3+ calldata, T5+ with witness), then the keys in use.
fn authorize_scenarios(out: &mut Out<'_>, f: &Fork) {
    let mut env = Env::new(world(f, with_contracts), true, T);
    set_chain_id(env.chain_id);
    let usd = PATH_USD_ADDRESS;
    let keys: Vec<PrivateKeySigner> = (80..88).map(key).collect();
    let a: Vec<Address> = keys.iter().map(|k| k.address()).collect();
    let mut n = 0u64;
    let mut next = || {
        n += 1;
        n - 1
    };
    let mut txs = vec![
        kc(next(), authorize(a[0], restrictions(false, vec![scope(usd, vec![rule(TRANSFER, &[r(1)])]), scope(COUNTER, vec![])]))),
        kc(next(), authorize(a[1], restrictions(false, vec![]))),
        kc(next(), authorize(a[2], restrictions(true, vec![scope(COUNTER, vec![])]))),
    ];
    let mut lim = restrictions(false, vec![scope(usd, vec![rule(TRANSFER, &[r(1), r(2)]), rule(APPROVE, &[])])]);
    lim.enforceLimits = true;
    lim.limits = vec![KC::TokenLimit { token: usd, amount: U256::from(10u64).pow(U256::from(20)), period: 0 }];
    txs.push(kc(next(), authorize(a[3], lim)));
    txs.push(kc(next(), authorize(a[5], restrictions(false, vec![scope(Address::ZERO, vec![])]))));
    txs.push(kc(next(), authorize(a[6], restrictions(false, vec![scope(COUNTER, vec![]), scope(COUNTER, vec![])]))));
    env.full(txs, vec![], vec![]);
    let mut txs = vec![];
    if f.spec >= TempoHardfork::T5 {
        txs.push(kc(
            next(),
            authorizeKeyWithWitnessCall {
                keyId: a[4],
                signatureType: KC::SignatureType::Secp256k1,
                config: restrictions(false, vec![scope(COUNTER, vec![rule(BALANCE_OF, &[])])]),
                witness: B256::repeat_byte(0x77),
            }
            .abi_encode()
            .into(),
        ));
    }
    txs.push(kc(next(), get_calls(dev().address(), a[0])));
    txs.push(kc(next(), set_calls(a[1], vec![scope(COUNTER, vec![])])));
    env.full(txs, vec![], vec![]);
    env.full(
        vec![
            with_key(&keys[0], next(), vec![call(usd, transfer_input(r(1), 1))]),
            with_key(&keys[0], next(), vec![call(usd, transfer_input(r(2), 1))]),
            with_key(&keys[0], next(), vec![call(COUNTER, Bytes::from(vec![0x21; 32]))]),
            with_key(&keys[1], next(), vec![call(COUNTER, Bytes::from(vec![0x22; 32]))]),
            with_key(&keys[3], next(), vec![call(usd, transfer_input(r(2), 5))]),
            with_key(&keys[3], next(), vec![call(usd, approve_input(r(3), 5))]),
        ],
        vec![],
        vec![],
    );
    if f.spec < TempoHardfork::T5 {
        env.full(vec![with_key(&keys[2], next(), vec![call(COUNTER, Bytes::from(vec![0x23; 32]))])], vec![], vec![]);
    }
    finalize(&mut env);
    out.ok(&format!("scenario_zpc_scope_authorize_{}", f.tag), &env, 0, Mode::Minimal);
}

/// Inline key authorizations carrying allowed_calls, used in later txs and in the same tx.
fn inline_scenarios(out: &mut Out<'_>, f: &Fork) {
    let d = dev();
    let mut env = Env::new(world(f, with_contracts), true, T);
    set_chain_id(env.chain_id);
    let usd = PATH_USD_ADDRESS;
    let ak = key(90);
    let ak2 = key(91);
    let ak3 = key(92);
    let signed = |auth: KeyAuthorization| {
        let sig = d.sign_hash_sync(&auth.signature_hash()).unwrap();
        auth.into_signed(PrimitiveSignature::Secp256k1(sig))
    };
    let base = |k: Address| KeyAuthorization::unrestricted(id(), mock().signature_type(), k);
    // root-signed tx carrying the key authorization
    let mut aa = aa_tx(id(), 0, vec![call(usd, transfer_input(r(1), 1))]);
    aa.gas_limit = 10_000_000;
    aa.key_authorization = Some(signed(base(ak.address()).with_allowed_calls(vec![
        prim_scope(usd, &[(TRANSFER, &[r(1)]), (APPROVE, &[])]),
        prim_scope(COUNTER, &[]),
    ])));
    let s = sign_secp(&aa, &d);
    let t0 = aa_bytes(aa, s);
    let mut aa = aa_tx(id(), 1, vec![call(COUNTER, Bytes::from(vec![0x31; 32]))]);
    aa.gas_limit = 10_000_000;
    aa.key_authorization = Some(signed(base(ak2.address()).with_allowed_calls(vec![])));
    let s = sign_secp(&aa, &d);
    let t1 = aa_bytes(aa, s);
    env.full(vec![t0, t1], vec![], vec![]);
    // the keys in use; ak3 authorized and used in the same tx (keychain-signed, carries its auth)
    let mut aa = aa_tx(id(), 4, vec![call(usd, transfer_input(r(2), 1))]);
    aa.gas_limit = 10_000_000;
    aa.key_authorization = Some(signed(base(ak3.address()).with_allowed_calls(vec![prim_scope(usd, &[(TRANSFER, &[r(2)])])])));
    let h = KeychainSignature::signing_hash(aa.signature_hash(), d.address());
    let t4 = aa_bytes(aa, keychain(d.address(), PrimitiveSignature::Secp256k1(ak3.sign_hash_sync(&h).unwrap())));
    env.full(
        vec![
            with_key(&ak, 2, vec![call(usd, transfer_input(r(1), 1))]),
            with_key(&ak, 3, vec![call(usd, transfer_input(r(2), 1))]),
            t4,
            with_key(&ak2, 5, vec![call(COUNTER, Bytes::from(vec![0x32; 32]))]),
            with_key(&ak, 6, vec![call(COUNTER, Bytes::from(vec![0x33; 32])), call(usd, approve_input(r(5), 2))]),
        ],
        vec![],
        vec![],
    );
    finalize(&mut env);
    out.ok(&format!("scenario_zpc_scope_inline_{}", f.tag), &env, 0, Mode::Minimal);

    // an inline authorization with an invalid scope (zero target): the tx is invalid
    let mut env = Env::new(world(f, with_contracts), true, T);
    let mut aa = aa_tx(id(), 0, vec![call(usd, transfer_input(r(1), 1))]);
    aa.gas_limit = 10_000_000;
    aa.key_authorization = Some(signed(base(ak.address()).with_allowed_calls(vec![prim_scope(Address::ZERO, &[])])));
    let s = sign_secp(&aa, &d);
    env.full(vec![aa_bytes(aa, s)], vec![], vec![]);
    finalize(&mut env);
    let _ = out.any(&format!("scenario_zpc_scope_err_inline_zero_target_{}", f.tag), &env, 0, Mode::Full);
    // The same batch with a minimal witness: the 1-minimal witness drops the zone's TIP-403 registry
    // account, so (T9+) fee collection's token_transfer_policies SLOAD fails in revm's load_account
    // (a precompile Fatal: TransactionExecution) before L1OverlayDB::storage reads Tempo state.
    let _ = out.any(&format!("scenario_zpc_scope_err_inline_zero_target_minimal_{}", f.tag), &env, 0, Mode::Minimal);
}

/// getAllowedCalls through a probe contract whose keys and scopes are in its genesis state:
/// scoped, deny-all, unscoped, root, missing, revoked and expired keys, plus the zone's caller
/// check and a non-root setAllowedCalls.
fn get_scenarios(out: &mut Out<'_>, f: &Fork) {
    let usd = PATH_USD_ADDRESS;
    let k: Vec<Address> = (110..118).map(|i| key(i).address()).collect();
    let mut m = std::collections::BTreeMap::<U256, U256>::new();
    let scoped: Vec<(Address, Vec<([u8; 4], Vec<Address>)>)> = vec![
        (usd, vec![(TRANSFER, vec![r(1), r(2), r(3)]), (APPROVE, vec![]), (TWM, vec![r(4)])]),
        (COUNTER, vec![]),
        (
            r(8),
            vec![
                (BALANCE_OF, vec![]),
                ([1, 2, 3, 4], vec![]),
                ([5, 6, 7, 8], vec![]),
                ([9, 9, 9, 9], vec![]),
                ([0xa, 0, 0, 1], vec![]),
                ([0xa, 0, 0, 2], vec![]),
                ([0xa, 0, 0, 3], vec![]),
                ([0xa, 0, 0, 4], vec![]),
                ([0xa, 0, 0, 5], vec![r(6)]),
            ],
        ),
    ];
    put_key(&mut m, PROBE, k[0], FAR, false);
    put_scopes(&mut m, PROBE, k[0], Some(&scoped));
    put_key(&mut m, PROBE, k[1], FAR, false);
    put_scopes(&mut m, PROBE, k[1], Some(&[]));
    put_key(&mut m, PROBE, k[2], FAR, false);
    put_scopes(&mut m, PROBE, k[2], None);
    put_key(&mut m, PROBE, k[3], 0, true);
    put_scopes(&mut m, PROBE, k[3], Some(&scoped[1..2]));
    put_key(&mut m, PROBE, k[4], T + 1, false);
    put_scopes(&mut m, PROBE, k[4], Some(&scoped[1..2]));
    let storage: Vec<(U256, U256)> = m.into_iter().collect();
    let extra = move |g: &mut alloy_genesis::Genesis| {
        with_contracts(g);
        let acct = g.alloc.entry(ACCOUNT_KEYCHAIN_ADDRESS).or_default();
        let st = acct.storage.get_or_insert_default();
        for (s, v) in &storage {
            st.insert(B256::from(*s), B256::from(*v));
        }
    };
    let mut env = Env::new(world(f, extra), true, T);
    set_chain_id(env.chain_id);
    let mut n = 0u64;
    let mut next = || {
        n += 1;
        n - 1
    };
    let mut txs = vec![];
    for key_id in [k[0], k[1], k[2], Address::ZERO, k[5], k[3], k[4]] {
        txs.push(to(next(), PROBE, get_calls(PROBE, key_id)));
    }
    txs.push(to(next(), PROBE, get_calls(dev().address(), k[0])));
    txs.push(to(next(), PROBE, set_calls(k[0], vec![scope(COUNTER, vec![])])));
    txs.push(to(next(), PROBE, remove_calls(k[0], COUNTER)));
    let mut short = get_calls(PROBE, k[0]).to_vec();
    short.truncate(40);
    txs.push(to(next(), PROBE, short.into()));
    let mut long = get_calls(PROBE, k[0]).to_vec();
    long.extend_from_slice(&[0u8; 7]);
    txs.push(to(next(), PROBE, long.into()));
    let mut dirty = get_calls(PROBE, k[0]).to_vec();
    dirty[4 + 32 + 2] = 0x01; // dirty high bits in keyId
    txs.push(to(next(), PROBE, dirty.into()));
    env.full(txs, vec![], vec![]);
    finalize(&mut env);
    out.ok(&format!("scenario_zpc_scope_get_{}", f.tag), &env, 0, Mode::Minimal);
}

/// Hand-built setAllowedCalls / authorizeKey calldata: trailing bytes, non-canonical offsets,
/// dirty address / bytes4 words, aliased elements and truncation, under T14, T11 and T10.
fn abi_scenarios(out: &mut Out<'_>) {
    for f in forks().into_iter().filter(|f| matches!(f.tag, "t14" | "t11" | "t10")) {
        let mut env = Env::new(world(&f, with_contracts), true, T);
        set_chain_id(env.chain_id);
        let ak = key(95).address();
        let usd = PATH_USD_ADDRESS;
        let mut n = 0u64;
        let mut next = || {
            n += 1;
            n - 1
        };
        env.full(vec![kc(next(), authorize(ak, restrictions(true, vec![])))], vec![], vec![]);
        let good = set_calls(ak, vec![scope(usd, vec![rule(TRANSFER, &[r(1)])])]).to_vec();
        let w = |v: u64| {
            let mut x = [0u8; 32];
            x[24..].copy_from_slice(&v.to_be_bytes());
            x
        };
        let mut variants: Vec<Vec<u8>> = vec![];
        // 0: trailing bytes
        let mut v = good.clone();
        v.extend_from_slice(&[0xee; 5]);
        variants.push(v);
        // 1: trailing whole word
        let mut v = good.clone();
        v.extend_from_slice(&[0u8; 32]);
        variants.push(v);
        // 2: non-canonical top offset (0x60, one junk word inserted)
        let mut v = good[..4 + 32].to_vec();
        v.extend_from_slice(&w(0x60));
        v.extend_from_slice(&[0xab; 32]);
        v.extend_from_slice(&good[4 + 64..]);
        variants.push(v);
        // 3: dirty target address high bits
        let mut v = good.clone();
        // layout: sel | keyId | off(0x40) | len(1) | off0(0x20) | target | off(0x40) | len(1) | off(0x20) | selector | off(0x40) | len(1) | recipient
        v[4 + 4 * 32 + 3] = 0x5a;
        variants.push(v);
        // 4: dirty selector low bytes
        let mut v = good.clone();
        v[4 + 8 * 32 + 31] = 0x01;
        variants.push(v);
        // 5: dirty recipient high bits
        let mut v = good.clone();
        v[4 + 11 * 32] = 0x01;
        variants.push(v);
        // 6: truncated (last recipient word cut)
        let v = good[..good.len() - 1].to_vec();
        variants.push(v);
        // 7: aliased scopes: two elements, both offsets point at the same tuple
        let mut v = good[..4 + 64].to_vec();
        v.extend_from_slice(&w(2));
        v.extend_from_slice(&w(0x40));
        v.extend_from_slice(&w(0x40));
        v.extend_from_slice(&good[4 + 4 * 32..]);
        variants.push(v);
        // 8: aliased recipients array (two rules sharing one recipients tail, different selectors)
        let two = set_calls(ak, vec![scope(usd, vec![rule(TRANSFER, &[r(1)]), rule(APPROVE, &[r(1)])])]).to_vec();
        variants.push(two.clone());
        // 9: keyId with dirty bits only
        let mut v = good.clone();
        v[4 + 1] = 0x01;
        variants.push(v);
        // 10: scopes length too large for the data
        let mut v = good.clone();
        v[4 + 2 * 32 + 31] = 0x09;
        variants.push(v);
        // 11: offset word with nonzero high bytes
        let mut v = good.clone();
        v[4 + 32 + 3] = 0x01;
        variants.push(v);
        // 12: removeAllowedCalls with trailing bytes and with dirty target
        let mut v = remove_calls(ak, usd).to_vec();
        v.push(0);
        variants.push(v);
        let mut v = remove_calls(ak, usd).to_vec();
        v[4 + 32 + 4] = 0x01;
        variants.push(v);
        // 14: authorizeKey with allowed calls and trailing bytes
        let mut v = authorize(key(96).address(), restrictions(false, vec![scope(usd, vec![rule(TRANSFER, &[r(1)])])])).to_vec();
        v.extend_from_slice(&[0u8; 3]);
        variants.push(v);
        // 15: authorizeKey with a dirty selector inside allowedCalls
        let mut v = authorize(key(97).address(), restrictions(false, vec![scope(usd, vec![rule(APPROVE, &[])])])).to_vec();
        let l = v.len();
        v[l - 32 - 32 + 4] = 0x01; // selector word is third from the end (selector | off | len=0)
        variants.push(v);
        // aliased CallScope / SelectorRule / recipients tails (tempo dispatch.rs regression):
        // the decoder memory limit stops it before T11, strict decoding rejects it after
        {
            let width = 500usize;
            let mut data = KC::setAllowedCallsCall::SELECTOR.to_vec();
            data.extend(w(0));
            data.extend(w(64));
            data.extend(w(width as u64));
            for _ in 0..width {
                data.extend(w((width * 32) as u64));
            }
            data.extend(w(1));
            data.extend(w(64));
            data.extend(w(width as u64));
            for _ in 0..width {
                data.extend(w((width * 32) as u64));
            }
            let mut sel = [0u8; 32];
            sel[..4].copy_from_slice(&[0xde, 0xad, 0xbe, 0xef]);
            data.extend(sel);
            data.extend(w(64));
            data.extend(w(width as u64));
            for i in 0..width {
                data.extend(w(i as u64 + 1));
            }
            variants.push(data);
        }
        // 16: exact good one last (succeeds everywhere)
        variants.push(good.clone());
        let mut txs = vec![];
        for v in variants {
            txs.push(kc(next(), v.into()));
            if txs.len() == 6 {
                env.full(std::mem::take(&mut txs), vec![], vec![]);
            }
        }
        if !txs.is_empty() {
            env.full(txs, vec![], vec![]);
        }
        finalize(&mut env);
        out.ok(&format!("scenario_zpc_scope_abi_{}", f.tag), &env, 0, Mode::Minimal);
    }
}


fn data_slot(s: U256) -> U256 {
    U256::from_be_bytes(keccak256(s.to_be_bytes::<32>()).0)
}

fn put_key(m: &mut std::collections::BTreeMap<U256, U256>, acct: Address, key_id: Address, expiry: u64, revoked: bool) {
    let s = key_id.mapping_slot(acct.mapping_slot(U256::ZERO));
    m.insert(s, (U256::from(expiry) << 8) | (U256::from(revoked as u8) << 80));
}

fn put_addr_set(m: &mut std::collections::BTreeMap<U256, U256>, base: U256, items: &[Address]) {
    m.insert(base, U256::from(items.len()));
    for (i, a) in items.iter().enumerate() {
        m.insert(data_slot(base) + U256::from(i), U256::from_be_slice(a.as_slice()));
        m.insert(a.mapping_slot(base + U256::ONE), U256::from(i + 1));
    }
}

/// KeyScope rows for (acct, key): None = unscoped, Some(scopes) = scoped.
fn put_scopes(
    m: &mut std::collections::BTreeMap<U256, U256>,
    acct: Address,
    key_id: Address,
    scopes: Option<&[(Address, Vec<([u8; 4], Vec<Address>)>)]>,
) {
    let mut buf = [0u8; 40];
    buf[..20].copy_from_slice(acct.as_slice());
    buf[20..].copy_from_slice(key_id.as_slice());
    let lk = keccak256(buf);
    let ks = lk.mapping_slot(U256::from(2));
    let Some(scopes) = scopes else { return };
    m.insert(ks, U256::ONE);
    let targets: Vec<Address> = scopes.iter().map(|s| s.0).collect();
    put_addr_set(m, ks + U256::ONE, &targets);
    for (t, rules) in scopes {
        let ts = t.mapping_slot(ks + U256::from(3));
        if rules.is_empty() {
            continue;
        }
        m.insert(ts, U256::from(rules.len()));
        for (i, (sel, recips)) in rules.iter().enumerate() {
            let slot = data_slot(ts) + U256::from(i / 8);
            let cur = m.get(&slot).copied().unwrap_or_default();
            m.insert(slot, cur | (U256::from(u32::from_be_bytes(*sel)) << (32 * (i % 8))));
            let fb = FixedBytes::<4>(*sel);
            m.insert(fb.mapping_slot(ts + U256::ONE), U256::from(i + 1));
            if !recips.is_empty() {
                put_addr_set(m, fb.mapping_slot(ts + U256::from(2)), recips);
            }
        }
    }
}
