#![allow(clippy::all)]
mod mpt;

use alloy_primitives::{keccak256, Address, B256, Bytes, U256, map::B256Map};
use alloy_trie::{HashBuilder, Nibbles, proof::ProofRetainer, EMPTY_ROOT_HASH, KECCAK_EMPTY};
use mpt::{StatelessSparseTrie, StatelessSparseTrieError};
use reth_primitives_traits::Account;
use reth_trie_common::{HashedPostState, HashedStorage, TrieAccount};
use std::collections::BTreeMap;
use std::fmt::Write as _;

struct Rng(u64);
impl Rng {
    fn next(&mut self) -> u64 {
        let mut x = self.0;
        x ^= x << 13;
        x ^= x >> 7;
        x ^= x << 17;
        self.0 = x;
        x.wrapping_mul(0x2545F4914F6CDD1D)
    }
    fn below(&mut self, n: u64) -> u64 { if n == 0 { 0 } else { self.next() % n } }
    fn chance(&mut self, pct: u64) -> bool { self.below(100) < pct }
    fn b32(&mut self) -> B256 { let mut b = [0u8; 32]; for i in 0..4 { b[i*8..i*8+8].copy_from_slice(&self.next().to_le_bytes()); } B256::from(b) }
    fn addr(&mut self) -> Address { Address::from_slice(&self.b32()[..20]) }
    fn u256(&mut self) -> U256 {
        match self.below(4) {
            0 => U256::from(self.below(256)),
            1 => U256::from(self.next()),
            2 => U256::from_be_bytes(self.b32().0),
            _ => U256::from(self.next() >> self.below(60)),
        }
    }
}

fn hx(b: &[u8]) -> String { if b.is_empty() { return "-".into(); } let mut s = String::new(); for x in b { write!(s, "{:02x}", x).unwrap(); } s }

fn ecode(e: StatelessSparseTrieError) -> u32 {
    use StatelessSparseTrieError::*;
    match e {
        DuplicateNodeHash { .. } => 1,
        InvalidNodeEncoding => 2,
        MissingStateRootNode { .. } => 3,
        InvalidSparseTrie => 4,
        StateRootMismatch { .. } => 5,
        IncompleteAccountProof { .. } => 6,
        InvalidAccountValue { .. } => 7,
        IncompleteStorageProof { .. } => 8,
        InvalidStorageValue { .. } => 9,
        IncompleteStateUpdate => 10,
    }
}

#[derive(Clone)]
struct Acct { nonce: u64, balance: U256, code_hash: B256, storage: BTreeMap<U256, U256> }

fn trie(entries: &BTreeMap<B256, Vec<u8>>, targets: &[B256]) -> (B256, Vec<Bytes>) {
    let retainer = ProofRetainer::new(targets.iter().map(|k| Nibbles::unpack(*k)).collect());
    let mut hb = HashBuilder::default().with_proof_retainer(retainer);
    for (k, v) in entries { hb.add_leaf(Nibbles::unpack(*k), v); }
    let root = hb.root();
    let nodes = hb.take_proof_nodes().into_nodes_sorted().into_iter().map(|(_, b)| b).collect();
    (root, nodes)
}

fn storage_entries(a: &Acct) -> BTreeMap<B256, Vec<u8>> {
    a.storage.iter().filter(|(_, v)| !v.is_zero()).map(|(k, v)| (keccak256(k.to_be_bytes::<32>()), alloy_rlp::encode(v))).collect()
}

