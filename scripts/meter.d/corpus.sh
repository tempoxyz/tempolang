#!/bin/sh
# The corpus (docs/BUGS.md, docs/TYPES_LEDGER.md): bugrev, the past bugs
# put back into the real tree that the compiler (or a named test) refuses
# (tests/bugrev/NAME.rev), and corpus_open, the target corpus's rows
# (docs/TYPES_LEDGER.md, "Target corpus") with no rule that rejects them
# yet. Ratchets: docs/ARCHITECTURE.md's "Corpus ratchet:" lines.
set -eu
n=$(ls tests/bugrev/*.rev 2> /dev/null | wc -l | tr -d ' ')
echo "meter bugrev $n cases past bugs the build refuses"
awk -F '|' '
/^## / { in_t = ($0 ~ /^## Target corpus/) ; next }
in_t && /^\| / && $2 !~ /^ *bug *$/ && $2 !~ /^ *-+ *$/ {
    n++; r = $5; gsub(/ /, "", r); if (r == "" || r == "-" || r ~ /^none/) open++
}
END { printf "meter corpus_open %d rows of %d with no rule yet\n", open, n }
' docs/TYPES_LEDGER.md
