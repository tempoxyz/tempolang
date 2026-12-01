# tempolang node image

`ghcr.io/tempoxyz/tempolang-node` runs the tempolang node (src-tl/node) as a
full-state follower of Tempo mainnet (presto) or the Moderato testnet,
serving Ethereum JSON-RPC from its own executed and verified state. It is
built by [Dockerfile](Dockerfile) from the committed seed (no Rust) and
published by .github/workflows/node-image.yml on every push to main as
:<commit>, :sha-<7 hex> and :main, with a build provenance attestation.

    docker build -f scripts/node-image/Dockerfile -t tempolang-node .
    docker run -v tl-data:/data -p 8545:8545 -p 9100:9100 tempolang-node follow

## follow

1. First start, empty /data: tempo's newest snapshot of NET is downloaded
   with its state history (scripts/node-replay/tempo-snap.sh, about 40 GB
   for mainnet, 180 GB for Moderato) and converted into /data/snap.bin
   (about 0.8 GB for mainnet), whose state root must match the block
   header's; the download is deleted.
2. scripts/node-replay/run.sh resumes from snap.bin, catches up from
   UPSTREAM_RPC (debug_getRawBlock) and then follows LIVE_RPC's finalized
   blocks with their finalization certificates (consensus_getFinalization),
   BLS-verified. Every block is executed and its state root, receipts root,
   bloom and gas checked; snap.bin is rewritten every SNAP_EVERY blocks and
   a restart resumes from it (about 15 s for mainnet).
3. A block that is not all ok stops the node (exit 7): the pod restarts and
   stops again at the same block, so a divergence from the chain shows as a
   crash loop, never as wrong answers. Exit 9 (a snapshot whose root does not
   match) moves snap.bin aside so the next start converts a fresh one.

The block source is not trusted for correctness (certificates and roots
are checked), only for liveness. In a cluster point UPSTREAM_RPC at a Rust
node directly (it needs eth_*, debug_getRawBlock and
consensus_getFinalization), not at a load balancer that routes to this
node.

The JSON-RPC listens on 0.0.0.0:RPC_PORT in load-balancer mode
(docs/ARCHITECTURE.md, "Load-balancer mode"): any request it cannot answer
the way an archive node would (an unknown method; a block, transaction,
receipt or log range outside the blocks it keeps or past its head; state
older than its history; a "pending" tag; a gas price walk short of
history) and every request while its head block is more than STALE_SECS
old is answered HTTP 503 with its JSON-RPC body; a batch with one such call
is answered 503 whole. Errors an archive node gives too (reverts, invalid
params) stay 200. It keeps the blocks it imported since it started (up to
65,536 or the 6 GiB ring), and state history for 5,000 blocks of those.

Methods with parity against the Rust node (tests/node/rpc, and the live
runs of scripts/node-rpc/live.sh on mainnet: 559,405 of 559,405 calls):
eth_chainId, eth_blockNumber, net_version, eth_syncing, web3_sha3,
eth_getBlockByNumber, eth_getBlockByHash,
eth_getBlockTransactionCountByNumber, eth_getBlockTransactionCountByHash,
eth_getTransactionByHash, eth_getTransactionByBlockNumberAndIndex,
eth_getTransactionByBlockHashAndIndex, eth_getTransactionReceipt,
eth_getBlockReceipts, eth_getLogs, eth_getBalance, eth_getCode,
eth_getStorageAt, eth_getTransactionCount, eth_feeHistory, eth_gasPrice,
eth_maxPriorityFeePerGas, eth_getHeaderByNumber, eth_getHeaderByHash,
debug_getRawBlock, debug_getRawHeader, debug_getRawTransaction,
debug_getRawReceipts. eth_call, eth_estimateGas, eth_getProof, eth_createAccessList and the
trace methods match on the recorded fixtures (devnet_dev, presto_40m,
moderato_43m) but were not part of the live mainnet runs.
eth_sendRawTransaction is not for a follower (it has no peers to gossip
to).

