//! sr-h2h: reth's sparse-trie state root task (DefaultStateRootStrategy, ArenaParallelSparseTrie,
//! proof workers over MDBX) under tempolang's r3_bench workload (scripts/engine/r3_bench.sh):
//! per transaction an expiring-nonce insert, a ring update and a delete in one storage trie,
//! plus 2.75 balance writes into 4 token tries of HOLDERS hot slots, 3 fee writes per block.
//! Keys and values come from the same mixer as store/drivers/r3_bench.tl, so with BLOAT=0 the
//! roots equal r3's (root8). With BLOAT>0 the token tries hold BLOAT real leaves each and the
//! account trie BLOAT/4 real accounts in MDBX (r3_bench's are virtual).
//!
//!   sr-h2h gen DIR BLOAT [RING WINDOW HOLDERS SEED]
//!   sr-h2h run DIR TXS BLOCKS WARM PACE_MS CHUNK [RING WINDOW HOLDERS SEED]
#![allow(missing_docs, unused_crate_dependencies)]

use alloy_consensus::Header;
use alloy_primitives::{
    keccak_count,
    map::{B256Map, HashMap},
    B256, U256,
};
use reth_chainspec::{ChainSpec, ChainSpecBuilder};
use reth_db::{mdbx::DatabaseArguments, ClientVersion, DatabaseEnv};
use reth_db_api::{
    cursor::{DbCursorRW, DbDupCursorRW},
    tables,
    transaction::DbTxMut,
};
use reth_engine_tree::tree::{
    state_root_strategy::{publish_sparse_trie, DefaultStateRootStrategy, StateRootTaskOptions},
    TreeConfig,
};
use reth_ethereum_primitives::EthPrimitives;
use reth_primitives_traits::{Account, SealedHeader, StorageEntry};
use reth_provider::{
    providers::{RocksDBBuilder, StaticFileProvider},
    test_utils::MockNodeTypes,
    BlockHashReader, DBProvider, DatabaseProviderFactory, ProviderFactory,
    StateWriter, TrieWriter,
};
use reth_storage_api::StorageSettingsCache;
use reth_storage_overlay::{OverlayManager, OverlayStateProviderFactory};
use reth_tasks::{Runtime, RuntimeBuilder, RuntimeConfig};
use reth_trie::{HashedPostState, HashedStorage};
use std::{
    path::{Path, PathBuf},
    sync::Arc,
    time::{Duration, Instant},
};

#[global_allocator]
static ALLOC: tikv_jemallocator::Jemalloc = tikv_jemallocator::Jemalloc;

type NT = reth_node_types::NodeTypesWithDBAdapter<MockNodeTypes, Arc<DatabaseEnv>>;

// ---- r3_bench's generators (store/drivers/r3_bench.tl) ----
fn mix(x: u64) -> u64 {
    let mut z = x.wrapping_add(11400714819323198485);
    z = (z ^ (z >> 30)) ^ z.rotate_left(17);
    z = z ^ (z >> 27) ^ z.rotate_left(41);
    z = z ^ (z >> 31) ^ z.rotate_left(7);
    z
}

#[derive(Clone, Copy)]
struct Gen {
    seed: u64,
}

impl Gen {
    fn k32(&self, a: u64, b: u64) -> B256 {
        let mut out = [0u8; 32];
        let mut x = mix(a ^ b.rotate_left(21) ^ self.seed);
        for j in 0..4u64 {
            x = mix(x ^ j);
            out[8 * j as usize..8 * j as usize + 8].copy_from_slice(&x.to_le_bytes());
        }
        B256::from(out)
    }
    fn v32(&self, x: u64) -> U256 {
        U256::from((mix(x) >> 8) | 1)
    }
    fn tok(&self, t: u64) -> B256 {
        self.k32(100, t % 4)
    }
    fn non(&self) -> B256 {
        self.k32(200, 0)
    }
    fn fee(&self) -> B256 {
        self.k32(201, 0)
    }
    fn code(&self) -> B256 {
        self.k32(202, 0)
    }
}

