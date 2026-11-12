# Tempo hardware (target for tempolang codegen)

Inventory taken 2026-11-12 from node-exporter (VictoriaMetrics vm-internal) and kubectl on dev-eu. CPU models
are inferred from motherboards, since node_cpu_info isn't exported: confirm with lscpu before tuning.

## What it adds up to

- **CPU: almost all AMD Zen 4 / Zen 5.** EPYC 4004 on AM5 (MSI S3661, ASRock Rack B650D4U3: 12 to 32 threads),
  EPYC 8004 Siena (S8056 boards: 32 to 192 threads), EPYC 9004 (Supermicro H13SST, Dell R6615: 48 threads).
  So the target has AVX-512, VAES, VPCLMULQDQ, ADX and SHA-NI. A few old Intel nodes (Xeon D X11SDV, Xeon E
  E3C246) are control-plane or infra machines; they aren't codegen targets.
- **NICs: 2 x 25 GbE on nearly every bare-metal node** (Broadcom on the ASRock boards), with some 10 GbE.
  The Latitude nodes have 50G bonds.
- **Storage: 2 to 6 local NVMe drives per node**, on Talos Linux with kernel 6.18 (io_uring available;
  zempo needs its seccomp profile for it).
- **Memory: 32 GB to 1 TB.** Validator-class bare metal is 128 to 256 GB.
- **AWS: m6i.xlarge Talos workers** (Intel Ice Lake) in prd-nae across us-east-1, us-east-2 and us-west-2.
  Validators run in prd-nae, so codegen has to stay correct and fast on Ice Lake too, not only on Zen.

## Sites and providers

| Site | Provider | Clusters | Notes |
|---|---|---|---|
| LIM1/LIM3 (Limburg, DE) | OVH | dev-eu | 21 bare-metal nodes; shure and bam have 192 threads, brummer/martin/ventil 64 to 128 with 512 to 768 GB |
| VIN1 (Vint Hill, VA) | OVH | prd-public-na, prd-nae | control plane akai, moog, novation |
| BHS8, YYZ01 | OVH | proposed etcd sites | |
| Ashburn, VA | Latitude | prd-nae (alesis, coles), mgmt-na (cp-taylor, ibanez), prd-public-na (eastman) | the Latitude to OVH path failed twice in two weeks (Nov) |
| Ashburn, VA | DataPacket | prd-public-na (mapex), unassigned new node | 16 cores, 192 GB, 2 x 25G, 2 x 3.84 TB |
| Hivelocity | Hivelocity | prd-public-na (guild) | Threadripper class, 1 TB |
| us-east-1/2, us-west-2, eu-central-1 | AWS | prd-nae, stg-na, dev-eu workers | m6i.xlarge, c6id.xlarge |

Between sites: KubeSpan (WireGuard, UDP 51820). RTT is about 2 to 5 ms from VIN1 to us-east-1 and 10 to 20 ms
to BHS8/YYZ01 (estimated, not measured). zempo's DST runs on dev-dst and dev-dst-2 (Rift).

## Per-cluster nodes (threads / memory)

- **prd (prd-nae + centaur):** 20 bare-metal nodes with 32 threads and 134 to 540 GB (MSI S3661, ASRock
  B650D4U3, S8056), alesis/coles (48t, 405 GB, H13SST, Latitude), rosco/kovax (16t, 65 GB, H13SRD), and 9 x
  m6i.xlarge.
- **prd-public-na:** 15 nodes: synclavier, sela, yamaha, sequential, jaspers, oberheim (32t); elektron, modal
  (48t, 540 GB); eastman, guild, suhr (48t, 270 to 405 GB); mapex (32t, 200 GB); akai, novation, moog
  (control plane).
- **stg-na:** 16 bare-metal nodes (12 to 32t, 33 to 270 GB) and 3 x m6i.xlarge.
- **dev-eu:** listed above, plus 9 AWS workers in eu-central-1.
