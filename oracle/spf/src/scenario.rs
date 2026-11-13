//! node_* and scenario_*: executing batches built from the zone dev genesis, a fabricated Tempo
//! chain with real portal / TIP-403 state, and signed user transactions. Every batch is run
//! through zone_spf::prove_zone_batch; valid ones must print "ok".

use std::collections::BTreeMap;

use alloy_consensus::{SignableTransaction, TxEip1559, TxEip2930, TxLegacy};
use alloy_eips::eip2718::Encodable2718 as _;
use alloy_genesis::Genesis;
use alloy_primitives::{Address, B256, Bytes, TxKind, U256, address, keccak256};
use alloy_signer::SignerSync as _;
use alloy_signer_local::PrivateKeySigner;
use alloy_sol_types::{SolCall as _, SolValue as _};
use k256::elliptic_curve::sec1::ToEncodedPoint as _;
use reth_chainspec::EthChainSpec as _;
use tempo_contracts::precompiles::ITIP20;
use tempo_precompiles::{
    PATH_USD_ADDRESS, TIP403_REGISTRY_ADDRESS,
    storage::StorageKey as _,
    tip20::tip20_slots,
    tip403_registry::{ALLOW_ALL_POLICY_ID, tip403_registry_slots},
    zone_factory::portal,
};
use tempo_primitives::{
    TempoTxEnvelope,
    transaction::{
        Call, KeyAuthorization, SignedKeyAuthorization, TempoTransaction,
        tt_signature::{
            KeychainSignature, P256SignatureWithPreHash, PrimitiveSignature, TempoSignature, WebAuthnSignature,
            derive_p256_address, normalize_p256_s,
        },
    },
};
use tempo_zone_contracts::{DecryptionData, Deposit, DepositPayload, DepositType, EnabledToken, QueuedDeposit};
use zone_spf::{BatchWitness, SpfConfig};

use crate::{
    Fixtures,
    trie::{Account, State},
    world::{BlockSpec, Import, Mode, World, set},
};

pub const GENESIS_JSON: &str = include_str!("../data/zone-dev-genesis.json");
pub const DEV_KEY: B256 = alloy_primitives::b256!("ac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80");
pub const T0_BASE_FEE: u128 = 10_000_000_000;
pub const TIP20_TX_GAS: u64 = 500_000;

pub fn genesis() -> Genesis {
    serde_json::from_str(GENESIS_JSON).expect("genesis template")
}

pub fn dev() -> PrivateKeySigner {
    PrivateKeySigner::from_bytes(&DEV_KEY).unwrap()
}

/// Deterministic secp256k1 key number i (i >= 1).
pub fn key(i: u8) -> PrivateKeySigner {
    PrivateKeySigner::from_bytes(&B256::repeat_byte(i)).unwrap()
}

pub fn p256_key(i: u8) -> (p256::ecdsa::SigningKey, B256, B256, Address) {
    let sk = p256::ecdsa::SigningKey::from_bytes(&B256::repeat_byte(i).0.into()).unwrap();
    let point = sk.verifying_key().to_encoded_point(false);
    let x = B256::from_slice(point.x().unwrap());
    let y = B256::from_slice(point.y().unwrap());
    let addr = derive_p256_address(&x, &y);
    (sk, x, y, addr)
}

fn balance_slot(holder: Address) -> U256 {
    holder.mapping_slot(tip20_slots::BALANCES)
}

/// Set a TIP-20 balance directly in a genesis allocation (the token's total supply is left alone).
pub fn fund_genesis(genesis: &mut Genesis, token: Address, holder: Address, amount: U256) {
    genesis
        .alloc
        .get_mut(&token)
        .expect("token account")
        .storage
        .get_or_insert_default()
        .insert(B256::from(balance_slot(holder)), B256::from(amount));
}

pub fn fund(state: &mut State, token: Address, holder: Address, amount: U256) {
    set(&mut state.entry(token).or_default().storage, balance_slot(holder), amount);
}

