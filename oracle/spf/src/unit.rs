//! unit_*: the witnesses of zone-spf's own unit tests (crates/spf/src/lib.rs), copied
//! constructor for constructor, plus SPF-level versions of the tests that call internal
//! validators directly (the same inputs placed where prove_zone_batch reaches that check).

use std::sync::Arc;

use alloy_consensus::{Header, Sealable as _};
use alloy_primitives::{Address, B256, Bytes, U256};
use reth_chainspec::EthChainSpec as _;
use reth_trie_common::EMPTY_ROOT_HASH;
use tempo_primitives::TempoHeader;
use zone_primitives::constants::{MAX_UNPROCESSED_DEPOSITS, MAX_UNPROCESSED_TOKEN_ENABLEMENTS, TEMPO_STATE_ADDRESS, zone_chain_id};
use zone_spf::{
    BatchWitness, PublicInputs, SpfConfig, TempoImport, TempoStateWitness, ZoneBlock, ZoneStateWitness,
};

use crate::{
    Fixtures,
    trie::{self, Account, State, Targets},
    world::set,
};

pub fn test_config() -> SpfConfig {
    let tempo_chain_spec = tempo_chainspec::spec::MODERATO.clone();
    let mut genesis = tempo_chain_spec.genesis().clone();
    genesis.config.chain_id = zone_chain_id(tempo_chain_spec.chain_id(), 1).unwrap();
    let zone_chain_spec = Arc::new(zone_chainspec::ZoneChainSpec::from_genesis(genesis).unwrap());
    SpfConfig::new(zone_chain_spec)
}

fn minimal_batch_witness() -> BatchWitness {
    let parent_header = TempoHeader {
        inner: Header { state_root: EMPTY_ROOT_HASH, gas_limit: 30_000_000, ..Default::default() },
        shared_gas_limit: 0,
        ..Default::default()
    };
    BatchWitness {
        public_inputs: PublicInputs {
            parent_chain_id: tempo_chainspec::spec::MODERATO.chain_id(),
            zone_id: 1,
            tempo_block_number: 2,
            anchor_block_number: 2,
            anchor_block_hash: B256::ZERO,
            expected_withdrawal_batch_index: 3,
        },
        parent_header,
        zone_blocks: Vec::new(),
        zone_state_witness: ZoneStateWitness { node_pool: Vec::new(), bytecodes: Vec::new() },
        tempo_state_witness: empty_tempo_witness(2),
        tempo_ancestry_headers: Vec::new(),
    }
}

fn empty_tempo_witness(number: u64) -> TempoStateWitness {
    let header = TempoHeader {
        inner: Header { number, state_root: EMPTY_ROOT_HASH, ..Default::default() },
        ..Default::default()
    };
    TempoStateWitness { initial_tempo_header_rlp: Bytes::from(alloy_rlp::encode(header)), node_pool: Vec::new() }
}

fn full_import(header_rlp: Bytes) -> TempoImport {
    TempoImport::Full { header_rlp, deposits: Vec::new(), decryptions: Vec::new(), enabled_tokens: Vec::new() }
}

fn checkpoint_import(headers_rlp: Vec<Bytes>) -> TempoImport {
    TempoImport::CheckpointOnly { headers_rlp }
}

fn block(number: u64, parent_hash: B256, timestamp: u64, import: TempoImport) -> ZoneBlock {
    ZoneBlock {
        number,
        parent_hash,
        timestamp,
        timestamp_millis_part: 0,
        beneficiary: Address::ZERO,
        tempo_import: import,
        finalize_withdrawal_batch_count: None,
        finalize_withdrawal_batch_encrypted_senders: Vec::new(),
        transactions: Vec::new(),
    }
}

