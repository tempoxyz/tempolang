//! Differential oracle: tl-ledger's interpreter running examples/tip20_core.tl
//! against Tempo's Rust TIP-20 precompile (tempoxyz/tempo, pinned in
//! Cargo.toml), op by op.
//!
//! The reference runs exactly as its own unit tests run it
//! (crates/precompiles/src/test_util.rs, tip20/mod.rs tests): a
//! HashMapStorageProvider entered with StorageCtx::enter, a token created
//! through the TIP20Factory by TIP20Setup, and the public entry points
//! (transfer, approve, transfer_from, mint, burn, set_supply_cap). Each call
//! runs under a storage checkpoint that is reverted on error, as the EVM call
//! frame of a precompile call would be.
//!
//! After every operation the oracle compares: success or revert, the revert
//! reason (tl error name vs the reference's TIP20Error variant), every
//! balance, every allowance, total_supply and supply_cap, plus the
//! conservation and cap invariants on both sides.

pub mod full;
pub mod proto;

use alloy_primitives::{Address, B256, U256};
use tempo_chainspec::hardfork::TempoHardfork;
use tempo_precompiles::{
    error::TempoPrecompileError,
    storage::{ContractStorage, StorageCtx, hashmap::HashMapStorageProvider},
    test_util::TIP20Setup,
    tip20::{ITIP20, TIP20Token},
};
use tempolang::{
    ast::Program,
    interp::{Interp, Key, Outcome},
    num::U256 as TlU256,
};

pub const TIP20_CORE: &str = include_str!("../../examples/tip20_core.tl");

/// One operation, with addresses as indices into the actor pool.
#[derive(Clone, Copy, Debug)]
pub enum Op {
    Transfer { from: usize, to: usize, amount: U256 },
    Approve { owner: usize, spender: usize, amount: U256 },
    TransferFrom { spender: usize, from: usize, to: usize, amount: U256 },
    Mint { to: usize, amount: U256 },
    Burn { from: usize, amount: U256 },
    SetSupplyCap { cap: U256 },
}

/// Ok, or the revert reason's name.
pub type Res = Result<(), String>;

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Snapshot {
    pub balances: Vec<U256>,
    /// allowances[owner * n + spender]
    pub allowances: Vec<U256>,
    pub total_supply: U256,
    pub supply_cap: U256,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Kind {
    /// One side succeeded and the other reverted.
    Outcome,
    /// Both reverted, with different reasons.
    Reason,
    /// A balance, allowance or scalar differs after the op.
    State,
    /// An invariant failed on one side.
    Invariant,
}

#[derive(Clone, Debug)]
pub struct Divergence {
    pub kind: Kind,
    pub seed: u64,
    pub fork: TempoHardfork,
    pub step: usize,
    pub op: Op,
    pub tl: String,
    pub reference: String,
}

#[derive(Clone, Debug, Default)]
pub struct Report {
    pub ops: u64,
    /// Ops with no divergence of any kind.
    pub matched: u64,
    pub ok: u64,
    pub reverted: u64,
    pub divergences: Vec<Divergence>,
}

// ---------------------------------------------------------------- tl side

pub fn load_program() -> Program {
    load_program_from(TIP20_CORE)
}

/// Parse and check a tl-ledger TIP-20 program (tip20_core.tl or a mutant).
pub fn load_program_from(src: &str) -> Program {
    let prog = tempolang::parse::parse(src).expect("program parses");
    let res = tempolang::check::check(&prog);
    assert!(res.ok(), "program passes the checker");
    prog
}

pub fn to_tl(v: U256) -> TlU256 {
    TlU256(*v.as_limbs())
}

pub fn from_tl(v: TlU256) -> U256 {
    U256::from_limbs(v.0)
}

pub fn addr_to_tl(a: Address) -> TlU256 {
    to_tl(U256::from_be_slice(a.as_slice()))
}

pub struct TlSide<'p> {
    pub interp: Interp<'p>,
    ops: [usize; 6],
    balance: u8,
    allowance: u8,
    total_supply: u8,
    supply_cap: u8,
    /// tip20_core.tl's extern invalid_recipient (Recipient::validate), if declared.
    invalid_recipient: Option<u8>,
}

