#!/bin/sh
# Builds src-tl/drivers/node_state_disk.tl over the node's state stack in one
# STATE_FILES mode (full: node/store_load.tl walks the store into the
# tables; disk: node/state_disk.tl opens it), as
# tests/store/build_store_load.sh builds node_store_load.
# disk2: node/state_disk2.tl over datadir v2 (store/v2.tl).
# disk3: node/state_disk3.tl, the backend itself (docs/engine/disk3.md).
# Usage: sh tests/node/state_disk/build.sh full|disk|disk2|disk3 OUT (KEEP_TMPD=1 keeps the generated helpers;
# disk3 only: DRIVER=file links that driver in place of drivers/node_state_disk.tl)
set -eu
cd "$(dirname "$0")/../../.."
MODE=$1
OUT=$2
TLC=tests/store/tlc
S=src-tl
export STATE_FILES=$MODE
# full mode walks the store with node/store_load.tl, which sources.sh links
# (with the engine) only with STORE_LOAD=1
if [ "$MODE" = full ]; then export STORE_LOAD=1; fi
. "$S/node/sources.sh" > /dev/null
T=$S/store
K="$S/crypto/keccak.tl $S/crypto/keccak_f.tl"
TMPD=$(mktemp -d)
[ -n "${KEEP_TMPD:-}" ] || trap 'rm -rf "$TMPD"' EXIT
echo 'fn sf_exec_full() -> u64 { return 0; }' > "$TMPD/sf_exec.tl"
# node/iface.tl's if_nohist, which node/state_full.tl reads (f60d20c9): this build links no iface.tl
echo 'var if_nohist: u64;' >> "$TMPD/sf_exec.tl"
# and its if_par_veto, which node/state_disk3.tl sets at the store's open
echo 'var if_par_veto: u64;' >> "$TMPD/sf_exec.tl"
# shellcheck disable=SC2154
SF=$(echo " $ST " | sed "s| $T/mpt.tl | |; s| [^ ]*/state_full.tl | |; s| $S/node/store_load[_a-z]*.tl | |; s| $S/node/state_disk2*.tl | |; s| [^ ]*/sf_exec.tl | $TMPD/sf_exec.tl |")
# disk2 answers bk_state_has_storage itself: state_full.tl's walk is linked
# as sf_has_storage_tab (as src-tl/node/sources.sh stages it)
SFULL=$S/node/state_full.tl
if [ "$MODE" = disk2 ]; then
  SFULL=$TMPD/state_full.tl
  sed 's/^fn bk_state_has_storage(/fn sf_has_storage_tab(/' "$S/node/state_full.tl" > "$SFULL"
fi
# eng_kept_fast: blocks the store finalized from a kept root (disk2's one
# root per block; 0 elsewhere)
echo 'fn eng_kept_fast() -> u64 { return 0; }' > "$TMPD/kept0.tl"
# the pipelined validator's store interface (W3) for the driver's pipeline
# phase: full and disk root at pp_st_defer and keep the root for
# pp_st_attach (disk2 links node/state_disk2_pipe.tl)
cat > "$TMPD/pp_fake.tl" <<'PPEOF'
var pp_fk_root: [u8; 32];
var pp_fk_blk: u64;
fn pp_st_defer(block: u64) -> u64 { state_root(bufaddr(pp_fk_root)); pp_fk_blk = block + 1; return 0; }
fn pp_st_ready(block: u64) -> u64 { if pp_fk_blk == block + 1 { return 1; } return 0; }
fn pp_st_attach(block: u64, out32: u64) -> u64 { if pp_fk_blk != block + 1 { return 9; } st_cp32(out32, bufaddr(pp_fk_root)); return 0; }
fn pp_st_drop(block: u64) -> u64 { if pp_fk_blk == block + 1 { pp_fk_blk = 0; } return 0; }
fn d_pipe_kill() -> u64 { return 0; }
fn d_pipe_stat() -> u64 { return 0; }
fn d_seen_note(k32: u64) -> u64 { return 0; }
@legacy;
PPEOF
EXTRA="$S/node/store_load.tl $TMPD/kept0.tl $TMPD/pp_fake.tl"
if [ "$MODE" = disk ]; then EXTRA="$S/node/state_disk.tl $TMPD/kept0.tl $TMPD/pp_fake.tl"; fi
if [ "$MODE" = disk3 ]; then
  # node/state_disk3.tl is the whole backend (no state.tl, state_full.tl or
  # mpt_mem.tl): the driver's helpers from those files, its store root
  # through v2, and no from-scratch reference (st_fetch 1: the full-mode
  # run is the reference); the pipeline phase through disk3's own store
  # interface (node/state_disk3_pipe.tl: TL_PIPE=1 with TL_D3_R3=1 defers
  # roots to r3's workers, else it refuses and the driver roots at once),
  # its counters a "P deferred refused attached kept settled dropped
  # waited" line; the workload's seen slot of each fresh hash noted as the
  # handler notes its own (node/handler.tl hd_seen_note, into the
  # hd_snk node/state_disk3_pfstub.tl declares; d3h_noted reads it)
  cat > "$TMPD/d3_shim.tl" <<'EOF'