/// minimal_batch_witness, but with a zone state whose TempoState checkpoint is the witnessed
/// initial Tempo header, so prove_zone_batch gets past InitialTempoCheckpointMismatch and reaches
/// the per-block validators.
fn bound_witness(parent_ts: u64, parent_ms: u64) -> BatchWitness {
    let mut w = minimal_batch_witness();
    let initial = TempoHeader {
        inner: Header { number: 2, state_root: EMPTY_ROOT_HASH, ..Default::default() },
        ..Default::default()
    };
    let mut state = State::new();
    let mut ts = Account::default();
    set(&mut ts.storage, zone_precompiles::tempo_state::slots::TEMPO_BLOCK_HASH, U256::from_be_bytes(initial.hash_slow().0));
    set(&mut ts.storage, zone_precompiles::tempo_state::slots::TEMPO_BLOCK_NUMBER, U256::from(2));
    state.insert(TEMPO_STATE_ADDRESS, ts);
    let (root, node_pool, bytecodes) = trie::witness(&state, &Targets::full());
    w.parent_header.inner.state_root = root;
    w.parent_header.inner.timestamp = parent_ts;
    w.parent_header.timestamp_millis_part = parent_ms;
    w.parent_header.inner.base_fee_per_gas = Some(0);
    w.zone_state_witness = ZoneStateWitness { node_pool, bytecodes };
    w.tempo_state_witness = TempoStateWitness { initial_tempo_header_rlp: Bytes::from(alloy_rlp::encode(&initial)), node_pool: vec![] };
    w
}

