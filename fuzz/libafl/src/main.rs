//! tl-fuzz: a LibAFL coverage-guided fuzzer for tempolang (tl0) fuzz harnesses.
//!
//! The targets are static tl0 ELFs linked with src-tl/tests/fuzz/fz_rt.tl. That
//! runtime speaks the AFL++ forkserver protocol (version 1) on fds 198/199;
//! the target's _start (TL_COV) attaches the coverage map (262144 8-bit
//! NeverZero hit counters) from the SysV shm id in __AFL_SHM_ID; fz_rt reads
//! test cases from the input file on its stdin (it offers no shared-memory
//! test cases, so the executor writes each case to that file) and, with
//! __AFL_PERSISTENT set, runs up to 1000 cases per child, SIGSTOPping itself
//! between them. Property violations are SIGABRT, tl0 traps SIGILL.
//!
//! The coverage map must be a SysV segment (_start shmats a numeric id), so
//! this driver uses libafl_bolts' UnixShMemProvider (shmget/shmat on Linux).

use std::{
    borrow::Cow,
    collections::{HashMap, HashSet},
    fs,
    io::Read,
    num::NonZeroUsize,
    os::unix::process::ExitStatusExt,
    path::{Path, PathBuf},
    process::{Command, Stdio},
    sync::atomic::{AtomicI32, Ordering},
    time::{Duration, Instant},
};

use clap::{Args, Parser, Subcommand, ValueEnum};
use libafl::{
    corpus::{Corpus, InMemoryCorpus, InMemoryOnDiskCorpus, OnDiskCorpus, Testcase},
    events::{
        ClientDescription, EventConfig, Launcher, LlmpRestartingEventManager, NopEventManager, SendExiting,
        SimpleEventManager,
    },
    executors::{Executor, ExitKind, HasObservers, StdChildArgs, forkserver::ForkserverExecutor},
    feedback_and_fast, feedback_or, feedback_or_fast,
    feedbacks::{
        CrashFeedback, Feedback, MaxMapFeedback, StateInitializer, TimeFeedback, TimeoutFeedback,
    },
    fuzzer::{Fuzzer, StdFuzzer},
    generators::RandBytesGenerator,
    inputs::{BytesInput, Input},
    monitors::{Monitor, MultiMonitor, tui::TuiMonitor},
    mutators::{
        HavocScheduledMutator, StdMOptMutator, Tokens, havoc_mutations, tokens_mutations,
    },
    observers::{CanTrack, HitcountsMapObserver, MapObserver, ObserversTuple, StdMapObserver, TimeObserver},
    schedulers::{
        IndexesLenTimeMinimizerScheduler, QueueScheduler, StdWeightedScheduler,
        powersched::PowerSchedule,
    },
    stages::{CalibrationStage, StdPowerMutationalStage},
    state::{HasCorpus, HasExecutions, HasMaxSize, HasSolutions, StdState},
    Error, HasMetadata,
};
use libafl_bolts::{
    HasLen, Named, StdTargetArgs,
    core_affinity::{CoreId, Cores},
    current_nanos,
    rands::StdRand,
    shmem::{ShMem, ShMemId, ShMemProvider, UnixShMem, UnixShMemProvider},
    tuples::{Handled, Merge, tuple_list},
};
use nix::sys::signal::Signal;

/// fz_rt's FZ_MAP: the coverage map size the target reports.
const MAP_SIZE: usize = 262_144;

type St = StdState<InMemoryOnDiskCorpus<BytesInput>, BytesInput, StdRand, OnDiskCorpus<BytesInput>>;

#[derive(Parser, Debug)]
#[command(
    name = "tl-fuzz",
    version,
    about = "LibAFL coverage-guided fuzzer for tempolang fuzz harnesses",
    long_about = "Fuzz a tl0 harness (static ELF linked with src-tl/tests/fuzz/fz_rt.tl).\n\n  tl-fuzz [fuzz] --target BIN --out DIR [options]\n  tl-fuzz repro --target BIN FILE...\n\nWithout a subcommand, 'fuzz' is assumed."
)]
struct Cli {
    #[command(subcommand)]
    cmd: Cmd,
}

