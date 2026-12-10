#!/bin/sh
# Storage scorecard axis "load": sustained txgen load on the datadir import.sh
# left (docs/ARCHITECTURE.md, "Storage scorecard"; docs/REAL_STATE.md).
#   scripts/storage/load.sh <impl> <dataset>
#   CPUS=0-7 MEM_CAP=24G COLD=1 scripts/storage/load.sh tempolang bloat10g
# Both implementations run the same way: the imported datadir is copied
# (unmeasured) to $SD/dd/load-<impl>-<dataset>, regenesis writes the
# one-validator devnet genesis of startup.sh into the copy, and the node runs as
# a lone validator (consensus on 127.0.0.1:8000, HTTP RPC on $PORT) with the
# argv of tempo's bench-e2e.nu (scripts/storage/txgen.nu node-args: its base
# args and E2E_LOCAL_RETH_ARGS, each one the binary lacks dropped and logged),
# taskset -c $CPUS, MEM_CAP and COLD as every axis. The copy is deleted after.
# Then two txgen phases of DURATION s (default 90) at TPS offered (default
# 50000), bench-e2e.nu's PRESET (default tip20) through its own
# txgen-run-preset-pipeline (txgen.nu pipeline; accounts funded by the dump,
# each phase its own 1,000, below):
#   cold  right after the node answers (COLD=1: page cache dropped at start)
#   warm  on the same running node, right after cold
# (PHASES: the phases to run, default "cold warm"; PHASES=cold for a node
# whose warm phase is not a number, docs/REAL_STATE.md "Ceiling")
# Mixed presets (a mix of two or more entries, e.g. PRESET=public-mix): tempo's
# pipeline reads mix weights as gas shares through txgen's --gas-weighted-mix,
# which samples gas with eth_simulateV1; tempolang's RPC has none, so the flag
# is dropped for both implementations (the wrapper below) and, with LOAD_MIX=gas
# (the default), the spec runs from a copy of tempo's txgen assets in
# $out/txgen whose mix weights mixw.py turned into count weights proportional
# to share / gas per transaction (its GAS table, each entry's source beside it;
# LOAD_MIX_GAS="entry=gas,..." overrides), so the included gas shares are the
# preset's and both implementations get the same stream. The derived weights
# go to stderr and $out/mix-weights. LOAD_MIX=count runs the preset's weights
# as counts. A one-entry preset (tip20) runs unchanged either way. A preset
# that deploys fixtures in its setup (public-mix and its family, the vault
# presets: txgen.nu fixture-preset) runs once per node, so it takes PHASES=cold
# (its default), TXGEN_PIPES=1 and WORKLOAD=hot; it needs the dataset's chain
# 1337 with T10+ (zone portals) and nonzero bloat, as tempo's pipeline checks.
# SKEW_RECIPIENTS=FILE (with PRESET=realmix): its recipients only, a list
# scripts/storage/skew_holders.py makes (holders whose balance slots share a
# prefix: r3 regions' skewed load).
# PRESET=realmix: this checkout's scripts/storage/presets/realmix.yml (four
# TIP-20 tokens, fees in non-default tokens through the FeeAMM, sponsored
# transactions, memo transfers, 2D and protocol nonces with 300 s valid_before,
# 1-, 2- and 3-call sizes; its header has the shares), run from a copy of
# tempo's txgen assets with its weights as counts (LOAD_MIX=count) and
# WORKLOAD=hot. Its setup (realmix-setup.yml: the sponsors' pathUSD and the
# FeeAMM pools' liquidity) runs once per node after the node answers and before
# the phases, from the dev genesis's pathUSD issuer, and realmix_check.py checks
# it landed (metric realmix_setup); the phases then run without setup, with any
# TXGEN_PIPES and both phases.
# Per phase, from the node's own blocks over RPC (load_sum.py; txgen's report
# exists only when every transaction was included): tps, mgas_s, block time
# p50/p99 over the blocks after the first 5, read_b_per_tx: bytes the
# block device holding the datadir read over the phase per included tx (read
# amplification: the state bytes a payment costs from disk), and cpu_us_tx and
# cpu_cores: the node cgroup's CPU (cpu.stat usage_usec, sampled every SB_TICK
# s over the phase) between the first and the last block tps counts, per
# transaction tps counts and per second of its span (null without a cgroup).
# The run's cpu_ms_life is the cgroup's CPU over the node's whole life
# (startup, every phase, drains and the chain's read): the metric named
# cpu_ms before 2026-11-30. Needs
# TXGEN_TEMPO_BIN, TXGEN_BENCH_BIN, nu >= 0.117.0 and uv (setup.sh bin
# installs both into $SD/bin, first on PATH here; without them the load stops
# before the node starts); the reference's source at $SD/src/tempo.
# A node that ends on its own before the harness stops it (a halt, a crash, a
# signal) is reported as such: "the node exited during <phase> (status N)" on
# stderr with its log's last lines, load_<phase> node_exited 1, the phases
# after it skipped, and load node_exit N (null when the node ran to the stop).
# Without it a node gone mid-phase looked like a txgen fault: every send
# refused, and txgen-<phase>.log's first lines ("count=Some(0)", "Total Sent:
# 0") are only the pipeline's setup check, printed by every phase.
# WORKLOAD=cold: the cold-heavy load (docs/ENGINE.md section 2) instead of
# the scoreboard's hot one (WORKLOAD=hot, the default, unchanged): the same
# preset with its recipients drawn uniformly from the dump's unsignable
# bloat holders (holders.py: [SIGNABLE, HOLDERS), ~41.9M at 10 GiB, ~419M at
# 100 GiB, each holding every token), so each transfer reads and writes one
# cold balance slot and one never-read TIP-403 receive-policy slot, and its
# senders from LOAD_ACCOUNTS (default SIGNABLE / 2: 5,000 of a dump's
# 10,000) of the signable holders per phase. The same spec and seed drive
# both implementations. Its metrics are axes coldload, coldload_cold and
# coldload_warm.
# WORKLOAD=disk: the load that makes the store use the device
# (docs/engine/disk_budget.md): WORKLOAD=cold's uniform recipients, its
# senders spread over every signable holder (LOAD_ACCOUNTS defaults to
# SIGNABLE / (2 * TXGEN_PIPES): each pipeline of each phase its own share, so
# on a dataset made with SIGNABLE in the millions and the fast-signers txgen
# both the debit and the credit of a transfer land on a key the record table
# has not seen: 2 balance reads and 2 balance writes a transfer, uniform), and
# LOAD_DROP=1 (below). Metrics on axes diskload, diskload_cold and
# diskload_warm. Meant for bloat100gf-sized state (100 GiB, past MEM_CAP and
# the record table's TL_V3_RT_MIB), with SIGNABLE large enough that the
# phase's senders alone outgrow the table (calc in disk_budget.md).
# LOAD_DROP=1 (WORKLOAD=disk's default, 0 otherwise): every LOAD_DROP_S s (1)
# of each phase, POSIX_FADV_DONTNEED over every file of the node's datadir
# copy (scripts/storage/diskio.py), so its clean page cache keeps going and
# reads the cache used to absorb reach the device.
# Every phase also reports what it asked of the datadir's device (diskio.py,
# sampled each second; md arrays counted at their member disks) over the
# window tps counts: dev_r_iops, dev_w_iops, dev_r_mbs, dev_w_mbs,
# dev_r_ops_tx, dev_w_ops_tx, dev_r_b_tx, dev_w_b_tx, dev_peak_iops, and
# against DISK_CEIL ("riops=N,wiops=N,rmbs=N,wmbs=N", the device's fio
# ceilings; default: the bench box's, docs/engine/disk_budget.md) the
# percentage used: dev_r_iops_pct, dev_w_iops_pct, dev_r_bw_pct, dev_w_bw_pct
# and dev_util_pct (100: each side at its ceiling; a mix saturates near
# 75). node_* is the same for the node
# cgroup's own IO (io.stat), and <log>.d/disk-<phase>.procs each of its
# processes' read and write MB/s and share of the ceiling bandwidth
# (/proc/PID/io), busiest first (proc_top_bw_pct: the busiest one's).
# LOAD_BIOHIST=1 (root, bpftrace): each phase also traces the block layer and
# the page cache (scripts/storage/biohist.sh) and reports bio_r_*: device
# reads, per transaction, bytes per read (mean, p50, p90), the read-size
# histogram (bio_r_le4k_pct .. bio_r_gt128k_pct) and readahead's share;
# bio_w_* for writes; pc_hit_pct, the page cache's hit rate (system-wide).
# TXGEN_SSH=<user@host>: txgen on another box (two-box mode, for offered
# rates one box's spare cores cannot generate): the node's RPC and metrics
# bind NODE_HTTP_ADDR (default 0.0.0.0 in this mode, else 127.0.0.1), and
# each pipeline runs on that host over ssh (BatchMode) against
# http://TXGEN_NODE_HOST:PORT, TXGEN_NODE_HOST being this box's address as the
# txgen box reaches it. The txgen box needs the same paths as this one: the
# checkout ($SB_ROOT), $SD/src/tempo, TXGEN_TEMPO_BIN, TXGEN_BENCH_BIN, nu
# and uv on PATH; $out (specs and wrappers) is copied there before each
# phase and its reports copied back after. TXGEN_CPUS then names the txgen
# box's cores. Every result gets load txgen_remote 1 (0 on this box).
# Two-box setup: the txgen box needs sshd reachable from this box (key-only;
# boxes whose sshd is masked can bind it to their public address and allow
# only this box), and its firewall must admit the node's RPC and metrics
# source ports from this box when those ports are NOTRACKed (untracked
# replies match no ESTABLISHED rule).
set -eu
. "$(dirname "$0")/lib.sh"; . "$(dirname "$0")/impl.sh"
impl=$1; ds=$2
bin=$(impl_bin "$impl"); src=$(impl_datadir "$impl" "$ds")
case ${CPUS:-} in *-*) [ -n "${TXGEN_CPUS:-}" ] || TXGEN_CPUS=$(( ${CPUS#*-} + 1 ))-$(( ${CPUS#*-} * 2 + 1 - ${CPUS%-*} )) ;; esac
export TXGEN_CPUS=${TXGEN_CPUS:-}
# TXGEN_PIPES (default 1): txgen pipelines (generate | bench send) per phase,
# run side by side. One pipeline offers at most ~40-55k tx/s on 8 cores
# (generate's single driver thread and bench send's per-request cost, both
# ~50-60 us of CPU per tx; txgen has no JSON-RPC batching), so higher offered
# rates take several. Pipeline i gets TPS/TXGEN_PIPES, its own LOAD_ACCOUNTS
# senders (below), generate's seed + i, and the i-th share of TXGEN_CPUS (a
# taskset list, e.g. 8-23 or 8-15,32-39; pipe_cpus, within one NUMA node). TXGEN_SEND_ARGS: extra
# arguments for bench send (e.g. "--max-pending 0": no inclusion tracking,
# which otherwise holds the offered rate near what the node includes).
# TXGEN_PIPES=1 with TXGEN_SEND_ARGS unset runs as before, less bench send's
# receipt metrics (below).
TXGEN_PIPES=${TXGEN_PIPES:-1}; TXGEN_SEND_ARGS=${TXGEN_SEND_ARGS:-}
# bench send's receipt metrics (fetched after the send; bench-core's
# collector can panic there, exiting the pipeline nonzero) feed only its own
# report, which nothing here reads: off when this bench send has the switch
# and TXGEN_SEND_ARGS does not set it (LOAD_RECEIPT_METRICS=1 keeps them).
# Each pipeline's exit status and its sent/s are reported (load_offer.py:
# pipes_died, pipes_failed, p<i>_sent_tps); one pipeline's exit never stops
# the others or the phase.
case "${LOAD_RECEIPT_METRICS:-0} $TXGEN_SEND_ARGS" in
  1\ * | *collect-receipt-metrics*) ;;
  *) ! "${TXGEN_BENCH_BIN:-bench}" send --help 2> /dev/null | grep -q -- --collect-receipt-metrics || TXGEN_SEND_ARGS="$TXGEN_SEND_ARGS --collect-receipt-metrics=false" ;;
esac
case $TXGEN_PIPES in '' | *[!0-9]* | 0) sb_die "load: TXGEN_PIPES must be a positive integer" ;; esac
# pipe_cpus i: pipeline i's share of TXGEN_CPUS (empty: no pinning). The
# CPUs are grouped by NUMA node (txgen_numa: "<node>:<cpulist>;" for each node
# of the box txgen runs on; TXGEN_NUMA=0 or no sysfs NUMA: one group), each
# group gets a share of the pipelines in proportion to its CPUs (largest
# remainder), and each pipeline an even contiguous share of its group's, so no
# pipeline straddles two nodes: a pipeline whose CPUs span both nodes of a
# c7i.metal-48xl offered ~5% under its share (34.9-36.6k of 37.5k tx/s) while
# the others held theirs. Pick TXGEN_PIPES so every node's CPUs divide evenly
# (CPUs 24-95,120-191: 48 on node 0 and 96 on node 1, so 12 or 6 pipelines)
# for equal shares.
txgen_numa=
pipe_cpus() {
  [ -n "$TXGEN_CPUS" ] || return 0
  [ "$TXGEN_PIPES" -gt 1 ] || { echo "$TXGEN_CPUS"; return 0; }
  awk -v cpus="$TXGEN_CPUS" -v nm="$txgen_numa" -v i="$1" -v n="$TXGEN_PIPES" '
    function expand(s, a,   ps, m, j, r, c, k) {
      k = 0; m = split(s, ps, ",")
      for (j = 1; j <= m; j++) { if (ps[j] == "") continue; split(ps[j], r, "-")
        for (c = r[1] + 0; c <= (r[2] == "" ? r[1] : r[2]) + 0; c++) a[k++] = c }
      return k }
    BEGIN {
      k = expand(cpus, l); if (k < n) exit 1
      g = split(nm, ns, ";")
      for (x = 1; x <= g; x++) if (ns[x] != "") { split(ns[x], p, ":"); t = expand(p[2], tm); for (y = 0; y < t; y++) nd[tm[y]] = p[1] }
      G = 0
      for (j = 0; j < k; j++) { d = (l[j] in nd) ? nd[l[j]] : "-"; if (!(d in gi)) gi[d] = G++; q = gi[d]; gl[q, gc[q]++] = l[j] }
      u = 0
      for (q = 0; q < G; q++) { e = n * gc[q] / k; pp[q] = int(e); rm[q] = e - pp[q]; u += pp[q] }
      while (u < n) { b = -1; for (q = 0; q < G; q++) if (pp[q] < gc[q] && (b < 0 || rm[q] > rm[b])) b = q
        if (b < 0) exit 1; pp[b]++; rm[b] = -1; u++ }
      q = 0; s = i; while (s >= pp[q]) { s -= pp[q]; q++ }
      a = int(s * gc[q] / pp[q]); b = int((s + 1) * gc[q] / pp[q])
      for (j = a; j < b; j++) printf "%s%s", (j > a ? "," : ""), gl[q, j]; print "" }'
}
PORT=${PORT:-18545}; TPS=${TPS:-50000}; DURATION=${DURATION:-90}; PRESET=${PRESET:-tip20}
READY_TIMEOUT=${READY_TIMEOUT:-1800}
# Every workload's phases are measured from the first block with a
# transaction (LOAD_TRIM_IDLE=1, load_sum.py; 0 keeps the empty blocks): txgen
# derives each sender's key and reads its nonce before sending, so the first
# ~3-10 s of blocks after a phase starts are empty, and counting them puts
# the generator's startup time (which varies run to run and box to box) in
# the node's tps.
export LOAD_TRIM_IDLE=${LOAD_TRIM_IDLE:-1}
WORKLOAD=${WORKLOAD:-hot}; ax=load; [ "$WORKLOAD" != cold ] || ax=coldload; [ "$WORKLOAD" != disk ] || ax=diskload
LOAD_DROP=${LOAD_DROP:-$([ "$WORKLOAD" = disk ] && echo 1 || echo 0)}; LOAD_DROP_S=${LOAD_DROP_S:-1}
# the bench box's data device (m4-metal-large: 2 x Micron 7450 3.84 TB, md
# RAID0, ext4), fio_suite.sh budget, docs/engine/disk_budget.md. Boxes of
# the plan also ship other drives (Micron 7500 PRO): check lsblk's model
# and pass that box's own fio ceilings.
DISK_CEIL=${DISK_CEIL-riops=2057441,wiops=1240378,rmbs=8428,wmbs=10035}
[ -d "$src" ] && [ -n "$bin" ] || { sb_emit $ax "$impl" "$ds" supported 0 bool; exit 0; }
# txgen's pipeline (lib.sh SB_NU_MIN): an older nu failed in txgen.nu's
# "source bench-e2e.nu" with its error in argv.removed and nothing on stderr
PATH=$SD/bin:$PATH; export PATH
sb_nu_ok || sb_die "load: txgen's pipeline needs nu >= $SB_NU_MIN, found $(nu --version 2> /dev/null || echo none) (scripts/storage/setup.sh bin installs it into $SD/bin)"
command -v uv > /dev/null || sb_die "load: txgen's pipeline needs uv (tempo's helpers.nu runs uv run ... yq; scripts/storage/setup.sh bin installs it into $SD/bin)"
SB_IMPL_VERSION=$(sb_impl_version "$impl" "$bin")
sb_counts "$SD/$ds"; bloat_mib=$(( ${DUMP_BYTES:-0} / 1048576 ))
# txgen sizes its existing-recipients pool (fixture presets: public-mix's
# transfers and mints) as generate-state-bloat's accounts per token for
# --bloat-mib, so that must be the size the dump was generated with, not its
# file size: the file also holds chunk headers and the filled 3M-entry
# nonce ring (366 MiB), which put ~3.5% of recipients past the dump's
# holders at 10 GiB, at zero balances: their 0 -> x TIP-1060 credit (245,000
# gas) pushed transfers to the 300,000 gas limit and every memo transfer to
# them out of gas. The dump's holder count gives the exact size back:
# floor((HOLDERS * TOKENS * 64 + TOKENS * 104) / 2^20), whose accounts per
# token never exceed HOLDERS.
if [ -f "$SD/$ds/state_bloat.bin" ]; then
  hv=$(python3 -I "$SB_ROOT/scripts/storage/holders.py" "$SD/$ds/state_bloat.bin" "${SIGNABLE:-10000}") ||
    sb_die "load: no holders in $SD/$ds/state_bloat.bin"
  eval "$hv"
  bloat_mib=$(( (HOLDERS * TOKENS * 64 + TOKENS * 104) / 1048576 ))