impl<'p> TlSide<'p> {
    pub fn new(prog: &'p Program) -> Self {
        let op = |n: &str| prog.op(n).unwrap_or_else(|| panic!("tip20_core.tl has op {n}"));
        let st = |n: &str| prog.state(n).unwrap_or_else(|| panic!("tip20_core.tl has state {n}")) as u8;
        TlSide {
            interp: Interp::new(prog),
            ops: [op("transfer"), op("approve"), op("transfer_from"), op("mint"), op("burn"), op("set_supply_cap")],
            balance: st("balance"),
            allowance: st("allowance"),
            total_supply: st("total_supply"),
            supply_cap: st("supply_cap"),
            invalid_recipient: prog.state("invalid_recipient").map(|s| s as u8),
        }
    }

    pub fn apply(&mut self, pool: &[Address], op: Op) -> Res {
        if let Some(s) = self.invalid_recipient {
            // Recipient::validate (pub(crate) in the reference): zero or the TIP-20 prefix.
            for p in pool {
                let v = p.is_zero() || tempo_precompiles::tip20::is_tip20_prefix(*p);
                let k = Key { state: s, k0: addr_to_tl(*p), k1: TlU256::ZERO };
                self.interp.state.put(k, TlU256::from_u64(v as u64));
            }
        }
        let a = |i: usize| addr_to_tl(pool[i]);
        let (index, args) = match op {
            Op::Transfer { from, to, amount } => (0, vec![a(from), a(to), to_tl(amount)]),
            Op::Approve { owner, spender, amount } => (1, vec![a(owner), a(spender), to_tl(amount)]),
            Op::TransferFrom { spender, from, to, amount } => (2, vec![a(spender), a(from), a(to), to_tl(amount)]),
            Op::Mint { to, amount } => (3, vec![a(to), to_tl(amount)]),
            Op::Burn { from, amount } => (4, vec![a(from), to_tl(amount)]),
            Op::SetSupplyCap { cap } => (5, vec![to_tl(cap)]),
        };
        match self.interp.call(self.ops[index], &args) {
            Outcome::Ok => Ok(()),
            Outcome::Revert(e) => Err(e.to_string()),
            Outcome::Fault(f) => Err(format!("Fault({f})")),
        }
    }

    pub fn snapshot(&self, pool: &[Address]) -> Snapshot {
        let n = pool.len();
        let s = &self.interp.state;
        let mut balances = Vec::with_capacity(n);
        let mut allowances = Vec::with_capacity(n * n);
        for i in 0..n {
            let k = Key { state: self.balance, k0: addr_to_tl(pool[i]), k1: TlU256::ZERO };
            balances.push(from_tl(s.get(&k)));
            for j in 0..n {
                let k = Key { state: self.allowance, k0: addr_to_tl(pool[i]), k1: addr_to_tl(pool[j]) };
                allowances.push(from_tl(s.get(&k)));
            }
        }
        Snapshot {
            balances,
            allowances,
            total_supply: from_tl(s.get(&Key::scalar(self.total_supply))),
            supply_cap: from_tl(s.get(&Key::scalar(self.supply_cap))),
        }
    }

    /// Overwrite every compared cell with the snapshot's values (used after a
    /// divergence, so the next op starts from the reference's state).
    pub fn load(&mut self, pool: &[Address], snap: &Snapshot) {
        let n = pool.len();
        let s = &mut self.interp.state;
        for i in 0..n {
            let k = Key { state: self.balance, k0: addr_to_tl(pool[i]), k1: TlU256::ZERO };
            s.put(k, to_tl(snap.balances[i]));
            for j in 0..n {
                let k = Key { state: self.allowance, k0: addr_to_tl(pool[i]), k1: addr_to_tl(pool[j]) };
                s.put(k, to_tl(snap.allowances[i * n + j]));
            }
        }
        s.put(Key::scalar(self.total_supply), to_tl(snap.total_supply));
        s.put(Key::scalar(self.supply_cap), to_tl(snap.supply_cap));
    }

    /// The first invariant of tip20_core.tl that fails, if any.
    pub fn invariants(&self) -> Option<String> {
        tempolang::interp::check_invariants(self.interp.prog, &self.interp.state).map(|s| s.to_string())
    }
}

// --------------------------------------------------------- reference side

pub struct RefSide {
    pub storage: HashMapStorageProvider,
    pub token: Address,
    pub admin: Address,
}

