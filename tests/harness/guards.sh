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
#   doc_cut       scripts/lint-tree.sh refuses docs/REAL_STATE.md rewritten
#                 from a cut-off copy (its tail lost, as e28baa34 and
#                 a433e0cd8 did) and a committed merge conflict marker
#   doc_append    lint-tree.sh refuses rows appended after a doc's end
#                 line, and --fix moves them above it
#   generic_env   lint-tree.sh refuses a script that takes ONLY or BIN from
#                 the environment (3814e95c, aa9a8fe0, 1967b171)
#   preflight     scripts/gate-preflight.sh names a missing host tool
#                 (perl) before any test runs (cb83d066)
#   unverified    show labels a row's tx/s UNVERIFIED when its chain did not
#                 import all_ok (a verifier import failure), SELF when only
#                 a self-check passed, INLINE for an inline-root leader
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
  elif grep -q "CHECK refused: the importing validator would root with the builder's own engine" "$T/bs"; then pass "bench_self (CHECK with the builder's engine)"
  else bad bench_self "refused for another reason: $(head -c 200 "$T/bs")"; fi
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
  for t in sh jq awk tar sed mktemp git python3 xxd sha256sum cat head; do x=$(command -v $t) && ln -sf "$x" "$P/$t"; done
  if PATH=$P sh scripts/gate-preflight.sh core > "$T/pf.out" 2>&1; then bad preflight "a host without perl passed the preflight"
  elif grep -q '^needs perl' "$T/pf.out"; then pass "preflight (a host without perl)"
  else bad preflight "refused for another reason: $(head -c 200 "$T/pf.out")"; fi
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
  grep -q '^d tps=105257 ' "$T/s" || { ok=0; bad unverified "a verified row lost its tx/s: $(grep '^d ' "$T/s")"; }
  [ $ok = 0 ] || pass "unverified (UNVERIFIED, SELF, INLINE, verified)"
fi
exit $fail
