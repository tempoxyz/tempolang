//! validator_config.tl against ValidatorConfig (V1,
//! crates/precompiles/src/validator_config/mod.rs).
//!
//! Cells are read through the reference's public getters: owner,
//! next_dkg_ceremony, validator_count, validators(address) and
//! validators_array(index). tl keys a record's fields by its index; the
//! reader finds index i's record at validators_array(i).
//!
//! - addrs (bytes32) is the id of an (inboundAddress, outboundAddress) pair
//!   from PAIRS: keccak256(inbound ++ "\n" ++ outbound). The reference gets
//!   the strings; v_addrs[i] is the id of the record's strings.
//! - inbound_invalid / outbound_invalid are the reference's own verdicts
//!   (ensure_address_is_ip_port is pub(crate)): each pair's strings run once
//!   through add_validator on a scratch registry, with a known-good partner,
//!   and NotHostPort / NotIpPort say which side the reference refuses.
//! - WITNESS idx (update_validator, change_validator_status) is the
//!   reference's validators(address).index.
//! - Adds can outrun the universe's indices (a rotation frees an address to
//!   add again), so the driver asks a fresh genesis (ENV genesis) once
//!   validator_count reaches CAP. The draw is the tl0 live driver's
//!   (src-tl/oracle/gen_validator_config.tl).

use crate::meta::Program;
use crate::word::U256 as TlU256;
use alloy_primitives::{Address, B256, U256, keccak256};
use std::sync::OnceLock;
use tempo_precompiles::{
    storage::{StorageCtx, hashmap::HashMapStorageProvider},
    validator_config::{IValidatorConfig, ValidatorConfig},
};

use super::{Cell, FORK, Harness, Res, Universe, call_ref, tl_addr, tl_bool, tl_u64, u};
use crate::{addr_to_tl, from_tl, full::b256_to_tl};

/// Fresh genesis once this many validators were added.
pub const CAP: u64 = 10;
/// Actors (the zero address joins them): more than CAP, so adds keep
/// finding free addresses until the genesis resets.
pub const ACTORS: usize = 12;

/// (inboundAddress, outboundAddress) pairs the generator draws from.
pub const PAIRS: [(&str, &str); 9] = [
    ("10.0.0.1:8000", "10.0.0.1:9000"),
    ("[2001:db8::1]:30303", "[2001:db8::1]:30304"),
    ("validator.tempo.xyz:8000", "10.0.0.2:9000"),
    ("10.0.0.3:8000", "validator.tempo.xyz:9000"),
    ("10.0.0.4", "10.0.0.4:9000"),
    ("10.0.0.5:8000", "10.0.0.5"),
    ("10.0.0.6:99999", "10.0.0.6:1"),
    ("", ""),
    ("127.0.0.1:0", "0.0.0.0:65535"),
];

pub fn pair_id(inbound: &str, outbound: &str) -> TlU256 {
    let mut b = inbound.as_bytes().to_vec();
    b.push(b'\n');
    b.extend_from_slice(outbound.as_bytes());
    b256_to_tl(keccak256(&b))
}

fn pair_of(id: TlU256) -> Option<(&'static str, &'static str)> {
    PAIRS.iter().copied().find(|(i, o)| pair_id(i, o) == id)
}

/// (inbound refused, outbound refused) for each of PAIRS, by the reference.
pub fn verdicts() -> &'static [(bool, bool)] {
    static V: OnceLock<Vec<(bool, bool)>> = OnceLock::new();
    V.get_or_init(|| {
        let good = "1.1.1.1:1";
        let owner = Address::repeat_byte(0xee);
        let run = |inbound: &str, outbound: &str| -> Res {
            let mut storage = HashMapStorageProvider::new_with_spec(1, FORK);
            StorageCtx::enter(&mut storage, || ValidatorConfig::new().initialize(owner)).expect("initialize");
            let (i, o) = (inbound.to_string(), outbound.to_string());
            call_ref(&mut storage, move || {
                ValidatorConfig::new().add_validator(
                    owner,
                    IValidatorConfig::addValidatorCall {
                        newValidatorAddress: Address::repeat_byte(0x01),
                        publicKey: B256::repeat_byte(0x01),
                        active: true,
                        inboundAddress: i,
                        outboundAddress: o,
                    },
                )
            })
        };
        assert_eq!(run(good, good), Ok(()), "the partner address is valid on both sides");
        PAIRS
            .iter()
            .map(|(i, o)| {
                let a = run(i, good);
                let b = run(good, o);
                assert!(a.is_ok() || a.as_ref().err().map(String::as_str) == Some("NotHostPort"), "inbound {i}: {a:?}");
                assert!(b.is_ok() || b.as_ref().err().map(String::as_str) == Some("NotIpPort"), "outbound {o}: {b:?}");
                (a.is_err(), b.is_err())
            })
            .collect()
    })
}

pub fn universe() -> Universe {
    let mut addrs: Vec<(Address, String)> =
        (0..ACTORS).map(|i| (Address::repeat_byte(0x11 * (i as u8 + 1)), format!("actor{i}"))).collect();
    addrs.push((Address::ZERO, "zero".into()));
    let mut words = vec![(TlU256::ZERO, "0".to_string())];
    for i in 1..4u8 {
        words.push((b256_to_tl(B256::repeat_byte(0xe0 + i)), format!("pk{i}")));
    }
    for (n, (i, o)) in PAIRS.iter().enumerate() {
        words.push((pair_id(i, o), format!("pair{n}")));
    }
    let mut ids: Vec<u64> = (0..CAP + 2).collect();
    ids.push(u64::MAX);
    Universe { addrs, words, ids }
}

