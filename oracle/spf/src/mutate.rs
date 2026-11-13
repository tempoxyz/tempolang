//! mut_* (corrupted valid witnesses, one per reachable zone_spf::Error variant and more) and
//! malformed_* (SPFW files the Rust types cannot represent; expected "err MalformedInput").

use std::collections::BTreeSet;

use alloy_consensus::{Sealable as _, Signed, TxLegacy};
use alloy_eips::eip2718::Encodable2718 as _;
use alloy_primitives::{B256, Bytes, Signature, TxKind, U256, keccak256};
use tempo_primitives::{
    TempoHeader, TempoTxEnvelope,
    transaction::envelope::TEMPO_SYSTEM_TX_SIGNATURE,
};
use zone_primitives::constants::ZONE_INBOX_ADDRESS;
use zone_spf::{BatchWitness, SpfConfig, TempoImport, prove_zone_batch};

use crate::{Fixtures, expected, scenario::Out, spfw::W};

fn get(out: &Out<'_>, name: &str) -> (SpfConfig, BatchWitness) {
    out.valid.get(name).unwrap_or_else(|| panic!("missing valid scenario {name}")).clone()
}

fn add(out: &mut Out<'_>, name: &str, config: &SpfConfig, w: BatchWitness) {
    let line = out.fx.add(name, config, w);
    eprintln!("{name}: {line}");
}

fn relink_first(w: &mut BatchWitness) {
    w.zone_blocks[0].parent_hash = w.parent_header.hash_slow();
}

fn edit_header(rlp: &Bytes, f: impl FnOnce(&mut TempoHeader)) -> Bytes {
    let mut h: TempoHeader = alloy_rlp::decode_exact(rlp).expect("header");
    f(&mut h);
    Bytes::from(alloy_rlp::encode(&h))
}

/// Remove one node at a time (zone pool, then Tempo pool, then bytecodes) and keep the first
/// fixture for every distinct expected line.
fn sweep(out: &mut Out<'_>, base: &str, seen: &mut BTreeSet<String>) {
    let (config, w) = get(out, base);
    let short = base.trim_start_matches("scenario_").trim_start_matches("node_");
    for i in 0..w.zone_state_witness.node_pool.len() {
        let mut m = w.clone();
        m.zone_state_witness.node_pool.remove(i);
        let line = expected::line(&prove_zone_batch(&config, m.clone()));
        if seen.insert(line) {
            add(out, &format!("mut_drop_zone_node_{short}_{i}"), &config, m);
        }
    }
    for i in 0..w.tempo_state_witness.node_pool.len() {
        let mut m = w.clone();
        m.tempo_state_witness.node_pool.remove(i);
        let line = expected::line(&prove_zone_batch(&config, m.clone()));
        if seen.insert(line) {
            add(out, &format!("mut_drop_tempo_node_{short}_{i}"), &config, m);
        }
    }
    for i in 0..w.zone_state_witness.bytecodes.len() {
        let mut m = w.clone();
        m.zone_state_witness.bytecodes.remove(i);
        let line = expected::line(&prove_zone_batch(&config, m.clone()));
        if seen.insert(line) {
            add(out, &format!("mut_drop_bytecode_{short}_{i}"), &config, m);
        }
    }
}