// ---- transactions -------------------------------------------------------------------------

pub fn legacy(signer: &PrivateKeySigner, chain_id: u64, nonce: u64, to: TxKind, input: Bytes, gas: u64) -> Bytes {
    let tx = TxLegacy { chain_id: Some(chain_id), nonce, gas_price: T0_BASE_FEE, gas_limit: gas, to, value: U256::ZERO, input };
    let sig = signer.sign_hash_sync(&tx.signature_hash()).unwrap();
    TempoTxEnvelope::Legacy(tx.into_signed(sig)).encoded_2718().into()
}

pub fn eip1559(signer: &PrivateKeySigner, chain_id: u64, nonce: u64, to: TxKind, input: Bytes, gas: u64) -> Bytes {
    let tx = TxEip1559 {
        chain_id,
        nonce,
        gas_limit: gas,
        max_fee_per_gas: T0_BASE_FEE * 2,
        max_priority_fee_per_gas: 1,
        to,
        value: U256::ZERO,
        access_list: Default::default(),
        input,
    };
    let sig = signer.sign_hash_sync(&tx.signature_hash()).unwrap();
    TempoTxEnvelope::Eip1559(tx.into_signed(sig)).encoded_2718().into()
}

pub fn eip2930(signer: &PrivateKeySigner, chain_id: u64, nonce: u64, to: TxKind, input: Bytes, gas: u64) -> Bytes {
    let tx = TxEip2930 {
        chain_id,
        nonce,
        gas_price: T0_BASE_FEE,
        gas_limit: gas,
        to,
        value: U256::ZERO,
        access_list: alloy_eips::eip2930::AccessList(vec![alloy_eips::eip2930::AccessListItem {
            address: PATH_USD_ADDRESS,
            storage_keys: vec![B256::ZERO],
        }]),
        input,
    };
    let sig = signer.sign_hash_sync(&tx.signature_hash()).unwrap();
    TempoTxEnvelope::Eip2930(tx.into_signed(sig)).encoded_2718().into()
}

pub fn transfer_input(to: Address, amount: u64) -> Bytes {
    ITIP20::transferCall { to, amount: U256::from(amount) }.abi_encode().into()
}

pub fn approve_input(spender: Address, amount: u64) -> Bytes {
    ITIP20::approveCall { spender, amount: U256::from(amount) }.abi_encode().into()
}

pub fn call(to: Address, input: Bytes) -> Call {
    Call { to: TxKind::Call(to), value: U256::ZERO, input }
}

pub fn aa_tx(chain_id: u64, nonce: u64, calls: Vec<Call>) -> TempoTransaction {
    TempoTransaction {
        chain_id,
        fee_token: Some(PATH_USD_ADDRESS),
        max_priority_fee_per_gas: T0_BASE_FEE,
        max_fee_per_gas: T0_BASE_FEE,
        gas_limit: 2_000_000,
        calls,
        access_list: Default::default(),
        nonce_key: U256::ZERO,
        nonce,
        fee_payer_signature: None,
        valid_before: None,
        valid_after: None,
        key_authorization: None,
        tempo_authorization_list: vec![],
    }
}

pub fn aa_bytes(tx: TempoTransaction, sig: TempoSignature) -> Bytes {
    let envelope: TempoTxEnvelope = tx.into_signed(sig).into();
    envelope.encoded_2718().into()
}

pub fn sign_secp(tx: &TempoTransaction, signer: &PrivateKeySigner) -> TempoSignature {
    signer.sign_hash_sync(&tx.signature_hash()).unwrap().into()
}

pub fn p256_primitive(hash: B256, sk: &p256::ecdsa::SigningKey, x: B256, y: B256) -> PrimitiveSignature {
    use p256::ecdsa::signature::hazmat::PrehashSigner as _;
    use sha2::{Digest as _, Sha256};
    let pre = Sha256::digest(hash);
    let sig: p256::ecdsa::Signature = sk.sign_prehash(&pre).unwrap();
    let b = sig.to_bytes();
    PrimitiveSignature::P256(P256SignatureWithPreHash {
        r: B256::from_slice(&b[..32]),
        s: normalize_p256_s(&b[32..64]).unwrap(),
        pub_key_x: x,
        pub_key_y: y,
        pre_hash: true,
    })
}

