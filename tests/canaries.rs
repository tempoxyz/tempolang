//! The checker accepts examples/tip20_core.tl, and rejects each mutation of
//! it with the right error kind, operation, invariant and alias case. The
//! runner is tempolang: src-tl/tests/canaries.tl (tables in
//! src-tl/tests/lib/canary_table.tl) checks every program with src-tl/check.tl;
//! these tests build it, run it and require its summary lines.

#[path = "common/canary_runner.rs"]
mod runner;
use runner::expect_line;

#[path = "common/canaries.rs"]
mod canaries;

#[test]
fn checker_accepts_tip20_core() {
    // The same counts the Zig checker reports.
    expect_line("canaries", "checker: tip20_core.tl accepted: 6 ops, 12 alias cases, 17 paths, 68 proof obligations");
}

#[test]
fn mutation_canaries_are_rejected_with_the_right_error() {
    expect_line("canaries", "canaries: 11/11 rejected with the expected error");
}

#[test]
fn parser_and_checker_reject_ill_formed_programs() {
    expect_line("canaries", "ill-formed programs: 6/6 rejected with the expected kind");
}

/// tests/common/canaries.rs still feeds tests/selfhost_check.rs and
/// tests/selfhost_parse.rs: every record there must be in the .tl table
/// byte for byte, and the table must hold no others.
#[test]
fn canary_table_matches_the_shared_rust_tables() {
    fn esc(s: &str) -> String {
        s.replace('\\', "\\\\").replace('"', "\\\"").replace('\n', "\\n").replace('\t', "\\t")
    }
    let table = std::fs::read_to_string(runner::root().join("src-tl/tests/lib/canary_table.tl")).unwrap();
    let mut recs: Vec<(String, Vec<&str>)> = Vec::new();
    for (i, c) in canaries::CANARIES.iter().enumerate() {
        recs.push((format!("cn_c{i}"), vec![c.name, c.find, c.replace, c.kind.name(), c.op, c.invariant, c.aliasing]));
    }
    for (i, &(name, find, replace, kind, op, inv, al)) in canaries::MORE_CANARIES.iter().enumerate() {
        recs.push((format!("cn_m{i}"), vec![name, find, replace, kind.name(), op, inv, al]));
    }
    for (i, &(name, find, replace)) in canaries::BLIND_SPOTS.iter().enumerate() {
        recs.push((format!("cn_b{i}"), vec![name, find, replace]));
    }
    for (var, fields) in &recs {
        let body: String = fields.iter().map(|f| format!("{}\\0", esc(f))).collect();
        let want = format!(
            "var {var}: [u8; {}] = \"{body}\";",
            fields.iter().map(|f| f.len() + 1).sum::<usize>().div_ceil(8) * 8
        );
        assert!(table.lines().any(|l| l == want), "src-tl/tests/lib/canary_table.tl lacks or differs on:\n{want}");
    }
    let n = table.lines().filter(|l| ["var cn_c", "var cn_m", "var cn_b"].iter().any(|p| l.starts_with(p))).count();
    assert_eq!(n, recs.len(), "src-tl/tests/lib/canary_table.tl has records tests/common/canaries.rs lacks");
}

// The Rust Display format of a diagnostic (message text): check.tl prints
// only the canonical fields, so this one stays on the Rust checker.
#[test]
fn diagnostics_render_like_the_readme() {
    use tempolang::check::check;
    use tempolang::parse::parse;
    let base = include_str!("../examples/tip20_core.tl");
    let src = base.replace(
        "    balance[from] -= amount;\n    balance[to] += amount;\n}\n\nop mint",
        "    let from_before = balance[from];\n    let to_before = balance[to];\n    balance[from] = from_before - amount;\n    balance[to] = to_before + amount;\n}\n\nop mint",
    );
    let res = check(&parse(&src).unwrap());
    assert_eq!(
        res.diags[0].to_string(),
        "34: error[conservation]: op `transfer` breaks invariant `conserve` (sum(balance) == total_supply): sum(balance) changes by amount but total_supply changes by 0\n    aliasing: from == to"
    );
}