## Settings

| env | default | |
|---|---|---|
| NET | presto | presto (mainnet) or moderato |
| DATA_DIR | /data | snap.bin, the bootstrap download, start count |
| RPC_PORT | 8545 | JSON-RPC (HTTP and WebSocket), 0.0.0.0 |
| STATUS_PORT | 9100 | /cgi-bin/healthz, /cgi-bin/readyz, /cgi-bin/metrics |
| RPC_WORKERS | 4 | read worker processes (node/rpc_workers.tl) |
| STALE_SECS | 15 | head age past which every request is 503 |
| UPSTREAM_RPC | https://rpc.tempo.xyz (moderato: https://rpc.moderato.tempo.xyz) | catch-up block source |
| LIVE_RPC | UPSTREAM_RPC | finalized blocks and certificates |
| SNAP_EVERY | 20000 | blocks between snapshots |
| JOBS, REQ | 8, 50 | catch-up requests in flight, blocks per request |
| STUCK_SECS | 300 | healthz fails when live and no block for this long |
| LOG_EVERY | 100 | log every n-th live block line (lines not all ok always) |

Status: /cgi-bin/healthz is 200 while the node runs (503 once it stopped,
or when live with no block for STUCK_SECS): a liveness probe.
/cgi-bin/readyz is 200 when the JSON-RPC answers eth_blockNumber with 200
(listening, head fresh): a readiness probe. /cgi-bin/metrics is
Prometheus text: tempolang_head_block, tempolang_phase,
tempolang_bad_blocks_total, tempolang_import_lag_ms,
tempolang_seconds_since_last_block, tempolang_starts_total and more.

It runs as uid 10001 and writes only DATA_DIR and /tmp, so the root file
system can be read-only. The node JIT-compiles its crypto (executable
mappings), which a seccomp profile must allow. Mainnet (docs/scorecard.txt,
mainnet-hand): steady RSS about 6 GB, 6.6 GB at peak, plus the lazily mapped
block ring; 4 cores; a volume of 150 GB for the first start's download
(about 2 GB afterwards). AVX-512 IFMA is used when the CPU has it (batched
sender recovery), not required. Moderato's state is much larger
(scripts/node-follow/testnet.sh: 64 GB of RAM and 800 GB of disk).

## validator

`tempolang-node validator` (NET=moderato) runs
scripts/node-devnet/tl-validator-full.sh with the keys in KEYS_DIR
(/keys: signing.key, a plain 0x-hex ed25519 key; signing.share once a DKG
gave one; enode.key with DEVP2P=1), its vote journal under DATA_DIR (a
restart never votes twice in a view), consensus on CONSENSUS_PORT (8000)
and GENESIS_JSON (default: tempo dump-genesis --chain moderato). Joining
Moderato as a validator takes, in order:

1. a signing key: tempo consensus generate-signing-key, and its public key
   (tempo consensus show-verification-key);
2. addValidator on the Validator Config V2 precompile
   (0xcccccccc00000000000000000000000000000001), which only its owner can
   call: tempo consensus add-validator --validator-address <address>
   --consensus.public-key <public key> --ingress <public ip:port>
   --egress <ip> --fee-recipient <address> --signature <the key's
   create-add-validator-signature> --rpc-url https://rpc.moderato.tempo.xyz,
   sent from the owner's wallet;
3. the node started with no share: it follows as an observer, dials the
   epoch's validators at their ingress addresses, takes part in the next
   reshare as a player and votes from the epoch after it (docs/ARCHITECTURE.md,
   "Mixed devnet": a tl validator joining and leaving through reshares).

The validator's node input is built from the RPC from genesis
(drivers/validator_launcher.tl) and its state is in memory, which fits a
devnet but not Moderato's history yet: starting a validator from a
snapshot is the missing piece before step 3 on Moderato.