pub fn webauthn_primitive(hash: B256, sk: &p256::ecdsa::SigningKey, x: B256, y: B256) -> PrimitiveSignature {
    use base64::{Engine as _, engine::general_purpose::URL_SAFE_NO_PAD};
    use p256::ecdsa::signature::hazmat::PrehashSigner as _;
    use sha2::{Digest as _, Sha256};
    let mut authenticator_data = vec![0u8; 37];
    authenticator_data[0..32].copy_from_slice(&[0xAA; 32]);
    authenticator_data[32] = 0x01;
    let challenge = URL_SAFE_NO_PAD.encode(hash.as_slice());
    let client = format!(
        r#"{{"type":"webauthn.get","challenge":"{challenge}","origin":"https://zone.tempo.xyz","crossOrigin":false}}"#
    );
    let client_hash = Sha256::digest(client.as_bytes());
    let mut h = Sha256::new();
    h.update(&authenticator_data);
    h.update(client_hash);
    let msg = h.finalize();
    let sig: p256::ecdsa::Signature = sk.sign_prehash(&msg).unwrap();
    let b = sig.to_bytes();
    let mut data = authenticator_data;
    data.extend_from_slice(client.as_bytes());
    PrimitiveSignature::WebAuthn(WebAuthnSignature {
        r: B256::from_slice(&b[..32]),
        s: normalize_p256_s(&b[32..64]).unwrap(),
        pub_key_x: x,
        pub_key_y: y,
        webauthn_data: data.into(),
    })
}

pub fn key_authorization(root: &PrivateKeySigner, chain_id: u64, mock: &TempoSignature, key_id: Address) -> SignedKeyAuthorization {
    let auth = KeyAuthorization::unrestricted(chain_id, mock.signature_type(), key_id);
    let sig = root.sign_hash_sync(&auth.signature_hash()).unwrap();
    auth.into_signed(PrimitiveSignature::Secp256k1(sig))
}

pub fn keychain(root: Address, inner: PrimitiveSignature) -> TempoSignature {
    TempoSignature::Keychain(KeychainSignature::new(root, inner))
}

// ---- simple contracts --------------------------------------------------------------------

/// Init code that deploys runtime.
pub fn deploy_code(runtime: &[u8]) -> Bytes {
    let n = runtime.len();
    assert!(n < 256);
    // PUSH1 n PUSH1 12 PUSH1 0 CODECOPY PUSH1 n PUSH1 0 RETURN
    let mut init = vec![0x60, n as u8, 0x60, 12, 0x60, 0x00, 0x39, 0x60, n as u8, 0x60, 0x00, 0xf3];
    init.extend_from_slice(runtime);
    init.into()
}

/// Runtime: counter at slot 0 += 1, store calldata word 0 at slot 1, emit LOG1(topic = new
/// counter) with calldata as data; reverts when the first calldata byte is 0xff.
pub fn counter_runtime() -> Vec<u8> {
    vec![
        0x60, 0x00, 0x35, 0x60, 0xf8, 0x1c, 0x60, 0xff, 0x14, 0x60, 0x2a, 0x57, // if byte0 == 0xff jump revert
        0x60, 0x00, 0x54, 0x60, 0x01, 0x01, 0x80, 0x60, 0x00, 0x55, // counter+1 -> slot0 (dup kept)
        0x60, 0x00, 0x35, 0x60, 0x01, 0x55, // calldata[0] -> slot1
        0x36, 0x60, 0x00, 0x60, 0x00, 0x37, // calldatacopy(0,0,size)
        0x36, 0x60, 0x00, 0xa1, // log1(0, size, counter)
        0x00, 0x00, 0x00, 0x00, 0x00, 0x00, // stop + padding
        0x5b, 0x60, 0x00, 0x60, 0x00, 0xfd, // 0x2a: revert(0,0)
    ]
}

