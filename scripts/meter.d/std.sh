#!/bin/sh
# Standard library reuse (docs/STD.md): the function lines of std
# (src-tl/std/*.tl and the shared files src-tl/std/MODULES names), and the
# function lines elsewhere under src-tl (tests and bench aside) whose
# normalized body (scripts/fns.awk: names and locals renamed) is a std
# function's, each a reimplementation that should call std. Its ratchet is
# docs/ARCHITECTURE.md's "Std reuse ratchet: std_reimpl <= N", which only
# goes down, in the push that moves a copy onto std.
set -eu
T=$METER_DIR
{ ls src-tl/std/*.tl 2> /dev/null; [ ! -f src-tl/std/MODULES ] || sed -e 's/#.*//' -e '/^[[:space:]]*$/d' src-tl/std/MODULES | awk '{ print "src-tl/" $2 }'; } | LC_ALL=C sort -u > "$T/stdfiles"
awk -f scripts/fns.awk $(cat "$T/files") > "$T/fns"
awk -F '	' '
  NR == FNR { isstd[$0] = 1; next }
  { b = $6; if (b ~ /^ \{ return [^ ]+ ; \}$/ || b ~ /^ \{ return [A-Za-z_][A-Za-z0-9_]* \( (\$[0-9]+( , \$[0-9]+)*)? \) ; \}$/) next
    k = $5 "#" b; nl = $7 - $3 + 1
    if ($1 in isstd) { if (!(k in sfn)) sfn[k] = $2; sl += nl; sn++ } else { ok[++n] = k; of[n] = $1; on[n] = $2; ol[n] = nl } }
  END {
    for (i = 1; i <= n; i++) if (ok[i] in sfn) { rl += ol[i]; rn++; printf "reimpl `%s` `%s` %d lines = `%s`\n", of[i], on[i], ol[i], sfn[ok[i]] | "LC_ALL=C sort" }
    close("LC_ALL=C sort")
    printf "meter std_reimpl %d lines in %d functions repeat a std body; std %d lines in %d functions\n", rl, rn, sl, sn
  }' "$T/stdfiles" "$T/fns"