fi
mkdir -p "$SD/logs"; log=$SD/logs/load-$impl-$ds-$(date +%s).log; out=$log.d; mkdir -p "$out"
# LOAD_LOGFILE=<file>: this run's node log path written there (its outputs are
# in <log>.d), for a caller that runs several loads (scripts/engine/xe_box.sh)
[ -z "${LOAD_LOGFILE:-}" ] || echo "$log" > "$LOAD_LOGFILE"
url=http://127.0.0.1:$PORT
TXGEN_SSH=${TXGEN_SSH:-}
if [ -n "$TXGEN_SSH" ]; then
  [ -n "${TXGEN_NODE_HOST:-}" ] || sb_die "load: TXGEN_SSH needs TXGEN_NODE_HOST (this box's address as the txgen box reaches it)"
  NODE_HTTP_ADDR=${NODE_HTTP_ADDR:-0.0.0.0}; turl=http://$TXGEN_NODE_HOST:$PORT; thost=$TXGEN_NODE_HOST
  ssh -o BatchMode=yes "$TXGEN_SSH" true || sb_die "load: ssh $TXGEN_SSH failed"
else
  NODE_HTTP_ADDR=${NODE_HTTP_ADDR:-127.0.0.1}; turl=$url; thost=127.0.0.1
fi
[ -z "$(sb_head "$url")" ] || sb_die "load: something already answers on $url"
nd=$(impl_lone_devnet "$ds" "$log")
# A genesis gas limit under the selection's byte budget's worth of tip20
# transfers caps every full block by gas before bytes: 32,259 transfers of
# 257 B fill the budget (src-tl/xe/xe_pipe.tl xe_sel_take) and need
# 1,689,307,053 gas at 52,367 each; 1.5e9 (scripts/bench-box/setup.sh's
# default) holds 28,643. A warning only, for the row to say so.
gl=$(jq -r '.gasLimit // empty' "$nd/genesis.json" 2> /dev/null || :)
case $gl in 0x[0-9a-fA-F]* | [0-9]*) gl=$((gl)) ;; *) gl= ;; esac
if [ -n "$gl" ] && [ "$gl" -lt 1689307053 ]; then
  echo "load: warning: genesis gas limit $gl holds $((gl / 52367)) tip20 transfers a block (52,367 gas each), under the 32,259 of the selection's byte budget: full blocks are capped by gas, not bytes" >&2
