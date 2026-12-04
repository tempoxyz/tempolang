#!/bin/sh
# scripts/gate-preflight.sh GROUPS: what scripts/test.sh's groups need from
# the host beyond the repository, checked before any test runs, so a fresh
# box fails with "needs X" instead of tests failing far from the cause.
# GROUPS is test.sh's GROUP (comma list; empty: the default groups). Prints
# one "needs ..." line per missing piece and exits 1 if any; prints notes
# (no exit) for what only changes how a test runs. PREFLIGHT=0 in test.sh
# skips it.
#   every group      sh, bash, jq, perl, awk, tar, sed, mktemp
#   core, node, disk, xe, store, drivers
#                    python3 (jit_stores, aara/fuzz, enc_bnd, pipe_devnet,
#                    state_disk3, xe_nst run only with it; drivers'
#                    safety runner reads its reports with it)
#   core, node, disk, xe
#                    xxd, sha256sum (node test scripts hash and dump bytes;
#                    core runs bugrev, whose cases rerun xe and node tests)
#   evm, and the default groups (which run evm)
#                    curl and bc (tests/evm fetches the fixture tree once
#                    into EVMTESTS, default ~/.cache/tl-exec/evmtests, and
#                    sums with bc)
#   rpconly, tlnet   tempo v1.18.3 at TEMPO_DIR (default
#                    ~/.cache/tempo-v1.18.3/tempo) or curl to fetch it
#   xe, node, tlnet  with conntrack loaded, nf_conntrack_max at least 65536
#                    (their tests open bursts of short loopback RPC
#                    connections; a 1024-entry table drops new ones and
#                    the requests time out far from the cause).
#                    CONNTRACK_MAX_FILE (default
#                    /proc/sys/net/netfilter/nf_conntrack_max) names the
#                    file read (tests/harness/guards.sh)
# A tree without git (an archive) is a note: bugrev copies it with tar.
# Each tool must resolve to an executable file (command -v gives a path,
# and it is -x -f): a shell built-in, function or alias of that name (a host
# shell that answers xxd itself, say through BASH_ENV) is refused as missing,
# since a stand-in that differs on one flag can turn a failing test into a
# passing one. sh and bash are checked the same way, in every group.
G=",${1:-},"
miss=0
need() { echo "needs $1: $2"; miss=1; }
has() {
  p=$(command -v "$1" 2> /dev/null) || return 1
  case $p in /*) [ -f "$p" ] && [ -x "$p" ] && return 0 ;; esac
  echo "note: $1 resolves to \"$p\", not an executable file (a shell built-in, function or alias)"
  return 1
}
in_g() { [ "$G" = ",," ] && [ "${2:-}" != named ] && return 0; for g in $1; do case $G in *",$g,"*) return 0 ;; esac; done; return 1; }
for t in sh bash jq perl awk tar sed mktemp; do has $t || need "$t" "every group (apt-get install bash jq perl gawk tar)"; done
if in_g "core node disk xe store drivers"; then has python3 || need python3 "core, node, disk, xe, store and drivers run python3 checks (apt-get install python3)"; fi
if in_g "core node disk xe"; then
  has xxd || need xxd "node test scripts dump bytes with it, and core's bugrev cases rerun them (apt-get install xxd)"
  has sha256sum || need sha256sum "node test scripts hash files with it, and core's bugrev cases rerun them (coreutils)"
fi
if in_g "evm"; then
  has curl || [ -d "${EVMTESTS:-$HOME/.cache/tl-exec/evmtests}/GeneralStateTests" ] || need curl "evm fetches its fixtures into EVMTESTS once (apt-get install curl)"
  has bc || need bc "evm sums with bc (apt-get install bc)"
fi
if in_g "rpconly tlnet" named; then
  [ -x "${TEMPO_DIR:-$HOME/.cache/tempo-v1.18.3}/tempo" ] || has curl || need "tempo v1.18.3" "rpconly and tlnet compare against it: put it at TEMPO_DIR/tempo or install curl to fetch it"
fi
if in_g "xe node" || in_g "tlnet" named; then
  cf=${CONNTRACK_MAX_FILE:-/proc/sys/net/netfilter/nf_conntrack_max}
  if [ -r "$cf" ]; then
    cm=$(cat "$cf" 2> /dev/null)
    case $cm in '' | *[!0-9]*) cm=0 ;; esac
    [ "$cm" -ge 65536 ] || need nf_conntrack_max "it is $cm, under 65536: xe, node and tlnet's RPC bursts fill the table and time out (sudo sysctl -w net.netfilter.nf_conntrack_max=262144)"
  fi
fi
git rev-parse --is-inside-work-tree > /dev/null 2>&1 || echo "note: not a git checkout: bugrev copies the tree with tar (no .git, no target/)"
exit $miss
