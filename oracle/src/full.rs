//! The full-surface oracle: examples/tip20.tl (all 19 operations) through
//! three implementations, compared after every step:
//!
//! - **interp**: tl-ledger's interpreter (tempolang::interp), the executable spec;
//! - **native**: tl's own x86-64 code for the same program (tempolang::exec);
//! - **reference**: Tempo's Rust TIP-20 precompile with a real TIP-403
//!   registry (tempo-precompiles, pinned in Cargo.toml).
//!
//! tip20.tl reads the world it does not own through extern maps: TIP-403
//! verdicts (may_send, may_receive, may_mint_to), policy_exists, the
//! recipient predicate and the protected custody set. Before every step the
//! oracle fills them from the reference itself: the verdicts are
//! TIP403Registry::is_authorized_as under the token's effective policy, so they
//! follow whitelist and blacklist edits, new and compound policies, policy
//! changes and the registry's always-authorized addresses; policy_exists is the
//! registry's own answer. Recipient::validate and check_burn_address are
//! pub(crate) in the reference, so those two predicates are rebuilt from the
//! public constants they read (zero, the TIP-20 prefix; PROTECTED, the token's
//! own address from T5, the zone portal prefix from T12).
//!
//! Between token operations the harness also edits the registry as a policy
//! admin would (environment steps: create simple and compound policies, add
//! and remove whitelist and blacklist members), which tl only sees through its
//! externs.
//!
//! Compared after every step, over every cell of tip20.tl's own state for the
//! key universe (every address, role id and policy id the generator can
//! produce): success or revert, the revert reason, each cell, and the
//! invariants on all three sides.

use alloy_primitives::{Address, B256, U256};
use tempo_chainspec::hardfork::TempoHardfork;
use tempo_precompiles::{
    PATH_USD_ADDRESS, RECEIVE_POLICY_GUARD_ADDRESS, TIP_FEE_MANAGER_ADDRESS,
    error::TempoPrecompileError,
    storage::{ContractStorage, StorageCtx, hashmap::HashMapStorageProvider},
    test_util::TIP20Setup,
    tip20::{IRolesAuth, ITIP20, PROTECTED, TIP20Token, is_tip20_prefix},
    tip403_registry::{AuthRole, ITIP403Registry, TIP403Registry},
};
use tempo_primitives::TempoAddressExt;
use tempolang::{
    ast::{Program, StateKind, Ty},
    exec::{Native, PoolCells},
    interp::{Interp, Key, Outcome},
    num::U256 as TlU256,
};

use crate::{Rng, addr_to_tl, from_tl, to_tl};

pub const TIP20_FULL: &str = include_str!("../../examples/tip20.tl");

/// Role ids in the order the generator indexes them; 0 is DEFAULT_ADMIN_ROLE.
pub const ROLE_NAMES: [&str; 7] = [
    "DEFAULT_ADMIN_ROLE",
    "PAUSE_ROLE",
    "UNPAUSE_ROLE",
    "ISSUER_ROLE",
    "BURN_BLOCKED_ROLE",
    "BURN_AT_ROLE",
    "UNGRANTABLE_ROLE",
];

pub fn role_ids() -> Vec<B256> {
    vec![
        B256::ZERO,
        TIP20Token::pause_role(),
        TIP20Token::unpause_role(),
        TIP20Token::issuer_role(),
        TIP20Token::burn_blocked_role(),
        TIP20Token::burn_at_role(),
        B256::repeat_byte(0xff),
    ]
}

/// Policy ids the generator draws: the built-ins 0 and 1, the ids the harness
/// can create (2..=9), and 10..=11, which never exist.
pub const POLICY_IDS: u64 = 12;
/// The harness stops creating policies once the counter reaches this.
const MAX_CREATED: u64 = 10;

/// Everything a run draws keys from.
pub struct Universe {
    /// Actors first (actor 0 is the token admin), then the out-of-model probes.
    pub addrs: Vec<Address>,
    pub n_actors: usize,
    pub roles: Vec<B256>,
    pub policies: Vec<u64>,
    /// The token (an address with the TIP-20 prefix, protected from T5).
    pub token: Address,
    /// Admin of every policy the harness creates.
    pub policy_admin: Address,
}

pub fn b256_to_tl(b: B256) -> TlU256 {
    to_tl(U256::from_be_bytes(b.0))
}

pub fn tl_to_addr(v: TlU256) -> Address {
    Address::from_slice(&from_tl(v).to_be_bytes::<32>()[12..])
}

pub fn tl_to_b256(v: TlU256) -> B256 {
    B256::from(from_tl(v).to_be_bytes::<32>())
}

fn tl_bool(b: bool) -> TlU256 {
    TlU256::from_u64(b as u64)
}

impl Universe {
    /// Distinct key values, for the native store's pool.
    pub fn keys(&self) -> Vec<TlU256> {
        let mut out: Vec<TlU256> = Vec::new();
        let mut add = |v: TlU256| {
            if !out.contains(&v) {
                out.push(v);
            }
        };
        add(TlU256::ZERO);
        for a in &self.addrs {
            add(addr_to_tl(*a));
        }
        for r in &self.roles {
            add(b256_to_tl(*r));
        }
        for p in &self.policies {
            add(TlU256::from_u64(*p));
        }
        out
    }

