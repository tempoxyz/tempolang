//! rr_trie_check: a cheap check of a Rust replay base's trie tables (scripts/verify/rust_replay.sh
//! check-base --root): the state root from the stored trie (no rebuild) against an expected root,
//! and N random storage leaves recomputed from hashed state against the stored trie.
//!   rr_trie_check <DATADIR> <WANT_ROOT> <N> <SEED> [plant-leaf|plant-account]
use alloy_primitives::{B256, U256};
use reth_db::{mdbx::DatabaseArguments, open_db, open_db_read_only};
use reth_db_api::{
    cursor::{DbCursorRO, DbCursorRW, DbDupCursorRO},
    database::Database,
    tables,
    transaction::{DbTx, DbTxMut},
};
use reth_primitives_traits::StorageEntry;
use reth_trie::{
    proof::StorageProof,
    trie_cursor::{TrieCursor, TrieCursorFactory},
    Nibbles, StateRoot,
};
use reth_trie_db::{DatabaseHashedCursorFactory, DatabaseTrieCursorFactory, PackedKeyAdapter};
use std::{collections::HashSet, path::PathBuf};

fn rnd(s: &mut u64) -> u64 {
    *s ^= *s << 13;
    *s ^= *s >> 7;
    *s ^= *s << 17;
    *s
}