#[derive(Subcommand, Debug)]
enum Cmd {
    /// Fuzz the target (the default).
    Fuzz(FuzzArgs),
    /// Run files through the target (plain spawn, input on stdin) and print how each exited.
    Repro(ReproArgs),
}

#[derive(ValueEnum, Clone, Copy, Debug)]
enum Schedule {
    Fast,
    Explore,
    Exploit,
    Coe,
    Lin,
    Quad,
}

impl Schedule {
    fn power(self) -> PowerSchedule {
        match self {
            Schedule::Fast => PowerSchedule::fast(),
            Schedule::Explore => PowerSchedule::explore(),
            Schedule::Exploit => PowerSchedule::exploit(),
            Schedule::Coe => PowerSchedule::coe(),
            Schedule::Lin => PowerSchedule::lin(),
            Schedule::Quad => PowerSchedule::quad(),
        }
    }
}

#[derive(Args, Debug, Clone)]
struct FuzzArgs {
    /// The harness binary.
    #[arg(long, short = 't')]
    target: PathBuf,
    /// Initial corpus directory (repeatable; read recursively).
    #[arg(long, short = 'i')]
    corpus: Vec<PathBuf>,
    /// Output directory: queue/, crashes/ (and cmin/ with --cmin-only).
    #[arg(long, short = 'o')]
    out: PathBuf,
    /// AFL-format dictionary (repeatable).
    #[arg(long, short = 'x')]
    dict: Vec<PathBuf>,
    /// Per-execution timeout in milliseconds.
    #[arg(long, default_value_t = 1000)]
    timeout_ms: u64,
    /// Cores to fuzz on, LibAFL syntax: "0-3", "0,2", "2" (core #2) or "all".
    /// Runs a broker and one client per core. Without it: one process, no broker.
    #[arg(long)]
    cores: Option<String>,
    /// Broker port for --cores.
    #[arg(long, default_value_t = 1337)]
    broker_port: u16,
    /// Persistent mode (__AFL_PERSISTENT): up to 1000 cases per forked child.
    #[arg(long)]
    persistent: bool,
    /// Maximum input length in bytes (the shared test case buffer size).
    #[arg(long, default_value_t = 65536)]
    max_len: usize,
    /// Stop after N fuzzer iterations (each fuzzes one scheduled corpus entry) per client.
    #[arg(long)]
    iterations: Option<u64>,
    /// RNG seed (client k uses seed + k); default: the clock.
    #[arg(long)]
    seed: Option<u64>,
    /// Show the LibAFL TUI instead of plain status lines.
    #[arg(long)]
    tui: bool,
    /// Only minimize the --corpus inputs into OUT/cmin (afl-cmin style) and exit.
    #[arg(long)]
    cmin_only: bool,
    /// Power schedule.
    #[arg(long, value_enum, default_value_t = Schedule::Fast)]
    schedule: Schedule,
    /// Use the MOpt mutation scheduler over havoc + token mutations.
    #[arg(long)]
    mopt: bool,
    /// Havoc stacks 2, 4, .. 2^P mutations per execution. LibAFL's default is
    /// 7; 3 (2 to 8 mutations) finds nested magic bytes much sooner in small inputs.
    #[arg(long, default_value_t = 3, value_parser = clap::value_parser!(u8).range(1..=7))]
    stack_pow: u8,
    /// Show the target's stdout/stderr (noisy; for debugging a harness).
    #[arg(long)]
    debug_child: bool,
    /// Extra arguments for the target (after --).
    #[arg(last = true)]
    target_args: Vec<String>,
}

