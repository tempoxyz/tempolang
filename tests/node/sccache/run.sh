#!/bin/sh
# The validator's sender cache (node/mempool.tl sc_*, sc_hint, mh_*, mp_seen
# and mp_seen_hashes' eviction) through drivers/node_sccache.tl, and a
# block's import with sender hints taken from it (drivers/node_follow.tl N
# lines, import.tl imp_hint) over the pinned presto_t4 vector
# (20636954..20636973, stateless with its prestate), no network.
# usage: tests/node/sccache/run.sh <tlc>   (from the repository root)
#  1. Unit: hit, miss, a hash one byte off missing, sc_del, a full set
#     replacing its oldest entry, a re-put refreshing an entry, a deleted
#     way reused first, a zero-prefix hash never kept, mp_seen_hashes
#     evicting a kept block's txs once, a bounded table.
#  2. Every block admitted (P) but the first tx of 20636961 (not in the
#     mempool): the hints from the cache hit every other tx, that one
#     misses, and the follower's verdicts equal the plain run's (it
#     recovers the missing sender itself).
#  3. Eviction: the blocks finalized (E, mp_seen) before their hints are
#     made: every tx misses, and the verdicts still equal the plain run's.
#  4. Tampered: 20636961's first tx with one byte of its signature changed
#     (same length) while the cache holds the original's sender: the
#     tampered tx misses (its full hash differs) and 20636961 is rejected;
#     the blocks before it are unchanged.
#  5. TL_SIGALL: the cache filled through recovery workers' jobs (J:
#     sc_job_mark, sc_job_put, as propose.tl rcw_harvest does) for every
#     block: every hint hits and the verdicts equal the plain run's.
#  6. Poisoned jobs (X: each tx's bytes posted with another tx's hash):
#     none is kept, every hint misses, the verdicts equal the plain run's.
#  7. Tampered through jobs: the cache filled from the originals' jobs,
#     20636961's first tx tampered: it misses and 20636961 is rejected.
# Exits 1 on any failure.
set -eu
TLC=$1
S=src-tl
OUT=$(mktemp -d)
trap 'rm -rf "$OUT"' EXIT
. "$S/node/sources.sh" > /dev/null
CODEC="$S/rlp.tl $S/node/rlp.tl $S/node/codec.tl $S/node/tempo.tl $S/node/sig.tl"
"$TLC" build0 $S/rt.tl $S/node/hex.tl $CRYPTO $CODEC $S/node/vectors.tl $S/node/sighash.tl $S/node/authhash.tl \
  $S/node/mempool.tl $S/drivers/node_sccache.tl -o "$OUT/sc" > /dev/null