pub fn mutations(out: &mut Out<'_>) {
    // Batch-level and public-input corruptions of a two-block transfer batch.
    let (c, base) = get(out, "scenario_mixed_types_multi_block");
    let chain_id = {
        use reth_chainspec::EthChainSpec as _;
        c.chain_spec().chain_id()
    };

    let mut w = base.clone();
    w.zone_blocks.clear();
    add(out, "mut_empty_zone_batch", &c, w);

    let mut w = base.clone();
    w.public_inputs.parent_chain_id = 0;
    add(out, "mut_zone_chain_id_parent_zero", &c, w);
    let mut w = base.clone();
    w.public_inputs.parent_chain_id = 1 << 21;
    add(out, "mut_zone_chain_id_parent_too_large", &c, w);
    let mut w = base.clone();
    w.public_inputs.zone_id = 2;
    add(out, "mut_chain_id_mismatch_zone_id", &c, w);
    let mut w = base.clone();
    w.public_inputs.parent_chain_id = 1338;
    add(out, "mut_chain_id_mismatch_parent", &c, w);

    let mut w = base.clone();
    let root = w.parent_header.inner.state_root;
    w.zone_state_witness.node_pool.retain(|n| keccak256(n) != root);
    add(out, "mut_zone_root_node_missing", &c, w);
    let mut w = base.clone();
    let dup = w.zone_state_witness.node_pool[0].clone();
    w.zone_state_witness.node_pool.push(dup);
    add(out, "mut_zone_duplicate_node", &c, w);
    let mut w = base.clone();
    w.zone_state_witness.node_pool.push(Bytes::from_static(&[0xc3, 0x80, 0x80]));
    add(out, "mut_zone_extra_garbage_node", &c, w);
    let mut w = base.clone();
    for n in w.zone_state_witness.node_pool.iter_mut() {
        if keccak256(&*n) == root {
            let mut v = n.to_vec();
            v.push(0x80);
            *n = v.into();
        }
    }
    add(out, "mut_zone_root_node_trailing_byte", &c, w);
    let mut w = base.clone();
    w.parent_header.inner.state_root = keccak256(&w.zone_state_witness.node_pool[0]);
    relink_first(&mut w);
    add(out, "mut_parent_state_root_points_at_inner_node", &c, w);

    let mut w = base.clone();
    let code = Bytes::from_static(&[0x60, 0x00]);
    w.zone_state_witness.bytecodes.push(code.clone());
    w.zone_state_witness.bytecodes.push(code);
    add(out, "mut_duplicate_bytecode", &c, w);

    let mut w = base.clone();
    w.tempo_state_witness.initial_tempo_header_rlp = Bytes::from_static(&[0x01]);
    add(out, "mut_initial_tempo_header_undecodable", &c, w);
    let mut w = base.clone();
    let mut v = w.tempo_state_witness.initial_tempo_header_rlp.to_vec();
    v.push(0x80);
    w.tempo_state_witness.initial_tempo_header_rlp = v.into();
    add(out, "mut_initial_tempo_header_trailing_byte", &c, w);
    let mut w = base.clone();
    w.tempo_state_witness.initial_tempo_header_rlp =
        edit_header(&w.tempo_state_witness.initial_tempo_header_rlp, |h| h.inner.gas_limit += 1);
    add(out, "mut_initial_tempo_checkpoint_mismatch", &c, w);

    let mut w = base.clone();
    w.zone_blocks[1].parent_hash = B256::repeat_byte(0x77);
    add(out, "mut_block_parent_hash_mismatch", &c, w);
    let mut w = base.clone();
    w.parent_header.inner.gas_used += 1;
    add(out, "mut_parent_header_changed", &c, w);
    let mut w = base.clone();
    w.zone_blocks[1].number += 1;
    add(out, "mut_block_number_mismatch", &c, w);
    let mut w = base.clone();
    w.zone_blocks[1].timestamp_millis_part = 1000;
    add(out, "mut_timestamp_millis_part", &c, w);
    let mut w = base.clone();
    w.zone_blocks[1].timestamp = w.zone_blocks[0].timestamp - 1;
    add(out, "mut_timestamp_regression", &c, w);
    let mut w = base.clone();
    w.zone_blocks[0].timestamp = u64::MAX / 1000 + 1;
    add(out, "mut_timestamp_overflow", &c, w);
    let mut w = base.clone();
    w.parent_header.inner.timestamp = u64::MAX / 1000 + 1;
    relink_first(&mut w);
    add(out, "mut_parent_timestamp_overflow", &c, w);
    let mut w = base.clone();
    // RLP omits trailing None fields, so every later optional field must go too for the header
    // to round-trip (Fixtures::add checks this).
    let h = &mut w.parent_header.inner;
    h.base_fee_per_gas = None;
    h.withdrawals_root = None;
    h.blob_gas_used = None;
    h.excess_blob_gas = None;
    h.parent_beacon_block_root = None;
    h.requests_hash = None;
    h.block_access_list_hash = None;
    h.slot_number = None;
    relink_first(&mut w);
    add(out, "mut_parent_missing_base_fee", &c, w);
    let mut w = base.clone();
    w.parent_header.inner.gas_limit = 21_000;
    relink_first(&mut w);
    add(out, "mut_parent_gas_limit_too_small", &c, w);
    let mut w = base.clone();
    w.zone_blocks[0].timestamp = w.zone_blocks[0].timestamp - 1_000;
    add(out, "mut_zone_block_before_tempo_header", &c, w);

    // System input shape.
    let mut w = base.clone();
    w.zone_blocks[0].finalize_withdrawal_batch_count = Some(U256::ZERO);
    add(out, "mut_intermediate_finalization", &c, w);
    let mut w = base.clone();
    w.zone_blocks.last_mut().unwrap().finalize_withdrawal_batch_count = None;
    add(out, "mut_last_block_without_finalization", &c, w);
    let mut w = base.clone();
    w.zone_blocks.last_mut().unwrap().finalize_withdrawal_batch_count = Some(U256::from(1));
    add(out, "mut_finalization_count_without_senders", &c, w);
    let mut w = base.clone();
    w.zone_blocks.last_mut().unwrap().finalize_withdrawal_batch_count = Some(U256::from(1));
    w.zone_blocks.last_mut().unwrap().finalize_withdrawal_batch_encrypted_senders = vec![Bytes::new()];
    add(out, "mut_finalization_count_no_withdrawals", &c, w);
    let mut w = base.clone();
    w.zone_blocks[0].finalize_withdrawal_batch_encrypted_senders = vec![Bytes::new()];
    add(out, "mut_senders_without_count", &c, w);
    let mut w = base.clone();
    if let TempoImport::CheckpointOnly { .. } = &w.zone_blocks[2].tempo_import {
        w.zone_blocks[2].tempo_import = TempoImport::CheckpointOnly { headers_rlp: vec![] };
    }
    add(out, "mut_checkpoint_without_headers", &c, w);
    let mut w = base.clone();
    w.zone_blocks[2].transactions = w.zone_blocks[0].transactions.clone();
    add(out, "mut_checkpoint_with_transactions", &c, w);
    let mut w = base.clone();
    if let TempoImport::Full { deposits, .. } = &mut w.zone_blocks[0].tempo_import {
        deposits.extend(std::iter::repeat_n(
            zone_spf::QueuedDeposit {
                depositType: zone_spf::DepositType::Deposit,
                depositData: Bytes::new(),
                rejected: false,
            },
            zone_primitives::constants::MAX_UNPROCESSED_DEPOSITS + 1,
        ));
    }
    add(out, "mut_portal_work_capacity", &c, w);
    let mut w = base.clone();
    let last = w.zone_blocks.len() - 1;
    if let TempoImport::Full { header_rlp, .. } = &w.zone_blocks[last].tempo_import {
        let h = header_rlp.clone();
        w.zone_blocks[last].tempo_import = TempoImport::CheckpointOnly { headers_rlp: vec![h] };
    }
    w.zone_blocks[last].finalize_withdrawal_batch_count = None;
    w.zone_blocks[last].transactions.clear();
    add(out, "mut_batch_ends_with_checkpoint", &c, w);

    // Tempo imports.
    let mut w = base.clone();
    if let TempoImport::Full { header_rlp, .. } = &mut w.zone_blocks[0].tempo_import {
        *header_rlp = Bytes::from_static(&[0xc0]);
    }
    add(out, "mut_import_header_undecodable", &c, w);
    let mut w = base.clone();
    if let TempoImport::Full { header_rlp, .. } = &mut w.zone_blocks[0].tempo_import {
        *header_rlp = edit_header(header_rlp, |h| h.inner.parent_hash = B256::repeat_byte(9));
    }
    add(out, "mut_import_header_wrong_parent", &c, w);
    let mut w = base.clone();
    if let TempoImport::Full { header_rlp, .. } = &mut w.zone_blocks[0].tempo_import {
        *header_rlp = edit_header(header_rlp, |h| h.inner.number += 1);
    }
    add(out, "mut_import_header_wrong_number", &c, w);
    let mut w = base.clone();
    if let TempoImport::CheckpointOnly { headers_rlp } = &mut w.zone_blocks[2].tempo_import {
        headers_rlp.swap(0, 1);
    }
    add(out, "mut_checkpoint_headers_out_of_order", &c, w);
    let mut w = base.clone();
    if let TempoImport::Full { header_rlp, .. } = &mut w.zone_blocks[0].tempo_import {
        *header_rlp = edit_header(header_rlp, |h| h.inner.timestamp = u64::MAX / 2000);
    }
    add(out, "mut_import_header_from_the_future", &c, w);

    // Transactions.
    let mut w = base.clone();
    w.zone_blocks[1].transactions[0] = Bytes::from_static(&[0x02, 0xc0]);
    add(out, "mut_transaction_undecodable", &c, w);
    let mut w = base.clone();
    let mut t = w.zone_blocks[1].transactions[0].to_vec();
    t.push(0x00);
    w.zone_blocks[1].transactions[0] = t.into();
    add(out, "mut_transaction_trailing_byte", &c, w);
    let mut w = base.clone();
    w.zone_blocks[1].transactions[0] = Bytes::new();
    add(out, "mut_transaction_empty", &c, w);
    let mut w = base.clone();
    let sys = TxLegacy {
        chain_id: Some(chain_id),
        nonce: 0,
        gas_price: 0,
        gas_limit: 0,
        to: TxKind::Call(ZONE_INBOX_ADDRESS),
        value: U256::ZERO,
        input: Bytes::new(),
    };
    w.zone_blocks[1].transactions.push(TempoTxEnvelope::Legacy(Signed::new_unhashed(sys, TEMPO_SYSTEM_TX_SIGNATURE)).encoded_2718().into());
    add(out, "mut_system_transaction_in_user_list", &c, w);
    let mut w = base.clone();
    let bad = TxLegacy {
        chain_id: Some(chain_id),
        nonce: 0,
        gas_price: crate::scenario::T0_BASE_FEE,
        gas_limit: 500_000,
        to: TxKind::Call(ZONE_INBOX_ADDRESS),
        value: U256::ZERO,
        input: Bytes::new(),
    };
    w.zone_blocks[1].transactions.push(
        TempoTxEnvelope::Legacy(Signed::new_unhashed(bad, Signature::new(U256::ZERO, U256::from(1), false))).encoded_2718().into(),
    );
    add(out, "mut_transaction_bad_signature", &c, w);
    let mut w = base.clone();
    let t = w.zone_blocks[0].transactions[0].clone();
    w.zone_blocks[1].transactions.insert(0, t);
    add(out, "mut_transaction_replayed_nonce", &c, w);
    let mut w = base.clone();
    let t = crate::scenario::legacy(&crate::scenario::key(3), chain_id + 1, 0, TxKind::Call(ZONE_INBOX_ADDRESS), Bytes::new(), 500_000);
    w.zone_blocks[1].transactions.push(t);
    add(out, "mut_transaction_wrong_chain_id", &c, w);
    let mut w = base.clone();
    let t = crate::scenario::legacy(&crate::scenario::key(3), chain_id, 0, TxKind::Call(ZONE_INBOX_ADDRESS), Bytes::new(), 40_000_000);
    w.zone_blocks[1].transactions.push(t);
    add(out, "mut_transaction_gas_above_block_limit", &c, w);

    // End-of-batch checks.
    let mut w = base.clone();
    w.public_inputs.tempo_block_number += 1;
    add(out, "mut_final_tempo_number_mismatch", &c, w);
    let mut w = base.clone();
    w.public_inputs.anchor_block_number = w.public_inputs.tempo_block_number - 1;
    add(out, "mut_anchor_before_tempo", &c, w);
    let mut w = base.clone();
    w.public_inputs.anchor_block_hash = B256::repeat_byte(0xaa);
    add(out, "mut_anchor_hash_mismatch", &c, w);
    let mut w = base.clone();
    w.tempo_ancestry_headers.push(w.tempo_state_witness.initial_tempo_header_rlp.clone());
    add(out, "mut_unexpected_ancestry_headers", &c, w);
    let mut w = base.clone();
    w.public_inputs.anchor_block_number += 1;
    add(out, "mut_ancestry_length_mismatch", &c, w);
    let mut w = base.clone();
    w.public_inputs.expected_withdrawal_batch_index += 1;
    add(out, "mut_withdrawal_batch_index_mismatch", &c, w);

    let (c3, anc) = get(out, "scenario_anchor_ancestry_3");
    let mut w = anc.clone();
    w.tempo_ancestry_headers[1] = w.tempo_ancestry_headers[1].slice(..10);
    add(out, "mut_ancestry_header_undecodable", &c3, w);
    let mut w = anc.clone();
    w.tempo_ancestry_headers[0] = edit_header(&w.tempo_ancestry_headers[0], |h| h.inner.number += 1);
    add(out, "mut_ancestry_header_number_mismatch", &c3, w);
    let mut w = anc.clone();
    w.tempo_ancestry_headers[2] = edit_header(&w.tempo_ancestry_headers[2], |h| h.inner.parent_hash = B256::ZERO);
    add(out, "mut_ancestry_parent_hash_mismatch", &c3, w);
    let mut w = anc.clone();
    w.tempo_ancestry_headers.swap(1, 2);
    add(out, "mut_ancestry_headers_swapped", &c3, w);
    let mut w = anc.clone();
    w.public_inputs.anchor_block_hash = keccak256(&w.tempo_ancestry_headers[1]);
    add(out, "mut_ancestry_anchor_hash_mismatch", &c3, w);
    let mut w = anc.clone();
    w.tempo_ancestry_headers.pop();
    add(out, "mut_ancestry_too_short", &c3, w);

    // Deposits.
    let (cd, dep) = get(out, "scenario_deposits_then_spend");
    let mut w = dep.clone();
    if let TempoImport::Full { deposits, decryptions, .. } = &mut w.zone_blocks[1].tempo_import {
        deposits.pop();
        decryptions.pop();
    }
    add(out, "mut_deposit_dropped_queue_hash", &cd, w);
    let mut w = dep.clone();
    if let TempoImport::Full { decryptions, .. } = &mut w.zone_blocks[1].tempo_import {
        decryptions.pop();
    }
    add(out, "mut_deposit_missing_decryption", &cd, w);
    let mut w = dep.clone();
    if let TempoImport::Full { decryptions, .. } = &mut w.zone_blocks[1].tempo_import {
        let d = decryptions[0].clone();
        decryptions.push(d);
    }
    add(out, "mut_deposit_extra_decryption", &cd, w);
    let mut w = dep.clone();
    if let TempoImport::Full { decryptions, .. } = &mut w.zone_blocks[1].tempo_import {
        decryptions[1].cpProof.s = B256::repeat_byte(3);
    }
    add(out, "mut_deposit_bad_cp_proof", &cd, w);
    let mut w = dep.clone();
    if let TempoImport::Full { deposits, .. } = &mut w.zone_blocks[1].tempo_import {
        let mut v = deposits[0].depositData.to_vec();
        v.push(0);
        deposits[0].depositData = v.into();
    }
    add(out, "mut_deposit_noncanonical_data", &cd, w);
    let mut w = dep.clone();
    if let TempoImport::Full { deposits, .. } = &mut w.zone_blocks[1].tempo_import {
        deposits.swap(0, 1);
    }
    add(out, "mut_deposits_reordered", &cd, w);
    let mut w = dep.clone();
    w.tempo_state_witness.node_pool.clear();
    add(out, "mut_tempo_witness_empty", &cd, w);
    let mut w = dep.clone();
    let i = w.zone_blocks.len() - 2;
    w.zone_blocks[i + 1].finalize_withdrawal_batch_count = None;
    let mut extra = w.zone_blocks[i + 1].clone();
    extra.number += 1;
    extra.transactions.clear();
    w.zone_blocks.push(extra);
    add(out, "mut_deposit_block_not_finalizing", &cd, w);

    let (ct, tok) = get(out, "scenario_token_enablement_and_deposit");
    let mut w = tok.clone();
    if let TempoImport::Full { enabled_tokens, .. } = &mut w.zone_blocks[0].tempo_import {
        enabled_tokens[0].symbol = "EVIL".into();
    }
    add(out, "mut_token_enablement_hash_mismatch", &ct, w);
    let mut w = tok.clone();
    if let TempoImport::Full { enabled_tokens, .. } = &mut w.zone_blocks[0].tempo_import {
        enabled_tokens.clear();
    }
    add(out, "mut_token_enablement_missing", &ct, w);

    // Withdrawals.
    let (cw, wd) = get(out, "scenario_withdrawals_with_encrypted_sender");
    let mut w = wd.clone();
    w.zone_blocks.last_mut().unwrap().finalize_withdrawal_batch_encrypted_senders.swap(0, 1);
    add(out, "mut_withdrawal_sender_lengths_swapped", &cw, w);
    let mut w = wd.clone();
    let b = w.zone_blocks.last_mut().unwrap();
    b.finalize_withdrawal_batch_count = Some(U256::from(1));
    b.finalize_withdrawal_batch_encrypted_senders.pop();
    add(out, "mut_withdrawal_count_too_small", &cw, w);
    let mut w = wd.clone();
    let mut s = w.zone_blocks.last_mut().unwrap().finalize_withdrawal_batch_encrypted_senders[0].to_vec();
    s[40] ^= 1;
    w.zone_blocks.last_mut().unwrap().finalize_withdrawal_batch_encrypted_senders[0] = s.into();
    add(out, "mut_withdrawal_sender_bytes_changed", &cw, w);

    // Node-drop sweeps over minimal witnesses.
    let mut seen = BTreeSet::new();
    for base in [
        "scenario_deposits_then_spend",
        "scenario_contract_calls_revert_oog",
        "scenario_withdrawals_with_encrypted_sender",
        "scenario_access_key_webauthn",
        "scenario_block_env_opcodes",
        "node_spf_replays_migrated_policy_transaction_with_parent_forks",
    ] {
        sweep(out, base, &mut seen);
    }
}