// ---- Tempo (L1) state ---------------------------------------------------------------------

pub fn sequencer_key() -> k256::SecretKey {
    k256::SecretKey::from_slice(&[0x01; 32]).unwrap()
}

pub const SEQUENCER: Address = address!("0x5e9000000000000000000000000000000000000a");

fn packed_policy(policy_id: u64) -> U256 {
    U256::from(policy_id) | (U256::ONE << 64)
}

/// The Tempo state the zone reads at every anchor: portal roles, encryption key, token configs,
/// gas rate and TIP-403 policies (mirrors crates/node/tests/it/utils.rs seed_l1_cache).
pub fn seed_l1(state: &mut State, portal_addr: Address) {
    let p = &mut state.entry(portal_addr).or_default().storage;
    set(p, SEQUENCER.mapping_slot(portal::slots::ROLE), U256::from(1u8));
    let key = sequencer_key();
    let point = key.public_key().as_affine().to_encoded_point(true);
    let x = U256::from_be_slice(point.x().unwrap());
    let parity = point.as_bytes()[0];
    set(p, portal::slots::ENCRYPTION_KEYS, U256::from(1));
    let base = U256::from_be_bytes(keccak256(B256::from(portal::slots::ENCRYPTION_KEYS)).0);
    set(p, base, x);
    set(p, base + U256::ONE, U256::from(parity));
    set(p, portal::slots::MAX_TEMPO_GAS_RATE, U256::from(1_000_000_000_000_000_000u128));
    set(p, PATH_USD_ADDRESS.mapping_slot(portal::slots::TOKEN_CONFIGS), U256::from(0x0101));
    let r = &mut state.entry(TIP403_REGISTRY_ADDRESS).or_default().storage;
    for token in [Address::ZERO, PATH_USD_ADDRESS] {
        set(r, token.mapping_slot(tip403_registry_slots::TOKEN_TRANSFER_POLICIES), packed_policy(ALLOW_ALL_POLICY_ID));
    }
}

pub fn set_token_policy(state: &mut State, token: Address, policy_id: u64) {
    let r = &mut state.entry(TIP403_REGISTRY_ADDRESS).or_default().storage;
    set(r, token.mapping_slot(tip403_registry_slots::TOKEN_TRANSFER_POLICIES), packed_policy(policy_id));
}

/// An encrypted deposit to the sequencer key, with its sequencer-side decryption data.
pub fn encrypted_deposit(
    portal_addr: Address,
    token: Address,
    sender: Address,
    to: Address,
    amount: u128,
    memo: B256,
    eph_seed: u8,
    corrupt_ciphertext: bool,
) -> (Deposit, DecryptionData) {
    use k256::{ProjectivePoint, Scalar};
    use zone_precompiles::ecies::{build_plaintext, compressed_x_and_parity, encrypt_plaintext, hkdf_info, hkdf_sha256};
    let seq = sequencer_key();
    let eph = k256::SecretKey::from_slice(&[eph_seed; 32]).unwrap();
    let eph_scalar: Scalar = *eph.to_nonzero_scalar();
    let eph_pub = k256::AffinePoint::from(ProjectivePoint::GENERATOR * eph_scalar);
    let (eph_x, eph_parity) = compressed_x_and_parity(&eph_pub);
    let shared = k256::AffinePoint::from(ProjectivePoint::from(*seq.public_key().as_affine()) * eph_scalar);
    let (shared_x, _) = compressed_x_and_parity(&shared);
    let key_index = U256::ZERO;
    let info = hkdf_info(&portal_addr, &key_index, &eph_x, &sender);
    let aes = hkdf_sha256(&shared_x, b"ecies-aes-key", &info);
    let (mut ct, nonce, tag) = encrypt_plaintext(&aes, &build_plaintext(&to, &memo));
    if corrupt_ciphertext {
        ct[0] ^= 0x55;
    }
    let deposit = Deposit {
        token,
        sender,
        amount,
        tempoRefundRecipient: sender,
        keyIndex: key_index,
        encrypted: DepositPayload {
            ephemeralPubkeyX: eph_x,
            ephemeralPubkeyYParity: eph_parity,
            ciphertext: ct.into(),
            nonce: nonce.into(),
            tag: tag.into(),
        },
    };
    let proof = zone_precompiles::ecies::compute_ecdh_proof(&seq, &eph_x, eph_parity).unwrap();
    let decryption = DecryptionData {
        sharedSecret: proof.shared_secret,
        sharedSecretYParity: proof.shared_secret_y_parity,
        cpProof: proof.cp_proof,
    };
    (deposit, decryption)
}