struct Params {
    ring: u64,
    window: u64,
    holders: u64,
    g: Gen,
}

fn arg(args: &[String], i: usize, def: u64) -> u64 {
    args.get(i).map(|s| s.parse().expect("number")).unwrap_or(def)
}

fn open_factory(dir: &Path, om: OverlayManager<EthPrimitives>, rt: Runtime) -> ProviderFactory<NT> {
    std::fs::create_dir_all(dir.join("static_files")).unwrap();
    let db = reth_db::init_db(dir.join("db"), DatabaseArguments::new(ClientVersion::default()))
        .expect("init db");
    ProviderFactory::new(
        Arc::new(db),
        chain(),
        StaticFileProvider::read_write(dir.join("static_files")).expect("static files"),
        RocksDBBuilder::new(dir.join("rocksdb")).with_default_tables().build().expect("rocksdb"),
        om,
        rt,
    )
    .expect("factory")
}

/// Mainnet's rules with an empty genesis alloc, so the state is only the workload's.
fn chain() -> Arc<ChainSpec> {
    let genesis = alloy_genesis::Genesis { gas_limit: 30_000_000, ..Default::default() };
    Arc::new(ChainSpecBuilder::mainnet().genesis(genesis).build())
}

fn runtime() -> Runtime {
    RuntimeBuilder::new(RuntimeConfig::default()).build().expect("runtime")
}

// ---- gen: the state after r3_bench's fill ----
fn gen_db(dir: PathBuf, bloat: u64, p: &Params) {
    let t0 = Instant::now();
    let rt = runtime();
    let factory = open_factory(&dir, OverlayManager::default(), rt);
    let genesis = reth_db_common::init::init_genesis(&factory).expect("genesis");
    let g = p.g;
    // storages: owner -> sorted (slot, value)
    let mut owners: Vec<(B256, Vec<(B256, U256)>)> = Vec::new();
    let fill = p.ring.max(p.window);
    let mut non: HashMap<B256, U256> = HashMap::default();
    for i in 0..fill {
        non.insert(g.k32(1, i), g.v32(i));
        non.insert(g.k32(2, i % p.ring), U256::from_be_bytes(g.k32(3, i).0));
        if i >= p.window {
            non.remove(&g.k32(1, i - p.window));
        }
    }
    owners.push((g.non(), non.into_iter().collect()));
    let holders = p.holders;
    let toks: Vec<_> = (0..4u64)
        .map(|t| {
            std::thread::spawn(move || {
                // hot slots first so the dedup keeps them over a colliding bloat leaf
                let mut s: Vec<(B256, U256)> = Vec::with_capacity((bloat + holders) as usize);
                for h in 0..holders {
                    s.push((g.k32(10 + t, h), g.v32(h + 1)));
                }
                for j in 0..bloat {
                    s.push((g.k32(600 + t, j), g.v32(j ^ (t << 40))));
                }
                s.sort_by_key(|(k, _)| *k);
                s.dedup_by_key(|(k, _)| *k);
                (g.tok(t), s)
            })
        })
        .collect();
    for h in toks {
        owners.push(h.join().unwrap());
    }
    owners.sort_by_key(|(o, _)| *o);
    let mut accounts: Vec<(B256, Account)> = Vec::new();
    let own = Account { nonce: 1, balance: U256::ZERO, bytecode_hash: Some(g.code()) };
    for o in [g.tok(0), g.tok(1), g.tok(2), g.tok(3), g.non(), g.fee()] {
        accounts.push((o, own));
    }
    for j in 0..bloat / 4 {
        accounts.push((g.k32(500, j), Account { nonce: 0, balance: g.v32(j), bytecode_hash: None }));
    }
    accounts.sort_by_key(|(a, _)| *a);
    accounts.dedup_by_key(|(a, _)| *a);
    eprintln!("gen: generated in {:?}", t0.elapsed());
    {
        let provider = factory.database_provider_rw().unwrap();
        let tx = provider.tx_ref();
        let mut ac = tx.cursor_write::<tables::HashedAccounts>().unwrap();
        for (a, acc) in &accounts {
            ac.append(*a, acc).unwrap();
        }
        drop(ac);
        provider.commit().unwrap();
        // storage in transactions of at most 64M entries (MDBX's dirty-page limit)
        let mut n = 0u64;
        for (o, slots) in owners.iter_mut() {
            slots.sort_unstable_by_key(|(k, _)| *k);
            for part in slots.chunks(1 << 26) {
                let provider = factory.database_provider_rw().unwrap();
                let mut sc = provider.tx_ref().cursor_dup_write::<tables::HashedStorages>().unwrap();
                for (k, v) in part {
                    sc.append_dup(*o, StorageEntry { key: *k, value: *v }).unwrap();
                    n += 1;
                }
                drop(sc);
                provider.commit().unwrap();
            }
        }
        eprintln!("gen: {} accounts, {} slots written in {:?}", accounts.len(), n, t0.elapsed());
    }
    drop(owners);
    let provider = factory.database_provider_rw().unwrap();
    let (root, updates) = reth_trie_db::with_adapter!(provider, |A| {
        use reth_trie_db::DatabaseStateRoot;
        reth_trie::StateRoot::<
            reth_trie_db::DatabaseTrieCursorFactory<_, A>,
            reth_trie_db::DatabaseHashedCursorFactory<_>,
        >::from_tx(provider.tx_ref())
        .root_with_updates()
        .unwrap()
    });
    eprintln!("gen: root {root} in {:?}", t0.elapsed());
    provider.write_trie_updates(updates).unwrap();
    provider.commit().unwrap();
    std::fs::write(dir.join("h2h.root"), format!("{root}\n{bloat}\n{genesis}\n")).unwrap();
    println!(
        "sr_h2h gen bloat={bloat} accounts={} root={root} root8={} gen_s={:.1}",
        accounts.len(),
        root8(root),
        t0.elapsed().as_secs_f64()
    );
}

