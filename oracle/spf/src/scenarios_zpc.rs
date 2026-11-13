//! Zone precompile coverage (zpc lane): receive-policy guard, TIP-403 compound / receive
//! policies, permit, storage credits, call scopes, old-fork ABI decoding and key-authorization
//! gas, and a batch that starts from the post-state of an earlier batch.
//!
//! Registered first in scenario::generate. `all` returns true when the caller must stop: in the
//! child process that generates the T1-era fixtures, and when ZPC_ONLY is set (local runs).

use std::path::PathBuf;

use alloy_primitives::{Address, B256, Bytes, TxKind, U256};
use alloy_signer::SignerSync as _;
use tempo_primitives::transaction::tt_signature::{PrimitiveSignature, TempoSignature};

use crate::{scenario::*, world::Mode};

mod scopes;
mod spf_post;

const T: u64 = 1_700_000_000;
const FAR: u64 = 4_000_000_000;
const CHILD_ENV: &str = "SPF_ORACLE_ZPC_T1_CHILD";

fn pay(signer: &alloy_signer_local::PrivateKeySigner, id: u64, nonce: u64, to: Address, amount: u64) -> Bytes {
    legacy(signer, id, nonce, TxKind::Call(tempo_precompiles::PATH_USD_ADDRESS), transfer_input(to, amount), TIP20_TX_GAS)
}

const FORKS: [&str; 18] =
    ["t0", "t1", "t1a", "t1b", "t1c", "t2", "t3", "t4", "t5", "t6", "t7", "t8", "t9", "t10", "t11", "t12", "t13", "t14"];

/// A dev world whose Tempo forks from `first` (e.g. "t11") on activate at FAR: the batch runs
/// under the fork before it.
pub fn world_before(first: &str) -> crate::world::World {
    let i = FORKS.iter().position(|f| *f == first).unwrap();
    let off: Vec<String> = FORKS[i..].iter().map(|s| format!("{s}Time")).collect();
    dev_world(move |g| {
        for f in &off {
            g.config.extra_fields.insert_value(f.clone(), FAR).unwrap();
        }
    })
}

pub fn all(out: &mut Out<'_>) -> bool {
    if std::env::var(CHILD_ENV).is_ok() {
        t1_era(out);
        return true;
    }
    // ZPC_ONLY=<section> (local runs) limits the sections; regeneration runs them all.
    let only = std::env::var("ZPC_ONLY").unwrap_or_default();
    let on = |name: &str| only.is_empty() || only == "1" || only.split(',').any(|o| name.contains(o));
    if on("t1") {
        t1_era_in_child(out);
    }
    if on("forks") {
        forks(out);
    }
    if on("scopes") {
        scopes::all(out);
    }
    if on("rpg") {
        rpg(out);
    }
    if on("abi") {
        abi(out);
    }
    if on("policies") {
        policies(out);
    }
    if on("credits") {
        storage_credits(out);
    }
    if on("chain") {
        chained(out);
    }
    if on("big") {
        big_inputs(out);
    }
    std::env::var("ZPC_ONLY").is_ok()
}