    /// The key values of one key type.
    pub fn domain(&self, ty: Ty) -> Vec<TlU256> {
        match ty {
            Ty::Address => self.addrs.iter().map(|a| addr_to_tl(*a)).collect(),
            Ty::Bytes32 => self.roles.iter().map(|r| b256_to_tl(*r)).collect(),
            Ty::U64 => self.policies.iter().map(|p| TlU256::from_u64(*p)).collect(),
            Ty::U256 => vec![TlU256::ZERO],
        }
    }

    pub fn label(&self, ty: Ty, v: TlU256) -> String {
        match ty {
            Ty::Address => {
                let a = tl_to_addr(v);
                match self.addrs.iter().position(|x| *x == a) {
                    Some(i) if i < self.n_actors => format!("actor{i}"),
                    _ => format!("{a}"),
                }
            }
            Ty::Bytes32 => match self.roles.iter().position(|r| b256_to_tl(*r) == v) {
                Some(i) => ROLE_NAMES[i].to_string(),
                None => format!("{:?}", tl_to_b256(v)),
            },
            _ => format!("{}", from_tl(v)),
        }
    }
}

/// Out-of-model addresses: zero, pathUSD (TIP-20 prefix), the fee manager
/// (protected), the receive-policy guard (protected and, from T6, always
/// authorized by TIP-403), and a zone portal (protected from T12).
pub fn probes() -> Vec<Address> {
    let mut portal = [0u8; 20];
    portal[..12].copy_from_slice(&<Address as TempoAddressExt>::ZONE_PORTAL_PREFIX);
    portal[19] = 0x42;
    vec![Address::ZERO, PATH_USD_ADDRESS, TIP_FEE_MANAGER_ADDRESS, RECEIVE_POLICY_GUARD_ADDRESS, Address::from(portal)]
}

// ------------------------------------------------------------- one cell list

/// Every cell of a program's own (non-extern) state over the universe, in a
/// fixed order: (state, k0, k1).
pub fn cell_list(prog: &Program, u: &Universe) -> Vec<(u8, TlU256, TlU256)> {
    let mut out = Vec::new();
    for (i, s) in prog.states.iter().enumerate() {
        if s.ext {
            continue;
        }
        let d0 = if s.kind == StateKind::Scalar { vec![TlU256::ZERO] } else { u.domain(s.keys[0]) };
        let d1 = if s.kind == StateKind::Map2 { u.domain(s.keys[1]) } else { vec![TlU256::ZERO] };
        for k0 in &d0 {
            for k1 in &d1 {
                out.push((i as u8, *k0, *k1));
            }
        }
    }
    out
}

pub fn cell_name(prog: &Program, u: &Universe, c: (u8, TlU256, TlU256)) -> String {
    let s = &prog.states[c.0 as usize];
    match s.kind {
        StateKind::Scalar => s.name.clone(),
        StateKind::Map1 => format!("{}[{}]", s.name, u.label(s.keys[0], c.1)),
        StateKind::Map2 => format!("{}[{}][{}]", s.name, u.label(s.keys[0], c.1), u.label(s.keys[1], c.2)),
    }
}

// --------------------------------------------------------------- the calls

/// One step: a tl operation (compared on all three sides) or an environment
/// step on the reference's TIP-403 registry (seen by tl only through externs).
#[derive(Clone, Debug)]
pub enum Step {
    Op { op: usize, args: Vec<TlU256> },
    Env(Env),
}

#[derive(Clone, Copy, Debug)]
pub enum Env {
    CreatePolicy { whitelist: bool },
    CreateCompound { sender: u64, recipient: u64, mint: u64 },
    Modify { policy: u64, account: usize, set: bool },
}

/// Ok, or the revert reason's name.
pub type Res = Result<(), String>;

/// The reference's revert reason as a name comparable with tl's error names.
/// A checked-arithmetic Panic(0x11) is tl's UnderOverflow.
pub fn reason(err: &TempoPrecompileError) -> String {
    fn variant(d: String) -> String {
        let end = d.find(['(', ' ', '{']).unwrap_or(d.len());
        d[..end].to_string()
    }
    match err {
        TempoPrecompileError::TIP20(e) => variant(format!("{e:?}")),
        TempoPrecompileError::RolesAuthError(e) => variant(format!("{e:?}")),
        TempoPrecompileError::Panic(k) => {
            let k = format!("{k:?}");
            if k == "UnderOverflow" { k } else { format!("Panic({k})") }
        }
        // Other precompiles' errors, such as ReceivePolicyGuardError(AddressReserved(..)):
        // the inner variant's name.
        other => {
            let d = format!("{other:?}");
            match d.find('(') {
                Some(i) => variant(d[i + 1..].to_string()),
                None => d,
            }
        }
    }
}

pub struct Reference {
    pub storage: HashMapStorageProvider,
    pub token: Address,
    pub fork: TempoHardfork,
    /// (policy id, is whitelist) of every simple policy the harness created.
    pub simple: Vec<(u64, bool)>,
}

