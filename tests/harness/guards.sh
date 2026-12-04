#!/bin/sh
# The bench harness's refusals (docs/BUGS.md, the harness rows): each case
# puts back the misconfiguration a past result rested on and checks the
# harness now refuses it, without a bench box (fake validator ELFs packed
# by scripts/harness/pack.sh).
#
#   inline_root   a bench bundle packed without FULL_R3=1 roots inline on
#                 the leader; xe_box.sh run refuses it (and a run without
#                 TL_FULL_R3=1), and the bundle's front refuses TL_FULL_R3=1
#   self_verify   a verify whose verifier is the producer's build, or roots
#                 with the producer's engine (r3 both: a bug in r3 roots
#                 both chains the same wrong way), is refused
#   bench_self    scripts/node-build/bench.sh CHECK=1 refuses a checker
#                 that roots with the builder's engine (r3 both)
#   bench_chain   bench.sh CHECK=1 refuses a chain to import whose block
#                 hashes are not the timed run's H lines (a kept block that
#                 differs, fake builder and validator in BENCH_BIN), and takes
#                 one that is; the builder runs once, in keep mode (chain 2)
#   doc_cut       scripts/lint-tree.sh refuses docs/REAL_STATE.md rewritten
#                 from a cut-off copy (its tail lost, as e28baa34 and
#                 a433e0cd8 did) and a committed merge conflict marker
#   doc_append    lint-tree.sh refuses rows appended after a doc's end
#                 line, and --fix moves them above it
#   generic_env   lint-tree.sh refuses a script that takes ONLY or BIN from
#                 the environment (3814e95c, aa9a8fe0, 1967b171)
#   preflight     scripts/gate-preflight.sh names a missing host tool
#                 (perl) before any test runs (cb83d066), and core needs
#                 xxd (its bugrev cases rerun xe tests that dump bytes),
#                 and evm and the default groups (which run evm) need bc
#   unverified    show labels a row's tx/s UNVERIFIED when its chain did not
#                 import all_ok (a verifier import failure), SELF when only
#                 a self-check passed, INLINE for an inline-root leader
#   pack_owner    xe_box.sh pack into a directory it cannot write (a root
#                 setup's $SD, as the first Rust replay run found) is
#                 refused up front with the fix, not a bare write error
#   memrule       INVALID(mem) is an oom or oom_kill in memory.events, or
#                 anon+shmem at 90% of memory.max or more, never page cache
#                 meeting memory.max: show and rescore on fake rows (cache
#                 only with max events valid, oom_kill invalid, anon+shmem
#                 92% invalid, 80% with max events valid, a row without
#                 samples "no samples, rerun", one rescored from its samples);
#                 mio_sum.py gives each row rescore's verdict ("cap-bound"
#                 for a valid row with max events) and prints the counts
#   d3verify      d3run's disk3 self-check (VERIFY_STATE=disk3): d3run hands
#                 verify disk3's bundle, not the full one (whose F line on the
#                 v2 import failed "state file ... fail 12", exit 63, after
#                 the Rust replay); a full verifier is refused up front; with
#                 a stub Rust replay that leaves a process holding the import
#                 for a second, the self-check waits for it and passes (and
#                 VERIFY_SETTLE=0 refuses, naming it); the validator runs
#                 under env -i (no TL_* from the run), with VERIFY_ENV's
#                 words, and verify prints the command it ran
#   clockgate     the clock gate fails closed: turbostat output without a
#                 Bzy_MHz column (no msr module, not root), with a CPU of
#                 0-7 missing, or with every CPU at exactly TSC_MHz records
#                 no gate_mhz and the row is INVALID(clock:no Bzy_MHz ...)
#                 in show and rescore, and xe_box.sh gate exits 1; a real
#                 reading records its lowest CPU, and one below GATE_MIN is
#                 INVALID(clock)
#   d3devnet      the bench box's devnet (scripts/mixnet/up.sh, the
#                 validator launcher, val-input.sh) on a disk3 validator: a
#                 fake one (disk3's message, so up.sh takes it for disk3; it
#                 stops, 89, as disk3 does, on a node input without an F
#                 line) in 4 slots must each start on its own datadir v2
#                 (Store Format 3, state.v2 there: the input's last line
#                 "F <its state.v2>") made before any started, with the v2
#                 defaults the packed disk3 front (scripts/harness/tempo)
#                 exports with --trusted-peers; canary: TL_STATE=full gives
#                 no datadir and the fake stops 89, as main's launcher did;
#                 a pipelined bundle (bin/PIPE) gets TL_PIPE only as the
#                 caller set it (unset stays off), its startup line says it
#
# usage: sh tests/harness/guards.sh [CASE...]   prints PASS/FAIL harness/CASE
set -u
cd "$(dirname "$0")/../.."
T=$(mktemp -d "${TMPDIR:-/tmp}/guards.XXXXXX")
trap 'rm -rf "$T"' EXIT INT TERM
fail=0
pass() { echo "PASS harness/$1"; }
bad() { echo "FAIL harness/$1: $2"; fail=1; }
want() { case " ${CASES:-} " in "  "|*" $1 "*) return 0 ;; esac; return 1; }
CASES="$*"
# two fake validators: one linking state_r3.tl's r3 (its message), one not
printf '\177ELF fake validator, r3: state_full: r3 roots, workers \n' > "$T/elf_r3"
printf '\177ELF fake validator, inline roots\n' > "$T/elf_mem"
printf '\177ELF another fake validator, r3: state_full: r3 roots, workers \n' > "$T/elf_r3b"
for x in r3 mem r3b; do
  STATE_FILES=xe sh scripts/harness/pack.sh "$T/b_$x" "$T/elf_$x" > "$T/pack_$x.log" 2>&1 || { bad pack "pack.sh $x: $(tail -1 "$T/pack_$x.log")"; exit 1; }
done
X="bash scripts/engine/xe_box.sh"
if want inline_root; then
  ok=1
  head -c 4096 "$T/b_r3" | grep -q '^# tempolang-bundle: state_files=xe root=r3 elf=' || { ok=0; bad inline_root "pack.sh did not stamp root=r3"; }
  head -c 4096 "$T/b_mem" | grep -q '^# tempolang-bundle: state_files=xe root=mpt_mem elf=' || { ok=0; bad inline_root "pack.sh did not stamp root=mpt_mem"; }
  # the incident: a bundle packed without FULL_R3=1, run with TL_FULL_R3=1
  if SD=$T/sd $X run t1 "$T/b_mem" TL_FULL_R3=1 > "$T/o1" 2>&1; then ok=0; bad inline_root "run took an inline-root bundle"
  elif ! grep -q 'roots inline on the leader' "$T/o1"; then ok=0; bad inline_root "run refused, but not for its root: $(head -c 200 "$T/o1")"; fi
  # an r3 bundle run without TL_FULL_R3=1 roots inline too
  if $X guard-run "$T/b_r3" > "$T/o2" 2>&1; then ok=0; bad inline_root "guard-run took a run without TL_FULL_R3=1"; fi
  [ "$($X guard-run "$T/b_r3" TL_FULL_R3=1 2> /dev/null)" = r3 ] || { ok=0; bad inline_root "guard-run refused the bench's own config"; }
  [ "$(ROOT_INLINE=1 $X guard-run "$T/b_mem" 2> /dev/null)" = mpt_mem ] || { ok=0; bad inline_root "ROOT_INLINE=1 did not let an inline-root row through"; }
  # an unstamped (old) bundle is refused
  printf '#!/bin/sh\n' > "$T/b_old"
  if $X guard-run "$T/b_old" TL_FULL_R3=1 > /dev/null 2>&1; then ok=0; bad inline_root "guard-run took a bundle with no root line"; fi
  # the front itself: TL_FULL_R3=1 on an mpt_mem bundle stops before the node
  if TL_FULL_R3=1 TL_BUNDLE_DIR=$T/unpack "$T/b_mem" node --datadir "$T/none" > "$T/o3" 2>&1; then ok=0; bad inline_root "the front ran TL_FULL_R3=1 on an inline-root bundle"
  elif ! grep -q 'this bundle roots inline' "$T/o3"; then ok=0; bad inline_root "the front stopped, but not for its root: $(head -c 300 "$T/o3")"; fi
  [ $ok = 0 ] || pass "inline_root (run, guard-run, the front)"