pub fn generate(fx: &mut Fixtures) {
    let config = test_config();

    fx.add("unit_rejects_an_empty_zone_batch", &config, minimal_batch_witness());

    let mut w = minimal_batch_witness();
    w.public_inputs.zone_id = 2;
    let ph = w.parent_header.hash_slow();
    w.zone_blocks.push(block(1, ph, 0, checkpoint_import(Vec::new())));
    fx.add("unit_rejects_a_witness_for_a_different_zone_chain", &config, w);

    // binds_the_initial_tempo_checkpoint_before_block_execution (the same witness is used by
    // initial_tempo_checkpoint_binding_precedes_header_import_validation)
    let mut w = minimal_batch_witness();
    let ph = w.parent_header.hash_slow();
    let mut b = block(1, ph, 0, full_import(Bytes::from([0x01])));
    b.finalize_withdrawal_batch_count = Some(U256::ZERO);
    b.transactions = vec![Bytes::from([0x01])];
    w.zone_blocks.push(b);
    fx.add("unit_binds_the_initial_tempo_checkpoint_before_block_execution", &config, w);

    // rejects_a_zone_witness_without_the_parent_state_root_node
    let mut w = minimal_batch_witness();
    w.parent_header.inner.state_root = B256::repeat_byte(1);
    let ph = w.parent_header.hash_slow();
    w.zone_blocks.push(block(1, ph, 0, checkpoint_import(vec![Bytes::from([0x01])])));
    fx.add("unit_rejects_a_zone_witness_without_the_parent_state_root_node", &config, w);

    // ZoneChainId errors.
    let mut w = minimal_batch_witness();
    w.public_inputs.parent_chain_id = 0;
    w.zone_blocks.push(block(1, B256::ZERO, 0, checkpoint_import(vec![])));
    fx.add("unit_zone_chain_id_invalid_parent", &config, w.clone());
    w.public_inputs.parent_chain_id = (1 << 20) - 1;
    fx.add("unit_zone_chain_id_parent_too_large", &config, w.clone());
    w.public_inputs.parent_chain_id = tempo_chainspec::spec::MODERATO.chain_id();
    w.public_inputs.zone_id = u32::MAX;
    fx.add("unit_zone_chain_id_zone_out_of_range", &config, w);

    // validates_complete_millisecond_timestamps_before_execution, through prove_zone_batch.
    for (name, ts, ms) in [
        ("unit_timestamp_millis_part_1000", 100u64, 1000u64),
        ("unit_timestamp_regression", 100, 499),
        ("unit_timestamp_overflow", u64::MAX, 0),
        ("unit_timestamp_equal_ms", 100, 500),
        ("unit_timestamp_later_ms", 100, 501),
    ] {
        let mut w = bound_witness(100, 500);
        let ph = w.parent_header.hash_slow();
        let mut b = block(1, ph, ts, full_import(w.tempo_state_witness.initial_tempo_header_rlp.clone()));
        b.timestamp_millis_part = ms;
        b.finalize_withdrawal_batch_count = Some(U256::ZERO);
        w.zone_blocks.push(b);
        fx.add(name, &config, w);
    }
    let mut w = bound_witness(u64::MAX, 0);
    let ph = w.parent_header.hash_slow();
    let mut b = block(1, ph, 0, full_import(Bytes::from([0x01])));
    b.finalize_withdrawal_batch_count = Some(U256::ZERO);
    w.zone_blocks.push(b);
    fx.add("unit_parent_timestamp_overflow", &config, w);

    // batch_shape_rejects_intermediate_finalization
    let mut w = bound_witness(0, 0);
    let ph = w.parent_header.hash_slow();
    let mut b = block(1, ph, 100, full_import(Bytes::from([0x01])));
    b.finalize_withdrawal_batch_count = Some(U256::ZERO);
    w.zone_blocks.push(b.clone());
    let mut b2 = b;
    b2.number = 2;
    w.zone_blocks.push(b2);
    fx.add("unit_batch_shape_rejects_intermediate_finalization", &config, w);

    // batch_shape_rejects_checkpoint_only_batch
    let mut w = bound_witness(0, 0);
    let ph = w.parent_header.hash_slow();
    w.zone_blocks.push(block(1, ph, 100, checkpoint_import(vec![Bytes::from([0x01]), Bytes::from([0x02])])));
    fx.add("unit_batch_shape_rejects_checkpoint_only_batch", &config, w);

    // final_full_block_requires_withdrawal_finalization (both halves)
    let mut w = bound_witness(0, 0);
    let ph = w.parent_header.hash_slow();
    w.zone_blocks.push(block(1, ph, 0, full_import(Bytes::from([0x01]))));
    fx.add("unit_final_full_block_requires_withdrawal_finalization", &config, w.clone());
    w.zone_blocks[0].tempo_import = checkpoint_import(Vec::new());
    w.zone_blocks[0].finalize_withdrawal_batch_count = Some(U256::ZERO);
    fx.add("unit_missing_tempo_headers", &config, w);

    // accepts_one_header_checkpoint_only_input (then, as the last block, the batch shape fails)
    let mut w = bound_witness(0, 0);
    let ph = w.parent_header.hash_slow();
    w.zone_blocks.push(block(1, ph, 0, checkpoint_import(vec![Bytes::from([0x01])])));
    fx.add("unit_accepts_one_header_checkpoint_only_input", &config, w);

    // rejects_portal_work_above_capacity (both arms)
    for (name, deposit_count, token_count) in [
        ("unit_portal_work_deposits_above_capacity", MAX_UNPROCESSED_DEPOSITS + 1, 0usize),
        ("unit_portal_work_tokens_above_capacity", 0, MAX_UNPROCESSED_TOKEN_ENABLEMENTS + 1),
    ] {
        let mut w = bound_witness(0, 0);
        let ph = w.parent_header.hash_slow();
        let mut b = block(
            1,
            ph,
            0,
            TempoImport::Full {
                header_rlp: Bytes::from([0x01]),
                deposits: vec![
                    tempo_zone_contracts::QueuedDeposit {
                        depositType: tempo_zone_contracts::DepositType::Deposit,
                        depositData: Bytes::new(),
                        rejected: false,
                    };
                    deposit_count
                ],
                decryptions: Vec::new(),
                enabled_tokens: vec![
                    tempo_zone_contracts::EnabledToken {
                        token: Address::ZERO,
                        name: String::new(),
                        symbol: String::new(),
                        currency: String::new(),
                    };
                    token_count
                ],
            },
        );
        b.finalize_withdrawal_batch_count = Some(U256::ZERO);
        w.zone_blocks.push(b);
        fx.add(name, &config, w);
    }

    // Checkpoint-only blocks with operational inputs, and finalization sender checks.
    let mut w = bound_witness(0, 0);
    let ph = w.parent_header.hash_slow();
    let mut b = block(1, ph, 0, checkpoint_import(vec![Bytes::from([0x01])]));
    b.transactions = vec![Bytes::from([0x02])];
    w.zone_blocks.push(b);
    fx.add("unit_checkpoint_only_with_transactions", &config, w.clone());
    w.zone_blocks[0].transactions.clear();
    w.zone_blocks[0].finalize_withdrawal_batch_encrypted_senders = vec![Bytes::new()];
    fx.add("unit_checkpoint_only_with_senders", &config, w.clone());
    w.zone_blocks[0].finalize_withdrawal_batch_encrypted_senders.clear();
    w.zone_blocks[0].finalize_withdrawal_batch_count = Some(U256::ZERO);
    fx.add("unit_checkpoint_only_with_finalize", &config, w);

    let mut w = bound_witness(0, 0);
    let ph = w.parent_header.hash_slow();
    let mut b = block(1, ph, 0, full_import(Bytes::from([0x01])));
    b.finalize_withdrawal_batch_count = Some(U256::from(2));
    b.finalize_withdrawal_batch_encrypted_senders = vec![Bytes::new()];
    w.zone_blocks.push(b);
    fx.add("unit_finalization_sender_count_mismatch", &config, w.clone());
    w.zone_blocks[0].finalize_withdrawal_batch_count = Some(U256::MAX);
    fx.add("unit_finalization_sender_count_mismatch_u256", &config, w.clone());
    w.zone_blocks[0].finalize_withdrawal_batch_count = None;
    fx.add("unit_finalization_senders_without_count", &config, w);

    // prepares_zone_next_block_environment: the same block, executed by prove_zone_batch.
    let w0 = minimal_batch_witness();
    let mut w = bound_witness(0, 0);
    let ph = w.parent_header.hash_slow();
    let mut b = block(1, ph, 0, full_import(w0.tempo_state_witness.initial_tempo_header_rlp.clone()));
    b.timestamp_millis_part = 321;
    b.finalize_withdrawal_batch_count = Some(U256::ZERO);
    w.zone_blocks.push(b);
    fx.add("unit_prepares_zone_next_block_environment", &config, w);

    // Block number and parent checks.
    let mut w = bound_witness(0, 0);
    let ph = w.parent_header.hash_slow();
    let mut b = block(5, ph, 0, full_import(w.tempo_state_witness.initial_tempo_header_rlp.clone()));
    b.finalize_withdrawal_batch_count = Some(U256::ZERO);
    w.zone_blocks.push(b);
    fx.add("unit_block_number_mismatch", &config, w.clone());
    w.parent_header.inner.number = u64::MAX;
    w.zone_blocks[0].parent_hash = w.parent_header.hash_slow();
    fx.add("unit_block_number_overflow", &config, w.clone());
    w.parent_header.inner.number = 0;
    w.zone_blocks[0].number = 1;
    fx.add("unit_parent_hash_mismatch", &config, w.clone());
    w.parent_header.inner.base_fee_per_gas = None;
    w.zone_blocks[0].parent_hash = w.parent_header.hash_slow();
    fx.add("unit_missing_parent_base_fee", &config, w);
}