/// The reference's revert reason as a name comparable with tl's error names.
pub fn reason(err: &TempoPrecompileError) -> String {
    match err {
        TempoPrecompileError::TIP20(e) => {
            let d = format!("{e:?}");
            let end = d.find(['(', ' ', '{']).unwrap_or(d.len());
            d[..end].to_string()
        }
        // A checked-arithmetic Panic(0x11) is tl's UnderOverflow.
        TempoPrecompileError::Panic(k) => {
            let k = format!("{k:?}");
            if k == "UnderOverflow" { k } else { format!("Panic({k})") }
        }
        other => format!("{other:?}"),
    }
}

impl RefSide {
    /// A fresh token, created through the factory as the reference's tests do,
    /// with ISSUER_ROLE for the admin and every actor (burn burns the caller's
    /// own balance and needs the role).
    pub fn new(fork: TempoHardfork, pool: &[Address]) -> Self {
        let admin = Address::repeat_byte(0xad);
        let mut storage = HashMapStorageProvider::new_with_spec(1, fork);
        let token = StorageCtx::enter(&mut storage, || {
            let mut setup =
                TIP20Setup::create("Oracle", "ORC", admin).with_salt(B256::repeat_byte(0x5a)).with_issuer(admin);
            for a in pool {
                setup = setup.with_issuer(*a);
            }
            setup.apply().map(|t| t.address())
        })
        .expect("reference token setup");
        RefSide { storage, token, admin }
    }

    pub fn apply(&mut self, pool: &[Address], op: Op) -> Res {
        let (token, admin) = (self.token, self.admin);
        // Events are not compared; the provider keeps them all and clones
        // them on every checkpoint, which makes long runs quadratic.
        self.storage.events.clear();
        StorageCtx::enter(&mut self.storage, || {
            let guard = StorageCtx.checkpoint();
            let mut t = TIP20Token::from_address(token).expect("token");
            let r = match op {
                Op::Transfer { from, to, amount } => {
                    t.transfer(pool[from], ITIP20::transferCall { to: pool[to], amount }).map(|_| ())
                }
                Op::Approve { owner, spender, amount } => {
                    t.approve(pool[owner], ITIP20::approveCall { spender: pool[spender], amount }).map(|_| ())
                }
                Op::TransferFrom { spender, from, to, amount } => t
                    .transfer_from(pool[spender], ITIP20::transferFromCall { from: pool[from], to: pool[to], amount })
                    .map(|_| ()),
                Op::Mint { to, amount } => t.mint(admin, ITIP20::mintCall { to: pool[to], amount }),
                Op::Burn { from, amount } => t.burn(pool[from], ITIP20::burnCall { amount }),
                Op::SetSupplyCap { cap } => t.set_supply_cap(admin, ITIP20::setSupplyCapCall { newSupplyCap: cap }),
            };
            match r {
                Ok(()) => {
                    guard.commit();
                    Ok(())
                }
                // Dropping the guard reverts every write of the failed call.
                Err(e) => Err(reason(&e)),
            }
        })
    }

    pub fn snapshot(&mut self, pool: &[Address]) -> Snapshot {
        let token = self.token;
        StorageCtx::enter(&mut self.storage, || {
            let t = TIP20Token::from_address(token).expect("token");
            let n = pool.len();
            let mut balances = Vec::with_capacity(n);
            let mut allowances = Vec::with_capacity(n * n);
            for i in 0..n {
                balances.push(t.balance_of(ITIP20::balanceOfCall { account: pool[i] }).expect("balanceOf"));
                for j in 0..n {
                    let call = ITIP20::allowanceCall { owner: pool[i], spender: pool[j] };
                    allowances.push(t.allowance(call).expect("allowance"));
                }
            }
            Snapshot {
                balances,
                allowances,
                total_supply: t.total_supply().expect("totalSupply"),
                supply_cap: t.supply_cap().expect("supplyCap"),
            }
        })
    }
}

/// TEMPO-TIP1/TIP2/TIP7 (tips/verify/test/invariants/TIP20.t.sol) on a
/// snapshot: balances of every holder sum to total_supply (only pool actors
/// ever hold), and total_supply <= supply_cap <= max_u128.
pub fn ref_invariants(s: &Snapshot) -> Option<String> {
    let mut sum = U256::ZERO;
    for b in &s.balances {
        sum = match sum.checked_add(*b) {
            Some(v) => v,
            None => return Some("conserve (sum overflow)".into()),
        };
    }
    if sum != s.total_supply {
        return Some(format!("conserve: sum(balance)={sum} total_supply={}", s.total_supply));
    }
    if s.total_supply > s.supply_cap {
        return Some("supply_bound".into());
    }
    if s.supply_cap > U256::from(u128::MAX) {
        return Some("cap_bound".into());
    }
    None
}