#[derive(Args, Debug)]
struct ReproArgs {
    /// The harness binary.
    #[arg(long, short = 't')]
    target: PathBuf,
    /// Kill a run after this many milliseconds.
    #[arg(long, default_value_t = 10_000)]
    timeout_ms: u64,
    /// Inputs to run (files, or directories of files).
    #[arg(required = true)]
    files: Vec<PathBuf>,
}

fn main() {
    // "tl-fuzz --target ..." means "tl-fuzz fuzz --target ...".
    let mut argv: Vec<String> = std::env::args().collect();
    let first = argv.get(1).map(String::as_str);
    if !matches!(
        first,
        Some("fuzz" | "repro" | "help" | "-h" | "--help" | "-V" | "--version") | None
    ) {
        argv.insert(1, "fuzz".into());
    }
    let cli = Cli::parse_from(argv);
    let res = match cli.cmd {
        Cmd::Fuzz(a) => fuzz_main(a),
        Cmd::Repro(r) => repro(&r),
    };
    match res {
        Ok(()) | Err(Error::ShuttingDown) => {}
        Err(e) => {
            eprintln!("tl-fuzz: {e}");
            std::process::exit(1);
        }
    }
}

fn fuzz_main(mut a: FuzzArgs) -> Result<(), Error> {
    if !a.target.is_file() {
        return Err(Error::illegal_argument(format!("target {:?} is not a file", a.target)));
    }
    a.target = fs::canonicalize(&a.target)?;
    for d in &a.corpus {
        if !d.is_dir() {
            return Err(Error::illegal_argument(format!("corpus {d:?} is not a directory")));
        }
    }
    if a.max_len == 0 || a.max_len > 1_048_576 {
        return Err(Error::illegal_argument("--max-len must be 1..=1048576 (fz_rt's FZ_MAX_IN)"));
    }
    fs::create_dir_all(a.out.join("queue"))?;
    fs::create_dir_all(a.out.join("crashes"))?;
    a.out = fs::canonicalize(&a.out)?;

    if a.cmin_only {
        return cmin(&a);
    }
    match (&a.cores, a.tui) {
        (None, false) => single(&a, MultiMonitor::new(|s| println!("{s}"))),
        (None, true) => single(&a, TuiMonitor::builder().title("tl-fuzz").version(env!("CARGO_PKG_VERSION")).enhanced_graphics(true).build()),
        (Some(c), false) => launch(&a, c, MultiMonitor::new(|s| println!("{s}"))),
        (Some(c), true) => launch(&a, c, TuiMonitor::builder().title("tl-fuzz").version(env!("CARGO_PKG_VERSION")).enhanced_graphics(true).build()),
    }
}

/// Part of the objective: always true, and names each solution by how its
/// run ended, OUT/crashes/crash-<hash> or OUT/crashes/timeout-<hash>.
struct ExitKindNamer {
    last: ExitKind,
}

static NAMER: Cow<'static, str> = Cow::Borrowed("exit_kind_namer");

impl Named for ExitKindNamer {
    fn name(&self) -> &Cow<'static, str> {
        &NAMER
    }
}

impl<S> StateInitializer<S> for ExitKindNamer {}

impl<EM, I: Input, OT, S> Feedback<EM, I, OT, S> for ExitKindNamer {
    fn is_interesting(
        &mut self,
        _state: &mut S,
        _manager: &mut EM,
        _input: &I,
        _observers: &OT,
        exit_kind: &ExitKind,
    ) -> Result<bool, Error> {
        self.last = *exit_kind;
        Ok(true)
    }

    fn append_metadata(
        &mut self,
        _state: &mut S,
        _manager: &mut EM,
        _observers: &OT,
        testcase: &mut Testcase<I>,
    ) -> Result<(), Error> {
        let kind = match self.last {
            ExitKind::Crash => "crash",
            ExitKind::Timeout => "timeout",
            ExitKind::Oom => "oom",
            _ => "other",
        };
        let base = testcase.input().as_ref().map(|i| i.generate_name(None)).unwrap_or_default();
        *testcase.filename_mut() = Some(format!("{kind}-{base}"));
        Ok(())
    }
}

