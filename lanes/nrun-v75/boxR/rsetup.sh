#!/bin/bash
# rsetup.sh (box R or R2): unpack tempolang 0e55682b4, then rprep.sh (R: prep, data, base, build-rrp) or r2prep.sh (R2)
set -e
cd /home/ubuntu
mkdir -p tempolang in
tar xzf /home/ubuntu/in0/tl-src-0e55682b4.tgz -C tempolang
mkdir -p tools; cp in0/tools/* tools/; chmod +x tools/*.sh
nohup bash tools/${1:-rprep.sh} > rprep.out 2>&1 &
echo started