fn read_lines(out: &mut String, t: &StatelessSparseTrie, rng: &mut Rng, addrs: &[Address], slots: &[(Address, U256)], n: usize) {
    for _ in 0..n {
        if rng.chance(50) && !addrs.is_empty() {
            let a = addrs[rng.below(addrs.len() as u64) as usize];
            match t.account(a) {
                Ok(Some(acc)) => writeln!(out, "A {} {} {} {} {}", hx(a.as_slice()), acc.nonce, hx(&acc.balance.to_be_bytes::<32>()), hx(acc.storage_root.as_slice()), hx(acc.code_hash.as_slice())).unwrap(),
                Ok(None) => writeln!(out, "A {} N", hx(a.as_slice())).unwrap(),
                Err(e) => writeln!(out, "A {} E{}", hx(a.as_slice()), ecode(e)).unwrap(),
            }
        } else if !slots.is_empty() {
            let (a, s) = slots[rng.below(slots.len() as u64) as usize];
            match t.storage(a, s) {
                Ok(v) => writeln!(out, "S {} {} {}", hx(a.as_slice()), hx(&s.to_be_bytes::<32>()), hx(&v.to_be_bytes::<32>())).unwrap(),
                Err(e) => writeln!(out, "S {} {} E{}", hx(a.as_slice()), hx(&s.to_be_bytes::<32>()), ecode(e)).unwrap(),
            }
        }
    }
}

