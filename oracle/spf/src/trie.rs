//! Plain state to MPT root, node pool and bytecodes (full or for a target set).

use std::collections::{BTreeMap, BTreeSet};

use alloy_consensus::constants::KECCAK_EMPTY;
use alloy_primitives::{Address, B256, Bytes, U256, keccak256};
use reth_trie_common::{EMPTY_ROOT_HASH, HashBuilder, Nibbles, TrieAccount, proof::ProofRetainer};

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Account {
    pub nonce: u64,
    pub balance: U256,
    pub code: Option<Bytes>,
    pub storage: BTreeMap<U256, U256>,
}

impl Account {
    pub fn code_hash(&self) -> B256 {
        match &self.code {
            Some(code) if !code.is_empty() => keccak256(code),
            _ => KECCAK_EMPTY,
        }
    }
}

pub type State = BTreeMap<Address, Account>;

/// Which keys the witness must prove. full = every key.
#[derive(Clone, Debug, Default)]
pub struct Targets {
    pub full: bool,
    pub accounts: BTreeSet<Address>,
    pub slots: BTreeMap<Address, BTreeSet<U256>>,
    /// Accounts whose whole storage trie is included.
    pub full_storage: BTreeSet<Address>,
    pub codes: BTreeSet<B256>,
}

impl Targets {
    pub fn full() -> Self {
        Self { full: true, ..Default::default() }
    }
    pub fn account(&mut self, a: Address) -> bool {
        self.accounts.insert(a)
    }
    pub fn slot(&mut self, a: Address, s: U256) -> bool {
        self.accounts.insert(a);
        self.slots.entry(a).or_default().insert(s)
    }
}

/// Root and the retained proof nodes for the given leaves; targets None = all leaves.
pub fn trie(mut leaves: Vec<(B256, Vec<u8>)>, targets: Option<Vec<Nibbles>>) -> (B256, Vec<Bytes>) {
    if leaves.is_empty() {
        return (EMPTY_ROOT_HASH, vec![]);
    }
    leaves.sort_unstable_by_key(|(key, _)| *key);
    let targets = targets.unwrap_or_else(|| leaves.iter().map(|(key, _)| Nibbles::unpack(key)).collect());
    let mut builder: HashBuilder = HashBuilder::default().with_proof_retainer(ProofRetainer::new(targets));
    for (key, value) in leaves {
        builder.add_leaf(Nibbles::unpack(key), &value);
    }
    let root = builder.root();
    let nodes = builder.take_proof_nodes().into_nodes_sorted().into_iter().map(|(_, node)| node).collect();
    (root, nodes)
}

fn storage_leaves(account: &Account) -> Vec<(B256, Vec<u8>)> {
    account
        .storage
        .iter()
        .filter(|(_, v)| !v.is_zero())
        .map(|(slot, value)| (keccak256(slot.to_be_bytes::<32>()), alloy_rlp::encode(value)))
        .collect()
}

pub fn storage_root(account: &Account) -> B256 {
    trie(storage_leaves(account), Some(vec![])).0
}

pub fn state_root(state: &State) -> B256 {
    witness(state, &Targets::default()).0
}

/// (state root, node pool sorted by node hash, bytecodes sorted by code hash).
pub fn witness(state: &State, targets: &Targets) -> (B256, Vec<Bytes>, Vec<Bytes>) {
    let mut pool = BTreeMap::<B256, Bytes>::new();
    let mut codes = BTreeMap::<B256, Bytes>::new();
    let mut leaves = Vec::with_capacity(state.len());
    for (address, account) in state {
        let wanted = targets.full || targets.accounts.contains(address);
        let storage_targets = if targets.full || targets.full_storage.contains(address) {
            None
        } else {
            Some(
                targets
                    .slots
                    .get(address)
                    .map(|s| s.iter().map(|slot| Nibbles::unpack(keccak256(slot.to_be_bytes::<32>()))).collect())
                    .unwrap_or_default(),
            )
        };
        let (storage_root, nodes) = trie(storage_leaves(account), storage_targets);
        if wanted || targets.full_storage.contains(address) {
            for node in nodes {
                pool.entry(keccak256(&node)).or_insert(node);
            }
        }
        let code_hash = account.code_hash();
        if let Some(code) = &account.code
            && !code.is_empty()
            && (targets.full || wanted || targets.codes.contains(&code_hash))
        {
            codes.entry(code_hash).or_insert_with(|| code.clone());
        }
        let trie_account = TrieAccount { nonce: account.nonce, balance: account.balance, storage_root, code_hash };
        leaves.push((keccak256(address), alloy_rlp::encode(trie_account)));
    }
    let account_targets = if targets.full {
        None
    } else {
        Some(targets.accounts.iter().map(|a| Nibbles::unpack(keccak256(a))).collect())
    };
    let (root, nodes) = trie(leaves, account_targets);
    for node in nodes {
        pool.entry(keccak256(&node)).or_insert(node);
    }
    (root, pool.into_values().collect(), codes.into_values().collect())
}

/// Plain state from a genesis allocation.
pub fn from_genesis(genesis: &alloy_genesis::Genesis) -> State {
    genesis
        .alloc
        .iter()
        .map(|(address, account)| {
            let storage = account
                .storage_slots()
                .map(|(slot, value)| (U256::from_be_bytes(slot.0), value))
                .filter(|(_, v)| !v.is_zero())
                .collect();
            (
                *address,
                Account {
                    nonce: account.nonce.unwrap_or_default(),
                    balance: account.balance,
                    code: account.code.clone().filter(|c| !c.is_empty()),
                    storage,
                },
            )
        })
        .collect()
}
