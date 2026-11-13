//! The scenario corpus.

use alloy_genesis::Genesis;
use alloy_primitives::{Address, B256, Bytes, TxKind, U256, address};
use reth_trie_common::EMPTY_ROOT_HASH;
use tempo_precompiles::{
    PATH_USD_ADDRESS, TIP403_REGISTRY_ADDRESS, storage::StorageKey as _,
    tip403_registry::{ALLOW_ALL_POLICY_ID, tip403_registry_slots},
};

use alloy_signer::SignerSync as _;
use alloy_sol_types::SolCall as _;
use tempo_primitives::transaction::tt_signature::{PrimitiveSignature, TempoSignature};

use crate::{
    scenario::*,
    trie::State,
    world::{Mode, World, set},
};

fn funded_zone_genesis() -> Genesis {
    let mut g = genesis();
    fund_genesis(&mut g, PATH_USD_ADDRESS, dev().address(), U256::from(1_000_000_000_u64));
    g
}

/// Replicas of crates/node/tests/it/spf.rs. The node harness takes its block timestamps from the
/// wall clock and runs without the canonical portal, so the batches are rebuilt here with the
/// same genesis, Tempo headers and transactions and fixed timestamps.
pub fn node(out: &mut Out<'_>) {
    // spf_batch_execute: two blocks, one legacy transfer each, full genesis witness.
    let w = World::from_genesis(&funded_zone_genesis(), 1337, 1);
    let mut env = Env::new(w, false, 1_000_100);
    let id = env.chain_id;
    let tx1 = legacy(&dev(), id, 0, TxKind::Call(address!("000000000000000000000000000000000000b001")), Bytes::new(), TIP20_TX_GAS);
    let tx2 = legacy(&dev(), id, 1, TxKind::Call(address!("000000000000000000000000000000000000b002")), Bytes::new(), TIP20_TX_GAS);
    env.full(vec![tx1], vec![], vec![]);
    env.full(vec![tx2], vec![], vec![]).finalize = Some(U256::ZERO);
    out.ok("node_spf_batch_execute", &env, 0, Mode::Full);

    // spf_builder_equivalence: one block, one transfer, Tempo header millis 321.
    let w = World::from_genesis(&funded_zone_genesis(), 1337, 1);
    let mut env = Env::new(w, false, 1_000_100);
    let tx = legacy(&dev(), env.chain_id, 0, TxKind::Call(address!("000000000000000000000000000000000000b0b0")), Bytes::new(), TIP20_TX_GAS);
    env.full(vec![tx], vec![], vec![]).finalize = Some(U256::ZERO);
    env.w.l1.blocks[0].millis = 321;
    out.ok("node_spf_builder_equivalence", &env, 0, Mode::Full);

    // spf_replays_migrated_policy_transaction_with_parent_forks: legacy pathUSD slot 7 removed,
    // policy read from the parent Tempo registry; production-style partial witness.
    let mut g = funded_zone_genesis();
    g.alloc.get_mut(&PATH_USD_ADDRESS).unwrap().storage.as_mut().unwrap().remove(&B256::with_last_byte(7));
    let mut w = World::from_genesis(&g, 1337, 1);
    let mut s = State::new();
    set(
        &mut s.entry(TIP403_REGISTRY_ADDRESS).or_default().storage,
        PATH_USD_ADDRESS.mapping_slot(tip403_registry_slots::TOKEN_TRANSFER_POLICIES),
        U256::from(ALLOW_ALL_POLICY_ID) | (U256::ONE << 64),
    );
    w.l1_base = s;
    let mut env = Env::new(w, false, 1_000_100);
    let tx = legacy(&dev(), env.chain_id, 0, TxKind::Call(address!("000000000000000000000000000000000000b0b0")), Bytes::new(), TIP20_TX_GAS);
    env.full(vec![tx], vec![], vec![]).finalize = Some(U256::ZERO);
    env.w.l1.blocks[0].millis = 321;
    out.ok("node_spf_replays_migrated_policy_transaction_with_parent_forks", &env, 0, Mode::Minimal);
    let _ = EMPTY_ROOT_HASH;
}


const T: u64 = 1_700_000_000;

fn pay(signer: &alloy_signer_local::PrivateKeySigner, id: u64, nonce: u64, to: Address, amount: u64) -> Bytes {
    legacy(signer, id, nonce, TxKind::Call(PATH_USD_ADDRESS), transfer_input(to, amount), TIP20_TX_GAS)
}

fn finalize_last(env: &mut Env, count: u64) {
    env.blocks.last_mut().unwrap().finalize = Some(U256::from(count));
}

fn outbox_request(token: Address, to: Address, amount: u128, reveal: Bytes) -> Bytes {
    tempo_zone_contracts::IZoneOutbox::requestWithdrawalCall {
        token,
        to,
        amount,
        memo: B256::repeat_byte(0x4d),
        gasLimit: 0,
        zoneFallbackRecipient: to,
        data: Bytes::new(),
        revealTo: reveal,
    }
    .abi_encode()
    .into()
}

fn reveal_key() -> Bytes {
    use k256::elliptic_curve::sec1::ToEncodedPoint as _;
    let k = k256::SecretKey::from_slice(&[0x07; 32]).unwrap();
    Bytes::copy_from_slice(k.public_key().as_affine().to_encoded_point(true).as_bytes())
}

