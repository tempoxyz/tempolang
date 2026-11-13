use tempo_precompiles::storage::PrecompileStorageProvider;
use alloy_evm::{EvmInternals, precompiles::{Precompile as _, PrecompileInput}};
use alloy_primitives::{Address, Bytes, U256, address, hex};
use revm::{Context, context::{CfgEnv, TxEnv}, database::InMemoryDB};
use std::{cell::RefCell, rc::Rc};
use tempo_chainspec::hardfork::TempoHardfork;
use tempo_precompiles::{
    storage::{StorageCtx, actions::StorageActions, evm::EvmPrecompileStorageProvider},
    storage_credits::NonCreditableSlots,
    tip20::{ITIP20, TIP20Token, ISSUER_ROLE},
};
use tempo_primitives::TempoBlockEnv;
use zone_precompiles::ZonePrecompileEnv;

type Ctx = Context<TempoBlockEnv, TxEnv, CfgEnv<TempoHardfork>, InMemoryDB>;

fn prov(ctx: &mut Ctx, gas: u64) -> EvmPrecompileStorageProvider<'_> {
    let cfg = ctx.cfg.clone();
    EvmPrecompileStorageProvider::new(EvmInternals::from_context(ctx), gas, 0, cfg.spec, cfg.enable_amsterdam_eip8037, false, cfg.gas_params)
}