fi
dd=$SD/dd/load-$impl-$ds
# bench send's aggregate queries (its --query-rpc-url: blocks, block receipts,
# txpool status) through scripts/storage/load_qrpc.py on LOAD_QRPC_PORT
# (default PORT + 5), the node's RPC passed through but for a block its ring
# dropped (RSL_CAP transactions: a 300 s phase at 150k tx/s loses its first
# ~330 blocks before txgen's report reads them back, "block 12 not found",
# and every pipeline exited 1 with no report), answered from the node's
# block store as its RPC writes a block; on unless LOAD_QRPC=0, this bench
# send lacks the switch or TXGEN_SEND_ARGS sets it. Its counts are the
# run's qrpc_* metrics (qrpc_store_blocks: blocks the store answered);
# LOAD_QRPC_CHECK=1 also checks every block the node answers against the
# store's (qrpc_check_same, qrpc_check_diff).
QP=${LOAD_QRPC_PORT:-$((PORT + 5))}; qrp=
if [ "${LOAD_QRPC:-1}" = 1 ] && "${TXGEN_BENCH_BIN:-bench}" send --help 2> /dev/null | grep -q -- --query-rpc-url; then
  case " $TXGEN_SEND_ARGS " in
    *" --query-rpc-url"*) ;;
    *)
      # shellcheck disable=SC2086 # on TXGEN_CPUS (unset: unpinned), off the node's cores
      ${TXGEN_CPUS:+taskset -c $TXGEN_CPUS} python3 -I "$SB_ROOT/scripts/storage/load_qrpc.py" "$url" "$NODE_HTTP_ADDR" "$QP" "$dd" "$out/qrpc" 2> "$out/qrpc.err" & qrp=$!
      trap '[ -z "$qrp" ] || kill "$qrp" 2> /dev/null || :' EXIT
      _i=0; while [ $_i -lt 100 ] && kill -0 "$qrp" 2> /dev/null && [ "$(curl -s -m 2 -o /dev/null -w '%{http_code}' "http://127.0.0.1:$QP/")" != 200 ]; do sleep 0.1; _i=$((_i + 1)); done
      if kill -0 "$qrp" 2> /dev/null && [ "$(curl -s -m 2 -o /dev/null -w '%{http_code}' "http://127.0.0.1:$QP/")" = 200 ]; then
        TXGEN_SEND_ARGS="$TXGEN_SEND_ARGS --query-rpc-url http://$thost:$QP"
      else
        echo "storage: load $impl $ds: the query proxy did not start ($out/qrpc.err): txgen's report reads blocks from the node alone" >&2
        kill "$qrp" 2> /dev/null || :; qrp=
      fi ;;
  esac
fi
rm -rf "$dd"; cp -a "$src" "$dd"
"$bin" regenesis --chain "$nd/genesis.json" --datadir "$dd" --sync-validator-config-v2 > "$log.regenesis" 2>&1 ||
  sb_die "load: regenesis failed ($log.regenesis)"
"$bin" --version > /dev/null 2>&1 || :
# txgen-tempo without --gas-weighted-mix, for both implementations: the
# pipeline always passes it, and it only reweights a mix from eth_simulateV1
# samples (tempolang's validator RPC has no eth_simulateV1). A one-template
# preset (tip20: tip20_weight=1.0, the rest 0) generates the same stream
# either way; a mixed preset runs with count weights mixw.py derived from its
# gas shares instead (LOAD_MIX, header; the spec rewrite after render-spec).
# Its generate gets --signing-workers TXGEN_WORKERS (default: the CPUs of its
# pipeline's share of TXGEN_CPUS, or of the host's online CPUs over
# TXGEN_PIPES when unpinned, at least 1; txgen's own default of 2 signs about
# 1,400 tx/s, under what either node includes), and txgen runs on TXGEN_CPUS
# (default: the cores after CPUS's, off the node's).
# pipe_dir i: pipeline i's wrappers (pipeline 0's in $out itself)
pipe_dir() { if [ "$1" = 0 ]; then echo "$out"; else echo "$out/p$1"; fi; }
# txgen_numa (pipe_cpus): the NUMA nodes of the box txgen runs on
_nq='for d in /sys/devices/system/node/node[0-9]*; do [ -r "$d/cpulist" ] && printf "%s:%s;" "${d##*node}" "$(cat "$d/cpulist")"; done; :'
if [ "${TXGEN_NUMA:-1}" != 0 ] && [ -n "$TXGEN_CPUS" ] && [ "$TXGEN_PIPES" -gt 1 ]; then
  if [ -n "$TXGEN_SSH" ]; then txgen_numa=$(ssh -o BatchMode=yes "$TXGEN_SSH" "$_nq" 2> /dev/null || :); else txgen_numa=$(sh -c "$_nq"); fi
fi
i=0
while [ $i -lt "$TXGEN_PIPES" ]; do
  pd=$(pipe_dir $i); mkdir -p "$pd"
  pc=$(pipe_cpus $i) || sb_die "load: TXGEN_CPUS=$TXGEN_CPUS has fewer CPUs than TXGEN_PIPES=$TXGEN_PIPES"
  # its signing workers: TXGEN_WORKERS, else one per CPU of its share
  if [ -n "${TXGEN_WORKERS:-}" ]; then pw=$TXGEN_WORKERS
  elif [ -n "$pc" ]; then pw=$(echo "$pc" | tr ',' '\n' | awk -F- 'NF { n += ($2 == "" ? 1 : $2 - $1 + 1) } END { print n + 0 }')
  else pw=$(( $(nproc) / TXGEN_PIPES )); fi
  [ "$pw" -ge 1 ] || pw=1
  # generate's --seed moved by i (each pipeline its own stream)
  cat > "$pd/txgen-tempo" << EOF
#!/bin/sh
g=0; sd=0; for a; do shift; [ \$sd = 0 ] || a=\$((a + $i)); sd=0; [ "\$a" != --seed ] || sd=1; [ "\$a" = --gas-weighted-mix ] || set -- "\$@" "\$a"; [ "\$a" != generate ] || g=1; done
[ \$g = 0 ] || set -- "\$@" --signing-workers $pw
exec ${pc:+taskset -c $pc} "$TXGEN_TEMPO_BIN" "\$@"
EOF
  if [ "$TXGEN_PIPES" = 1 ]; then
    cat > "$pd/bench" << EOF
#!/bin/sh
[ "\$1" != send ] || set -- "\$@" $TXGEN_SEND_ARGS
exec ${pc:+taskset -c $pc} "$TXGEN_BENCH_BIN" "\$@"
EOF
  else
    # With several pipelines no timed send (the one without --drain-timeout)
    # starts before every pipeline's generate has fetched its nonces: each
    # holds its stream until its generate's first transaction (after that
    # fetch) and every other pipeline's have arrived (a node slow to answer
    # under the first pipeline's load timed the others' nonce fetches out).
    mkdir -p "$out/bar"
    cat > "$pd/bench" << EOF
#!/bin/sh
[ "\$1" != send ] || set -- "\$@" $TXGEN_SEND_ARGS
m=0; [ "\$1" != send ] || m=1; for a; do [ "\$a" != --drain-timeout ] || m=0; done
[ \$m = 1 ] || exec ${pc:+taskset -c $pc} "$TXGEN_BENCH_BIN" "\$@"
{ IFS= read -r l; r=\$?; k=\$(ls '$out/bar' | grep -c '[.]$i\$'); touch '$out/bar/'\$k.$i; t=0
  while [ \$(ls '$out/bar' | grep -c "^\$k[.]") -lt $TXGEN_PIPES ] && [ \$t -lt 1200 ]; do sleep 0.1; t=\$((t + 1)); done
  [ \$r != 0 ] || { printf '%s\\n' "\$l"; exec cat; }; } | ${pc:+taskset -c $pc} "$TXGEN_BENCH_BIN" "\$@"
EOF
  fi
  chmod +x "$pd/bench" "$pd/txgen-tempo"
  i=$((i + 1))
done
# tempo's txgen pipeline runs `ulimit -Sn unlimited`, which bash refuses
# where the hard nofile limit is finite (always for root: boxes); `hard` is
# what it asks for. Patched in the checkout setup.sh made (both stages).
_h=$SD/src/tempo/contrib/bench/txgen/helpers.nu
! grep -q 'ulimit -Sn unlimited' "$_h" 2> /dev/null || sed -i 's/ulimit -Sn unlimited/ulimit -Sn hard/' "$_h"
tnu() { (cd "$SD/src/tempo" && nu -I "$SD/src/tempo" "$SB_ROOT/scripts/storage/txgen.nu" "$@"); }
# ttnu: tnu where txgen runs (TXGEN_SSH: on that box, each argument single-quoted; none holds a quote)
ttnu() {
  [ -n "$TXGEN_SSH" ] || { tnu "$@"; return; }
  _q=; for _a; do _q="$_q '$_a'"; done
  ssh -o BatchMode=yes "$TXGEN_SSH" "cd '$SD/src/tempo' && PATH='$PATH' TXGEN_TEMPO_BIN='$TXGEN_TEMPO_BIN' TXGEN_BENCH_BIN='$TXGEN_BENCH_BIN' nu -I '$SD/src/tempo' '$SB_ROOT/scripts/storage/txgen.nu'$_q"
}
tnu node-args --tempo-bin "$bin" --genesis "$nd/genesis.json" --datadir "$dd" --log-dir "$out/node" \
  --keys "$nd/127.0.0.1:8000" --http-port "$PORT" --http-addr "$NODE_HTTP_ADDR" > "$out/argv.raw" 2> "$out/argv.removed"
awk 'f; /^ARGV$/ { f = 1 }' "$out/argv.raw" > "$out/argv"; [ -s "$out/argv" ] || sb_die "load: no node argv ($out/argv.raw)"
if [ "$PRESET" = realmix ]; then
  # this checkout's preset beside a copy of tempo's txgen assets (its artifact paths)
  rm -rf "$out/txgen"; cp -a "$SD/src/tempo/contrib/bench/txgen" "$out/txgen" ||
    sb_die "load: PRESET=realmix: no txgen assets in $SD/src/tempo"
  cp "$SB_ROOT/scripts/storage/presets/realmix.yml" "$SB_ROOT/scripts/storage/presets/realmix-setup.yml" "$out/txgen/presets/"
  spec=$out/txgen/presets/realmix.yml
  # SKEW_RECIPIENTS=FILE (scripts/storage/skew_holders.py's list): the
  # recipients are those holders only, whose balance slots share a prefix
  # (r3 regions' skewed load, docs/engine/r3.md "Regions")
  if [ -n "${SKEW_RECIPIENTS:-}" ]; then
    python3 -I "$SB_ROOT/scripts/storage/skew_holders.py" --pool "$SKEW_RECIPIENTS" "$spec" ||
      sb_die "load: SKEW_RECIPIENTS=$SKEW_RECIPIENTS: cannot set the recipient pool"
  fi
  LOAD_MIX=${LOAD_MIX:-count}
  [ "$LOAD_MIX" = count ] || sb_die "load: PRESET=realmix's weights are transaction counts: LOAD_MIX=count"
  [ "$WORKLOAD" = hot ] || sb_die "load: PRESET=realmix sends to the dump's holders already: WORKLOAD=hot"
else
  spec=$(tnu render-spec --preset "$PRESET" --out-dir "$out" | tail -n 1)
fi
# A mixed preset (header, LOAD_MIX): its mix as count weights from its gas
# shares, in a copy of the txgen assets (the pipeline reads the vault and zone
# presets beside the spec, and keys on the spec's file name)
LOAD_MIX=${LOAD_MIX:-gas}
case $LOAD_MIX in gas | count) ;; *) sb_die "load: LOAD_MIX is gas or count" ;; esac
mixed=$(python3 -I "$SB_ROOT/scripts/storage/mixw.py" --check "$spec") || sb_die "load: cannot read the mix of $spec"
if [ "$mixed" = 1 ] && [ "$LOAD_MIX" = gas ]; then
  [ "$(basename "$(dirname "$spec")")" = presets ] || sb_die "load: LOAD_MIX=gas needs a preset from tempo's presets directory, not $spec"
  rm -rf "$out/txgen"; cp -a "$(dirname "$(dirname "$spec")")" "$out/txgen"
  python3 -I "$SB_ROOT/scripts/storage/mixw.py" "$spec" "$out/txgen/presets/$(basename "$spec")" > "$out/mix-weights" ||
    sb_die "load: no count weights for $PRESET (LOAD_MIX_GAS, scripts/storage/mixw.py)"
  spec=$out/txgen/presets/$(basename "$spec")
  sed "s/^/storage: load $impl $ds $PRESET mix: /" "$out/mix-weights" >&2