fn trie_case(out: &mut String, rng: &mut Rng, case: usize) {
    let n_acc = match rng.below(4) { 0 => rng.below(3) + 1, 1 => rng.below(20) + 1, 2 => rng.below(200) + 1, _ => rng.below(60) };
    let mut accts: BTreeMap<Address, Acct> = BTreeMap::new();
    for _ in 0..n_acc {
        let mut storage = BTreeMap::new();
        if rng.chance(40) {
            let ns = match rng.below(3) { 0 => 1, 1 => rng.below(8) + 1, _ => rng.below(100) + 1 };
            for _ in 0..ns { let k = if rng.chance(50) { U256::from(rng.below(64)) } else { rng.u256() }; let v = rng.u256(); storage.insert(k, v); }
        }
        let code_hash = if rng.chance(50) { KECCAK_EMPTY } else { rng.b32() };
        accts.insert(rng.addr(), Acct { nonce: rng.below(1000), balance: rng.u256(), code_hash, storage });
    }
    let absent: Vec<Address> = (0..rng.below(5)).map(|_| rng.addr()).collect();
    // witness selection
    let all: Vec<Address> = accts.keys().copied().collect();
    let full = rng.chance(25);
    let mut targets: Vec<Address> = all.iter().copied().filter(|_| full || rng.chance(50)).collect();
    targets.extend(absent.iter().copied());
    let mut pool: Vec<Bytes> = Vec::new();
    let mut storage_roots = BTreeMap::new();
    let mut slot_targets: Vec<(Address, U256)> = Vec::new();
    for (a, acc) in &accts {
        let ents = storage_entries(acc);
        let want = targets.contains(a) && (full || rng.chance(70));
        let mut st: Vec<U256> = acc.storage.keys().copied().filter(|_| full || rng.chance(60)).collect();
        for _ in 0..rng.below(3) { st.push(rng.u256()); }
        let (sroot, nodes) = trie(&ents, &st.iter().map(|s| keccak256(s.to_be_bytes::<32>())).collect::<Vec<_>>());
        storage_roots.insert(*a, sroot);
        if want { pool.extend(nodes); for s in &st { slot_targets.push((*a, *s)); } }
        for s in acc.storage.keys() { if rng.chance(30) { slot_targets.push((*a, *s)); } }
    }
    let aents: BTreeMap<B256, Vec<u8>> = accts.iter().map(|(a, acc)| (keccak256(a), alloy_rlp::encode(TrieAccount { nonce: acc.nonce, balance: acc.balance, storage_root: storage_roots[a], code_hash: acc.code_hash }))).collect();
    let (mut root, anodes) = trie(&aents, &targets.iter().map(|a| keccak256(a)).collect::<Vec<_>>());
    pool.extend(anodes);
    // dedupe
    let mut seen = std::collections::HashSet::new();
    pool.retain(|n| seen.insert(keccak256(n)));
    // malformations
    let mal = rng.below(100);
    if mal < 4 && !pool.is_empty() { let i = rng.below(pool.len() as u64) as usize; let n = pool[i].clone(); pool.push(n); }
    else if mal < 8 { root = rng.b32(); }
    else if mal < 12 && !pool.is_empty() { let i = rng.below(pool.len() as u64) as usize; pool.remove(i); }
    else if mal < 15 && !pool.is_empty() {
        if let Some(i) = pool.iter().position(|n| keccak256(n) == root) { let mut v = pool[i].to_vec(); v.push(0x80); pool[i] = v.into(); root = keccak256(&pool[i]); }
    } else if mal < 18 && !pool.is_empty() {
        let i = rng.below(pool.len() as u64) as usize; let mut v = pool[i].to_vec(); let j = rng.below(v.len() as u64) as usize; v[j] ^= 1 << rng.below(8);
        let old = keccak256(&pool[i]); pool[i] = v.into(); if old == root { root = keccak256(&pool[i]); }
    } else if mal < 20 { pool.push(Bytes::from(vec![0xc0])); pool.push(Bytes::from(rng.b32().to_vec())); }
    else if mal < 22 { root = EMPTY_ROOT_HASH; }
    // shuffle pool
    for i in (1..pool.len()).rev() { let j = rng.below(i as u64 + 1) as usize; pool.swap(i, j); }
    writeln!(out, "T {}", case).unwrap();
    for n in &pool { writeln!(out, "P {}", hx(n)).unwrap(); }
    let t = StatelessSparseTrie::new(root, &pool);
    let mut t = match t {
        Ok(t) => { writeln!(out, "R {} 0", hx(root.as_slice())).unwrap(); t }
        Err(e) => { writeln!(out, "R {} {}", hx(root.as_slice()), ecode(e)).unwrap(); return; }
    };
    let mut addrs: Vec<Address> = all.clone(); addrs.extend(absent.iter().copied()); addrs.push(rng.addr());
    let mut slots = slot_targets.clone(); slots.push((rng.addr(), U256::from(1)));
    for (a, acc) in &accts { if acc.storage.is_empty() && rng.chance(20) { slots.push((*a, U256::from(rng.below(5)))); } }
    read_lines(out, &t, rng, &addrs, &slots, 30);
    for _round in 0..(1 + rng.below(3)) {
        // build a diff
        let mut accounts = B256Map::default();
        let mut storages = B256Map::default();
        let nd = rng.below(8) + 1;
        for _ in 0..nd {
            let a = match rng.below(5) { 0 => rng.addr(), 1 => *addrs.get(rng.below(addrs.len() as u64) as usize).unwrap_or(&Address::ZERO), _ => *targets.get(rng.below(targets.len().max(1) as u64) as usize).unwrap_or(&Address::ZERO) };
            let h = keccak256(a);
            if accounts.contains_key(&h) { continue; }
            let del = rng.chance(15);
            let info = if del { None } else { Some(Account { nonce: rng.below(5000), balance: rng.u256(), bytecode_hash: if rng.chance(50) { None } else { Some(rng.b32()) } }) };
            accounts.insert(h, info);
            match info { None => writeln!(out, "D {} N", hx(a.as_slice())).unwrap(), Some(i) => writeln!(out, "D {} {} {} {}", hx(a.as_slice()), i.nonce, hx(&i.balance.to_be_bytes::<32>()), hx(i.bytecode_hash.unwrap_or(KECCAK_EMPTY).as_slice())).unwrap() }
            if rng.chance(50) {
                let mut hs = HashedStorage::default();
                for _ in 0..(rng.below(6) + 1) {
                    let s = match rng.below(3) { 0 => slots.get(rng.below(slots.len() as u64) as usize).map(|x| x.1).unwrap_or(U256::ZERO), 1 => accts.get(&a).and_then(|x| x.storage.keys().nth(rng.below(x.storage.len().max(1) as u64) as usize).copied()).unwrap_or(U256::from(3)), _ => rng.u256() };
                    let v = if rng.chance(35) { U256::ZERO } else { rng.u256() };
                    hs.storage.insert(keccak256(s.to_be_bytes::<32>()), v);
                    writeln!(out, "K {} {} {}", hx(a.as_slice()), hx(&s.to_be_bytes::<32>()), hx(&v.to_be_bytes::<32>())).unwrap();
                    slots.push((a, s));
                }
                storages.insert(h, hs);
            }
            addrs.push(a);
        }
        let st = HashedPostState { accounts, storages };
        match t.calculate_state_root(st) {
            Ok(r) => writeln!(out, "X {}", hx(r.as_slice())).unwrap(),
            Err(e) => { writeln!(out, "X E{}", ecode(e)).unwrap(); return; }
        }
        read_lines(out, &t, rng, &addrs, &slots, 20);
    }
}