impl Reference {
    /// A token created through the factory, admin = actor 0, with the other
    /// roles spread over actors 0..3, then two simple policies and a compound
    /// one in the registry.
    pub fn new(fork: TempoHardfork, actors: &[Address], policy_admin: Address) -> Self {
        let admin = actors[0];
        let at = |i: usize| actors[i % actors.len()];
        let mut storage = HashMapStorageProvider::new_with_spec(1, fork);
        let token = StorageCtx::enter(&mut storage, || {
            TIP20Setup::create("Oracle", "ORC", admin)
                .with_salt(B256::repeat_byte(0x5b))
                .with_issuer(admin)
                .with_issuer(at(1))
                .with_role(at(1), TIP20Token::pause_role())
                .with_role(at(2), TIP20Token::unpause_role())
                .with_role(at(2), TIP20Token::burn_blocked_role())
                .with_role(at(3), TIP20Token::burn_at_role())
                .apply()
                .map(|t| t.address())
        })
        .expect("reference token setup");
        let mut r = Reference { storage, token, fork, simple: Vec::new() };
        r.env(Env::CreatePolicy { whitelist: true }, actors, policy_admin).expect("whitelist policy");
        r.env(Env::CreatePolicy { whitelist: false }, actors, policy_admin).expect("blacklist policy");
        r.env(Env::CreateCompound { sender: 3, recipient: 2, mint: 2 }, actors, policy_admin).expect("compound policy");
        r.storage.events.clear();
        r
    }

    /// An environment step, as the policy admin. Failures (a compound policy
    /// over a compound one, a full counter) leave no write and are ignored.
    pub fn env(&mut self, e: Env, accounts: &[Address], policy_admin: Address) -> Res {
        self.storage.events.clear();
        let simple = &mut self.simple;
        StorageCtx::enter(&mut self.storage, || {
            let guard = StorageCtx.checkpoint();
            let mut reg = TIP403Registry::new();
            let r = match e {
                Env::CreatePolicy { whitelist } => {
                    let policy_type = if whitelist {
                        ITIP403Registry::PolicyType::WHITELIST
                    } else {
                        ITIP403Registry::PolicyType::BLACKLIST
                    };
                    reg.create_policy(
                        policy_admin,
                        ITIP403Registry::createPolicyCall { admin: policy_admin, policyType: policy_type },
                    )
                    .map(|id| simple.push((id, whitelist)))
                }
                Env::CreateCompound { sender, recipient, mint } => reg
                    .create_compound_policy(
                        policy_admin,
                        ITIP403Registry::createCompoundPolicyCall {
                            senderPolicyId: sender,
                            recipientPolicyId: recipient,
                            mintRecipientPolicyId: mint,
                        },
                    )
                    .map(|_| ()),
                Env::Modify { policy, account, set } => {
                    let whitelist = simple.iter().find(|p| p.0 == policy).map(|p| p.1).unwrap_or(true);
                    let account = accounts[account];
                    if whitelist {
                        reg.modify_policy_whitelist(
                            policy_admin,
                            ITIP403Registry::modifyPolicyWhitelistCall { policyId: policy, account, allowed: set },
                        )
                    } else {
                        reg.modify_policy_blacklist(
                            policy_admin,
                            ITIP403Registry::modifyPolicyBlacklistCall { policyId: policy, account, restricted: set },
                        )
                    }
                }
            };
            match r {
                Ok(()) => {
                    guard.commit();
                    Ok(())
                }
                Err(e) => Err(reason(&e)),
            }
        })
    }

    pub fn policy_counter(&mut self) -> u64 {
        StorageCtx::enter(&mut self.storage, || TIP403Registry::new().policy_id_counter().expect("counter"))
    }

    /// A tl operation by name, through the reference's public entry point
    /// (the one tip20/dispatch.rs calls for that selector).
    pub fn op(&mut self, name: &str, a: &[TlU256]) -> Res {
        let token = self.token;
        self.storage.events.clear();
        let ad = |i: usize| tl_to_addr(a[i]);
        let am = |i: usize| from_tl(a[i]);
        let b = |i: usize| tl_to_b256(a[i]);
        StorageCtx::enter(&mut self.storage, || {
            let guard = StorageCtx.checkpoint();
            let mut t = TIP20Token::from_address(token).expect("token");
            let r = match name {
                "transfer" => t.transfer(ad(0), ITIP20::transferCall { to: ad(1), amount: am(2) }).map(|_| ()),
                "transfer_with_memo" => {
                    t.transfer_with_memo(ad(0), ITIP20::transferWithMemoCall { to: ad(1), amount: am(2), memo: b(3) })
                }
                "transfer_from" => t
                    .transfer_from(ad(0), ITIP20::transferFromCall { from: ad(1), to: ad(2), amount: am(3) })
                    .map(|_| ()),
                "transfer_from_with_memo" => t
                    .transfer_from_with_memo(
                        ad(0),
                        ITIP20::transferFromWithMemoCall { from: ad(1), to: ad(2), amount: am(3), memo: b(4) },
                    )
                    .map(|_| ()),
                "approve" => t.approve(ad(0), ITIP20::approveCall { spender: ad(1), amount: am(2) }).map(|_| ()),
                "mint" => t.mint(ad(0), ITIP20::mintCall { to: ad(1), amount: am(2) }),
                "mint_with_memo" => {
                    t.mint_with_memo(ad(0), ITIP20::mintWithMemoCall { to: ad(1), amount: am(2), memo: b(3) })
                }
                "burn" => t.burn(ad(0), ITIP20::burnCall { amount: am(1) }),
                "burn_with_memo" => t.burn_with_memo(ad(0), ITIP20::burnWithMemoCall { amount: am(1), memo: b(2) }),
                // tip20/dispatch.rs: burnBlocked => burn_blocked(sender, from, amount, true)
                "burn_blocked" => t.burn_blocked(ad(0), ad(1), am(2), true),
                "burn_at" => t.burn_at(ad(0), ITIP20::burnAtCall { from: ad(1), amount: am(2) }),
                "set_supply_cap" => t.set_supply_cap(ad(0), ITIP20::setSupplyCapCall { newSupplyCap: am(1) }),
                "pause" => t.pause(ad(0), ITIP20::pauseCall {}),
                "unpause" => t.unpause(ad(0), ITIP20::unpauseCall {}),
                "change_transfer_policy_id" => t.change_transfer_policy_id(
                    ad(0),
                    ITIP20::changeTransferPolicyIdCall { newPolicyId: am(1).to::<u64>() },
                ),
                "grant_role" => t.grant_role(ad(0), IRolesAuth::grantRoleCall { role: b(1), account: ad(2) }),
                "revoke_role" => t.revoke_role(ad(0), IRolesAuth::revokeRoleCall { role: b(1), account: ad(2) }),
                "renounce_role" => t.renounce_role(ad(0), IRolesAuth::renounceRoleCall { role: b(1) }),
                "set_role_admin" => {
                    t.set_role_admin(ad(0), IRolesAuth::setRoleAdminCall { role: b(1), adminRole: b(2) })
                }
                other => panic!("no reference entry point for tl op {other}"),
            };
            match r {
                Ok(()) => {
                    guard.commit();
                    Ok(())
                }
                Err(e) => Err(reason(&e)),
            }
        })
    }

