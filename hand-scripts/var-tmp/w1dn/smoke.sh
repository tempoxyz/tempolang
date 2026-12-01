#!/bin/sh
# smoke: N tl validators from tests/node/tlnet's localnet (slots 2..6) through up.sh
# usage: smoke.sh <repo> <bin> <out> [slots]
set -eu
R=$1; BIN=$2; O=$3; SL=${4:-2 3 4 5 6}
rm -rf "$O"; mkdir -p "$O/localnet"
gzip -dc "$R/tests/node/tlnet/genesis.json.gz" > "$O/localnet/genesis.json"
while read -r i k s; do
  case " $SL " in *" $i "*) ;; *) continue;; esac
  d=$O/localnet/127.0.0.1:8${i}00; mkdir -p "$d"
  printf '0x%s' "$k" > "$d/signing.key"; printf '%s' "$s" > "$d/signing.share"
  printf '%0128x' "$i" > "$d/enode.identity"
done < "$R/tests/node/tlnet/slots.txt"
n=$(echo $SL | wc -w); V=$(for x in $SL; do printf 'tl '; done)
cd "$R"
env MIXNET=$O/net VALS="$V" FOLS="" TL_GOSSIP=0 TL_DEVP2P=0 TL_VAL_BIN=$BIN \
  TL_LAUNCHER_CACHE=$O/lcache sh scripts/mixnet/up.sh "$O/localnet" > "$O/up.log" 2>&1
echo "up: $?"; cat "$O/up.log"