pub fn all(out: &mut Out<'_>) {
    let d = dev();
    let da = d.address();
    let r9 = key(9).address();

    // Empty single block.
    let mut env = Env::new(dev_world(|_| {}), true, T);
    env.full(vec![], vec![], vec![]);
    finalize_last(&mut env, 0);
    out.ok("scenario_empty_single_block", &env, 0, Mode::Minimal);

    // Three empty full blocks.
    let mut env = Env::new(dev_world(|_| {}), true, T);
    for _ in 0..3 {
        env.full(vec![], vec![], vec![]);
    }
    finalize_last(&mut env, 0);
    out.ok("scenario_empty_three_blocks", &env, 0, Mode::Minimal);

    // Same, full witness (every trie node).
    out.ok("scenario_empty_three_blocks_full_witness", &env, 0, Mode::Full);

    // Checkpoint-only imports of 1 and 3 headers, then a full block.
    let mut env = Env::new(dev_world(|_| {}), true, T);
    env.checkpoint(1);
    env.checkpoint(3);
    env.full(vec![], vec![], vec![]);
    finalize_last(&mut env, 0);
    out.ok("scenario_checkpoint_only_imports", &env, 0, Mode::Minimal);

    // TIP-20 transfers in each tx type.
    let mut env = Env::new(dev_world(|_| {}), true, T);
    let id = env.chain_id;
    let txs = (0..3).map(|n| pay(&d, id, n, r9, 1000 + n)).collect();
    env.full(txs, vec![], vec![]);
    finalize_last(&mut env, 0);
    out.ok("scenario_tip20_transfers_legacy", &env, 0, Mode::Minimal);

    let mut env = Env::new(dev_world(|_| {}), true, T);
    let tx = eip1559(&d, id, 0, TxKind::Call(PATH_USD_ADDRESS), transfer_input(r9, 5), TIP20_TX_GAS);
    env.full(vec![tx], vec![], vec![]);
    finalize_last(&mut env, 0);
    out.ok("scenario_tip20_transfer_eip1559", &env, 0, Mode::Minimal);

    let mut env = Env::new(dev_world(|_| {}), true, T);
    let tx = eip2930(&d, id, 0, TxKind::Call(PATH_USD_ADDRESS), transfer_input(r9, 5), TIP20_TX_GAS);
    env.full(vec![tx], vec![], vec![]);
    finalize_last(&mut env, 0);
    out.ok("scenario_tip20_transfer_eip2930", &env, 0, Mode::Minimal);

    // Many transfers from several senders in one block.
    let mut env = Env::new(dev_world(|_| {}), true, T);
    let mut txs = vec![];
    for n in 0..8u64 {
        txs.push(pay(&d, id, n, key(10 + n as u8).address(), 7 * (n + 1)));
        txs.push(pay(&key(2), id, n, key(30 + n as u8).address(), 11 * (n + 1)));
    }
    env.full(txs, vec![], vec![]);
    finalize_last(&mut env, 0);
    out.ok("scenario_many_transfers_one_block", &env, 0, Mode::Minimal);

    // Multi-block batch with mixed transaction types and state carried between blocks.
    let mut env = Env::new(dev_world(|_| {}), true, T);
    env.full(vec![pay(&d, id, 0, key(2).address(), 100)], vec![], vec![]);
    env.full(vec![eip1559(&key(2), id, 0, TxKind::Call(PATH_USD_ADDRESS), transfer_input(r9, 50), TIP20_TX_GAS)], vec![], vec![]);
    env.checkpoint(2);
    let aa = aa_tx(id, 1, vec![call(PATH_USD_ADDRESS, transfer_input(r9, 1))]);
    let sig = sign_secp(&aa, &d);
    env.full(vec![eip2930(&key(3), id, 0, TxKind::Call(PATH_USD_ADDRESS), transfer_input(da, 3), TIP20_TX_GAS), aa_bytes(aa, sig)], vec![], vec![]);
    finalize_last(&mut env, 0);
    out.ok("scenario_mixed_types_multi_block", &env, 0, Mode::Minimal);

    // Tempo AA transactions.
    let mut env = Env::new(dev_world(|_| {}), true, T);
    let aa = aa_tx(id, 0, vec![call(PATH_USD_ADDRESS, transfer_input(r9, 10))]);
    let sig = sign_secp(&aa, &d);
    env.full(vec![aa_bytes(aa, sig)], vec![], vec![]);
    finalize_last(&mut env, 0);
    out.ok("scenario_aa_secp256k1", &env, 0, Mode::Minimal);

    let mut env = Env::new(dev_world(|_| {}), true, T);
    let calls = (0..4).map(|i| call(PATH_USD_ADDRESS, transfer_input(key(40 + i).address(), 10 + i as u64))).collect();
    let aa = aa_tx(id, 0, calls);
    let sig = sign_secp(&aa, &d);
    env.full(vec![aa_bytes(aa, sig)], vec![], vec![]);
    finalize_last(&mut env, 0);
    out.ok("scenario_aa_secp256k1_batched_calls", &env, 0, Mode::Minimal);

    let (sk5, x5, y5, a5) = p256_key(5);
    let mut env = Env::new(dev_world(|_| {}), true, T);
    let aa = aa_tx(id, 0, vec![call(PATH_USD_ADDRESS, transfer_input(r9, 12))]);
    let sig = TempoSignature::Primitive(p256_primitive(aa.signature_hash(), &sk5, x5, y5));
    env.full(vec![aa_bytes(aa, sig)], vec![], vec![]);
    finalize_last(&mut env, 0);
    out.ok("scenario_aa_p256", &env, 0, Mode::Minimal);

    let (sk6, x6, y6, a6) = p256_key(6);
    let mut env = Env::new(dev_world(|_| {}), true, T);
    let aa = aa_tx(id, 0, vec![call(PATH_USD_ADDRESS, transfer_input(r9, 13))]);
    let sig = TempoSignature::Primitive(webauthn_primitive(aa.signature_hash(), &sk6, x6, y6));
    env.full(vec![aa_bytes(aa, sig)], vec![], vec![]);
    finalize_last(&mut env, 0);
    out.ok("scenario_aa_webauthn", &env, 0, Mode::Minimal);

    // p256 and webauthn accounts sending in consecutive blocks.
    let mut env = Env::new(dev_world(|_| {}), true, T);
    for n in 0..2u64 {
        let aa = aa_tx(id, n, vec![call(PATH_USD_ADDRESS, transfer_input(a6, 3))]);
        let sig = TempoSignature::Primitive(p256_primitive(aa.signature_hash(), &sk5, x5, y5));
        let aa2 = aa_tx(id, n, vec![call(PATH_USD_ADDRESS, transfer_input(a5, 4))]);
        let sig2 = TempoSignature::Primitive(webauthn_primitive(aa2.signature_hash(), &sk6, x6, y6));
        env.full(vec![aa_bytes(aa, sig), aa_bytes(aa2, sig2)], vec![], vec![]);
    }
    finalize_last(&mut env, 0);
    out.ok("scenario_aa_p256_webauthn_two_blocks", &env, 0, Mode::Minimal);

    // Access keys (account keychain): authorize in one tx, then sign with the access key.
    for (name, kind) in [("scenario_access_key_secp256k1", 0u8), ("scenario_access_key_p256", 1), ("scenario_access_key_webauthn", 2)] {
        let mut env = Env::new(dev_world(|_| {}), true, T);
        let ak = key(50 + kind);
        let (psk, px, py, paddr) = p256_key(60 + kind);
        let (mock, key_id) = match kind {
            0 => (TempoSignature::Primitive(PrimitiveSignature::Secp256k1(alloy_primitives::Signature::test_signature())), ak.address()),
            1 => (
                TempoSignature::Primitive(PrimitiveSignature::P256(
                    tempo_primitives::transaction::tt_signature::P256SignatureWithPreHash {
                        r: B256::ZERO,
                        s: B256::ZERO,
                        pub_key_x: px,
                        pub_key_y: py,
                        pre_hash: false,
                    },
                )),
                paddr,
            ),
            _ => (
                TempoSignature::Primitive(PrimitiveSignature::WebAuthn(
                    tempo_primitives::transaction::tt_signature::WebAuthnSignature {
                        r: B256::ZERO,
                        s: B256::ZERO,
                        pub_key_x: px,
                        pub_key_y: py,
                        webauthn_data: Bytes::new(),
                    },
                )),
                paddr,
            ),
        };
        let mut aa = aa_tx(id, 0, vec![call(PATH_USD_ADDRESS, transfer_input(r9, 1))]);
        aa.key_authorization = Some(key_authorization(&d, id, &mock, key_id));
        let sig = sign_secp(&aa, &d);
        env.full(vec![aa_bytes(aa, sig)], vec![], vec![]);
        let aa = aa_tx(id, 1, vec![call(PATH_USD_ADDRESS, transfer_input(r9, 2))]);
        let h = tempo_primitives::transaction::tt_signature::KeychainSignature::signing_hash(aa.signature_hash(), da);
        let inner = match kind {
            0 => PrimitiveSignature::Secp256k1(ak.sign_hash_sync(&h).unwrap()),
            1 => p256_primitive(h, &psk, px, py),
            _ => webauthn_primitive(h, &psk, px, py),
        };
        env.full(vec![aa_bytes(aa, keychain(da, inner))], vec![], vec![]);
        finalize_last(&mut env, 0);
        out.ok(name, &env, 0, Mode::Minimal);
    }

    // 2D nonces.
    let mut env = Env::new(dev_world(|_| {}), true, T);
    let mut txs = vec![];
    for (nk, n) in [(1u64, 0u64), (2, 0), (1, 1)] {
        let mut aa = aa_tx(id, n, vec![call(PATH_USD_ADDRESS, transfer_input(r9, nk))]);
        aa.nonce_key = U256::from(nk);
        let sig = sign_secp(&aa, &d);
        txs.push(aa_bytes(aa, sig));
    }
    env.full(txs, vec![], vec![]);
    finalize_last(&mut env, 0);
    out.ok("scenario_aa_2d_nonces", &env, 0, Mode::Minimal);

    // Sponsored (fee payer) AA transaction: key(4) has no pathUSD of its own in the call.
    let mut env = Env::new(dev_world(|_| {}), true, T);
    let sender = key(20);
    let mut aa = aa_tx(id, 0, vec![call(PATH_USD_ADDRESS, ITIP20_balance_of(r9))]);
    aa.fee_payer_signature = Some(alloy_primitives::Signature::test_signature());
    let sig = sign_secp(&aa, &sender);
    let fp = key(4).sign_hash_sync(&aa.fee_payer_signature_hash(sender.address())).unwrap();
    aa.fee_payer_signature = Some(fp);
    env.full(vec![aa_bytes(aa, sig)], vec![], vec![]);
    finalize_last(&mut env, 0);
    out.ok("scenario_aa_fee_payer", &env, 0, Mode::Minimal);

    // Contracts (zones reject contract creation, so code is placed in genesis): calls with
    // storage writes and logs, a revert, an out-of-gas call, Multicall3, and CREATE2 through the
    // deterministic deployer (halts: no deployer is allowlisted).
    let counter = address!("00000000000000000000000000000000c0c0c0c0");
    let probe = address!("00000000000000000000000000000000b10cb10c");
    let probe_code = vec![
        0x60, 0x01, 0x43, 0x03, 0x40, 0x60, 0x00, 0x55, // blockhash(number-1) -> 0
        0x43, 0x60, 0x01, 0x55, 0x42, 0x60, 0x02, 0x55, 0x46, 0x60, 0x03, 0x55, // number, timestamp, chainid
        0x48, 0x60, 0x04, 0x55, 0x41, 0x60, 0x05, 0x55, 0x4a, 0x60, 0x06, 0x55, // basefee, coinbase, blobbasefee
        0x45, 0x60, 0x07, 0x55, 0x44, 0x60, 0x08, 0x55, 0x47, 0x60, 0x09, 0x55, 0x5a, 0x60, 0x0a, 0x55, 0x00,
    ];
    let with_contracts = |g: &mut Genesis| {
        for (a, code) in [(counter, counter_runtime()), (probe, probe_code.clone())] {
            g.alloc.insert(a, alloy_genesis::GenesisAccount { code: Some(code.into()), nonce: Some(1), ..Default::default() });
        }
    };
    let mut env = Env::new(dev_world(with_contracts), true, T);
    let c1 = legacy(&d, id, 0, TxKind::Call(counter), Bytes::from(vec![0x11; 32]), 2_000_000);
    env.full(vec![c1], vec![], vec![]);
    let c2 = legacy(&key(2), id, 0, TxKind::Call(counter), Bytes::from(vec![0x22; 40]), 2_000_000);
    let rev = legacy(&d, id, 1, TxKind::Call(counter), Bytes::from(vec![0xff; 32]), 2_000_000);
    let oog = legacy(&key(3), id, 0, TxKind::Call(counter), Bytes::from(vec![0x33; 32]), 600_000);
    let aa = aa_tx(id, 2, vec![call(counter, Bytes::from(vec![0x44; 32])), call(counter, Bytes::from(vec![0x55; 33]))]);
    let sig = sign_secp(&aa, &d);
    env.full(vec![c2, rev, oog, aa_bytes(aa, sig)], vec![], vec![]);
    finalize_last(&mut env, 0);
    out.ok("scenario_contract_calls_revert_oog", &env, 0, Mode::Minimal);

    let mut env = Env::new(dev_world(with_contracts), true, T);
    let deployer = address!("4e59b44847b379578588920ca78fbf26c0b4956c");
    let mut input = vec![0x5a; 32];
    input.extend_from_slice(&deploy_code(&counter_runtime()));
    let create2 = legacy(&d, id, 0, TxKind::Call(deployer), input.into(), 400_000);
    let multicall = address!("ca11bde05977b3631167028862be2a173976ca11");
    let mc_input: Bytes = IMulticall3::aggregate3Call {
        calls: vec![
            IMulticall3::Call3 { target: PATH_USD_ADDRESS, allowFailure: false, callData: ITIP20_balance_of(da) },
            IMulticall3::Call3 { target: counter, allowFailure: true, callData: Bytes::from(vec![0xff; 32]) },
            IMulticall3::Call3 { target: counter, allowFailure: false, callData: Bytes::from(vec![0x01; 32]) },
        ],
    }
    .abi_encode()
    .into();
    let mc = legacy(&d, id, 1, TxKind::Call(multicall), mc_input, 600_000);
    env.full(vec![create2, mc], vec![], vec![]);
    finalize_last(&mut env, 0);
    out.ok("scenario_multicall3_and_create2_halt", &env, 0, Mode::Minimal);

    // Contract creation transactions are invalid on zones.
    let mut env = Env::new(dev_world(|_| {}), true, T);
    env.full(vec![legacy(&d, id, 0, TxKind::Create, deploy_code(&counter_runtime()), 300_000)], vec![], vec![]);
    finalize_last(&mut env, 0);
    let _ = out.any("scenario_err_contract_creation_rejected", &env, 0, Mode::Minimal);

    // Block environment opcodes (BLOCKHASH, NUMBER, TIMESTAMP, CHAINID, BASEFEE, COINBASE,
    // BLOBBASEFEE, GASLIMIT, PREVRANDAO, SELFBALANCE, GAS) into storage across blocks.
    let mut env = Env::new(dev_world(with_contracts), true, T);
    env.full(vec![legacy(&d, id, 0, TxKind::Call(probe), Bytes::new(), 300_000)], vec![], vec![]);
    env.blocks.last_mut().unwrap().beneficiary = address!("00000000000000000000000000000000c01bba5e");
    env.full(vec![legacy(&d, id, 1, TxKind::Call(probe), Bytes::new(), 300_000)], vec![], vec![]);
    env.blocks.last_mut().unwrap().millis = 999;
    env.blocks.last_mut().unwrap().beneficiary = address!("00000000000000000000000000000000c01bba5e");
    env.checkpoint(1);
    env.full(vec![legacy(&d, id, 2, TxKind::Call(probe), Bytes::new(), 300_000)], vec![], vec![]);
    env.blocks.last_mut().unwrap().millis = 1;
    finalize_last(&mut env, 0);
    out.ok("scenario_block_env_opcodes", &env, 0, Mode::Minimal);

    // Failing TIP-20 transfer (insufficient balance) is included and reverts.
    let mut env = Env::new(dev_world(|_| {}), true, T);
    env.full(vec![pay(&key(3), id, 0, r9, 1), legacy(&key(3), id, 1, TxKind::Call(PATH_USD_ADDRESS), ITIP20_transfer_u256(r9, U256::MAX), TIP20_TX_GAS)], vec![], vec![]);
    finalize_last(&mut env, 0);
    out.ok("scenario_tip20_transfer_reverts", &env, 0, Mode::Minimal);

    // Deposits (encrypted, with sequencer decryptions).
    let portal = Env::new(dev_world(|_| {}), true, T).portal;
    let mut env = Env::new(dev_world(|_| {}), true, T);
    let dep = encrypted_deposit(portal, PATH_USD_ADDRESS, da, key(70).address(), 5_000_000, B256::repeat_byte(1), 0x31, false);
    env.full(vec![], vec![dep], vec![]);
    finalize_last(&mut env, 0);
    out.ok("scenario_deposit_single", &env, 0, Mode::Minimal);

    let mut env = Env::new(dev_world(|_| {}), true, T);
    env.full(vec![pay(&d, id, 0, r9, 1)], vec![], vec![]);
    let deps = (0..4u8)
        .map(|i| encrypted_deposit(portal, PATH_USD_ADDRESS, da, key(71 + i).address(), 1_000_000_000_000 * (i as u128 + 1), B256::repeat_byte(i), 0x40 + i, false))
        .collect();
    env.full(vec![pay(&key(71), id, 0, r9, 10)], deps, vec![]);
    finalize_last(&mut env, 0);
    out.ok("scenario_deposits_then_spend", &env, 0, Mode::Minimal);

    // A deposit whose ciphertext does not decrypt bounces back (a pending withdrawal).
    let mut env = Env::new(dev_world(|_| {}), true, T);
    let good = encrypted_deposit(portal, PATH_USD_ADDRESS, da, key(75).address(), 9_000, B256::ZERO, 0x50, false);
    let bad = encrypted_deposit(portal, PATH_USD_ADDRESS, da, key(76).address(), 8_000, B256::ZERO, 0x51, true);
    env.full(vec![], vec![good, bad], vec![]);
    finalize_last(&mut env, 1);
    env.blocks.last_mut().unwrap().senders = vec![Bytes::new()];
    out.ok("scenario_deposit_bounce_back", &env, 0, Mode::Minimal);

    // Token enablement, then a deposit of the new token and a transfer of it.
    let t1 = token(1);
    let mut env = Env::new(dev_world(|_| {}), true, T);
    env.full(vec![], vec![], vec![t1.clone()]);
    let dep = encrypted_deposit(portal, t1.token, da, da, 777_000, B256::ZERO, 0x52, false);
    env.full(vec![], vec![dep], vec![]);
    finalize_last(&mut env, 0);
    out.ok("scenario_token_enablement_and_deposit", &env, 0, Mode::Minimal);

    let mut env = Env::new(dev_world(|_| {}), true, T);
    env.full(vec![], vec![], vec![t1.clone(), token(2)]);
    env.full(vec![], vec![], vec![token(3)]);
    let dep = encrypted_deposit(portal, token(2).token, da, da, 1_000_000, B256::ZERO, 0x53, false);
    env.full(vec![legacy(&d, id, 0, TxKind::Call(token(2).token), transfer_input(r9, 1), TIP20_TX_GAS)], vec![dep], vec![]);
    finalize_last(&mut env, 0);
    out.ok("scenario_token_enablements_three_tokens", &env, 0, Mode::Minimal);

    // Fee paid in an enabled TIP-20 token.
    let mut env = Env::new(dev_world(|_| {}), true, T);
    env.full(vec![], vec![], vec![t1.clone()]);
    let dep = encrypted_deposit(portal, t1.token, da, key(2).address(), 10_000_000_000_000, B256::ZERO, 0x54, false);
    let mut aa = aa_tx(id, 0, vec![call(t1.token, transfer_input(r9, 5))]);
    aa.fee_token = Some(t1.token);
    let sig = sign_secp(&aa, &key(2));
    env.full(vec![aa_bytes(aa, sig)], vec![dep], vec![]);
    finalize_last(&mut env, 0);
    out.ok("scenario_fee_in_enabled_token", &env, 0, Mode::Minimal);

    // Withdrawals, plain and with an encrypted (revealed) sender.
    let mut env = Env::new(dev_world(|_| {}), true, T);
    let ob = zone_primitives::constants::ZONE_OUTBOX_ADDRESS;
    let txs = vec![
        legacy(&d, id, 0, TxKind::Call(PATH_USD_ADDRESS), approve_input(ob, 1_000_000_000), TIP20_TX_GAS),
        legacy(&d, id, 1, TxKind::Call(ob), outbox_request(PATH_USD_ADDRESS, address!("00000000000000000000000000000000000abcde"), 1_000_000, Bytes::new()), 10_000_000),
    ];
    env.full(txs, vec![], vec![]);
    finalize_last(&mut env, 1);
    env.blocks.last_mut().unwrap().senders = vec![Bytes::new()];
    out.ok("scenario_withdrawal_plain", &env, 0, Mode::Minimal);


    let mut env = Env::new(dev_world(|_| {}), true, T);
    env.full(vec![pay(&d, id, 0, r9, 1)], vec![], vec![]);
    let req1 = legacy(&d, id, 2, TxKind::Call(ob), outbox_request(PATH_USD_ADDRESS, address!("00000000000000000000000000000000000abcde"), 2_000_000, reveal_key()), 10_000_000);
    let req2 = legacy(&key(2), id, 1, TxKind::Call(ob), outbox_request(PATH_USD_ADDRESS, address!("00000000000000000000000000000000000abcdf"), 3_000_000, Bytes::new()), 10_000_000);
    let txs = vec![
        legacy(&d, id, 1, TxKind::Call(PATH_USD_ADDRESS), approve_input(ob, 1_000_000_000), TIP20_TX_GAS),
        legacy(&key(2), id, 0, TxKind::Call(PATH_USD_ADDRESS), approve_input(ob, 1_000_000_000), TIP20_TX_GAS),
        req1.clone(),
        req2,
    ];
    env.full(txs, vec![], vec![]);
    finalize_last(&mut env, 2);
    let tx_hash = alloy_primitives::keccak256(&req1);
    let enc = zone_precompiles::ecies::encrypt_authenticated_withdrawal_deterministic(&sequencer_key(), 1, &reveal_key(), da, tx_hash, 1).unwrap();
    env.blocks.last_mut().unwrap().senders = vec![enc.into(), Bytes::new()];
    out.ok("scenario_withdrawals_with_encrypted_sender", &env, 0, Mode::Minimal);

    // TIP-403: a token whose Tempo transfer policy rejects everything.
    let mut env = Env::new(dev_world(|_| {}), true, T);
    env.full(vec![], vec![], vec![t1.clone()]);
    let tok = t1.token;
    let reject = move |s: &mut State| set_token_policy(s, tok, tempo_precompiles::tip403_registry::REJECT_ALL_POLICY_ID);
    let dep2 = encrypted_deposit(portal, t1.token, da, key(2).address(), 6_000, B256::ZERO, 0x56, false);
    env.full_with(vec![legacy(&d, id, 0, TxKind::Call(PATH_USD_ADDRESS), transfer_input(r9, 1), TIP20_TX_GAS)], vec![dep2], vec![], Some(&reject));
    finalize_last(&mut env, 1);
    env.blocks.last_mut().unwrap().senders = vec![Bytes::new()];
    out.ok("scenario_tip403_reject_all_policy", &env, 0, Mode::Minimal);

    // Anchors through Tempo ancestry headers.
    for extra in [1u64, 3] {
        let mut env = Env::new(dev_world(|_| {}), true, T);
        env.full(vec![pay(&d, id, 0, r9, 1)], vec![], vec![]);
        finalize_last(&mut env, 0);
        env.extend_l1(extra);
        out.ok(&format!("scenario_anchor_ancestry_{extra}"), &env, extra, Mode::Minimal);
    }

    // A batch that starts after genesis: fabricated parent header at height 41.
    let mut w = dev_world(|_| {});
    w.parent.inner.number = 41;
    w.parent.inner.timestamp = T - 100;
    w.parent.timestamp_millis_part = 250;
    w.parent.inner.gas_used = 123_456;
    let mut env = Env::new(w, true, T);
    env.full(vec![pay(&d, id, 0, r9, 1)], vec![], vec![]);
    env.full(vec![pay(&d, id, 1, r9, 2)], vec![], vec![]);
    finalize_last(&mut env, 0);
    out.ok("scenario_parent_after_genesis", &env, 0, Mode::Minimal);

    // Long batch.
    let mut env = Env::new(dev_world(|_| {}), true, T);
    let mut nonce = 0;
    for n in 0..8u64 {
        if n % 3 == 2 {
            env.checkpoint(1 + n % 2);
        } else {
            env.full(vec![pay(&d, id, nonce, key(80 + n as u8).address(), n + 1)], vec![], vec![]);
            nonce += 1;
        }
    }
    env.full(vec![], vec![], vec![]);
    finalize_last(&mut env, 0);
    out.ok("scenario_long_batch", &env, 0, Mode::Minimal);

    // Tempo T12 era: a zone under the Moderato parent (no T13), where deposits may be processed
    // in intermediate blocks.
    let mod_t = 1_791_500_000u64;
    let mut g = genesis();
    let big = U256::from(10u64).pow(U256::from(24));
    for a in funded_accounts() {
        fund_genesis(&mut g, PATH_USD_ADDRESS, a, big);
    }
    let w = World::from_genesis(&g, 42431, 3);
    let mut env = Env::new(w, true, mod_t);
    let mid = env.chain_id;
    let mportal = env.portal;
    let dep = encrypted_deposit(mportal, PATH_USD_ADDRESS, da, key(90).address(), 4_000_000_000_000, B256::ZERO, 0x60, false);
    env.full(vec![pay(&d, mid, 0, r9, 1)], vec![dep], vec![]);
    let aa = aa_tx(mid, 1, vec![call(PATH_USD_ADDRESS, transfer_input(r9, 2))]);
    let sig = sign_secp(&aa, &d);
    env.full(vec![aa_bytes(aa, sig), pay(&key(90), mid, 0, r9, 3)], vec![], vec![token(1)]);
    let dep = encrypted_deposit(mportal, token(1).token, da, da, 5_000, B256::ZERO, 0x61, false);
    env.full(vec![], vec![dep], vec![]);
    finalize_last(&mut env, 0);
    out.ok("scenario_t12_moderato_parent", &env, 0, Mode::Minimal);

    // T13 and T14 activate in the middle of the batch.
    let fork_at = T + 5;
    let mut env = Env::new(
        dev_world(|g| {
            for f in ["t13Time", "t14Time"] {
                g.config.extra_fields.insert_value(f.to_string(), fork_at).unwrap();
            }
        }),
        true,
        T,
    );
    let dep = encrypted_deposit(portal_of(&env), PATH_USD_ADDRESS, da, key(91).address(), 4_000_000_000_000, B256::ZERO, 0x62, false);
    env.full(vec![pay(&d, id, 0, r9, 1)], vec![dep], vec![]);
    env.full(vec![pay(&d, id, 1, r9, 1)], vec![], vec![token(4)]);
    env.full(vec![pay(&d, id, 2, r9, 1)], vec![], vec![]);
    let dep = encrypted_deposit(portal_of(&env), PATH_USD_ADDRESS, da, key(92).address(), 4_000_000_000_000, B256::ZERO, 0x63, false);
    env.full(vec![pay(&key(91), id, 0, r9, 1)], vec![dep], vec![]);
    finalize_last(&mut env, 0);
    out.ok("scenario_t13_t14_activate_mid_batch", &env, 0, Mode::Minimal);

    // 20 deposits in one block, then spends.
    let mut env = Env::new(dev_world(|_| {}), true, T);
    let deps = (0..20u8)
        .map(|i| encrypted_deposit(portal, PATH_USD_ADDRESS, key(2).address(), key(100 + i).address(), 1_000_000_000_000 + i as u128, B256::repeat_byte(i), 0x70 + i, i == 7))
        .collect();
    env.full(vec![pay(&key(100), id, 0, r9, 1), pay(&key(101), id, 0, r9, 1)], deps, vec![]);
    finalize_last(&mut env, 1);
    env.blocks.last_mut().unwrap().senders = vec![Bytes::new()];
    out.ok("scenario_twenty_deposits_one_bounce", &env, 0, Mode::Minimal);

    // A checkpoint-only block importing 64 headers.
    let mut env = Env::new(dev_world(|_| {}), true, T);
    env.checkpoint(64);
    env.full(vec![pay(&d, id, 0, r9, 1)], vec![], vec![]);
    finalize_last(&mut env, 0);
    env.extend_l1(2);
    out.ok("scenario_checkpoint_64_headers", &env, 2, Mode::Minimal);

    // Equal millisecond timestamps across blocks and a beneficiary that receives nothing.
    let mut env = Env::new(dev_world(|_| {}), true, T);
    env.full(vec![pay(&d, id, 0, r9, 1)], vec![], vec![]);
    let ts = env.blocks[0].timestamp;
    env.full(vec![pay(&d, id, 1, r9, 1)], vec![], vec![]);
    env.blocks[0].timestamp = env.blocks[1].timestamp;
    let _ = ts;
    env.blocks[1].beneficiary = key(3).address();
    env.blocks[0].millis = 500;
    env.blocks[1].millis = 500;
    finalize_last(&mut env, 0);
    out.ok("scenario_equal_timestamps", &env, 0, Mode::Minimal);

    // Everything in one batch: token enablement, deposits (one bounces), transfers in pathUSD and
    // the new token, AA with an access key, a withdrawal with an encrypted sender.
    let mut env = Env::new(dev_world(|_| {}), true, T);
    let ob = zone_primitives::constants::ZONE_OUTBOX_ADDRESS;
    env.full(vec![pay(&d, id, 0, key(2).address(), 1000)], vec![], vec![token(5)]);
    env.checkpoint(1);
    let ak = key(55);
    let mut aa = aa_tx(id, 1, vec![call(PATH_USD_ADDRESS, transfer_input(r9, 9))]);
    let mock = TempoSignature::Primitive(PrimitiveSignature::Secp256k1(alloy_primitives::Signature::test_signature()));
    aa.key_authorization = Some(key_authorization(&d, id, &mock, ak.address()));
    let sig = sign_secp(&aa, &d);
    env.full(vec![aa_bytes(aa, sig)], vec![], vec![]);
    let deps = vec![
        encrypted_deposit(portal, token(5).token, da, key(2).address(), 1_000_000, B256::ZERO, 0x90, false),
        encrypted_deposit(portal, PATH_USD_ADDRESS, da, key(93).address(), 1_000_000, B256::ZERO, 0x91, true),
    ];
    let aa2 = aa_tx(id, 2, vec![call(PATH_USD_ADDRESS, approve_input(ob, 1_000_000_000))]);
    let h = tempo_primitives::transaction::tt_signature::KeychainSignature::signing_hash(aa2.signature_hash(), da);
    let aa2b = aa_bytes(aa2, keychain(da, PrimitiveSignature::Secp256k1(ak.sign_hash_sync(&h).unwrap())));
    let req = legacy(&d, id, 3, TxKind::Call(ob), outbox_request(PATH_USD_ADDRESS, address!("00000000000000000000000000000000000abcd1"), 500_000, reveal_key()), 10_000_000);
    let tx_hash = alloy_primitives::keccak256(&req);
    let t5 = legacy(&key(2), id, 0, TxKind::Call(token(5).token), transfer_input(r9, 10), TIP20_TX_GAS);
    env.full(vec![aa2b, req, t5], deps, vec![]);
    finalize_last(&mut env, 2);
    let enc = zone_precompiles::ecies::encrypt_authenticated_withdrawal_deterministic(&sequencer_key(), 1, &reveal_key(), da, tx_hash, 1).unwrap();
    env.blocks.last_mut().unwrap().senders = vec![Bytes::new(), enc.into()];
    env.extend_l1(1);
    let _ = out.any("scenario_kitchen_sink", &env, 1, Mode::Minimal);
    let _ = (a5, a6);
}

