//! Per-thread keccak counters (sr-h2h instrumentation): calls and input bytes of every
//! keccak computation, registered per thread so a harness can split them by thread.
extern crate std;
use std::{
    cell::OnceCell,
    string::String,
    sync::{
        atomic::{AtomicU64, Ordering},
        Arc, Mutex,
    },
    vec::Vec,
};

type Slot = Arc<(AtomicU64, AtomicU64)>;
static REG: Mutex<Vec<(String, Slot)>> = Mutex::new(Vec::new());

std::thread_local! {
    static MINE: OnceCell<Slot> = const { OnceCell::new() };
}

/// Counts one keccak computation of len bytes on this thread.
#[inline]
pub fn count(len: usize) {
    MINE.with(|c| {
        let s = c.get_or_init(|| {
            let s: Slot = Arc::new((AtomicU64::new(0), AtomicU64::new(0)));
            let name = std::thread::current().name().map(String::from).unwrap_or_default();
            let tid = std::format!("{name}#{:?}", std::thread::current().id());
            REG.lock().unwrap().push((tid, s.clone()));
            s
        });
        s.0.fetch_add(1, Ordering::Relaxed);
        s.1.fetch_add(len as u64, Ordering::Relaxed);
    })
}

/// Every thread's (name#id, calls, bytes) so far.
pub fn snapshot() -> Vec<(String, u64, u64)> {
    REG.lock()
        .unwrap()
        .iter()
        .map(|(n, s)| (n.clone(), s.0.load(Ordering::Relaxed), s.1.load(Ordering::Relaxed)))
        .collect()
}

/// Adds len input bytes (an incremental hasher's update) without counting a call.
#[inline]
pub fn count_bytes(len: usize) {
    MINE.with(|c| {
        if let Some(s) = c.get() {
            s.1.fetch_add(len as u64, Ordering::Relaxed);
        }
    })
}
