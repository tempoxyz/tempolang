#!/bin/sh
# The memory-bound meter (tl0c/mem.tl, docs/ARCHITECTURE.md "Memory
# bounds"): tlc mem0 over every test driver program (src-tl/tests/*.files)
# and the node builds (the follower, lite and full state; the validator,
# full, xe and disk3 state). A program or build counts as bounded when its
# whole process bound, "mem total" (a form in its @mem_input inputs), is
# finite; a node build also counts the sites that leave its mappings
# without a bound ("mem why ... maps" lines: an allocation with no proven
# size or count, a call into a cycle that maps) and its forked children
# ("mem child" lines: the parent's bound plus the child block's own).
#   scripts/mem-meter.sh        prints "mem programs N bounded B",
#                               "mem builds N bounded B mapping_causes C
#                               children K" with a line per
#                               build, "mem escapes E" (@mem_once and
#                               @mem_grow in src-tl, tests aside) and
#                               "mem resident R": the node builds' fixed
#                               mappings with a resident bound (@mem_fill
#                               claims that hold, "mem fill ... form" lines)
# $TL0C: the compiler (default seed/tlc); MEM_JOBS: parallel jobs (4).
set -u
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
tlc=${TL0C:-$root/seed/tlc}
case $tlc in /*) ;; *) tlc=$root/$tlc ;; esac
T=$(mktemp -d "${TMPDIR:-/tmp}/memmeter.XXXXXX")
trap 'rm -rf "$T"' EXIT INT TERM
j=${MEM_JOBS:-4}
# the node builds, captured as tests/node/check0/run.sh captures them
SELF=$root/tests/node/check0/run.sh
for b in follow follow_full validator validator_xe validator_disk3; do
  (
  export C0_TLC=$tlc C0_OUT=$T/n_$b
  case $b in
    follow) sh scripts/node-follow/build.sh "$SELF" "$T/b_$b" ;;
    follow_full) STATE_FILES=full sh scripts/node-follow/build.sh "$SELF" "$T/b_$b" ;;
    validator) sh scripts/node-devnet/build-validator.sh "$SELF" "$T/b_$b" ;;
    validator_xe) STATE_FILES=xe sh scripts/node-devnet/build-validator.sh "$SELF" "$T/b_$b" ;;
    validator_disk3) STATE_FILES=disk3 sh scripts/node-devnet/build-validator.sh "$SELF" "$T/b_$b" ;;
  esac > /dev/null 2>&1
  "$tlc" mem0 < "$T/n_$b.tl" > "$T/n_$b.mem" 2>&1
  ) &
done
# the drivers' programs
for fl in src-tl/tests/*.files; do
  nm=$(basename "$fl" .files)
  ( cd src-tl && for f in $(bash ../scripts/list.sh "tests/$nm.files" 2> /dev/null || cat "tests/$nm.files"); do cat "$f"; printf '\n\034'; done ) > "$T/p_$nm.tl" 2> /dev/null || continue
  echo "$nm"
done > "$T/progs"
xargs -P "$j" -I{} sh -c '"$1" mem0 < "$2/p_$3.tl" > "$2/p_$3.mem" 2>&1 || :' _ "$tlc" "$T" {} < "$T/progs"
wait
np=0; nb=0
while read -r nm; do
  grep -q '^mem total ' "$T/p_$nm.mem" || continue
  np=$((np + 1))
  grep -q '^mem total unbounded' "$T/p_$nm.mem" || nb=$((nb + 1))
done < "$T/progs"
echo "mem programs $np bounded $nb"
bb=0; mc=0; nk=0; rs=0
for b in follow follow_full validator validator_xe validator_disk3; do
  f=$T/n_$b.mem
  tot=$(sed -n 's/^mem total \([^ ]*\).*/\1/p' "$f")
  c=$(grep -c '^mem why line [0-9]* fn [^ ]* maps' "$f" || :)
  k=$(grep -c '^mem child line ' "$f" || :)
  [ -n "$tot" ] || { echo "mem build $b FAIL: no mem0 report: $(head -c 200 "$f")"; continue; }
  [ "$tot" = unbounded ] || bb=$((bb + 1))
  mc=$((mc + c))
  nk=$((nk + k))
  r=$(grep -c '^mem fill .* form ' "$f" || :)
  rs=$((rs + r))
  echo "mem build $b total $tot mapping_causes $c children $k"
done
echo "mem builds 5 bounded $bb mapping_causes $mc children $nk"
ne=$(grep -rlE '@mem_(once|grow)\(' src-tl --include='*.tl' | grep -v '^src-tl/tests/\|^src-tl/tl0c/' | xargs -r grep -ohE '@mem_(once|grow)\(' | wc -l)
echo "mem escapes $ne"
echo "mem resident $rs"
