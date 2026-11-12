//! tlc: the tl-ledger compiler.
//!
//!   tlc check <file.tl>             check, print diagnostics, exit 1 on rejection
//!   tlc gen <file.tl> <out.bin>     check, then write x86-64 machine code (refuses rejected programs)
//!   tlc build0 <file.tl>... -o <out>  compile a tl0 program (docs/SELFHOST.md) to a static x86-64 ELF;
//!                                   several files are concatenated in order into one program

use std::process::exit;

use tempolang::{check, parse, x86};

mod tl0;

fn usage() -> ! {
    eprintln!("usage: tlc check <file.tl> | tlc gen <file.tl> <out.bin> | tlc build0 <file.tl>... -o <out>");
    exit(2);
}

fn main() {
    let args: Vec<String> = std::env::args().collect();
    if args.get(1).map(String::as_str) == Some("build0") {
        build0(&args);
    }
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

/// tlc build0 <file.tl>... -o <out>: stage0, tl0 to a static ELF executable.
/// Several files are one program, concatenated in order (tl0 has no imports).
fn build0(args: &[String]) -> ! {
    let n = args.len();
    if n < 5 || args[n - 2] != "-o" {
        usage();
    }
    let (paths, out) = (&args[2..n - 2], &args[n - 1]);
    let mut src = String::new();
    // (path, first line of the file in the concatenation).
    let mut starts: Vec<(&str, usize)> = Vec::new();
    for path in paths {
        let text = std::fs::read_to_string(path).unwrap_or_else(|e| {
            eprintln!("{path}: cannot read: {e}");
            exit(1);
        });
        starts.push((path, src.matches('\n').count() + 1));
        src.push_str(&text);
        src.push('\n');
    }
    let elf = tl0::compile(&src).unwrap_or_else(|e| {
        let path = paths.join(" ");
        eprintln!("{path}: {}", locate(&e, &starts));
        exit(1);
    });
    let write = || -> std::io::Result<()> {
        use std::os::unix::fs::PermissionsExt;
        std::fs::write(out, &elf)?;
        std::fs::set_permissions(out, std::fs::Permissions::from_mode(0o755))
    };
    if let Err(e) = write() {
        eprintln!("{out}: cannot write: {e}");
        exit(1);
    }
    println!("{out}: {} bytes, static x86-64 ELF", elf.len());
    exit(0);
}

/// Rewrite every "line N" of a stage0 message, N a line of the concatenated
/// files, as "path:L" in the file it came from.
fn locate(msg: &str, starts: &[(&str, usize)]) -> String {
    let mut out = String::new();
    let mut rest = msg;
    while let Some(i) = rest.find("line ") {
        let digits: String = rest[i + 5..].chars().take_while(char::is_ascii_digit).collect();
        let Ok(n) = digits.parse::<usize>() else {
            out.push_str(&rest[..i + 5]);
            rest = &rest[i + 5..];
            continue;
        };
        let (path, first) = starts.iter().rev().find(|(_, s)| *s <= n).copied().unwrap_or(("?", 1));
        out.push_str(&rest[..i]);
        out.push_str(&format!("{path}:{}", n - first + 1));
        rest = &rest[i + 5 + digits.len()..];
    }
    out.push_str(rest);
    out
}
