//! tlbench: transfers per second on examples/tip20_core.tl through the
//! interpreter and through the x86-64 code tlc emits.
//!
//!   cargo run --release --bin tlbench            TL_BENCH_N=5000000 for longer runs
//!
//! "x86 (harness)" includes resolving the operation's cells from its address
//! arguments (PoolCells lookup); "x86 (raw call)" calls the machine code with
//! cell pointers resolved ahead of time.

#[cfg(all(target_arch = "x86_64", target_os = "linux"))]
fn main() {
    use std::hint::black_box;
    use std::time::Instant;

    use tempolang::exec::{Native, PoolCells};
    use tempolang::interp::{Interp, Outcome};
    use tempolang::num::U256;
    use tempolang::x86::MAX_SLOTS;

    let src = include_str!("../../examples/tip20_core.tl");
    let prog = tempolang::parse::parse(src).expect("tip20_core.tl parses");
    assert!(tempolang::check::check(&prog).ok(), "tip20_core.tl is accepted");
    let native = Native::new(&prog).expect("compile and map");
    let n: usize = std::env::var("TL_BENCH_N").ok().and_then(|v| v.parse().ok()).unwrap_or(2_000_000);

    let pool: Vec<U256> = (1..=8u64).map(|i| U256::from_u64(0x1000 + i)).collect();
    let transfer = prog.op("transfer").unwrap();
    let mint = prog.op("mint").unwrap();
    let cap = prog.op("set_supply_cap").unwrap();

    let mut interp = Interp::new(&prog);
    let mut store = PoolCells::new(&prog, &pool);
    let setup = |op: usize, args: &[U256], interp: &mut Interp, store: &mut PoolCells| {
        assert_eq!(interp.call(op, args), Outcome::Ok);
        assert_eq!(native.run(op, args, store), 0);
    };
    setup(cap, &[U256::MAX_U128], &mut interp, &mut store);
    for a in &pool {
        setup(mint, &[*a, U256::from_u128(1u128 << 100)], &mut interp, &mut store);
    }

    // A fixed cycle of transfers, aliased ones (from == to) included.
    let calls: Vec<[U256; 3]> = (0..4096u64)
        .map(|i| [pool[(i % 8) as usize], pool[((i / 8) % 8) as usize], U256::from_u64(1 + i % 1000)])
        .collect();

    let mut raw_store = store.clone();
    let t = Instant::now();
    for i in 0..n {
        let r = interp.call(transfer, black_box(&calls[i % calls.len()]));
        assert_eq!(r, Outcome::Ok);
    }
    let interp_ns = t.elapsed().as_nanos() as f64 / n as f64;

    let t = Instant::now();
    for i in 0..n {
        let r = native.run(transfer, black_box(&calls[i % calls.len()]), &mut store);
        assert_eq!(r, 0);
    }
    let harness_ns = t.elapsed().as_nanos() as f64 / n as f64;

    // Pointers resolved ahead of time.
    let base = raw_store.cells.as_mut_ptr();
    let slots = &native.compiled.ops[transfer].slots;
    let ptrs: Vec<[*mut U256; MAX_SLOTS]> = calls
        .iter()
        .map(|args| {
            let mut p = [std::ptr::null_mut(); MAX_SLOTS];
            for (dst, s) in p.iter_mut().zip(slots) {
                // SAFETY: cell_index is in bounds of raw_store.cells.
                *dst = unsafe { base.add(raw_store.cell_index(*s, args)) };
            }
            p
        })
        .collect();
    let t = Instant::now();
    for i in 0..n {
        let k = i % calls.len();
        // SAFETY: ptrs[k] points into raw_store.cells for each slot, and
        // calls[k] holds the three arguments.
        let r = unsafe { native.call_raw(transfer, black_box(ptrs[k].as_ptr()), calls[k].as_ptr()) };
        assert_eq!(r, 0);
    }
    let raw_ns = t.elapsed().as_nanos() as f64 / n as f64;

    // The three runs did the same transfers: same state.
    for (i, a) in pool.iter().enumerate() {
        let bal = interp.state.get(&tempolang::interp::Key { state: 0, k0: *a, k1: U256::ZERO });
        assert_eq!(bal, store.get(0, i, 0));
        assert_eq!(bal, raw_store.get(0, i, 0));
    }

    println!("tlbench: {n} transfers on examples/tip20_core.tl, 8 addresses (1 in 8 with from == to)");
    let line = |name: &str, ns: f64| println!("  {name:<16} {ns:>8.1} ns/transfer  {:>14.0} transfers/s", 1e9 / ns);
    line("interpreter", interp_ns);
    line("x86 (harness)", harness_ns);
    line("x86 (raw call)", raw_ns);
    println!("  x86 vs interpreter: {:.0}x with the harness, {:.0}x raw", interp_ns / harness_ns, interp_ns / raw_ns);
}

#[cfg(not(all(target_arch = "x86_64", target_os = "linux")))]
fn main() {
    eprintln!("tlbench: the x86-64 backend runs on x86-64 Linux only");
    std::process::exit(1);
}
