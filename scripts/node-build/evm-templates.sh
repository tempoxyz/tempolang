#!/bin/sh
# Per-template execution cost of txgen's EVM templates (public-mix's vault
# and zone transactions) in the offline builder (drivers/node_build.tl):
# txgen generates the preset's setup and N transactions of one template
# family without a node (no --rpc: every nonce from 0), the builder runs
# setup and workload from the run's genesis (its timestamp moved to the
# generation time, so the 25-second expiring nonces are valid), and
# TL_TXINS=1 (node/import.tl) gives each transaction's exec_tx
# instructions, which are deterministic; time on a shared Hand is not.
#   scripts/node-build/evm-templates.sh RENDERED PRESETS GENESIS [N [KINDS]]
# RENDERED: a run's public-mix-rendered.yml (the helper's expanded preset:
# setup steps and per-user templates); PRESETS: tempo's
# contrib/bench/txgen/presets (the rendered file's include); GENESIS: the
# run's genesis.json (txgen's users funded); N (default 6000) transactions a
# family; KINDS (default "vault_deposit vault_withdraw zone_deposit
# zone_withdraw"). Env: TXGEN (txgen-tempo binary, default txgen-tempo),
# NB (a node_build ELF, default built here), W (work dir, default
# ~/.cache/tl-evm-templates). Prints, per family, the transactions, their
# mean gas used and mean instructions (and all succeeded or not), and each
# setup step kind the same way with VERBOSE=1. The fee payer and the two
# deployer accounts (mnemonic indices 100000-100002) are funded as F lines
# with TL_NB_NOACCT=1 (balance slots only, nonce 0).
set -eu
R=$(cd "$(dirname "$0")/../.." && pwd)
RENDERED=$1; PRESETS=$(cd "$2" && pwd); GENESIS=$3; N=${4:-6000}
KINDS=${5:-"vault_deposit vault_withdraw zone_deposit zone_withdraw"}
TXGEN=${TXGEN:-txgen-tempo}; W=${W:-$HOME/.cache/tl-evm-templates}
mkdir -p "$W"
if [ -z "${NB:-}" ]; then NB=$W/nb; (cd "$R" && STATE_FILES=full sh scripts/node-build/build.sh tests/crypto/tlc.sh "$NB" > /dev/null); fi
export TXGEN_ACCOUNTS=1000 TXGEN_EXISTING_RECIPIENTS_START=10000 TXGEN_EXISTING_RECIPIENTS_END=20000
export TXGEN_TIP20_TOKENS='["0x20c0000000000000000000000000000000000000"]' TXGEN_CHAIN_ID=1337
M="test test test test test test test test test test test junk"
for k in $KINDS; do
  # the rendered preset with only family k in its mix
  awk -v inc="include: $PRESETS/public-mix.yml" -v k="$k" '
    NR == 1 && /^include:/ { print inc; next }
    /^mix:/ { mix = 1; print; next }
    !mix { print; if ($0 ~ "^  " k "_[0-9]+:$") { t = $1; sub(":", "", t); ts[++nt] = t } }
    END { for (i = 1; i <= nt; i++) { print "- template: " ts[i]; print "  weight: 1" } }' "$RENDERED" > "$W/spec-$k.yml"
  ts=$(date +%s)
  "$TXGEN" generate -s "$W/spec-$k.yml" -n "$N" --seed 7 -o "$W/gen-$k.ndjson" > /dev/null 2>&1
  jq --arg ts "$(printf '0x%x' $((ts - 2)))" '.timestamp = $ts' "$GENESIS" > "$W/genesis-$k.json"
  {
    (cd "$R" && sh src-tl/node/genesis.sh "$W/genesis-$k.json" -)
    for i in 100000 100001 100002; do
      a=$(cast wallet address --mnemonic "$M" --mnemonic-index $i | tr 'A-F' 'a-f'); echo "F ${a#0x}"
    done
    jq -r '"X 0 0 " + .raw' "$W/gen-$k.ndjson"
  } > "$W/in-$k"
  TL_TXINS=1 TL_NB_NOACCT=1 "$NB" 500 0 0 0 0 0 0 0 0 1 < "$W/in-$k" > "$W/out-$k" 2> "$W/err-$k"
  # TI lines follow the input's order (one sender lane each, arrival order)
  grep '^TI ' "$W/out-$k" > "$W/ti-$k"
  [ "$(wc -l < "$W/ti-$k")" = "$(wc -l < "$W/gen-$k.ndjson")" ] || { echo "evm-templates: $k: $(wc -l < "$W/ti-$k") TI lines for $(wc -l < "$W/gen-$k.ndjson") transactions" >&2; exit 1; }
  jq -r '.phase + " " + .id' "$W/gen-$k.ndjson" | paste -d ' ' - "$W/ti-$k" | awk -v v="${VERBOSE:-0}" '
    { id = $2; sub(/^setup\./, "", id); sub(/_[0-9]+$/, "", id); if ($1 == "setup") id = "setup:" id
      n[id]++; g[id] += $7; i[id] += $8; ok[id] += $6 }
    END { for (x in n) if (v == 1 || x !~ /^setup:/) printf "%-24s n=%d gas=%.0f ins=%.0f ok=%d\n", x, n[x], g[x] / n[x], i[x] / n[x], ok[x] }'
done
