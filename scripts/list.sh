#!/bin/sh
# Prints a build list (src-tl/tests/NAME.files) one path per line, relative to
# src-tl/. The word @exec stands for tl-exec's list (tests/evm/files.sh: the
# src-tl/exec/build.d/*.list files in name order), so a test that builds on
# tl-exec names only its own files and never goes stale. The std modules the
# files use ("use std::NAME;", scripts/std.sh) are put in. Run from the root.
#   scripts/list.sh src-tl/tests/exec_smoke.files
set -e
l=$(for w in $(cat "$1"); do
  case $w in
    @exec) bash tests/evm/files.sh | sed -e 's|^src-tl/||;t' -e 's|^|../|' ;;
    *) echo "$w" ;;
  esac
done)
r=$(pwd)
# shellcheck disable=SC2086
cd src-tl && sh "$r/scripts/std.sh" expand --prefix '' $l