fi
base_spec=$spec
# A preset with fixtures in its setup runs once per node (header)
if [ "$(tnu fixture-preset --preset "$PRESET" | tail -n 1)" = 1 ]; then
  PHASES=${PHASES:-cold}
  case " $PHASES " in *" warm "*) sb_die "load: PRESET=$PRESET deploys its fixtures once per node: PHASES=cold only" ;; esac
  [ "$TXGEN_PIPES" = 1 ] || sb_die "load: PRESET=$PRESET needs TXGEN_PIPES=1 (its setup runs once)"
  [ "$WORKLOAD" = hot ] || sb_die "load: PRESET=$PRESET runs with WORKLOAD=hot only"
fi
# Each phase signs from its own LOAD_ACCOUNTS (txgen.nu pipeline's --accounts,
# 1,000) of the dump's signable accounts: generate-state-bloat derives the
# first 10,000 of txgen's mnemonic and gives every holder BLOAT_BALANCE of
# each token (setup.sh), and a TIP-20 transfer pays ~5,230 pathUSD in fees
# (txgen admits one only while 30,000 are left). On bloat10g (1,000,000 each)
# 1,000 senders carry ~191k transactions, which Rust tempo spends in ~20 s;
# bloat10gf (16,777,215 each) carries ~3.2M per 1,000 senders, so neither
# implementation runs out in a 90 s phase. Phase k (cold 0, warm 1) uses
# accounts [k * LOAD_ACCOUNTS, (k + 1) * LOAD_ACCOUNTS): cold is
# bench-e2e.nu's own range, warm the same spec with the users pool moved
# (txgen's include + merge, same file name so the pipeline sees the same
# preset). With TXGEN_PIPES=N, pipeline i of phase k signs from slot
# j = k * N + i, accounts [j * LOAD_ACCOUNTS, (j + 1) * LOAD_ACCOUNTS): every
# pipeline its own senders (2 * N * LOAD_ACCOUNTS of the dump's 10,000; at
# 150k tx/s for 90 s a phase needs ~4,200 senders on bloat10gf; WORKLOAD=cold's
# default LOAD_ACCOUNTS is half the signable holders, so with pipelines set
# LOAD_ACCOUNTS to at most SIGNABLE / (2 * TXGEN_PIPES)).
# funding_failures counts a phase's insufficient-funds rejections
# ("insufficient funds for gas * price + value", -32003).
# WORKLOAD=cold (above): the rendered spec under an overlay of the same name
# (the pipeline keys on it) whose recipients are the dump's unsignable
# holders, checked against the dump first; SIGNABLE is the dataset's
# --signable-count (its counts file; generate-state-bloat's 10,000 without)
case $WORKLOAD in
hot) ;;
cold | disk)
  [ -f "$SD/$ds/state_bloat.bin" ] || sb_die "load: WORKLOAD=$WORKLOAD needs the dataset's dump ($SD/$ds/state_bloat.bin)"
  sg=${SIGNABLE:-10000}
  if [ "$WORKLOAD" = disk ]; then
    LOAD_ACCOUNTS=${LOAD_ACCOUNTS:-$((sg / (2 * TXGEN_PIPES)))}
    [ "$sg" -ge 1000000 ] || echo "storage: load $impl $ds: WORKLOAD=disk with SIGNABLE=$sg: the senders fit in the record table, so only the credits are cold (make the dataset with SIGNABLE in the millions)" >&2
  fi
  LOAD_ACCOUNTS=${LOAD_ACCOUNTS:-$((sg / 2))}
  [ $((LOAD_ACCOUNTS * 2)) -le "$sg" ] || sb_die "load: WORKLOAD=cold: two phases of LOAD_ACCOUNTS=$LOAD_ACCOUNTS senders need more than the dump's $sg signable holders"
  # LOAD_AMOUNT (1): what each transfer sends; 0 reads the recipient's balance and
  # stores it back unchanged, a cold read without a write
  LOAD_AMOUNT=${LOAD_AMOUNT:-1}
  case $LOAD_AMOUNT in '' | *[!0-9]*) sb_die "load: LOAD_AMOUNT must be a whole number" ;; esac
  mkdir -p "$out/cold"
  printf 'include:\n  - %s\nmerge:\n  address_pools:\n    bloat_holders:\n      fast:\n        seed: "test test test test test test test test test test test junk"\n        range:\n          - %s\n          - %s\n  templates:\n    tip20_transfer:\n      call:\n        args:\n          - address_pool:\n              pool: bloat_holders\n              select: random\n          - %s\n' \
    "$spec" "$sg" "$HOLDERS" "$LOAD_AMOUNT" > "$out/cold/$(basename "$spec")"
  spec=$out/cold/$(basename "$spec")
  ;;
