//! Running the x86-64 backend's code: map it executable with raw Linux
//! syscalls (mmap RW, copy, mprotect RX; no libc) and call it through an
//! extern "sysv64" function pointer. x86-64 Linux only.
//!
//! PoolCells is a harness store: every cell for a fixed pool of addresses in
//! one flat array, so an operation's slots resolve to pointers by looking up
//! its address arguments. Equal addresses resolve to the same pointer, which
//! is how aliasing (from == to) reaches the native code.

use std::arch::asm;
use std::ptr;

use crate::ast::{KeyRef, Program, StateKind};
use crate::interp::{Address, View};
use crate::num::{I512, U256};
use crate::x86::{self, Compiled, MAX_SLOTS, Slot};

const SYS_MMAP: usize = 9;
const SYS_MPROTECT: usize = 10;
const SYS_MUNMAP: usize = 11;
const PROT_READ: usize = 1;
const PROT_WRITE: usize = 2;
const PROT_EXEC: usize = 4;
const MAP_PRIVATE: usize = 0x02;
const MAP_ANONYMOUS: usize = 0x20;

/// A raw Linux syscall with up to six arguments.
///
/// # Safety
/// The caller must pass a valid syscall number and arguments.
unsafe fn syscall6(n: usize, a1: usize, a2: usize, a3: usize, a4: usize, a5: usize, a6: usize) -> isize {
    let ret: isize;
    // SAFETY: the syscall instruction clobbers only rax, rcx and r11.
    unsafe {
        asm!(
            "syscall",
            inlateout("rax") n as isize => ret,
            in("rdi") a1,
            in("rsi") a2,
            in("rdx") a3,
            in("r10") a4,
            in("r8") a5,
            in("r9") a6,
            lateout("rcx") _,
            lateout("r11") _,
            options(nostack),
        );
    }
    ret
}

fn check(ret: isize, what: &str) -> Result<usize, String> {
    if (-4095..0).contains(&ret) { Err(format!("{what} failed: errno {}", -ret)) } else { Ok(ret as usize) }
}

/// Read-only, executable pages holding a copy of some code.
struct ExecMem {
    ptr: *mut u8,
    len: usize,
}

impl ExecMem {
    fn new(code: &[u8]) -> Result<ExecMem, String> {
        let len = code.len().max(1).next_multiple_of(4096);
        // SAFETY: an anonymous private mapping touches no existing memory.
        let p =
            unsafe { syscall6(SYS_MMAP, 0, len, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, usize::MAX, 0) };
        let p = check(p, "mmap")? as *mut u8;
        // SAFETY: p is a fresh writable mapping of len >= code.len() bytes.
        unsafe { ptr::copy_nonoverlapping(code.as_ptr(), p, code.len()) };
        let mem = ExecMem { ptr: p, len };
        // SAFETY: p..p+len is our mapping.
        check(unsafe { syscall6(SYS_MPROTECT, p as usize, len, PROT_READ | PROT_EXEC, 0, 0, 0) }, "mprotect")?;
        Ok(mem)
    }
}

impl Drop for ExecMem {
    fn drop(&mut self) {
        // SAFETY: we own the mapping and no function pointer into it outlives self.
        unsafe { syscall6(SYS_MUNMAP, self.ptr as usize, self.len, 0, 0, 0, 0) };
    }
}

type Entry = unsafe extern "sysv64" fn(*const *mut U256, *const U256) -> u64;

/// A compiled program, mapped and callable.
pub struct Native {
    mem: ExecMem,
    pub compiled: Compiled,
}

impl Native {
    /// Compile and map a program. Only for programs the checker accepted.
    pub fn new(prog: &Program) -> Result<Native, String> {
        let compiled = x86::compile(prog)?;
        let mem = ExecMem::new(&compiled.code)?;
        Ok(Native { mem, compiled })
    }

    /// Call operation op directly.
    ///
    /// # Safety
    /// cells must hold a valid, writable, 8-byte aligned U256 pointer for each
    /// of the operation's slots (pointers may repeat), and args one U256 per
    /// parameter.
    pub unsafe fn call_raw(&self, op: usize, cells: *const *mut U256, args: *const U256) -> u64 {
        let code = &self.compiled.ops[op];
        assert!(code.offset < self.mem.len);
        // SAFETY: offset is the entry of a function x86::compile emitted for
        // this ABI, inside our executable mapping.
        unsafe {
            let f: Entry = std::mem::transmute(self.mem.ptr.add(code.offset));
            f(cells, args)
        }
    }