/// The handler meters a T1/T1A inline key authorization with a reduced gas table that it keeps in
/// a process-wide OnceLock, filled from the first T1+ key authorization the process executes. A
/// prover starts fresh, so these fixtures are generated in a fresh child process.
fn t1_era_in_child(out: &mut Out<'_>) {
    let dir = std::env::temp_dir().join(format!("spf-oracle-zpc-t1-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&dir);
    std::fs::create_dir_all(&dir).unwrap();
    let st = std::process::Command::new(std::env::current_exe().unwrap())
        .arg(&dir)
        .arg("scenario")
        .env(CHILD_ENV, "1")
        .stdout(std::process::Stdio::null())
        .status()
        .unwrap();
    assert!(st.success(), "T1-era child failed");
    let mut names: Vec<PathBuf> = std::fs::read_dir(&dir)
        .unwrap()
        .map(|e| e.unwrap().path())
        .filter(|p| p.extension().is_some_and(|e| e == "spfw"))
        .collect();
    names.sort();
    for p in names {
        let name = p.file_stem().unwrap().to_str().unwrap().to_owned();
        let spfw = std::fs::read(&p).unwrap();
        let line = std::fs::read_to_string(p.with_extension("expected")).unwrap().trim_end().to_owned();
        out.fx.push(&name, spfw, line);
    }
    let _ = std::fs::remove_dir_all(&dir);
}

fn key_auth_block(env: &mut Env, nonce: u64, ak: u8) {
    let d = dev();
    let id = env.chain_id;
    let mut aa = aa_tx(id, nonce, vec![call(tempo_precompiles::PATH_USD_ADDRESS, transfer_input(key(9).address(), 9))]);
    let mock = TempoSignature::Primitive(PrimitiveSignature::Secp256k1(alloy_primitives::Signature::test_signature()));
    aa.key_authorization = Some(key_authorization(&d, id, &mock, key(ak).address()));
    let sig = sign_secp(&aa, &d);
    env.full(vec![pay(&d, id, nonce - 1, key(9).address(), 5), aa_bytes(aa, sig)], vec![], vec![]);
}

/// T1 and T1A: inline key authorizations metered with the reduced table (then a second one
/// with a gas limit too small for the authorization: OOG skips execution).
fn t1_era(out: &mut Out<'_>) {
    for (first, tag) in [("t1a", "t1"), ("t1b", "t1a")] {
        let mut env = Env::new(world_before(first), true, T);
        key_auth_block(&mut env, 1, 56);
        key_auth_block(&mut env, 3, 57);
        env.blocks.last_mut().unwrap().finalize = Some(U256::ZERO);
        out.ok(&format!("scenario_zpc_{tag}_key_authorization_gas"), &env, 0, Mode::Minimal);
    }
}

/// A plain block, a key authorization and a withdrawal under each older fork.
fn forks(out: &mut Out<'_>) {
    for first in ["t0", "t1", "t1b", "t1c", "t2", "t3", "t4", "t5", "t6", "t7", "t8", "t11", "t12"] {
        let mut env = Env::new(world_before(first), true, T);
        key_auth_block(&mut env, 1, 58);
        env.blocks.last_mut().unwrap().finalize = Some(U256::ZERO);
        let prev = FORKS[FORKS.iter().position(|f| *f == first).unwrap().saturating_sub(1)];
        let tag = if first == "t0" { "genesis".to_owned() } else { prev.to_owned() };
        let _ = out.any(&format!("scenario_zpc_fork_{tag}_basic"), &env, 0, Mode::Minimal);
    }
    let _ = (B256::ZERO, |s: &alloy_signer_local::PrivateKeySigner| s.sign_hash_sync(&B256::ZERO));
}


// ---- TIP-403 / receive-policy guard helpers ---------------------------------------------------

use tempo_contracts::precompiles::IReceivePolicyGuard;
use tempo_precompiles::{
    ADDRESS_REGISTRY_ADDRESS, PATH_USD_ADDRESS, RECEIVE_POLICY_GUARD_ADDRESS, TIP403_REGISTRY_ADDRESS,
    storage::StorageKey as _,
    tip403_registry::tip403_registry_slots,
};
use tempo_primitives::{MasterId, TempoAddressExt as _, UserTag};
use zone_primitives::constants::{ZONE_INBOX_ADDRESS, ZONE_OUTBOX_ADDRESS};

/// TIP-1028 receive policy of account in the Tempo registry state (receive_policies[account]:
/// packed {has, sender id, sender type, filter id, filter type, recovery mode}, then the
/// third-party recovery address). Policy types: 0 whitelist, 1 blacklist (builtins: 0 / 1).
pub fn receive_policy(state: &mut crate::trie::State, account: Address, sender: (u64, u8), filter: (u64, u8), recovery: Address) {
    let slot = account.mapping_slot(tip403_registry_slots::RECEIVE_POLICIES);
    let mode: u64 = if recovery.is_zero() { 0 } else if recovery == account { 1 } else { 2 };
    let v = U256::from(1u8)
        | (U256::from(sender.0) << 8)
        | (U256::from(sender.1) << 72)
        | (U256::from(filter.0) << 80)
        | (U256::from(filter.1) << 144)
        | (U256::from(mode) << 152);
    let r = &mut state.entry(TIP403_REGISTRY_ADDRESS).or_default().storage;
    crate::world::set(r, slot, v);
    if mode == 2 {
        crate::world::set(r, slot + U256::ONE, U256::from_be_slice(recovery.as_slice()));
    }
}

/// A simple policy (type 0 whitelist / 1 blacklist) with members, and a compound policy.
pub fn simple_policy(state: &mut crate::trie::State, id: u64, ty: u8, admin: Address, members: &[Address]) {
    let r = &mut state.entry(TIP403_REGISTRY_ADDRESS).or_default().storage;
    let rec = U256::from(id).mapping_slot(tip403_registry_slots::POLICY_RECORDS);
    crate::world::set(r, rec, U256::from(ty) | (U256::from_be_slice(admin.as_slice()) << 8));
    let set_base = U256::from(id).mapping_slot(tip403_registry_slots::POLICY_SET);
    for m in members {
        crate::world::set(r, m.mapping_slot(set_base), U256::ONE);
    }
}

pub fn compound_policy(state: &mut crate::trie::State, id: u64, sender: u64, recipient: u64, mint: u64) {
    let r = &mut state.entry(TIP403_REGISTRY_ADDRESS).or_default().storage;
    let rec = U256::from(id).mapping_slot(tip403_registry_slots::POLICY_RECORDS);
    crate::world::set(r, rec, U256::from(2u8));
    crate::world::set(r, rec + U256::ONE, U256::from(sender) | (U256::from(recipient) << 64) | (U256::from(mint) << 128));
}

pub fn policy_counter(state: &mut crate::trie::State, next: u64) {
    let r = &mut state.entry(TIP403_REGISTRY_ADDRESS).or_default().storage;
    crate::world::set(r, tip403_registry_slots::POLICY_ID_COUNTER, U256::from(next));
}

/// A TIP-1022 virtual address for master id m, registered to master in the zone genesis.
fn virtual_of(g: &mut alloy_genesis::Genesis, m: u8, master: Address) -> Address {
    let mid = MasterId::from([0x10, 0, 0, m]);
    let slot = mid.mapping_slot(U256::ZERO);
    let acct = g.alloc.entry(ADDRESS_REGISTRY_ADDRESS).or_insert_with(|| alloy_genesis::GenesisAccount {
        code: Some(Bytes::from_static(&[0xef])),
        ..Default::default()
    });
    acct.storage.get_or_insert_default().insert(B256::from(slot), B256::from(U256::from_be_slice(master.as_slice())));
    Address::new_virtual(mid, UserTag::from([0xaa, 0xbb, 0xcc, 0, 0, m]))
}

fn receipt(token: Address, rec: Address, originator: Address, recipient: Address, at: u64, nonce: u64, reason: u8, mint: bool) -> Bytes {
    let kind = if mint { IReceivePolicyGuard::InboundKind::MINT } else { IReceivePolicyGuard::InboundKind::TRANSFER };
    alloy_sol_types::SolValue::abi_encode(&IReceivePolicyGuard::ClaimReceiptV1::new(token, rec, originator, recipient, at, nonce, reason, kind, B256::ZERO)).into()
}

fn rpg_call(signer: &alloy_signer_local::PrivateKeySigner, id: u64, nonce: u64, input: Bytes) -> Bytes {
    legacy(signer, id, nonce, TxKind::Call(RECEIVE_POLICY_GUARD_ADDRESS), input, 400_000)
}

fn rpg_claim(to: Address, r: &Bytes) -> Bytes {
    alloy_sol_types::SolCall::abi_encode(&IReceivePolicyGuard::claimCall { to, receipt: r.clone() }).into()
}

fn rpg_balance(r: &Bytes) -> Bytes {
    alloy_sol_types::SolCall::abi_encode(&IReceivePolicyGuard::balanceOfCall { receipt: r.clone() }).into()
}

fn rpg_burn(r: &Bytes) -> Bytes {
    alloy_sol_types::SolCall::abi_encode(&IReceivePolicyGuard::burnBlockedReceiptCall { receipt: r.clone() }).into()
}

pub fn withdraw(token: Address, to: Address, amount: u128) -> Bytes {
    alloy_sol_types::SolCall::abi_encode(&tempo_zone_contracts::IZoneOutbox::requestWithdrawalCall {
        token,
        to,
        amount,
        memo: B256::repeat_byte(0x4d),
        gasLimit: 0,
        zoneFallbackRecipient: to,
        data: Bytes::new(),
        revealTo: Bytes::new(),
    })
    .into()
}

/// TIP-1028: inbound mints to virtual recipients whose master blocks them (receiver, third-party
/// and originator recovery; receive-policy and token-filter reasons), a withdrawal whose
/// transferFrom into the outbox is blocked by the outbox's receive policy, then balanceOf
/// admission, claims (resume, reroute, third party) and the guard's error paths.
fn rpg(out: &mut Out<'_>) {
    let d = dev();
    let (m1, m2, tp) = (key(2), key(3), key(4));
    let m3 = key(120).address();
    let ob = ZONE_OUTBOX_ADDRESS;
    let (mut v1, mut v2, mut v3) = (Address::ZERO, Address::ZERO, Address::ZERO);
    let w = dev_world(|g| {
        v1 = virtual_of(g, 1, m1.address());
        v2 = virtual_of(g, 2, m2.address());
        v3 = virtual_of(g, 3, m3);
        fund_genesis(g, PATH_USD_ADDRESS, ob, U256::from(1_000_000_000u64));
    });
    let mut env = Env::new(w, true, T);
    let (id, portal) = (env.chain_id, env.portal);
    let (a1, a2, tpa) = (m1.address(), m2.address(), tp.address());
    let l1 = &mut env.w.l1_base;
    receive_policy(l1, a1, (0, 0), (1, 1), a1);
    receive_policy(l1, a2, (1, 1), (0, 0), tpa);
    receive_policy(l1, m3, (0, 0), (1, 1), Address::ZERO);
    receive_policy(l1, ob, (0, 0), (1, 1), Address::ZERO);
    let deps = vec![
        encrypted_deposit(portal, PATH_USD_ADDRESS, d.address(), v1, 1_000_000, B256::ZERO, 0xb1, false),
        encrypted_deposit(portal, PATH_USD_ADDRESS, d.address(), v2, 2_000_000, B256::ZERO, 0xb2, false),
        encrypted_deposit(portal, PATH_USD_ADDRESS, d.address(), v3, 3_000_000, B256::ZERO, 0xb3, false),
        encrypted_deposit(portal, PATH_USD_ADDRESS, d.address(), a1, 4_000_000, B256::ZERO, 0xb4, false),
    ];
    let mut txs = vec![
        legacy(&d, id, 0, TxKind::Call(PATH_USD_ADDRESS), approve_input(ob, 1_000_000_000), TIP20_TX_GAS),
        legacy(&d, id, 1, TxKind::Call(ob), withdraw(PATH_USD_ADDRESS, key(121).address(), 500_000), 10_000_000),
    ];
    // Deposits and the withdrawal land in the batch's last block (T13+ batch shape).
    let at = env.ts + 2;
    let r1 = receipt(PATH_USD_ADDRESS, a1, ZONE_INBOX_ADDRESS, v1, at, 1, 2, true);
    let r2 = receipt(PATH_USD_ADDRESS, tpa, ZONE_INBOX_ADDRESS, v2, at, 2, 1, true);
    let r3 = receipt(PATH_USD_ADDRESS, Address::ZERO, ZONE_INBOX_ADDRESS, v3, at, 3, 2, true);
    let rw = receipt(PATH_USD_ADDRESS, Address::ZERO, d.address(), ob, at, 4, 2, false);
    let mut short = r1.to_vec();
    short.truncate(319);
    let mut dirty = r1.to_vec();
    dirty[0] = 0x77; // high bytes of the version word: ignored by the non-validating decode
    dirty.extend_from_slice(&[0x55; 7]);
    let (dirty, short) = (Bytes::from(dirty), Bytes::from(short));
    txs.extend([
        rpg_call(&m1, id, 0, rpg_balance(&r1)),
        rpg_call(&d, id, 2, rpg_balance(&r1)),            // outsider: Unauthorized
        rpg_call(&d, id, 3, rpg_balance(&short)),         // admission continues: InvalidReceipt
        rpg_call(&m1, id, 1, rpg_balance(&dirty)),
        rpg_call(&m1, id, 2, rpg_claim(RECEIVE_POLICY_GUARD_ADDRESS, &r1)),
        rpg_call(&d, id, 4, rpg_claim(a1, &r1)),          // UnauthorizedClaimer
        rpg_call(&m1, id, 3, rpg_claim(a1, &dirty)),      // resume to the receiver
        rpg_call(&m1, id, 4, rpg_claim(a1, &r1)),         // InvalidReceipt (claimed)
        rpg_call(&tp, id, 0, rpg_claim(key(122).address(), &r2)), // third party reroute
        rpg_call(&d, id, 5, rpg_balance(&rw)),
        rpg_call(&d, id, 6, rpg_claim(d.address(), &rw)), // originator reroute
        rpg_call(&d, id, 7, rpg_burn(&r3)),               // no BURN_BLOCKED_ROLE
        rpg_call(&m2, id, 0, rpg_claim(v1, &r2)),         // UnauthorizedClaimer (third party mode)
        rpg_call(&m1, id, 5, Bytes::from_static(&[0x96, 0xc1, 0x26])), // missing selector
        rpg_call(&m1, id, 6, Bytes::from_static(&[1, 2, 3, 4])),       // unknown selector
    ]);
    env.full(txs, deps, vec![]);
    finalize_last(&mut env, 2);
    env.blocks.last_mut().unwrap().senders = vec![Bytes::new(); 2];
    out.ok("scenario_zpc_rpg_receive_policy_guard", &env, 0, Mode::Minimal);
}

fn finalize_last(env: &mut Env, count: u64) {
    env.blocks.last_mut().unwrap().finalize = Some(U256::from(count));
}


// ---- ABI decoding under every decoder mode (pre-T11 lenient, T11 strict, T12 strict with
// trailing bytes) for each zone-reachable precompile entry point --------------------------------

/// Calldata variants: as is, dirty high bytes in each head word, a dirty byte just above an
/// address, trailing / missing bytes, and a non-canonical layout (an extra word after the head
/// with every offset-looking head word moved by 32).
pub fn variants(c: &[u8]) -> Vec<Vec<u8>> {
    let mut out = vec![c.to_vec()];
    let words = (c.len().saturating_sub(4)) / 32;
    for i in 0..words.min(8) {
        let mut v = c.to_vec();
        v[4 + 32 * i] = 0xff;
        out.push(v);
        let mut v = c.to_vec();
        v[4 + 32 * i + 11] ^= 0x01;
        out.push(v);
        let mut v = c.to_vec();
        v[4 + 32 * i + 30] ^= 0x01;
        out.push(v);
    }
    let mut v = c.to_vec();
    v.extend_from_slice(&[0u8; 32]);
    out.push(v);
    let mut v = c.to_vec();
    v.push(0x01);
    out.push(v);
    if c.len() > 4 {
        out.push(c[..c.len() - 1].to_vec());
    }
    if c.len() >= 36 {
        out.push(c[..c.len() - 32].to_vec());
    }
    // offsets
    let body = &c[4.min(c.len())..];
    let mut head_end = None;
    for i in 0..words {
        let w = U256::from_be_slice(&body[32 * i..32 * i + 32]);
        if w >= U256::from(32) && w < U256::from(body.len()) && w % U256::from(32) == U256::ZERO {
            let o = w.to::<usize>();
            head_end = Some(head_end.map_or(o, |h: usize| h.min(o)));
        }
    }
    if let Some(h) = head_end {
        let mut nb = body.to_vec();
        for i in 0..h / 32 {
            let w = U256::from_be_slice(&nb[32 * i..32 * i + 32]);
            if w >= U256::from(h) && w < U256::from(body.len()) && w % U256::from(32) == U256::ZERO {
                nb[32 * i..32 * i + 32].copy_from_slice(&(w + U256::from(32)).to_be_bytes::<32>());
            }
        }
        nb.splice(h..h, [0u8; 32]);
        let mut v = c[..4].to_vec();
        v.extend_from_slice(&nb);
        out.push(v);
        // dirty padding of the last word
        let mut v = c.to_vec();
        let n = v.len();
        if n % 32 == 4 && v[n - 1] == 0 {
            v[n - 1] = 0x01;
            out.push(v);
        }
    }
    out
}

fn sel_words(sel: u32, words: &[U256]) -> Vec<u8> {
    let mut v = sel.to_be_bytes().to_vec();
    for w in words {
        v.extend_from_slice(&w.to_be_bytes::<32>());
    }
    v
}

fn aw(a: Address) -> U256 {
    U256::from_be_slice(a.as_slice())
}

fn abi_calls(id: u64) -> Vec<(Address, Vec<u8>)> {
    use alloy_sol_types::SolCall;
    use tempo_contracts::precompiles::{IAccountKeychain, INonce, ITIP20};
    let d = dev();
    let da = d.address();
    let ob = ZONE_OUTBOX_ADDRESS;
    let kc = tempo_precompiles::ACCOUNT_KEYCHAIN_ADDRESS;
    let p = PATH_USD_ADDRESS;
    let k = key(57).address();
    let rc = receipt(p, Address::ZERO, da, ob, 5, 9, 2, false);
    let mut v: Vec<(Address, Vec<u8>)> = vec![
        (p, ITIP20::balanceOfCall { account: da }.abi_encode()),
        (p, ITIP20::allowanceCall { owner: da, spender: ob }.abi_encode()),
        (p, ITIP20::noncesCall { owner: da }.abi_encode()),
        (p, ITIP20::approveCall { spender: ob, amount: U256::from(7) }.abi_encode()),
        (p, ITIP20::transferCall { to: ob, amount: U256::from(7) }.abi_encode()),
        (p, tempo_contracts::precompiles::IRolesAuth::hasRoleCall { account: da, role: B256::repeat_byte(1) }.abi_encode()),
        (p, permit_input(&key(3), p, ob, U256::from(11), U256::from(FAR), id, U256::ZERO)),
        (kc, IAccountKeychain::getKeyCall { account: da, keyId: k }.abi_encode()),
        (kc, IAccountKeychain::getRemainingLimitCall { account: da, keyId: k, token: p }.abi_encode()),
        (kc, IAccountKeychain::revokeKeyCall { keyId: k }.abi_encode()),
        (kc, IAccountKeychain::updateSpendingLimitCall { keyId: k, token: p, newLimit: U256::from(5) }.abi_encode()),
        (kc, IAccountKeychain::isAdminKeyCall { account: da, keyId: k }.abi_encode()),
        (tempo_precompiles::NONCE_PRECOMPILE_ADDRESS, INonce::getNonceCall { account: da, nonceKey: U256::from(5) }.abi_encode()),
        (tempo_precompiles::STORAGE_CREDITS_ADDRESS, sel_words(0x70a08231, &[aw(da)])),
        (tempo_precompiles::STORAGE_CREDITS_ADDRESS, sel_words(0x21175b4a, &[U256::from(1)])),
        (tempo_precompiles::STORAGE_CREDITS_ADDRESS, sel_words(0xffe295c3, &[U256::from(3)])),
        (RECEIVE_POLICY_GUARD_ADDRESS, rpg_balance(&rc).to_vec()),
        (RECEIVE_POLICY_GUARD_ADDRESS, rpg_claim(da, &rc).to_vec()),
        (ob, withdraw(p, key(123).address(), 1000).to_vec()),
    ];
    // a TIP-20 call with a string/bytes-free static signature and a uint8 (decimals has none)
    v.push((p, ITIP20::burnCall { amount: U256::from(1) }.abi_encode()));
    v
}

/// EIP-2612 permit calldata signed by owner.
pub fn permit_input(owner: &alloy_signer_local::PrivateKeySigner, token: Address, spender: Address, value: U256, deadline: U256, chain_id: u64, nonce: U256) -> Vec<u8> {
    use alloy_primitives::keccak256;
    use alloy_sol_types::{SolCall, SolValue};
    use tempo_precompiles::tip20::{EIP712_DOMAIN_TYPEHASH, PERMIT_TYPEHASH, VERSION_HASH};
    let name = token_name(token);
    let domain = keccak256((EIP712_DOMAIN_TYPEHASH, keccak256(name.as_bytes()), VERSION_HASH, U256::from(chain_id), token).abi_encode());
    let st = keccak256((PERMIT_TYPEHASH, owner.address(), spender, value, nonce, deadline).abi_encode());
    let mut m = vec![0x19u8, 0x01];
    m.extend_from_slice(domain.as_slice());
    m.extend_from_slice(st.as_slice());
    let sig = owner.sign_hash_sync(&keccak256(&m)).unwrap();
    tempo_contracts::precompiles::ITIP20::permitCall {
        owner: owner.address(),
        spender,
        value,
        deadline,
        v: 27 + sig.v() as u8,
        r: sig.r().into(),
        s: sig.s().into(),
    }
    .abi_encode()
}

/// The token's name from the zone genesis (short string in slot 2).
fn token_name(token: Address) -> String {
    let g = genesis();
    let st = g.alloc.get(&token).unwrap().storage.as_ref().unwrap();
    let w = st.get(&B256::with_last_byte(2)).copied().unwrap_or_default();
    let len = (w[31] / 2) as usize;
    String::from_utf8(w[..len].to_vec()).unwrap()
}

fn abi(out: &mut Out<'_>) {
    if let Ok(first) = std::env::var("ZPC_ABI_SPLIT") {
        let n_calls = abi_calls(1).len();
        for ci in 0..n_calls {
            let mut env = Env::new(world_before(&first), true, T);
            let id = env.chain_id;
            let d = dev();
            let (to, c) = abi_calls(id).remove(ci);
            let txs: Vec<Bytes> = variants(&c).into_iter().enumerate().map(|(n, v)| legacy(&d, id, n as u64, TxKind::Call(to), v.into(), 300_000)).collect();
            env.full(txs, vec![], vec![]);
            finalize_last(&mut env, 0);
            let _ = out.any(&format!("scenario_zpc_abisplit_{ci:02}"), &env, 0, Mode::Full);
        }
        return;
    }
    for (first, tag) in [("t4", "t3"), ("t11", "t10"), ("t12", "t11"), ("t13", "t12"), ("", "t14")] {
        let w = if first.is_empty() { dev_world(|_| {}) } else { world_before(first) };
        let mut env = Env::new(w, true, T);
        let id = env.chain_id;
        let d = dev();
        let mut txs = vec![];
        let mut n = 0u64;
        for (to, c) in abi_calls(id) {
            for v in variants(&c) {
                txs.push(legacy(&d, id, n, TxKind::Call(to), v.into(), 300_000));
                n += 1;
            }
        }
        env.full(txs, vec![], vec![]);
        finalize_last(&mut env, 0);
        out.ok(&format!("scenario_zpc_abi_{tag}"), &env, 0, Mode::Minimal);
    }
}


/// Records a valid batch, picking the finalize count (withdrawals and bounce-backs) that makes
/// it valid; every withdrawal sender is plain.
fn ok_finalized(out: &mut Out<'_>, name: &str, env: &mut Env, must: bool) {
    for c in 0..8u64 {
        let b = env.blocks.last_mut().unwrap();
        b.finalize = Some(U256::from(c));
        b.senders = vec![Bytes::new(); c as usize];
        let (_, _, line) = env.build(0, Mode::Full);
        if line.starts_with("ok ") {
            out.ok(name, env, 0, Mode::Minimal);
            return;
        }
        if c == 0 {
            eprintln!("  {name} finalize 0: {line}");
        }
    }
    if must {
        out.failures.push(name.to_owned());
        eprintln!("FAIL {name}: no finalize count makes it valid");
    } else {
        let _ = out.any(name, env, 0, Mode::Minimal);
    }
}

/// TIP-403 simple (whitelist / blacklist) and compound policies as pathUSD's transfer policy:
/// mint-recipient checks on deposits (bounce when forbidden), sender / recipient checks on the
/// outbox's transferFrom, a permit-funded withdrawal, under T14, T8 (policy id from the token's
/// own slot before T9) and T1C (compound policies before T2).
fn policies(out: &mut Out<'_>) {
    for (first, tag) in [("", "t14"), ("t9", "t8"), ("t2", "t1c")] {
        let ob = ZONE_OUTBOX_ADDRESS;
        let set_slot7 = |g: &mut alloy_genesis::Genesis| {
            let st = g.alloc.get_mut(&PATH_USD_ADDRESS).unwrap().storage.get_or_insert_default();
            let k = B256::with_last_byte(7);
            let v = U256::from_be_bytes(st.get(&k).copied().unwrap_or_default().0);
            let mask = (U256::from(1u64) << 160) - U256::from(1u64);
            let nv = (v & mask) | (U256::from(4u64) << 160);
            st.insert(k, B256::from(nv));
        };
        let w = if first.is_empty() {
            dev_world(set_slot7)
        } else {
            let i = FORKS.iter().position(|f| *f == first).unwrap();
            let off: Vec<String> = FORKS[i..].iter().map(|s| format!("{s}Time")).collect();
            dev_world(move |g| {
                for f in &off {
                    g.config.extra_fields.insert_value(f.clone(), FAR).unwrap();
                }
                set_slot7(g);
            })
        };
        let mut env = Env::new(w, true, T);
        let (id, portal) = (env.chain_id, env.portal);
        let d = dev();
        let (k2, k3, k4) = (key(2), key(3), key(4));
        let l1 = &mut env.w.l1_base;
        simple_policy(l1, 2, 0, key(140).address(), &[k2.address(), k3.address(), ob, d.address(), zone_precompiles::ZONE_FEE_MANAGER_ADDRESS, Address::ZERO, tempo_precompiles::TIP_FEE_MANAGER_ADDRESS]);
        simple_policy(l1, 3, 1, key(140).address(), &[k4.address()]);
        compound_policy(l1, 4, 3, 2, 2);
        policy_counter(l1, 5);
        let r = &mut l1.entry(TIP403_REGISTRY_ADDRESS).or_default().storage;
        crate::world::set(
            r,
            PATH_USD_ADDRESS.mapping_slot(tip403_registry_slots::TOKEN_TRANSFER_POLICIES),
            U256::from(4u64) | (U256::ONE << 64),
        );
        let deps = vec![
            encrypted_deposit(portal, PATH_USD_ADDRESS, d.address(), k2.address(), 1_000_000, B256::ZERO, 0xc1, false),
            encrypted_deposit(portal, PATH_USD_ADDRESS, d.address(), key(130).address(), 2_000_000, B256::ZERO, 0xc2, false),
        ];
        let txs = vec![
            legacy(&k2, id, 0, TxKind::Call(PATH_USD_ADDRESS), approve_input(ob, 1_000_000_000), TIP20_TX_GAS),
            legacy(&k2, id, 1, TxKind::Call(ob), withdraw(PATH_USD_ADDRESS, key(131).address(), 400_000), 10_000_000),
            legacy(&d, id, 0, TxKind::Call(PATH_USD_ADDRESS), permit_input(&k3, PATH_USD_ADDRESS, ob, U256::from(700_000), U256::from(FAR), id, U256::ZERO).into(), TIP20_TX_GAS),
            legacy(&d, id, 1, TxKind::Call(PATH_USD_ADDRESS), permit_input(&k3, PATH_USD_ADDRESS, ob, U256::from(700_000), U256::from(FAR), id, U256::ZERO).into(), TIP20_TX_GAS), // nonce reused
            legacy(&d, id, 2, TxKind::Call(PATH_USD_ADDRESS), permit_input(&k3, PATH_USD_ADDRESS, ob, U256::from(1), U256::from(5), id, U256::ONE).into(), TIP20_TX_GAS), // expired
            legacy(&k3, id, 0, TxKind::Call(ob), withdraw(PATH_USD_ADDRESS, key(133).address(), 600_000), 10_000_000),
        ];
        env.full(txs, deps, vec![]);
        ok_finalized(out, &format!("scenario_zpc_tip403_policies_{tag}"), &mut env, tag != "t1c");
    }
}

/// TIP-1060 storage credits: a contract slot set then cleared (credits), the StorageCredits
/// precompile's mode / budget setters and its account-scoped reads.
fn storage_credits(out: &mut Out<'_>) {
    let c = Address::repeat_byte(0xc7);
    let mut env = Env::new(
        dev_world(|g| {
            g.alloc.insert(c, alloy_genesis::GenesisAccount { code: Some(counter_runtime().into()), ..Default::default() });
        }),
        true,
        T,
    );
    let id = env.chain_id;
    let d = dev();
    let sc = tempo_precompiles::STORAGE_CREDITS_ADDRESS;
    let word = |x: u8| {
        let mut v = vec![0u8; 32];
        v[31] = x;
        Bytes::from(v)
    };
    let da = d.address();
    let txs = vec![
        legacy(&d, id, 0, TxKind::Call(c), word(7), 300_000),
        legacy(&d, id, 1, TxKind::Call(c), word(0), 300_000),
        legacy(&d, id, 2, TxKind::Call(sc), sel_words(0x70a08231, &[aw(da)]).into(), 300_000),
        legacy(&key(2), id, 0, TxKind::Call(sc), sel_words(0x70a08231, &[aw(da)]).into(), 300_000),
        legacy(&d, id, 3, TxKind::Call(sc), sel_words(0x21175b4a, &[U256::from(1)]).into(), 300_000),
        legacy(&d, id, 4, TxKind::Call(c), word(9), 300_000),
        legacy(&d, id, 5, TxKind::Call(c), word(0), 300_000),
        legacy(&d, id, 6, TxKind::Call(sc), sel_words(0xffe295c3, &[U256::from(1)]).into(), 300_000),
        legacy(&d, id, 7, TxKind::Call(c), word(3), 300_000),
        legacy(&d, id, 8, TxKind::Call(c), word(0), 300_000),
        legacy(&d, id, 9, TxKind::Call(sc), sel_words(0x21175b4a, &[U256::from(2)]).into(), 300_000),
        legacy(&d, id, 10, TxKind::Call(c), word(4), 300_000),
        legacy(&d, id, 11, TxKind::Call(sc), sel_words(0x21175b4a, &[U256::from(3)]).into(), 300_000),
        legacy(&d, id, 12, TxKind::Call(sc), sel_words(0x13668995, &[aw(da)]).into(), 300_000),
        legacy(&d, id, 13, TxKind::Call(sc), sel_words(0x7865e71f, &[aw(da)]).into(), 300_000),
    ];
    env.full(txs, vec![], vec![]);
    finalize_last(&mut env, 0);
    out.ok("scenario_zpc_storage_credits", &env, 0, Mode::Minimal);
}


// ---- two chained batches -----------------------------------------------------------------------

/// Applies a batch's per-block bundle states to a plain state (the batch's post-state).
fn apply_bundles(state: &mut crate::trie::State, bundles: &[revm::database::BundleState]) {
    for b in bundles {
        for (addr, acct) in &b.state {
            match &acct.info {
                None => {
                    state.remove(addr);
                }
                Some(info) => {
                    let e = state.entry(*addr).or_default();
                    if acct.was_destroyed() {
                        e.storage.clear();
                    }
                    e.nonce = info.nonce;
                    e.balance = info.balance;
                    let code = info
                        .code
                        .as_ref()
                        .map(|c| c.original_bytes())
                        .or_else(|| b.contracts.get(&info.code_hash).map(|c| c.original_bytes()));
                    if let Some(c) = code {
                        e.code = if c.is_empty() { None } else { Some(c) };
                    } else if info.code_hash == alloy_primitives::KECCAK256_EMPTY {
                        e.code = None;
                    }
                    for (slot, s) in &acct.storage {
                        crate::world::set(&mut e.storage, *slot, s.present_value);
                    }
                }
            }
        }
    }
}

/// Batch 1 (deposits, transfers, a withdrawal, a key authorization, a receive-policy diversion),
/// then batch 2 starting from batch 1's post-state and final header, continuing the same Tempo
/// chain, deposit queue and withdrawal batch index.
fn chained(out: &mut Out<'_>) {
    let d = dev();
    let ob = ZONE_OUTBOX_ADDRESS;
    let mut env = Env::new(
        dev_world(|g| {
            fund_genesis(g, PATH_USD_ADDRESS, ob, U256::from(1_000_000_000u64));
        }),
        true,
        T,
    );
    let (id, portal) = (env.chain_id, env.portal);
    receive_policy(&mut env.w.l1_base, ob, (0, 0), (1, 1), Address::ZERO);
    env.full(vec![pay(&d, id, 0, key(2).address(), 0)], vec![], vec![token(7)]);
    let ak = key(58);
    let mut aa = aa_tx(id, 1, vec![call(PATH_USD_ADDRESS, approve_input(ob, 1_000_000_000))]);
    let mock = TempoSignature::Primitive(PrimitiveSignature::Secp256k1(alloy_primitives::Signature::test_signature()));
    aa.key_authorization = Some(key_authorization(&d, id, &mock, ak.address()));
    let sig = sign_secp(&aa, &d);
    let deps = vec![
        encrypted_deposit(portal, PATH_USD_ADDRESS, d.address(), key(150).address(), 5_000_000, B256::ZERO, 0xd1, false),
        encrypted_deposit(portal, token(7).token, d.address(), key(151).address(), 6_000_000, B256::ZERO, 0xd2, false),
    ];
    let txs = vec![aa_bytes(aa, sig), legacy(&d, id, 2, TxKind::Call(ob), withdraw(PATH_USD_ADDRESS, key(152).address(), 300_000), 10_000_000)];
    env.full(txs, deps, vec![]);
    ok_finalized(out, "scenario_zpc_chain_batch1", &mut env, true);
    let (config, witness, line) = env.build(0, Mode::Full);
    assert!(line.starts_with("ok "), "batch 1: {line}");
    let (r, bundles, header) = spf_post::prove_zone_batch(&config, witness);
    assert_eq!(crate::expected::line(&r.map_err(|_| zone_spf::Error::EmptyZoneBatch)), line, "vendored SPF agrees");
    let header = header.unwrap();
    apply_bundles(&mut env.w.zone, &bundles);
    assert_eq!(crate::trie::state_root(&env.w.zone), header.inner.state_root, "post-state root");
    // Batch 2 continues from batch 1.
    let last_l1 = env.w.l1.blocks.last().unwrap().state.clone();
    let initial = env.w.l1.headers().last().unwrap().clone();
    env.w.parent = header;
    env.w.l1 = crate::world::L1Chain::new(initial);
    env.w.l1_base = last_l1;
    env.blocks.clear();
    let at = env.ts + 2;
    let rw = receipt(PATH_USD_ADDRESS, Address::ZERO, d.address(), ob, at - 2, 1, 2, false);
    let deps = vec![encrypted_deposit(portal, PATH_USD_ADDRESS, d.address(), key(153).address(), 7_000_000, B256::ZERO, 0xd3, false)];
    let h = tempo_primitives::transaction::tt_signature::KeychainSignature::signing_hash(
        aa_tx(id, 3, vec![call(PATH_USD_ADDRESS, approve_input(ob, 5))]).signature_hash(),
        d.address(),
    );
    let aa2 = aa_tx(id, 3, vec![call(PATH_USD_ADDRESS, approve_input(ob, 5))]);
    let aa2b = aa_bytes(aa2, keychain(d.address(), PrimitiveSignature::Secp256k1(ak.sign_hash_sync(&h).unwrap())));
    let txs = vec![
        aa2b,
        rpg_call(&d, id, 4, rpg_claim(d.address(), &rw)),
        legacy(&key(150), id, 0, TxKind::Call(token(7).token), approve_input(ob, 9), TIP20_TX_GAS),
        legacy(&d, id, 5, TxKind::Call(PATH_USD_ADDRESS), approve_input(ob, 1_000_000_000), TIP20_TX_GAS),
        legacy(&d, id, 6, TxKind::Call(ob), withdraw(PATH_USD_ADDRESS, key(154).address(), 200_000), 10_000_000),
    ];
    env.checkpoint(1);
    env.full(txs, deps, vec![]);
    ok_finalized(out, "scenario_zpc_chain_batch2", &mut env, true);
}


/// Long ABI inputs: a deposit whose ciphertext is 6000 bytes (undecryptable: bounces) and a token
/// enablement with multi-kilobyte name / symbol / currency strings.
fn big_inputs(out: &mut Out<'_>) {
    for (tag, big_dep, big_tok) in [("deposit", true, false), ("token", false, true), ("both", true, true)] {
        let d = dev();
        let mut env = Env::new(dev_world(|_| {}), true, T);
        let (id, portal) = (env.chain_id, env.portal);
        let mut dep = encrypted_deposit(portal, PATH_USD_ADDRESS, d.address(), key(160).address(), 1_000_000, B256::ZERO, 0xe1, false);
        if big_dep {
            dep.0.encrypted.ciphertext = Bytes::from(vec![0x5a; 6000]);
        }
        let mut tk = token(9);
        if big_tok {
            tk.name = "N".repeat(3000);
            tk.symbol = "S".repeat(2100);
        }
        let t9 = tk.token;
        let mut txs = vec![pay(&d, id, 0, key(2).address(), 0)];
        if big_tok {
            // name(), symbol(), DOMAIN_SEPARATOR() read the long strings back.
            for (n, sel) in [0x06fdde03u32, 0x95d89b41, 0x3644e515].iter().enumerate() {
                txs.push(legacy(&d, id, 1 + n as u64, TxKind::Call(t9), sel_words(*sel, &[]).into(), 2_000_000));
            }
        }
        env.full(txs, vec![dep], vec![tk]);
        ok_finalized(out, &format!("scenario_zpc_big_inputs_{tag}"), &mut env, true);
    }
}