// ------------------------------------------------------------- generator

pub struct Rng(pub u64);

impl Rng {
    /// splitmix64
    pub fn next_u64(&mut self) -> u64 {
        self.0 = self.0.wrapping_add(0x9e37_79b9_7f4a_7c15);
        let mut z = self.0;
        z = (z ^ (z >> 30)).wrapping_mul(0xbf58_476d_1ce4_e5b9);
        z = (z ^ (z >> 27)).wrapping_mul(0x94d0_49bb_1331_11eb);
        z ^ (z >> 31)
    }

    pub fn below(&mut self, n: u64) -> u64 {
        self.next_u64() % n
    }
}

/// The actor pool: small, so aliasing (from == to, owner == spender, ...) is
/// frequent. Plain repeated-byte addresses: none is zero, has the TIP-20
/// prefix, is virtual (bytes 4..14 magic) or is a system precompile.
pub fn pool(n: usize) -> Vec<Address> {
    (0..n).map(|i| Address::repeat_byte(0x11 * (i as u8 + 1))).collect()
}

fn amount(rng: &mut Rng, s: &Snapshot, rel: &[U256]) -> U256 {
    let max128 = U256::from(u128::MAX);
    let room = s.supply_cap.saturating_sub(s.total_supply);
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
        _ => s.total_supply,
    }
}

pub fn gen_op(rng: &mut Rng, s: &Snapshot, n: usize) -> Op {
    let mut who = || rng.below(n as u64) as usize;
    let (a, b, c) = (who(), who(), who());
    let bal = |i: usize| s.balances[i];
    let allow = |o: usize, sp: usize| s.allowances[o * n + sp];
    match rng.below(20) {
        0..=4 => Op::Transfer { from: a, to: b, amount: amount(rng, s, &[bal(a)]) },
        5..=7 => {
            let amount = match rng.below(4) {
                0 => U256::MAX,
                _ => amount(rng, s, &[bal(a)]),
            };
            Op::Approve { owner: a, spender: b, amount }
        }
        8..=12 => Op::TransferFrom { spender: a, from: b, to: c, amount: amount(rng, s, &[allow(b, a), bal(b)]) },
        13..=15 => {
            let amount = match rng.below(3) {
                0 => U256::from(rng.next_u64()),
                _ => amount(rng, s, &[s.supply_cap.saturating_sub(s.total_supply)]),
            };
            Op::Mint { to: a, amount }
        }
        16..=18 => Op::Burn { from: a, amount: amount(rng, s, &[bal(a)]) },
        _ => {
            let cap = match rng.below(6) {
                0 => s.total_supply,
                1 => s.total_supply.saturating_sub(U256::from(1)),
                2 => U256::from(u128::MAX),
                3 => U256::from(u128::MAX) + U256::from(1),
                4 => s.total_supply.saturating_add(U256::from(rng.next_u64())),
                _ => amount(rng, s, &[s.total_supply]),
            };
            Op::SetSupplyCap { cap }
        }
    }
}

// ------------------------------------------------------------------ runs

fn show(r: &Res) -> String {
    match r {
        Ok(()) => "ok".into(),
        Err(e) => format!("revert {e}"),
    }
}

fn diff(a: &Snapshot, b: &Snapshot, pool: &[Address]) -> String {
    let n = pool.len();
    let mut out = Vec::new();
    for i in 0..n {
        if a.balances[i] != b.balances[i] {
            out.push(format!("balance[{}] tl={} ref={}", pool[i], a.balances[i], b.balances[i]));
        }
        for j in 0..n {
            let (x, y) = (a.allowances[i * n + j], b.allowances[i * n + j]);
            if x != y {
                out.push(format!("allowance[{}][{}] tl={x} ref={y}", pool[i], pool[j]));
            }
        }
    }
    if a.total_supply != b.total_supply {
        out.push(format!("total_supply tl={} ref={}", a.total_supply, b.total_supply));
    }
    if a.supply_cap != b.supply_cap {
        out.push(format!("supply_cap tl={} ref={}", a.supply_cap, b.supply_cap));
    }
    out.join("; ")
}

/// One seed: `ops` random operations through both sides on `fork`.
pub fn run_seed(prog: &Program, fork: TempoHardfork, seed: u64, ops: usize, actors: usize, report: &mut Report) {
    run_seed_with(prog, fork, seed, ops, &pool(actors), report)
}

