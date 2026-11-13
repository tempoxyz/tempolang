//! spf-oracle: writes tests/spf/fixtures/*.spfw and *.expected from zone_spf::prove_zone_batch.
//!
//! Usage: spf-oracle <fixtures dir>   (see README.md)

mod config;
mod expected;
mod mutate;
mod scenario;
mod scenarios;
mod scenarios_zpc;
mod scenarios_zevm;
mod spfw;
mod trie;
mod unit;
mod world;

use std::{
    collections::{BTreeMap, BTreeSet},
    path::PathBuf,
};

use zone_spf::{BatchWitness, SpfConfig, prove_zone_batch};

pub struct Fixture {
    pub name: String,
    pub spfw: Vec<u8>,
    pub line: String,
}

#[derive(Default)]
pub struct Fixtures {
    pub list: Vec<Fixture>,
    pub failures: Vec<String>,
}

impl Fixtures {
    /// Run the Rust SPF on the witness and record the fixture. Returns the expected line.
    pub fn add(&mut self, name: &str, config: &SpfConfig, witness: BatchWitness) -> String {
        let reencoded: tempo_primitives::TempoHeader = alloy_rlp::decode_exact(alloy_rlp::encode(&witness.parent_header))
            .unwrap_or_else(|_| panic!("{name}: parent header does not decode from its RLP"));
        assert_eq!(reencoded, witness.parent_header, "{name}: parent header does not round-trip through RLP");
        let spfw = spfw::encode(config, &witness);
        let line = expected::line(&prove_zone_batch(config, witness));
        self.push(name, spfw, line.clone());
        line
    }

    pub fn push(&mut self, name: &str, spfw: Vec<u8>, line: String) {
        assert!(
            name.chars().all(|c| c.is_ascii_alphanumeric() || c == '_'),
            "bad fixture name {name}"
        );
        assert!(!self.list.iter().any(|f| f.name == name), "duplicate fixture {name}");
        self.list.push(Fixture { name: name.to_owned(), spfw, line });
    }
}

fn main() {
    let dir = PathBuf::from(std::env::args().nth(1).unwrap_or_else(|| "../../tests/spf/fixtures".into()));
    let only: Option<String> = std::env::args().nth(2);
    let mut fx = Fixtures::default();
    let run = |p: &str| only.as_deref().is_none_or(|o| p.starts_with(o) || o.starts_with(p));
    if run("unit") {
        unit::generate(&mut fx);
    }
    if run("node") || run("scenario") || run("mut") {
        scenario::generate(&mut fx, &only);
    }
    if run("malformed") {
        mutate::malformed(&mut fx);
    }

    std::fs::create_dir_all(&dir).expect("create fixtures dir");
    if only.is_none() {
        for entry in std::fs::read_dir(&dir).expect("read fixtures dir") {
            let path = entry.expect("dir entry").path();
            let ext = path.extension().and_then(|e| e.to_str()).unwrap_or("");
            if ext == "spfw" || ext == "expected" {
                std::fs::remove_file(&path).expect("remove stale fixture");
            }
        }
    }
    let mut per_category = BTreeMap::<String, usize>::new();
    let mut variants = BTreeSet::<String>::new();
    let mut total = 0usize;
    for f in &fx.list {
        std::fs::write(dir.join(format!("{}.spfw", f.name)), &f.spfw).expect("write spfw");
        std::fs::write(dir.join(format!("{}.expected", f.name)), format!("{}\n", f.line)).expect("write expected");
        let category = f.name.split('_').next().unwrap_or("").to_owned();
        *per_category.entry(category).or_default() += 1;
        total += f.spfw.len();
        if let Some(rest) = f.line.strip_prefix("err ") {
            variants.insert(rest.split(' ').next().unwrap_or("").to_owned());
        }
    }
    for (c, n) in &per_category {
        println!("{c}: {n}");
    }
    let ok = fx.list.iter().filter(|f| f.line.starts_with("ok ")).count();
    println!("ok lines: {ok}, total fixtures: {}, total bytes: {total}", fx.list.len());
    let missing: Vec<_> = expected::ALL_VARIANTS.iter().filter(|v| !variants.contains(**v)).collect();
    println!("variants with no fixture: {missing:?}");
    if !fx.failures.is_empty() {
        eprintln!("valid scenarios failed: {:?}", fx.failures);
        std::process::exit(1);
    }
}
