#!/usr/bin/env python3
# Writes the T15 zone portal's deposit vectors (tests/node/pcvec/zp_t15_deposit.txt)
# to stdout: python3 tests/node/pcvec/zp_t15_deposit.py > tests/node/pcvec/zp_t15_deposit.txt
# The portal implementation at 0x5ad1.. is the code block execution installs
# at the T15 zone-runtime upgrade (src-tl/exec/zone_runtimes.tl ZR_PORTAL_T15,
# tempo v1.19.0 T15_ZONE_PORTAL_RUNTIME, 24,315 bytes). Its deposit() rejects
# a zero or TIP-1022 virtual refund recipient with InvalidBouncebackRecipient()
# (the virtual check asks the address registry 0xfdc0.. isVirtualAddress);
# any other recipient goes on and, with no token enabled in the portal's
# empty storage, reverts with TokenNotEnabled(). Each case calls deposit
# through a proxy that pins the revert data.
import os, re, sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.join(HERE, "..", "..", "..")
PORTAL = "5ad1000000000000000000000000000000000000"
AT = "00000000000000000000000000000000000000d0"

src = open(os.path.join(ROOT, "src-tl", "exec", "zone_runtimes.tl")).read()
CODE = re.search(r'var zr_h7: \[u8; (\d+)\] = "([0-9a-f]*)"', src).group(2)
assert len(CODE) == 2 * 24315, len(CODE) // 2

PRE = """fork {fork}
acct 0x20c0000000000000000000000000000000000000 0x0 0x0 0xef
acct 0xfeec000000000000000000000000000000000000 0x0 0x0 0xef
acct 0x403c000000000000000000000000000000000000 0x0 0x0 0xef
acct 0xfdc0000000000000000000000000000000000000 0x0 0x0 0xef
slot 0x20c0000000000000000000000000000000000000 0x2 0x506174685553440000000000000000000000000000000000000000000000000e
slot 0x20c0000000000000000000000000000000000000 0x3 0x506174685553440000000000000000000000000000000000000000000000000e
slot 0x20c0000000000000000000000000000000000000 0x4 0x5553440000000000000000000000000000000000000000000000000000000006
slot 0x20c0000000000000000000000000000000000000 0x7 0x10000000000000000000000000000000000000000
slot 0x20c0000000000000000000000000000000000000 0x8 0x3e7fffffffffffffc18
slot 0x20c0000000000000000000000000000000000000 0xd 0xffffffffffffffffffffffffffffffff
acct 0x00000000000000000000000000000000000000a0 0x0 0x0 -
slot 0x20c0000000000000000000000000000000000000 0x68c48441bdb7b64317a541daa2e106727a0e09ed148b8aa3bc66e2f083bc0553 0xde0b6b3a7640000
acct 0x{portal} 0x1 0x0 0x{code}
acct 0x{at} 0x1 0x0 0x{proxy}
env coinbase 0x00000000000000000000000000000000000000c0
env number 0x1
env timestamp 0x3e8
env gaslimit 0x1c9c380
env basefee 0x2540be400
env prevrandao 0x20000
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

# calldatacopy; CALL(gas, portal, 0, 0, size, 0, 0); store success,
# returndatasize, keccak(returndata) and its first word
PROXY = ("36600060003760006000366000600073" + PORTAL + "5a"
         "f16000553d6001553d600060003e3d60002060025560005160035500")


def word(h):
    return h.rjust(64, "0")


def deposit(refund):
    # deposit(address,uint128,uint256,(bytes32,uint8,bytes,bytes12,bytes16),address)
    # token pathUSD, amount 1e6, key 0, payload (X 1, parity 2, no
    # ciphertext, zero nonce and tag), refund recipient
    return ("03dd6f34" + word("20c0000000000000000000000000000000000000")
            + word("f4240") + word("0") + word("a0") + word(refund)
            + word("1") + word("2") + word("a0") + word("0") + word("0")
            + word("0"))


out = []


def case(name, refund, fork="T15"):
    out.append("case %s zoneportal deposit %s\n" % (fork, name))
    out.append(PRE.format(fork=fork, portal=PORTAL, code=CODE, at=AT,
                          proxy=PROXY, data=deposit(refund)))


case("virtual refund recipient", "58e21090fdfdfdfdfdfdfdfdfdfd000000000001")
case("virtual refund recipient, master 0", "00000000fdfdfdfdfdfdfdfdfdfdffffffffffff")
case("zero refund recipient", "0")
case("plain refund recipient", "a0")
case("near-virtual refund recipient", "58e21090fdfdfdfdfdfdfdfdfdfc000000000001")

sys.stdout.write("".join(out))
