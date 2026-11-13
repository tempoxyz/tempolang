//! SPFW v1 encoder (docs/spf/DESIGN.md, "Input: SPFW v1").

use alloy_primitives::Bytes;
use alloy_sol_types::SolValue as _;
use zone_spf::{BatchWitness, SpfConfig, TempoImport};

pub const MAGIC: &[u8; 8] = b"SPFW\0\0\0\x01";

#[derive(Default)]
pub struct W(pub Vec<u8>);

impl W {
    pub fn u64(&mut self, v: u64) {
        self.0.extend_from_slice(&v.to_le_bytes());
    }
    pub fn raw(&mut self, b: &[u8]) {
        self.0.extend_from_slice(b);
    }
    pub fn bytes(&mut self, b: &[u8]) {
        self.u64(b.len() as u64);
        self.raw(b);
    }
    pub fn list(&mut self, items: &[Bytes]) {
        self.u64(items.len() as u64);
        for item in items {
            self.bytes(item);
        }
    }
}

/// Encode with an explicit config body (mutations may substitute one).
pub fn encode_with_config(config_body: &[u8], w: &BatchWitness) -> Vec<u8> {
    let mut o = W::default();
    o.raw(MAGIC);
    o.bytes(config_body);
    let p = &w.public_inputs;
    o.u64(p.parent_chain_id);
    o.u64(u64::from(p.zone_id));
    o.u64(p.tempo_block_number);
    o.u64(p.anchor_block_number);
    o.raw(p.anchor_block_hash.as_slice());
    o.u64(p.expected_withdrawal_batch_index);
    o.bytes(&alloy_rlp::encode(&w.parent_header));
    o.u64(w.zone_blocks.len() as u64);
    for b in &w.zone_blocks {
        o.u64(b.number);
        o.raw(b.parent_hash.as_slice());
        o.u64(b.timestamp);
        o.u64(b.timestamp_millis_part);
        o.raw(b.beneficiary.as_slice());
        match &b.tempo_import {
            TempoImport::Full { header_rlp, deposits, decryptions, enabled_tokens } => {
                o.u64(0);
                o.bytes(header_rlp);
                o.bytes(&deposits.abi_encode());
                o.bytes(&decryptions.abi_encode());
                o.bytes(&enabled_tokens.abi_encode());
            }
            TempoImport::CheckpointOnly { headers_rlp } => {
                o.u64(1);
                o.list(headers_rlp);
            }
        }
        o.u64(u64::from(b.finalize_withdrawal_batch_count.is_some()));
        o.raw(&b.finalize_withdrawal_batch_count.unwrap_or_default().to_be_bytes::<32>());
        o.list(&b.finalize_withdrawal_batch_encrypted_senders);
        o.list(&b.transactions);
    }
    o.list(&w.zone_state_witness.node_pool);
    o.list(&w.zone_state_witness.bytecodes);
    o.bytes(&w.tempo_state_witness.initial_tempo_header_rlp);
    o.list(&w.tempo_state_witness.node_pool);
    o.list(&w.tempo_ancestry_headers);
    o.0
}

pub fn encode(config: &SpfConfig, w: &BatchWitness) -> Vec<u8> {
    encode_with_config(&crate::config::encode(config), w)
}
