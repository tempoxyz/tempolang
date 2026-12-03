# Writes tests/node/pcvec/precompile_input_gas.txt: calls into Tempo
# precompiles through a proxy contract with a long input (1,028 bytes, 33
# words) and call gas just below, at and above the input cost: 33 * 6 = 198
# gas before T11, 33 * 30 = 990 from T11. Below it the precompile halts out of
# gas before it reads the input; at it the input is paid and the call runs out
# right after (or reverts at once for an unknown selector); above it the call
# completes. A DELEGATECALL into a precompile reverts DelegateCallNotAllowed
# whatever its gas. The proxy stores success, returndatasize,
# keccak(returndata) and its first word (as in vc1_add).
# usage: python3 tests/node/pcvec/precompile_input_gas.py > tests/node/pcvec/precompile_input_gas.txt
TIP20='20c0000000000000000000000000000000000000'
NONCE='4e4f4e4345000000000000000000000000000000'
PROXY='0000000000000000000000000000000000001000'
def proxy(target, gas, op):
    # calldatacopy(0, 0, cds); op(gas, target, [0,] 0, cds, 0, 0); store the result
    value = '6000' if op == 'f1' else ''
    return ('366000600037' + '60006000366000' + value + '73' + target + '62%06x' % gas + op +
            '6000553d6001553d600060003e3d60002060025560005160035500')

PRESTATE=['acct 0x20c0000000000000000000000000000000000000 0x0 0x0 0xef',
    'acct 0xfeec000000000000000000000000000000000000 0x0 0x0 0xef',
    'acct 0x403c000000000000000000000000000000000000 0x0 0x0 0xef',
    'acct 0x4e4f4e4345000000000000000000000000000000 0x0 0x0 0xef',
    'slot 0x20c0000000000000000000000000000000000000 0x2 0x506174685553440000000000000000000000000000000000000000000000000e',
    'slot 0x20c0000000000000000000000000000000000000 0x3 0x506174685553440000000000000000000000000000000000000000000000000e',
    'slot 0x20c0000000000000000000000000000000000000 0x4 0x5553440000000000000000000000000000000000000000000000000000000006',
    'slot 0x20c0000000000000000000000000000000000000 0x7 0x10000000000000000000000000000000000000000',
    'slot 0x20c0000000000000000000000000000000000000 0x8 0x3e7fffffffffffffc18',
    'slot 0x20c0000000000000000000000000000000000000 0xd 0xffffffffffffffffffffffffffffffff',
    'acct 0x00000000000000000000000000000000000000a0 0x0 0x0 -',
    'slot 0x20c0000000000000000000000000000000000000 0x68c48441bdb7b64317a541daa2e106727a0e09ed148b8aa3bc66e2f083bc0553 0xde0b6b3a7640000']
ENV=['env coinbase 0x00000000000000000000000000000000000000c0', 'env number 0x1', 'env timestamp 0x3e8',
     'env gaslimit 0x1c9c380', 'env basefee 0x2540be400', 'env prevrandao 0x20000']

def word(n): return '%064x' % n
LEN=1028
def pad(h): return h + '00' * (LEN - len(h) // 2)
UNKNOWN=pad('deadbeef')
BALANCE_OF=pad('70a08231' + word(0xa0))                 # balanceOf(0xa0), trailing zeros
GET_NONCE=pad('89535803' + word(0xa0) + word(1))        # getNonce(0xa0, 1), trailing zeros
assert len(UNKNOWN) == len(BALANCE_OF) == len(GET_NONCE) == 2 * LEN

def case(fork, label, target, gas, op, data):
    out=['case %s precompile input gas %s' % (fork, label), 'fork %s' % fork] + PRESTATE
    out.append('acct 0x%s 0x1 0x0 0x%s' % (PROXY, proxy(target, gas, op)))
    out += ENV + ['tx type 0x0', 'tx from 0x00000000000000000000000000000000000000a0',
        'tx to 0x%s' % PROXY, 'tx nonce 0x0', 'tx value 0x0', 'tx data 0x%s' % data,
        'tx gas 0x989680', 'tx gasprice 0x2540be400', 'run']
    return out

out=[]
for fork, per_word in (('T10', 6), ('T11', 30), ('T15', 30)):
    cost = (LEN + 31) // 32 * per_word
    for name, target, data in (('tip20 unknown selector', TIP20, UNKNOWN),
                               ('tip20 balanceOf', TIP20, BALANCE_OF),
                               ('nonce getNonce', NONCE, GET_NONCE)):
        for gas in (cost - 1, cost, cost + 30000):
            out += case(fork, '%s call_gas %d' % (name, gas), target, gas, 'f1', data)
    for gas in (0, cost - 1):
        out += case(fork, 'tip20 balanceOf delegatecall call_gas %d' % gas, TIP20, gas, 'f4', BALANCE_OF)
    out += case(fork, 'nonce getNonce delegatecall call_gas %d' % (cost - 1), NONCE, cost - 1, 'f4', GET_NONCE)
print('\n'.join(out))
