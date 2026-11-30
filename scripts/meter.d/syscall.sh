#!/bin/sh
# The intrinsic class (docs/ARCHITECTURE.md, "The intrinsic registry"): the
# @trusted functions that still hold a raw syscall6, call2 or mprotect
# site, which the registry's contracts are to retire, and the registry's
# syscall contracts ("// syscall " lines of src-tl/tl0c/intrinsics.tl).
# Ratchets: "Intrinsic class ratchet: raw_intrinsic_fns <= N" (it only
# falls) and "Syscall contracts ratchet: syscall_contracts <= M" (it rises
# only with a reason and a differential test).
set -eu
reg=src-tl/tl0c/intrinsics.tl
nsys=0
[ -f "$reg" ] && nsys=$(grep -c '^// syscall ' "$reg" || :)
awk '
FNR == 1 { pend = 0; inb = 0 }
{ l = $0; sub(/\/\/.*/, "", l); gsub(/"([^"\\]|\\.)*"/, "\"\"", l) }
!inb && $0 ~ /@trusted\("/ && $0 !~ /@trusted\("([^"\\]|\\.)*"\);/ { pend = 1 }
pend && !inb && l ~ /(^|[ )])fn [A-Za-z0-9_]+\(/ { inb = 1; d = 0; seen = 0; hit = 0; pend = 0 }
inb {
    if (l ~ /(^|[^A-Za-z0-9_])syscall6\(/) { hit = 1; ns++ }
    if (l ~ /(^|[^A-Za-z0-9_])call2\(/) { hit = 1; nc++ }
    if (l ~ /(^|[^A-Za-z0-9_])mprotect\(/) { hit = 1; nm++ }
    o = gsub(/\{/, "{", l); cl = gsub(/\}/, "}", l); d += o - cl; if (o) seen = 1
    if (seen && d <= 0) { inb = 0; if (hit) nf++ }
}
END {
    printf "intrinsic class: raw syscall6 sites %d, call2 %d, mprotect %d in @trusted functions\n", ns, nc, nm
    printf "meter raw_intrinsic_fns %d functions @trusted with a raw syscall6, call2 or mprotect site\n", nf
}' $(cat "$METER_DIR/files")
echo "meter syscall_contracts $nsys contracts in $reg"
