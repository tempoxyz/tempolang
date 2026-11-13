//! Scenario environment: zone pre-state, fabricated Tempo (L1) chain with real state tries, and
//! batch assembly that uses the Rust SPF itself to link block hashes and fill public inputs.

use std::{collections::BTreeMap, sync::Arc};

use alloy_consensus::{Header, Sealable as _};
use alloy_primitives::{Address, B256, Bytes, U256, keccak256};
use reth_chainspec::EthChainSpec as _;
use tempo_primitives::TempoHeader;
use zone_chainspec::ZoneChainSpec;
use zone_primitives::constants::{TEMPO_STATE_ADDRESS, ZONE_INBOX_ADDRESS};
use zone_spf::{
    BatchWitness, DecryptionData, EnabledToken, Error, PublicInputs, QueuedDeposit, SpfConfig, StatelessSparseTrieError,
    TempoImport, TempoStateWitness, WitnessDatabaseError, ZoneBlock, ZoneStateWitness, prove_zone_batch,
};

use crate::trie::{self, Account, State, Targets};

/// One fabricated Tempo block: number = chain.initial.number + 1 + index.
#[derive(Clone, Debug)]
pub struct L1Block {
    pub timestamp: u64,
    pub millis: u64,
    pub state: State,
}

#[derive(Clone, Debug)]
pub struct L1Chain {
    pub initial: TempoHeader,
    pub blocks: Vec<L1Block>,
}

impl L1Chain {
    pub fn new(initial: TempoHeader) -> Self {
        Self { initial, blocks: Vec::new() }
    }

    pub fn last_number(&self) -> u64 {
        self.initial.inner.number + self.blocks.len() as u64
    }

    /// Append a block whose state is the previous block's state (or base) after f.
    pub fn push(&mut self, timestamp: u64, base: &State, f: impl FnOnce(&mut State)) -> u64 {
        let mut state = self.blocks.last().map(|b| b.state.clone()).unwrap_or_else(|| base.clone());
        f(&mut state);
        self.blocks.push(L1Block { timestamp, millis: 0, state });
        self.last_number()
    }

    pub fn headers(&self) -> Vec<TempoHeader> {
        let mut parent = self.initial.hash_slow();
        let mut out = Vec::new();
        for (i, b) in self.blocks.iter().enumerate() {
            let header = TempoHeader {
                inner: Header {
                    number: self.initial.inner.number + 1 + i as u64,
                    timestamp: b.timestamp,
                    parent_hash: parent,
                    state_root: trie::state_root(&b.state),
                    ..Default::default()
                },
                timestamp_millis_part: b.millis,
                ..Default::default()
            };
            parent = header.hash_slow();
            out.push(header);
        }
        out
    }

    pub fn header(&self, number: u64) -> TempoHeader {
        self.headers()[(number - self.initial.inner.number - 1) as usize].clone()
    }

    pub fn rlp(&self, number: u64) -> Bytes {
        if number == self.initial.inner.number {
            return Bytes::from(alloy_rlp::encode(&self.initial));
        }
        Bytes::from(alloy_rlp::encode(self.header(number)))
    }

    /// Tempo node pool: per block number, the targets (None = full trie).
    pub fn nodes(&self, targets: Option<&BTreeMap<u64, Targets>>) -> Vec<Bytes> {
        let mut pool = BTreeMap::<B256, Bytes>::new();
        for (i, b) in self.blocks.iter().enumerate() {
            let number = self.initial.inner.number + 1 + i as u64;
            let t = match targets {
                None => Targets::full(),
                Some(map) => match map.get(&number) {
                    Some(t) => t.clone(),
                    None => continue,
                },
            };
            for node in trie::witness(&b.state, &t).1 {
                pool.entry(keccak256(&node)).or_insert(node);
            }
        }
        pool.into_values().collect()
    }
}

#[derive(Clone, Debug)]
pub enum Import {
    Full { l1: u64, deposits: Vec<QueuedDeposit>, decryptions: Vec<DecryptionData>, tokens: Vec<EnabledToken> },
    Checkpoint { l1: Vec<u64> },
}

impl Import {
    pub fn full(l1: u64) -> Self {
        Self::Full { l1, deposits: vec![], decryptions: vec![], tokens: vec![] }
    }
    fn last(&self) -> u64 {
        match self {
            Self::Full { l1, .. } => *l1,
            Self::Checkpoint { l1 } => *l1.last().expect("checkpoint import needs headers"),
        }
    }
}

