import sys
kv = {}
for w in open(sys.argv[1]).read().split():
    if '=' in w:
        k, v = w.split('=', 1); kv[k] = v
h = int(kv['x3_hot'])
b = [int(kv.get('bwm%d' % i, 0)) for i in range(16)]
print('%s hot=%d emit_ns=%s rcpt_ns=%s | per hot tx: writes(put incl r3)=%.1f r3=%.1f (n=%d) writes_ex_r3=%.1f sx_reset=%.1f final_r3=%.1f jmark=%.1f emit_nonrcpt=%.1f' % (
    sys.argv[2], h, kv['x3_emit_ns'], kv['x3_rcpt_ns'], b[2] / h, b[0] / h, b[1], (b[2] - b[0]) / h, b[9] / h, b[10] / h, b[11] / h, b[13] / h))