/// The forkserver's process group (LibAFL setsid()s it, so its pid), killed
/// when this process is stopped by a signal. LibAFL's own SIGINT handler
/// _exit()s without dropping the executor, which would leave the forkserver
/// and a SIGSTOPped persistent child (or a hung one) behind forever.
static FSRV_PGID: AtomicI32 = AtomicI32::new(0);

extern "C" fn on_stop_signal(_sig: libc::c_int) {
    let pg = FSRV_PGID.load(Ordering::SeqCst);
    // SAFETY: kill and _exit are async-signal-safe.
    unsafe {
        if pg > 0 {
            libc::kill(-pg, libc::SIGKILL);
        }
        // 100: LibAFL's CTRL_C_EXIT, which tells a restarting manager not to respawn.
        libc::_exit(100);
    }
}

/// Find the forkserver this process just spawned (a child that leads its
/// own process group) and kill its group on SIGINT/SIGTERM/SIGQUIT/SIGHUP.
fn guard_forkserver() {
    let me = std::process::id() as i32;
    let mut found = 0;
    if let Ok(rd) = fs::read_dir("/proc") {
        for e in rd.flatten() {
            let Some(pid) = e.file_name().to_str().and_then(|s| s.parse::<i32>().ok()) else {
                continue;
            };
            let Ok(stat) = fs::read_to_string(format!("/proc/{pid}/stat")) else { continue };
            let Some(rest) = stat.rfind(')').map(|i| &stat[i + 1..]) else { continue };
            let f: Vec<&str> = rest.split_whitespace().collect();
            if f.len() > 2 && f[1].parse::<i32>() == Ok(me) && f[2].parse::<i32>() == Ok(pid) {
                found = found.max(pid);
            }
        }
    }
    if found == 0 {
        return;
    }
    FSRV_PGID.store(found, Ordering::SeqCst);
    for sig in [libc::SIGINT, libc::SIGTERM, libc::SIGQUIT, libc::SIGHUP] {
        // SAFETY: installs a handler that only calls async-signal-safe functions.
        unsafe {
            let mut sa: libc::sigaction = std::mem::zeroed();
            sa.sa_sigaction = on_stop_signal as *const () as usize;
            libc::sigemptyset(&mut sa.sa_mask);
            libc::sigaction(sig, &sa, std::ptr::null_mut());
        }
    }
}

/// SysV shared memory for LLMP (broker, clients, state restorer) whose
/// segments are marked for removal as soon as they exist: Linux still lets
/// the other processes shmat them by id while one holds them, and none
/// leaks when a client is _exit()ed by Ctrl-C (LibAFL frees them only on drop).
#[derive(Clone, Debug, Default)]
struct AutoRmShMemProvider(UnixShMemProvider);

impl ShMemProvider for AutoRmShMemProvider {
    type ShMem = UnixShMem;

    fn new() -> Result<Self, Error> {
        Ok(Self(UnixShMemProvider::new()?))
    }

    fn new_shmem(&mut self, map_size: usize) -> Result<Self::ShMem, Error> {
        let m = self.0.new_shmem(map_size)?;
        shm_mark_removed(&m.id().to_string());
        Ok(m)
    }

    fn shmem_from_id_and_size(&mut self, id: ShMemId, size: usize) -> Result<Self::ShMem, Error> {
        self.0.shmem_from_id_and_size(id, size)
    }
}

/// Mark a SysV segment for removal once every process detached it. Linux
/// still lets processes shmat a marked segment by id, so the target can
/// attach it later, and nothing leaks when the fuzzer is killed.
fn shm_mark_removed(id: &str) {
    if let Ok(id) = id.parse::<i32>() {
        // SAFETY: plain syscall on an id we created.
        unsafe {
            libc::shmctl(id, libc::IPC_RMID, std::ptr::null_mut());
        }
    }
}

