#!/bin/sh
# scripts/mixnet/blast.sh and drivers/node_load.tl's blast mode (B line),
# without a devnet: the accounts' keys keccak256(seed, index) and addresses
# (account 0 of seed 1 is 0x0723aecc..8c11, as cast wallet address derives
# it from that key) and their TIP-20 balance slots; two accounts' two
# nonces each, nonce major, the first nonce with GAS0's gas limit, pinned
# byte for byte (cast decode-transaction recovers account 0 as the signer
# of the third); blast.sh sign's split of rate * secs transactions into
# CONNS shards of TPS ticks a second (every transaction in exactly one JSON
# batch, each account's nonces in one shard in order); and blast.sh fund's
# genesis balances and total supply.
# usage: tests/node/blast/run.sh [tlc, unused]     (from the repository root)
set -eu
R=$(pwd)
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
export BLAST_BIN_DIR=$T/bin
B=$(bash "$R/scripts/mixnet/blast.sh" accounts 8 2)
[ "$B" = 96 ] || { echo "accounts: $B, want 96 (2 * CONNS at the minimum)"; exit 1; }
CONNS=2 TPS=2 NONCES=4 CHAIN=1337 bash "$R/scripts/mixnet/blast.sh" sign "$T/s" 8 2 > "$T/sign.log"
grep -q 'txs=16$' "$T/sign.log" || { echo "sign: $(cat "$T/sign.log")"; exit 1; }
BIN=$(ls "$T"/bin/node_load-* | head -1)
echo "B 1337 20000000000 100000 1 0 3 1 0x20c0000000000000000000000000000000000000 1" | "$BIN" > "$T/f"
head -n 1 "$T/f" | grep -q '^F 0x5c78a3d715a8383389197cd627307924f813f43571590429f1caa2d37bcb96ad 0x0723aeccfb65325ba9f45c3a991beee5431c8c11$' ||
  { echo "account 0: $(head -n 1 "$T/f")"; exit 1; }
[ "$(wc -l < "$T/f")" = 3 ] || { echo "fund lines: $(wc -l < "$T/f")"; exit 1; }
h=$(echo "B 1337 20000000000 100000 1 0 2 2 0x20c0000000000000000000000000000000000000 0 600000" | "$BIN" | sha256sum | cut -c1-64)
[ "$h" = 250c5b40d0f9db119636bc865d61d7d55226cd468ac0588c17837e55768c2832 ] || { echo "transactions: sha256 $h"; exit 1; }
# the split: 2 shards x 4 ticks of 2 transactions, JSON arrays of
# eth_sendRawTransaction; shard 0 holds accounts 0 and 1 (the 4 accounts
# rate * secs / NONCES needs, over 2 shards), nonce major
n=0
for s in 0 1; do for k in 0 1 2 3; do
  f=$T/s/$s/$k.json
  c=$(jq 'length' "$f"); [ "$c" = 2 ] || { echo "$f: $c transactions"; exit 1; }
  jq -e 'all(.[]; .method == "eth_sendRawTransaction" and (.params[0] | startswith("0x02")))' "$f" > /dev/null || { echo "$f: not a batch"; exit 1; }
  n=$((n + c))
done; done
[ "$n" = 16 ] && [ ! -e "$T/s/0/4.json" ] || { echo "split: $n transactions"; exit 1; }
echo "B 1337 20000000000 100000 1 0 2 4 0x20c0000000000000000000000000000000000000 0 600000" | "$BIN" > "$T/want"
jq -r '.[] | .params[0]' "$T"/s/0/0.json "$T"/s/0/1.json "$T"/s/0/2.json "$T"/s/0/3.json > "$T/got"
cmp -s "$T/want" "$T/got" || { echo "shard 0 is not accounts 0 and 1, nonces 0..3, in order"; exit 1; }
# fund: three accounts into a two-token genesis (one balance already
# there); token 0's supply 0x10 grows by 3 * (2^64 - 1)
mkdir -p "$T/ln"
cat > "$T/ln/genesis.json" << 'EOF'
{"config":{"chainId":1337},"alloc":{"0x20C0000000000000000000000000000000000000":{"storage":{"0x0000000000000000000000000000000000000000000000000000000000000008":"0x10"}},"0x20c0000000000000000000000000000000000001":{"storage":{"0x5c78a3d715a8383389197cd627307924f813f43571590429f1caa2d37bcb96ad":"0x1"}},"0x1111111111111111111111111111111111111111":{"balance":"0x0"}}}
EOF
JOBS=2 bash "$R/scripts/mixnet/blast.sh" fund "$T/ln" 0 3 > "$T/fund.log"
g=$T/ln/genesis.json
[ "$(jq '.alloc["0x20C0000000000000000000000000000000000000"].storage | length' "$g")" = 4 ] || { echo "fund: token 0 slots"; exit 1; }
[ "$(jq '.alloc["0x20c0000000000000000000000000000000000001"].storage | length' "$g")" = 4 ] || { echo "fund: token 1 slots"; exit 1; }
s=$(jq -r '.alloc["0x20C0000000000000000000000000000000000000"].storage["0x0000000000000000000000000000000000000000000000000000000000000008"]' "$g")
[ "$s" = 0x000000000000000000000000000000000000000000000003000000000000000d ] || { echo "fund: supply $s"; exit 1; }
b=$(jq -r '.alloc["0x20c0000000000000000000000000000000000001"].storage["0x5c78a3d715a8383389197cd627307924f813f43571590429f1caa2d37bcb96ad"]' "$g")
[ "$b" = 0x1 ] || { echo "fund: an existing balance changed to $b"; exit 1; }
echo "blast: keys, transactions, split and fund ok"
