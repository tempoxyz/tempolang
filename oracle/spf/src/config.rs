//! Config TLV body (docs/ARCHITECTURE.md, SPFW v1).

use alloy_eips::{eip6110::MAINNET_DEPOSIT_CONTRACT_ADDRESS, eip7840::BlobParams};
use alloy_primitives::U256;
use reth_chainspec::{EthChainSpec as _, EthereumHardfork, EthereumHardforks as _, ForkCondition};
use tempo_chainspec::{hardfork::TempoHardfork, spec::TempoHardforks as _};
use zone_spf::SpfConfig;

pub const TAG_CHAIN_ID: u64 = 0x01;
pub const TAG_ZONE_ID: u64 = 0x02;
pub const TAG_PORTAL: u64 = 0x03;
pub const TAG_EPOCH_LENGTH: u64 = 0x04;
pub const TAG_DEPOSIT_CONTRACT: u64 = 0x05;
pub const TAG_ETH_FORK_BASE: u64 = 0x100;
pub const TAG_TEMPO_FORK_BASE: u64 = 0x200;
pub const TAG_BLOB_CANCUN: u64 = 0x300;
pub const TAG_BLOB_PRAGUE: u64 = 0x301;
pub const TAG_BLOB_OSAKA: u64 = 0x302;
pub const TAG_BLOB_SCHEDULED: u64 = 0x303;

fn fork(out: &mut Vec<u8>, condition: ForkCondition) {
    match condition {
        ForkCondition::Never => out.extend_from_slice(&0u64.to_le_bytes()),
        ForkCondition::Block(n) => {
            out.extend_from_slice(&1u64.to_le_bytes());
            out.extend_from_slice(&n.to_le_bytes());
        }
        ForkCondition::Timestamp(t) => {
            out.extend_from_slice(&2u64.to_le_bytes());
            out.extend_from_slice(&t.to_le_bytes());
        }
        ForkCondition::TTD { activation_block_number, fork_block, total_difficulty } => {
            out.extend_from_slice(&3u64.to_le_bytes());
            out.extend_from_slice(&activation_block_number.to_le_bytes());
            out.extend_from_slice(&u64::from(fork_block.is_some()).to_le_bytes());
            out.extend_from_slice(&fork_block.unwrap_or_default().to_le_bytes());
            out.extend_from_slice(&U256::from(total_difficulty).to_be_bytes::<32>());
        }
    }
}

fn blob(out: &mut Vec<u8>, p: &BlobParams) {
    out.extend_from_slice(&p.target_blob_count.to_le_bytes());
    out.extend_from_slice(&p.max_blob_count.to_le_bytes());
    out.extend_from_slice(&p.update_fraction.to_le_bytes());
    out.extend_from_slice(&p.min_blob_fee.to_le_bytes());
    out.extend_from_slice(&p.max_blobs_per_tx.to_le_bytes());
    out.extend_from_slice(&p.blob_base_cost.to_le_bytes());
}

fn tlv(out: &mut Vec<u8>, tag: u64, value: &[u8]) {
    out.extend_from_slice(&tag.to_le_bytes());
    out.extend_from_slice(&(value.len() as u64).to_le_bytes());
    out.extend_from_slice(value);
}

/// The config TLV body for this SpfConfig, every tag once, ascending.
pub fn encode(config: &SpfConfig) -> Vec<u8> {
    let spec = config.chain_spec();
    let tempo = &spec.inner;
    let mut out = Vec::new();
    tlv(&mut out, TAG_CHAIN_ID, &spec.chain_id().to_le_bytes());
    tlv(&mut out, TAG_ZONE_ID, &u64::from(spec.zone_id()).to_le_bytes());
    tlv(&mut out, TAG_PORTAL, config.portal().as_slice());
    let epoch = tempo.info.epoch_length().map(|n| n.get()).unwrap_or(1);
    tlv(&mut out, TAG_EPOCH_LENGTH, &epoch.to_le_bytes());
    let deposit = tempo
        .inner
        .deposit_contract
        .map(|d| d.address)
        .unwrap_or(MAINNET_DEPOSIT_CONTRACT_ADDRESS);
    tlv(&mut out, TAG_DEPOSIT_CONTRACT, deposit.as_slice());
    for (i, hf) in EthereumHardfork::VARIANTS.iter().enumerate() {
        let mut v = Vec::new();
        fork(&mut v, spec.ethereum_fork_activation(*hf));
        tlv(&mut out, TAG_ETH_FORK_BASE + i as u64, &v);
    }
    for (i, hf) in TempoHardfork::VARIANTS.iter().enumerate() {
        let mut v = Vec::new();
        fork(&mut v, spec.tempo_fork_activation(*hf));
        tlv(&mut out, TAG_TEMPO_FORK_BASE + i as u64, &v);
    }
    let bp = &tempo.inner.blob_params;
    for (tag, p) in [(TAG_BLOB_CANCUN, &bp.cancun), (TAG_BLOB_PRAGUE, &bp.prague), (TAG_BLOB_OSAKA, &bp.osaka)] {
        let mut v = Vec::new();
        blob(&mut v, p);
        tlv(&mut out, tag, &v);
    }
    let mut v = Vec::new();
    v.extend_from_slice(&(bp.scheduled.len() as u64).to_le_bytes());
    for (ts, p) in &bp.scheduled {
        v.extend_from_slice(&ts.to_le_bytes());
        blob(&mut v, p);
    }
    tlv(&mut out, TAG_BLOB_SCHEDULED, &v);
    out
}
