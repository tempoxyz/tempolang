#!/bin/bash
set -eu
D=/data; O=~/fio_lite; mkdir -p $O; F=$D/fio.dat
fio --name=fill --filename=$F --size=64G --rw=write --bs=1M --iodepth=32 --ioengine=io_uring --direct=1 --output-format=json --output=$O/fill.json >/dev/null
c="--filename=$F --size=64G --time_based --runtime=10 --ramp_time=2 --cpus_allowed_policy=split --group_reporting --output-format=json"
for r in 1 2 3; do
  sync; echo 3 | sudo tee /proc/sys/vm/drop_caches >/dev/null
  fio --name=rand4k_qd128_j16 $c --cpus_allowed=0-15 --rw=randread --bs=4k --ioengine=io_uring --direct=1 --iodepth=128 --numjobs=16 --randrepeat=0 --norandommap --output=$O/rand4k_qd128_j16.r$r.json >/dev/null
  fio --name=randw4k_qd32_j8 $c --cpus_allowed=0-7 --rw=randwrite --bs=4k --ioengine=io_uring --direct=1 --iodepth=32 --numjobs=8 --randrepeat=0 --norandommap --output=$O/randw4k_qd32_j8.r$r.json >/dev/null
  fio --name=seqw1m_qd32_j4 $c --cpus_allowed=0-7 --rw=write --bs=1M --ioengine=io_uring --direct=1 --iodepth=32 --numjobs=4 --offset_increment=16G --size=16G --output=$O/seqw1m_qd32_j4.r$r.json >/dev/null
  fio --name=rand128k_qd32_j8 $c --cpus_allowed=0-7 --rw=randread --bs=128k --ioengine=io_uring --direct=1 --iodepth=32 --numjobs=8 --randrepeat=0 --norandommap --output=$O/rand128k_qd32_j8.r$r.json >/dev/null
done
rm -f $F
python3 ~/eng/fio_summary.py $O