/// Out-of-model actors for the recipient-validation probe: the zero address
/// and a TIP-20 token address (pathUSD), which the reference refuses as
/// recipients (Recipient::validate, tip20/mod.rs) and the base tip20_core
/// program (src-tl/oracle/testdata/tip20_core_base.tl) leaves out.
pub fn probe_pool(actors: usize) -> Vec<Address> {
    let mut p = pool(actors);
    p.push(Address::ZERO);
    p.push(tempo_precompiles::PATH_USD_ADDRESS);
    p
}

pub fn run_seed_with(
    prog: &Program,
    fork: TempoHardfork,
    seed: u64,
    ops: usize,
    pool: &[Address],
    report: &mut Report,
) {
    let actors = pool.len();
    let mut tl = TlSide::new(prog);
    let mut rf = RefSide::new(fork, pool);
    // Genesis: tl's state starts all-zero, the reference's token starts with
    // supply_cap = max_u128 (TIP20Token::initialize, tip20/mod.rs:1111). Bring
    // tl to the same start with its own set_supply_cap.
    let start = rf.snapshot(pool);
    tl.apply(pool, Op::SetSupplyCap { cap: start.supply_cap }).expect("tl genesis cap");
    assert_eq!(tl.snapshot(pool), start, "genesis states agree");

    let mut rng = Rng(seed);
    let mut snap = start;
    for step in 0..ops {
        let op = gen_op(&mut rng, &snap, actors);
        let rt = tl.apply(pool, op);
        let rr = rf.apply(pool, op);
        let st = tl.snapshot(pool);
        let sr = rf.snapshot(pool);
        report.ops += 1;
        let before = report.divergences.len();
        let mut push = |kind, tl: String, reference: String| {
            report.divergences.push(Divergence { kind, seed, fork, step, op, tl, reference })
        };
        match (&rt, &rr) {
            (Ok(()), Ok(())) => {}
            (Err(a), Err(b)) if a == b => {}
            (Err(_), Err(_)) => push(Kind::Reason, show(&rt), show(&rr)),
            _ => push(Kind::Outcome, show(&rt), show(&rr)),
        }
        if st != sr {
            push(Kind::State, diff(&st, &sr, pool), String::new());
        }
        if let Some(inv) = tl.invariants() {
            push(Kind::Invariant, inv, String::new());
        }
        if let Some(inv) = ref_invariants(&sr) {
            push(Kind::Invariant, String::new(), inv);
        }
        if report.divergences.len() == before {
            report.matched += 1;
        } else if st != sr {
            // Resynchronize tl to the reference so one divergence is counted
            // once, at its cause, and does not cascade into later ops.
            tl.load(pool, &sr);
        }
        if rr.is_ok() {
            report.ok += 1;
        } else {
            report.reverted += 1;
        }
        snap = sr;
    }
}

impl Op {
    pub fn name(&self) -> &'static str {
        match self {
            Op::Transfer { .. } => "transfer",
            Op::Approve { .. } => "approve",
            Op::TransferFrom { .. } => "transfer_from",
            Op::Mint { .. } => "mint",
            Op::Burn { .. } => "burn",
            Op::SetSupplyCap { .. } => "set_supply_cap",
        }
    }
}

impl Divergence {
    /// What groups divergences of one cause: kind, op and (for outcome and
    /// reason divergences) both results.
    pub fn class(&self) -> String {
        match self.kind {
            Kind::Outcome | Kind::Reason => {
                format!("{:?} {}: tl {} / ref {}", self.kind, self.op.name(), self.tl, self.reference)
            }
            Kind::State | Kind::Invariant => format!("{:?} {}", self.kind, self.op.name()),
        }
    }
}

/// The one known divergence class of tip20_core.tl against the reference: a
/// mint whose total_supply + amount exceeds 2^256 - 1. The reference's
/// _mint does checked_add first and fails with Panic(0x11) (tip20/mod.rs
/// _mint); tl checks amount <= supply_cap - total_supply and reverts
/// SupplyCapExceeded. Both revert with no write; only the revert data differ.
pub const KNOWN_MINT_OVERFLOW: &str = "Reason mint: tl revert SupplyCapExceeded / ref revert Panic(UnderOverflow)";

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

pub fn fork_name(f: TempoHardfork) -> String {
    format!("{f:?}")
}
