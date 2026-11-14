#!/bin/sh
# Genesis vectors for the import driver: block 0 of a chain with the
# chainspec genesis it must match.
#   C <chain id>
#   V <fork ordinal> <timestamp>              per scheduled hardfork (forks.sh)
#   G <nonce> <timestamp> <gas limit> <base fee> <extra data> <mix hash> <coinbase>
#   B 0 <hash> 0
#   A <addr> <balance32> <nonce> <code>     per genesis alloc account
#   S <addr> <slot32> <value32>             per alloc storage slot
#   R <debug_getRawBlock hex of block 0>
# usage: genesis.sh <genesis.json> <rpc url> [count] > vectors.txt
# (rpc url may be a file holding block 0 as fetch.sh lines, B and R)
# (tempoxyz/tempo crates/chainspec/src/genesis/{presto,moderato}.json). With
# count > 1, blocks 1..count-1 follow as fetch.sh lines (PRE=1 prestate).
set -eu
G=$1; RPC=$2; COUNT=${3:-1}
D=$(dirname "$0")
TMP=$(mktemp)
jq -r '
  def pad: ltrimstr("0x") | if length < 16 then ("0" * (16 - length)) + . else . end;
  def num: if type == "number" then . else (ltrimstr("0x") | explode | reduce .[] as $c (0; . * 16 + (if $c >= 97 then $c - 87 elif $c >= 65 then $c - 55 else $c - 48 end))) end;
  "C \(.config.chainId)",
  "G \(.nonce | pad) \(.timestamp | num) \(.gasLimit | num) \(.baseFeePerGas | num) \(.extraData // "0x") \(.mixHash // "0x00") \(.coinbase // "0x0000000000000000000000000000000000000000")"' "$G"
sh "$D/forks.sh" "$G"
if [ -f "$RPC" ]; then cp "$RPC" "$TMP"; else sh "$D/fetch.sh" "$RPC" 0 1 > "$TMP"; fi
grep '^B' "$TMP"
jq -r '
  def pad64: ltrimstr("0x") | if length < 64 then ("0" * (64 - length)) + . else . end;
  def num: if type == "number" then . else (ltrimstr("0x") | explode | reduce .[] as $c (0; . * 16 + (if $c >= 97 then $c - 87 elif $c >= 65 then $c - 55 else $c - 48 end))) end;
  def addr: ascii_downcase | if startswith("0x") then . else "0x" + . end;
  .alloc | to_entries[] | (.key | addr) as $a
  | "A \($a) \((.value.balance // "0x0") | pad64) \((.value.nonce // 0) | num) \(.value.code // "0x")",
    ((.value.storage // {}) | to_entries[] | "S \($a) \(.key | pad64) \(.value | pad64)")' "$G"
grep '^R' "$TMP"
rm -f "$TMP"
if [ "$COUNT" -gt 1 ]; then PRE=1 sh "$D/fetch.sh" "$RPC" 1 $((COUNT - 1)); fi
