#!/bin/sh
# Build a fuzz harness (src-tl/tests/fuzz/NAME.files) in three flavors:
#
#   scripts/fuzz-build.sh NAME [OUTDIR]     (default OUTDIR target/fuzz)
#
#   OUTDIR/NAME        plain: the reproducer, the same code a test would run
#   OUTDIR/NAME.cov    TL_COV=1: edge counters for the fuzzer (fast)
#   OUTDIR/NAME.asan   TL_COV=1 TL_ASAN=1: counters and ASan checks (slower,
#                      catches out-of-bounds raw accesses and, with
#                      src-tl/tests/fuzz/zalloc.tl, use after free)
#   OUTDIR/NAME.dict   the AFL dictionary: fuzz/dict/NAME.dict, if any, and
#                      the constants and strings of the sources
#                      (fuzz/dict-from-src.py)
#
# The compiler is $TL0C (default seed/tlc); it must know TL_COV and
# TL_ASAN (src-tl/tl0c/san.tl): a seed built before them ignores both.
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
name=${1:?usage: scripts/fuzz-build.sh NAME [OUTDIR]}
out=${2:-$root/target/fuzz}
list=$root/src-tl/tests/fuzz/$name.files
[ -f "$list" ] || { echo "fuzz-build: no $list" >&2; exit 2; }
mkdir -p "$out"
files=$(sed -e '/^#/d' -e '/^$/d' -e "s|^|$root/src-tl/|" "$list")
unset TL_COV TL_ASAN
"$root/scripts/build0.sh" -o "$out/$name" $files
TL_COV=1 "$root/scripts/build0.sh" -o "$out/$name.cov" $files
TL_COV=1 TL_ASAN=1 "$root/scripts/build0.sh" -o "$out/$name.asan" $files
{
    [ -f "$root/fuzz/dict/$name.dict" ] && cat "$root/fuzz/dict/$name.dict"
    if [ -f "$root/fuzz/dict-from-src.py" ]; then
        python3 "$root/fuzz/dict-from-src.py" "$list" 2>/dev/null || :
    fi
} > "$out/$name.dict"
echo "fuzz-build: $out/$name{,.cov,.asan,.dict}"
