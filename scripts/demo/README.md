# Live demo: tempolang xe at 300k tx/s offered

`scripts/demo/demo.sh` runs the lone in-memory xe validator under the tip20 load
from [docs/REAL_STATE.md](../../docs/REAL_STATE.md) (the 246k tx/s row) and prints a
live readout. It is a thin wrapper over `scripts/engine/xe_box.sh`, which does
the clock gate, the run, the verify and the row.

```
scripts/demo/demo.sh            # clock gate, 45 s at 300k offered, live readout, summary
VERIFY=1 scripts/demo/demo.sh   # the same, then Rust tempo replays every block (about an hour)
```

Once a second, the readout prints what the node's RPC reports: block height,
txs in the newest block, tx/s over the last 5 s of block timestamps, and the
running total. The run ends with
`RESULT <mean tx/s> block p50/p99 <blocks> <txs>`. The mean, p50/p99 and block
count come from xe_box.sh's row (load_sum.py); the total comes from the readout.
With `VERIFY=1` it then prints `VERIFIED Rust tempo replayed N of N blocks`, or
`NOT VERIFIED` and exits 1.

## What runs

This is one validator with no peers: no consensus runs over a network, so the
number is single-node execution and sealing, not network throughput. Four
validators on one box reach about 80k tx/s today (after f2aeae6).

- One xe validator (`tempolang@mem`, the same-leader shortcut TL_SLEAD on by default)
  on CPUs 0-23, MEM_CAP=64G, with /data on tmpfs.
- txgen on the same box over loopback (CPUs 24-95,120-191, 8 pipes, 600 accounts),
  the tip20 preset on bloat1gf, 300k tx/s offered for 45 s, cold.
- The documented 300k arguments: `TL_XE=4 TL_XE_SRC=1 TL_FULL_R3=1 TL_PAR=0
  TL_WARM_BUILD=0 TL_XE_ACCTS=262144 TL_RPCW=8 TL_RPC_HOLD=220000
  TL_POOL_PENDING=240000 TL_XE_FIN_W=1`, GATE_MIN=3700.

Overrides: `TPS`, `DURATION`, `BUNDLE` (default: the newest `/data/storage/bundle/xe-*`),
`TAG`, `GATE_MIN`, `DEMO_ARGS` (more `VAR=value` words passed to `xe_box.sh run`).

## Box setup (once)

On a c7i.metal-48xl (192 vCPU, 377 GiB), from a checkout's root:

```
sudo mkdir -p /data && sudo mount -t tmpfs -o size=220G,noatime tmpfs /data
sudo -E bash -c 'ulimit -n 1048576; bash scripts/engine/xe_box.sh setup'   # Rust tempo 1.19.0, txgen, bloat1gf
STATE_FILES=xe bash scripts/engine/xe_box.sh pack /data/storage/bundle/xe-$(git rev-parse --short=9 HEAD)
```

On c7i the clock gate reads about 3,795 MHz, so the demo sets GATE_MIN=3700
(the default is 3900). Each run starts from a fresh copy of the bloat1gf import, so
runs can follow one another. A tag's results stay in `/data/storage/results/<tag>.*`.