#[derive(Clone, Debug)]
pub struct BlockSpec {
    pub timestamp: u64,
    pub millis: u64,
    pub beneficiary: Address,
    pub import: Import,
    pub finalize: Option<U256>,
    pub senders: Vec<Bytes>,
    pub txs: Vec<Bytes>,
}

impl BlockSpec {
    pub fn new(timestamp: u64, import: Import) -> Self {
        Self { timestamp, millis: 0, beneficiary: Address::ZERO, import, finalize: None, senders: vec![], txs: vec![] }
    }
    pub fn finalize(mut self, count: u64) -> Self {
        self.finalize = Some(U256::from(count));
        self
    }
    pub fn txs(mut self, txs: Vec<Bytes>) -> Self {
        self.txs = txs;
        self
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Mode {
    Full,
    Minimal,
}

#[derive(Clone, Debug)]
pub struct World {
    pub config: SpfConfig,
    pub parent_chain_id: u64,
    pub zone_id: u32,
    pub zone: State,
    pub parent: TempoHeader,
    pub l1: L1Chain,
    /// Base Tempo state copied into the first fabricated block.
    pub l1_base: State,
}

pub struct Built {
    pub witness: BatchWitness,
    pub result: Result<zone_spf::BatchOutput, Error>,
}

impl World {
    pub fn config_from_genesis(genesis: &alloy_genesis::Genesis, parent_chain_id: u64, zone_id: u32) -> SpfConfig {
        let mut genesis = genesis.clone();
        genesis.config.chain_id = zone_primitives::constants::zone_chain_id(parent_chain_id, zone_id).unwrap();
        SpfConfig::new(Arc::new(ZoneChainSpec::from_genesis(genesis).expect("zone genesis")))
    }

    /// A world whose parent is the chain spec's genesis header and whose state is the genesis alloc.
    pub fn from_genesis(genesis: &alloy_genesis::Genesis, parent_chain_id: u64, zone_id: u32) -> Self {
        let config = Self::config_from_genesis(genesis, parent_chain_id, zone_id);
        let zone = trie::from_genesis(genesis);
        let parent = config.chain_spec().genesis_header().clone();
        assert_eq!(trie::state_root(&zone), parent.inner.state_root, "genesis state root");
        Self {
            config,
            parent_chain_id,
            zone_id,
            zone,
            parent,
            l1: L1Chain::new(TempoHeader::default()),
            l1_base: State::new(),
        }
    }

    pub fn zone_account(&mut self, a: Address) -> &mut Account {
        self.zone.entry(a).or_default()
    }

    /// Re-anchor the parent header on the current zone state (after editing self.zone).
    pub fn reseal_parent(&mut self) {
        self.parent.inner.state_root = trie::state_root(&self.zone);
    }

    /// Point the zone's TempoState at the current initial L1 header and reseal.
    pub fn bind_tempo_checkpoint(&mut self) {
        let hash = self.l1.initial.hash_slow();
        let number = self.l1.initial.inner.number;
        let ts = self.zone_account(TEMPO_STATE_ADDRESS);
        set(&mut ts.storage, zone_precompiles::tempo_state::slots::TEMPO_BLOCK_HASH, U256::from_be_bytes(hash.0));
        set(&mut ts.storage, zone_precompiles::tempo_state::slots::TEMPO_BLOCK_NUMBER, U256::from(number));
        self.reseal_parent();
    }

    fn zone_blocks(&self, blocks: &[BlockSpec]) -> Vec<ZoneBlock> {
        blocks
            .iter()
            .enumerate()
            .map(|(i, b)| ZoneBlock {
                number: self.parent.inner.number + 1 + i as u64,
                parent_hash: if i == 0 { self.parent.hash_slow() } else { B256::ZERO },
                timestamp: b.timestamp,
                timestamp_millis_part: b.millis,
                beneficiary: b.beneficiary,
                tempo_import: match &b.import {
                    Import::Full { l1, deposits, decryptions, tokens } => TempoImport::Full {
                        header_rlp: self.l1.rlp(*l1),
                        deposits: deposits.clone(),
                        decryptions: decryptions.clone(),
                        enabled_tokens: tokens.clone(),
                    },
                    Import::Checkpoint { l1 } => {
                        TempoImport::CheckpointOnly { headers_rlp: l1.iter().map(|n| self.l1.rlp(*n)).collect() }
                    }
                },
                finalize_withdrawal_batch_count: b.finalize,
                finalize_withdrawal_batch_encrypted_senders: b.senders.clone(),
                transactions: b.txs.clone(),
            })
            .collect()
    }

    fn zone_witness(&self, t: &Targets) -> ZoneStateWitness {
        let (_, node_pool, bytecodes) = trie::witness(&self.zone, t);
        ZoneStateWitness { node_pool, bytecodes }
    }

    /// Assemble a batch: anchor_extra Tempo headers past the final checkpoint go into the
    /// ancestry list. Parent hashes of blocks 1.. and the expected withdrawal batch index are
    /// taken from the Rust SPF's own mismatch errors, so the batch is valid by construction
    /// whenever its contents are.
    pub fn build(&self, blocks: &[BlockSpec], anchor_extra: u64, mode: Mode) -> Built {
        let tempo_number = blocks.last().map(|b| b.import.last()).unwrap_or(self.l1.initial.inner.number);
        let anchor = tempo_number + anchor_extra;
        let anchor_hash = if anchor == self.l1.initial.inner.number {
            self.l1.initial.hash_slow()
        } else {
            keccak256(self.l1.rlp(anchor))
        };
        let mut witness = BatchWitness {
            public_inputs: PublicInputs {
                parent_chain_id: self.parent_chain_id,
                zone_id: self.zone_id,
                tempo_block_number: tempo_number,
                anchor_block_number: anchor,
                anchor_block_hash: anchor_hash,
                expected_withdrawal_batch_index: 0,
            },
            parent_header: self.parent.clone(),
            zone_blocks: self.zone_blocks(blocks),
            zone_state_witness: self.zone_witness(&Targets::full()),
            tempo_state_witness: TempoStateWitness {
                initial_tempo_header_rlp: self.l1.rlp(self.l1.initial.inner.number),
                node_pool: self.l1.nodes(None),
            },
            tempo_ancestry_headers: (tempo_number + 1..=anchor).map(|n| self.l1.rlp(n)).collect(),
        };
        // Link block hashes.
        for i in 1..witness.zone_blocks.len() {
            let mut prefix = witness.clone();
            prefix.zone_blocks.truncate(i + 1);
            match prove_zone_batch(&self.config, prefix) {
                Err(Error::BlockParentHashMismatch { block_index, expected, .. }) if block_index == i => {
                    witness.zone_blocks[i].parent_hash = expected;
                }
                other => {
                    eprintln!("  (linking stopped at block {i}: {})", crate::expected::line(&other));
                    break;
                }
            }
        }
        let mut result = prove_zone_batch(&self.config, witness.clone());
        if let Err(Error::WithdrawalBatchIndexMismatch { actual, .. }) = result {
            witness.public_inputs.expected_withdrawal_batch_index = actual;
            result = prove_zone_batch(&self.config, witness.clone());
        }
        if mode == Mode::Minimal {
            witness = self.minimize(witness, &result);
        }
        Built { witness, result }
    }

    /// Shrink both state witnesses to what execution needs while keeping the exact same result.
    /// Phase 1 follows the SPF's own missing-proof errors (they name the account / slot). Reads
    /// that fail inside precompiles or system calls surface as generic errors, so phase 2 starts
    /// from every remaining key and greedily drops keys (chunks, then one at a time) whenever the
    /// result stays identical. The outcome is deterministic and 1-minimal over the keys.
    pub fn minimize(&self, full: BatchWitness, reference: &Result<zone_spf::BatchOutput, Error>) -> BatchWitness {
        let mut keys = KeySet::default();
        keys.zone_accounts.insert(ZONE_INBOX_ADDRESS);
        keys.zone_accounts.insert(TEMPO_STATE_ADDRESS);
        let run = |keys: &KeySet| -> (BatchWitness, Result<zone_spf::BatchOutput, Error>) {
            let mut w = full.clone();
            w.zone_state_witness = self.zone_witness(&keys.zone_targets());
            w.tempo_state_witness.node_pool = self.l1.nodes(Some(&keys.tempo_targets()));
            let r = prove_zone_batch(&self.config, w.clone());
            (w, r)
        };
        // Phase 1.
        for _ in 0..2000 {
            let (w, r) = run(&keys);
            if &r == reference {
                return w;
            }
            let mpt = match &r {
                Err(Error::MptValidation(e)) => Some(*e),
                Err(Error::WitnessDatabase(WitnessDatabaseError::Mpt(e))) => Some(*e),
                _ => None,
            };
            let progressed = match (&r, mpt) {
                (_, Some(StatelessSparseTrieError::IncompleteAccountProof { account })) => {
                    keys.zone_accounts.insert(account)
                }
                (_, Some(StatelessSparseTrieError::IncompleteStorageProof { account, slot })) => {
                    keys.zone_slots.insert((account, slot))
                }
                (Err(Error::MissingTempoStorage { account, slot, block_number }), _) => {
                    keys.tempo.insert((*block_number, *account, Some(U256::from_be_bytes(slot.0))))
                }
                _ => false,
            };
            if !progressed {
                break;
            }
        }
        // Phase 2.
        let known = keys.clone();
        let mut extra = KeySet::default();
        for (a, acct) in &self.zone {
            extra.zone_accounts.insert(*a);
            for s in acct.storage.keys() {
                extra.zone_slots.insert((*a, *s));
            }
        }
        for (i, b) in self.l1.blocks.iter().enumerate() {
            let n = self.l1.initial.inner.number + 1 + i as u64;
            for (a, acct) in &b.state {
                extra.tempo.insert((n, *a, None));
                for s in acct.storage.keys() {
                    extra.tempo.insert((n, *a, Some(*s)));
                }
            }
        }
        let mut candidates: Vec<Key> = extra.list().into_iter().filter(|k| !known.contains(k)).collect();
        let mut current = known.clone();
        for k in &candidates {
            current.insert(k);
        }
        let (w, r) = run(&current);
        if &r != reference {
            eprintln!("  (minimize fell back to full witness: {})", crate::expected::line(&r));
            return full;
        }
        let mut best = w;
        for chunk in [16usize, 4, 1] {
            let mut i = 0;
            while i < candidates.len() {
                let end = (i + chunk).min(candidates.len());
                let mut trial = current.clone();
                for k in &candidates[i..end] {
                    trial.remove(k);
                }
                let (w, r) = run(&trial);
                if &r == reference {
                    current = trial;
                    best = w;
                    candidates.drain(i..end);
                } else {
                    i = end;
                }
            }
        }
        best
    }
}

#[derive(Clone, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub enum Key {
    ZoneAccount(Address),
    ZoneSlot(Address, U256),
    Tempo(u64, Address, Option<U256>),
}

#[derive(Clone, Debug, Default)]
pub struct KeySet {
    pub zone_accounts: std::collections::BTreeSet<Address>,
    pub zone_slots: std::collections::BTreeSet<(Address, U256)>,
    pub tempo: std::collections::BTreeSet<(u64, Address, Option<U256>)>,
}

impl KeySet {
    fn list(&self) -> Vec<Key> {
        let mut v: Vec<Key> = self.zone_accounts.iter().map(|a| Key::ZoneAccount(*a)).collect();
        v.extend(self.zone_slots.iter().map(|(a, s)| Key::ZoneSlot(*a, *s)));
        v.extend(self.tempo.iter().map(|(n, a, s)| Key::Tempo(*n, *a, *s)));
        v
    }
    fn contains(&self, k: &Key) -> bool {
        match k {
            Key::ZoneAccount(a) => self.zone_accounts.contains(a),
            Key::ZoneSlot(a, s) => self.zone_slots.contains(&(*a, *s)),
            Key::Tempo(n, a, s) => self.tempo.contains(&(*n, *a, *s)),
        }
    }
    fn insert(&mut self, k: &Key) {
        match k {
            Key::ZoneAccount(a) => {
                self.zone_accounts.insert(*a);
            }
            Key::ZoneSlot(a, s) => {
                self.zone_slots.insert((*a, *s));
            }
            Key::Tempo(n, a, s) => {
                self.tempo.insert((*n, *a, *s));
            }
        }
    }
    fn remove(&mut self, k: &Key) {
        match k {
            Key::ZoneAccount(a) => {
                self.zone_accounts.remove(a);
            }
            Key::ZoneSlot(a, s) => {
                self.zone_slots.remove(&(*a, *s));
            }
            Key::Tempo(n, a, s) => {
                self.tempo.remove(&(*n, *a, *s));
            }
        }
    }
    fn zone_targets(&self) -> Targets {
        let mut t = Targets::default();
        for a in &self.zone_accounts {
            t.account(*a);
        }
        for (a, s) in &self.zone_slots {
            t.slot(*a, *s);
        }
        t
    }
    fn tempo_targets(&self) -> BTreeMap<u64, Targets> {
        let mut m = BTreeMap::<u64, Targets>::new();
        for (n, a, s) in &self.tempo {
            let t = m.entry(*n).or_default();
            match s {
                Some(s) => {
                    t.slot(*a, *s);
                }
                None => {
                    t.account(*a);
                }
            }
        }
        m
    }
}

pub fn set(storage: &mut BTreeMap<U256, U256>, slot: U256, value: U256) {
    if value.is_zero() {
        storage.remove(&slot);
    } else {
        storage.insert(slot, value);
    }
}