/// r3_bench prints the root's first 8 bytes as a little-endian u64.
fn root8(r: B256) -> u64 {
    u64::from_le_bytes(r.0[..8].try_into().unwrap())
}

// ---- per-thread CPU (schedstat ns) and memory ----
fn threads() -> Vec<(String, u64)> {
    let mut v = Vec::new();
    for e in std::fs::read_dir("/proc/self/task").unwrap().flatten() {
        let p = e.path();
        let comm = std::fs::read_to_string(p.join("comm")).unwrap_or_default().trim().to_string();
        let ns = std::fs::read_to_string(p.join("schedstat"))
            .ok()
            .and_then(|s| s.split_whitespace().next().map(|x| x.parse::<u64>().unwrap_or(0)))
            .unwrap_or(0);
        let tid = e.file_name().to_string_lossy().to_string();
        v.push((format!("{tid}:{comm}"), ns));
    }
    v
}

fn proc_cpu_ns() -> u64 {
    let mut ru: libc::rusage = unsafe { std::mem::zeroed() };
    unsafe { libc::getrusage(libc::RUSAGE_SELF, &mut ru) };
    let tv = |t: libc::timeval| t.tv_sec as u64 * 1_000_000_000 + t.tv_usec as u64 * 1000;
    tv(ru.ru_utime) + tv(ru.ru_stime)
}

fn thread_cpu_ns() -> u64 {
    let mut ts: libc::timespec = unsafe { std::mem::zeroed() };
    unsafe { libc::clock_gettime(libc::CLOCK_THREAD_CPUTIME_ID, &mut ts) };
    ts.tv_sec as u64 * 1_000_000_000 + ts.tv_nsec as u64
}

fn status_kib(key: &str) -> u64 {
    let s = std::fs::read_to_string("/proc/self/status").unwrap_or_default();
    for l in s.lines() {
        if let Some(r) = l.strip_prefix(key) {
            return r.trim().trim_end_matches("kB").trim().parse().unwrap_or(0)
        }
    }
    0
}