fn main() {
    let args: Vec<String> = std::env::args().collect();
    let mode = args.get(1).map(String::as_str).unwrap_or("trie");
    let n: usize = args.get(2).and_then(|s| s.parse().ok()).unwrap_or(200);
    let seed: u64 = args.get(3).and_then(|s| s.parse().ok()).unwrap_or(1);
    let mut rng = Rng(seed.wrapping_mul(0x9E3779B97F4A7C15) | 1);
    let mut out = String::new();
    match mode {
        "trie" => for c in 0..n { trie_case(&mut out, &mut rng, c); },
        "header" => for c in 0..n { header::case(&mut out, &mut rng, c); },
        "adv" => for c in 0..n { adv::case(&mut out, &mut rng, c); },
        _ => panic!("mode"),
    }
    print!("{out}");
}

mod header {
    use super::*;
    use alloy_consensus::Header;
    use tempo_primitives::TempoHeader;
    use tempo_primitives::TempoConsensusContext;

    fn key(rng: &mut Rng) -> tempo_primitives::ed25519::PublicKey {
        use curve25519_dalek::{constants::ED25519_BASEPOINT_POINT, scalar::Scalar};
        let s = Scalar::from(rng.next());
        let p = (ED25519_BASEPOINT_POINT * s).compress();
        B256::from(p.0).try_into().unwrap()
    }

    pub fn case(out: &mut String, rng: &mut Rng, c: usize) {
        let mut h = TempoHeader::default();
        let small = |rng: &mut Rng| -> u64 { match rng.below(4) { 0 => 0, 1 => rng.below(128), 2 => rng.below(70000), _ => rng.next() } };
        h.general_gas_limit = small(rng); h.shared_gas_limit = small(rng); h.timestamp_millis_part = small(rng);
        let mut i = Header::default();
        i.parent_hash = rng.b32(); i.ommers_hash = rng.b32(); i.beneficiary = rng.addr(); i.state_root = rng.b32();
        i.transactions_root = rng.b32(); i.receipts_root = rng.b32();
        if rng.chance(50) { let mut b = [0u8; 256]; for x in b.iter_mut() { *x = rng.next() as u8; } i.logs_bloom = b.into(); }
        i.difficulty = if rng.chance(50) { U256::ZERO } else { rng.u256() };
        i.number = small(rng); i.gas_limit = small(rng); i.gas_used = small(rng); i.timestamp = small(rng);
        let el = match rng.below(4) { 0 => 0, 1 => 1, 2 => rng.below(33), _ => rng.below(100) };
        i.extra_data = (0..el).map(|_| if rng.chance(30) { rng.below(0x80) as u8 } else { rng.next() as u8 }).collect::<Vec<u8>>().into();
        i.mix_hash = rng.b32(); i.nonce = alloy_primitives::B64::from(rng.next().to_be_bytes());
        let k = rng.below(9);
        if k > 0 { i.base_fee_per_gas = Some(small(rng)); }
        if k > 1 { i.withdrawals_root = Some(rng.b32()); }
        if k > 2 { i.blob_gas_used = Some(small(rng)); }
        if k > 3 { i.excess_blob_gas = Some(small(rng)); }
        if k > 4 { i.parent_beacon_block_root = Some(rng.b32()); }
        if k > 5 { i.requests_hash = Some(rng.b32()); }
        if k > 6 { i.block_access_list_hash = Some(rng.b32()); }
        if k > 7 { i.slot_number = Some(small(rng)); }
        h.inner = i;
        if rng.chance(60) { h.consensus_context = Some(TempoConsensusContext { epoch: small(rng), view: small(rng), parent_view: small(rng), proposer: key(rng) }); }
        let enc = alloy_rlp::encode(&h);
        let mut variants: Vec<Vec<u8>> = vec![enc.clone()];
        if rng.chance(30) { let mut v = enc.clone(); v.push(0x80); variants.push(v); }
        if rng.chance(30) { let l = rng.below(enc.len() as u64) as usize; variants.push(enc[..l].to_vec()); }
        if rng.chance(30) && h.consensus_context.is_some() { let mut v = enc.clone(); let n = v.len(); for j in 0..32 { v[n - 32 + j] = rng.next() as u8; } variants.push(v); }
        if rng.chance(20) { let mut v = enc.clone(); let j = rng.below(v.len() as u64) as usize; v[j] ^= 1 << rng.below(8); variants.push(v); }
        for v in variants {
            match alloy_rlp::decode_exact::<TempoHeader>(&v) {
                Ok(d) => { let re = alloy_rlp::encode(&d); assert_eq!(re, v); writeln!(out, "H {} 0 {} {}", hx(&v), hx(keccak256(&v).as_slice()), c).unwrap(); }
                Err(_) => writeln!(out, "H {} 1 - {}", hx(&v), c).unwrap(),
            }
        }
        // a gapped header (encoder behaviour only)
        if rng.chance(20) {
            let mut g = h.clone(); g.inner.withdrawals_root = None; g.inner.base_fee_per_gas = Some(7);
            if g.inner.blob_gas_used.is_some() { let e = alloy_rlp::encode(&g); writeln!(out, "G {} {}", hx(&e), c).unwrap(); }
        }
    }
}

