#!/usr/bin/env bash
# Prints the SPF core source list (src-tl/spf/build.d/*.list in name order), then any
# extra args (driver files). Run from the repo root.
#   tlc build0 $(tests/spf/files.sh src-tl/spf/drivers/spf_main.tl) -o spf
#   tlc build0 $(tests/spf/files.sh --rt src-tl/spf/drivers/<lane>_x.tl) -o x
# --rt (test drivers only): src-tl/rt.tl (stdin, put, put_num, exit) replaces the pure
# src-tl/spf/rt_core.tl, so the driver may do I/O through rt.tl.
# --stubs: after the core, src-tl/spf/drivers/stub_<seam>.tl for every seam file
# (input, header, zone_db, tempo_db, zevm, zpc = zpc_main.tl) not yet listed in build.d (never core).
set -euo pipefail
rt=0
stubs=0
while [ $# -gt 0 ]; do
    case "$1" in
        --rt) rt=1; shift ;;
        --stubs) stubs=1; shift ;;
        *) break ;;
    esac
done
core=$(for l in src-tl/spf/build.d/*.list; do
    sed -e 's/#.*//' -e '/^[[:space:]]*$/d' -e 's/[[:space:]]*$//' "$l"
done)
if [ $rt = 1 ]; then
    printf '%s\n' "$core" | sed 's#^src-tl/spf/rt_core.tl$#src-tl/rt.tl#'
else
    printf '%s\n' "$core"
fi
if [ $stubs = 1 ]; then
    for s in input header zone_db tempo_db zevm zpc:zpc_main; do
        if ! printf '%s\n' "$core" | grep -qx "src-tl/spf/${s#*:}.tl"; then
            echo "src-tl/spf/drivers/stub_${s%%:*}.tl"
        fi
    done
fi
for f in "$@"; do echo "$f"; done