/// Everything one fuzzing client does, written as a macro so the same body
/// serves the single-process SimpleEventManager and the Launcher's
/// LlmpRestartingEventManager without spelling out LibAFL's trait bounds.
/// $core: Option<(CoreId, &Cores)>, $index: the client index for seeding.
macro_rules! fuzz_client {
    ($a:expr, $state:expr, $mgr:expr, $core:expr, $index:expr) => {{
        let a: &FuzzArgs = $a;
        let mut mgr = $mgr;
        let mut shmem_provider = UnixShMemProvider::new()?;
        let mut shmem = shmem_provider.new_shmem(MAP_SIZE)?;
        // SAFETY: each client is its own single-threaded process here.
        unsafe { shmem.write_to_env("__AFL_SHM_ID")? };
        let cov_id = shmem.id().to_string();
        let shmem_buf: &mut [u8] = &mut shmem;
        // SAFETY: shmem outlives the observer (both live until this block ends).
        let edges_observer = unsafe {
            HitcountsMapObserver::new(StdMapObserver::new("shared_mem", shmem_buf)).track_indices()
        };
        let time_observer = TimeObserver::new("time");
        let map_feedback = MaxMapFeedback::new(&edges_observer);
        let calibration = CalibrationStage::new(&map_feedback);
        let mut feedback = feedback_or!(map_feedback, TimeFeedback::new(&time_observer));
        // Keep a crash or timeout only when it also covers something new.
        let mut objective = feedback_and_fast!(
            feedback_and_fast!(
                feedback_or_fast!(CrashFeedback::new(), TimeoutFeedback::new()),
                MaxMapFeedback::with_name("mapfeedback_metadata_objective", &edges_observer)
            ),
            ExitKindNamer { last: ExitKind::Ok }
        );
        let seed = a.seed.map_or_else(current_nanos, |s| s.wrapping_add($index as u64));
        let mut state: St = match $state {
            Some(s) => s,
            None => StdState::new(
                StdRand::with_seed(seed),
                InMemoryOnDiskCorpus::new(a.out.join("queue"))?,
                OnDiskCorpus::new(a.out.join("crashes"))?,
                &mut feedback,
                &mut objective,
            )?,
        };
        // mutators grow inputs up to this (LibAFL's default is 1 MiB)
        state.set_max_size(a.max_len);
        if !state.has_metadata::<Tokens>() && !a.dict.is_empty() {
            let tokens = Tokens::new().add_from_files(&a.dict)?;
            println!("tl-fuzz: {} dictionary tokens", tokens.len());
            state.add_metadata(tokens);
        }
        let scheduler = IndexesLenTimeMinimizerScheduler::new(
            &edges_observer,
            StdWeightedScheduler::with_schedule(&mut state, &edges_observer, Some(a.schedule.power())),
        );
        let mut fuzzer = StdFuzzer::new(scheduler, feedback, objective);
        let mut executor = ForkserverExecutor::builder()
            .program(a.target.clone())
            .args(a.target_args.clone())
            .debug_child(a.debug_child)
            .shmem_provider(&mut shmem_provider)
            .coverage_map_size(MAP_SIZE)
            .max_input_size(a.max_len)
            .is_persistent(a.persistent)
            .timeout(Duration::from_millis(a.timeout_ms))
            // SIGKILL also ends a SIGSTOPped persistent child, which SIGTERM would not.
            .kill_signal(Signal::SIGKILL)
            .build(tuple_list!(time_observer, edges_observer))
            .map_err(|e| Error::illegal_state(format!(
                "starting the forkserver of {:?} failed (is it a fz_rt harness?): {e}", a.target)))?;
        shm_mark_removed(&cov_id);
        if let Ok(id) = std::env::var("__AFL_SHM_FUZZ_ID") {
            shm_mark_removed(&id);
        }
        guard_forkserver();

        if state.must_load_initial_inputs() {
            if !a.corpus.is_empty() {
                let loaded = match $core {
                    Some((id, cores)) => state.load_initial_inputs_multicore(
                        &mut fuzzer, &mut executor, &mut mgr, &a.corpus, &id, cores),
                    None => state.load_initial_inputs(&mut fuzzer, &mut executor, &mut mgr, &a.corpus),
                };
                if let Err(e) = loaded {
                    println!("tl-fuzz: loading the corpus failed: {e}");
                }
                println!("tl-fuzz: {} interesting inputs from the corpus", state.corpus().count());
            }
            if state.corpus().count() == 0 {
                let mut generator = RandBytesGenerator::new(NonZeroUsize::new(32.min(a.max_len)).unwrap());
                state.generate_initial_inputs_forced(&mut fuzzer, &mut executor, &mut generator, &mut mgr, 8)?;
                println!("tl-fuzz: no usable corpus, generated {} random inputs", state.corpus().count());
            }
        }

        macro_rules! run_stages {
            ($stages:expr) => {{
                let mut stages = $stages;
                match a.iterations {
                    Some(n) => {
                        fuzzer.fuzz_loop_for(&mut stages, &mut executor, &mut state, &mut mgr, n)?;
                        println!(
                            "tl-fuzz: done: {} execs, {} queue, {} crashes",
                            state.executions(), state.corpus().count(), state.solutions().count()
                        );
                        mgr.send_exiting()?;
                    }
                    None => fuzzer.fuzz_loop(&mut stages, &mut executor, &mut state, &mut mgr)?,
                }
            }};
        }
        if a.mopt {
            let mutator = StdMOptMutator::new(
                &mut state, havoc_mutations().merge(tokens_mutations()), a.stack_pow as usize, 5)?;
            run_stages!(tuple_list!(calibration, StdPowerMutationalStage::new(mutator)));
        } else {
            let mutator = HavocScheduledMutator::with_max_stack_pow(
                havoc_mutations().merge(tokens_mutations()), a.stack_pow as usize);
            run_stages!(tuple_list!(calibration, StdPowerMutationalStage::new(mutator)));
        }
        Ok::<(), Error>(())
    }};
}

