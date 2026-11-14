#!/usr/bin/env bash
# SPF purity check (docs/ARCHITECTURE.md, Zone SPF). Fails when
#  - a core file (every file tests/spf/files.sh lists from src-tl/spf/build.d/*.list) calls
#    an impure intrinsic: syscall6, argv, argc, mmap, mprotect, exit, read, write (file I/O),
#    or names a clock / random / file syscall helper;
#  - a core file calls into generated code: call2 is allowed only as call2(NAME, ...) where
#    NAME is a global entry address no core file assigns. The shared crypto (keccak.tl,
#    sha256.tl, secp256k1.tl) dispatches to code its *_jit.tl files build, guarded by
#    NAME != 0; those files are never core, so NAME stays 0 and the tl0 path runs;
#  - the core lists name a driver, a stub or src-tl/rt.tl (the impure runtime);
#  - the driver (src-tl/spf/drivers/spf_main.tl) does not enter seccomp strict mode
#    (prctl 157, PR_SET_SECCOMP 22, SECCOMP_MODE_STRICT 1) before its call to spf_run.
# At run time seccomp strict mode then kills the process on any syscall but read, write,
# _exit and sigreturn, so a core that slipped past this source check cannot pass a fixture.
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
cd "$root"
bad=0
files=$(tests/spf/files.sh)
[ -n "$files" ] || { echo "purity: empty core list" >&2; exit 1; }
strip() { sed -e 's#//.*##' -e 's/"[^"]*"/""/g' "$@"; }
core_src=$(for f in $files; do [ -f "$f" ] && strip "$f"; done)
core_code=$(grep -vE '^[[:space:]]*var[[:space:]]' <<< "$core_src" || true)
for f in $files; do
    case "$f" in
        src-tl/rt.tl|src-tl/spf/drivers/*|*stub*)
            echo "purity: $f must not be in the core lists"; bad=1; continue ;;
    esac
    [ -f "$f" ] || { echo "purity: $f (listed) is missing"; bad=1; continue; }
    # strip // comments and string initializers, then look for the impure calls
    hits=$(strip "$f" | grep -nE '(^|[^A-Za-z0-9_])(syscall6|argv|argc|mmap|mprotect|exit|read|write|clock_gettime|gettimeofday|getrandom|rdtsc|open|openat)[[:space:]]*\(' || true)
    if [ -n "$hits" ]; then
        echo "purity: $f uses an impure intrinsic:"
        printf '%s\n' "$hits" | sed 's/^/    /'
        bad=1
    fi
    # call2(NAME, ...): NAME a bare global that no core file assigns.
    while IFS= read -r hit; do
        [ -n "$hit" ] || continue
        name=$(printf '%s\n' "$hit" | sed -nE 's/.*(^|[^A-Za-z0-9_])call2[[:space:]]*\([[:space:]]*([A-Za-z_][A-Za-z0-9_]*)[[:space:]]*,.*/\2/p')
        if [ -z "$name" ]; then
            echo "purity: $f calls generated code through an expression:"; echo "    $hit"; bad=1; continue
        fi
        if ! grep -qE "^[[:space:]]*var[[:space:]]+$name[[:space:]]*:" <<< "$core_src"; then
            echo "purity: $f: call2 target $name is not a core global:"; echo "    $hit"; bad=1; continue
        fi
        if grep -qE "(^|[^A-Za-z0-9_.])$name[[:space:]]*=([^=]|$)" <<< "$core_code"; then
            echo "purity: $f: call2 target $name is assigned in the core:"; echo "    $hit"; bad=1
        fi
    done <<< "$(strip "$f" | grep -nE '(^|[^A-Za-z0-9_])call2[[:space:]]*\(' || true)"
done
drv=src-tl/spf/drivers/spf_main.tl
code=$(sed -e 's#//.*##' "$drv")
pr=$(printf '%s\n' "$code" | grep -nE 'syscall6\(SM_SYS_PRCTL, SM_PR_SET_SECCOMP, SM_SECCOMP_MODE_STRICT' | head -1 | cut -d: -f1)
run=$(printf '%s\n' "$code" | grep -nE '\bspf_run\(' | head -1 | cut -d: -f1)
if [ -z "$pr" ] || [ -z "$run" ] || [ "$pr" -ge "$run" ]; then
    echo "purity: $drv must call prctl(PR_SET_SECCOMP, SECCOMP_MODE_STRICT) before spf_run"; bad=1
fi
for c in 'SM_SYS_PRCTL = 157;' 'SM_PR_SET_SECCOMP = 22;' 'SM_SECCOMP_MODE_STRICT = 1;'; do
    grep -q "const $c" "$drv" || { echo "purity: $drv: expected const $c"; bad=1; }
done
if [ $bad = 0 ]; then
    echo "purity: ok ($(printf '%s\n' $files | wc -l) core files)"
fi
exit $bad