fi
if want self_verify; then
  ok=1
  # the producer's own bundle as its verifier
  if $X guard-verify "$T/b_r3" r3 "$T/b_r3" > "$T/v1" 2>&1; then ok=0; bad self_verify "a verifier that is the producer's build passed"
  elif ! grep -q "the producer's own build" "$T/v1"; then ok=0; bad self_verify "refused for another reason: $(cat "$T/v1")"; fi
  # another build, but rooting with r3 like the producer: a producer that
  # roots inline is verified by an r3 verifier; two inline ones share mpt_mem
  if $X guard-verify "$T/b_mem" mpt_mem "$T/b_mem" > /dev/null 2>&1; then ok=0; bad self_verify "an inline producer verified by itself passed"; fi
  [ "$($X guard-verify "$T/b_mem" mpt_mem "$T/b_r3" 2> /dev/null)" = TL_FULL_R3=1 ] || { ok=0; bad self_verify "an inline producer is not verified with r3"; }
  # the bench's case: an r3 producer, verified by another build with mpt_mem
  [ "$($X guard-verify "$T/b_r3" r3 "$T/b_r3b" 2> /dev/null)" = TL_FULL_R3=0 ] || { ok=0; bad self_verify "an r3 producer is not verified with TL_FULL_R3=0"; }
  # VERIFY_SELF=1: a self-check, exit 2
  VERIFY_SELF=1 $X guard-verify "$T/b_r3" r3 "$T/b_r3" > /dev/null 2>&1; [ $? = 2 ] || { ok=0; bad self_verify "VERIFY_SELF=1 did not mark a self-check"; }
  [ $ok = 0 ] || pass "self_verify (own build, same engine, VERIFY_SELF)"
fi
if want bench_self; then
  if CHECK=1 FULL_R3=1 VR3=1 W=$T/bw sh scripts/node-build/bench.sh > "$T/bs" 2>&1; then bad bench_self "CHECK ran a checker with the builder's own r3"
  elif grep -q "CHECK refused: the importing validator would root with r3" "$T/bs"; then pass "bench_self (CHECK with a checker on r3)"
  else bad bench_self "refused for another reason: $(head -c 200 "$T/bs")"; fi
fi
if want bench_chain; then
  ok=1; F=$T/bc; mkdir -p "$F"
  # fakes: keys and load sign nothing; nb's one run (argument 5, chain,
  # must be 2: keep) prints H lines, RESULT, then the kept B/R lines, whose
  # block 2 is BC_B2's; val (and val-mm, the mpt_mem checker) reports
  # catching up to the last B line it read
  printf '#!/bin/sh\necho "k $1 0x0000000000000000000000000000000000000000"\n' > "$F/keys"
  printf '#!/bin/sh\ncat > /dev/null; echo "X 0 0 0x02"\n' > "$F/load"
  cat > "$F/nb" << 'EOF'
#!/bin/sh
cat > /dev/null
h1=0x1111111111111111111111111111111111111111111111111111111111111111
h2=0x2222222222222222222222222222222222222222222222222222222222222222
[ "$5" = 2 ] || { echo "fake nb: chain $5, not 2" >&2; exit 9; }
echo "H 1 $h1"; echo "H 2 $h2"; echo "RESULT fake"
echo "B 0 0x0000000000000000000000000000000000000000000000000000000000000000 0"; echo "R 0x00"
echo "B 1 $h1 0"; echo "R 0x01"; echo "B 2 ${BC_B2:-$h2} 0"; echo "R 0x02"
EOF
  cat > "$F/val" << 'EOF'
#!/bin/sh
awk '$1 == "B" { n = $2; h = substr($3, 3) } END { print "node: caught up to", n, h }'
EOF
  cp "$F/val" "$F/val-mm"
  chmod +x "$F/keys" "$F/load" "$F/nb" "$F/val" "$F/val-mm"
  b() { CHECK=1 BENCH_BIN=$F W=$T/bcw ACCOUNTS=2 PER=1 SIGNERS=1 sh scripts/node-build/bench.sh; }
  if BC_B2=0x3333333333333333333333333333333333333333333333333333333333333333 b > "$T/bc1" 2>&1; then ok=0; bad bench_chain "CHECK imported a chain whose block 2 is not the measured one"
  elif ! grep -q 'bench: CHECK refused: the chain to import is not the measured one: block 2 is 0x3333.* in the imported chain, 0x2222.* in the measured run (tips: imported 2, measured 2)' "$T/bc1"; then ok=0; bad bench_chain "refused for another reason: $(grep -v '^bench: input' "$T/bc1" | head -c 300)"; fi
  b > "$T/bc2" 2>&1 && grep -q '^RESULT check all_ok=1 blocks=2 ' "$T/bc2" || { ok=0; bad bench_chain "CHECK did not take the measured chain: $(head -c 300 "$T/bc2")"; }
  [ $ok = 0 ] || pass "bench_chain (CHECK imports only the measured chain)"
fi
if want doc_cut; then
  ok=1; L=$T/lt; mkdir -p "$L/docs" "$L/tests"
  for f in docs/REAL_STATE.md docs/EXEC_ENGINE.md docs/ARCHITECTURE.md docs/BUGS.md docs/TYPES_LEDGER.md; do cp "$f" "$L/$f"; done
  sh scripts/lint-tree.sh "$L" > /dev/null 2>&1 || { ok=0; bad doc_cut "the lint refused the tree's own docs"; }
  n=$(wc -l < docs/REAL_STATE.md); head -n $((n - 520)) docs/REAL_STATE.md > "$L/docs/REAL_STATE.md"; echo "Measured (dev-georgios, " >> "$L/docs/REAL_STATE.md"
  if sh scripts/lint-tree.sh "$L" > "$T/lc" 2>&1; then ok=0; bad doc_cut "a REAL_STATE.md without its last 520 lines passed"
  elif ! grep -q 'docs/REAL_STATE.md has no end line' "$T/lc"; then ok=0; bad doc_cut "refused for another reason: $(head -c 200 "$T/lc")"; fi
  cp docs/REAL_STATE.md "$L/docs/REAL_STATE.md"
  printf 'a\n<<<<<<< HEAD\nb\n=======\nc\n>>>>>>> topic\n' > "$L/tests/p384.sh"
  if sh scripts/lint-tree.sh "$L" > "$T/lm" 2>&1; then ok=0; bad doc_cut "a merge conflict marker passed"
  elif ! grep -q 'merge conflict markers in: tests/p384.sh' "$T/lm"; then ok=0; bad doc_cut "markers refused for another reason: $(head -c 200 "$T/lm")"; fi
  [ $ok = 0 ] || pass "doc_cut (a cut-off REAL_STATE.md, a merge marker)"