fn main() {
    // ---- slots ----
    {
        use tempo_precompiles::tip20::tip20_slots as s;
        println!("tip20 roles={} role_admins={} name={} symbol={} currency={} logo={} quote={} next_quote={}@{} tpid={}@{} total={} bal={} allow={} nonces={} paused={}@{} cap={} grpt={} opted={} uri={}",
            s::ROLES, s::ROLE_ADMINS, s::NAME, s::SYMBOL, s::CURRENCY, s::LOGO_URI, s::QUOTE_TOKEN, s::NEXT_QUOTE_TOKEN, s::NEXT_QUOTE_TOKEN_OFFSET,
            s::TRANSFER_POLICY_ID, s::TRANSFER_POLICY_ID_OFFSET, s::TOTAL_SUPPLY, s::BALANCES, s::ALLOWANCES, s::PERMIT_NONCES, s::PAUSED, s::PAUSED_OFFSET, s::SUPPLY_CAP,
            s::GLOBAL_REWARD_PER_TOKEN, s::OPTED_IN_SUPPLY, s::USER_REWARD_INFO);
    }
    {
        use tempo_precompiles::tip403_registry::tip403_registry_slots as s;
        println!("tip403 counter={} records={} set={} recv={} ttp={}", s::POLICY_ID_COUNTER, s::POLICY_RECORDS, s::POLICY_SET, s::RECEIVE_POLICIES, s::TOKEN_TRANSFER_POLICIES);
    }
    {
        use zone_precompiles::outbox::slots as s;
        println!("outbox rate={}@{} nwi={}@{} wqh={} wbi={}@{} max={}@{} wtb={}@{} cbn={}@{} lft={}@{} pending={} lfn={} fr={}",
            s::TEMPO_GAS_RATE, s::TEMPO_GAS_RATE_OFFSET, s::NEXT_WITHDRAWAL_INDEX, s::NEXT_WITHDRAWAL_INDEX_OFFSET, s::WITHDRAWAL_QUEUE_HASH,
            s::WITHDRAWAL_BATCH_INDEX, s::WITHDRAWAL_BATCH_INDEX_OFFSET, s::MAX_WITHDRAWALS_PER_BLOCK, s::MAX_WITHDRAWALS_PER_BLOCK_OFFSET,
            s::WITHDRAWALS_THIS_BLOCK, s::WITHDRAWALS_THIS_BLOCK_OFFSET, s::CURRENT_BLOCK_NUMBER, s::CURRENT_BLOCK_NUMBER_OFFSET,
            s::LAST_FINALIZED_TIMESTAMP, s::LAST_FINALIZED_TIMESTAMP_OFFSET, s::PENDING_WITHDRAWALS, s::LAST_FALLBACK_NONCE, s::FALLBACK_RECIPIENTS);
    }
    {
        use zone_precompiles::inbox::slots as s;
        println!("inbox pdqh={} pdn={} wbb={} pteh={} petc={}", s::PROCESSED_DEPOSIT_QUEUE_HASH, s::PROCESSED_DEPOSIT_NUMBER, s::WITHDRAWAL_BOUNCE_BACKS, s::PROCESSED_TOKEN_ENABLEMENT_HASH, s::PROCESSED_ENABLED_TOKEN_COUNT);
    }
    {
        use tempo_precompiles::zone_factory::portal::slots as s;
        println!("portal cdqh={} keys={} cfg={} enabled={} role={} acc={}@{} gw={}@{} maxrate={} pause={}@{} teh={}",
            s::CURRENT_DEPOSIT_QUEUE_HASH, s::ENCRYPTION_KEYS, s::TOKEN_CONFIGS, s::ENABLED_TOKENS, s::ROLE, s::IS_ACCESS_ENFORCED, s::IS_ACCESS_ENFORCED_OFFSET,
            s::IS_GATEWAY_ENFORCED, s::IS_GATEWAY_ENFORCED_OFFSET, s::MAX_TEMPO_GAS_RATE, s::PAUSE_EXPIRY, s::PAUSE_EXPIRY_OFFSET, s::TOKEN_ENABLEMENT_HASH);
    }

    // ---- scenario ----
    let spec = match std::env::args().nth(1).as_deref() {
        Some("G") => TempoHardfork::Genesis, Some("T0") => TempoHardfork::T0, Some("T1") => TempoHardfork::T1, Some("T1A") => TempoHardfork::T1A,
        Some("T1B") => TempoHardfork::T1B, Some("T1C") => TempoHardfork::T1C, Some("T2") => TempoHardfork::T2, Some("T3") => TempoHardfork::T3,
        Some("T4") => TempoHardfork::T4, Some("T5") => TempoHardfork::T5, Some("T6") => TempoHardfork::T6, Some("T7") => TempoHardfork::T7,
        Some("T8") => TempoHardfork::T8, Some("T9") => TempoHardfork::T9, Some("T10") => TempoHardfork::T10, Some("T11") => TempoHardfork::T11,
        Some("T12") => TempoHardfork::T12, _ => TempoHardfork::T13 };
    let mut ctx: Ctx = Context::new(InMemoryDB::default(), spec);
    ctx.cfg.gas_params = tempo_revm::gas_params::tempo_gas_params(spec);
    let tok = address!("0x20c0000000000000000000000000000000000001");
    let pusd = address!("0x20c0000000000000000000000000000000000000");
    let inbox = address!("0x1c00000000000000000000000000000000000001");
    let outbox = address!("0x1c00000000000000000000000000000000000002");
    let user = Address::repeat_byte(0x11);
    let other = Address::repeat_byte(0x22);

    {
        let mut p = prov(&mut ctx, u64::MAX);
        let r = StorageCtx::enter(&mut p, || {
            let mut t = TIP20Token::from_address(tok)?;
            t.initialize(inbox, "Zone USD", "ZUSD", "USD", pusd, inbox)?;
            t.grant_role_internal(inbox, ISSUER_ROLE)?;
            t.grant_role_internal(outbox, ISSUER_ROLE)
        });
        println!("init {:?} gas={} refund={}", r.is_ok(), p.gas_used(), p.gas_refunded());
    }
    {
        let mut p = prov(&mut ctx, 1_000_000);
        let r = StorageCtx::enter(&mut p, || {
            TIP20Token::from_address(tok)?.mint(inbox, ITIP20::mintCall { to: user, amount: U256::from(1000u64) })
        });
        println!("mint {:?} gas={} refund={}", r.is_ok(), p.gas_used(), p.gas_refunded());
    }
    {
        let mut p = prov(&mut ctx, 1_000_000);
        let r = StorageCtx::enter(&mut p, || {
            let mut t = TIP20Token::from_address(tok)?;
            t.approve(user, ITIP20::approveCall { spender: outbox, amount: U256::from(500u64) })?;
            t.transfer_from(outbox, ITIP20::transferFromCall { from: user, to: outbox, amount: U256::from(300u64) })?;
            t.burn(outbox, ITIP20::burnCall { amount: U256::from(300u64) })
        });
        println!("xfer_burn {:?} gas={} refund={}", r.err(), p.gas_used(), p.gas_refunded());
    }
    let env = ZonePrecompileEnv::new(&ctx.cfg.clone(), StorageActions::disabled(), Rc::new(RefCell::new(NonCreditableSlots::empty())));
    let pc = zone_precompiles::create_tip20_precompile(tok, &env);
    let calls: Vec<(&str, Address, Vec<u8>, bool)> = vec![
        ("balanceOf_self", user, hex::decode("70a08231000000000000000000000000".to_string() + "1111111111111111111111111111111111111111").unwrap(), true),
        ("balanceOf_other", other, hex::decode("70a08231000000000000000000000000".to_string() + "1111111111111111111111111111111111111111").unwrap(), true),
        ("name", other, hex::decode("06fdde03").unwrap(), true),
        ("symbol", other, hex::decode("95d89b41").unwrap(), true),
        ("decimals", other, hex::decode("313ce567").unwrap(), true),
        ("totalSupply", other, hex::decode("18160ddd").unwrap(), true),
        ("transferPolicyId", other, hex::decode("9c4bad29").unwrap(), true),
        ("nextQuote", other, hex::decode("7d0819b7").unwrap(), true),
        ("approve", user, hex::decode("095ea7b3000000000000000000000000".to_string() + "2222222222222222222222222222222222222222" + "00000000000000000000000000000000000000000000000000000000000003e8").unwrap(), true),
        ("allowance", other, hex::decode("dd62ed3e000000000000000000000000".to_string() + "1111111111111111111111111111111111111111" + "000000000000000000000000" + "2222222222222222222222222222222222222222").unwrap(), true),
        ("transfer", user, hex::decode("a9059cbb000000000000000000000000".to_string() + "2222222222222222222222222222222222222222" + "0000000000000000000000000000000000000000000000000000000000000001").unwrap(), true),
        ("mint", user, hex::decode("40c10f19000000000000000000000000".to_string() + "2222222222222222222222222222222222222222" + "0000000000000000000000000000000000000000000000000000000000000001").unwrap(), true),
        ("unknown", user, hex::decode("deadbeef").unwrap(), true),
        ("short", user, hex::decode("dead").unwrap(), true),
        ("hasRole", user, hex::decode("ac4ab3fb0000000000000000000000001c00000000000000000000000000000000000001114e74f6ea3bd819998f78687bfcb11b140da08e9b7d222fa9c1f1ba1f2aa122").unwrap(), true),
        ("delegate", user, hex::decode("18160ddd").unwrap(), false),
        ("dirty_addr", user, hex::decode("70a08231ff0000000000000000000000".to_string() + "1111111111111111111111111111111111111111").unwrap(), true),
        ("lowgas_name", other, hex::decode("06fdde03").unwrap(), true),
    ];
    for (name, caller, data, direct) in calls {
        let gas = if name == "lowgas_name" { 2200 } else { 1_000_000 };
        let bytecode_address = if direct { tok } else { Address::repeat_byte(0x77) };
        let res = pc.call(PrecompileInput { data: &data, gas, reservoir: 0, caller, value: U256::ZERO, target_address: tok, is_static: false, bytecode_address, internals: EvmInternals::from_context(&mut ctx) });
        match res {
            Ok(o) => {
                let st = if o.is_success() { "ok" } else if o.is_revert() { "revert" } else { "halt" };
                let gu = if o.is_halt() { 0 } else { o.gas_used };
                println!("call {} {} gas={} refund={} out={}", name, st, gu, if o.is_success() { o.gas_refunded } else { 0 }, hex::encode(&o.bytes));
            }
            Err(e) => println!("call {} fatal {:?}", name, e),
        }
    }
    let _ = Bytes::new();
}

