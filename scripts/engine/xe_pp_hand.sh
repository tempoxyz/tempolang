#!/bin/bash
# xe_pp_hand.sh: the leader's on-CPU / r3 roots wait / sealer wait / other
# split on a Hand (direction only; results count from the bench box:
# xe_pp_ab.sh), TL_XE=4 against TL_XE=4 TL_XE_RSEAL=1 and TL_XE=4
# TL_XE_RSEAL=1 TL_PIPE=1 TL_PIPE_TS=BMS (the builder's timestamps: the block executed
# ahead takes the next call's; docs/engine/xe_pipe_roots.md step 3) on one
# offline builder (XE_PIPE=1 PIPE_PROPOSE=1 FULL_R3=1, roots through r3 with
# TL_FULL_R3=1): txgen transfers (45% transfer, 55% transferWithMemo) of
# ACCOUNTS senders holding only storage, blocks of NB_MAXTX, N interleaved
# rounds. The leader's main thread sampled every 10 ms from /proc (psamp.py's
# serial-thread method: state, and for a blocked one the function its
# syscall returns to, from the build's symbols): on_cpu (R), r3 (a wait in
# an r3 function: the state root), z (in an x4 function: the sealer's
# answer), other. Each run's chain is checked against the first arm's
# (byte for byte, but for one trailing empty block: tests/node/xe_pp).
#   bash scripts/engine/xe_pp_hand.sh [N]     (from a checkout's root)
# env: W (work dir, default ~/.cache/xe-pp-hand), ACCOUNTS (4000), PER (12),
# NB_MAXTX (4000), BMS (2000)
set -eu
N=${1:-3}
W=${W:-$HOME/.cache/xe-pp-hand}; mkdir -p "$W"
ACC=${ACCOUNTS:-4000}; PER=${PER:-12}; MX=${NB_MAXTX:-4000}; BMS=${BMS:-2000}
out=$(W=$W ACCOUNTS=$ACC PER=$PER TXG=1 ZMIX="45 55 0 0" BMS=$BMS FEED=0 RCW=0 SIGNERS=4 VALID=25 NB_MAXTX=$MX TL_NB_NOACCT=1 \
  GENESIS=tests/node/val_full/genesis.json.gz XE_PIPE=1 XE=4 PIPE_PROPOSE=1 FULL_R3=1 CHECK=0 TL_FULL_R3=1 TLC=tests/crypto/tlc.sh sh scripts/node-build/bench.sh 2>&1) || { echo "$out" | tail -3; exit 1; }
in=$(echo "$out" | sed -n 's/^bench: input //p' | tail -1)
nb=$(ls -td "$W"/bin-*/ | head -1)nb-pp-xe-xepipe-r3
# the build's symbols (the same sources, tlc build0 syms)
if [ ! -s "$nb.syms" ]; then
  STATE_FILES=xe XE_PIPE=1 PIPE_PROPOSE=1 FULL_R3=1 KEEP_SRC="$W/src.tl" sh scripts/node-build/build.sh tests/crypto/tlc.sh "$W/nb.tmp" > /dev/null
  cmp -s "$W/nb.tmp" "$nb" || { echo "xe_pp_hand: the rebuilt builder differs from bench.sh's" >&2; exit 1; }
  "${TL0C:-seed/tlc}" build0 syms < "$W/src.tl" > "$nb.syms"
fi
echo "xe_pp_hand: input $in, builder $nb, $(nproc) CPUs, load $(cut -d' ' -f1 /proc/loadavg)"
for i in $(seq 1 "$N"); do
  for arm in b r p; do
    case $arm in b) e="TL_XE=4" ;; r) e="TL_XE=4 TL_XE_RSEAL=1" ;; *) e="TL_XE=4 TL_XE_RSEAL=1 TL_PIPE=1 TL_PIPE_TS=$BMS" ;; esac
    # shellcheck disable=SC2086
    python3 - "$nb" "$nb.syms" "$in" "$W/$arm$i" "$BMS" $e <<'PY'
import sys, os, subprocess, time, bisect, collections
nb, syms, inp, tag, bms = sys.argv[1:6]; envs = sys.argv[6:]
S = []
for l in open(syms):
    f = l.split()
    if len(f) >= 2 and all(c in '0123456789abcdef' for c in f[0]): S.append((int(f[0], 16), f[1]))
S.sort(); SA = [a for a, _ in S]
def fn(pc):
    i = bisect.bisect_right(SA, pc) - 1
    return S[i][1] if i >= 0 else '?'
env = dict(os.environ, TL_FULL_R3='1', NB_MAXTX=os.environ.get('NB_MAXTX', '4000'), TL_NB_NOACCT='1')
for e in envs:
    k, v = e.split('=', 1); env[k] = v
o = open(tag + '.out', 'w')
p = subprocess.Popen([nb, bms, '0', '0', '0', '1', '0', '0', '1', '0'], stdin=open(inp), stdout=o, stderr=subprocess.DEVNULL, env=env)
st = collections.Counter(); fns = collections.Counter(); t0 = time.time()
while p.poll() is None:
    try:
        s = open('/proc/%d/task/%d/stat' % (p.pid, p.pid)).read(); sc = open('/proc/%d/task/%d/syscall' % (p.pid, p.pid)).read().split()
    except Exception:
        break
    state = s[s.rfind(')') + 2]
    if state == 'R':
        st['on_cpu'] += 1
    elif len(sc) >= 9:
        f = fn(int(sc[8], 16)); fns[f] += 1
        st['r3' if 'r3' in f else ('z' if f.startswith('x4_') else 'other')] += 1
    else:
        st['other'] += 1
    time.sleep(0.01)
p.wait(); o.close()
n = sum(st.values()) or 1
res = [l for l in open(tag + '.out') if l.startswith('RESULT blocks=')]
kv = dict(x.split('=', 1) for x in res[0].split()[1:] if '=' in x) if res else {}
print('%s %s wall_s=%.1f samples=%d on_cpu=%.1f%% r3=%.1f%% z=%.1f%% other=%.1f%% tx_per_s=%s root_tx_s=%s seal_tx_s=%s pp_piped=%s waits=%s' % (
    os.path.basename(tag), ' '.join(envs), time.time() - t0, n, 100.0 * st['on_cpu'] / n, 100.0 * st['r3'] / n, 100.0 * st['z'] / n, 100.0 * st['other'] / n,
    kv.get('tx_per_s'), kv.get('root_tx_s'), kv.get('seal_tx_s'), kv.get('pp_piped', '-'), fns.most_common(4)))
PY
    grep '^[ASBR] ' "$W/$arm$i.out" > "$W/$arm$i.ch" || :
  done
  # the chains: each arm's the first arm's (one trailing empty block aside)
  for arm in r p; do
    if cmp -s "$W/b$i.ch" "$W/$arm$i.ch"; then echo "xe_pp_hand: round $i: $arm chain = b chain"
    elif [ $(($(grep -c '^B ' "$W/b$i.ch") - $(grep -c '^B ' "$W/$arm$i.ch"))) = 1 ] && cmp -s "$W/$arm$i.ch" <(head -n -2 "$W/b$i.ch"); then echo "xe_pp_hand: round $i: $arm chain = b chain but its trailing empty block"
    else echo "xe_pp_hand: round $i: $arm chain DIFFERS: $(cmp "$W/b$i.ch" "$W/$arm$i.ch" 2>&1 | head -1)"; fi
  done
done