alloy_sol_types::sol! {
    interface IMulticall3 {
        struct Call3 { address target; bool allowFailure; bytes callData; }
        struct Result { bool success; bytes returnData; }
        function aggregate3(Call3[] calldata calls) external payable returns (Result[] memory returnData);
    }
}

fn portal_of(env: &Env) -> Address {
    env.portal
}

#[allow(non_snake_case)]
fn ITIP20_balance_of(account: Address) -> Bytes {
    tempo_contracts::precompiles::ITIP20::balanceOfCall { account }.abi_encode().into()
}

#[allow(non_snake_case)]
fn ITIP20_transfer_u256(to: Address, amount: U256) -> Bytes {
    tempo_contracts::precompiles::ITIP20::transferCall { to, amount }.abi_encode().into()
}


/// Encrypted-deposit and revealTo edge cases (privacy crypto paths), one valid batch.
pub fn privacy(out: &mut Out<'_>) {
    let d = dev();
    let da = d.address();
    let mut env = Env::new(dev_world(|_| {}), true, 1_700_000_000);
    let (id, portal) = (env.chain_id, env.portal);
    let mut bad_s = encrypted_deposit(portal, PATH_USD_ADDRESS, da, key(111).address(), 1_000_000, B256::ZERO, 0xa0, false);
    let mut s = bad_s.1.cpProof.s.0;
    s[31] ^= 1;
    bad_s.1.cpProof.s = B256::from(s);
    let mut parity = encrypted_deposit(portal, PATH_USD_ADDRESS, da, key(112).address(), 2_000_000, B256::ZERO, 0xa1, false);
    parity.1.sharedSecretYParity ^= 1;
    let short = deposit_with_plaintext_len(portal, PATH_USD_ADDRESS, da, key(113).address(), 3_000_000, 0xa2, 63);
    let long = deposit_with_plaintext_len(portal, PATH_USD_ADDRESS, da, key(114).address(), 4_000_000, 0xa3, 65);
    let mut off_curve = encrypted_deposit(portal, PATH_USD_ADDRESS, da, key(115).address(), 5_000_000, B256::ZERO, 0xa4, false);
    off_curve.0.encrypted.ephemeralPubkeyX = x_not_on_curve();
    let good = encrypted_deposit(portal, PATH_USD_ADDRESS, da, key(116).address(), 6_000_000, B256::ZERO, 0xa5, false);
    let exact = deposit_with_plaintext_len(portal, PATH_USD_ADDRESS, da, key(117).address(), 7_000_000, 0xa6, 64);
    let ob = zone_primitives::constants::ZONE_OUTBOX_ADDRESS;
    let x = x_not_on_curve();
    let mut prefix04 = vec![0x04u8];
    prefix04.extend_from_slice(&reveal_key()[1..]);
    let mut off = vec![0x02u8];
    off.extend_from_slice(x.as_slice());
    let mut txs = vec![legacy(&d, id, 0, TxKind::Call(PATH_USD_ADDRESS), approve_input(ob, 1_000_000_000), TIP20_TX_GAS)];
    for (n, reveal) in [prefix04, reveal_key()[1..].to_vec(), off].into_iter().enumerate() {
        txs.push(legacy(
            &d,
            id,
            1 + n as u64,
            TxKind::Call(ob),
            outbox_request(PATH_USD_ADDRESS, address!("00000000000000000000000000000000000abcd2"), 100_000, reveal.into()),
            10_000_000,
        ));
    }
    env.full(txs, vec![bad_s, parity, short, long, off_curve, good, exact], vec![]);
    finalize_last(&mut env, 5);
    env.blocks.last_mut().unwrap().senders = vec![Bytes::new(); 5];
    out.ok("scenario_privacy_edge_cases", &env, 0, Mode::Minimal);
}

