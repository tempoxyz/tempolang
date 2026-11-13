#!/usr/bin/env bash
# Packs tests/spf/fixtures/ (written by oracle/spf) into tests/spf/fixtures.tar.xz, the
# committed form: one deterministic archive instead of ~700 small files.
#   tests/spf/pack-fixtures.sh
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
cd "$root/tests/spf"
LC_ALL=C tar --sort=name --mtime=@0 --owner=0 --group=0 --numeric-owner --format=gnu -cf - fixtures | xz -9e -T1 > fixtures.tar.xz
echo "packed $(ls fixtures | wc -l) files into tests/spf/fixtures.tar.xz"