pub mod adv {
    use super::*;

    #[derive(Clone)]
    enum N { Leaf(Vec<u8>, Vec<u8>), Ext(Vec<u8>, Box<N>), Branch(Vec<Option<Box<N>>>) }

    fn nib(k: &B256) -> Vec<u8> { let mut v = Vec::new(); for b in k.iter() { v.push(b >> 4); v.push(b & 15); } v }

    fn build(ents: &[(Vec<u8>, Vec<u8>)], d: usize) -> N {
        if ents.len() == 1 { return N::Leaf(ents[0].0[d..].to_vec(), ents[0].1.clone()); }
        // common prefix
        let mut c = 0;
        loop {
            let x = ents[0].0[d + c];
            if ents.iter().all(|e| e.0[d + c] == x) { c += 1; } else { break; }
        }
        if c > 0 { return N::Ext(ents[0].0[d..d + c].to_vec(), Box::new(build(ents, d + c))); }
        let mut ch: Vec<Option<Box<N>>> = vec![None; 16];
        for i in 0..16u8 {
            let sub: Vec<_> = ents.iter().filter(|e| e.0[d] == i).cloned().collect();
            if !sub.is_empty() { ch[i as usize] = Some(Box::new(build(&sub, d + 1))); }
        }
        N::Branch(ch)
    }

    fn path(key: &[u8], leaf: bool, rng: &mut Rng, mutp: u64) -> Vec<u8> {
        let odd = key.len() % 2 == 1;
        let mut flag: u8 = if leaf { 0x20 } else { 0 };
        let mut out = Vec::new();
        let mut i = 0;
        if odd { out.push(flag | 0x10 | key[0]); i = 1; } else {
            if rng.chance(mutp) { flag |= (rng.below(15) + 1) as u8; }
            out.push(flag);
        }
        while i < key.len() { out.push((key[i] << 4) | key[i + 1]); i += 2; }
        out
    }

    fn list(items: &[Vec<u8>]) -> Vec<u8> {
        let mut payload = Vec::new();
        for it in items { payload.extend_from_slice(it); }
        let mut out = Vec::new();
        alloy_rlp::Header { list: true, payload_length: payload.len() }.encode(&mut out);
        out.extend(payload);
        out
    }
    fn bytes(b: &[u8]) -> Vec<u8> { let mut o = Vec::new(); alloy_rlp::Encodable::encode(&b, &mut o); o }