fn class(comm: &str) -> &'static str {
    let c = comm.split(':').nth(1).unwrap_or("");
    if c.starts_with("proof-strg") {
        "proof_storage"
    } else if c.starts_with("proof-acct") {
        "proof_account"
    } else if c.starts_with("cpu-") {
        "rayon_cpu"
    } else if c.starts_with("sparse") || c.contains("sparse") {
        "sparse_task"
    } else if c.contains("hashing") {
        "hashing_task"
    } else if c.starts_with("drop") {
        "drop"
    } else {
        "other"
    }
}

fn med(v: &mut [f64]) -> (f64, f64, f64) {
    v.sort_by(|a, b| a.partial_cmp(b).unwrap());
    let n = v.len();
    (v[(n.max(1) - 1) / 2], v[(n / 10) * 9 + (n % 10) * 9 / 10], v[n - 1])
}

fn run(dir: PathBuf, txs: u64, blocks: u64, warm: u64, pace_ms: u64, chunk: u64, p: &Params) {
    let rss_anon0 = status_kib("RssAnon:");
    if std::env::var("H2H_PRUNE_LOG").is_ok() {
        // reth's prune summary (nodes pruned, tries evicted) on stderr
        tracing_subscriber::fmt()
            .with_env_filter(tracing_subscriber::EnvFilter::new("trie::sparse=debug,engine::tree::payload_processor=off"))
            .with_writer(std::io::stderr)
            .with_ansi(false)
            .init();
    }
    let recorder = metrics_util::debugging::DebuggingRecorder::new();
    let snap = recorder.snapshotter();
    recorder.install().expect("recorder");
    let meta = std::fs::read_to_string(dir.join("h2h.root")).expect("run gen first");
    let mut ml = meta.lines();
    let mut prev_root: B256 = ml.next().unwrap().parse().unwrap();
    let bloat: u64 = ml.next().unwrap().parse().unwrap();
    let rt = runtime();
    let om = OverlayManager::<EthPrimitives>::default();
    let factory = open_factory(&dir, om.clone(), rt.clone());
    let genesis = factory.block_hash(0).unwrap().unwrap();
    let v2 = factory.cached_storage_settings().is_v2();
    let config = TreeConfig::default().with_has_enough_parallelism(true);
    let prune = std::env::var("H2H_PRUNE").is_ok_and(|v| v == "1");
    // H2H_PERSIST=T: reth's persistence cycle. Once more than T blocks are in memory, persist all
    // but the newest H2H_BUFFER (reth's persistence_threshold 50 and memory_block_buffer_target
    // 5), then prune the next block's trie at the oldest in-memory block, as the engine does.
    let persist_t: u64 = std::env::var("H2H_PERSIST").ok().and_then(|v| v.parse().ok()).unwrap_or(0);
    let buffer: u64 = std::env::var("H2H_BUFFER").ok().and_then(|v| v.parse().ok()).unwrap_or(5);
    let mut mem_blocks: std::collections::VecDeque<(u64, Arc<HashedPostState>, Arc<reth_trie::updates::TrieUpdates>)> =
        Default::default();
    let mut persisted: u64 = 0;
    let mut prune_next: Option<std::ops::Range<u64>> = None;
    let mut prunes = 0u64;
    let mut rss_samples: Vec<f64> = Vec::new();
    let mut persist_ms = 0f64;
    let strategy = DefaultStateRootStrategy::default();
    let g = p.g;
    let fill = p.ring.max(p.window);
    let mut i = fill;
    let mut x = g.seed;
    let toks: Vec<B256> = (0..4).map(|t| g.tok(t)).collect();
    let (non, fee) = (g.non(), g.fee());
    let mut lat = Vec::new();
    let mut exec_ns = 0u64;
    let (mut c0, mut m0, mut t0th, mut k0) = (0, 0, Vec::new(), Vec::new());
    let ntx = txs * blocks;
    for n in 0..warm + blocks {
        if n == warm {
            c0 = proc_cpu_ns();
            m0 = thread_cpu_ns();
            t0th = threads();
            k0 = keccak_count::snapshot();
        }
        let parent_header = SealedHeader::new(
            Header { number: n, state_root: prev_root, ..Default::default() },
            genesis,
        );
        let preserved = om.take_sparse_trie();
        let (mut handle, pending_rx) = strategy.spawn_state_root(
            &rt,
            OverlayStateProviderFactory::new(factory.clone(), om.overlay_builder(genesis)),
            StateRootTaskOptions::<EthPrimitives> {
                parent_header,
                preserved_sparse_trie: preserved,
                transaction_count: Some(txs as usize),
                gas_used: Some(txs * 30_000),
                config: &config,
                // H2H_PRUNE=1: prune after every block, keeping only the nodes it changed (what
                // reth does right after a persistence); default: never (between persistences)
                pending_sparse_trie_prune_blocks: if prune {
                    Some(Vec::new())
                } else {
                    prune_next.take().map(|r| {
                        prunes += 1;
                        // the in-memory chain, newest first (only numbers and hashes are read)
                        let mut b: Vec<_> = reth_chain_state::test_utils::TestBlockBuilder::eth()
                            .get_executed_blocks(r)
                            .collect();
                        b.reverse();
                        b
                    })
                },
            },
        );
        let stream = handle.take_hashed_update_stream();
        let te = Instant::now();
        let mut hs = HashedPostState::default();
        let put = |hs: &mut HashedPostState, o: B256, k: B256, v: U256| {
            hs.storages.entry(o).or_insert_with(HashedStorage::default).storage.insert(k, v);
        };
        let mut wb = 0u64;
        for k in 0..txs {
            put(&mut hs, non, g.k32(1, i), g.v32(i));
            put(&mut hs, non, g.k32(2, i % p.ring), U256::from_be_bytes(g.k32(3, i).0));
            if i >= p.window {
                put(&mut hs, non, g.k32(1, i - p.window), U256::ZERO);
            }
            i += 1;
            wb += 3;
            x = mix(x);
            let tok = x % 4;
            put(&mut hs, toks[tok as usize], g.k32(10 + tok, (x >> 8) % p.holders), g.v32(x >> 3));
            put(&mut hs, toks[tok as usize], g.k32(10 + tok, (x >> 24) % p.holders), g.v32(x >> 5));
            wb += 2;
            if (x >> 40) % 4 != 0 {
                put(&mut hs, toks[0], g.k32(10, (x >> 44) % p.holders), g.v32(x >> 7));
                wb += 1;
            }
            if (k + 1) % chunk == 0 {
                stream.on_hashed_state_update(std::mem::take(&mut hs));
            }
            if pace_ms != 0 && (k + 1) % 256 == 0 {
                let due = Duration::from_nanos((pace_ms * 1_000_000 / txs) * (k + 1));
                let el = te.elapsed();
                if el < due {
                    std::thread::sleep(due - el);
                }
            }
        }
        // fee writes; r3_bench numbers them by measured block
        let fb = n.wrapping_sub(warm);
        for f in 0..3u64 {
            put(&mut hs, fee, g.k32(300, f), g.v32(fb.wrapping_add(f)));
        }
        wb += 3;
        stream.on_hashed_state_update(hs);
        stream.finish();
        let tc = Instant::now();
        let out = handle.state_root().expect("state root");
        let l = tc.elapsed();
        prev_root = out.state_root;
        if prune {
            // persist the block (its hashed state and trie updates), as reth's persistence does
            // before a prune, off the measured threads' clock: the main thread is the producer
            let tp = Instant::now();
            let provider = factory.database_provider_rw().unwrap();
            provider.write_hashed_state(&HashedPostState::clone(&out.hashed_state).into_sorted()).unwrap();
            provider.write_trie_updates(reth_trie::updates::TrieUpdates::clone(&out.trie_updates)).unwrap();
            provider.commit().unwrap();
            persist_ms += tp.elapsed().as_secs_f64() * 1e3;
        }
        if persist_t > 0 {
            // block n + 1 (its nodes' epoch); persisted blocks leave memory, the rest stay
            let num = n + 1;
            mem_blocks.push_back((num, out.hashed_state.clone(), out.trie_updates.clone()));
            if num - persisted > persist_t {
                let tp = Instant::now();
                let upto = num - buffer;
                let provider = factory.database_provider_rw().unwrap();
                while mem_blocks.front().is_some_and(|b| b.0 <= upto) {
                    let (_, hs, tu) = mem_blocks.pop_front().unwrap();
                    provider.write_hashed_state(&HashedPostState::clone(&hs).into_sorted()).unwrap();
                    provider.write_trie_updates(reth_trie::updates::TrieUpdates::clone(&tu)).unwrap();
                }
                provider.commit().unwrap();
                persist_ms += tp.elapsed().as_secs_f64() * 1e3;
                persisted = upto;
                prune_next = Some(upto + 1..num + 1);
            }
        }
        publish_sparse_trie(&pending_rx, &om, genesis, prev_root);
        if n >= warm {
            rss_samples.push(status_kib("RssAnon:") as f64 / 1024.0);
        }
        drop(handle);
        if n >= warm {
            exec_ns += (tc - te).as_nanos() as u64;
            lat.push(l.as_secs_f64() * 1e3);
        }
        println!(
            "sr_h2h block={} warm={} writes={wb} root_ms={:.2} exec_ms={:.1} root8={}",
            n + 1,
            (n < warm) as u8,
            l.as_secs_f64() * 1e3,
            (tc - te).as_secs_f64() * 1e3,
            root8(prev_root)
        );
    }
    // wait for the last block's trie hand-off so its finalization counts
    if let Some(pre) = om.take_sparse_trie() {
        let _ = pre.into_trie_for(genesis);
    }
    let cpu = proc_cpu_ns() - c0 - (thread_cpu_ns() - m0);
    let t1th = threads();
    let mut by: std::collections::BTreeMap<&'static str, u64> = Default::default();
    let mut seen = 0u64;
    for (name, ns) in &t1th {
        if name.split(':').nth(1) == Some("sr-h2h") && name.starts_with(&format!("{}:", std::process::id())) {
            continue // the producer (main thread)
        }
        let before = t0th.iter().find(|(n0, _)| n0 == name).map(|x| x.1).unwrap_or(0);
        let d = ns.saturating_sub(before);
        *by.entry(class(name)).or_default() += d;
        seen += d;
    }
    by.insert("exited_or_untracked", cpu.saturating_sub(seen));
    if std::env::var("H2H_THREADS").is_ok() {
        for (name, ns) in &t1th {
            eprintln!("thread {name} cpu_ms={:.1}", *ns as f64 / 1e6);
        }
        for (name, c, b) in keccak_count::snapshot() {
            eprintln!("keccak {name} calls={c} bytes={b}");
        }
    }
    let k1 = keccak_count::snapshot();
    let mut kb: std::collections::BTreeMap<&'static str, (u64, u64)> = Default::default();
    for (name, calls, bytes) in &k1 {
        let (c0, b0) =
            k0.iter().find(|(n0, _, _)| n0 == name).map(|x| (x.1, x.2)).unwrap_or((0, 0));
        // the blocking pool's threads (the sparse-trie task and its storage jobs) have no std
        // name: reth names them through their comm only
        let cls = if name.starts_with('#') {
            "sparse_task"
        } else if name.starts_with("main#") {
            "producer"
        } else {
            class(&format!("0:{name}"))
        };
        let e = kb.entry(cls).or_default();
        e.0 += calls - c0;
        e.1 += bytes - b0;
    }
    let hashes: u64 = kb.iter().filter(|(k, _)| **k != "other" && **k != "producer").map(|(_, v)| v.0).sum();
    let (rm, p90, mx) = med(&mut lat);
    let us = |ns: u64| ns as f64 / 1e3 / ntx as f64;
    let mut line = format!(
        "sr_h2h R=reth bloat={bloat} prune={} v2={v2} txs={txs} blocks={blocks} warm={warm} chunk={chunk} pace_ms={pace_ms} root_ms_med={rm:.2} p90={p90:.2} max={mx:.2} exec_ns_tx={} cpu_us_tx={:.2} hashes_tx={:.2}",
        prune as u8,
        exec_ns / ntx,
        us(cpu),
        hashes as f64 / ntx as f64
    );
    for (k, v) in &by {
        line += &format!(" cpu_{k}={:.2}", us(*v));
    }
    for (k, v) in &kb {
        line += &format!(" keccak_{k}={:.2} kbytes_{k}={:.0}", v.0 as f64 / ntx as f64, v.1 as f64 / ntx as f64);
    }
    if prune || persist_t > 0 {
        line += &format!(" persist={persist_t} buffer={buffer} prunes={prunes} persist_ms_block={:.1}", persist_ms / (warm + blocks) as f64);
    }
    if !rss_samples.is_empty() {
        let (m, _, x) = med(&mut rss_samples);
        line += &format!(" rss_anon_run_min_mib={:.0} rss_anon_run_med_mib={m:.0} rss_anon_run_max_mib={x:.0}", rss_samples[0]);
    }
    line += &format!(
        " rss_anon_mib={} rss_anon_delta_mib={} rss_file_mib={} hwm_mib={} root8={} root={prev_root}",
        status_kib("RssAnon:") / 1024,
        status_kib("RssAnon:").saturating_sub(rss_anon0) / 1024,
        status_kib("RssFile:") / 1024,
        status_kib("VmHWM:") / 1024,
        root8(prev_root)
    );
    // proof and sparse-trie metrics the task records
    for (key, _, _, v) in snap.snapshot().into_vec() {
        let name = key.key().name().to_string();
        if !(name.contains("proof") || name.contains("sparse") || name.contains("multiproof")) {
            continue
        }
        let s = match v {
            metrics_util::debugging::DebugValue::Counter(c) => format!("{c}"),
            metrics_util::debugging::DebugValue::Gauge(g) => format!("{:.0}", g.into_inner()),
            metrics_util::debugging::DebugValue::Histogram(h) => {
                let n = h.len();
                let sum: f64 = h.iter().map(|x| x.into_inner()).sum();
                format!("n{n}:sum{sum:.4}")
            }
        };
        eprintln!("metric {name}{:?} = {s}", key.key().labels().collect::<Vec<_>>());
    }
    println!("{line}");
    drop(factory);
    let _ = B256Map::<u8>::default();
}