sh scripts/node-follow/build.sh "$TLC" "$OUT/nf" > /dev/null
gzip -dc tests/node/vectors/presto_t4.txt.gz > "$OUT/v.txt"
fail=0
ok() { if [ "$1" = 1 ]; then echo "ok   $2"; else echo "FAIL $2"; fail=1; fi; }
lines() { grep -E '^(blk|summary) ' "$1" | sed -E -e 's/ us=[0-9]+ lag_ms=[0-9]+//' -e 's/ (wall_ms|blocks_per_s_x100|import_us_avg|lag_ms_avg|fin_us_avg|fin_us_max|mgas_per_s_x100)=[0-9]+//g'; }
hits() { awk '/^H / { split($2, a, "="); split($3, b, "="); h += a[2]; m += b[2] } END { printf "%d %d", h, m }' "$1"; }
# 1
echo U | "$OUT/sc" > "$OUT/u.log"
grep -q '^sc unit checks=[1-9][0-9]* fails=0$' "$OUT/u.log" && ok 1 "unit: $(cat "$OUT/u.log")" || { cat "$OUT/u.log"; ok 0 "unit"; }
"$OUT/nf" < "$OUT/v.txt" > "$OUT/plain.log"
lines "$OUT/plain.log" > "$OUT/plain.l"
NT=$(awk '/^B / { n += $4 } END { print n }' "$OUT/v.txt")
# 2: P lines for every block first (20636961's tx 0 left out), then the stream
awk '/^B / { b = $2 } /^R / { print "P " (b == 20636961 ? 0 : 999999) " " $2 }' "$OUT/v.txt" > "$OUT/p.txt"
cat "$OUT/p.txt" "$OUT/v.txt" | "$OUT/sc" > "$OUT/n.txt"
set -- $(hits "$OUT/n.txt")
[ "$1" = $((NT - 1)) ] && [ "$2" = 1 ] && ok 1 "cache hints: hit=$1 miss=$2 of $NT" || ok 0 "cache hints: hit=$1 miss=$2, want $((NT - 1))/1"
grep -v '^H ' "$OUT/n.txt" | "$OUT/nf" > "$OUT/hint.log"
lines "$OUT/hint.log" > "$OUT/hint.l"
cmp -s "$OUT/plain.l" "$OUT/hint.l" && ok 1 "a block with a tx not in the cache verifies: verdicts equal the plain run's" || ok 0 "verdicts with cache hints equal the plain run's"
grep -q "^senders hinted=$((NT - 1))$" "$OUT/hint.log" && ok 1 "follower took $((NT - 1)) senders from hints" || ok 0 "follower hinted ($(grep '^senders' "$OUT/hint.log" || echo none))"
# 3: every block finalized (mp_seen) after admission, before the hints
awk '/^R / { print "E " $2 }' "$OUT/v.txt" > "$OUT/e.txt"
cat "$OUT/p.txt" "$OUT/e.txt" "$OUT/v.txt" | "$OUT/sc" > "$OUT/ne.txt"
set -- $(hits "$OUT/ne.txt")
[ "$1" = 0 ] && [ "$2" = "$NT" ] && ok 1 "evicted on commit: hit=0 miss=$NT" || ok 0 "evicted on commit: hit=$1 miss=$2"
grep -v '^H ' "$OUT/ne.txt" | "$OUT/nf" > "$OUT/ev.log"
lines "$OUT/ev.log" > "$OUT/ev.l"
cmp -s "$OUT/plain.l" "$OUT/ev.l" && ok 1 "after eviction verdicts equal the plain run's" || ok 0 "after eviction verdicts equal the plain run's"
# 4: the last byte of the last field (the signature's s, or a 0x76
# tx's signature) of 20636961's first tx flipped, found by walking the
# block's RLP.
python3 - "$OUT/v.txt" "$OUT/vt.txt" <<'EOF'
import sys
def item(b, i):
    p = b[i]
    if p < 0x80: return i, i + 1, i + 1
    if p < 0xb8: return i + 1, i + 1 + p - 0x80, i + 1
    if p < 0xc0:
        l = p - 0xb7; n = int.from_bytes(b[i + 1:i + 1 + l], 'big'); return i + 1 + l, i + 1 + l + n, i + 1 + l
    if p < 0xf8: return i + 1, i + 1 + p - 0xc0, i + 1
    l = p - 0xf7; n = int.from_bytes(b[i + 1:i + 1 + l], 'big'); return i + 1 + l, i + 1 + l + n, i + 1 + l
def kids(b, s, e):
    out = []; i = s
    while i < e:
        a, z, _ = item(b, i); out.append((i, a, z)); i = z
    return out
src, dst = sys.argv[1], sys.argv[2]
blk = None; done = False
with open(src) as f, open(dst, 'w') as g:
    for line in f:
        w = line.split()
        if w and w[0] == 'B': blk = int(w[1])
        if w and w[0] == 'R' and blk == 20636961 and not done:
            hx = w[1][2:] if w[1].startswith('0x') else w[1]
            b = bytearray(bytes.fromhex(hx))
            s, e, _ = item(b, 0)
            parts = kids(b, s, e)
            ts, te = parts[1][1], parts[1][2]
            t0 = kids(b, ts, te)[0]
            st, a, z = t0
            body_s, body_e = a, z
            if 0x80 <= b[st] < 0xc0:
                # typed tx in a string: type byte then the RLP list
                inner = body_s + 1
                ls, le, _ = item(b, inner)
            else:
                ls, le, _ = item(b, st)
            fields = kids(b, ls, le)
            fs, fa, fz = fields[-1]          # s
            b[fz - 1] ^= 1
            line = 'R ' + b.hex() + '\n'; done = True
        g.write(line)
