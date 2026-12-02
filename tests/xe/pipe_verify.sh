#!/usr/bin/env bash
# TL_PIPE_VERIFY on tests/xe/multi.sh's network (docs/engine/pipe_verify.md):
# the four xe validators run with TL_PIPE_VERIFY=MODE, so a validator that
# verifies a peer's block of view v builds view v + 1's block on it while
# r3 roots it (MODE 1: when it is the known leader of v + 1 and the cadence
# allows; MODE 2: under every peer block's verify, whoever leads v + 1),
# compares the block's root before that build's seal and only then gives
# its verdict, and proposes the held block when it leads v + 1 on that
# parent. multi.sh's checks all hold (the same digest at every height, the
# same chain over the four RPCs, every transfer included, the full
# validator importing the chain with every root checked), and from the
# validators' PV lines (xe/xe_glue.tl vgl_verify_root):
#  - blocks were built under a verify (go=1, built > 0) and proposed
#    (used > 0), and no validator proposed more than it built;
#  - without NEG, no verdict refused (no PV line with ok=0);
#  - NEG=1 (multi.sh's faulty leader: slot 3's first hot block carries a
#    wrong state root, TL_XE_CANARY=1, a validator that never builds under
#    a verify): with MODE 2 each of the other three refused the block (XV
#    code 27) and the chain checks hold without it (one digest per height,
#    no fork); at least one of them built its next block on it, refused it
#    when its root compared unequal and dropped what it built (a PV line
#    go=1 ok=0 nt=0), and the others, not yet ready when it arrived, took
#    the normal verify path (the per-validator path is logged).
# usage: bash tests/xe/pipe_verify.sh   env: MODE (1), VERIFY (multi.sh's,
#        default 1), NEG, VAL, VALC, REF (multi.sh's: built when unset), W
#        (work dir, kept with KEEP=1 or on failure)
set -euo pipefail
R=$(cd "$(dirname "$0")/../.." && pwd -P)
cd "$R"
MODE=${MODE:-1}; VERIFY=${VERIFY:-1}; NEG=${NEG:-0}
if [ -n "${W:-}" ]; then mkdir -p "$W"; W=$(cd "$W" && pwd -P); else W=$(mktemp -d "${TMPDIR:-/tmp}/xe_pv.XXXXXX"); fi
FAIL=0
ok() { echo "xe_pv: ok   $*"; }
bad() { echo "xe_pv: FAIL $*"; FAIL=$((FAIL + 1)); }
venv="TL_XE=3 TL_XE_MULTI=1"; [ "$VERIFY" = 1 ] || venv="$venv TL_XE_VERIFY=0"
echo "xe_pv: TL_PIPE_VERIFY=$MODE VERIFY=$VERIFY NEG=$NEG W=$W"
if KEEP=1 W="$W/net" VERIFY="$VERIFY" NEG="$NEG" VAL_ENV="$venv TL_PIPE_VERIFY=$MODE" bash tests/xe/multi.sh > "$W/multi.log" 2>&1; then
  ok "tests/xe/multi.sh's checks with TL_PIPE_VERIFY=$MODE ($(grep -c 'xe_multi: ok ' "$W/multi.log") ok)"
else
  bad "tests/xe/multi.sh with TL_PIPE_VERIFY=$MODE: $(grep FAIL "$W/multi.log" | head -n 3 | tr '\n' ' ' | cut -c1-300)"
fi
# the PV lines: per validator its last totals, and every refused verdict
last() { awk -v k="$2" '$1 == "PV" { for (i = 1; i <= NF; i++) { split($i, f, "="); if (f[1] == k) v = f[2] } } END { print v + 0 }' "$1"; }
built=0; used=0; over=0; line=""
for f in "$W"/net/o?; do
  [ -f "$f" ] || continue
  b=$(last "$f" built); u=$(last "$f" used); built=$((built + b)); used=$((used + u))
  [ "$u" -le "$b" ] || over=$((over + 1))
  line="$line $(basename "$f"): built $b used $u;"
done
ngo=$(cat "$W"/net/o? 2> /dev/null | grep -c '^PV .* go=1 ' || :)
nref=$(cat "$W"/net/o? 2> /dev/null | grep -c '^PV .* go=1 ok=0 nt=0 ' || :)
nbad=$(cat "$W"/net/o? 2> /dev/null | grep -c '^PV .* ok=0 ' || :)
echo "xe_pv: PV lines: $ngo built under the root;$line refused $nbad"
[ "$built" -gt 0 ] && [ "$used" -gt 0 ] && [ "$over" = 0 ] && ok "blocks built under their parent's verify ($built) and proposed ($used), none proposed beyond what was built" ||
  bad "built under a verify $built, proposed $used, validators proposing more than they built $over"
if [ "$NEG" = 1 ]; then
  if [ "$MODE" = 2 ]; then
    # Safety, strict: each of the other three refused the block (xe's XV
    # code 27, the same refusal on every path; multi.sh above also holds the
    # same chain, so no fork). The build path is timing-dependent: a validator
    # not yet ready when the block arrives takes the normal verify, so either
    # path is accepted per validator, logged, and at least one must have built
    # under the verify (a PV line go=1 ok=0 nt=0), so the pipelined path ran.
    nv=0; nr=0; paths=""
    for f in "$W"/net/o?; do
      i=$(basename "$f"); i=${i#o}
      [ "$i" != "${NEG_SLOT:-3}" ] || continue
      if grep -q '^XV [0-9]* refused code=27 hot=[1-9]' "$f"; then nr=$((nr + 1)); else paths="$paths o$i:not-refused"; continue; fi
      if grep -q '^PV .* go=1 ok=0 nt=0 ' "$f"; then nv=$((nv + 1)); paths="$paths o$i:built-under-verify"; else paths="$paths o$i:normal-verify"; fi
    done
    echo "xe_pv: faulty block, per validator:$paths"
    [ "$nr" = 3 ] && ok "the faulty block refused by the other three (XV code 27), $nv of them after a build on it ($nref PV lines go=1 ok=0 nt=0;$paths)" ||
      bad "the faulty block refused on $nr of 3 validators (XV code 27;$paths)"
    [ "$nv" -ge 1 ] && ok "the pipelined path ran on the faulty block ($nv validators built under its verify)" ||
      bad "no validator built under the faulty block's verify (PV go=1 ok=0 nt=0; $paths)"
  fi
else
  [ "$nbad" = 0 ] && ok "no verdict refused under a build (no PV line with ok=0)" || bad "$nbad PV lines with ok=0"
fi
if [ "$FAIL" = 0 ] && [ "${KEEP:-0}" != 1 ]; then rm -rf "$W"; else echo "xe_pv: work dir kept: $W" >&2; fi
if [ $FAIL = 0 ]; then echo "xe_pv: ok"; else echo "xe_pv: FAIL ($FAIL)"; fi
exit $((FAIL > 0))