kv)
  # WORKLOAD=kv: exactly two keyed state reads and two keyed writes a
  # transaction, the steady-state model's shape (docs/engine/kv2.md): a
  # pathUSD transfer that also pays its fee in pathUSD, so the sender's one
  # balance slot (read, fee and amount debited, written) and the recipient's
  # (read, credited, written) are the only keyed slots it touches; the rest
  # (the fee manager's balance, the token's policy, the expiring-nonce ring)
  # are the same few slots for every transaction. Metrics stay on the load
  # axes (budget.py, xe_box.sh show): a kv row is told apart by its tag and
  # the stderr line below. KV_DIST picks both keys:
  #   hot      senders uniform over the pipeline's LOAD_ACCOUNTS (default
  #            1,250), recipients uniform over KV_HOT (65,536) holders
  #   zipf     senders Zipf(KV_ZIPF_S, 0.99) over the pipeline's
  #            LOAD_ACCOUNTS (default SIGNABLE / (2 * TXGEN_PIPES)),
  #            recipients Zipf(KV_ZIPF_S) over every unsignable holder
  #   uniform  senders uniform over LOAD_ACCOUNTS as zipf's, recipients
  #            uniform over every unsignable holder
  # Rank 1 is the pool's first index. Senders sign from a pool of their own
  # per pipeline (slot_spec), so zipf has one rank-1 sender per pipeline.
  # Needs txgen built with scripts/storage/txgen-kv.patch (select: zipf, no
  # per-sender nonce reads before the phase, so cold senders stay cold) and
  # a dataset whose balances carry a Zipf-hot sender for a whole phase
  # (BLOAT_BALANCE=1099511627775: 2^40 - 1, ~210M transfers' fees).
  [ -f "$SD/$ds/state_bloat.bin" ] || sb_die "load: WORKLOAD=kv needs the dataset's dump ($SD/$ds/state_bloat.bin)"
  sg=${SIGNABLE:-10000}; KV_DIST=${KV_DIST:-uniform}; KV_ZIPF_S=${KV_ZIPF_S:-0.99}; KV_HOT=${KV_HOT:-65536}
  case $KV_DIST in
  hot) LOAD_ACCOUNTS=${LOAD_ACCOUNTS:-1250}; ssel='select: random'; rsel='select: random'
    rlo=$sg; rhi=$((sg + KV_HOT)); [ "$rhi" -le "$HOLDERS" ] || sb_die "load: KV_HOT=$KV_HOT past the dump's $HOLDERS holders" ;;
  zipf) LOAD_ACCOUNTS=${LOAD_ACCOUNTS:-$((sg / (2 * TXGEN_PIPES)))}; ssel="select: { zipf: $KV_ZIPF_S }"; rsel=$ssel; rlo=$sg; rhi=$HOLDERS ;;
  uniform) LOAD_ACCOUNTS=${LOAD_ACCOUNTS:-$((sg / (2 * TXGEN_PIPES)))}; ssel='select: random'; rsel='select: random'; rlo=$sg; rhi=$HOLDERS ;;
  *) sb_die "load: KV_DIST is hot, zipf or uniform" ;;
  esac
  mkdir -p "$out/kv"
  printf 'include:\n  - %s\nmerge:\n  address_pools:\n    kv_holders:\n      fast:\n        seed: "test test test test test test test test test test test junk"\n        range:\n          - %s\n          - %s\n  templates:\n    tip20_transfer:\n      from:\n        pool: users\n        %s\n      fee_token: "0x20c0000000000000000000000000000000000000"\n      call:\n        to: "0x20c0000000000000000000000000000000000000"\n        args:\n          - address_pool:\n              pool: kv_holders\n              %s\n          - 1\n' \
    "$spec" "$rlo" "$rhi" "$ssel" "$rsel" > "$out/kv/$(basename "$spec")"
  spec=$out/kv/$(basename "$spec")
  echo "storage: load $impl $ds WORKLOAD=kv KV_DIST=$KV_DIST: senders $LOAD_ACCOUNTS a pipeline ($ssel), recipients [$rlo, $rhi) ($rsel)" >&2
  ;;
*) sb_die "load: WORKLOAD is hot, cold, disk or kv" ;;
esac
# TXGEN_VALID_SECS (unset: the preset's own valid_for_secs, tip20's 10 s):
# every expiring template's validity window (expiring_nonce: true), 1 to 300 s
# (txgen's bound, Rust tempo's expiring_nonce_max_expiry_secs from T11), in an
# overlay of the same name; templates on 2D or protocol nonces keep theirs. The expiring-nonce ring (3,000,000 entries from
# T11, TIP-1093) refuses a transaction while the slot at its pointer holds a
# hash not yet expired, so expiring traffic sustains at most 3,000,000 /
# window tx/s: 300k at 10 s, 750k at 4 s, 1.5M at 2 s (docs/ENGINE.md
# section 10). A TPS past that for the window is reported, not refused.
# exp_kv FILE: "<template> <key> <value>" for expiring_nonce and
# valid_for_secs in FILE's includes (depth first, in order) and then in its
# own templates section, top-level or under merge: (txgen's preset render
# puts tip20's expiring window in an included overlay's merge: templates:)
exp_kv() {
  _d=$(dirname "$1")
  for _i in $(awk '/^[^[:space:]#]/ { t = ($0 ~ /^include:/); next } t && /^[[:space:]]*-[[:space:]]/ { sub(/^[[:space:]]*-[[:space:]]*/, ""); sub(/[[:space:]]+#.*/, ""); gsub(/["\047]/, ""); print }' "$1"); do
    case $_i in /*) ;; *) _i=$_d/$_i ;; esac
    [ -f "$_i" ] && exp_kv "$_i"
    _d=$(dirname "$1")
  done
  awk 'function ind(s) { match(s, /^ */); return RLENGTH }
    BEGIN { ti = -1 }
    /^[[:space:]]*(#|$)/ { next }
    { i = ind($0) }
    ti >= 0 && i <= ti { ti = -1; n = "" }
    ti < 0 && /^ *templates:[[:space:]]*$/ { ti = i; next }
    ti >= 0 && i == ti + 2 && /^ *[A-Za-z0-9_-]+:[[:space:]]*$/ { n = $1; sub(/:$/, "", n); next }
    ti >= 0 && n != "" && i == ti + 4 && $1 ~ /^(expiring_nonce|valid_for_secs):$/ { k = $1; sub(/:$/, "", k); print n, k, $2 }' "$1"
}
# exp_tpl SPEC: "<template> <valid_for_secs>" for each template the merged
# SPEC leaves with expiring_nonce: true and a valid_for_secs (last one wins)
exp_tpl() {
  exp_kv "$1" | awk '{ v[$1 " " $2] = $3; if (!($1 in s)) { s[$1]; o[++m] = $1 } }
    END { for (j = 1; j <= m; j++) { n = o[j]; if (v[n " expiring_nonce"] == "true" && v[n " valid_for_secs"] != "") print n, v[n " valid_for_secs"] + 0 } }'
}
win=$(exp_tpl "$base_spec" | awk '{ if ($2 > m) m = $2 } END { print m + 0 }')
if [ -n "${TXGEN_VALID_SECS:-}" ]; then
  case $TXGEN_VALID_SECS in *[!0-9]*) sb_die "load: TXGEN_VALID_SECS must be a whole number of seconds" ;; esac
  [ "$TXGEN_VALID_SECS" -ge 1 ] && [ "$TXGEN_VALID_SECS" -le 300 ] || sb_die "load: TXGEN_VALID_SECS must be 1 to 300 (txgen's bound)"
  vt=$(exp_tpl "$base_spec" | awk '{ print $1 }')
  [ -n "$vt" ] || sb_die "load: TXGEN_VALID_SECS: no expiring template of $base_spec sets valid_for_secs"
  mkdir -p "$out/valid"
  { printf 'include:\n  - %s\nmerge:\n  templates:\n' "$spec"
    for t in $vt; do printf '    %s:\n      valid_for_secs: %s\n' "$t" "$TXGEN_VALID_SECS"; done; } > "$out/valid/$(basename "$spec")"
  spec=$out/valid/$(basename "$spec"); win=$TXGEN_VALID_SECS
  echo "storage: load $impl $ds $PRESET: valid_for_secs $win ($(echo $vt))" >&2