pub fn queued(deposit: &Deposit) -> QueuedDeposit {
    QueuedDeposit { depositType: DepositType::Deposit, depositData: deposit.abi_encode().into(), rejected: false }
}

pub fn deposit_hash(deposit: &Deposit, tail: B256) -> B256 {
    keccak256((DepositType::Deposit, deposit.clone(), tail).abi_encode_params())
}

/// A scenario under construction: a World plus the portal queue/token state it has published.
pub struct Env {
    pub w: World,
    pub chain_id: u64,
    pub portal: Address,
    pub blocks: Vec<BlockSpec>,
    pub ts: u64,
    deposit_tail: B256,
    token_hash: B256,
    enabled: Vec<Address>,
    pub l1_edit: Option<Box<dyn Fn(&mut State)>>,
}

impl Env {
    pub fn new(mut w: World, seeded: bool, start_ts: u64) -> Self {
        let chain_id = w.config.chain_spec().chain_id();
        let portal = w.config.portal();
        if seeded {
            seed_l1(&mut w.l1_base, portal);
        }
        Self {
            w,
            chain_id,
            portal,
            blocks: vec![],
            ts: start_ts,
            deposit_tail: B256::ZERO,
            token_hash: B256::ZERO,
            enabled: vec![],
            l1_edit: None,
        }
    }

    fn push_l1(&mut self, ts: u64, deposits: &[Deposit], tokens: &[EnabledToken], edit: Option<&dyn Fn(&mut State)>) -> u64 {
        for d in deposits {
            self.deposit_tail = deposit_hash(d, self.deposit_tail);
        }
        for t in tokens {
            self.token_hash = t.hash_with_previous(self.token_hash);
            self.enabled.push(t.token);
        }
        let (portal_addr, tail, th, enabled) = (self.portal, self.deposit_tail, self.token_hash, self.enabled.clone());
        let seeded = !self.w.l1_base.is_empty();
        self.w.l1.push(ts, &self.w.l1_base.clone(), |s| {
            if seeded {
                let p = &mut s.entry(portal_addr).or_default().storage;
                set(p, portal::slots::CURRENT_DEPOSIT_QUEUE_HASH, U256::from_be_bytes(tail.0));
                set(p, portal::slots::TOKEN_ENABLEMENT_HASH, U256::from_be_bytes(th.0));
                set(p, portal::slots::ENABLED_TOKENS, U256::from(enabled.len()));
                let base = U256::from_be_bytes(keccak256(B256::from(portal::slots::ENABLED_TOKENS)).0);
                for (i, t) in enabled.iter().enumerate() {
                    set(p, base + U256::from(i), U256::from_be_slice(t.as_slice()));
                    set(p, t.mapping_slot(portal::slots::TOKEN_CONFIGS), U256::from(0x0101));
                }
                for t in &enabled {
                    set_token_policy(s, *t, ALLOW_ALL_POLICY_ID);
                }
            }
            if let Some(edit) = edit {
                edit(s);
            }
        })
    }

    /// Next zone block importing one new Tempo block (full import).
    pub fn full(&mut self, txs: Vec<Bytes>, deposits: Vec<(Deposit, DecryptionData)>, tokens: Vec<EnabledToken>) -> &mut BlockSpec {
        self.full_with(txs, deposits, tokens, None)
    }

