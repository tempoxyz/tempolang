# The 75 GiB two-box Rust replay

How a 75 GiB (bloat75gf) tempolang row is replayed by Rust tempo 1.19.0 block by block. The load runs on one box. A second box regenerates the same dataset, imports it into stock Rust, builds rr_patch natively, marks the base with `check-base --root` and replays every chain with `RR_INCR=1`. The script is [rr75_twobox.sh](rr75_twobox.sh). For the patch, see [rr_patch/README.md](rr_patch/README.md). For the replay, see [rust_replay.sh](rust_replay.sh).

This was measured on Dec 2 2026 for the TL_X3_HKR A/B at main 93d657fd5: six chains, each all_ok.

## Why two boxes

A box lives at most 2 h. Rust's import of the bloat75gf dump alone takes 80 min, and six replays in parallel take about 17 min. The loads, the disk3 import and the dataset take about 30 min on the load box. All of it doesn't fit one box, so the load box (L) and the replay box (R) start together.

R's lifetime is the risk: data + import + build + check takes about 90 min. When R can't also finish the replays in time, stream its base to a third box (V) and replay there. The stream takes 198 s for 184 GB.

| step | box | time (m4-metal-large, FRA) |
|---|---|---|
| `stage100.sh prep` with prebuilt binaries (BIN_FROM) | both | 20 s |
| bloat75gf generated (`SIZE_MIB=76800`) | both | 43 s, dump sha256 `188029a5…` on both |
| disk3 import, then six 30 s cold loads | L | 9.5 min + 6 × 2 min |
| stock Rust 1.19.0 import of the dump | R | 80 min (184 GB) |
| `build-rrp`, native | R or V | 4.3 min with rustup's cargo |
| `check-base --root` | R or V | under 1 min |
| base R → V, TCP tar stream | | 198 s |
| chains L → R → V (4.7 GB for six) | | 7 s over TCP; 8 min with copy_files |
| six replays at once, `RR_INCR=1` | R or V | 968-1,030 s each |

## The steps

Run everything from a tempolang checkout's root, as the box's sudo user. Copy the checkout over as a tarball of a shallow clone, since a git bundle of the full history fails to unpack. Copy prebuilt `tempo-xtask`, `txgen-tempo` and `bench` to `~/binfrom`. Pass `BIN_FROM=~/binfrom` to `data` to skip their cargo builds. Don't prebuild tempo-1.19.0-rrp elsewhere: see build-rrp below.

### Load box (L)

```
BIN_FROM=$HOME/binfrom bash scripts/verify/rr75_twobox.sh data          # stage100.sh prep + data, SIZE_MIB=76800 BLOAT_BALANCE=16777215
bash scripts/verify/rr75_twobox.sh setup-load                           # xe_box.sh setup, only after data
STATE_FILES=xe XE_COLD=disk3 bash scripts/engine/xe_box.sh pack /data/storage/bundle/B
sudo -E env TL_FRONT_DISK3=/data/storage/bundle/B GROUP=imp-d3 AXES=import sh scripts/storage/stage100.sh import tempolang@disk3
sudo -E bash scripts/engine/xe_box.sh gate
sudo -E bash scripts/engine/xe_box.sh d3run TAG /data/storage/bundle/B DS=bloat75gf TPS=150000 CPUS=0-7 MEM_CAP=24G COLD=1 DURATION=30 VERIFY=0 TL_XE_SRC=1 [knob=...]
bash scripts/verify/rr75_twobox.sh pack-chains $HOME/chains TAG1 TAG2 ...
```

- `xe_box.sh setup` alone runs `stage100.sh data` with `SIZE_MIB=1024`. On a fresh box it would make a 1 GiB bloat75gf. `data` must come first; setup then finds the 75 GiB dump's `counts` and keeps it.
- `VERIFY=0` keeps the replay off the load box. The block store (`TAG.store`, about 870 MB a chain at 100k tx/s for 30 s) and the node log are what the replay needs.
- `pack-chains` copies those into DIR with the run's `node-devnet/genesis.json`, the dataset's `genesis.json`, `counts` and `dump.sha256`, and a `SHA256SUMS`.

### Replay box (R)

```
bash scripts/verify/rr75_twobox.sh xfs                                  # optional, fresh box only: RAID0 XFS with reflink=1 at /data
BIN_FROM=$HOME/binfrom bash scripts/verify/rr75_twobox.sh data          # the same dataset; compare $SD/bloat75gf/dump.sha256 with L's
bash scripts/verify/rr75_twobox.sh base &                               # sudo -E bash scripts/verify/rust_replay.sh base: stock 1.19.0, 80 min
bash scripts/verify/rr75_twobox.sh build-rrp                            # in parallel with base
bash scripts/verify/rr75_twobox.sh check-base                           # after both
```