fi
[ "$win" = 0 ] || [ $((TPS * win)) -le 3000000 ] ||
  echo "storage: load $impl $ds: TPS=$TPS x valid_for_secs=$win exceeds the expiring-nonce ring's 3,000,000 entries: expiring transactions sustain at most $((3000000 / win)) tx/s (ExpiringNonceSetFull past it); TXGEN_VALID_SECS=$((3000000 / TPS)) or less fits" >&2
LOAD_ACCOUNTS=${LOAD_ACCOUNTS:-1000}
[ $((2 * TXGEN_PIPES * LOAD_ACCOUNTS)) -le ${LOAD_FUNDED:-${SIGNABLE:-10000}} ] ||
  sb_die "load: 2 * TXGEN_PIPES * LOAD_ACCOUNTS exceeds the dump's ${LOAD_FUNDED:-${SIGNABLE:-10000}} funded senders"
# Funding: a phase's TXGEN_PIPES * LOAD_ACCOUNTS senders each hold the dump's
# BALANCE (holders.py: every holder's, BLOAT_BALANCE when generated) of the
# fee token, and a TIP-20 transfer pays ~5,230 of it in fees (LOAD_FEE_TX;
# txgen admits one only while 30,000 are left), so a phase carries about
# senders * (BALANCE - 30,000) / 5,230 transfers: funded_s of them at TPS.
# A phase longer than that runs out of fee token and is answered with
# insufficient-funds rejections (funding_failures): plain bloat75gf
# (16,777,215 each) carries ~12.8M with 4 x 1,000 senders, ~85 s at 150k,
# so its 300 s runs measured the senders, not the node (~42.5k tx/s in every
# arm). Such a run is refused; bloat75gf-rich (BLOAT_BALANCE=1099511627775)
# or more senders fund it, and LOAD_FUNDS_OK=1 runs it anyway (funds-limited).
# Heavier presets pay more a transaction, so this is a floor on their need.
if [ -n "${BALANCE:-}" ] && [ "$BALANCE" -gt 30000 ] && [ "$TPS" -gt 0 ]; then
  _fpt=$(( (BALANCE - 30000) / ${LOAD_FEE_TX:-5230} ))
  funded_s=$(( TXGEN_PIPES * LOAD_ACCOUNTS * _fpt / TPS ))
  echo "storage: load $impl $ds: $((TXGEN_PIPES * LOAD_ACCOUNTS)) senders x $BALANCE fee token fund ~$_fpt transfers each, ~${funded_s} s at TPS=$TPS (DURATION=$DURATION)" >&2
  [ "$funded_s" -ge "$DURATION" ] || [ "${LOAD_FUNDS_OK:-0}" = 1 ] ||
    sb_die "load: $ds's senders fund ~${funded_s} s at TPS=$TPS, less than DURATION=$DURATION: use a dataset with a larger BLOAT_BALANCE (bloat75gf-rich: 1099511627775) or more LOAD_ACCOUNTS, or LOAD_FUNDS_OK=1 for a funds-limited run"
fi
# slot_spec j: the spec signing from slot j (slot 0: the rendered spec itself)
slot_spec() {
  [ "$1" != 0 ] || { echo "$spec"; return; }
  if [ "$1" = 1 ]; then _d=$out/warm; else _d=$out/slot$1; fi
  mkdir -p "$_d"
  printf 'include:\n  - %s\nmerge:\n  accounts:\n    users:\n      range:\n        - %s\n        - %s\n' \
    "$spec" $(($1 * LOAD_ACCOUNTS)) $((($1 + 1) * LOAD_ACCOUNTS)) > "$_d/$(basename "$spec")"
  echo "$_d/$(basename "$spec")"
}
set --; while IFS= read -r a || [ -n "$a" ]; do set -- "$@" "$a"; done < "$out/argv"
# LOAD_MEMSTAT=<file>: the node cgroup's memory.stat samples kept there
# (lib.sh SB_MEMSTAT_KEEP; xe_box.sh rescore reads them)
SB_MEMSTAT_KEEP=${LOAD_MEMSTAT:-}
# LOAD_SMAPS=<dir>: the node's smaps at its anon+shmem peak kept there
# (lib.sh SB_SMAPS_KEEP; scripts/engine/smaps_sum.py; off when unset)
SB_SMAPS_KEEP=${LOAD_SMAPS:-}
SB_DIR=$dd sb_start "$log" "$bin" "$@"
# tempolang's validator (and the workers it forks) runs as sx_validator_full
# with the lone devnet's key directory in its argv, not the datadir: stop every
# process naming either
reap() {
  for _p in "$dd" "$nd/127.0.0.1:8000"; do pkill -f -- "$_p" 2> /dev/null || :; done; sleep 1
  for _p in "$dd" "$nd/127.0.0.1:8000"; do pkill -9 -f -- "$_p" 2> /dev/null || :; done
}
stopped=0; trap '[ $stopped = 1 ] || sb_stop; reap; rm -rf "$dd"; [ -z "$qrp" ] || kill "$qrp" 2> /dev/null || :' EXIT
# node_gone <when>: 1 while the node runs; else 0, its exit status kept in
# NODE_EXIT and reported once
NODE_EXIT=
node_gone() {
  ! kill -0 "$SB_PID" 2> /dev/null || return 1
  if [ -z "$NODE_EXIT" ]; then
    NODE_EXIT=0; wait "$SB_PID" 2> /dev/null || NODE_EXIT=$?
    echo "storage: load $impl $ds: the node exited during $1 (status $NODE_EXIT; log $log):" >&2
    grep -v '^[PFV] ' "$log" | tail -n 5 >&2
  fi
  return 0
}
ok=0; end=$(( $(sb_now_ms) + READY_TIMEOUT * 1000 ))
while kill -0 "$SB_PID" 2> /dev/null && [ "$(sb_now_ms)" -lt $end ]; do
  sb_sample > /dev/null
  h=$(sb_head "$url"); [ -z "$h" ] || [ "$h" -lt 1 ] || { ok=1; break; }
  sleep "$SB_TICK"
done
[ $ok = 1 ] || ! node_gone startup || :
sb_emit $ax "$impl" "$ds" ok $ok bool
# LOAD_CHAIN with LOAD_STORE and XE_CHAIN_RAW=0 (scripts/engine/xe_box.sh):
# the chain comes from the block store, checked against RPC (below); block 0,
# which only RPC gives, read now: a long run's RPC ring (RSL_CAP
# transactions) drops it, and the blocks after it, before the run ends
chst=; [ -z "${LOAD_CHAIN:-}" ] || [ -z "${LOAD_STORE:-}" ] || [ "${XE_CHAIN_RAW:-1}" != 0 ] || chst=1
if [ -n "$chst" ]; then
  rm -f "$LOAD_CHAIN" "$LOAD_CHAIN.g0" "$LOAD_CHAIN.rpc"
  [ $ok = 0 ] || XE_CHAIN_LAST=0 bash "$SB_ROOT/scripts/engine/xe_chain.sh" "$url" "$LOAD_CHAIN.g0" > "$LOAD_CHAIN.log" 2>&1 || :