fn single<MT: Monitor>(a: &FuzzArgs, monitor: MT) -> Result<(), Error> {
    let mgr = SimpleEventManager::new(monitor);
    fuzz_client!(a, None::<St>, mgr, None::<(CoreId, &Cores)>, 0usize)
}

fn launch<MT: Monitor + Clone>(a: &FuzzArgs, cores: &str, monitor: MT) -> Result<(), Error> {
    let cores = Cores::from_cmdline(cores)?;
    let shmem_provider = AutoRmShMemProvider::new()?;
    let log = a.out.join("clients.log");
    let log = log.to_string_lossy().into_owned();
    let mut run_client = |state: Option<St>,
                          mgr: LlmpRestartingEventManager<(), BytesInput, St, UnixShMem, AutoRmShMemProvider>,
                          client: ClientDescription| {
        fuzz_client!(a, state, mgr, Some((client.core_id(), &cores)), client.id())
    };
    let res = Launcher::builder()
        .shmem_provider(shmem_provider)
        .configuration(EventConfig::AlwaysUnique)
        .monitor(monitor)
        .run_client(&mut run_client)
        .cores(&cores)
        .broker_port(a.broker_port)
        // the TUI owns the terminal: client output goes to OUT/clients.log
        .stdout_file(if a.tui { Some(log.as_str()) } else { None })
        .build()
        .launch();
    match res {
        Ok(()) | Err(Error::ShuttingDown) => Ok(()),
        Err(e) => Err(e),
    }
}