    /// Re-grant DEFAULT_ADMIN_ROLE to the admin (a harness step, so long runs
    /// do not end with nobody able to grant): written straight to storage.
    pub fn regrant_admin(&mut self, admin: Address) {
        let token = self.token;
        StorageCtx::enter(&mut self.storage, || {
            let mut t = TIP20Token::from_address(token).expect("token");
            t.grant_role_internal(admin, B256::ZERO).expect("grant");
        });
    }

    /// One cell of tip20.tl's state, read through the reference's getters.
    fn cell(t: &TIP20Token, name: &str, k0: TlU256, k1: TlU256) -> TlU256 {
        match name {
            "balance" => to_tl(t.balance_of(ITIP20::balanceOfCall { account: tl_to_addr(k0) }).expect("balanceOf")),
            "allowance" => to_tl(
                t.allowance(ITIP20::allowanceCall { owner: tl_to_addr(k0), spender: tl_to_addr(k1) })
                    .expect("allowance"),
            ),
            "total_supply" => to_tl(t.total_supply().expect("totalSupply")),
            "supply_cap" => to_tl(t.supply_cap().expect("supplyCap")),
            "paused" => tl_bool(t.paused().expect("paused")),
            "transfer_policy_id" => TlU256::from_u64(t.transfer_policy_id().expect("transferPolicyId")),
            "roles" => tl_bool(
                t.has_role(IRolesAuth::hasRoleCall { account: tl_to_addr(k0), role: tl_to_b256(k1) }).expect("hasRole"),
            ),
            "role_admins" => {
                b256_to_tl(t.get_role_admin(IRolesAuth::getRoleAdminCall { role: tl_to_b256(k0) }).expect("roleAdmin"))
            }
            "permit_nonces" => to_tl(t.nonces(ITIP20::noncesCall { owner: tl_to_addr(k0) }).expect("nonces")),
            "logo_uri" => uri_id(&t.logo_uri().expect("logoURI")),
            "next_quote_token" => addr_to_tl(t.next_quote_token().expect("nextQuoteToken")),
            "quote_token" => addr_to_tl(t.quote_token().expect("quoteToken")),
            "reward_balance" => to_tl(t.get_user_reward_info(tl_to_addr(k0)).expect("rewardInfo").reward_balance),
            other => panic!("no reference reader for tl state {other}"),
        }
    }

    pub fn snapshot(&mut self, prog: &Program, cells: &[(u8, TlU256, TlU256)]) -> Vec<TlU256> {
        let token = self.token;
        StorageCtx::enter(&mut self.storage, || {
            let t = TIP20Token::from_address(token).expect("token");
            cells.iter().map(|c| Self::cell(&t, &prog.states[c.0 as usize].name, c.1, c.2)).collect()
        })
    }

    /// The extern cells of tip20.tl as the reference stands now:
    /// (state, k0, value) for every key of the universe.
    pub fn externs(&mut self, prog: &Program, u: &Universe) -> Vec<(u8, TlU256, TlU256)> {
        let (token, fork) = (self.token, self.fork);
        StorageCtx::enter(&mut self.storage, || {
            let t = TIP20Token::from_address(token).expect("token");
            let policy = t.transfer_policy_id().expect("transferPolicyId");
            let reg = TIP403Registry::new();
            let auth = |a: Address, role: AuthRole| reg.is_authorized_as(policy, a, role).unwrap_or(false);
            let mut out = Vec::new();
            for (i, s) in prog.states.iter().enumerate() {
                if !s.ext {
                    continue;
                }
                for k in u.domain(s.keys[0]) {
                    let a = tl_to_addr(k);
                    let v = match s.name.as_str() {
                        "may_send" => auth(a, AuthRole::sender()),
                        "may_receive" => auth(a, AuthRole::recipient()),
                        "may_mint_to" => auth(a, AuthRole::mint_recipient()),
                        // Recipient::validate (tip20/mod.rs, pub(crate)).
                        "invalid_recipient" => a.is_zero() || is_tip20_prefix(a),
                        // check_burn_address (tip20/mod.rs, private).
                        "protected" => {
                            PROTECTED.iter().any(|(hf, list)| fork >= *hf && list.contains(&a))
                                || (fork.is_t5() && a == token)
                                || (fork.is_t12()
                                    && a.as_slice().starts_with(&<Address as TempoAddressExt>::ZONE_PORTAL_PREFIX))
                        }
                        // validate_inbound_or_block (tip20/mod.rs, T6+): the
                        // receive-policy guard is no recipient.
                        "reserved_recipient" => fork.is_t6() && a == RECEIVE_POLICY_GUARD_ADDRESS,
                        "policy_exists" => reg
                            .policy_exists(ITIP403Registry::policyExistsCall { policyId: from_tl(k).to::<u64>() })
                            .expect("policyExists"),
                        // Sources for the ops the generator does not draw yet
                        // (permit, logo URI, quote tokens): constant answers.
                        "block_timestamp"
                        | "permit_signature_ok"
                        | "root_key_retired"
                        | "logo_uri_too_long"
                        | "logo_uri_invalid"
                        | "valid_quote_token"
                        | "quote_update_cycles" => false,
                        other => panic!("no reference source for extern {other}"),
                    };
                    out.push((i as u8, k, tl_bool(v)));
                }
            }
            out
        })
    }
}