fi
if want doc_append; then
  # rows appended after docs/TYPES_LEDGER.md's end line (8202b934 on):
  # refused with where to put them, and --fix moves them above it
  ok=1; L=$T/la; mkdir -p "$L/docs"
  for f in docs/REAL_STATE.md docs/EXEC_ENGINE.md docs/ARCHITECTURE.md docs/BUGS.md docs/TYPES_LEDGER.md; do cp "$f" "$L/$f"; done
  printf '| a lane row appended at the end of the file |\n' >> "$L/docs/TYPES_LEDGER.md"
  if sh scripts/lint-tree.sh "$L" > "$T/la1" 2>&1; then ok=0; bad doc_append "a row after the ledger's end line passed"
  elif ! grep -q 'docs/TYPES_LEDGER.md has 1 lines after its end line .*add new rows and sections above the end line' "$T/la1"; then ok=0; bad doc_append "refused for another reason: $(head -c 200 "$T/la1")"; fi
  sh scripts/lint-tree.sh --fix "$L" > /dev/null 2>&1
  sh scripts/lint-tree.sh "$L" > /dev/null 2>&1 && grep -q '^| a lane row appended' "$L/docs/TYPES_LEDGER.md" || { ok=0; bad doc_append "--fix did not move the row above the end line"; }
  [ $ok = 0 ] || pass "doc_append (a row after the end line, and --fix)"
fi
if want generic_env; then
  # 3814e95c: tests/node/xe_m1/run.sh took its inputs from ONLY, test.sh's
  # test selector; aa9a8fe0: the tlnet scripts ran a bare BIN
  ok=1; L=$T/ge; mkdir -p "$L/docs" "$L/tests/node/xe_m1" "$L/tests/node/tlnet"
  for f in docs/REAL_STATE.md docs/EXEC_ENGINE.md docs/ARCHITECTURE.md docs/BUGS.md docs/TYPES_LEDGER.md; do cp "$f" "$L/$f"; done
  printf 'set -eu\nINPUTS=\044{ONLY:-all}\n' > "$L/tests/node/xe_m1/run.sh"
  if sh scripts/lint-tree.sh "$L" > "$T/ge1" 2>&1; then ok=0; bad generic_env "a script reading ONLY passed"
  elif ! grep -q 'takes a generic name from the environment.*tests/node/xe_m1/run.sh' "$T/ge1"; then ok=0; bad generic_env "refused for another reason: $(head -c 200 "$T/ge1")"; fi
  rm "$L/tests/node/xe_m1/run.sh"; printf 'V=\044{BIN:-./sx_validator_full}\n' > "$L/tests/node/tlnet/rpc.sh"
  if sh scripts/lint-tree.sh "$L" > "$T/ge2" 2>&1; then ok=0; bad generic_env "a script reading BIN passed"; fi
  [ $ok = 0 ] || pass "generic_env (ONLY, BIN from the environment)"
fi
if want preflight; then
  # cb83d066: test.sh checked only jq, so a host without perl failed far
  # from the cause; gate-preflight.sh names what a group needs first
  P=$T/pf; mkdir -p "$P"
  for t in sh bash jq awk tar sed mktemp git python3 xxd sha256sum cat head; do x=$(command -v $t) && ln -sf "$x" "$P/$t"; done
  if PATH=$P sh scripts/gate-preflight.sh core > "$T/pf.out" 2>&1; then bad preflight "a host without perl passed the preflight"
  elif grep -q '^needs perl' "$T/pf.out"; then pass "preflight (a host without perl)"
  else bad preflight "refused for another reason: $(head -c 200 "$T/pf.out")"; fi
  # core runs bugrev, whose xe cases rerun tests that need xxd: a host
  # without it failed one case (the preflight inside that case's test.sh)
  # instead of core's own preflight
  P=$T/pfx; mkdir -p "$P"
  for t in sh bash jq perl awk tar sed mktemp git python3 sha256sum cat head; do x=$(command -v $t) && ln -sf "$x" "$P/$t"; done
  if PATH=$P sh scripts/gate-preflight.sh core > "$T/pfx.out" 2>&1; then bad preflight "a host without xxd passed core's preflight"
  elif grep -q '^needs xxd' "$T/pfx.out"; then pass "preflight (core on a host without xxd)"
  else bad preflight "core refused for another reason: $(head -c 200 "$T/pfx.out")"; fi
  # a host shell that answers xxd itself (a function from BASH_ENV, as a
  # tool shell's startup file can define) passed command -v: the preflight
  # takes only an executable file, so a stand-in is refused as missing
  printf 'xxd() { cat; }\n' > "$T/pfs.env"
  if PATH=$P BASH_ENV=$T/pfs.env bash scripts/gate-preflight.sh core > "$T/pfs.out" 2>&1; then bad preflight "core's preflight took a shell function for xxd"
  elif grep -q '^needs xxd' "$T/pfs.out" && grep -q '^note: xxd resolves to "xxd"' "$T/pfs.out"; then pass "preflight (core with xxd a shell function, not a file)"
  else bad preflight "core refused a function xxd for another reason: $(head -c 200 "$T/pfs.out")"; fi
  # the default groups run evm, which sums with bc: a host without it
  # passed the default preflight and failed evm's row instead
  P=$T/pfb; mkdir -p "$P"
  for t in sh bash jq perl awk tar sed mktemp git python3 xxd sha256sum curl cat head; do x=$(command -v $t) && ln -sf "$x" "$P/$t"; done
  for g in evm ""; do
    if PATH=$P sh scripts/gate-preflight.sh "$g" > "$T/pfb.out" 2>&1; then bad preflight "a host without bc passed the preflight of GROUP='$g'"
    elif grep -q '^needs bc' "$T/pfb.out"; then pass "preflight (GROUP='$g' on a host without bc)"
    else bad preflight "GROUP='$g' refused for another reason: $(head -c 200 "$T/pfb.out")"; fi
  done
  # a host whose conntrack table holds 1024 entries dropped xe's loopback
  # RPC bursts, and the tests timed out far from the cause: the RPC groups
  # refuse a table under 65536, the others do not read it
  echo 1024 > "$T/ct_max"
  for g in xe node tlnet ""; do
    if CONNTRACK_MAX_FILE=$T/ct_max sh scripts/gate-preflight.sh "$g" > "$T/pfc.out" 2>&1; then bad preflight "a 1024-entry conntrack table passed the preflight of GROUP='$g'"
    elif grep -q '^needs nf_conntrack_max: it is 1024.*sysctl -w net.netfilter.nf_conntrack_max=262144' "$T/pfc.out"; then pass "preflight (GROUP='$g' with nf_conntrack_max 1024)"
    else bad preflight "GROUP='$g' refused for another reason: $(head -c 200 "$T/pfc.out")"; fi
  done
  echo 262144 > "$T/ct_max"
  if CONNTRACK_MAX_FILE=$T/ct_max sh scripts/gate-preflight.sh xe > "$T/pfc.out" 2>&1; then pass "preflight (GROUP='xe' with nf_conntrack_max 262144)"
  else bad preflight "nf_conntrack_max 262144 refused: $(head -c 200 "$T/pfc.out")"; fi
  echo 1024 > "$T/ct_max"
  if CONNTRACK_MAX_FILE=$T/ct_max sh scripts/gate-preflight.sh evm > "$T/pfc.out" 2>&1 || ! grep -q nf_conntrack "$T/pfc.out"; then pass "preflight (GROUP='evm' does not read nf_conntrack_max)"
  else bad preflight "GROUP='evm' refused for the conntrack table: $(head -c 200 "$T/pfc.out")"; fi
