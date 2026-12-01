#!/bin/bash
# tsetup.sh (box T): unpack tempolang 0e55682b4 and the bin0 bundles, then chain.sh (prep, data, import) and master2.sh
set -e
cd /home/ubuntu
mkdir -p tempolang tlbin res out
tar xzf /home/ubuntu/in0/tl-src-0e55682b4.tgz -C tempolang
cp in0/bin0/* tlbin/; chmod +x tlbin/tl-disk3 tlbin/tl-xe-d3
mkdir -p tools; cp in0/tools/* tools/; chmod +x tools/*.sh; cp tools/env.sh /home/ubuntu/env.sh
sha256sum tlbin/* > bins.sha
nohup sh tools/chain.sh > chain.out 2>&1 &
nohup sh tools/master2.sh > master.out 2>&1 &
echo started