// ------------------------------------------------------------ the tl sides

pub struct TlSides<'p> {
    pub prog: &'p Program,
    pub interp: Interp<'p>,
    pub native: Native,
    pub store: PoolCells,
}

impl<'p> TlSides<'p> {
    pub fn new(prog: &'p Program, u: &Universe) -> Self {
        let native = Native::new(prog).expect("tip20.tl compiles to x86-64");
        TlSides { prog, interp: Interp::new(prog), native, store: PoolCells::new(prog, &u.keys()) }
    }

    fn put(&mut self, state: u8, k0: TlU256, k1: TlU256, v: TlU256) {
        self.interp.state.put(Key { state, k0, k1 }, v);
        let (a, b) = (self.store.index(&k0), self.store.index(&k1));
        self.store.set(state, a, b, v);
    }

    pub fn set_externs(&mut self, ext: &[(u8, TlU256, TlU256)]) {
        for &(s, k, v) in ext {
            self.put(s, k, TlU256::ZERO, v);
        }
    }

    /// Overwrite every compared cell on both tl sides.
    pub fn load(&mut self, cells: &[(u8, TlU256, TlU256)], values: &[TlU256]) {
        for (c, v) in cells.iter().zip(values) {
            self.put(c.0, c.1, c.2, *v);
        }
    }

    pub fn interp_call(&mut self, op: usize, args: &[TlU256]) -> Res {
        match self.interp.call(op, args) {
            Outcome::Ok => Ok(()),
            Outcome::Revert(e) => Err(e.to_string()),
            Outcome::Fault(f) => Err(format!("Fault({f})")),
        }
    }

    pub fn native_call(&mut self, op: usize, args: &[TlU256]) -> Res {
        match self.native.run(op, args, &mut self.store) {
            0 => Ok(()),
            k => Err(self.native.error_name(k).unwrap_or("?").to_string()),
        }
    }

    pub fn interp_cells(&self, cells: &[(u8, TlU256, TlU256)]) -> Vec<TlU256> {
        cells.iter().map(|c| self.interp.state.get(&Key { state: c.0, k0: c.1, k1: c.2 })).collect()
    }

    pub fn native_cells(&self, cells: &[(u8, TlU256, TlU256)]) -> Vec<TlU256> {
        cells.iter().map(|c| self.store.get(c.0, self.store.index(&c.1), self.store.index(&c.2))).collect()
    }
}

// ------------------------------------------------------------- generator

fn amount(rng: &mut Rng, supply: U256, cap: U256, rel: &[U256]) -> U256 {
    let max128 = U256::from(u128::MAX);
    let room = cap.saturating_sub(supply);
    let pick = |rng: &mut Rng| rel[rng.below(rel.len() as u64) as usize];
    match rng.below(18) {
        0 => U256::ZERO,
        1 => U256::from(1),
        2 => U256::from(rng.below(1000)),
        3 | 4 => U256::from(rng.next_u64()),
        5 | 6 => pick(rng),
        7 => pick(rng).saturating_add(U256::from(1)),
        8 => pick(rng).saturating_sub(U256::from(1)),
        9 => U256::MAX,
        10 => U256::MAX - U256::from(1),
        11 => max128,
        12 => max128 + U256::from(1),
        13 => room,
        14 => room + U256::from(1),
        15 => U256::from_limbs([rng.next_u64(), rng.next_u64(), rng.next_u64(), rng.next_u64()]),
        16 => U256::from(rng.next_u64()) << 64 | U256::from(rng.next_u64()),
        _ => supply,
    }
}

/// Op weights by name; every op of tip20.tl must be listed.
const WEIGHTS: [(&str, u64); 19] = [
    ("transfer", 10),
    ("transfer_with_memo", 4),
    ("transfer_from", 8),
    ("transfer_from_with_memo", 4),
    ("approve", 7),
    ("mint", 9),
    ("mint_with_memo", 4),
    ("burn", 4),
    ("burn_with_memo", 2),
    ("burn_blocked", 4),
    ("burn_at", 4),
    ("set_supply_cap", 3),
    ("pause", 2),
    ("unpause", 3),
    ("change_transfer_policy_id", 4),
    ("grant_role", 6),
    ("revoke_role", 2),
    ("renounce_role", 1),
    ("set_role_admin", 1),
];