fi
if want unverified; then
  ok=1; mkdir -p "$T/sd/results"
  printf '{"metric":"tps","value":78114}\n{"metric":"import_ok","value":0}\n{"metric":"import_self","value":0}\n' > "$T/sd/results/a.jsonl"
  printf '{"metric":"tps","value":81291}\n{"metric":"import_ok","value":1}\n{"metric":"import_self","value":1}\n' > "$T/sd/results/b.jsonl"
  printf '{"metric":"root_inline","value":1}\n{"metric":"tps","value":67000}\n{"metric":"import_ok","value":1}\n{"metric":"import_self","value":0}\n' > "$T/sd/results/c.jsonl"
  printf '{"metric":"tps","value":105257}\n{"metric":"import_ok","value":1}\n{"metric":"import_self","value":0}\n' > "$T/sd/results/d.jsonl"
  SD=$T/sd $X show a b c d > "$T/s" 2>&1
  grep -q '^a tps=UNVERIFIED:78114 ' "$T/s" || { ok=0; bad unverified "a failed import's tx/s not UNVERIFIED: $(grep '^a ' "$T/s")"; }
  grep -q '^b tps=SELF:81291 ' "$T/s" || { ok=0; bad unverified "a self-check's tx/s not SELF: $(grep '^b ' "$T/s")"; }
  grep -q '^c tps=INLINE:67000 ' "$T/s" || { ok=0; bad unverified "an inline-root row not INLINE: $(grep '^c ' "$T/s")"; }
  grep -q '^d tps=TL_ONLY:105257 ' "$T/s" || { ok=0; bad unverified "a row only tempolang imported not TL_ONLY: $(grep '^d ' "$T/s")"; }
  [ $ok = 0 ] || pass "unverified (UNVERIFIED, SELF, INLINE, TL_ONLY)"
fi
if want rustreplay; then
  # verify's Rust replay with fakes (no box): a tempo-reth stub, a
  # rust_replay.sh stub copying the result.json RRF names, a node log that
  # finalized block 5; only Rust's replay of all 5 blocks prints tps=N
  ok=1; S=$T/rr; mkdir -p "$S/results" "$S/bin" "$S/bloat1gf/node-devnet"
  printf '#!/bin/sh\necho "Tempo Version: 0.0.0-fake"\n' > "$S/bin/tempo-reth"
  printf '#!/bin/sh\n# tempolang-bundle: elf=0123 root=r3\nexit 0\n' > "$S/bin/tl"
  printf '#!/bin/sh\nmkdir -p "$4"; [ -z "${RRF:-}" ] || cp "$RRF" "$4/result.json"; [ -n "${RRF:-}" ] && grep -q "all_ok.:true" "$RRF"\n' > "$S/bin/rr.sh"
  chmod +x "$S/bin/tempo-reth" "$S/bin/tl" "$S/bin/rr.sh"
  echo '{}' > "$S/bloat1gf/node-devnet/genesis.json"; echo 'F 1 0xaaaa n=5' > "$S/node.log"
  rres() { printf '{"all_ok":%s,"accepted":%s,"blocks":%s,"first_bad":%s,"field":"%s","chain_tip_hash":"%s","wall_s":1,"rust_version":"fake"}\n' "$@" > "$S/$1.$2.$3.json"; echo "$S/$1.$2.$3.json"; }
  for t in tlonly zero bad good nobin; do
    echo x > "$S/results/$t.store"; echo "$S/node.log" > "$S/results/$t.logname"; echo '{"metric":"tps","value":120000}' > "$S/results/$t.jsonl"
  done
  rv() { t=$1; shift; env SD=$S VERIFY_TL=0 VERIFY_RETH=$S/bin/tempo-reth VERIFY_RR=$S/bin/rr.sh "$@" $X verify "$t" > "$T/rv.$t" 2>&1; }
  # 1. a tempolang-only import: a tempolang bundle in Rust's place, and no
  # Rust binary, are refused; VERIFY_TL_ONLY=1 with VERIFY_TL=0 has no
  # verifier left; a row only tempolang imported prints TL_ONLY
  if rv tlonly VERIFY_RETH=$S/bin/tl; then ok=0; bad rustreplay "a tempolang bundle as the Rust verifier passed"
  elif ! grep -q "refused: $S/bin/tl is a tempolang bundle, not Rust tempo" "$T/rv.tlonly"; then ok=0; bad rustreplay "bundle refused for another reason: $(head -c 200 "$T/rv.tlonly")"; fi
  if rv nobin VERIFY_RETH=$S/bin/none; then ok=0; bad rustreplay "a verify without Rust passed"
  elif ! grep -q "refused: no Rust tempo-reth at $S/bin/none" "$T/rv.nobin"; then ok=0; bad rustreplay "no-Rust refused for another reason: $(head -c 200 "$T/rv.nobin")"; fi
  if rv nobin VERIFY_RETH=$S/bin/none VERIFY_TL_ONLY=1; then ok=0; bad rustreplay "VERIFY_TL_ONLY=1 VERIFY_TL=0 passed"
  elif ! grep -q 'refused: VERIFY_TL_ONLY=1 with VERIFY_TL=0 leaves no verifier' "$T/rv.nobin"; then ok=0; bad rustreplay "no-verifier refused for another reason: $(head -c 200 "$T/rv.nobin")"; fi
  printf '{"metric":"import_ok","value":1}\n{"metric":"import_self","value":0}\n' >> "$S/results/tlonly.jsonl"
  # 2. Rust with zero blocks: a store Rust read no block of, and a row that
  # claims rust_import_ok=1 over 0 blocks
  if rv zero RRF=$(rres true 0 0 0 "" ""); then ok=0; bad rustreplay "a Rust replay of 0 blocks passed"
  elif ! grep -q 'FAIL: Rust.s replay of 1..5 accepted 0 of the store.s 0: first bad block 1 (short_chain)' "$T/rv.zero"; then ok=0; bad rustreplay "0 blocks refused for another reason: $(head -c 300 "$T/rv.zero")"; fi
  printf '{"metric":"tps","value":120000}\n{"metric":"verify_n","value":0}\n{"metric":"rust_import_ok","value":1}\n{"metric":"rust_blocks","value":0}\n' > "$S/results/zero0.jsonl"
  # 3. Rust disagrees at block 3's state root, and Rust's tip is not the
  # block the run finalized
  if rv bad RRF=$(rres false 2 5 3 state_root ""); then ok=0; bad rustreplay "a Rust replay that disagrees passed"
  elif ! grep -q 'FAIL: Rust.s replay of 1..5 accepted 2 of the store.s 5: first bad block 3 (state_root)' "$T/rv.bad"; then ok=0; bad rustreplay "disagreement refused for another reason: $(head -c 300 "$T/rv.bad")"; fi
  echo x > "$S/results/tip.store"; echo "$S/node.log" > "$S/results/tip.logname"; echo '{"metric":"tps","value":120000}' > "$S/results/tip.jsonl"
  if rv tip RRF=$(rres true 5 5 0 "" 0xbbbb); then ok=0; bad rustreplay "a Rust tip other than the finalized block passed"
  elif ! grep -q 'first bad block 5 (finalized_hash)' "$T/rv.tip"; then ok=0; bad rustreplay "tip refused for another reason: $(head -c 300 "$T/rv.tip")"; fi
  # 4. Rust replays all 5, its tip the finalized block: verified
  rv good RRF=$(rres true 5 5 0 "" 0xaaaa) || { ok=0; bad rustreplay "Rust's replay of all 5 blocks failed: $(head -c 300 "$T/rv.good")"; }
  SD=$S $X show tlonly zero zero0 bad tip good > "$T/rs" 2>&1
  grep -q '^tlonly tps=TL_ONLY:120000 ' "$T/rs" || { ok=0; bad rustreplay "a tempolang-only import not TL_ONLY: $(grep '^tlonly ' "$T/rs")"; }
  for t in zero zero0 bad tip; do grep -q "^$t tps=UNVERIFIED:120000 " "$T/rs" || { ok=0; bad rustreplay "$t not UNVERIFIED: $(grep "^$t " "$T/rs")"; }; done
  grep -q '^bad .* rust_first_bad=3 .* rust_field=state_root$' "$T/rs" || { ok=0; bad rustreplay "the disagreement's block and field not shown: $(grep '^bad ' "$T/rs")"; }
  grep -q '^good tps=120000 .*verify_n=5 rust_import_ok=1 rust_blocks=5 ' "$T/rs" || { ok=0; bad rustreplay "Rust's full replay lost its tx/s: $(grep '^good ' "$T/rs")"; }
  [ $ok = 0 ] || pass "rustreplay (a tempolang-only import, Rust with 0 blocks, Rust disagreeing, refused as verified)"