@span(out, 32) fn eng_root(out: u64) -> u64 { return d3_store_root(out); }
fn eng_kept_fast() -> u64 { if d3s_stat(0) == 1 { d3s_report(); } return d3_kept_fins(); }
fn imp_env(key: u64, klen: u64, def: u64) -> u64 { return def; }
var sf_canary: u64;
fn d_seen_note(k32: u64) -> u64 { let i = 0; while i < 32 fuel 32 { store8(bufaddr(hd_snk) + 32 * (load64(k32 + 24) & 65535) + i, load8(k32 + i)); i = i + 1; } return 0; }
fn sf_stats_applied() -> u64 { return 0; }
fn sf_stats_records() -> u64 { return 0; }
fn state_root_full(out32: u64) -> u64 { return IF_UNAVAILABLE; }
fn st_eq(a: u64, b: u64, n: u64) -> u64 { return mem_eq(a, b, n); }
fn st_zero32(p: u64) -> u64 { store64(p, 0); store64(p + 8, 0); store64(p + 16, 0); store64(p + 24, 0); return 0; }
fn d_pipe_kill() -> u64 { return 0; }
fn d_pipe_stat() -> u64 {
    put('P');
    let i = 0;
    while i < 7 fuel 7 { put(' '); put_num(d3p_stat(i)); i = i + 1; }
    put(10);
    return 0;
}
@legacy;
EOF
  SF=$(echo " $ST " | sed "s| $T/mpt.tl | |; s| [^ ]*/sf_exec.tl | $TMPD/sf_exec.tl |")
  # (the JIT keccak for r3, the roots of TL_D3_R3=1)
  # the front: node/state_api.tl's forwarders, and with TL_V3_PF=1 a
  # prefetch before every block of keys the workload reads
  # (src-tl/tests/d3pf_front.tl); no handler, so no transaction fields
  # (node/state_disk3_pfstub.tl)
  # shellcheck disable=SC2086
  "$TLC" build0 $S/rt.tl $S/node/hex.tl $S/rlp.tl $S/lib/mem.tl $S/node/rlp.tl $S/node/vectors.tl $K $S/crypto/jit_map.tl $S/crypto/x86_jit.tl $S/crypto/keccak_jit.tl $T/mpt.tl $T/state_root.tl $SF \
    $S/node/state_disk3_pfstub.tl $S/tests/d3pf_front.tl $S/tests/d3rs_front.tl "$TMPD/d3_shim.tl" "${DRIVER:-$S/drivers/node_state_disk.tl}" -o "$OUT"
  exit 0
fi
if [ "$MODE" = disk2 ]; then
  # the driver checks the store's root through eng.tl's eng_root
  echo '@span(out, 32) fn eng_root(out: u64) -> u64 { return v2_root(out); }' > "$TMPD/eng_root_v2.tl"
  echo 'fn eng_kept_fast() -> u64 { return v2u_stat(1); }' >> "$TMPD/eng_root_v2.tl"
  # node/import.tl's environment lookup (the driver forks no split mempool
  # reader, so TL_SPLITVAL reads as unset)
  echo 'fn imp_env(key: u64, klen: u64, def: u64) -> u64 { return def; }' >> "$TMPD/eng_root_v2.tl"
  # node/handler.tl's scratch, whose key node/state_disk2_hot.tl's seen
  # test reads (0 here: no handler, so no key)
  echo 'var hd_b: u64;' >> "$TMPD/eng_root_v2.tl"
  echo 'fn d_seen_note(k32: u64) -> u64 { return 0; }' >> "$TMPD/eng_root_v2.tl"
  # the pipeline phase: the sealer killed once (the node roots the waiting
  # layer itself and forks another), and the pipeline's counters as a line
  # "P <deferred> <sealer roots> <roots made here> <attached early> <dropped>
  # <finalized from a kept layer> <kept layers dropped>"
  cat >> "$TMPD/eng_root_v2.tl" <<'PPEOF'
fn d_pipe_kill() -> u64 { if sl2_pid != 0 { syscall6(62, sl2_pid, 9, 0, 0, 0, 0); } return 0; }
fn d_pipe_stat() -> u64 { put('P'); let i = 0; while i < 5 fuel 5 { put(' '); put_num(sd2p_stat(i)); i = i + 1; } put(' '); put_num(sd2_kfast); put(' '); put_num(sd2_kfall); put(' '); put_num(sd2_rekeeps); put(10); flush(); return 0; }
PPEOF
  EXTRA="$S/node/state_disk2.tl $TMPD/eng_root_v2.tl"
fi
# shellcheck disable=SC2086
"$TLC" build0 $S/rt.tl $S/node/hex.tl $S/rlp.tl $S/lib/mem.tl $S/node/rlp.tl $S/node/vectors.tl $K $T/mpt.tl $T/state_root.tl $SF \
  "$SFULL" $S/node/state_api.tl $EXTRA $S/drivers/node_state_disk.tl -o "$OUT"