    /// Run operation op on store: 0 on success, else the 1-based error index.
    pub fn run(&self, op: usize, args: &[U256], store: &mut PoolCells) -> u64 {
        let code = &self.compiled.ops[op];
        assert_eq!(args.len(), code.n_params);
        let mut ptrs = [ptr::null_mut::<U256>(); MAX_SLOTS];
        let base = store.cells.as_mut_ptr();
        for (p, slot) in ptrs.iter_mut().zip(&code.slots) {
            let i = store.cell_index(*slot, args);
            // SAFETY: cell_index is in bounds of store.cells.
            *p = unsafe { base.add(i) };
        }
        // SAFETY: every slot has a pointer into store.cells, which outlives
        // the call; args has n_params entries.
        unsafe { self.call_raw(op, ptrs.as_ptr(), args.as_ptr()) }
    }

    /// The error name for a return code (None for 0).
    pub fn error_name(&self, k: u64) -> Option<&str> {
        self.compiled.error_name(k)
    }
}

/// Every cell of a program for a fixed pool of addresses:
/// cells[state][a][b], where a scalar uses [0][0] and a map[address] [a][0].
#[derive(Clone, PartialEq, Eq, Debug)]
pub struct PoolCells {
    pub pool: Vec<Address>,
    pub kinds: Vec<StateKind>,
    pub cells: Vec<U256>,
    /// The program's constants, for constant keys.
    pub consts: Vec<U256>,
}

impl PoolCells {
    pub fn new(prog: &Program, pool: &[Address]) -> PoolCells {
        let n = pool.len();
        PoolCells {
            pool: pool.to_vec(),
            kinds: prog.states.iter().map(|s| s.kind).collect(),
            cells: vec![U256::ZERO; prog.states.len() * n * n],
            consts: prog.consts.iter().map(|c| c.value).collect(),
        }
    }

    /// The pool index of an address; panics for one outside the pool.
    pub fn index(&self, a: &Address) -> usize {
        self.pool.iter().position(|p| p == a).expect("address outside the pool")
    }

    fn offset(&self, state: usize, a: usize, b: usize) -> usize {
        let n = self.pool.len();
        (state * n + a) * n + b
    }

    pub fn get(&self, state: u8, a: usize, b: usize) -> U256 {
        self.cells[self.offset(state as usize, a, b)]
    }

    pub fn set(&mut self, state: u8, a: usize, b: usize, v: U256) {
        let i = self.offset(state as usize, a, b);
        self.cells[i] = v;
    }

    /// The pool index of a key, before the call: a cell key reads its
    /// pre-state value, which is the value it has throughout an accepted op.
    /// Every key value (arguments, constants, cell contents) must be in the pool.
    fn key_index(&self, k: KeyRef, args: &[U256]) -> usize {
        match k {
            KeyRef::None => 0,
            KeyRef::Param(p) => self.index(&args[p as usize]),
            KeyRef::Const(c) => self.index(&self.consts[c as usize]),
            KeyRef::Cell { state, key } => {
                let v = self.get(state, self.index(&args[key as usize]), 0);
                self.index(&v)
            }
        }
    }

    /// Where a slot of an operation called with args lives.
    pub fn cell_index(&self, slot: Slot, args: &[U256]) -> usize {
        match slot {
            Slot::Scalar(s) => self.offset(s as usize, 0, 0),
            Slot::Map(m) => {
                let a = self.key_index(m.k0, args);
                let b = self.key_index(m.k1, args);
                self.offset(m.state as usize, a, b)
            }
        }
    }
}

impl View for PoolCells {
    fn scalar(&self, s: u8) -> U256 {
        self.get(s, 0, 0)
    }

    fn sum(&self, m: u8) -> I512 {
        let n = self.pool.len();
        let start = self.offset(m as usize, 0, 0);
        let mut total = I512::ZERO;
        for v in &self.cells[start..start + n * n] {
            total = total.checked_add(I512::from_u256(*v)).expect("a sum of u256 cells fits in i512");
        }
        total
    }
}
