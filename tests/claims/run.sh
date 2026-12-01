#!/bin/sh
# The claims audit's planted failures (scripts/audit.sh): a ledger and a
# validated table with one failure of each kind the audit must refuse,
# each checked for its refusal. Needs elan (the Lean half), like the audit.
#
#   tests/claims/run.sh
#
# Exit 0 when every planted failure is refused with its message.
set -u
cd "$(dirname "$0")/../.."
T=$(mktemp -d "${TMPDIR:-/tmp}/claims-planted.XXXXXX")
trap 'rm -rf "$T"' EXIT INT TERM
sha=$(sh scripts/claims.sh --about src-tl/exec/word.tl:w_store4_s)
# an edited copy of word.tl: w_store4_s stores l1 at d + 16
sed '/fn w_store4_s(/,/^}/ s/store64(d + 8, l1)/store64(d + 16, l1)/' src-tl/exec/word.tl > "$T/word.tl"
# the generated statement with one code byte changed (the first 72, REX.W, made 73)
sed '/^def seg/,/\] }/ s/^  85, 72,/  85, 73,/' lean/Tl0/X86Gen/w_store4_s.lean > "$T/gen.lean"
# a validated table: one function's callees changed (the first the table
# validates), and another seed
vf=$(awk -F '\t' '!/^#/ && $2 == "ok" { print $1; exit }' docs/claims/tl0tv.tsv)
awk -F '\t' -v vf="$vf" 'BEGIN { OFS = "\t" } /^# seed-sha256 / { print "# seed-sha256 0000000000000000000000000000000000000000000000000000000000000000"; next }
    !/^#/ && $1 == vf { $3 = "0" $3; $3 = substr($3, 1, 64) } { print }' docs/claims/tl0tv.tsv > "$T/tl0tv.tsv"
cat > "$T/planted.lean" << 'EOF'
namespace Tl0.Claims.Planted
theorem withSorry : (2 : Nat) + 2 = 5 := by sorry
theorem withNative : (10 : Nat) < 20 := by native_decide
theorem unrelated : (1 : Nat) + 1 = 2 := rfl
end Tl0.Claims.Planted
EOF
row() { printf 'id: %s\nclaim: planted\nscope: planted\nstatus: proved\ntrusts: -\ntcb:\nmeasure: echo planted\nreproduce: tests/claims/run.sh\ntheorem: %s\nabout: %s\nsha: %s\n%s\n\n' "$@"; }
{
    row sorry Tl0.Claims.Planted.withSorry src-tl/exec/word.tl:w_store4_s "$sha" ""
    row native Tl0.Claims.Planted.withNative src-tl/exec/word.tl:w_store4_s "$sha" ""
    row unrelated Tl0.Claims.Planted.unrelated src-tl/exec/word.tl:w_store4_s "$sha" ""
    row missing Tl0.Claims.Planted.notThere src-tl/exec/word.tl:w_store4_s "$sha" ""
    row stale Tl0.X86.Word.refines "$T/word.tl:w_store4_s" "$sha" ""
    row bytes Tl0.X86.Word.refines src-tl/exec/word.tl:w_store4_s "$sha" "gen: $T/gen.lean"
    printf 'id: valid\nclaim: planted\nscope: planted\nstatus: validated\ntrusts: -\ntcb:\nmeasure: echo planted\nreproduce: -\n\n'
} > "$T/claims.list"
sh scripts/audit.sh --list "$T/claims.list" --tsv "$T/tl0tv.tsv" --extra "$T/planted.lean" > "$T/out" 2>&1
rc=$?
ok=0 n=0
want() {
    n=$((n + 1))
    if grep -q "$2" "$T/out"; then ok=$((ok + 1)); echo "claims planted: $1 refused"; else echo "claims planted: FAIL $1 not refused (want: $2)"; fi
}
want "a sorry" "sorry: Tl0.Claims.Planted.withSorry depends on sorryAx"
# native_decide: Lean.ofReduceBool, or in newer Lean an axiom of its own, NAME._native.native_decide.ax_*
want "native_decide" "native: Tl0.Claims.Planted.withNative depends on .*\(ofReduceBool\|native_decide\)"
want "a statement about other code" "unrelated: the statement of Tl0.Claims.Planted.unrelated does not name w_store4_s"
want "a missing theorem" "missing: no theorem Tl0.Claims.Planted.notThere"
want "a changed source" "stale: .*word.tl changed since the proof"
want "changed code bytes" "bytes: .*code bytes are not the ELF's"
want "another seed" "tl0tv ran at seed 000000000000"
want "a changed callee" "$vf changed (or a callee did)"
[ $rc = 1 ] || { echo "claims planted: FAIL the audit exited $rc, not 1"; ok=-1; }
echo "claims planted: $ok of $n planted failures refused"
[ $ok = $n ]