/// afl-cmin: run every corpus input once, then keep, for every (edge,
/// hit-count bucket) pair, the smallest input that covers it.
fn cmin(a: &FuzzArgs) -> Result<(), Error> {
    let mut files = Vec::new();
    for d in &a.corpus {
        collect_files(d, &mut files)?;
    }
    if files.is_empty() {
        return Err(Error::illegal_argument("--cmin-only needs --corpus inputs"));
    }
    let mut shmem_provider = UnixShMemProvider::new()?;
    let mut shmem = shmem_provider.new_shmem(MAP_SIZE)?;
    // SAFETY: single-threaded here.
    unsafe { shmem.write_to_env("__AFL_SHM_ID")? };
    let cov_id = shmem.id().to_string();
    // SAFETY: shmem outlives the observer.
    let edges_observer =
        unsafe { HitcountsMapObserver::new(StdMapObserver::new("shared_mem", &mut *shmem)) };
    let edges = edges_observer.handle();
    let time_observer = TimeObserver::new("time");
    let mut feedback = MaxMapFeedback::new(&edges_observer);
    let mut objective = CrashFeedback::new();
    let mut state = StdState::new(
        StdRand::with_seed(0),
        InMemoryCorpus::<BytesInput>::new(),
        InMemoryCorpus::new(),
        &mut feedback,
        &mut objective,
    )?;
    let mut fuzzer = StdFuzzer::new(QueueScheduler::new(), feedback, objective);
    let mut mgr = NopEventManager::new();
    let mut executor = ForkserverExecutor::builder()
        .program(a.target.clone())
        .args(a.target_args.clone())
        .debug_child(a.debug_child)
        .shmem_provider(&mut shmem_provider)
        .coverage_map_size(MAP_SIZE)
        .max_input_size(a.max_len)
        .is_persistent(a.persistent)
        .timeout(Duration::from_millis(a.timeout_ms))
        .kill_signal(Signal::SIGKILL)
        .build(tuple_list!(time_observer, edges_observer))?;
    shm_mark_removed(&cov_id);
    if let Ok(id) = std::env::var("__AFL_SHM_FUZZ_ID") {
        shm_mark_removed(&id);
    }
    guard_forkserver();

    // per input: its size and its (edge << 3 | bucket) features
    let mut runs: Vec<(PathBuf, usize, Vec<u32>)> = Vec::new();
    let (mut crashes, mut timeouts) = (0usize, 0usize);
    for f in &files {
        let input = BytesInput::from_file(f)?;
        let len = input.len();
        executor.observers_mut().pre_exec_all(&mut state, &input)?;
        let kind = executor.run_target(&mut fuzzer, &mut state, &mut mgr, &input)?;
        executor.observers_mut().post_exec_all(&mut state, &input, &kind)?;
        match kind {
            ExitKind::Crash => {
                crashes += 1;
                println!("tl-fuzz cmin: {} crashes, left out", f.display());
                continue;
            }
            ExitKind::Timeout => {
                timeouts += 1;
                println!("tl-fuzz cmin: {} times out, left out", f.display());
                continue;
            }
            _ => {}
        }
        let map = executor.observers()[&edges].to_vec();
        let feats: Vec<u32> = map
            .iter()
            .enumerate()
            .filter(|(_, v)| **v != 0)
            .map(|(i, v)| ((i as u32) << 3) | v.trailing_zeros())
            .collect();
        runs.push((f.clone(), len, feats));
    }
    let mut best: HashMap<u32, usize> = HashMap::new();
    for (k, (_, len, feats)) in runs.iter().enumerate() {
        for &ft in feats {
            best.entry(ft).and_modify(|b| if *len < runs[*b].1 { *b = k }).or_insert(k);
        }
    }
    let mut order: Vec<u32> = best.keys().copied().collect();
    order.sort_unstable();
    let mut covered: HashSet<u32> = HashSet::new();
    let mut keep: Vec<usize> = Vec::new();
    for ft in order {
        if covered.contains(&ft) {
            continue;
        }
        let k = best[&ft];
        keep.push(k);
        covered.extend(runs[k].2.iter().copied());
    }
    let dir = a.out.join("cmin");
    fs::create_dir_all(&dir)?;
    let mut names = HashSet::new();
    for &k in &keep {
        let src = &runs[k].0;
        let mut name = src.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default();
        if !names.insert(name.clone()) {
            name = format!("{k}-{name}");
            names.insert(name.clone());
        }
        fs::copy(src, dir.join(&name))?;
    }
    println!(
        "tl-fuzz cmin: {} inputs, {} features, kept {} in {} ({} crashed, {} timed out)",
        files.len(),
        covered.len(),
        keep.len(),
        dir.display(),
        crashes,
        timeouts
    );
    Ok(())
}

