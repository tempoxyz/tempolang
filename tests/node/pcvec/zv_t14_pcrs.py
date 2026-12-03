#!/usr/bin/env python3
# Writes the zone verifier's PCR-policy vectors (tests/node/pcvec/zv_t14_pcrs.txt)
# to stdout: python3 tests/node/pcvec/zv_t14_pcrs.py > tests/node/pcvec/zv_t14_pcrs.txt
# APPROVED_PCRS (pcrs.json) has a T13 and a T14 entry, and verify uses the
# newest entry whose fork is at or before the spec. The two proofs are AWS
# Nitro attestations from Moderato (chain 42431) zone 3 batches, each a
# verify call that returned true there: one from the T13 prover image (block
# 45746665, the last batch before T14) and one from the T14 image (block
# 47246664). Each case calls 0x5a56.. through a proxy at zone 3's portal on
# chain 42431 at the batch's block timestamp, so the attestation's chain,
# timestamp and user_data checks pass and only the PCR policy decides.
import json, os, sys

HERE = os.path.dirname(os.path.abspath(__file__))
ZV = "5a56000000000000000000000000000000000000"
PORTAL = "5ad0000000000000000000000000000000000003"
MODERATO = 42431

PRE = """fork {fork}
acct 0x20c0000000000000000000000000000000000000 0x0 0x0 0xef
acct 0xfeec000000000000000000000000000000000000 0x0 0x0 0xef
acct 0x403c000000000000000000000000000000000000 0x0 0x0 0xef
slot 0x20c0000000000000000000000000000000000000 0x2 0x506174685553440000000000000000000000000000000000000000000000000e
slot 0x20c0000000000000000000000000000000000000 0x3 0x506174685553440000000000000000000000000000000000000000000000000e
slot 0x20c0000000000000000000000000000000000000 0x4 0x5553440000000000000000000000000000000000000000000000000000000006
slot 0x20c0000000000000000000000000000000000000 0x7 0x10000000000000000000000000000000000000000
slot 0x20c0000000000000000000000000000000000000 0x8 0x3e7fffffffffffffc18
slot 0x20c0000000000000000000000000000000000000 0xd 0xffffffffffffffffffffffffffffffff
acct 0x00000000000000000000000000000000000000a0 0x0 0x0 -
slot 0x20c0000000000000000000000000000000000000 0x68c48441bdb7b64317a541daa2e106727a0e09ed148b8aa3bc66e2f083bc0553 0xde0b6b3a7640000
acct 0x{at} 0x1 0x0 0x{code}
env coinbase 0x00000000000000000000000000000000000000c0
env number 0x1
env timestamp {ts:#x}
env gaslimit 0x1c9c380
env basefee 0x2540be400
env prevrandao 0x20000
env chainid {chain:#x}
tx type 0x0
tx from 0x00000000000000000000000000000000000000a0
tx to 0x{at}
tx nonce 0x0
tx value 0x0
tx data 0x{data}
tx gas 0x989680
tx gasprice 0x2540be400
run
"""

# calldatacopy; CALL(gas, verifier, 0, 0, size, 0, 0); store success,
# returndatasize, keccak(returndata) and its first word
PROXY = ("36600060003760006000366000600073" + ZV + "5a"
         "f16000553d6001553d600060003e3d60002060025560005160035500")

# The two verify calls: {"ts": block timestamp, "data": calldata hex}.
CALLS = json.load(open(os.path.join(HERE, "zv_t14_pcrs.json")))

out = []


def case(name, img, fork, chain=MODERATO):
    c = CALLS[img]
    out.append("case %s zoneverifier %s\n" % (fork, name))
    out.append(PRE.format(fork=fork, at=PORTAL, code=PROXY, ts=c["ts"],
                          chain=chain, data=c["data"]))


case("T13-image attestation at T13", "T13", "T13")
case("T14-image attestation at T13", "T14", "T13")
case("T14-image attestation at T14", "T14", "T14")
case("T13-image attestation at T14", "T13", "T14")
case("T14-image attestation at T15", "T14", "T15")
case("T13-image attestation at T15", "T13", "T15")
case("T14-image attestation at T14 chain 1", "T14", "T14", chain=1)

sys.stdout.write("".join(out))
