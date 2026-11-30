#!/bin/sh
# Builds net/p2p_fetch.tl (scripts/node-follow/p2p.sh's block source) with the seed,
# from its source list src-tl/net/p2p_fetch.list (repository-relative paths)
# and the std modules they use (scripts/std.sh).
# usage: scripts/node-follow/build-p2p.sh <tl0c> <out binary>   (from anywhere)
set -eu
R=$(cd "$(dirname "$0")/../.." && pwd)
T=$(mktemp); trap 'rm -f "$T"' EXIT
for f in $(cd "$R" && sh scripts/std.sh expand $(cat src-tl/net/p2p_fetch.list)); do
  case $f in /*) cat "$f" ;; *) cat "$R/$f" ;; esac; printf '\n\034'
done > "$T"
"$1" build0 < "$T" > "$2"
chmod +x "$2"
echo "built $2"