    pub fn full_with(
        &mut self,
        txs: Vec<Bytes>,
        deposits: Vec<(Deposit, DecryptionData)>,
        tokens: Vec<EnabledToken>,
        edit: Option<&dyn Fn(&mut State)>,
    ) -> &mut BlockSpec {
        self.ts += 2;
        let ds: Vec<Deposit> = deposits.iter().map(|(d, _)| d.clone()).collect();
        let n = self.push_l1(self.ts - 1, &ds, &tokens, edit);
        let import = Import::Full {
            l1: n,
            deposits: ds.iter().map(queued).collect(),
            decryptions: deposits.into_iter().map(|(_, d)| d).collect(),
            tokens,
        };
        self.blocks.push(BlockSpec::new(self.ts, import).txs(txs));
        self.blocks.last_mut().unwrap()
    }

    /// Next zone block importing k new Tempo headers without operational inputs.
    pub fn checkpoint(&mut self, k: u64) -> &mut BlockSpec {
        self.ts += 2;
        let numbers = (0..k).map(|_| self.push_l1(self.ts - 1, &[], &[], None)).collect();
        self.blocks.push(BlockSpec::new(self.ts, Import::Checkpoint { l1: numbers }));
        self.blocks.last_mut().unwrap()
    }

    /// Extra Tempo blocks past the batch's final checkpoint, for ancestry anchoring.
    pub fn extend_l1(&mut self, k: u64) {
        for _ in 0..k {
            self.push_l1(self.ts, &[], &[], None);
        }
    }

    pub fn build(&self, anchor_extra: u64, mode: Mode) -> (SpfConfig, BatchWitness, String) {
        let built = self.w.build(&self.blocks, anchor_extra, mode);
        let line = crate::expected::line(&built.result);
        (self.w.config.clone(), built.witness, line)
    }
}

/// Default world: zone dev genesis under parent 1337, zone 1, with funded accounts.
pub fn dev_world(extra: impl FnOnce(&mut Genesis)) -> World {
    let mut g = genesis();
    let big = U256::from(10u64).pow(U256::from(24));
    for a in funded_accounts() {
        fund_genesis(&mut g, PATH_USD_ADDRESS, a, big);
    }
    // Keep totalSupply consistent with the funded balances (burns on withdrawal check it).
    let storage = g.alloc.get_mut(&PATH_USD_ADDRESS).unwrap().storage.get_or_insert_default();
    let key = B256::from(tip20_slots::TOTAL_SUPPLY);
    let supply = U256::from_be_bytes(storage.get(&key).copied().unwrap_or_default().0);
    storage.insert(key, B256::from(supply + big * U256::from(funded_accounts().len())));
    extra(&mut g);
    World::from_genesis(&g, 1337, 1)
}

pub fn funded_accounts() -> Vec<Address> {
    let mut v = vec![dev().address(), key(2).address(), key(3).address(), key(4).address()];
    v.push(p256_key(5).3);
    v.push(p256_key(6).3);
    v
}

pub fn token(i: u8) -> EnabledToken {
    let mut a = [0u8; 20];
    a[0] = 0x20;
    a[1] = 0xc0;
    a[19] = i;
    EnabledToken {
        token: Address::from(a),
        name: format!("Zone Token {i}"),
        symbol: format!("ZT{i}"),
        currency: "USD".into(),
    }
}

pub struct Out<'a> {
    pub fx: &'a mut Fixtures,
    pub valid: BTreeMap<String, (SpfConfig, BatchWitness)>,
    pub failures: Vec<String>,
}

