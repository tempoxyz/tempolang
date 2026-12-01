#!/bin/sh
# tests/node/xe_x3/adv.sh: the named adversarial inputs of tests/node/xe_x3
# (jgti, jlti) for TL_XE_SHARD's deferral: one block of TXG-shaped
# transactions (0x76 on expiring nonces, fee and transfer in pathUSD) among
# eight accounts, account 0 (s) funded with 13,000 units (TL_NB_LOWBAL=1000:
# the first funded account only) and the rest with 2^100. Transaction tx_i
# (s -> account 2, 12,500 units) cannot pay its transfer from s's own
# balance after the fee's precharge (gas limit x max fee, 12,000), so it
# succeeds only when tx_j (account 1 -> s, 20,000 units), from a sender of
# another shard (xe's indexes follow the F lines, ownership is idx % P, so
# accounts 0 and 1 never share a shard), runs before it:
#   jgti  tx_j at a later position than tx_i: tx_i fails (the kernel's
#         revert, then the general segment's failed receipt in arrival
#         order), as the serial kernel and the generic path fail it
#   jlti  tx_j earlier: tx_i succeeds
# Fillers among accounts 3..7 sit around them. Writes <out> (the builder's
# input: <base>'s genesis lines, then F and X lines) and <out>.names
# ("tx_i <hex>" and "tx_j <hex>": the signed bytes, for rcpt.py).
# usage: adv.sh jgti|jlti <bin dir with keys and load> <genesis lines> <out>
#        (the genesis lines: src-tl/node/genesis.sh's, as bench.sh writes them)
set -eu
name=$1; B=$2; base=$3; out=$4
P=0x20c0000000000000000000000000000000000000
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
a=0
while [ $a -lt 8 ]; do "$B/keys" $a 1 | awk '{ $4 = 1; print }' > "$T/k$a"; a=$((a + 1)); done
addr() { awk '{ print $3 }' "$T/k$1"; }
# tx <sender> <recipient> <global index>: amount 1 + the index; node_load
# takes two senders at least and goes round robin by the index, so the
# sender's K line is at index % 2 beside another's, and the recipient is
# the payments mix's one merchant (Z: every call a transfer, every
# recipient drawn from the M lines)
tx() {
  o=$(( ($1 + 1) % 8 ))
  { echo "C 1337 40000000000 300000 0 1 $3 25 0 0 0 0 0 0 $P $P 0 0 1"; echo "Z 1 1 0 0 0 100 0"; echo "M $(addr $2)"
    if [ $(($3 % 2)) = 0 ]; then cat "$T/k$1" "$T/k$o"; else cat "$T/k$o" "$T/k$1"; fi; } | "$B/load" | grep '^X ' | head -1
}
ti=$(tx 0 2 12499); tj=$(tx 1 0 19999)
{
  grep -v '^[FX] ' "$base"
  a=0; while [ $a -lt 8 ]; do echo "F $(addr $a)"; a=$((a + 1)); done
  case $name in
    jgti) tx 3 4 101; tx 4 5 102; echo "$ti"; tx 5 6 103; echo "$tj"; tx 6 7 104; tx 7 3 105 ;;
    jlti) tx 3 4 101; echo "$tj"; tx 4 5 102; echo "$ti"; tx 5 6 103; tx 6 7 104 ;;
    *) echo "adv.sh: unknown input $name" >&2; exit 2 ;;
  esac
} > "$out"
{ echo "tx_i $(echo "$ti" | awk '{ print $4 }')"; echo "tx_j $(echo "$tj" | awk '{ print $4 }')"; } > "$out.names"
