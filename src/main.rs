//! tlc: the tl-ledger compiler.
//!
//!   tlc check <file.tl>             check, print diagnostics, exit 1 on rejection
//!   tlc gen <file.tl> <out.bin>     check, then write x86-64 machine code (refuses rejected programs)

use std::process::exit;

use tempolang::{check, parse, x86};

fn usage() -> ! {
    eprintln!("usage: tlc check <file.tl> | tlc gen <file.tl> <out.bin>");
    exit(2);
}

fn main() {
    let args: Vec<String> = std::env::args().collect();
    if args.len() < 3 {
        usage();
    }
    let (cmd, path) = (args[1].as_str(), args[2].as_str());
    let is_gen = cmd == "gen";
    if !is_gen && cmd != "check" {
        usage();
    }
    if is_gen != (args.len() == 4) || args.len() > 4 {
        usage();
    }
    let src = std::fs::read_to_string(path).unwrap_or_else(|e| {
        eprintln!("{path}: cannot read: {e}");
        exit(1);
    });
    let prog = parse::parse(&src).unwrap_or_else(|d| {
        eprintln!("{path}:{d}");
        exit(1);
    });
    let res = check::check(&prog);
    for d in &res.diags {
        eprintln!("{path}:{d}");
    }
    if !res.ok() {
        eprintln!("{path}: rejected ({} error(s))", res.diags.len());
        exit(1);
    }
    let s = res.stats;
    if !is_gen {
        println!(
            "{path}: ok: {} ops, {} alias cases, {} paths, {} proof obligations discharged",
            s.ops, s.alias_cases, s.paths, s.obligations
        );
        return;
    }
    let compiled = x86::compile(&prog).unwrap_or_else(|e| {
        eprintln!("{path}: {e}");
        exit(1);
    });
    if let Err(e) = std::fs::write(&args[3], &compiled.code) {
        eprintln!("{}: cannot write: {e}", args[3]);
        exit(1);
    }
    println!(
        "{}: {} bytes of x86-64 (SysV: rdi = cell pointers, rsi = args, rax = 0 or error index)",
        args[3],
        compiled.code.len()
    );
    for op in &compiled.ops {
        let slots: Vec<String> = op.slots.iter().map(|sl| slot_name(&prog, op_index(&prog, &op.name), *sl)).collect();
        println!("  {:#06x} {:4} bytes  {}  cells: [{}]", op.offset, op.len, op.name, slots.join(", "));
    }
    for (i, e) in compiled.errors.iter().enumerate() {
        println!("  error {}: {e}", i + 1);
    }
}

fn op_index(prog: &tempolang::ast::Program, name: &str) -> usize {
    prog.op(name).expect("compiled op exists")
}

fn slot_name(prog: &tempolang::ast::Program, op: usize, s: x86::Slot) -> String {
    let op = &prog.ops[op];
    match s {
        x86::Slot::Scalar(st) => prog.states[st as usize].name.clone(),
        x86::Slot::Map(m) => {
            let mut out = format!("{}[{}]", prog.states[m.state as usize].name, op.params[m.k0 as usize].name);
            if m.k1 != tempolang::ast::NO_KEY {
                out += &format!("[{}]", op.params[m.k1 as usize].name);
            }
            out
        }
    }
}
