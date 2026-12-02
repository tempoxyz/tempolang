#!/bin/sh
# The keep list of tl0c/endck.tl sf_ec_keep: the functions whose own
# region-end entry check (sf_pv_endck) tvx needs to validate them strict.
# Builds tvx twice (as the tree is, and with sf_pv_endck adding no check)
# and runs both over the disk3 validator with -v; prints, one name a line,
# every function that has the check with it, has none without it, and is
# strict only with it (tvx's "m NAME ok md cbad st cfn" lines and verdicts).
#   scripts/endck-keep.sh > /tmp/keep   (then paste into sf_ec_keep)
set -eu
cd "$(dirname "$0")/.."
T=$(mktemp -d "${TMPDIR:-/tmp}/endck.XXXXXX"); trap 'rm -rf "$T"' EXIT
TL0C=${TL0C:-seed/tlc}
on=$(TL0C=$TL0C sh scripts/tvx.sh --bin)
r=$(TL0C=$TL0C sh scripts/tvx.sh --result disk3) >/dev/null
in=$(ls -t target/tvx/in/disk3.*.tl | head -n 1)
mkdir -p "$T/s/src-tl"
(cd src-tl && { cat ../seed/FILES tvx/tvx.files; echo tvx/tvx.files; } | sort -u | xargs cp --parents -t "$T/s/src-tl")
# the list emptied: sf_ec_kept answers 1 for nothing, so no function gets the check
perl -0pi -e 's/(var sf_ec_keep: \[u8; \d+\] = ")[^"]*"/$1\\0\\0"/' "$T/s/src-tl/tl0c/endck.tl"
perl -0pi -e 's/(&& rg_spn\[sf_fs\(i\)\] != 0) && sf_ec_kept\(i\) \{/$1 {/' "$T/s/src-tl/tl0c/safety.tl"
(cd "$T/s/src-tl" && for f in $(cat tvx/tvx.files); do cat "$f"; printf '\n\034'; done) | "$TL0C" build0 > "$T/off" && chmod +x "$T/off"
perl -0pi -e 's/    let n = n_fl;\n    if n > SF_FN \{\n        fail_at\(1, 0\);\n    \}\n(    let i = 0;\n    while i < n fuel SF_FN \{\n        sf_pvto)/    if n_fl < SF_FN {\n        return 0;\n    }\n    let n = n_fl;\n$1/' "$T/s/src-tl/tl0c/safety.tl"
(cd "$T/s/src-tl" && for f in $(cat tvx/tvx.files); do cat "$f"; printf '\n\034'; done) | "$TL0C" build0 > "$T/none" && chmod +x "$T/none"
"$T/off" - -v < "$in" > "$T/all.out" 2>&1 || true
"$T/none" - -v < "$in" > "$T/none.out" 2>&1 || true
v() { sed -n -E 's/^tvx: ([A-Za-z0-9_]+) ok \(.*assumed\)$/\1 A/p; s/^tvx: ([A-Za-z0-9_]+) ok \([0-9]+ paths\)$/\1 S/p' "$1" | sort -u; }
m() { sed -n 's/^tvx: m //p' "$1" | sort; }
v "$T/all.out" > "$T/va"; v "$T/none.out" > "$T/vn"; m "$T/all.out" > "$T/ma"; m "$T/none.out" > "$T/mn"
join "$T/ma" "$T/mn" | awk 'substr($2,5,1) == "0" && substr($3,5,1) == "1" { print $1 }' > "$T/e"
join "$T/e" "$T/va" | join - "$T/vn" | awk '$2 == "S" && $3 == "A" { print $1 }'
