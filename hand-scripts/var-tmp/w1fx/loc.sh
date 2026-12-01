# usage: loc.sh LINE  (build the nonce driver, map the error line to file:line)
L=$(DRIVER=src-tl/tests/d3_nonce_bench.tl sh tests/node/state_disk/build.sh disk3 /var/tmp/w1fx/nb 2>&1 | tee /var/tmp/w1fx/nb.log | sed -n 's/^build0: .* rejected //p'); head -1 /var/tmp/w1fx/nb.log
E=$(sed -n 's/^tl0c: error [0-9]* line \([0-9]*\).*/\1/p' /var/tmp/w1fx/nb.log | head -1); [ -n "$E" ] || exit 0
n=0; for f in $(sh scripts/std.sh expand $L); do c=$(( $(wc -l < "$f") + 1 )); if [ $((n+c)) -ge $E ]; then echo "file $f line $((E-n))"; sed -n "$((E-n-2)),$((E-n+1))p" "$f"; break; fi; n=$((n+c)); done
