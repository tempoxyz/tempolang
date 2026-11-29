#!/bin/sh
# tl's built-in fork schedules (node/import.tl imp_init) against Rust tempo's
# chainspecs, pinned in rust_tempo_<tag>.txt (src-tl/node/forks.sh's V lines of
# crates/chainspec/src/genesis/<chain>.json at that tag): a follower started
# without V lines must run each named chain under Rust's schedule, so a fork
# Rust schedules that tl does not (or the other way round, or another time)
# fails here. The import driver's P line prints the schedule in force.
#   presto (4217), moderato (42431): built-in (C line only) = pinned.
#   every pinned chain: its pinned V lines read back unchanged (the V path).
#   1337 without V lines: the T13 localnet (T0..T13 at 0, T14 and T15 not
#     scheduled), not Rust's dev chainspec (see the pinned file's header).
# usage: tests/node/fork_schedule/run.sh <tlc>   (from the repository root)
set -eu
TLC=$1
D=tests/node/fork_schedule
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
sh scripts/node-witness/build-import.sh "$TLC" "$W/import"
fail=0
f() { echo "fork_schedule: FAIL $*"; fail=1; }
for pin in $D/rust_tempo_*.txt; do
  for id in $(awk '$1 == "C" { print $2 }' "$pin"); do
    name=$(awk -v id="$id" '$1 == "C" && $2 == id { print $3 }' "$pin")
    awk -v id="$id" '$1 == "C" { on = ($2 == id); next } on && $1 == "V"' "$pin" > "$W/want"
    [ -s "$W/want" ] || f "$name: no V lines pinned"
    # the chain's own V lines read back unchanged
    { echo "C $id"; cat "$W/want"; echo P; } | "$W/import" | grep '^V ' > "$W/got_v" || :
    cmp -s "$W/want" "$W/got_v" || f "$name: V lines do not read back: $(diff "$W/want" "$W/got_v" | tr '\n' ' ')"
    [ "$id" = 1337 ] && continue
    # the built-in schedule (no V lines) is Rust's
    printf 'C %s\nP\n' "$id" | "$W/import" | grep '^V ' > "$W/got" || :
    if cmp -s "$W/want" "$W/got"; then
      echo "fork_schedule: $name built-in = $(basename "$pin" .txt) ($(wc -l < "$W/want") forks)"
    else
      f "$name: built-in schedule differs from $(basename "$pin"): $(diff "$W/want" "$W/got" | grep '^[<>]' | tr '\n' ' ')"
    fi
  done
done
# 1337: the T13 localnet
printf 'C 1337\nP\n' | "$W/import" | grep '^V ' > "$W/got" || :
seq 1 17 | sed 's/.*/V & 0/' > "$W/want"
cmp -s "$W/want" "$W/got" || f "1337: not the T13 localnet: $(tr '\n' ' ' < "$W/got")"
# the drift check bites: a schedule one second off is caught
printf 'C 42431\nV 18 1795532401\nP\n' | "$W/import" | grep -q '^V 18 1795532401$' || f "V override not applied"
[ "$fail" = 0 ] && echo "fork_schedule: ok"
exit "$fail"
