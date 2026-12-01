#!/bin/bash
cd ~/repos/tempoxyz/tempolang
[ "$(git rev-parse HEAD)" = "$(cat ~/g6_head)" ] || { echo HEAD_MOVED > ~/g6_done; exit 1; }
sh scripts/bootstrap.sh --update > ~/g6_bootup.out 2>&1; echo rc=$? >> ~/g6_bootup.out
git status --short > ~/g6_bootup.status