fn main() -> eyre::Result<()> {
    let a: Vec<String> = std::env::args().collect();
    let dir = PathBuf::from(&a[1]).join("db");
    let want: B256 = a[2].parse()?;
    let n: usize = a[3].parse()?;
    let mut seed: u64 = a[4].parse::<u64>()? | 1;
    let plant = a.get(5).cloned().unwrap_or_default();

    // the sample: hashed accounts with storage, then random hashed slots in them
    let db = open_db_read_only(&dir, DatabaseArguments::default())?;
    let tx = db.tx()?;
    let mut accts = Vec::new();
    let mut ac = tx.cursor_read::<tables::HashedAccounts>()?;
    let mut w = ac.first()?;
    while let Some((k, _)) = w {
        accts.push(k);
        w = ac.next()?;
    }
    let mut sc = tx.cursor_dup_read::<tables::HashedStorages>()?;
    let mut with_st = Vec::new();
    for k in &accts {
        if sc.seek_exact(*k)?.is_some() {
            with_st.push(*k);
        }
    }
    // accounts whose storage trie has stored nodes: the root check takes their hashes as stored,
    // so the sample is drawn from them (a storage trie with none is hashed whole by the root
    // check itself)
    let big: Vec<B256> = {
        let tcf = DatabaseTrieCursorFactory::<_, PackedKeyAdapter>::new(&tx);
        let mut v = Vec::new();
        for a in &with_st {
            let mut c = tcf.storage_trie_cursor(*a)?;
            if c.seek(Nibbles::default())?.is_some() {
                v.push(*a);
            }
        }
        v
    };
    println!("rr_trie_check: {} accounts, {} with storage, {} with stored storage-trie nodes", accts.len(), with_st.len(), big.len());
    let pool = if big.is_empty() { with_st.clone() } else { big.clone() };
    let mut sample: Vec<(B256, B256, U256)> = Vec::new();
    let mut seen = HashSet::new();
    let mut tries = 0;
    while sample.len() < n && !pool.is_empty() && tries < n * 20 {
        tries += 1;
        let addr = pool[(rnd(&mut seed) as usize) % pool.len()];
        let mut kb = [0u8; 32];
        for i in 0..4 {
            kb[i * 8..i * 8 + 8].copy_from_slice(&rnd(&mut seed).to_be_bytes());
        }
        let e = match sc.seek_by_key_subkey(addr, B256::from(kb))? {
            Some(e) => e,
            None => match sc.seek_exact(addr)? {
                Some((_, e)) => e,
                None => continue,
            },
        };
        if seen.insert((addr, e.key)) {
            sample.push((addr, e.key, e.value));
        }
    }
    // the first sampled leaf under a stored storage-trie node: where a planted leaf leaves the
    // stored root as it was, so only the sample can see it
    let pi = 0usize;
    drop(sc);
    drop(ac);
    drop(tx);
    drop(db);

    if !plant.is_empty() {
        // a planted fault in this (copied) datadir: the first sampled leaf's value, or the first
        // account's nonce, changed in the hashed state, the trie left as it was
        let db = open_db(&dir, DatabaseArguments::default())?;
        let tx = db.tx_mut()?;
        if plant == "plant-leaf" {
            let (addr, key, value) = sample[pi];
            let mut c = tx.cursor_dup_write::<tables::HashedStorages>()?;
            if let Some(e) = c.seek_by_key_subkey(addr, key)? && e.key == key {
                c.delete_current()?;
            }
            c.upsert(addr, &StorageEntry { key, value: value + U256::from(1) })?;
            sample[pi].2 = value + U256::from(1);
            println!("rr_trie_check: planted leaf {addr}/{key} (sample {pi})");
        } else if plant == "plant-account" {
            let mut c = tx.cursor_write::<tables::HashedAccounts>()?;
            if let Some((k, mut acc)) = c.first()? {
                acc.nonce += 1;
                c.upsert(k, &acc)?;
            }
        }
        tx.commit()?;
        println!("rr_trie_check: planted {plant}");
    }

    let db = open_db_read_only(&dir, DatabaseArguments::default())?;
    let tx = db.tx()?;
    let tcf = DatabaseTrieCursorFactory::<_, PackedKeyAdapter>::new(&tx);
    let hcf = DatabaseHashedCursorFactory::new(&tx);
    // 1. the root from the stored trie: no prefix set, so every stored node's hash stands
    let root = StateRoot::new(tcf.clone(), hcf.clone()).root()?;
    let root_ok = root == want;
    println!("rr_trie_check: stored-trie root {root} want {want} root_ok={}", root_ok as u8);
    // 2. each sampled leaf: its storage trie's root from stored nodes alone, then a multiproof
    // that recomputes the leaf's path from hashed state; the two roots must agree and the
    // proof must carry the leaf's value
    let mut bad = 0usize;
    let mut first_bad = String::new();
    for (addr, key, value) in &sample {
        let stored = StorageProof::new_hashed(tcf.clone(), hcf.clone(), *addr)
            .storage_multiproof(Default::default())?
            .root;
        let mut t = alloy_primitives::map::B256Set::default();
        t.insert(*key);
        let mp = StorageProof::new_hashed(tcf.clone(), hcf.clone(), *addr).storage_multiproof(t)?;
        let nib = Nibbles::unpack(*key);
        // the path's nodes, root first. The proof retainer keeps every node on the path, also one
        // whose RLP is under 32 bytes, which its parent carries in place; verify_proof walks into
        // that one from the parent and would take its own copy for the next node (a leaf 9 or more
        // nibbles deep with a one-byte value, such as an expiring-nonce seen entry), so only the
        // root and nodes of 32 bytes or more are passed
        let nodes: Vec<_> = {
            let mut v: Vec<_> = mp
                .subtree
                .matching_nodes_iter(&nib)
                .filter(|(p, b)| p.is_empty() || b.len() >= 32)
                .map(|(p, b)| (*p, b.clone()))
                .collect();
            v.sort_by(|x, y| x.0.cmp(&y.0));
            v.into_iter().map(|(_, b)| b).collect()
        };
        let exp = if value.is_zero() { None } else { Some(alloy_rlp::encode(*value)) };
        let pr = alloy_trie::proof::verify_proof(mp.root, nib, exp, nodes.iter());
        let pv = pr.is_ok();
        if mp.root != stored || !pv {
            bad += 1;
            if first_bad.is_empty() {
                first_bad = format!(
                    "{addr}/{key} value {value} stored {stored} recomputed {} proof {} ({} nodes{})",
                    mp.root,
                    pv as u8,
                    nodes.len(),
                    pr.err().map(|e| format!(": {e}")).unwrap_or_default()
                );
            }
        }
    }
    println!(
        "rr_trie_check: sample {} leaves, {} bad{}",
        sample.len(),
        bad,
        if first_bad.is_empty() { String::new() } else { format!(": first {first_bad}") }
    );
    if root_ok && bad == 0 {
        println!("rr_trie_check: base_trie_ok=root");
        Ok(())
    } else {
        std::process::exit(1)
    }
}
