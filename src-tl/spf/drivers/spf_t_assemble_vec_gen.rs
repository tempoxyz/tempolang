// Generator of src-tl/spf/drivers/spf_t_assemble_vec.bin (owner: driver+assembly lane):
// copy to tempoxyz/zones@d62366c5 crates/spf/tests/ and run
//   cargo test -p zone-spf --test zz_lane3_asm -- --nocapture   (writes /tmp/spf3_asm_vec.bin)

use std::{io::Write, sync::Arc};
use alloy_consensus::{Header, Signed, TxLegacy, TxReceipt};
use alloy_eips::eip2718::Encodable2718;
use alloy_evm::{EvmEnv, block::BlockExecutionResult, eth::EthBlockExecutionCtx};
use alloy_primitives::{Address, B256, Bloom, Bytes, Log, TxKind, U256, b256};
use reth_chainspec::{EthChainSpec, EthereumHardforks};
use reth_evm::execute::BlockAssemblerInput;
use reth_primitives_traits::SealedHeader;
use reth_storage_api::noop::NoopProvider;
use revm::{context::BlockEnv, database::BundleState};
use tempo_evm::{TempoBlockAssembler, TempoBlockEnv, TempoBlockExecutionCtx, TempoEvmConfig};
use tempo_primitives::{TempoHeader, TempoPrimitives, TempoReceipt, TempoTxEnvelope, TempoTxType, transaction::envelope::TEMPO_SYSTEM_TX_SIGNATURE};
use std::borrow::Cow;

fn put_u64(o: &mut Vec<u8>, v: u64) { o.extend_from_slice(&v.to_le_bytes()); }
fn put_bytes(o: &mut Vec<u8>, b: &[u8]) { put_u64(o, b.len() as u64); o.extend_from_slice(b); }