/// SPFW files the Rust witness types cannot express.
pub fn malformed(fx: &mut Fixtures) {
    let config = crate::unit::test_config();
    let mut w = W::default();
    w.raw(crate::spfw::MAGIC);
    let body = crate::config::encode(&config);
    let good_prefix = {
        let mut p = W::default();
        p.raw(crate::spfw::MAGIC);
        p.bytes(&body);
        p.0
    };
    let line = || "err MalformedInput".to_string();
    fx.push("malformed_empty", vec![], line());
    fx.push("malformed_bad_magic", b"SPFW\0\0\0\x02".to_vec(), line());
    fx.push("malformed_magic_only", crate::spfw::MAGIC.to_vec(), line());
    fx.push("malformed_truncated_after_config", good_prefix.clone(), line());

    // Take a real fixture and corrupt its encoding.
    let unit = crate::unit::sample_witness();
    let good = crate::spfw::encode(&config, &unit);
    let mut t = good.clone();
    t.push(0);
    fx.push("malformed_trailing_byte", t, line());
    fx.push("malformed_truncated_last_byte", good[..good.len() - 1].to_vec(), line());

    let mut cfg = body.clone();
    cfg.extend_from_slice(&0x7777u64.to_le_bytes());
    cfg.extend_from_slice(&0u64.to_le_bytes());
    fx.push("malformed_unknown_config_tag", crate::spfw::encode_with_config(&cfg, &unit), line());
    let mut cfg = body.clone();
    cfg.extend_from_slice(&body[..8 + 8 + 8]); // CHAIN_ID again
    fx.push("malformed_duplicate_config_tag", crate::spfw::encode_with_config(&cfg, &unit), line());
    fx.push("malformed_missing_config_tags", crate::spfw::encode_with_config(&body[..24], &unit), line());
    let mut cfg = body.clone();
    cfg[8] = 9; // CHAIN_ID value length 9 instead of 8 (and the body no longer parses)
    fx.push("malformed_config_bad_length", crate::spfw::encode_with_config(&cfg, &unit), line());

    // zone_id above u32::MAX: the u64 after parent_chain_id.
    let at = good_prefix.len() + 8;
    let mut z = good.clone();
    z[at + 4] = 1;
    fx.push("malformed_zone_id_above_u32", z, line());

    // import_kind, has_finalize and list lengths out of range, ABI garbage, bad parent RLP.
    let enc = crate::unit::sample_encoding_offsets(&config);
    for (name, off, value) in [
        ("malformed_import_kind_2", enc.import_kind, 2u64),
        ("malformed_has_finalize_2", enc.has_finalize, 2u64),
        ("malformed_block_count_huge", enc.block_count, u64::MAX),
        ("malformed_tx_count_huge", enc.tx_count, 1u64 << 40),
        ("malformed_deposits_len_huge", enc.deposits_len, u64::MAX - 3),
    ] {
        let mut b = enc.bytes.clone();
        b[off..off + 8].copy_from_slice(&value.to_le_bytes());
        fx.push(name, b, line());
    }
    let mut b = enc.bytes.clone();
    b[enc.deposits_len + 8] ^= 0xff; // first ABI word (offset 0x20) corrupted
    fx.push("malformed_deposits_abi", b, line());
    let mut b = enc.bytes.clone();
    b[enc.parent_header + 8] = 0x00; // RLP list header replaced
    fx.push("malformed_parent_header_rlp", b, line());
}