EOF
# the cache holds the originals (P from the untampered vector), the hints
# are made for the tampered stream
cat "$OUT/p.txt" "$OUT/vt.txt" | awk '/^P / { $2 = 999999 } { print }' | "$OUT/sc" > "$OUT/nt.txt"
set -- $(hits "$OUT/nt.txt")
[ "$1" = $((NT - 1)) ] && [ "$2" = 1 ] && ok 1 "tampered tx misses the cache: hit=$1 miss=$2" || ok 0 "tampered tx misses the cache: hit=$1 miss=$2"
grep -v '^H ' "$OUT/nt.txt" | "$OUT/nf" > "$OUT/t.log" || true
lines "$OUT/t.log" > "$OUT/t.l"
T61=$(grep '^blk 20636961 ' "$OUT/t.l" || true); P61=$(grep '^blk 20636961 ' "$OUT/plain.l" || true)
[ -n "$P61" ] && [ "$T61" != "$P61" ] && ok 1 "tampered tx rejected: 20636961 $(echo "$T61" | grep -oE '(code|status)=[^ ]*' | head -1 || echo differs)" || ok 0 "tampered tx rejected (20636961: $T61)"
grep -E '^blk 2063695[4-9] |^blk 20636960 ' "$OUT/t.l" > "$OUT/t.pre" || true
grep -E '^blk 2063695[4-9] |^blk 20636960 ' "$OUT/plain.l" > "$OUT/plain.pre"
cmp -s "$OUT/t.pre" "$OUT/plain.pre" && ok 1 "blocks before it unchanged" || ok 0 "blocks before it unchanged"
# 5
sed 's/^P /J /' "$OUT/p.txt" | awk '/^J / { $2 = 999999 } { print }' > "$OUT/j.txt"
cat "$OUT/j.txt" "$OUT/v.txt" | "$OUT/sc" > "$OUT/nj.txt"
set -- $(hits "$OUT/nj.txt")
[ "$1" = "$NT" ] && [ "$2" = 0 ] && ok 1 "jobs fill the cache: hit=$1 miss=$2 of $NT" || ok 0 "jobs fill the cache: hit=$1 miss=$2, want $NT/0"
grep -v '^H ' "$OUT/nj.txt" | "$OUT/nf" > "$OUT/j.log"
lines "$OUT/j.log" > "$OUT/j.l"
cmp -s "$OUT/plain.l" "$OUT/j.l" && ok 1 "with job-filled hints verdicts equal the plain run's" || ok 0 "with job-filled hints verdicts equal the plain run's"
grep -q "^senders hinted=$NT$" "$OUT/j.log" && ok 1 "follower took all $NT senders from job-filled hints" || ok 0 "follower hinted ($(grep '^senders' "$OUT/j.log" || echo none))"
# 6
awk '/^P / { print "X " $3 }' "$OUT/p.txt" > "$OUT/x.txt"
cat "$OUT/x.txt" "$OUT/v.txt" | "$OUT/sc" > "$OUT/nx.txt"
set -- $(hits "$OUT/nx.txt")
[ "$1" = 0 ] && [ "$2" = "$NT" ] && ok 1 "poisoned jobs never kept: hit=0 miss=$NT" || ok 0 "poisoned jobs never kept: hit=$1 miss=$2"
grep -v '^H ' "$OUT/nx.txt" | "$OUT/nf" > "$OUT/x.log"
lines "$OUT/x.log" > "$OUT/x.l"
cmp -s "$OUT/plain.l" "$OUT/x.l" && ok 1 "after poisoned jobs verdicts equal the plain run's" || ok 0 "after poisoned jobs verdicts equal the plain run's"
# 7
cat "$OUT/j.txt" "$OUT/vt.txt" | "$OUT/sc" > "$OUT/njt.txt"
set -- $(hits "$OUT/njt.txt")
[ "$1" = $((NT - 1)) ] && [ "$2" = 1 ] && ok 1 "tampered tx misses the job-filled cache: hit=$1 miss=$2" || ok 0 "tampered tx misses the job-filled cache: hit=$1 miss=$2"
grep -v '^H ' "$OUT/njt.txt" | "$OUT/nf" > "$OUT/jt.log" || true
lines "$OUT/jt.log" > "$OUT/jt.l"
JT61=$(grep '^blk 20636961 ' "$OUT/jt.l" || true)
[ -n "$P61" ] && [ "$JT61" = "$T61" ] && [ "$JT61" != "$P61" ] && ok 1 "tampered tx rejected with job-filled hints, as with none" || ok 0 "tampered tx rejected with job-filled hints (20636961: $JT61)"
[ "$fail" = 0 ] && echo "sccache: ok" || { echo "sccache: FAIL"; exit 1; }