pub struct Validators {
    pub storage: HashMapStorageProvider,
    pub u: Universe,
}

fn genesis() -> HashMapStorageProvider {
    let mut storage = HashMapStorageProvider::new_with_spec(1, FORK);
    StorageCtx::enter(&mut storage, || ValidatorConfig::new().initialize(Address::repeat_byte(0x11)))
        .expect("initialize");
    storage
}

impl Validators {
    pub fn new(_seed: u64) -> Self {
        verdicts();
        Validators { storage: genesis(), u: universe() }
    }
}

/// One of validator_config.tl's cells, through the reference's getters.
pub fn cell(vc: &ValidatorConfig, name: &str, k0: TlU256) -> TlU256 {
    let count = vc.validator_count().expect("validatorCount");
    let rec = |i: TlU256| {
        let i = from_tl(i);
        if i >= U256::from(count) {
            return None;
        }
        let a = vc.validators_array(i.to::<u64>()).expect("validatorsArray");
        Some(vc.validators(a).expect("validators"))
    };
    match name {
        "owner" => addr_to_tl(vc.owner().expect("owner")),
        "next_dkg_ceremony" => u(vc.next_dkg_ceremony().expect("nextDkgCeremony")),
        "validator_count" => u(count),
        "registered" => tl_bool(!vc.validators(tl_addr(k0)).expect("validators").publicKey.is_zero()),
        "index_of" => u(vc.validators(tl_addr(k0)).expect("validators").index),
        "v_pubkey" => rec(k0).map(|r| b256_to_tl(r.publicKey)).unwrap_or(TlU256::ZERO),
        "v_addrs" => rec(k0).map(|r| pair_id(&r.inboundAddress, &r.outboundAddress)).unwrap_or(TlU256::ZERO),
        "v_active" => rec(k0).map(|r| tl_bool(r.active)).unwrap_or(TlU256::ZERO),
        other => panic!("no reference reader for validator_config.tl state {other}"),
    }
}

impl Harness for Validators {
    fn universe(&self) -> &Universe {
        &self.u
    }

    fn read(&mut self, prog: &Program, cells: &[Cell]) -> Vec<TlU256> {
        StorageCtx::enter(&mut self.storage, || {
            let vc = ValidatorConfig::new();
            cells.iter().map(|c| cell(&vc, &prog.states[c.0 as usize].name, c.1)).collect()
        })
    }

    fn externs(&mut self, prog: &Program, keys: &[(u8, TlU256)]) -> Vec<TlU256> {
        let v = verdicts();
        keys.iter()
            .map(|k| {
                let n = PAIRS.iter().position(|(i, o)| pair_id(i, o) == k.1);
                match prog.states[k.0 as usize].name.as_str() {
                    "inbound_invalid" => tl_bool(n.is_some_and(|n| v[n].0)),
                    "outbound_invalid" => tl_bool(n.is_some_and(|n| v[n].1)),
                    other => panic!("no reference source for validator_config.tl extern {other}"),
                }
            })
            .collect()
    }

    /// `genesis`: a fresh genesis (the live driver asks it once
    /// validator_count reaches CAP, src-tl/oracle/gen_validator_config.tl).
    fn env(&mut self, kind: &str, _a: TlU256, _b: TlU256, _c: TlU256) -> Result<(), String> {
        match kind {
            "genesis" => {
                self.storage = genesis();
                Ok(())
            }
            k => Err(format!("unknown ENV kind {k}")),
        }
    }

    fn call(&mut self, name: &str, a: &[TlU256]) -> Res {
        let name = name.to_string();
        let a = a.to_vec();
        call_ref(&mut self.storage, move || {
            let ad = |i: usize| tl_addr(a[i]);
            let b = |i: usize| B256::from(from_tl(a[i]).to_be_bytes::<32>());
            let on = |i: usize| !from_tl(a[i]).is_zero();
            let strs = |i: usize| {
                let (x, y) = pair_of(a[i]).expect("addrs is the id of one of PAIRS");
                (x.to_string(), y.to_string())
            };
            let mut vc = ValidatorConfig::new();
            match name.as_str() {
                "initialize" => vc.initialize(ad(0)),
                "add_validator" => {
                    let (i, o) = strs(3);
                    vc.add_validator(
                        ad(0),
                        IValidatorConfig::addValidatorCall {
                            newValidatorAddress: ad(1),
                            publicKey: b(2),
                            active: on(4),
                            inboundAddress: i,
                            outboundAddress: o,
                        },
                    )
                }
                "update_validator" => {
                    let (i, o) = strs(3);
                    vc.update_validator(
                        ad(0),
                        IValidatorConfig::updateValidatorCall {
                            newValidatorAddress: ad(1),
                            publicKey: b(2),
                            inboundAddress: i,
                            outboundAddress: o,
                        },
                    )
                }
                "change_validator_status" => vc.change_validator_status(
                    ad(0),
                    IValidatorConfig::changeValidatorStatusCall { validator: ad(1), active: on(2) },
                ),
                "change_validator_status_by_index" => vc.change_validator_status_by_index(
                    ad(0),
                    IValidatorConfig::changeValidatorStatusByIndexCall { index: tl_u64(a[1]), active: on(2) },
                ),
                "change_owner" => vc.change_owner(ad(0), IValidatorConfig::changeOwnerCall { newOwner: ad(1) }),
                "set_next_full_dkg_ceremony" => vc.set_next_full_dkg_ceremony(
                    ad(0),
                    IValidatorConfig::setNextFullDkgCeremonyCall { epoch: tl_u64(a[1]) },
                ),
                other => panic!("no reference entry point for validator_config.tl op {other}"),
            }
        })
    }
}