fi
if want d3verify; then
  ok=1; S=$T/d3; I=$S/dd/tempolang@disk3-bloat1gf; N=$S/bloat1gf/node-devnet
  mkdir -p "$S/results" "$S/bin" "$S/bundle" "$I" "$N/127.0.0.1:8000"
  echo '{}' > "$N/genesis.json"; echo 0x01 > "$N/127.0.0.1:8000/signing.key"
  printf complete > "$I/state.v2"; echo 'F 1 0xaaaa n=2' > "$S/node.log"
  printf '#!/bin/sh\necho "Tempo Version: 0.0.0-fake"\n' > "$S/bin/tempo-reth"
  # the stub Rust replay: all_ok, and a process outside its group that
  # rewrites the import's state file for a second, holding it open
  cat > "$S/bin/rr.sh" << 'EOF'
#!/bin/sh
mkdir -p "$4"
echo '{"all_ok":true,"accepted":2,"blocks":2,"first_bad":0,"field":"","chain_tip_hash":"0xaaaa","wall_s":1,"rust_version":"fake"}' > "$4/result.json"
setsid sh -c 'exec 3< "$1/state.v2"; printf partial > "$1/state.v2"; sleep 1; printf complete > "$1/state.v2"' _ "$RR_HOLD" < /dev/null > /dev/null 2>&1 &
sleep 0.2
EOF
  # the fake disk3 bundle: regenesis, and a dry run naming its validator and
  # node input (the datadir's state file as the F line); the validator
  # records its environment, and stops as a full build does ("fail 12",
  # exit 63) on a state file caught mid-write
  for v in disk3:2222 full:3333; do
    printf '#!/bin/sh\n# tempolang-bundle: state_files=%s root=r3 elf=%s\n' "${v%%:*}" "${v#*:}" > "$S/bundle/tl-${v%%:*}"
    cat >> "$S/bundle/tl-${v%%:*}" << 'EOF'