/// Whether the generator draws op name.
pub fn generated(name: &str) -> bool {
    WEIGHTS.iter().any(|w| w.0 == name)
}

/// Reads the generator needs from the current (reference) state.
pub struct View<'a> {
    pub prog: &'a Program,
    pub cells: &'a [(u8, TlU256, TlU256)],
    pub values: &'a [TlU256],
}

impl View<'_> {
    fn get(&self, name: &str, k0: TlU256, k1: TlU256) -> U256 {
        let s = self.prog.state(name).expect("state") as u8;
        self.cells.iter().position(|c| *c == (s, k0, k1)).map(|i| from_tl(self.values[i])).unwrap_or(U256::ZERO)
    }
}

pub fn gen_step(rng: &mut Rng, prog: &Program, u: &Universe, v: &View, counter: u64, simple: &[(u64, bool)]) -> Step {
    // Environment steps: one in eight.
    if rng.below(8) == 0 {
        let e = match rng.below(10) {
            0 if counter < MAX_CREATED => Env::CreatePolicy { whitelist: rng.below(2) == 0 },
            1 if counter < MAX_CREATED => {
                let mut p = || rng.below(counter.max(2));
                Env::CreateCompound { sender: p(), recipient: p(), mint: p() }
            }
            _ => {
                let (policy, _) = simple[rng.below(simple.len() as u64) as usize];
                Env::Modify { policy, account: rng.below(u.addrs.len() as u64) as usize, set: rng.below(3) != 0 }
            }
        };
        return Step::Env(e);
    }
    let total: u64 = WEIGHTS.iter().map(|w| w.1).sum();
    let mut x = rng.below(total);
    let mut name = WEIGHTS[0].0;
    for (n, w) in WEIGHTS {
        if x < w {
            name = n;
            break;
        }
        x -= w;
    }
    let op = prog.op(name).unwrap_or_else(|| panic!("tip20.tl has op {name}"));
    let params = &prog.ops[op].params;
    let n = u.n_actors as u64;
    let addr = |rng: &mut Rng| -> TlU256 {
        let i = if rng.below(8) == 0 { rng.below(u.addrs.len() as u64) } else { rng.below(n) };
        addr_to_tl(u.addrs[i as usize])
    };
    let mut args: Vec<TlU256> = Vec::with_capacity(params.len());
    for p in params {
        let a = match (p.name.as_str(), p.ty) {
            // msg.sender: the admin a third of the time, so role-gated ops run.
            ("sender", _) => match rng.below(16) {
                0..=4 => addr_to_tl(u.addrs[0]),
                5 => addr_to_tl(u.addrs[rng.below(u.addrs.len() as u64) as usize]),
                _ => addr_to_tl(u.addrs[rng.below(n) as usize]),
            },
            (_, Ty::Address) => addr(rng),
            (_, Ty::Bytes32) => b256_to_tl(u.roles[rng.below(u.roles.len() as u64) as usize]),
            (_, Ty::U64) => TlU256::from_u64(u.policies[rng.below(u.policies.len() as u64) as usize]),
            ("memo", _) => to_tl(U256::from_limbs([rng.next_u64(), rng.next_u64(), rng.next_u64(), rng.next_u64()])),
            _ => TlU256::ZERO, // filled below
        };
        args.push(a);
    }
    let supply = v.get("total_supply", TlU256::ZERO, TlU256::ZERO);
    let cap = v.get("supply_cap", TlU256::ZERO, TlU256::ZERO);
    let bal = |k: TlU256| v.get("balance", k, TlU256::ZERO);
    let z = TlU256::ZERO;
    for (i, p) in params.iter().enumerate() {
        if p.ty != Ty::U256 || p.name == "memo" {
            continue;
        }
        let val = match (name, p.name.as_str()) {
            ("set_supply_cap", _) => match rng.below(6) {
                0 => supply,
                1 => supply.saturating_sub(U256::from(1)),
                2 => U256::from(u128::MAX),
                3 => U256::from(u128::MAX) + U256::from(1),
                4 => supply.saturating_add(U256::from(rng.next_u64())),
                _ => amount(rng, supply, cap, &[supply]),
            },
            ("mint" | "mint_with_memo", _) => match rng.below(3) {
                0 => U256::from(rng.next_u64()),
                _ => amount(rng, supply, cap, &[cap.saturating_sub(supply)]),
            },
            ("approve", _) => match rng.below(4) {
                0 => U256::MAX,
                _ => amount(rng, supply, cap, &[bal(args[0])]),
            },
            ("transfer_from" | "transfer_from_with_memo", _) => {
                let al = v.get("allowance", args[1], args[0]);
                amount(rng, supply, cap, &[al, bal(args[1])])
            }
            ("burn_blocked" | "burn_at", _) => amount(rng, supply, cap, &[bal(args[1])]),
            _ => amount(rng, supply, cap, &[bal(args[0])]),
        };
        args[i] = to_tl(val);
        let _ = z;
    }
    Step::Op { op, args }
}

// ------------------------------------------------------------------ runs

/// Which two implementations disagree.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Pair {
    /// tl's interpreter against the reference: a spec divergence.
    InterpRef,
    /// tl's native code against tl's interpreter: a backend bug.
    NativeInterp,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Kind {
    Outcome,
    Reason,
    State,
    Invariant,
}

