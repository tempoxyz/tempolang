//! Compiler diagnostics.

use std::fmt;

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Kind {
    Syntax,
    Name,
    Type,
    /// A subtraction the checker cannot prove stays >= 0.
    Underflow,
    /// An addition the checker cannot prove stays <= max_u256.
    Overflow,
    /// An operation may break a linear invariant over scalars.
    Invariant,
    /// A write to a guarded state on a path that does not establish the
    /// guard's condition (an authorization path is missing).
    Guard,
    /// An operation may break a sum(map) == scalar invariant.
    Conservation,
    /// A require after a state write: reverts must not leave partial writes.
    RequireAfterEffect,
    /// An invariant does not hold in the all-zero genesis state.
    Genesis,
    /// The program exceeds a v0 checker bound.
    Limit,
    /// An operation may not establish one of its ensures clauses.
    Ensures,
    /// An operation may write a location its modifies clauses leave out.
    Modifies,
}

impl Kind {
    pub fn name(self) -> &'static str {
        match self {
            Kind::Syntax => "syntax",
            Kind::Name => "name",
            Kind::Type => "type",
            Kind::Underflow => "underflow",
            Kind::Overflow => "overflow",
            Kind::Invariant => "invariant",
            Kind::Guard => "guard",
            Kind::Conservation => "conservation",
            Kind::RequireAfterEffect => "require_after_effect",
            Kind::Genesis => "genesis",
            Kind::Limit => "limit",
            Kind::Ensures => "ensures",
            Kind::Modifies => "modifies",
        }
    }
}

#[derive(Clone, Debug)]
pub struct Diag {
    pub kind: Kind,
    pub line: u32,
    pub op: String,
    pub invariant: String,
    /// Alias case, such as "from == to".
    pub aliasing: String,
    /// Branches taken, such as "if allowance[from][spender] != max_u256 -> then".
    pub path: String,
    pub message: String,
}

impl Diag {
    pub fn new(kind: Kind, line: u32, message: String) -> Diag {
        Diag {
            kind,
            line,
            op: String::new(),
            invariant: String::new(),
            aliasing: String::new(),
            path: String::new(),
            message,
        }
    }
}

impl fmt::Display for Diag {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{}: error[{}]: {}", self.line, self.kind.name(), self.message)?;
        if !self.aliasing.is_empty() {
            write!(f, "\n    aliasing: {}", self.aliasing)?;
        }
        if !self.path.is_empty() {
            write!(f, "\n    path: {}", self.path)?;
        }
        Ok(())
    }
}
