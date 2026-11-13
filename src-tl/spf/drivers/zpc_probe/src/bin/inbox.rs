use alloy_evm::{EvmInternals, precompiles::{DynPrecompile, Precompile as _, PrecompileInput}};
use alloy_primitives::{Address, B256, Bytes, U256, address, hex, keccak256};
use alloy_sol_types::{SolCall, SolValue};
use revm::{Context, context::{CfgEnv, TxEnv, JournalTr}, database::InMemoryDB};
use std::{cell::RefCell, rc::Rc, io::Write};
use tempo_chainspec::hardfork::TempoHardfork;
use tempo_precompiles::{storage::{StorageCtx, actions::StorageActions, evm::EvmPrecompileStorageProvider, PrecompileStorageProvider}, storage_credits::NonCreditableSlots};
use tempo_primitives::{TempoBlockEnv, TempoHeader};
use tempo_zone_contracts::{IZoneInbox, IZoneOutbox, DecryptionData, ChaumPedersenProof, QueuedDeposit, DepositType, EnabledToken, Deposit, DepositPayload};
use zone_precompiles::{ZonePrecompileEnv, L1State, test_utils::MockL1Reader, TempoState, ZoneInbox};

type Ctx = Context<TempoBlockEnv, TxEnv, CfgEnv<TempoHardfork>, InMemoryDB>;

struct S { ctx: Ctx, script: std::fs::File }

fn hx(b: &[u8]) -> String { hex::encode(b) }

impl S {
    fn line(&mut self, l: String) { writeln!(self.script, "{}", l).unwrap(); }
    fn call<P: alloy_evm::precompiles::Precompile>(&mut self, label: &str, pc: &P, target: Address, caller: Address, data: &[u8], gas: u64, st: bool) {
        self.line(format!("call {} {} {} {} {} {}", label, hx(target.as_slice()), hx(caller.as_slice()), gas, st as u8, if data.is_empty() { "-".to_string() } else { hx(data) }));
        let cp = self.ctx.journaled_state.checkpoint();
        let res = pc.call(PrecompileInput { data, gas, reservoir: 0, caller, value: U256::ZERO, target_address: target, is_static: st, bytecode_address: target, internals: EvmInternals::from_context(&mut self.ctx) });
        match res {
            Ok(o) => {
                let s = if o.is_success() { "ok" } else if o.is_revert() { "revert" } else { "halt" };
                if !o.is_success() { self.ctx.journaled_state.checkpoint_revert(cp); } else { self.ctx.journaled_state.checkpoint_commit(); }
                let gu = if o.is_halt() { 0 } else { o.gas_used };
                println!("call {} {} gas={} refund={} out={}", label, s, gu, if o.is_success() { o.gas_refunded } else { 0 }, hx(&o.bytes));
            }
            Err(e) => { self.ctx.journaled_state.checkpoint_revert(cp); println!("call {} fatal", label); let _ = e; }
        }
        let logs: Vec<_> = self.ctx.journaled_state.logs.drain(..).collect();
        for l in logs {
            let t: Vec<String> = l.data.topics().iter().map(|t| hx(t.as_slice())).collect();
            println!("log {} {} {} {}", hx(l.address.as_slice()), t.len(), t.join(" "), hx(&l.data.data));
        }
    }
    fn hook(&mut self, label: &str, line: String, f: impl FnOnce() -> tempo_precompiles::Result<()>) {
        self.line(format!("{} {}", line, label));
        let cfg = self.ctx.cfg.clone();
        let cp = self.ctx.journaled_state.checkpoint();
        let (ok, gas) = {
            let mut p = EvmPrecompileStorageProvider::new(EvmInternals::from_context(&mut self.ctx), u64::MAX, 0, cfg.spec, false, false, cfg.gas_params);
            p.set_tip1060_storage_credits(false);
            let r = StorageCtx::enter(&mut p, f);
            (r.is_ok(), p.gas_used())
        };
        if ok { self.ctx.journaled_state.checkpoint_commit(); } else { self.ctx.journaled_state.checkpoint_revert(cp); }
        println!("hook {} {} gas={}", label, if ok { 0 } else { 1 }, gas);
        let logs: Vec<_> = self.ctx.journaled_state.logs.drain(..).collect();
        for l in logs {
            let t: Vec<String> = l.data.topics().iter().map(|t| hx(t.as_slice())).collect();
            println!("log {} {} {} {}", hx(l.address.as_slice()), t.len(), t.join(" "), hx(&l.data.data));
        }
    }
    fn sload(&mut self, a: Address, slot: U256) {
        self.line(format!("sload {} {}", hx(a.as_slice()), hx(&slot.to_be_bytes::<32>())));
        let v = self.ctx.journaled_state.sload(a, slot).map(|v| v.data).unwrap_or_default();
        println!("sload {} {} {}", hx(a.as_slice()), hx(&slot.to_be_bytes::<32>()), hx(&v.to_be_bytes::<32>()));
    }
}