    pub struct Ctx<'a> { pub rng: &'a mut Rng, pub pool: Vec<Bytes>, pub mutp: u64 }

    fn reference(cx: &mut Ctx, enc: Vec<u8>, is_root: bool) -> Vec<u8> {
        let small = enc.len() < 32;
        let force_hash = !is_root && small && cx.rng.chance(cx.mutp);
        let force_inline = !is_root && enc.len() == 32 && cx.rng.chance(cx.mutp * 5);
        if is_root || (!small && !force_inline) || force_hash {
            let mut e = enc.clone();
            if cx.rng.chance(cx.mutp) { e.push(0x80); }
            if cx.rng.chance(cx.mutp / 2 + 1) { let j = cx.rng.below(e.len() as u64) as usize; e[j] ^= 1 << cx.rng.below(8); }
            let h = keccak256(&e);
            if !cx.rng.chance(cx.mutp) || is_root { cx.pool.push(e.into()); }
            let mut r = vec![0xa0]; r.extend_from_slice(h.as_slice()); r
        } else { enc }
    }

    fn enc(cx: &mut Ctx, n: &N) -> Vec<u8> {
        match n {
            N::Leaf(k, v) => {
                if !k.is_empty() && cx.rng.chance(cx.mutp) {
                    // leaf -> single-child branch
                    let mut ch: Vec<Option<Box<N>>> = vec![None; 16];
                    ch[k[0] as usize] = Some(Box::new(N::Leaf(k[1..].to_vec(), v.clone())));
                    return enc(cx, &N::Branch(ch));
                }
                if k.len() > 1 && cx.rng.chance(cx.mutp) {
                    return enc(cx, &N::Ext(k[..1].to_vec(), Box::new(N::Leaf(k[1..].to_vec(), v.clone()))));
                }
                let p = path(k, true, cx.rng, cx.mutp);
                list(&[bytes(&p), bytes(v)])
            }
            N::Ext(k, c) => {
                let ce = enc(cx, c);
                let cr = reference(cx, ce, false);
                let p = path(k, false, cx.rng, cx.mutp);
                list(&[bytes(&p), cr])
            }
            N::Branch(ch) => {
                let mut items = Vec::new();
                for c in ch.iter() {
                    match c { None => items.push(vec![0x80]), Some(c) => { let ce = enc(cx, c); items.push(reference(cx, ce, false)); } }
                }
                items.push(vec![0x80]);
                list(&items)
            }
        }
    }

    // Root of entries; nodes go to cx.pool.
    pub fn trie(cx: &mut Ctx, entries: &BTreeMap<B256, Vec<u8>>) -> B256 {
        if entries.is_empty() { return EMPTY_ROOT_HASH; }
        let ents: Vec<(Vec<u8>, Vec<u8>)> = entries.iter().map(|(k, v)| (nib(k), v.clone())).collect();
        let n = build(&ents, 0);
        let e = enc(cx, &n);
        let r = reference(cx, e, true);
        B256::from_slice(&r[1..])
    }

    fn sval(rng: &mut Rng, v: U256, mutp: u64) -> Vec<u8> {
        let e = alloy_rlp::encode(v);
        if !rng.chance(mutp) { return e; }
        match rng.below(5) { 0 => vec![0x00], 1 => vec![0x81, 0x05], 2 => vec![0xc0], 3 => { let mut x = e.clone(); x.push(0x80); x }, _ => { let mut x = vec![0x82, 0x00, 0x01]; x.truncate(3); x } }
    }

    fn aval(rng: &mut Rng, a: TrieAccount, mutp: u64) -> Vec<u8> {
        let e = alloy_rlp::encode(a);
        if !rng.chance(mutp) { return e; }
        match rng.below(3) { 0 => { let mut x = e.clone(); x.push(0x80); x }, 1 => vec![0xc1, 0x80], _ => { let mut x = e.clone(); let l = x.len(); x[l - 1] ^= 1; x } }
    }

    pub fn case(out: &mut String, rng: &mut Rng, case: usize) {
        let mutp = [1u64, 3, 8, 20][rng.below(4) as usize];
        let n_acc = match rng.below(3) { 0 => rng.below(3) + 1, 1 => rng.below(12) + 1, _ => rng.below(80) + 1 };
        let mut accts: BTreeMap<Address, Acct> = BTreeMap::new();
        for _ in 0..n_acc {
            let mut storage = BTreeMap::new();
            if rng.chance(50) { for _ in 0..(rng.below(12) + 1) { storage.insert(if rng.chance(50) { U256::from(rng.below(40)) } else { rng.u256() }, rng.u256()); } }
            accts.insert(rng.addr(), Acct { nonce: rng.below(100), balance: rng.u256(), code_hash: if rng.chance(50) { KECCAK_EMPTY } else { rng.b32() }, storage });
        }
        let mut cx = Ctx { rng, pool: Vec::new(), mutp };
        let mut aents = BTreeMap::new();
        for (a, acc) in &accts {
            let sents: BTreeMap<B256, Vec<u8>> = acc.storage.iter().filter(|(_, v)| !v.is_zero()).map(|(k, v)| (keccak256(k.to_be_bytes::<32>()), sval(cx.rng, *v, mutp))).collect();
            let sroot = trie(&mut cx, &sents);
            let ta = TrieAccount { nonce: acc.nonce, balance: acc.balance, storage_root: sroot, code_hash: acc.code_hash };
            aents.insert(keccak256(a), aval(cx.rng, ta, mutp));
        }
        let root = trie(&mut cx, &aents);
        let mut pool = cx.pool;
        let rng = cx.rng;
        let mut seen = std::collections::HashSet::new();
        pool.retain(|n| seen.insert(keccak256(n)));
        for i in (1..pool.len()).rev() { let j = rng.below(i as u64 + 1) as usize; pool.swap(i, j); }
        writeln!(out, "T a{}", case).unwrap();
        for n in &pool { writeln!(out, "P {}", hx(n)).unwrap(); }
        let mut t = match StatelessSparseTrie::new(root, &pool) {
            Ok(t) => { writeln!(out, "R {} 0", hx(root.as_slice())).unwrap(); t }
            Err(e) => { writeln!(out, "R {} {}", hx(root.as_slice()), ecode(e)).unwrap(); return; }
        };
        let mut addrs: Vec<Address> = accts.keys().copied().collect();
        addrs.push(rng.addr());
        let mut slots: Vec<(Address, U256)> = Vec::new();
        for (a, acc) in &accts { for s in acc.storage.keys() { slots.push((*a, *s)); } slots.push((*a, rng.u256())); }
        read_lines(out, &t, rng, &addrs, &slots, 25);
        for _round in 0..(1 + rng.below(3)) {
            let mut accounts = B256Map::default();
            let mut storages = B256Map::default();
            for _ in 0..(rng.below(6) + 1) {
                let a = if rng.chance(15) { rng.addr() } else { addrs[rng.below(addrs.len() as u64) as usize] };
                let h = keccak256(a);
                if accounts.contains_key(&h) { continue; }
                let info = if rng.chance(20) { None } else { Some(Account { nonce: rng.below(5000), balance: rng.u256(), bytecode_hash: if rng.chance(50) { None } else { Some(rng.b32()) } }) };
                accounts.insert(h, info);
                match info { None => writeln!(out, "D {} N", hx(a.as_slice())).unwrap(), Some(i) => writeln!(out, "D {} {} {} {}", hx(a.as_slice()), i.nonce, hx(&i.balance.to_be_bytes::<32>()), hx(i.bytecode_hash.unwrap_or(KECCAK_EMPTY).as_slice())).unwrap() }
                if rng.chance(60) {
                    let mut hs = HashedStorage::default();
                    for _ in 0..(rng.below(6) + 1) {
                        let s = if rng.chance(70) && !slots.is_empty() { slots[rng.below(slots.len() as u64) as usize].1 } else { rng.u256() };
                        let v = if rng.chance(50) { U256::ZERO } else { rng.u256() };
                        hs.storage.insert(keccak256(s.to_be_bytes::<32>()), v);
                        writeln!(out, "K {} {} {}", hx(a.as_slice()), hx(&s.to_be_bytes::<32>()), hx(&v.to_be_bytes::<32>())).unwrap();
                        slots.push((a, s));
                    }
                    storages.insert(h, hs);
                }
                addrs.push(a);
            }
            match t.calculate_state_root(HashedPostState { accounts, storages }) {
                Ok(r) => writeln!(out, "X {}", hx(r.as_slice())).unwrap(),
                Err(e) => { writeln!(out, "X E{}", ecode(e)).unwrap(); return; }
            }
            read_lines(out, &t, rng, &addrs, &slots, 15);
        }
    }
}
