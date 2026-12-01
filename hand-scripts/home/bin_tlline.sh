#!/bin/sh
# usage: tlline LINE file...  -> file:line of the build0 stream line
L=$1; shift
acc=0
for f in "$@"; do
  n=$(wc -l < "$f"); n=$((n+1))
  if [ $L -le $((acc+n)) ]; then echo "$f:$((L-acc))"; sed -n "$((L-acc))p" "$f"; exit 0; fi
  acc=$((acc+n))
done
echo "past end"
