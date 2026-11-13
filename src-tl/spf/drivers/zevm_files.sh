#!/usr/bin/env bash
# zevm lane test build list: tl-exec (with zevm_iface.tl in place of tempo_iface_stub.tl,
# no json/statetest/root), out.tl, the zevm files, then the args. ZTX=stub uses the canned ztx.
set -euo pipefail
tests/evm/files.sh | grep -v -e 'lib/json.tl' -e 'exec/statetest.tl' -e 'exec/root.tl' \
  | sed 's#^src-tl/exec/tempo_iface_stub.tl$#src-tl/spf/zevm_iface.tl#'
echo src-tl/crypto/webauthn.tl
echo src-tl/spf/out.tl
if [ "${ZTX:-}" = stub ]; then echo src-tl/spf/drivers/zevm_ztx_stub.tl; else echo src-tl/spf/ztx.tl; fi
echo src-tl/spf/zsystem.tl
echo src-tl/spf/zhandler.tl
echo src-tl/spf/zevm.tl
for f in "$@"; do echo "$f"; done