#[derive(Clone, Debug)]
pub struct Divergence {
    pub pair: Pair,
    pub kind: Kind,
    pub seed: u64,
    pub fork: TempoHardfork,
    pub step: usize,
    pub op: String,
    pub left: String,
    pub right: String,
}

impl Divergence {
    pub fn class(&self) -> String {
        let name = self.op.split('(').next().unwrap_or("");
        match self.kind {
            Kind::Outcome | Kind::Reason => {
                format!("{:?} {:?} {}: {} / {}", self.pair, self.kind, name, self.left, self.right)
            }
            Kind::State | Kind::Invariant => format!("{:?} {:?} {}", self.pair, self.kind, name),
        }
    }
}

#[derive(Clone, Debug, Default)]
pub struct Report {
    /// tl operations run (environment steps not counted).
    pub ops: u64,
    /// Operations where all three implementations agree in every respect.
    pub matched: u64,
    pub env_steps: u64,
    pub ok: u64,
    pub reverted: u64,
    pub per_op_ok: Vec<u64>,
    pub per_op_revert: Vec<u64>,
    /// Revert reasons seen on the reference, by op: (op, reason).
    pub reasons: Vec<(String, String)>,
    pub divergences: Vec<Divergence>,
}

impl Report {
    pub fn new(prog: &Program) -> Self {
        Report { per_op_ok: vec![0; prog.ops.len()], per_op_revert: vec![0; prog.ops.len()], ..Default::default() }
    }
}

fn show(r: &Res) -> String {
    match r {
        Ok(()) => "ok".into(),
        Err(e) => format!("revert {e}"),
    }
}

fn diff(prog: &Program, u: &Universe, cells: &[(u8, TlU256, TlU256)], a: &[TlU256], b: &[TlU256]) -> String {
    let mut out = Vec::new();
    for (i, c) in cells.iter().enumerate() {
        if a[i] != b[i] {
            out.push(format!("{} {}/{}", cell_name(prog, u, *c), from_tl(a[i]), from_tl(b[i])));
        }
    }
    out.join("; ")
}

fn describe(prog: &Program, u: &Universe, op: usize, args: &[TlU256]) -> String {
    let o = &prog.ops[op];
    let parts: Vec<String> = o
        .params
        .iter()
        .zip(args)
        .map(|(p, a)| match p.ty {
            Ty::U256 => format!("{}={}", p.name, from_tl(*a)),
            ty => format!("{}={}", p.name, u.label(ty, *a)),
        })
        .collect();
    format!("{}({})", o.name, parts.join(", "))
}

pub fn universe(fork: TempoHardfork, actors: usize) -> (Universe, Reference) {
    let mut addrs: Vec<Address> = (0..actors).map(|i| Address::repeat_byte(0x11 * (i as u8 + 1))).collect();
    let policy_admin = Address::repeat_byte(0xa0);
    let rf = Reference::new(fork, &addrs, policy_admin);
    let n_actors = addrs.len();
    addrs.extend(probes());
    addrs.push(rf.token);
    let u = Universe {
        addrs,
        n_actors,
        roles: role_ids(),
        policies: (0..POLICY_IDS).collect(),
        token: rf.token,
        policy_admin,
    };
    (u, rf)
}

/// Whether tl's revert reason names the reference's.
fn same_reason(tl: &str, rf: &str) -> bool {
    tl == rf
}

