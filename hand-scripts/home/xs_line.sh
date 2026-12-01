#!/bin/sh
# xs_line.sh LINE file... : the file and line of a global build0 line
L=$1; shift
off=0
for f in "$@"; do
  n=$(wc -l < "$f")
  if [ "$L" -le $((off + n + 1)) ]; then echo "$f:$((L - off))"; sed -n "$((L - off - 2)),$((L - off + 2))p" "$f"; exit 0; fi
  off=$((off + n + 1))
done