fn hdr(parent: B256, number: u64, ts: u64, millis: u64) -> (Bytes, B256) {
    let mut h = TempoHeader::default();
    h.inner.parent_hash = parent;
    h.inner.number = number;
    h.inner.timestamp = ts;
    h.inner.state_root = B256::repeat_byte(number as u8);
    h.timestamp_millis_part = millis;
    let enc = alloy_rlp::encode(&h);
    let hash = keccak256(&enc);
    (enc.into(), hash)
}

fn main() {
    let spec_s = std::env::args().nth(1).unwrap_or("T13".into());
    let spec = match spec_s.as_str() {
        "G" => TempoHardfork::Genesis, "T0" => TempoHardfork::T0, "T1" => TempoHardfork::T1, "T1A" => TempoHardfork::T1A,
        "T1B" => TempoHardfork::T1B, "T1C" => TempoHardfork::T1C, "T2" => TempoHardfork::T2, "T3" => TempoHardfork::T3,
        "T4" => TempoHardfork::T4, "T5" => TempoHardfork::T5, "T6" => TempoHardfork::T6, "T7" => TempoHardfork::T7,
        "T8" => TempoHardfork::T8, "T9" => TempoHardfork::T9, "T10" => TempoHardfork::T10, "T11" => TempoHardfork::T11,
        "T12" => TempoHardfork::T12, _ => TempoHardfork::T13 };
    let mut ctx: Ctx = Context::new(InMemoryDB::default(), spec);
    ctx.cfg.gas_params = tempo_revm::gas_params::tempo_gas_params(spec);
    ctx.block.inner.number = U256::from(1u64);
    ctx.block.inner.timestamp = U256::from(2_000_000u64);
    let script = std::fs::File::create(format!("/tmp/zpc_s_{}.txt", spec_s)).unwrap();
    let mut s = S { ctx, script };
    s.line(format!("spec {}", spec_s));
    s.line("env 1 2000000 0 1".into());
    let portal = Address::repeat_byte(0xAA);
    s.line(format!("portal {}", hx(portal.as_slice())));
    let l1r = MockL1Reader::default();
    let l1 = L1State::new(l1r.clone(), portal);
    let env = ZonePrecompileEnv::new(&s.ctx.cfg.clone(), StorageActions::disabled(), Rc::new(RefCell::new(NonCreditableSlots::empty())));
    let tok = address!("0x20c0000000000000000000000000000000000001");
    let inbox = address!("0x1c00000000000000000000000000000000000001");
    let outbox = address!("0x1c00000000000000000000000000000000000002");
    let tstate = address!("0x1c00000000000000000000000000000000000000");
    let user = Address::repeat_byte(0x11);
    let sender = Address::repeat_byte(0xDD);

    {
        let reg = address!("0x403C000000000000000000000000000000000000");
        let slot = U256::from_be_bytes(keccak256([B256::left_padding_from(tok.as_slice()).0, U256::from(4).to_be_bytes::<32>()].concat()).0);
        let v = U256::from(1u64) | (U256::from(1u64) << 64);
        s.ctx.journaled_state.database.insert_account_storage(reg, slot, v).unwrap();
        s.line(format!("zstore {} {} {}", hx(reg.as_slice()), hx(&slot.to_be_bytes::<32>()), hx(&v.to_be_bytes::<32>())));
    }
    // TempoState genesis checkpoint
    let (h0, hash0) = hdr(B256::ZERO, 100, 1000, 0);
    {
        let cfg = s.ctx.cfg.clone();
        let mut p = EvmPrecompileStorageProvider::new(EvmInternals::from_context(&mut s.ctx), u64::MAX, 0, cfg.spec, false, false, cfg.gas_params);
        StorageCtx::enter(&mut p, || TempoState::new().initialize(&h0)).unwrap();
    }
    s.line(format!("inittempo {} 100", hx(hash0.as_slice())));
    let (h1, _hash1) = hdr(hash0, 101, 1500, 250);
    let _hash1 = _hash1;

    // L1: sequencer key 0, token enablement, deposit queue
    let seq_key = k256::SecretKey::from_slice(&keccak256(b"seq").0).unwrap();
    let seq_pub = k256::AffinePoint::from(k256::ProjectivePoint::GENERATOR * *seq_key.to_nonzero_scalar());
    let (sx, sp) = zone_precompiles::ecies::compressed_x_and_parity(&seq_pub);
    let l1r2 = l1r.clone();
    let mut l1put = |s: &mut S, a: Address, slot: U256, v: U256| {
        l1r2.insert(a, slot, 101, v);
        l1r2.insert(a, slot, 102, v);
        s.line(format!("l1 {} {} {}", hx(a.as_slice()), hx(&slot.to_be_bytes::<32>()), hx(&v.to_be_bytes::<32>())));
    };
    let keys_base = U256::from_be_bytes(keccak256(U256::from(5).to_be_bytes::<32>()).0);
    l1put(&mut s, portal, keys_base, U256::from_be_bytes(sx.0));
    l1put(&mut s, portal, keys_base + U256::from(1), U256::from(sp));
    let et = EnabledToken { token: tok, name: "Zone USD".into(), symbol: "ZUSD".into(), currency: "USD".into() };
    let teh = et.hash_with_previous(B256::ZERO);
    l1put(&mut s, portal, U256::from(26), U256::from_be_bytes(teh.0));
    l1put(&mut s, portal, U256::from(7), U256::from(1));

    // deposits: one valid, one with a corrupted ciphertext
    let mk = |to: Address, amount: u128, corrupt: bool| -> (Deposit, DecryptionData) {
        let e = zone_precompiles::ecies::encrypt_deposit(&sx, sp, to, B256::repeat_byte(0x77), sender, portal, U256::ZERO).unwrap();
        let mut ct = e.ciphertext.clone();
        if corrupt { ct[0] ^= 1; }
        let d = Deposit { token: tok, sender, amount, tempoRefundRecipient: Address::repeat_byte(0xEE), keyIndex: U256::ZERO,
            encrypted: DepositPayload { ephemeralPubkeyX: e.eph_pub_x, ephemeralPubkeyYParity: e.eph_pub_y_parity, ciphertext: ct.into(), nonce: e.nonce.into(), tag: e.tag.into() } };
        let pr = zone_precompiles::ecies::compute_ecdh_proof(&seq_key, &e.eph_pub_x, e.eph_pub_y_parity).unwrap();
        (d, DecryptionData { sharedSecret: pr.shared_secret, sharedSecretYParity: pr.shared_secret_y_parity, cpProof: ChaumPedersenProof { s: pr.cp_proof.s, c: pr.cp_proof.c } })
    };
    let (d1, x1) = mk(user, 1_000_000, false);
    let (d2, x2) = mk(user, 50, true);
    let mut h = B256::ZERO;
    for d in [&d1, &d2] {
        h = keccak256((DepositType::Deposit, d.clone(), h).abi_encode_params());
    }
    l1put(&mut s, portal, U256::from(3), U256::from_be_bytes(h.0));
    let q = |d: &Deposit| QueuedDeposit { depositType: DepositType::Deposit, depositData: d.abi_encode().into(), rejected: false };
    let adv = IZoneInbox::advanceTempoCall { header: h1, deposits: vec![q(&d1), q(&d2)], decryptions: vec![x1, x2], enabledTokens: vec![et] }.abi_encode();
    let pin = ZoneInbox::create(l1.clone(), &env);
    s.call("advanceTempo", &pin, inbox, Address::ZERO, &adv, 30_000_000, false);
    s.call("advanceTempo_again_static", &pin, inbox, Address::ZERO, &adv, 30_000_000, true);
    s.call("pdqh", &pin, inbox, user, &IZoneInbox::processedDepositQueueHashCall {}.abi_encode(), 100_000, false);
    s.call("pdn", &pin, inbox, user, &IZoneInbox::processedDepositNumberCall {}.abi_encode(), 100_000, false);
    s.call("petc", &pin, inbox, user, &IZoneInbox::processedEnabledTokenCountCall {}.abi_encode(), 100_000, false);
    s.call("portal", &pin, inbox, user, &IZoneInbox::tempoPortalCall {}.abi_encode(), 100_000, false);
    s.call("adv_nonzero_caller", &pin, inbox, user, &adv, 1_000_000, false);
    let pts = TempoState::create(l1.clone(), &env);
    s.call("ts_number", &pts, tstate, user, &hex::decode("1d04645f").unwrap(), 100_000, false);
    s.call("ts_hash", &pts, tstate, user, &hex::decode("80a4cbc8").unwrap(), 100_000, false);

    // outbox: gas rate, withdrawal, finalize
    l1.reset_transaction_state();
    s.line("l1reset".into());
    l1put(&mut s, portal, U256::from(22), U256::from(100));
    let tcfg = U256::from_be_bytes(keccak256([B256::left_padding_from(tok.as_slice()).0, U256::from(6).to_be_bytes::<32>()].concat()).0);
    l1put(&mut s, portal, tcfg, U256::from(1));
    let pout = zone_precompiles::create_outbox_precompile(l1.clone(), &env);
    s.call("setRate", &pout, outbox, Address::ZERO, &IZoneOutbox::setTempoGasRateCall { _tempoGasRate: 2 }.abi_encode(), 1_000_000, false);
    s.call("setRate_user", &pout, outbox, user, &IZoneOutbox::setTempoGasRateCall { _tempoGasRate: 2 }.abi_encode(), 1_000_000, false);
    s.call("fee", &pout, outbox, user, &IZoneOutbox::calculateWithdrawalFeeCall { gasLimit: 1000 }.abi_encode(), 100_000, false);
    let pt = zone_precompiles::create_tip20_precompile(tok, &env);
    let appr = hex::decode(format!("095ea7b3{}{}", hx(B256::left_padding_from(outbox.as_slice()).as_slice()), hx(&U256::from(1_000_000u64).to_be_bytes::<32>()))).unwrap();
    s.call("approve", &pt, tok, user, &appr, 1_000_000, false);
    s.call("balance", &pt, tok, user, &hex::decode(format!("70a08231{}", hx(B256::left_padding_from(user.as_slice()).as_slice()))).unwrap(), 100_000, false);
    l1.reset_transaction_state();
    s.line("l1reset".into());
    let txh = B256::repeat_byte(0x42);
    let _g = zone_precompiles::tx_context::set_current_transaction(txh, user);
    s.line(format!("tx {} {}", hx(txh.as_slice()), hx(user.as_slice())));
    let req = IZoneOutbox::requestWithdrawalCall { token: tok, to: Address::repeat_byte(0x33), amount: 300, memo: B256::repeat_byte(0x44), gasLimit: 0, zoneFallbackRecipient: user, data: Bytes::from(vec![1u8, 2, 3]), revealTo: Bytes::new() }.abi_encode();
    s.call("requestWithdrawal", &pout, outbox, user, &req, 10_000_000, false);
    s.call("requestWithdrawal_lowgas", &pout, outbox, user, &req, 60_000, false);
    let reveal = { let mut v = vec![sp]; v.extend_from_slice(sx.as_slice()); Bytes::from(v) };
    let req2 = IZoneOutbox::requestWithdrawalCall { token: tok, to: Address::repeat_byte(0x34), amount: 5, memo: B256::ZERO, gasLimit: 100, zoneFallbackRecipient: user, data: Bytes::from(vec![9u8; 40]), revealTo: reveal }.abi_encode();
    s.call("requestWithdrawal_reveal", &pout, outbox, user, &req2, 10_000_000, false);
    let bad = IZoneOutbox::requestWithdrawalCall { token: tok, to: Address::repeat_byte(0x34), amount: 5, memo: B256::ZERO, gasLimit: 100, zoneFallbackRecipient: user, data: Bytes::new(), revealTo: Bytes::from(vec![4u8; 33]) }.abi_encode();
    s.call("requestWithdrawal_badreveal", &pout, outbox, user, &bad, 1_000_000, false);
    s.call("pending", &pout, outbox, Address::ZERO, &IZoneOutbox::getPendingWithdrawalsCall {}.abi_encode(), 1_000_000, false);
    let fin = IZoneOutbox::finalizeWithdrawalBatchCall { count: U256::from(3), blockNumber: 1, encryptedSenders: vec![Bytes::new(), Bytes::new(), Bytes::from(vec![7u8; 113])] }.abi_encode();
    let finbad = IZoneOutbox::finalizeWithdrawalBatchCall { count: U256::from(3), blockNumber: 1, encryptedSenders: vec![Bytes::new(), Bytes::new(), Bytes::new()] }.abi_encode();
    s.call("finalize_badlen", &pout, outbox, Address::ZERO, &finbad, 5_000_000, false);
    s.call("finalize", &pout, outbox, Address::ZERO, &fin, 5_000_000, false);
    // bounce-back of withdrawal fallback nonce 1 through a second advanceTempo
    l1.reset_transaction_state();
    s.line("l1reset".into());
    let (h2, _) = hdr(_hash1, 102, 1600, 0);
    let mut to = [0u8; 20]; to[19] = 1;
    let wbb = tempo_zone_contracts::WithdrawalBounceBackDeposit { token: tok, to: Address::from(to), amount: 300 };
    let hq = keccak256((DepositType::WithdrawalBounceBack, wbb.clone(), h).abi_encode_params());
    l1r.insert(portal, U256::from(3), 102, U256::from_be_bytes(hq.0));
    s.line(format!("l1 {} {} {}", hx(portal.as_slice()), hx(&U256::from(3).to_be_bytes::<32>()), hx(&hq.0)));
    l1r.insert(portal, U256::from(26), 102, U256::from_be_bytes(teh.0));
    let adv2 = IZoneInbox::advanceTempoCall { header: h2, deposits: vec![QueuedDeposit { depositType: DepositType::WithdrawalBounceBack, depositData: wbb.abi_encode().into(), rejected: false }], decryptions: vec![], enabledTokens: vec![] }.abi_encode();
    s.call("advanceTempo2", &pin, inbox, Address::ZERO, &adv2, 30_000_000, false);
    s.call("balance2", &pt, tok, user, &hex::decode(format!("70a08231{}", hx(B256::left_padding_from(user.as_slice()).as_slice()))).unwrap(), 100_000, false);
    s.call("refunds", &pin, inbox, user, &IZoneInbox::refundsCall { token: tok, owner: user }.abi_encode(), 100_000, false);
    // misc precompiles through zone_precompiles() and the handler hooks
    let map = zone_precompiles::zone_precompiles(&s.ctx.cfg.clone(), l1.clone(), StorageActions::disabled(), Rc::new(RefCell::new(NonCreditableSlots::empty())));
    let other = Address::repeat_byte(0x22);
    let ben = Address::repeat_byte(0x99);
    let nonce_a = address!("0x4E4F4E4345000000000000000000000000000000");
    let cred_a = address!("0x1060000000000000000000000000000000000000");
    let kc_a = address!("0xAAAAAAAA00000000000000000000000000000000");
    let fm_a = address!("0xfeec000000000000000000000000000000000001");
    let reg_a = address!("0x403C000000000000000000000000000000000000");
    let w = |a: Address| hx(B256::left_padding_from(a.as_slice()).as_slice());
    let u = |v: u64| hx(&U256::from(v).to_be_bytes::<32>());
    let calls: Vec<(&str, Address, Address, String)> = vec![
        ("nonce_get", nonce_a, user, format!("89535803{}{}", w(user), u(5))),
        ("nonce_get_other", nonce_a, other, format!("89535803{}{}", w(user), u(5))),
        ("nonce_get_key0", nonce_a, user, format!("89535803{}{}", w(user), u(0))),
        ("cred_bal", cred_a, user, format!("70a08231{}", w(user))),
        ("cred_bal_other", cred_a, other, format!("70a08231{}", w(user))),
        ("cred_setmode", cred_a, user, format!("21175b4a{}", u(2))),
        ("cred_mode", cred_a, user, format!("13668995{}", w(user))),
        ("cred_budget", cred_a, user, format!("7865e71f{}", w(user))),
        ("cred_setbudget", cred_a, user, format!("ffe295c3{}", u(7))),
        ("cred_budget2", cred_a, user, format!("7865e71f{}", w(user))),
        ("cred_badmode", cred_a, user, format!("21175b4a{}", u(3))),
        ("kc_txkey", kc_a, user, "b07fbc1a".to_string()),
        ("kc_getkey", kc_a, user, format!("bc298553{}{}", w(user), w(other))),
        ("kc_getkey_other", kc_a, other, format!("bc298553{}{}", w(user), w(other))),
        ("kc_remaining", kc_a, user, format!("a7f72cab{}{}{}", w(user), w(other), w(tok))),
        ("kc_remaining_old", kc_a, user, format!("63b4290d{}{}{}", w(user), w(other), w(tok))),
        ("kc_admin", kc_a, user, format!("9009a18d{}{}", w(user), w(user))),
        ("kc_burned", kc_a, user, format!("8e6c7e11{}{}", w(user), u(9))),
        ("fm_any", fm_a, user, "12345678".to_string()),
        ("fm_short", fm_a, user, "12".to_string()),
        ("reg_user", reg_a, user, "12345678".to_string()),
    ];
    for (label, a, c, data) in calls {
        let pc = map.get(&a).unwrap();
        s.call(label, &pc, a, c, &hex::decode(data).unwrap(), 1_000_000, false);
    }
    s.call("nonce_get_again", &map.get(&nonce_a).unwrap(), nonce_a, user, &hex::decode(format!("89535803{}{}", w(user), u(5))).unwrap(), 1_000_000, false);
    s.hook("nonceinc", format!("nonceinc {} {}", hx(user.as_slice()), u(5)), || tempo_precompiles::nonce::NonceManager::new().increment_nonce(user, U256::from(5)).map(|_| ()));
    s.call("nonce_get_after", &map.get(&nonce_a).unwrap(), nonce_a, user, &hex::decode(format!("89535803{}{}", w(user), u(5))).unwrap(), 1_000_000, false);
    let eh = B256::repeat_byte(0xab);
    s.hook("expnonce", format!("expnonce {} {}", hx(eh.as_slice()), 2_000_010u64), || tempo_precompiles::nonce::NonceManager::new().check_and_mark_expiring_nonce(eh, 2_000_010));
    s.hook("expnonce_replay", format!("expnonce {} {}", hx(eh.as_slice()), 2_000_010u64), || tempo_precompiles::nonce::NonceManager::new().check_and_mark_expiring_nonce(eh, 2_000_010));
    s.hook("feepre", format!("feepre {} {} {} {}", hx(user.as_slice()), hx(tok.as_slice()), u(50000), hx(ben.as_slice())), || zone_precompiles::ZoneFeeManager::new().collect_fee_pre_tx(user, tok, U256::from(50000), ben).map(|_| ()));
    s.hook("feepre_toomuch", format!("feepre {} {} {} {}", hx(user.as_slice()), hx(tok.as_slice()), u(5_000_000_000), hx(ben.as_slice())), || zone_precompiles::ZoneFeeManager::new().collect_fee_pre_tx(user, tok, U256::from(5_000_000_000u64), ben).map(|_| ()));
    s.hook("feepost", format!("feepost {} {} {} {} {}", hx(user.as_slice()), u(30000), u(20000), hx(tok.as_slice()), hx(ben.as_slice())), || { StorageCtx.set_tip1060_storage_credit_minting(false); zone_precompiles::ZoneFeeManager::new().collect_fee_post_tx(user, U256::from(30000), U256::from(20000), tok, ben).map(|_| ()) });
    s.call("ben_balance", &pt, tok, ben, &hex::decode(format!("70a08231{}", w(ben))).unwrap(), 100_000, false);
    // access keys: authorize, spend through the fee hooks, views
    {
        use tempo_contracts::precompiles::IAccountKeychain::{SignatureType, KeyRestrictions, TokenLimit};
        use tempo_precompiles::account_keychain::AccountKeychain;
        let k1 = Address::repeat_byte(0x51);
        let k2 = Address::repeat_byte(0x52);
        let wit = B256::repeat_byte(0x5a);
        let exp = 2_001_000u64;
        s.hook("kcorigin", format!("kcorigin {}", hx(user.as_slice())), || AccountKeychain::new().set_tx_origin(user));
        let mk = |admin: bool| -> String {
            if admin {
                format!("kcauth {} {} 1 0 0 0 0 1 1 {} 18446744073709551615", hx(user.as_slice()), hx(k2.as_slice()), hx(wit.as_slice()))
            } else {
                format!("kcauth {} {} 0 {} 1 1 {} {} 0 0 0 0 {} 18446744073709551615", hx(user.as_slice()), hx(k1.as_slice()), exp, hx(tok.as_slice()), u(100000), hx(B256::ZERO.as_slice()))
            }
        };
        let cfg = || KeyRestrictions { expiry: exp, enforceLimits: true, limits: vec![TokenLimit { token: tok, amount: U256::from(100000), period: 0 }], allowAnyCalls: true, allowedCalls: vec![] };
        s.hook("kcauth1", mk(false), || AccountKeychain::new().authorize_key(user, k1, SignatureType::Secp256k1, cfg(), None));
        s.hook("kcauth1_dup", mk(false), || AccountKeychain::new().authorize_key(user, k1, SignatureType::Secp256k1, cfg(), None));
        s.hook("kcauth_admin", mk(true), || AccountKeychain::new().authorize_admin_key(user, k2, SignatureType::P256, Some(wit)));
        s.hook("kctxkey", format!("kctxkey {}", hx(k1.as_slice())), || AccountKeychain::new().set_transaction_key(k1));
        s.hook("feepre_ak", format!("feepre {} {} {} {}", hx(user.as_slice()), hx(tok.as_slice()), u(30000), hx(ben.as_slice())), || zone_precompiles::ZoneFeeManager::new().collect_fee_pre_tx(user, tok, U256::from(30000), ben).map(|_| ()));
        s.hook("feepre_ak_over", format!("feepre {} {} {} {}", hx(user.as_slice()), hx(tok.as_slice()), u(90000), hx(ben.as_slice())), || zone_precompiles::ZoneFeeManager::new().collect_fee_pre_tx(user, tok, U256::from(90000), ben).map(|_| ()));
        s.hook("feepost_ak", format!("feepost {} {} {} {} {}", hx(user.as_slice()), u(20000), u(10000), hx(tok.as_slice()), hx(ben.as_slice())), || { StorageCtx.set_tip1060_storage_credit_minting(false); zone_precompiles::ZoneFeeManager::new().collect_fee_post_tx(user, U256::from(20000), U256::from(10000), tok, ben).map(|_| ()) });
        let kc_pc = map.get(&kc_a).unwrap();
        s.call("kc_getkey1", &kc_pc, kc_a, user, &hex::decode(format!("bc298553{}{}", w(user), w(k1))).unwrap(), 1_000_000, false);
        s.call("kc_rem1", &kc_pc, kc_a, user, &hex::decode(format!("a7f72cab{}{}{}", w(user), w(k1), w(tok))).unwrap(), 1_000_000, false);
        s.call("kc_rem1_old", &kc_pc, kc_a, user, &hex::decode(format!("63b4290d{}{}{}", w(user), w(k1), w(tok))).unwrap(), 1_000_000, false);
        s.call("kc_admin2", &kc_pc, kc_a, user, &hex::decode(format!("9009a18d{}{}", w(user), w(k2))).unwrap(), 1_000_000, false);
        s.call("kc_txkey1", &kc_pc, kc_a, user, &hex::decode("b07fbc1a").unwrap(), 1_000_000, false);
        s.hook("kctxkey0a", format!("kctxkey {}", hx(Address::ZERO.as_slice())), || AccountKeychain::new().set_transaction_key(Address::ZERO));
        // external keychain mutators (unrestricted selectors on zones)
        {
            use tempo_contracts::precompiles::IAccountKeychain as K;
            let k3 = Address::repeat_byte(0x53);
            let k4 = Address::repeat_byte(0x54);
            let legacy = K::authorizeKey_0Call { keyId: k3, signatureType: SignatureType::Secp256k1, expiry: 2_005_000, enforceLimits: true, limits: vec![K::LegacyTokenLimit { token: tok, amount: U256::from(4444) }] }.abi_encode();
            s.call("kc_ext_legacy", &kc_pc, kc_a, user, &legacy, 1_000_000, false);
            s.call("kc_ext_update", &kc_pc, kc_a, user, &K::updateSpendingLimitCall { keyId: k3, token: tok, newLimit: U256::from(55) }.abi_encode(), 1_000_000, false);
            s.call("kc_ext_rem3", &kc_pc, kc_a, user, &hex::decode(format!("a7f72cab{}{}{}", w(user), w(k3), w(tok))).unwrap(), 1_000_000, false);
            s.call("kc_ext_revoke", &kc_pc, kc_a, user, &K::revokeKeyCall { keyId: k3 }.abi_encode(), 1_000_000, false);
            s.call("kc_ext_revoke_again", &kc_pc, kc_a, user, &K::revokeKeyCall { keyId: k3 }.abi_encode(), 1_000_000, false);
            s.call("kc_ext_update_revoked", &kc_pc, kc_a, user, &K::updateSpendingLimitCall { keyId: k3, token: tok, newLimit: U256::from(56) }.abi_encode(), 1_000_000, false);
            s.call("kc_ext_burn", &kc_pc, kc_a, user, &K::burnKeyAuthorizationWitnessCall { witness: B256::repeat_byte(0x61) }.abi_encode(), 1_000_000, false);
            s.call("kc_ext_burn_again", &kc_pc, kc_a, user, &K::burnKeyAuthorizationWitnessCall { witness: B256::repeat_byte(0x61) }.abi_encode(), 1_000_000, false);
            s.call("kc_ext_admin", &kc_pc, kc_a, user, &K::authorizeAdminKeyCall { keyId: k4, signatureType: SignatureType::P256, witness: B256::repeat_byte(0x62) }.abi_encode(), 1_000_000, false);
            let k5 = Address::repeat_byte(0x55);
            let cfg5 = K::KeyRestrictions { expiry: 2_009_000, enforceLimits: true, limits: vec![K::TokenLimit { token: tok, amount: U256::from(9), period: 3600 }], allowAnyCalls: true, allowedCalls: vec![] };
            s.call("kc_ext_t3", &kc_pc, kc_a, user, &K::authorizeKey_1Call { keyId: k5, signatureType: SignatureType::WebAuthn, config: cfg5.clone() }.abi_encode(), 1_000_000, false);
            s.call("kc_ext_rem5", &kc_pc, kc_a, user, &hex::decode(format!("a7f72cab{}{}{}", w(user), w(k5), w(tok))).unwrap(), 1_000_000, false);
            let k6 = Address::repeat_byte(0x56);
            let cfg6 = K::KeyRestrictions { expiry: 2_009_000, enforceLimits: false, limits: vec![], allowAnyCalls: false, allowedCalls: vec![] };
            s.call("kc_ext_t5_wit", &kc_pc, kc_a, user, &K::authorizeKey_2Call { keyId: k6, signatureType: SignatureType::Secp256k1, config: cfg6, witness: B256::repeat_byte(0x63) }.abi_encode(), 1_000_000, false);
            s.call("kc_ext_update5", &kc_pc, kc_a, user, &K::updateSpendingLimitCall { keyId: k5, token: tok, newLimit: U256::from(77) }.abi_encode(), 1_000_000, false);
            s.call("kc_ext_rem5b", &kc_pc, kc_a, user, &hex::decode(format!("a7f72cab{}{}{}", w(user), w(k5), w(tok))).unwrap(), 1_000_000, false);
            s.call("kc_ext_other_origin", &kc_pc, kc_a, other, &K::revokeKeyCall { keyId: k1 }.abi_encode(), 1_000_000, false);
            s.call("kc_ext_static", &kc_pc, kc_a, user, &K::revokeKeyCall { keyId: k1 }.abi_encode(), 1_000_000, true);
        }
        s.hook("kctxkey0", format!("kctxkey {}", hx(Address::ZERO.as_slice())), || AccountKeychain::new().set_transaction_key(Address::ZERO));
    }
    // EIP-2612 permit (fixed gas) signed by a k256 key
    {
        use k256::ecdsa::SigningKey;
        let sk = SigningKey::from_slice(&keccak256(b"owner").0).unwrap();
        let owner = Address::from_raw_public_key(&sk.verifying_key().to_encoded_point(false).as_bytes()[1..]);
        let spender = Address::repeat_byte(0x66);
        let cfg = s.ctx.cfg.clone();
        let mut p = EvmPrecompileStorageProvider::new(EvmInternals::from_context(&mut s.ctx), u64::MAX, 0, cfg.spec, false, false, cfg.gas_params);
        let ds = StorageCtx::enter(&mut p, || tempo_precompiles::tip20::TIP20Token::from_address(tok)?.domain_separator()).unwrap();
        drop(p);
        let deadline = U256::from(3_000_000u64);
        let typeh = keccak256(b"Permit(address owner,address spender,uint256 value,uint256 nonce,uint256 deadline)");
        let sh = keccak256((typeh, owner, spender, U256::from(777u64), U256::ZERO, deadline).abi_encode());
        let dg = keccak256([&[0x19u8, 0x01][..], ds.as_slice(), sh.as_slice()].concat());
        let (sig, rid) = sk.sign_prehash_recoverable(dg.as_slice()).unwrap();
        let sb = sig.to_bytes();
        let v = 27 + rid.to_byte() as u64;
        let mk = |v: u64, dl: U256| hex::decode(format!("d505accf{}{}{}{}{}{}{}", w(owner), w(spender), u(777), hx(&dl.to_be_bytes::<32>()), u(v), hx(&sb[..32]), hx(&sb[32..]))).unwrap();
        s.call("domain_sep", &pt, tok, user, &hex::decode("3644e515").unwrap(), 1_000_000, false);
        s.call("permit", &pt, tok, user, &mk(v, deadline), 1_000_000, false);
        s.call("permit_replay", &pt, tok, user, &mk(v, deadline), 1_000_000, false);
        s.call("permit_badv", &pt, tok, user, &mk(29, deadline), 1_000_000, false);
        s.call("permit_expired", &pt, tok, user, &mk(v, U256::from(1u64)), 1_000_000, false);
        s.call("nonces", &pt, tok, owner, &hex::decode(format!("7ecebe00{}", w(owner))).unwrap(), 1_000_000, false);
        s.call("allowance_permit", &pt, tok, owner, &hex::decode(format!("dd62ed3e{}{}", w(owner), w(spender))).unwrap(), 1_000_000, false);
    }
    s.call("lastBatch", &pout, outbox, user, &IZoneOutbox::lastBatchCall {}.abi_encode(), 100_000, false);
    s.call("nwi", &pout, outbox, user, &IZoneOutbox::nextWithdrawalIndexCall {}.abi_encode(), 100_000, false);
    for slot in 0..5u64 { s.sload(inbox, U256::from(slot)); s.sload(outbox, U256::from(slot)); }
    s.sload(tstate, U256::from(0)); s.sload(tstate, U256::from(1));

}
