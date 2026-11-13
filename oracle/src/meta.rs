//! What the shim knows of the tl programs it answers for, without parsing
//! tl: each program's state cells (name, shape, key types, extern or not) and
//! operations (name, parameter types), in declaration order, as static
//! tables (src/tables.rs). The drivers send these names in OP, CELLS and
//! EXTERNS frames; EXTERNS replies list extern cells in table order.
//! The tables mirror examples/tip20.tl, examples/fees.tl and
//! examples/precompiles/*.tl; the tl0 replay and live drivers fail on the
//! first frame that disagrees with the program they load.

/// A key or parameter type.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum Ty {
    Address,
    U256,
    U64,
    Bytes32,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum StateKind {
    Scalar,
    /// map[k0] v
    Map1,
    /// map[k0][k1] v
    Map2,
}

#[derive(Clone, Debug)]
pub struct State {
    pub name: String,
    pub kind: StateKind,
    /// Key types (Ty::U256 where there is no key).
    pub keys: [Ty; 2],
    /// Read-only environment input (`extern`): the reference answers it.
    pub ext: bool,
}

#[derive(Clone, Debug)]
pub struct Op {
    pub name: String,
    pub params: Vec<Ty>,
}

#[derive(Clone, Debug)]
pub struct Program {
    pub states: Vec<State>,
    pub ops: Vec<Op>,
}

/// A static table: states as (name, kind, keys, extern), ops as (name, params).
pub struct Table {
    pub states: &'static [(&'static str, StateKind, [Ty; 2], bool)],
    pub ops: &'static [(&'static str, &'static [Ty])],
}

impl Table {
    pub fn program(&self) -> Program {
        Program {
            states: self
                .states
                .iter()
                .map(|(name, kind, keys, ext)| State { name: (*name).into(), kind: *kind, keys: *keys, ext: *ext })
                .collect(),
            ops: self.ops.iter().map(|(name, params)| Op { name: (*name).into(), params: params.to_vec() }).collect(),
        }
    }
}

impl Program {
    pub fn op(&self, name: &str) -> Option<usize> {
        self.ops.iter().position(|o| o.name == name)
    }

    pub fn state(&self, name: &str) -> Option<usize> {
        self.states.iter().position(|s| s.name == name)
    }
}

/// A program's table by NEW's program name.
pub fn program(name: &str) -> Option<Program> {
    let t = match name {
        "tip20" => &crate::tables::TIP20,
        "fee_manager" => &crate::tables::FEE_MANAGER,
        "tip403_registry" => &crate::tables::TIP403_REGISTRY,
        "nonce" => &crate::tables::NONCE,
        "validator_config" => &crate::tables::VALIDATOR_CONFIG,
        _ => return None,
    };
    Some(t.program())
}