#[test]
fn lane3_assembler_vectors() {
    let tempo = tempo_chainspec::spec::MODERATO.clone();
    let mut genesis = tempo.genesis().clone();
    genesis.config.chain_id = zone_primitives::constants::zone_chain_id(tempo.chain_id(), 1).unwrap();
    let zone = Arc::new(zone_chainspec::ZoneChainSpec::from_genesis(genesis).unwrap());
    let spec = zone.inner.clone();
    let bp = spec.blob_params_at_timestamp(1_000).unwrap();
    let mut out = Vec::new();
    put_u64(&mut out, bp.target_blob_count);
    put_u64(&mut out, bp.max_blob_count);
    put_u64(&mut out, bp.update_fraction as u64);
    put_u64(&mut out, bp.min_blob_fee as u64);
    put_u64(&mut out, bp.max_blobs_per_tx);
    put_u64(&mut out, bp.blob_base_cost);
    println!("cancun@0 {} shanghai@0 {} prague@0 {} london@0 {} paris@1 {}", spec.is_cancun_active_at_timestamp(0), spec.is_shanghai_active_at_timestamp(0), spec.is_prague_active_at_timestamp(0), spec.is_london_active_at_block(0), spec.is_paris_active_at_block(1));
    // cases: (ntx, parent excess, parent blob used, parent base fee, parent number)
    let cases: Vec<(usize, Option<u64>, Option<u64>, Option<u64>, u64)> = vec![
        (1, Some(0), Some(0), Some(0), 0),
        (3, Some(0), Some(0), Some(0), 41),
        (2, None, None, Some(0), 7),
        (2, Some(5_000_000), Some(0), Some(0), 9),
        (2, Some(5_000_000), Some(131072), Some(1_000_000_000_000), 9),
        (2, Some(800_000), Some(0), Some(7), 9),
        (130, Some(0), Some(0), Some(0), 100),
    ];
    put_u64(&mut out, cases.len() as u64);
    for (ci, (ntx, excess, bused, bfee, pnum)) in cases.into_iter().enumerate() {
        let parent = TempoHeader {
            inner: Header {
                number: pnum,
                timestamp: 1_000 + pnum,
                gas_limit: 30_000_000 + ci as u64,
                base_fee_per_gas: bfee,
                excess_blob_gas: excess,
                blob_gas_used: bused,
                state_root: B256::repeat_byte(0x11),
                parent_beacon_block_root: Some(B256::ZERO),
                withdrawals_root: Some(B256::repeat_byte(3)),
                requests_hash: Some(B256::repeat_byte(4)),
                ..Default::default()
            },
            timestamp_millis_part: 250,
            ..Default::default()
        };
        let parent_rlp = alloy_rlp::encode(&parent);
        let sealed = SealedHeader::seal_slow(parent.clone());
        let ts = parent.inner.timestamp + 2;
        let millis = 999 - ci as u64;
        let beneficiary = Address::repeat_byte(0x42 + ci as u8);
        let mut txs = Vec::new();
        let mut receipts = Vec::new();
        let mut cum = 0u64;
        for k in 0..ntx {
            let tx = TxLegacy {
                chain_id: Some(zone.chain_id()),
                nonce: k as u64,
                gas_price: 0,
                gas_limit: 0,
                to: TxKind::Call(Address::repeat_byte(0x1c)),
                value: U256::ZERO,
                input: Bytes::from(vec![k as u8; (k * 37) % 300]),
            };
            txs.push(TempoTxEnvelope::Legacy(Signed::new_unhashed(tx, TEMPO_SYSTEM_TX_SIGNATURE)));
            cum += 21_000 + k as u64;
            let logs = (0..(k % 3)).map(|j| Log::new_unchecked(Address::repeat_byte(j as u8 + 1), vec![B256::repeat_byte(k as u8); j + 1], Bytes::from(vec![7u8; j * 40]))).collect();
            receipts.push(TempoReceipt { tx_type: [TempoTxType::Legacy, TempoTxType::Eip1559, TempoTxType::AA, TempoTxType::Eip2930][k % 4], success: k % 2 == 0, cumulative_gas_used: cum, logs });
        }
        let evm_env = EvmEnv {
            block_env: TempoBlockEnv {
                inner: BlockEnv {
                    number: U256::from(pnum + 1),
                    timestamp: U256::from(ts),
                    beneficiary,
                    basefee: 0,
                    gas_limit: parent.inner.gas_limit,
                    prevrandao: Some(B256::ZERO),
                    ..Default::default()
                },
                timestamp_millis_part: millis,
                ..Default::default()
            },
            ..Default::default()
        };
        let ctx = TempoBlockExecutionCtx {
            inner: EthBlockExecutionCtx {
                parent_hash: sealed.hash(),
                parent_beacon_block_root: Some(B256::ZERO),
                ommers: &[],
                withdrawals: Some(Cow::Borrowed(&[])),
                extra_data: Bytes::new(),
                tx_count_hint: None,
                slot_number: None,
            },
            general_gas_limit: 0,
            shared_gas_limit: 0,
            consensus_context: None,
        };
        let output = BlockExecutionResult { receipts: receipts.clone(), requests: Default::default(), gas_used: cum, blob_gas_used: 0 };
        let bundle = BundleState::default();
        let provider = NoopProvider::<tempo_chainspec::TempoChainSpec, TempoPrimitives>::new(spec.clone());
        let state_root = b256!("0x00000000000000000000000000000000000000000000000000000000000000aa");
        let block = TempoBlockAssembler::new(spec.clone()).assemble_block(
            BlockAssemblerInput::<TempoEvmConfig, TempoHeader>::new(evm_env, ctx, &sealed, txs.clone(), &output, &bundle, &provider, state_root, None),
            None, None, None).unwrap();
        let hdr_rlp = alloy_rlp::encode(&block.header);
        let mut bloom = Bloom::ZERO;
        put_u64(&mut out, ts);
        put_u64(&mut out, millis);
        put_bytes(&mut out, &parent_rlp);
        out.extend_from_slice(sealed.hash().as_slice());
        out.extend_from_slice(beneficiary.as_slice());
        put_u64(&mut out, ntx as u64);
        for tx in &txs { put_bytes(&mut out, &tx.encoded_2718()); }
        for r in &receipts {
            let wb = r.with_bloom_ref();
            bloom |= wb.logs_bloom;
            put_u64(&mut out, r.tx_type as u64);
            put_u64(&mut out, r.success as u64);
            put_u64(&mut out, r.cumulative_gas_used);
            put_bytes(&mut out, &alloy_rlp::encode(&r.logs));
        }
        out.extend_from_slice(bloom.as_slice());
        put_u64(&mut out, cum);
        put_bytes(&mut out, &hdr_rlp);
        println!("case {ci}: excess {:?} hash {}", block.header.inner.excess_blob_gas, alloy_primitives::keccak256(&hdr_rlp));
    }
    std::fs::File::create("/tmp/spf3_asm_vec.bin").unwrap().write_all(&out).unwrap();
}