/// One seed: ops steps through all three implementations on fork.
pub fn run_seed(prog: &Program, fork: TempoHardfork, seed: u64, ops: usize, actors: usize, report: &mut Report) {
    let (u, mut rf) = universe(fork, actors);
    if let Some(c) = prog.consts.iter().find(|c| c.name == "TOKEN") {
        assert_eq!(c.value, addr_to_tl(u.token), "tip20.tl's TOKEN is the reference token (full::with_token)");
    }
    let cells = cell_list(prog, &u);
    let mut tl = TlSides::new(prog, &u);
    // Genesis: tl starts from the reference's state.
    let mut values = rf.snapshot(prog, &cells);
    tl.load(&cells, &values);
    let mut rng = Rng(seed);
    let admin = u.addrs[0];
    for step in 0..ops {
        if step % 512 == 511 {
            rf.regrant_admin(admin);
            values = rf.snapshot(prog, &cells);
            tl.load(&cells, &values);
        }
        let counter = rf.policy_counter();
        let s = gen_step(&mut rng, prog, &u, &View { prog, cells: &cells, values: &values }, counter, &rf.simple);
        let (op, args) = match s {
            Step::Env(e) => {
                let _ = rf.env(e, &u.addrs, u.policy_admin);
                report.env_steps += 1;
                let after = rf.snapshot(prog, &cells);
                if after != values {
                    report.divergences.push(Divergence {
                        pair: Pair::InterpRef,
                        kind: Kind::State,
                        seed,
                        fork,
                        step,
                        op: format!("env {e:?}"),
                        left: diff(prog, &u, &cells, &values, &after),
                        right: "a registry edit changed token state".into(),
                    });
                    tl.load(&cells, &after);
                    values = after;
                }
                continue;
            }
            Step::Op { op, args } => (op, args),
        };
        let ext = rf.externs(prog, &u);
        tl.set_externs(&ext);
        let ri = tl.interp_call(op, &args);
        let rn = tl.native_call(op, &args);
        let rr = rf.op(&prog.ops[op].name, &args);
        let si = tl.interp_cells(&cells);
        let sn = tl.native_cells(&cells);
        let sr = rf.snapshot(prog, &cells);
        report.ops += 1;
        let before = report.divergences.len();
        let desc = || describe(prog, &u, op, &args);
        let mut push = |pair, kind, left: String, right: String| {
            report.divergences.push(Divergence { pair, kind, seed, fork, step, op: desc(), left, right })
        };
        match (&ri, &rr) {
            (Ok(()), Ok(())) => {}
            (Err(a), Err(b)) if same_reason(a, b) => {}
            (Err(_), Err(_)) => push(Pair::InterpRef, Kind::Reason, show(&ri), show(&rr)),
            _ => push(Pair::InterpRef, Kind::Outcome, show(&ri), show(&rr)),
        }
        match (&rn, &ri) {
            (Ok(()), Ok(())) => {}
            (Err(a), Err(b)) if a == b => {}
            (Err(_), Err(_)) => push(Pair::NativeInterp, Kind::Reason, show(&rn), show(&ri)),
            _ => push(Pair::NativeInterp, Kind::Outcome, show(&rn), show(&ri)),
        }
        if si != sr {
            push(Pair::InterpRef, Kind::State, diff(prog, &u, &cells, &si, &sr), String::new());
        }
        if sn != si {
            push(Pair::NativeInterp, Kind::State, diff(prog, &u, &cells, &sn, &si), String::new());
        }
        if let Some(inv) = tempolang::interp::check_invariants(prog, &tl.interp.state) {
            push(Pair::InterpRef, Kind::Invariant, format!("interp: {inv}"), String::new());
        }
        if let Some(inv) = tempolang::interp::check_invariants(prog, &tl.store) {
            push(Pair::NativeInterp, Kind::Invariant, format!("native: {inv}"), String::new());
        }
        if let Some(inv) = ref_invariants(prog, &cells, &sr) {
            push(Pair::InterpRef, Kind::Invariant, String::new(), format!("reference: {inv}"));
        }
        if report.divergences.len() == before {
            report.matched += 1;
        } else if si != sr || sn != sr {
            // Resynchronize both tl sides to the reference, so a divergence
            // is counted once, at its cause.
            tl.load(&cells, &sr);
        }
        match &rr {
            Ok(()) => {
                report.ok += 1;
                report.per_op_ok[op] += 1;
            }
            Err(e) => {
                report.reverted += 1;
                report.per_op_revert[op] += 1;
                let key = (prog.ops[op].name.clone(), e.clone());
                if !report.reasons.contains(&key) {
                    report.reasons.push(key);
                }
            }
        }
        values = sr;
    }
}

/// TEMPO-TIP1/TIP2/TIP7 on the reference's cells: balances sum to
/// total_supply (every holder is in the universe), total_supply <=
/// supply_cap <= max_u128.
pub fn ref_invariants(prog: &Program, cells: &[(u8, TlU256, TlU256)], values: &[TlU256]) -> Option<String> {
    let st = |n: &str| prog.state(n).expect("state") as u8;
    let (bal, ts, cap) = (st("balance"), st("total_supply"), st("supply_cap"));
    let mut sum = U256::ZERO;
    let (mut supply, mut supply_cap) = (U256::ZERO, U256::ZERO);
    for (c, v) in cells.iter().zip(values) {
        let v = from_tl(*v);
        if c.0 == bal {
            sum = match sum.checked_add(v) {
                Some(s) => s,
                None => return Some("conserve (sum overflow)".into()),
            };
        } else if c.0 == ts {
            supply = v;
        } else if c.0 == cap {
            supply_cap = v;
        }
    }
    if sum != supply {
        return Some(format!("conserve: sum(balance)={sum} total_supply={supply}"));
    }
    if supply > supply_cap {
        return Some("supply_bound".into());
    }
    if supply_cap > U256::from(u128::MAX) {
        return Some("cap_bound".into());
    }
    None
}

/// Known divergence classes of tip20.tl against the reference: none. (The
/// receive-policy guard class, AddressReserved from T6, was fixed in
/// tip20.tl by lane tip20-3 at ab97728.)
pub fn known(_d: &Divergence) -> Option<&'static str> {
    None
}

/// Group divergences by class: (class, count, first example).
pub fn classes(divs: &[Divergence]) -> Vec<(String, usize, Divergence)> {
    let mut out: Vec<(String, usize, Divergence)> = Vec::new();
    for d in divs {
        let c = d.class();
        match out.iter_mut().find(|e| e.0 == c) {
            Some(e) => e.1 += 1,
            None => out.push((c, 1, d.clone())),
        }
    }
    out
}

/// A logo URI as tl's bytes32: 0 for the empty URI, else keccak256 of it.
pub fn uri_id(uri: &str) -> TlU256 {
    if uri.is_empty() { TlU256::ZERO } else { b256_to_tl(alloy_primitives::keccak256(uri.as_bytes())) }
}

/// tip20.tl's own address constant, as written in the program.
pub const TOKEN_CONST: &str = "const TOKEN: address = 0x20c0000000000000000000000000000000000001;";

/// A tip20.tl source with its TOKEN constant set to the reference token's
/// address (the factory token of Reference::new, the same on every fork).
pub fn with_token(src: &str) -> String {
    let (u, _) = universe(TempoHardfork::T15, 4);
    src.replace(TOKEN_CONST, &format!("const TOKEN: address = {};", u.token))
}

pub fn load_full() -> Program {
    crate::load_program_from(&with_token(TIP20_FULL))
}
