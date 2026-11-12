//! tl-ledger abstract syntax. Every program is a finite set of operations,
//! each a finite tree of statements: no loops, no recursion, no calls, so every
//! operation is total and runs a bounded number of steps by construction.

pub const Type = enum { address, u256 };

pub const StateKind = enum {
    scalar,
    /// map[address] u256
    map1,
    /// map[address][address] u256
    map2,

    pub fn keys(kind: StateKind) u8 {
        return switch (kind) {
            .scalar => 0,
            .map1 => 1,
            .map2 => 2,
        };
    }
};

pub const State = struct {
    name: []const u8,
    kind: StateKind,
    line: u32,
};

pub const Param = struct {
    name: []const u8,
    ty: Type,
};

pub const ExprId = u32;

/// Sentinel for the missing second key of a map[address] u256.
pub const no_key: u8 = 0xff;

/// A map read or write. Keys are indices of the operation's address parameters.
pub const MapRef = struct {
    state: u8,
    k0: u8,
    k1: u8 = no_key,
};

pub const Expr = union(enum) {
    lit: u256,
    /// Index of a u256 parameter.
    param: u8,
    /// Index of a let binding.
    local: u8,
    /// Index of a scalar state variable.
    scalar: u8,
    map: MapRef,
    add: [2]ExprId,
    sub: [2]ExprId,
};

pub const CmpOp = enum {
    le,
    lt,
    ge,
    gt,
    eq,
    ne,

    pub fn symbol(op: CmpOp) []const u8 {
        return switch (op) {
            .le => "<=",
            .lt => "<",
            .ge => ">=",
            .gt => ">",
            .eq => "==",
            .ne => "!=",
        };
    }

    pub fn negate(op: CmpOp) CmpOp {
        return switch (op) {
            .le => .gt,
            .lt => .ge,
            .ge => .lt,
            .gt => .le,
            .eq => .ne,
            .ne => .eq,
        };
    }
};

pub const Atom = union(enum) {
    cmp: struct { op: CmpOp, l: ExprId, r: ExprId },
    /// Comparison of two address parameters.
    addr: struct { eq: bool, a: u8, b: u8 },
};

/// A conjunction of atoms.
pub const Cond = []const Atom;

pub const LValue = union(enum) {
    scalar: u8,
    map: MapRef,
};

pub const AssignOp = enum {
    set,
    add,
    sub,

    pub fn symbol(op: AssignOp) []const u8 {
        return switch (op) {
            .set => "=",
            .add => "+=",
            .sub => "-=",
        };
    }
};

pub const Stmt = struct {
    line: u32,
    /// The statement's source text, for messages and generated comments.
    text: []const u8,
    kind: Kind,

    pub const Kind = union(enum) {
        require: struct { cond: Cond, err: []const u8 },
        let: struct { local: u8, expr: ExprId },
        assign: struct { target: LValue, op: AssignOp, expr: ExprId },
        if_: struct { cond: Cond, then: []const Stmt, else_: []const Stmt },
    };
};

pub const Op = struct {
    name: []const u8,
    line: u32,
    params: []const Param,
    locals: []const []const u8,
    body: []const Stmt,
};

pub const Invariant = struct {
    name: []const u8,
    line: u32,
    text: []const u8,
    kind: Kind,

    pub const Kind = union(enum) {
        /// A linear condition over scalar state, read as mathematical integers.
        scalar: Cond,
        /// sum(map) == scalar
        conserve: struct { map: u8, scalar: u8 },
    };
};

pub const Program = struct {
    name: []const u8,
    states: []const State,
    invariants: []const Invariant,
    ops: []const Op,
    exprs: []const Expr,
};
