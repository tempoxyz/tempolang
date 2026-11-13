//! address_registry.tl against AddressRegistry
//! (crates/precompiles/src/address_registry/mod.rs at the pinned rev).
//!
//! - registered[id] and master_of[id][a] are get_master(id) (is some, is a)
//!   for the 4-byte master ids as u64.
//! - A registration needs a 32-bit proof of work, so the universe holds the
//!   one mined pair the reference ships (test_util's VIRTUAL_MASTER, actor 0,
//!   with VIRTUAL_SALT); every other (sender, salt) fails ProofOfWorkFailed.
//!   The pair registers once per genesis and then answers MasterIdCollision.
//! - master_id of register_virtual_master is WITNESS: bytes [4:8] of the
//!   registration hash (master_id_of).
//! - The address domain: the actors, address(0), a virtual address and a
//!   TIP-20 address (valid_master is TempoAddressExt::is_valid_master).
//! - ENV kinds: genesis (a fresh registry); squat (a = an address: the
//!   mined pair's master id registered to it through the test-utils
//!   register_virtual_master_unchecked, so a collision names another master).

use alloy_primitives::{Address, B256, U256, fixed_bytes, keccak256};
use tempo_precompiles::{
    PATH_USD_ADDRESS,
    address_registry::{AddressRegistry, IAddressRegistry, MasterId},
    storage::{StorageCtx, hashmap::HashMapStorageProvider},
    test_util::{VIRTUAL_MASTER, VIRTUAL_SALT},
};
use tempo_primitives::TempoAddressExt;

use super::{Cell, FORK, Harness, Res, Universe, call_ref, tl_addr, tl_bool, tl_u64, u};
use crate::meta::Program;
use crate::word::U256 as TlU256;
use crate::full::b256_to_tl;
use super::tip20_factory::tl_b256;

pub const T0: u64 = 1_750_000_000;

fn reg_hash(a: Address, salt: B256) -> B256 {
    // abi.encodePacked(address, bytes32): 20 bytes, then 32.
    keccak256([a.as_slice(), salt.as_slice()].concat())
}

pub fn master_id_of(a: Address, salt: B256) -> u64 {
    let h = reg_hash(a, salt);
    u32::from_be_bytes(h[4..8].try_into().expect("4 bytes")) as u64
}

fn mid(id: u64) -> MasterId {
    MasterId::from((id as u32).to_be_bytes())
}

pub fn universe() -> Universe {
    let mined = master_id_of(VIRTUAL_MASTER, VIRTUAL_SALT.into());
    let mut addrs: Vec<(Address, String)> = vec![(VIRTUAL_MASTER, "actor0".into())];
    for i in 1..4u8 {
        addrs.push((Address::repeat_byte(0x11 * (i + 1)), format!("actor{i}")));
    }
    addrs.push((Address::ZERO, "zero".into()));
    addrs.push((Address::new_virtual(mid(mined), fixed_bytes!("010203040506")), "virtual".into()));
    addrs.push((PATH_USD_ADDRESS, "tip20".into()));
    let words = vec![
        (b256_to_tl(VIRTUAL_SALT.into()), "mined_salt".to_string()),
        (TlU256::ZERO, "0".to_string()),
        (b256_to_tl(B256::repeat_byte(0x5a)), "salt_a".to_string()),
        (b256_to_tl(B256::repeat_byte(0xa5)), "salt_b".to_string()),
    ];
    Universe { addrs, words, ids: vec![mined, 0, 1] }
}

pub struct Registry {
    pub storage: HashMapStorageProvider,
    pub u: Universe,
}

fn genesis(now: u64) -> HashMapStorageProvider {
    let mut storage = HashMapStorageProvider::new_with_spec(1, FORK);
    storage.set_timestamp(U256::from(now));
    StorageCtx::enter(&mut storage, || AddressRegistry::new().initialize()).expect("registry genesis");
    storage.events.clear();
    storage
}

impl Registry {
    pub fn new(seed: u64) -> Self {
        Registry { storage: genesis(T0 + seed % 4096), u: universe() }
    }
}

impl Harness for Registry {
    fn universe(&self) -> &Universe {
        &self.u
    }

    fn read(&mut self, prog: &Program, cells: &[Cell]) -> Vec<TlU256> {
        StorageCtx::enter(&mut self.storage, || {
            let r = AddressRegistry::new();
            cells
                .iter()
                .map(|c| {
                    let m = r.get_master(mid(tl_u64(c.1))).expect("get_master");
                    match prog.states[c.0 as usize].name.as_str() {
                        "registered" => tl_bool(m.is_some()),
                        "master_of" => tl_bool(m == Some(tl_addr(c.2))),
                        other => panic!("no reference reader for address_registry.tl state {other}"),
                    }
                })
                .collect()
        })
    }

    fn externs(&mut self, prog: &Program, keys: &[(u8, TlU256)]) -> Vec<TlU256> {
        let k2: Vec<(u8, TlU256, TlU256)> = keys.iter().map(|k| (k.0, k.1, TlU256::ZERO)).collect();
        self.externs_op(prog, &k2, &[])
    }

    fn externs_op(&mut self, prog: &Program, keys: &[(u8, TlU256, TlU256)], _opw: &[TlU256]) -> Vec<TlU256> {
        keys.iter()
            .map(|k| match prog.states[k.0 as usize].name.as_str() {
                "valid_master" => tl_bool(tl_addr(k.1).is_valid_master()),
                "pow_ok" => tl_bool(reg_hash(tl_addr(k.1), tl_b256(k.2))[0..4] == [0u8; 4]),
                "master_id_of" => u(master_id_of(tl_addr(k.1), tl_b256(k.2))),
                other => panic!("no reference source for address_registry.tl extern {other}"),
            })
            .collect()
    }

    fn witness(&mut self, _prog: &Program, op: &str, args: &mut [TlU256]) {
        if op == "register_virtual_master" {
            args[2] = u(master_id_of(tl_addr(args[0]), tl_b256(args[1])));
        }
    }

    fn env(&mut self, kind: &str, a: TlU256, _b: TlU256, _c: TlU256) -> Result<(), String> {
        match kind {
            "genesis" => {
                self.storage = genesis(T0);
                Ok(())
            }
            "squat" => {
                let m = mid(self.u.ids[0]);
                let who = tl_addr(a);
                StorageCtx::enter(&mut self.storage, || {
                    AddressRegistry::new().register_virtual_master_unchecked(m, who).map(|_| ())
                })
                .map_err(|e| format!("squat: {e:?}"))?;
                self.storage.events.clear();
                Ok(())
            }
            k => Err(format!("unknown ENV kind {k}")),
        }
    }

    fn call(&mut self, name: &str, a: &[TlU256]) -> Res {
        let name = name.to_string();
        let a = a.to_vec();
        call_ref(&mut self.storage, move || match name.as_str() {
            "register_virtual_master" => AddressRegistry::new()
                .register_virtual_master(
                    tl_addr(a[0]),
                    IAddressRegistry::registerVirtualMasterCall { salt: tl_b256(a[1]) },
                )
                .map(|_| ()),
            other => panic!("no reference entry point for address_registry.tl op {other}"),
        })
    }
}