case $1 in
regenesis) exit 0 ;;
node)
  while [ $# -gt 0 ]; do [ "$1" = --datadir ] && d=$2; shift; done
  echo "F $d/state.v2" > "$d/node.in"
  echo "$(dirname "$0")/val 9 x x 0x00 x"; echo "tempo: node input $d/node.in (fake)" >&2 ;;
esac
EOF
  done
  cat > "$S/bundle/val" << 'EOF'
#!/bin/sh
env > "$(dirname "$0")/val.env"
read -r _ f
[ "$(cat "$f")" = complete ] || { echo "node: state file $f fail 12"; echo "sx_validator: fail 63" >&2; exit 63; }
echo "node: from the block store 2 blocks 1..2"; echo "node: caught up to 2 aaaa"
EOF
  chmod +x "$S/bin/tempo-reth" "$S/bin/rr.sh" "$S/bundle/tl-disk3" "$S/bundle/tl-full" "$S/bundle/val"
  for t in d1 d2 d3; do
    echo x > "$S/results/$t.store"; echo "$S/node.log" > "$S/results/$t.logname"; : > "$S/results/$t.jsonl"
    echo "elf=1111 engine=r3 bundle=x" > "$S/results/$t.producer"
  done
  dv() { t=$1; shift; env SD=$S VERIFY_STATE=disk3 VERIFY_SELF=1 VERIFY_RETH=$S/bin/tempo-reth VERIFY_RR=$S/bin/rr.sh RR_HOLD=$I "$@" $X verify "$t" > "$T/dv.$t" 2>&1; }
  # 1. the bundle d3run passes verify: disk3's own unless VERIFY_BUNDLE
  [ "$(SD=$S VERIFY_STATE=disk3 $X guard-d3verify)" = "$S/bundle/tl-disk3" ] || { ok=0; bad d3verify "d3run's disk3 verifier is not $S/bundle/tl-disk3: $(SD=$S VERIFY_STATE=disk3 $X guard-d3verify)"; }
  [ "$(SD=$S VERIFY_STATE=disk3 VERIFY_BUNDLE=$S/x $X guard-d3verify)" = "$S/x" ] || { ok=0; bad d3verify "VERIFY_BUNDLE not d3run's verifier"; }
  # 2. a full validator for the v2 import: refused before any replay
  if dv d1 VERIFY_BUNDLE=$S/bundle/tl-full; then ok=0; bad d3verify "a STATE_FILES=full verifier of the v2 import passed"
  elif ! grep -q 'refused: VERIFY_STATE=disk3 replays the datadir v2 import, and .* is a STATE_FILES=full validator' "$T/dv.d1"; then ok=0; bad d3verify "full verifier refused for another reason: $(head -c 300 "$T/dv.d1")"; fi
  # 3. no wait for the import's holder: refused, naming it
  if dv d2 VERIFY_SETTLE=0; then ok=0; bad d3verify "the self-check ran on an import a process still held"
  elif ! grep -q "still held after 0 s (VERIFY_SETTLE) by: [0-9]* (sh -c exec 3<" "$T/dv.d2"; then ok=0; bad d3verify "VERIFY_SETTLE=0 failed for another reason: $(head -c 400 "$T/dv.d2")"; fi
  sleep 1.5
  # 4. the d3run sequence: the Rust replay, its leftover holding the import
  # for a second, then the self-check: it waits, and passes in a clean env
  dv d3 TL_V2_NRUN=7 COLD=1 VERIFY_ENV="TL_GUARD=1" || { ok=0; bad d3verify "the self-check after the Rust replay failed: $(grep -v '^xe_box: verify d3: no chain' "$T/dv.d3" | head -c 400)"; }
  grep -q '^xe_box: verify d3: replayed blocks 1..2 .*all_ok' "$T/dv.d3" || { ok=0; bad d3verify "no all_ok line: $(head -c 300 "$T/dv.d3")"; }
  grep -q '^xe_box: verify d3: replay: env -i PATH=.* TL_GUARD=1 .*/val 9 <signing key> - 0x00 60 ' "$T/dv.d3" || { ok=0; bad d3verify "the replay's command and env not printed: $(grep 'replay:' "$T/dv.d3")"; }
  grep -q '^TL_GUARD=1$' "$S/bundle/val.env" 2> /dev/null || { ok=0; bad d3verify "VERIFY_ENV did not reach the validator"; }
  grep -qE '^(TL_V2_NRUN|COLD|VERIFY_[A-Z_]*)=' "$S/bundle/val.env" 2> /dev/null && { ok=0; bad d3verify "the run's env reached the validator: $(grep -E '^(TL_V2_NRUN|COLD|VERIFY_)' "$S/bundle/val.env" | tr '\n' ' ')"; }
  [ $ok = 0 ] || pass "d3verify (disk3's verifier, a full one refused, waits for the replay's holder, env -i)"
fi
if want d3devnet; then
  ok=1; S=$T/dn; mkdir -p "$S/ln" "$S/res"
  gzip -dc tests/node/tlnet/genesis.json.gz > "$S/ln/genesis.json"
  for i in 0 1 2 3; do s=$S/ln/127.0.0.1:$((19400 + 10 * i)); mkdir -p "$s"
    printf '%0128x' $((i + 1)) > "$s/enode.identity"; printf '0x%064x' $((i + 1)) > "$s/signing.key"; done
  # the fake disk3 validator (its port, then the launcher's arguments; the
  # node input on stdin): records the input's last line, its datadir, and how
  # many of the devnet's datadirs v2 were there when it started
  cat > "$S/val" << 'EOF'
#!/bin/sh
# state_disk3: no store (the F line) opened
f=$(tail -n 1); p=${f#F }; d=${p%/state.v2}; n=$(cat "$MIXNET"/data/*.datadir/tempolang/FORMAT 2> /dev/null | grep -c '^3$')
case $f in "F "*/state.v2) [ -s "$p" ] && [ "$(cat "$d/FORMAT" 2> /dev/null)" = 3 ] && { echo "v2 $p $n" > "$GUARD_DN/$1"; exit 0; } ;; esac
echo "noF $f" > "$GUARD_DN/$1"; exit 89
EOF
  chmod +x "$S/val"
  sh scripts/harness/build-datadir.sh "$S/dt" > "$S/dt.log" 2>&1 || { ok=0; bad d3devnet "datadir tool build: $(tail -n 2 "$S/dt.log")"; }
  dn() { # dn <name> [env...]: up.sh's 4 tl validators on the fake, until each ran
    m=$S/$1; shift; rm -rf "$S/res"; mkdir -p "$S/res"
    env -i PATH="$PATH" HOME="$HOME" "$@" GUARD_DN="$S/res" MIXNET="$m" VALS="tl tl tl tl" FOLS="" TL_GOSSIP=0 TL_DEVP2P=0 \
      TL_VAL_BIN="$S/val" TL_DATADIR_TOOL="$S/dt" TL_LAUNCHER_CACHE="$S/lc" sh scripts/mixnet/up.sh "$S/ln" > "$m.log" 2>&1 || return 1
    n=0; while [ "$(ls "$S/res" | wc -l)" -lt 4 ] && [ $n -lt 300 ]; do sleep 0.2; n=$((n + 1)); done
    MIXNET=$m sh scripts/mixnet/down.sh > /dev/null 2>&1 || :
  }
  if ! dn d3; then ok=0; bad d3devnet "up.sh failed: $(tail -n 3 "$S/d3.log")"; else
    for i in 0 1 2 3; do
      dd=$S/d3/data/v$i-tl.datadir; r=$(cat "$S/res/$((19400 + 10 * i))" 2> /dev/null || echo none)
      # its own datadir v2, and all 4 there before it started
      [ "$r" = "v2 $dd/tempolang/state.v2 4" ] || { ok=0; bad d3devnet "v$i-tl did not start on its datadir v2 $dd with all 4 made: $r"; }
      grep -q "^exec env DATADIR=$dd " "$S/d3/run/v$i-tl/cmd" || { ok=0; bad d3devnet "v$i-tl's command has no DATADIR=$dd"; }
    done
  fi
  # the v2 defaults: up.sh's against those the packed disk3 front exports
  printf '#!/bin/sh
# state_disk3: no store (the F line) opened
env | grep "^TL_" | grep -v "^TL_BUNDLE_DIR=" | sort > "$GUARD_DN/front.env"
' > "$S/envval"; chmod +x "$S/envval"
  if STATE_FILES=disk3 sh scripts/harness/pack.sh "$S/b_d3" "$S/envval" > "$S/pack.log" 2>&1 &&
    env -i PATH="$PATH" HOME="$HOME" TL_BUNDLE_DIR="$S/bu" "$S/b_d3" init --chain "$S/ln/genesis.json" --datadir "$S/fd" > "$S/finit.log" 2>&1 &&
    env -i PATH="$PATH" HOME="$HOME" TL_BUNDLE_DIR="$S/bu" GUARD_DN="$S" "$S/b_d3" node --datadir "$S/fd" --consensus.signing-key "$S/ln/127.0.0.1:19400/signing.key" \
      --consensus.listen-address 127.0.0.1:19400 --trusted-peers "enode://$(cat "$S/ln/127.0.0.1:19410/enode.identity")@127.0.0.1:19411" > "$S/front.log" 2>&1; then
    tr ' ' '\n' < "$S/d3/run/v0-tl/cmd" | grep '^TL_' | grep -v '^TL_DATADIR_TOOL=' | sort > "$S/up.env"
    cmp -s "$S/up.env" "$S/front.env" || { ok=0; bad d3devnet "up.sh's disk3 defaults are not the front's: up.sh $(tr '\n' ' ' < "$S/up.env"), front $(tr '\n' ' ' < "$S/front.env")"; }
  else ok=0; bad d3devnet "the packed disk3 front did not run: $(tail -n 2 "$S/pack.log" "$S/finit.log" "$S/front.log" 2> /dev/null | tr '\n' ' ')"; fi
  # a pipelined bundle (bin/PIPE, PIPE_PROPOSE=1): the front passes TL_PIPE
  # through as the caller set it (unset stays off) and its startup line says
  # which; canary: the old front exported TL_PIPE=1 for any bin/PIPE bundle
  if PIPE_PROPOSE=1 STATE_FILES=disk3 sh scripts/harness/pack.sh "$S/b_pp" "$S/envval" > "$S/packpp.log" 2>&1; then
    for pe in unset 0 1; do
      pv=$pe; [ "$pe" = unset ] && pv=
      env -i PATH="$PATH" HOME="$HOME" TL_BUNDLE_DIR="$S/bupp" GUARD_DN="$S" ${pv:+TL_PIPE=$pv} "$S/b_pp" node --datadir "$S/fd" --consensus.signing-key "$S/ln/127.0.0.1:19400/signing.key" \
        --consensus.listen-address 127.0.0.1:19400 > "$S/frontpp.log" 2>&1 || { ok=0; bad d3devnet "the pipelined front (TL_PIPE $pe) did not run: $(tail -n 2 "$S/frontpp.log" | tr '\n' ' ')"; continue; }
      got=$(sed -n 's/^TL_PIPE=//p' "$S/front.env"); [ "$got" = "$pv" ] || { ok=0; bad d3devnet "pipelined bundle, TL_PIPE $pe: the validator got TL_PIPE='$got'"; }
      grep -q "TL_PIPE=${pv:-0} (pipelined bundle))$" "$S/frontpp.log" || { ok=0; bad d3devnet "pipelined bundle, TL_PIPE $pe: no TL_PIPE=${pv:-0} on the startup line: $(grep 'consensus port' "$S/frontpp.log")"; }
    done
  else ok=0; bad d3devnet "pack.sh PIPE_PROPOSE=1 failed: $(tail -n 2 "$S/packpp.log" | tr '\n' ' ')"; fi
  # canary: a full launch of the same validator, as before the fix
  dn full TL_STATE=full || { ok=0; bad d3devnet "up.sh TL_STATE=full failed: $(tail -n 3 "$S/full.log")"; }
  ls "$S/full/data/"*.datadir > /dev/null 2>&1 && { ok=0; bad d3devnet "TL_STATE=full made datadirs"; }
  grep -q '^noF ' "$S/res/19400" 2> /dev/null || { ok=0; bad d3devnet "canary: a full launch's input had an F line: $(cat "$S/res/19400" 2> /dev/null)"; }
  [ $ok = 0 ] || pass "d3devnet (4 disk3 validators each start on a datadir v2 made first, the front's v2 defaults; a full launch has no F line)"
fi
if want clockgate; then
  ok=1; C=$T/cg; mkdir -p "$C/results"
  # a fake turbostat printing CG_OUT's file
  printf '#!/bin/sh\ncat "$CG_OUT"\n' > "$C/ts"; chmod +x "$C/ts"
  tsrow() { printf 'CPU\t%s\n-\t%s\n' "$1" "$2"; shift 2; c=0; for v; do printf '%s\t%s\n' $c "$v"; c=$((c + 1)); done; }
  tsrow 'Busy%	TSC_MHz' '99.9	2500' '99.9	2500' '99.9	2500' '99.9	2500' '99.9	2500' '99.9	2500' '99.9	2500' '99.9	2500' '99.9	2500' > "$C/nobzy"
  tsrow 'Bzy_MHz	TSC_MHz' '2500	2500' '2500	2500' '2500	2500' '2500	2500' '2500	2500' '2500	2500' '2500	2500' '2500	2500' '2500	2500' > "$C/tsc"
  tsrow 'Bzy_MHz	TSC_MHz' '4060	2900' '4061	2900' '4058	2900' '4062	2900' '4060	2900' '4063	2900' > "$C/short"
  tsrow 'Bzy_MHz	TSC_MHz' '4060	2900' '4061	2900' '4058	2900' '4062	2900' '4060	2900' '4063	2900' '4049	2900' '4066	2900' '4070	2900' > "$C/good"
  tsrow 'Bzy_MHz	TSC_MHz' '3500	2900' '3500	2900' '3501	2900' '3502	2900' '3500	2900' '3503	2900' '3499	2900' '3506	2900' '3500	2900' > "$C/slow"
  cg() { env SD=$C GATE_TURBOSTAT=$C/ts GATE_SPIN_S=0 GATE_MSR=0 CG_OUT=$C/$1 $X guard-gate "$1" > "$T/cg.$1" 2>&1; }
  for t in nobzy tsc short good slow; do cg $t; done
  SD=$C $X show nobzy tsc short good slow > "$T/cg.show" 2>&1
  SD=$C $X rescore nobzy good > "$T/cg.rs" 2>&1
  cs() { grep "^$1 " "$T/cg.show"; }
  for t in nobzy tsc short; do
    grep -q '"metric":"gate_mhz"' "$C/results/$t.jsonl" && { ok=0; bad clockgate "$t: a gate without Bzy_MHz recorded gate_mhz: $(grep gate_mhz "$C/results/$t.jsonl")"; }
    grep -q '"metric":"valid","value":0' "$C/results/$t.jsonl" || { ok=0; bad clockgate "$t: not valid 0"; }
    cs $t | grep -q ' INVALID(clock:no Bzy_MHz' || { ok=0; bad clockgate "$t not INVALID(clock:no Bzy_MHz): $(cs $t)"; }
  done
  cs nobzy | grep -q 'INVALID(clock:no Bzy_MHz (no column: load msr, run as root))' || { ok=0; bad clockgate "no column's reason: $(cs nobzy)"; }
  cs tsc | grep -q 'every CPU at TSC_MHz 2500' || { ok=0; bad clockgate "TSC stand-in's reason: $(cs tsc)"; }
  cs short | grep -q 'CPU 5 has no reading' || { ok=0; bad clockgate "a missing CPU's reason: $(cs short)"; }
  grep -q '^nobzy rescore: .* INVALID(clock:no Bzy_MHz' "$T/cg.rs" || { ok=0; bad clockgate "rescore dropped the clock verdict: $(grep '^nobzy' "$T/cg.rs")"; }
  grep -q '^good rescore: .*INVALID(clock' "$T/cg.rs" && { ok=0; bad clockgate "rescore called a good gate INVALID(clock): $(grep '^good' "$T/cg.rs")"; }
  cs good | grep -q ' gate_mhz=4049 ' || { ok=0; bad clockgate "a real reading's lowest CPU not recorded: $(cs good)"; }
  cs good | grep -q 'INVALID(clock' && { ok=0; bad clockgate "a 4049 MHz gate INVALID: $(cs good)"; }
  cs slow | grep -q ' gate_mhz=3499 INVALID(clock) ' || { ok=0; bad clockgate "a gate below GATE_MIN not INVALID(clock): $(cs slow)"; }
  if env SD=$C GATE_TURBOSTAT=$C/ts GATE_SPIN_S=0 GATE_MSR=0 CG_OUT=$C/nobzy $X gate > "$T/cg.g" 2>&1; then ok=0; bad clockgate "xe_box.sh gate passed without Bzy_MHz"; fi
  env SD=$C GATE_TURBOSTAT=$C/ts GATE_SPIN_S=0 GATE_MSR=0 CG_OUT=$C/good $X gate > "$T/cg.g2" 2>&1 || { ok=0; bad clockgate "xe_box.sh gate failed a 4049 MHz reading: $(cat "$T/cg.g2")"; }
  [ $ok = 0 ] || pass "clockgate (no Bzy_MHz column, a missing CPU, a TSC stand-in: INVALID(clock); show, rescore, gate)"
fi
if want pack_owner; then
  # root writes anywhere: the case needs a user whose -w can fail
  if [ "$(id -u)" = 0 ]; then pass "pack_owner (skipped as root)"
  else
    mkdir -p "$T/ro"; chmod 555 "$T/ro"
    if STATE_FILES=xe $X pack "$T/ro/bundle" > "$T/po" 2>&1; then bad pack_owner "pack into an unwritable directory passed"
    elif ! grep -q "xe_box: pack: $T/ro is not writable by $(id -un)" "$T/po"; then bad pack_owner "refused for another reason: $(head -c 200 "$T/po")"
    else pass "pack_owner (an unwritable output directory refused up front)"; fi
    chmod 755 "$T/ro"
  fi
fi
if want memrule; then
  ok=1; M=$T/mr; mkdir -p "$M/results"
  G=1073741824; CAP=$((24 * G))
  # mrow TAG METRIC=VALUE...: a load row file as stage100.sh writes it
  mrow() {
    t=$1; shift
    for kv; do echo "storage load.${kv%%=*} tempolang@disk3 bloat10gf ${kv#*=} 1 $t 1 $CAP"; done > "$M/results/$t.load.tempolang@disk3.out"
    echo '{"metric":"tps","value":9000}' > "$M/results/$t.jsonl"
  }
  base="oom=0 peak_rss_bytes=$((10 * G)) cgroup_peak_bytes=$CAP cgroup_mem_max_bytes=$CAP cgroup_high_events=0 cgroup_oom_events=0 cgroup_workingset_refault_file=5000 cgroup_pgmajfault=700"
  mrow cache $base cgroup_max_events=120 cgroup_oom_kill_events=0 cgroup_anon_shmem_peak_bytes=$((6 * G)) cgroup_file_peak_bytes=$((18 * G))
  mrow oomkill $base cgroup_max_events=4 cgroup_oom_kill_events=1 cgroup_anon_shmem_peak_bytes=$((12 * G)) cgroup_file_peak_bytes=$((12 * G))
  mrow as92 $base cgroup_max_events=0 cgroup_oom_kill_events=0 cgroup_anon_shmem_peak_bytes=$((CAP * 92 / 100)) cgroup_file_peak_bytes=$G
  mrow as80 $base cgroup_max_events=50 cgroup_oom_kill_events=0 cgroup_anon_shmem_peak_bytes=$((CAP * 80 / 100)) cgroup_file_peak_bytes=$((4 * G))
  # rows from before the sampler: no anon+shmem peak; one keeps its samples
  mrow old $base cgroup_max_events=3
  mrow samp $base cgroup_max_events=9
  mrow clean $base cgroup_max_events=0 cgroup_oom_kill_events=0 cgroup_anon_shmem_peak_bytes=$((6 * G)) cgroup_file_peak_bytes=$((2 * G))
  printf 'S 1 %s 0 %s 10 1\nS 2 %s %s %s 20 2\nE low 0 high 0 max 9 oom 0 oom_kill 0\nC %s\n' $((4 * G)) $G $((20 * G)) $G $((2 * G)) $CAP > "$M/results/samp.memstat"
  SD=$M $X show cache oomkill as92 as80 old > "$T/mr.s" 2>&1
  SD=$M $X rescore cache oomkill as92 as80 old samp clean > "$T/mr.r" 2>&1
  # mio_sum.py over the same rows (a mio_ab.sh RUNID.runs naming them)
  for t in cache oomkill as92 as80 old samp clean; do echo "$t $t xd 0 1 bloat10gf"; done > "$M/results/mr.runs"
  python3 -I scripts/engine/mio_sum.py "$M/results" mr --json "$T/mr.json" > "$T/mr.m" 2>&1 || { ok=0; bad memrule "mio_sum.py failed: $(tail -n 2 "$T/mr.m")"; }
  sl() { grep "^$1 " "$T/mr.s"; }
  rl() { grep "^$1 rescore: " "$T/mr.r"; }
  sl cache | grep -q 'INVALID(mem' && { ok=0; bad memrule "page cache at memory.max (max events, anon+shmem 25%) INVALID: $(sl cache)"; }
  sl cache | grep -q ' anon_shmem_peak_gib=6.00 anon_shmem_pct=25.0 file_peak_gib=18.00 mem_events_high/max/oom/oom_kill=0/120/0/0 refault_file=5000 pgmajfault=700' ||
    { ok=0; bad memrule "the row's memory fields not shown: $(sl cache)"; }
  sl oomkill | grep -q ' INVALID(mem:oom_kill=1)' || { ok=0; bad memrule "an oom_kill not INVALID(mem:oom_kill=1): $(sl oomkill)"; }
  sl as92 | grep -q ' INVALID(mem:anon+shmem=92.0%)' || { ok=0; bad memrule "anon+shmem at 92% not INVALID: $(sl as92)"; }
  sl as80 | grep -q 'INVALID(mem' && { ok=0; bad memrule "anon+shmem at 80% with max events INVALID: $(sl as80)"; }
  sl old | grep -q ' UNSCORED(mem:no anon+shmem samples, rerun)' || { ok=0; bad memrule "a row without samples not UNSCORED: $(sl old)"; }
  rl cache | grep -q '^cache rescore: VALID (was INVALID(mem)) ' || { ok=0; bad memrule "cache-only rescore: $(rl cache)"; }
  rl oomkill | grep -q '^oomkill rescore: INVALID(mem:oom_kill=1) (was INVALID(mem)) ' || { ok=0; bad memrule "oom_kill rescore: $(rl oomkill)"; }
  rl as92 | grep -q '^as92 rescore: INVALID(mem:anon+shmem=92.0%) (was valid) ' || { ok=0; bad memrule "92% rescore: $(rl as92)"; }
  rl as80 | grep -q '^as80 rescore: VALID (was INVALID(mem)) ' || { ok=0; bad memrule "80% rescore: $(rl as80)"; }
  rl old | grep -q '^old rescore: no samples, rerun (was INVALID(mem)) ' || { ok=0; bad memrule "a row without samples rescored: $(rl old)"; }
  rl samp | grep -q '^samp rescore: INVALID(mem:anon+shmem=87.5%)' && { ok=0; bad memrule "87.5% from samples INVALID: $(rl samp)"; }
  rl samp | grep -q '^samp rescore: VALID (was INVALID(mem)) .*anon_shmem_pct=87.5 file_peak_gib=2.00 mem_events_high/max/oom/oom_kill=0/9/0/0 refault_file=5000 pgmajfault=700' ||
    { ok=0; bad memrule "a row rescored from its samples: $(rl samp)"; }
  # mio_sum.py's verdict is rescore's: cap-bound and valid are VALID, UNSCORED is "no samples, rerun"
  for t in cache oomkill as92 as80 old samp clean; do
    rv=$(rl $t | sed 's/^[^ ]* rescore: \(.*\) (was .*/\1/')
    mv=$(sed -n "/^$t xd r1 /{n;s/^  mem: .* GiB) //p;}" "$T/mr.m")
    case $mv in cap-bound | valid) mr=VALID ;; UNSCORED*) mr='no samples, rerun' ;; *) mr=$mv ;; esac
    [ -n "$rv" ] && [ "$mr" = "$rv" ] || { ok=0; bad memrule "$t: mio_sum.py says '$mv', rescore '$rv'"; }
  done
  grep -A1 '^cache xd r1 ' "$T/mr.m" | grep -q '^  mem: events high/max/oom/oom_kill=0/120/0/0 cgroup_peak=24.00 GiB anon+shmem_peak=6.00 GiB (25.0% of 24.00 GiB) cap-bound$' ||
    { ok=0; bad memrule "mio_sum.py's memory line for a cache-bound row: $(grep -A1 '^cache xd r1 ' "$T/mr.m" | tail -n 1)"; }
  grep -A1 '^clean xd r1 ' "$T/mr.m" | grep -q ' valid$' || { ok=0; bad memrule "mio_sum.py: a row without max events not plain valid"; }
  grep -q '^as80 (N=1, 1 cap-bound): ' "$T/mr.m" && grep -q '^as92 (N=1, 1 invalid): ' "$T/mr.m" ||
    { ok=0; bad memrule "mio_sum.py's arm lines don't count cap-bound and invalid: $(grep -E '^(as80|as92) \(' "$T/mr.m")"; }
  [ $ok = 0 ] || pass "memrule (cache at memory.max valid; oom_kill and anon+shmem 92% INVALID(mem); 80% valid; rescore; mio_sum.py agrees, cap-bound)"
fi
exit $fail