fi
# PRESET=realmix's setup, once per node (header): txgen's setup pipeline as
# tempo's (generate -n 0 into bench send), then realmix_check.py waits for its
# 20 transactions from the issuer and checks they succeeded and funded the
# FeeAMM and the sponsors
if [ "$PRESET" = realmix ] && [ $ok = 1 ]; then
  rs=0
  ( export TXGEN_ACCOUNTS=$LOAD_ACCOUNTS TXGEN_EXISTING_RECIPIENTS_START=10000
    export TXGEN_EXISTING_RECIPIENTS_END=$(( bloat_mib > 0 ? (bloat_mib * 1048576 - 4 * 104) / 256 : 10001 ))
    export TXGEN_TIP20_TOKENS='["0x20c0000000000000000000000000000000000000","0x20c0000000000000000000000000000000000001","0x20c0000000000000000000000000000000000002","0x20c0000000000000000000000000000000000003"]'
    n0=$(python3 -I "$SB_ROOT/scripts/storage/realmix_check.py" nonce "$url") || exit 1
    "$TXGEN_TEMPO_BIN" generate -s "$out/txgen/presets/realmix-setup.yml" -n 0 --seed 99 --rpc "$url" --setup-state-out "$out/realmix-setup.json" |
      "$TXGEN_BENCH_BIN" send --rpc-url "$url" --tps 20 --max-concurrent 4 --retries 0 --drain-timeout 0 &&
      python3 -I "$SB_ROOT/scripts/storage/realmix_check.py" check "$url" $n0 ) > "$out/realmix-setup.log" 2>&1 && rs=1
  sb_emit $ax "$impl" "$ds" realmix_setup $rs bool
  [ $rs = 1 ] || { tail -n 5 "$out/realmix-setup.log" >&2; sb_die "load: PRESET=realmix's setup failed ($out/realmix-setup.log)"; }
  tail -n 1 "$out/realmix-setup.log" | sed "s/^/storage: load $impl $ds realmix setup: /" >&2
fi
dev=$(sb_dev "$dd")
rsect() { awk -v d="$1" '$3 == d { print $6; exit }' /proc/diskstats; }
for phase in ${PHASES:-cold warm}; do
  [ $ok = 1 ] && ! node_gone "the gap before $phase" || break
  r0=$(rsect "$dev"); h0=$(sb_head "$url")
  ( while :; do sb_sample > /dev/null 2>&1 || :; sleep 1; done ) & smp=$!
  # the RPC's summary ring (node/rpc_leaf.tl RSL_CAP, ~30M transactions)
  # drops the oldest blocks of a long phase at 150k before the summary below
  # reads them back: those come from the node's block store (load_sum.py
  # LOAD_SUM_STORE) after the phase, or for a node without one (or with
  # LOAD_FOLLOW=1) from the phase's blocks read as they land (load_sum.py
  # --follow), which has the node write each block's transaction hashes on
  # its own cores while the phase is measured
  lss=$(find "$dd" -path '*/run/journal.blocks' 2> /dev/null | head -n 1); flp=
  if [ -z "$lss" ] || [ "${LOAD_FOLLOW:-0}" = 1 ]; then
    lss=; python3 -I "$SB_ROOT/scripts/storage/load_sum.py" --follow "$url" "$h0" "$out/blocks-$phase" 2> "$out/follow-$phase.err" & flp=$!
  fi
  # the node cgroup's CPU over the phase, "<ms> <usage_usec>" every SB_TICK s,
  # for load_sum.py's cpu_us_tx (LOAD_CPU)
  cpf=$out/cpu-$phase; : > "$cpf"; cpp=
  if [ -n "${SB_CG:-}" ] && [ -r "$SB_CG/cpu.stat" ]; then
    ( while read -r _k _u < "$SB_CG/cpu.stat"; do [ "$_k" != usage_usec ] || echo "$(sb_now_ms) $_u"; sleep "$SB_TICK"; done ) > "$cpf" 2> /dev/null & cpp=$!
  fi
  # the device each second, and LOAD_DROP's cache drops (diskio.py)
  _ds=0; [ "$LOAD_DROP" != 1 ] || _ds=$LOAD_DROP_S
  python3 -I "$SB_ROOT/scripts/storage/diskio.py" sample "$out/disk-$phase" "$dev" "${SB_CG:-}" "$dd" "$_ds" 2> "$out/disk-$phase.err" & dsp=$!
  # LOAD_BIOHIST=1: the device IO sizes and the page cache's hits (biohist.sh)
  bhp=; [ "${LOAD_BIOHIST:-0}" != 1 ] || { sh "$SB_ROOT/scripts/storage/biohist.sh" "$out/bio-$phase.txt" 2> "$out/bio-$phase.err" & bhp=$!; }
  k=0; [ $phase = cold ] || k=1
  i=0; pids=
  if [ -n "$TXGEN_SSH" ]; then
    _k=0; while [ $_k -lt $((2 * TXGEN_PIPES)) ]; do slot_spec $_k > /dev/null; _k=$((_k + 1)); done
    ssh -o BatchMode=yes "$TXGEN_SSH" "mkdir -p '$out' && rm -rf '$out/bar'" && tar -C "$out" -cf - --exclude=./node --exclude='./blocks-*' --exclude='./cpu-*' . |
      ssh -o BatchMode=yes "$TXGEN_SSH" "tar -C '$out' -xf -" || sb_die "load: copying $out to $TXGEN_SSH failed"
  fi
  while [ $i -lt "$TXGEN_PIPES" ]; do
    pd=$(pipe_dir $i); sfx=; [ $i = 0 ] || sfx=-p$i
    pspec=$(slot_spec $((k * TXGEN_PIPES + i)))
    ptps=$((TPS / TXGEN_PIPES + (i < TPS % TXGEN_PIPES ? 1 : 0)))
    ( TXGEN_TEMPO_BIN=$pd/txgen-tempo TXGEN_BENCH_BIN=$pd/bench ttnu pipeline --preset "$PRESET" --preset-path "$pspec" \
      --accounts "$LOAD_ACCOUNTS" --rpc-url "$turl" --metrics-url "http://$thost:$((PORT + 2))/metrics" --report-path "$out/report-$phase$sfx.json" \
      --tps "$ptps" --duration "$DURATION" --bloat-mib "$bloat_mib" --phase "$phase" --git-ref "$SB_IMPL_VERSION" \
      > "$out/txgen-$phase$sfx.log" 2>&1 && rc=0 || rc=$?; echo $rc > "$out/exit-$phase$sfx"
      [ $rc = 0 ] || echo "storage: load $impl $ds $phase: txgen pipeline $i exit $rc ($out/txgen-$phase$sfx.log)" >&2 ) &
    pids="$pids $!"; i=$((i + 1))
  done
  for _p in $pids; do wait "$_p" || :; done
  [ -z "$TXGEN_SSH" ] || ssh -o BatchMode=yes "$TXGEN_SSH" "cd '$out' && tar -cf - report-$phase*.json 2> /dev/null" | tar -C "$out" -xf - 2> /dev/null || :
  # drain: the phase ends when DRAIN_EMPTY (default 3) blocks in a row carry
  # no transaction (or after DRAIN_TIMEOUT s, default 300), so its backlog is
  # counted in it and the next phase starts on an empty pool (else its
  # transactions collide with the backlog's nonces: 6k of 1.5M included)
  dend=$(( $(sb_now_ms) + ${DRAIN_TIMEOUT:-300} * 1000 )); de=0; dl=$(sb_head "$url")
  while [ $de -lt ${DRAIN_EMPTY:-3} ] && [ "$(sb_now_ms)" -lt $dend ] && kill -0 "$SB_PID" 2> /dev/null; do
    sleep 0.2; dh=$(sb_head "$url"); [ -n "$dh" ] && [ "$dh" -gt "$dl" ] || continue
    while [ "$dl" -lt "$dh" ]; do
      dl=$((dl + 1))
      dn=$(curl -s -m 5 -X POST -H 'content-type: application/json' --data \
        "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"eth_getBlockTransactionCountByNumber\",\"params\":[\"$(printf 0x%x "$dl")\"]}" "$url" |
        sed -n 's/.*"result":"\(0x[0-9a-fA-F]*\)".*/\1/p')
      if [ -n "$dn" ] && [ $((dn)) = 0 ]; then de=$((de + 1)); else de=0; fi
    done
  done
  # shellcheck disable=SC2086 # cpp: empty without a cgroup, flp without a follow
  { kill "$smp" $cpp "$dsp" $flp; wait "$smp" $cpp "$dsp" $flp; } 2> /dev/null || :
  # shellcheck disable=SC2086 # bhp: empty unless LOAD_BIOHIST=1
  [ -z "$bhp" ] || { kill -INT $bhp; wait $bhp; } 2> /dev/null || :
  if node_gone "$phase"; then sb_emit "${ax}_$phase" "$impl" "$ds" node_exited 1 bool; break; fi
  r1=$(rsect "$dev")
  LOAD_CPU=$cpf LOAD_SUM_STORE=$lss python3 -I "$SB_ROOT/scripts/storage/load_sum.py" "$url" "$h0" $(( (r1 - r0) * 512 )) "$out/blocks-$phase" > "$out/sum-$phase" && sok=1 || sok=0
  [ $sok = 1 ] || { echo "storage: load $impl $ds $phase: no summary ($out/sum-$phase)" >&2; continue; }
  if [ -f "$out/blocks-$phase.win" ]; then
    python3 -I "$SB_ROOT/scripts/storage/diskio.py" sum "$out/disk-$phase.jsonl" "$out/blocks-$phase.win" \
      "$(awk '$1 == "txs" { print $2 }' "$out/sum-$phase")" "$DISK_CEIL" "$out/disk-$phase.procs" >> "$out/sum-$phase" ||
      echo "storage: load $impl $ds $phase: no disk summary ($out/disk-$phase.jsonl)" >&2
  fi
  if [ -s "$out/bio-$phase.txt" ]; then
    python3 -I "$SB_ROOT/scripts/storage/biohist.py" "$out/bio-$phase.txt" "$dev" \
      "$(awk '$1 == "txs" { print $2 }' "$out/sum-$phase")" >> "$out/sum-$phase" ||
      echo "storage: load $impl $ds $phase: no IO-size summary ($out/bio-$phase.txt)" >&2
  fi
  # submissions rejected for want of fee token (0 unless the phase outran its accounts' funding)
  sb_emit "${ax}_$phase" "$impl" "$ds" funding_failures "$(cat "$out/txgen-$phase.log" "$out"/txgen-$phase-p*.log 2> /dev/null | grep -c 'insufficient funds' || :)" 1
  # what txgen offered: every pipeline's bench send totals (its log's last
  # "Bench send completed" line), over DURATION, and each pipeline's sent/s;
  # pipes_died > 0 marks a phase in which a pipeline died during its send
  # (scripts/storage/load_offer.py)
  i=0; pl=
  while [ $i -lt "$TXGEN_PIPES" ]; do
    sfx=; [ $i = 0 ] || sfx=-p$i
    pl="$pl $out/txgen-$phase$sfx.log:$out/exit-$phase$sfx"; i=$((i + 1))
  done
  # shellcheck disable=SC2086
  python3 -I "$SB_ROOT/scripts/storage/load_offer.py" "$DURATION" $pl > "$out/offer-$phase" || :
  while read -r m v; do
    case $m in offered_tps | p*_sent_tps) u=tx/s ;; *) u=1 ;; esac
    sb_emit "${ax}_$phase" "$impl" "$ds" "$m" "$v" "$u"
  done < "$out/offer-$phase"
  while read -r m v; do
    case $m in blocks | txs | store_blocks | cpu_cores | *_ops_tx | proc_n | drop_passes) u=1 ;; span_s) u=s ;; tps) u=tx/s ;; mgas_s) u=Mgas/s ;; *_ms | drop_ms_mean) u=ms ;; cpu_us_tx) u=us ;;
      *_iops) u=IO/s ;; *_mbs) u=MB/s ;; *_pct) u=% ;; *_ios) u=1 ;; *) u=B ;; esac
    sb_emit "${ax}_$phase" "$impl" "$ds" "$m" "$v" "$u"
  done < "$out/sum-$phase"