/// A small executing witness used as the base of the malformed_* encodings.
pub fn sample_witness() -> BatchWitness {
    let mut w = bound_witness(0, 0);
    let ph = w.parent_header.hash_slow();
    let mut b = block(1, ph, 0, full_import(w.tempo_state_witness.initial_tempo_header_rlp.clone()));
    b.finalize_withdrawal_batch_count = Some(U256::ZERO);
    b.transactions = vec![Bytes::from([0x01])];
    w.zone_blocks.push(b);
    w
}

pub struct Offsets {
    pub bytes: Vec<u8>,
    pub parent_header: usize,
    pub block_count: usize,
    pub import_kind: usize,
    pub deposits_len: usize,
    pub has_finalize: usize,
    pub tx_count: usize,
}

fn u64_at(b: &[u8], at: usize) -> usize {
    u64::from_le_bytes(b[at..at + 8].try_into().unwrap()) as usize
}

/// Byte offsets of some fields in the SPFW encoding of sample_witness().
pub fn sample_encoding_offsets(config: &SpfConfig) -> Offsets {
    let bytes = crate::spfw::encode(config, &sample_witness());
    let cfg_len = u64_at(&bytes, 8);
    let parent_header = 16 + cfg_len + 72;
    let block_count = parent_header + 8 + u64_at(&bytes, parent_header);
    let import_kind = block_count + 8 + 8 + 32 + 8 + 8 + 20;
    let header = import_kind + 8;
    let deposits_len = header + 8 + u64_at(&bytes, header);
    let decryptions = deposits_len + 8 + u64_at(&bytes, deposits_len);
    let tokens = decryptions + 8 + u64_at(&bytes, decryptions);
    let has_finalize = tokens + 8 + u64_at(&bytes, tokens);
    let senders = has_finalize + 8 + 32;
    assert_eq!(u64_at(&bytes, senders), 0);
    let tx_count = senders + 8;
    assert_eq!(u64_at(&bytes, tx_count), 1);
    Offsets { bytes, parent_header, block_count, import_kind, deposits_len, has_finalize, tx_count }
}