- **The dataset:** the dump's sha256 must equal the load box's. bloat75gf at `SIZE_MIB=76800 BLOAT_BALANCE=16777215` is `188029a52aa0af38b651a0685916af6ea13c1074b9770100ffcd819f4867db65`, 80,914,828,584 bytes and 1,264,291,332 slots.
- **The base:** `base` is stock: under `RR_INCR=1`, `rust_replay.sh` makes bases with `RR_STOCK` (`$SD/bin/tempo-reth`, the release) anyway. It lands in `$SD/dd/rr-1cd1dc372c0e31db-bloat75gf`, named by the release binary's sha256. Its `.dump.log` holds the import's root (`0x7c6b173d…` for bloat75gf).
- **build-rrp must be native.** `rust_replay.sh build-rrp` patches the reth checkout under `$SD/cargo-rrp` and then builds offline. A cargo wrapper that builds on another machine doesn't see that patched checkout and produces a **stock** binary, labelled rr_patch.
  - Its replays rebuild the whole trie at block 1 (MerkleExecute, about 35 min a chain) instead of starting from the base's tables.
  - The script installs rustup's own cargo, builds into `~/rrp` and refuses a binary without the patch's variable. It then installs the binary into `$SD/bin`. The check:

    ```
    strings $SD/bin/tempo-1.19.0-rrp | grep -c TEMPO_RR_INCREMENTAL   # 6 when patched, 0 when not
    ```
- **check-base:** `check-base` runs `sudo -E env RR_INCR=1 RETH=$SD/bin/tempo-1.19.0-rrp bash scripts/verify/rust_replay.sh check-base --root $SD/results/checkbase-root`.
  - It expects the stored-trie root equal to the import's `root_ok=1`, and `sample 256 leaves, 0 bad`.
  - It writes `.rr_trie_root`, which makes replays say `base_trie_ok "root"`.

### Moving the base and the chains

These boxes' firewall drops inbound TCP. `recv` opens its port to the sender's address with iptables.

```
# on V (receiver), then on R (sender)
bash scripts/verify/rr75_twobox.sh recv 9110 /data/storage/dd R_IP
bash scripts/verify/rr75_twobox.sh send V_IP 9110 /data/storage/dd rr-1cd1dc372c0e31db-bloat75gf rr-1cd1dc372c0e31db-bloat75gf.dump.log rr-1cd1dc372c0e31db-bloat75gf.init.log
# chains, L to the replay box
bash scripts/verify/rr75_twobox.sh recv 9107 $HOME L_IP
bash scripts/verify/rr75_twobox.sh send REPLAY_IP 9107 $HOME chains
```

- Each end prints the stream's sha256 (`~/recv-PORT.sha256`, `~/send-PORT.sha256`), and they must be equal. Measured: 184 GB in 198 s, 0.9 GB/s.
- Send the base's `.dump.log`: `check-base --root` reads the import's root from it.
- On a box that received the base, rerun `build-rrp` and `check-base` there.
- On XFS with reflinks, each replay's copy of the base (`cp --reflink=auto`) is instant. On ext4 (stage100.sh prep's default), each of six parallel replays copies 184 GB.

### The replays

```
bash scripts/verify/rr75_twobox.sh stage-chains $HOME/chains            # SHA256SUMS checked; stores and node logs into $SD/results, genesis into $SD/bloat75gf/node-devnet
bash scripts/verify/rr75_twobox.sh replay TAG1 TAG2 ...                 # all at once
```

For each TAG, `replay` reads the node log's last `F` line for N and its hash, then runs:

```
sudo -E env VERIFY_RETH=/data/storage/bin/tempo-1.19.0-rrp RR_INCR=1 bash scripts/engine/xe_box.sh rverify TAG N HASH
```

- `rverify` runs `rust_replay.sh run $SD/results/TAG.store $SD/bloat75gf/node-devnet/genesis.json $SD/results/TAG.rust` with `RETH` the patched binary and `RR_BLOCKS=N`.
- The import runs under `TEMPO_RR_INCREMENTAL=1`. rverify writes `rust_import_ok`, `rust_blocks`, `rust_first_bad` and `rust_field` to `TAG.jsonl`.
- A pass looks like this:
  - `xe_box: verify TAG: Rust (1.19.0 sha 697ea978… + rr_patch 1a29b37a9babbef6) replayed blocks 1..N … all_ok`;
  - `result.json` has `all_ok true`, `accepted` = `blocks` = N and `base_trie_ok "root"`;
  - its `chain_tip_hash` equals the run's finalized hash.
- Afterwards `xe_box.sh show TAG` prints `tps=N` and `rust_import_ok=1`.