fn collect_files(p: &Path, out: &mut Vec<PathBuf>) -> Result<(), Error> {
    if p.is_file() {
        out.push(p.to_path_buf());
        return Ok(());
    }
    let mut entries: Vec<PathBuf> = fs::read_dir(p)?.filter_map(|e| e.ok().map(|e| e.path())).collect();
    entries.sort();
    for e in entries {
        let hidden = e.file_name().is_some_and(|n| n.to_string_lossy().starts_with('.'));
        if hidden {
            continue; // LibAFL's .metadata / .lafl_lock files
        }
        if e.is_dir() {
            collect_files(&e, out)?;
        } else if e.is_file() {
            out.push(e);
        }
    }
    Ok(())
}

fn signal_name(sig: i32) -> String {
    Signal::try_from(sig).map_or_else(|_| format!("signal {sig}"), |s| format!("{s} ({sig})"))
}

/// Run each file through the target as a person would: plain spawn, the
/// file on stdin, no fuzzer env. Exit status 1 when any input crashed or
/// timed out.
fn repro(r: &ReproArgs) -> Result<(), Error> {
    let mut files = Vec::new();
    for f in &r.files {
        collect_files(f, &mut files)?;
    }
    let mut bad = 0usize;
    for f in &files {
        let mut child = Command::new(&r.target)
            .stdin(Stdio::from(fs::File::open(f)?))
            .stdout(Stdio::inherit())
            .stderr(Stdio::piped())
            .env_remove("__AFL_SHM_ID")
            .env_remove("__AFL_SHM_FUZZ_ID")
            .env_remove("__AFL_PERSISTENT")
            .spawn()?;
        let start = Instant::now();
        let deadline = start + Duration::from_millis(r.timeout_ms);
        let status = loop {
            if let Some(s) = child.try_wait()? {
                break Some(s);
            }
            if Instant::now() >= deadline {
                let _ = child.kill();
                let _ = child.wait();
                break None;
            }
            std::thread::sleep(Duration::from_millis(1));
        };
        let mut err = String::new();
        if let Some(mut e) = child.stderr.take() {
            let _ = e.read_to_string(&mut err);
        }
        let ms = start.elapsed().as_secs_f64() * 1000.0;
        let verdict = match status {
            None => {
                bad += 1;
                format!("TIMEOUT after {} ms", r.timeout_ms)
            }
            Some(s) => match (s.code(), s.signal()) {
                (_, Some(sig)) => {
                    bad += 1;
                    let what = match sig {
                        6 => " (property violation, fz_fail)",
                        4 => " (tl0 trap)",
                        11 => " (segfault)",
                        _ => "",
                    };
                    format!("CRASH {}{}", signal_name(sig), what)
                }
                (Some(c), None) => format!("exit {c}"),
                (None, None) => "unknown status".into(),
            },
        };
        println!("{}: {} [{:.1} ms]", f.display(), verdict, ms);
        for line in err.lines() {
            println!("    stderr: {line}");
        }
    }
    if bad > 0 {
        std::process::exit(1);
    }
    Ok(())
}