fn main() {
    let args: Vec<String> = std::env::args().collect();
    let mode = args.get(1).map(String::as_str).unwrap_or("");
    let dir = PathBuf::from(args.get(2).expect("DIR"));
    match mode {
        "gen" => {
            let bloat = arg(&args, 3, 0);
            let p = Params {
                ring: arg(&args, 4, 3_000_000),
                window: arg(&args, 5, 1_000_000),
                holders: arg(&args, 6, 2000),
                g: Gen { seed: arg(&args, 7, 1) },
            };
            gen_db(dir, bloat, &p)
        }
        "run" => {
            let p = Params {
                ring: arg(&args, 8, 3_000_000),
                window: arg(&args, 9, 1_000_000),
                holders: arg(&args, 10, 2000),
                g: Gen { seed: arg(&args, 11, 1) },
            };
            run(dir, arg(&args, 3, 40000), arg(&args, 4, 10), arg(&args, 5, 5), arg(&args, 6, 400), arg(&args, 7, 1).max(1), &p)
        }
        _ => {
            eprintln!("usage: sr-h2h gen DIR BLOAT [RING WINDOW HOLDERS SEED] | run DIR TXS BLOCKS WARM PACE_MS CHUNK [RING WINDOW HOLDERS SEED]");
            std::process::exit(2)
        }
    }
}