impl Out<'_> {
    /// Record a scenario that must succeed.
    pub fn ok(&mut self, name: &str, env: &Env, anchor_extra: u64, mode: Mode) {
        let (config, witness, line) = env.build(anchor_extra, mode);
        eprintln!("{name}: {line}");
        let reencoded: tempo_primitives::TempoHeader = alloy_rlp::decode_exact(alloy_rlp::encode(&witness.parent_header)).unwrap();
        assert_eq!(reencoded, witness.parent_header, "{name}: parent header does not round-trip");
        if !line.starts_with("ok ") {
            eprintln!("FAIL {name} must succeed, got {line}");
            self.failures.push(name.to_owned());
            return;
        }
        self.fx.push(name, crate::spfw::encode(&config, &witness), line);
        self.valid.insert(name.to_owned(), (config, witness));
    }
    /// Record a scenario whose result is whatever the SPF says (an error is expected).
    pub fn any(&mut self, name: &str, env: &Env, anchor_extra: u64, mode: Mode) -> String {
        let (config, witness, line) = env.build(anchor_extra, mode);
        eprintln!("{name}: {line}");
        self.fx.push(name, crate::spfw::encode(&config, &witness), line.clone());
        line
    }
}

pub fn generate(fx: &mut Fixtures, only: &Option<String>) {
    let mut out = Out { fx, valid: BTreeMap::new(), failures: vec![] };
    if crate::scenarios_zpc::all(&mut out) { out.fx.failures.extend(out.failures.drain(..)); return; }
    crate::scenarios::node(&mut out);
    crate::scenarios::all(&mut out);
    crate::scenarios::privacy(&mut out);
    crate::scenarios_zevm::all(&mut out);
    if only.as_deref().is_none_or(|o| o.starts_with("mut")) {
        crate::mutate::mutations(&mut out);
    }
    out.fx.failures.extend(out.failures.drain(..));
}

pub fn _unused(_: Account) {}


/// An x coordinate with no secp256k1 point (deterministic search).
pub fn x_not_on_curve() -> B256 {
    use k256::elliptic_curve::sec1::FromEncodedPoint as _;
    for i in 1u64.. {
        let x = B256::from(U256::from(i));
        let mut enc = [0u8; 33];
        enc[0] = 0x02;
        enc[1..].copy_from_slice(x.as_slice());
        let point = k256::EncodedPoint::from_bytes(enc).unwrap();
        if bool::from(k256::AffinePoint::from_encoded_point(&point).is_none()) {
            return x;
        }
    }
    unreachable!()
}

/// A correctly encrypted deposit with a valid proof whose plaintext has len bytes (64 is valid).
pub fn deposit_with_plaintext_len(
    portal_addr: Address,
    token: Address,
    sender: Address,
    to: Address,
    amount: u128,
    eph_seed: u8,
    len: usize,
) -> (Deposit, DecryptionData) {
    use k256::{ProjectivePoint, Scalar};
    use zone_precompiles::ecies::{build_plaintext, compressed_x_and_parity, encrypt_plaintext, hkdf_info, hkdf_sha256};
    let (mut deposit, decryption) = encrypted_deposit(portal_addr, token, sender, to, amount, B256::ZERO, eph_seed, false);
    let seq = sequencer_key();
    let eph = k256::SecretKey::from_slice(&[eph_seed; 32]).unwrap();
    let eph_scalar: Scalar = *eph.to_nonzero_scalar();
    let shared = k256::AffinePoint::from(ProjectivePoint::from(*seq.public_key().as_affine()) * eph_scalar);
    let (shared_x, _) = compressed_x_and_parity(&shared);
    let info = hkdf_info(&portal_addr, &deposit.keyIndex, &deposit.encrypted.ephemeralPubkeyX, &sender);
    let aes = hkdf_sha256(&shared_x, b"ecies-aes-key", &info);
    let mut plaintext = build_plaintext(&to, &B256::ZERO).to_vec();
    plaintext.resize(len, 0x5a);
    let (ct, nonce, tag) = encrypt_plaintext(&aes, &plaintext);
    deposit.encrypted.ciphertext = ct.into();
    deposit.encrypted.nonce = nonce.into();
    deposit.encrypted.tag = tag.into();
    (deposit, decryption)
}