done
# LOAD_AFTER=<command>: run by sh with WL_URL set to the node's RPC, after
# the phases and before the node stops (scripts/verify/workload.sh reads the
# node's chain and the state of the accounts its workload touched)
if [ -n "${LOAD_AFTER:-}" ] && ! node_gone "LOAD_AFTER"; then
  WL_URL=$url sh -c "$LOAD_AFTER" || echo "storage: load $impl $ds: LOAD_AFTER failed" >&2
fi
# LOAD_CHAIN=<file>: the node's chain over its RPC before it stops
# (scripts/engine/xe_chain.sh: <file> and <file>.br), for a full
# validator's import of it (scripts/engine/xe_box.sh verify); with LOAD_STORE
# and XE_CHAIN_RAW=0 (chst) <file>.rpc, what RPC still answers, the head
# included, then <file> from the block store (below)
chrpc=
if [ -n "${LOAD_CHAIN:-}" ] && ! node_gone "the chain's read"; then
  if [ -n "$chst" ]; then
    XE_CHAIN_HOLES=1 bash "$SB_ROOT/scripts/engine/xe_chain.sh" "$url" "$LOAD_CHAIN.rpc" >> "$LOAD_CHAIN.log" 2>&1 && chrpc=1
  else
    bash "$SB_ROOT/scripts/engine/xe_chain.sh" "$url" "$LOAD_CHAIN" > "$LOAD_CHAIN.log" 2>&1 && chrpc=1
  fi
  [ -n "$chrpc" ] || echo "storage: load $impl $ds: the chain's read failed ($LOAD_CHAIN.log)" >&2
fi
sb_stop; stopped=1; reap
[ -z "$qrp" ] || { kill "$qrp"; wait "$qrp"; } 2> /dev/null || :
# LOAD_STORE=<file>: the node's block store (its run directory's
# journal.blocks: every committed block) kept before its datadir goes, for a
# full validator's replay of it (scripts/engine/xe_box.sh verify)
if [ -n "${LOAD_STORE:-}" ]; then
  _js=$(find "$dd" -path '*/run/journal.blocks' 2> /dev/null | head -n 1)
  if [ -n "$_js" ]; then cp "$_js" "$LOAD_STORE" || echo "storage: load $impl $ds: copying the block store failed" >&2
  else echo "storage: load $impl $ds: no block store in $dd" >&2; fi
fi
# chst: <file>, block 0 to the head RPC gave, from the block store, each
# block's parent the block below and every block RPC answered the same
# (scripts/engine/xe_chain_store.py); with no block store, <file>.rpc when
# RPC answered every block
if [ -n "$chst" ] && [ -n "$chrpc" ]; then
  if [ -s "$LOAD_STORE" ]; then
    python3 -I "$SB_ROOT/scripts/engine/xe_chain_store.py" "$LOAD_STORE" "$LOAD_CHAIN" "$LOAD_CHAIN.rpc" "$LOAD_CHAIN.g0"
  else
    awk 'NR - 1 != $1 { exit 1 }' "$LOAD_CHAIN.rpc" && cp "$LOAD_CHAIN.rpc" "$LOAD_CHAIN"
  fi >> "$LOAD_CHAIN.log" 2>&1 || echo "storage: load $impl $ds: the chain's read failed ($LOAD_CHAIN.log)" >&2
fi
[ $ok = 1 ] || { echo "storage: load $impl $ds not ready (log $log):" >&2; tail -5 "$log" >&2; }
sb_emit $ax "$impl" "$ds" oom "$SB_OOM" bool
_tr=0; [ -z "$TXGEN_SSH" ] || _tr=1
sb_emit $ax "$impl" "$ds" txgen_remote "$_tr" bool
_q=0; [ -z "$qrp" ] || _q=1
sb_emit $ax "$impl" "$ds" qrpc "$_q" bool
[ -z "$qrp" ] || [ ! -s "$out/qrpc" ] || while read -r m v; do sb_emit $ax "$impl" "$ds" "$m" "$v" 1; done < "$out/qrpc"
sb_emit $ax "$impl" "$ds" node_exit "$NODE_EXIT" 1
sb_emit $ax "$impl" "$ds" peak_rss_bytes "$SB_PEAK_RSS" B
sb_emit $ax "$impl" "$ds" cgroup_peak_bytes "$SB_CG_PEAK" B
# the cgroup's memory.max (MEM_CAP; "max" when uncapped: null) and its
# memory.events high, max and oom counts (scripts/storage/lib.sh sb_collect)
case $SB_CG_MAX in *[!0-9]*) SB_CG_MAX= ;; esac
sb_emit $ax "$impl" "$ds" cgroup_mem_max_bytes "$SB_CG_MAX" B
sb_emit $ax "$impl" "$ds" cgroup_high_events "$SB_CG_HIGHEV" 1
sb_emit $ax "$impl" "$ds" cgroup_max_events "$SB_CG_MAXEV" 1
sb_emit $ax "$impl" "$ds" cgroup_oom_events "$SB_CG_OOMEV" 1
# memory.events' oom_kill, and memory.stat sampled through the run (lib.sh):
# the peaks of anon+shmem and of file cache, the run's file refaults and
# major faults, and the sample count (xe_box.sh's INVALID(mem) rule reads them)
sb_emit $ax "$impl" "$ds" cgroup_oom_kill_events "$SB_CG_OOMKILLEV" 1
sb_emit $ax "$impl" "$ds" cgroup_anon_shmem_peak_bytes "$SB_CG_ASPEAK" B
sb_emit $ax "$impl" "$ds" cgroup_file_peak_bytes "$SB_CG_FILEPEAK" B
sb_emit $ax "$impl" "$ds" cgroup_workingset_refault_file "$SB_CG_REFAULT" 1
sb_emit $ax "$impl" "$ds" cgroup_pgmajfault "$SB_CG_PGMAJ" 1
sb_emit $ax "$impl" "$ds" cgroup_memstat_samples "$SB_CG_MSN" 1
sb_emit $ax "$impl" "$ds" cpu_ms_life "$SB_CPU_MS" ms
rm -rf "$dd"
