#!/usr/bin/env python3
"""Static text and counter-algebra checks ONLY; does not compile/execute TL.
No sockets or load generator native execution. The Python model is a specification,
not evidence that the TL compiler/backend implements the changes correctly.
"""
import hashlib,json,pathlib,re,unittest
ROOT=pathlib.Path(__file__).resolve().parents[3]
SOURCE=ROOT/'src-tl/drivers/loadgen.tl'
BASE_SHA='6733e5eb32acc2b0293f44925411f418b051be62945ff923aa814c9a4b9208d8'
MAX=18446744073709551615
KEYS=['wr_bytes','wr_calls','wr_reqs','wr_txs','wr_retry0','wr_retryp','wr_pbytes','wr_rreqs','wr_rtxs','wr_preqs','wr_ptxs','wr_sat']
TEXT=SOURCE.read_text()
from refill_layer import reverse_refill_layer
TEXT=reverse_refill_layer(TEXT)
BLOCK=re.compile(r'^[ \t]*// write-accounting: begin\n.*?^[ \t]*// write-accounting: end\n',re.M|re.S)
ADDED=BLOCK.findall(TEXT)
EVENT_BINS_LAYER_SHA256 = 'b72fe5e0b3778fd5db6d1a6b95f020e1360373d8ebf658c8ec9b18e766a13697'

def reverse_event_bins_layer(text):
    fixture = pathlib.Path(__file__).with_name('event_bins_layer.json').read_bytes()
    if hashlib.sha256(fixture).hexdigest() != EVENT_BINS_LAYER_SHA256:
        raise ValueError('event-bin layer fixture SHA256 mismatch')
    layer = json.loads(fixture)
    if set(layer) != {'version','old_source_sha256','new_source_sha256','pairs'} or layer['version'] != 1:
        raise ValueError('event-bin layer schema mismatch')
    if hashlib.sha256(text.encode()).hexdigest() != layer['new_source_sha256']:
        raise ValueError('event-bin candidate source SHA256 mismatch')
    for pair in reversed(layer['pairs']):
        if (set(pair) != {'name','old','new'} or not pair['old'] or not pair['new'] or
                pair['old'] == pair['new'] or text.count(pair['new']) != 1):
            raise ValueError('event-bin exact-once mismatch')
        text = text.replace(pair['new'], pair['old'], 1)
    if hashlib.sha256(text.encode()).hexdigest() != 'c37fb9679a8aa22b7dfbb84cebcda047e23e84f6c2e3ce4b5213559ab6639419':
        raise ValueError('event-bin baseline changed')
    return text

ORIGINAL=BLOCK.sub('',reverse_event_bins_layer(TEXT))
# Normalize ONLY the separately tested MSG_NOSIGNAL fix to retain the
# historical byte-exact accounting-only baseline check.
SOCKET_SEND = ('        // sendto(MSG_NOSIGNAL): a closed peer must reach lg_lose, not SIGPIPE.\n'
               '        let r = syscall6(44, lg_fd[c] - 1, p + k, n - k, 16384, 0, 0);')
LEGACY_WRITE = '        let r = syscall6(1, lg_fd[c] - 1, p + k, n - k, 0, 0, 0);'
ORIGINAL=ORIGINAL.replace(SOCKET_SEND,LEGACY_WRITE)

# Permit only the separately reviewed bounded renderer. These four exact
# pairs are applied AFTER the historical accounting/socket normalizations.
# No complete snapshot replacement: unrelated source bytes remain visible to
# BASE_SHA, and accounting/socket assertions below still inspect raw TEXT.
RENDERER_LAYER_SHA256 = 'c320c726ec1b93eda27ad8c9acbcc0769f7fce02544b5fc4c8ecb1076c3a6d6e'

def reverse_renderer_layer(original):
    fixture = pathlib.Path(__file__).with_name('renderer_layer.json').read_bytes()
    if hashlib.sha256(fixture).hexdigest() != RENDERER_LAYER_SHA256:
        raise ValueError('renderer layer fixture SHA256 mismatch')
    layer = json.loads(fixture)
    if (set(layer) != {'version', 'pairs'} or layer['version'] != 1 or
            [p['name'] for p in layer['pairs']] !=
            ['header', 'globals', 'renderer', 'write_selection']):
        raise ValueError('renderer layer fixture schema mismatch')
    if not re.search(r'\bfn\s+lg_next\s*\(', original):
        return original  # The unchanged historical BASE_SHA still gates this path.
    pairs = layer['pairs']
    for pair in pairs:
        if (set(pair) != {'name', 'old', 'new'} or
                not pair['old'] or not pair['new'] or pair['old'] == pair['new'] or
                original.count(pair['new']) != 1):
            raise ValueError('renderer layer exact-once mismatch: ' + pair['name'])
    for pair in pairs:
        original = original.replace(pair['new'], pair['old'], 1)
    return original

ORIGINAL=reverse_renderer_layer(ORIGINAL)

def body(name):
    start=TEXT.index('fn '+name+'(');start=TEXT.index('{',start);level=1;i=start+1
    while level:
        level+=(TEXT[i]=='{')-(TEXT[i]=='}');i+=1
    return TEXT[start+1:i-1]

class Model:
    """Explicit branch inputs; NOT deterministic TCP/write-return simulation."""
    def __init__(self):self.c=[0]*11;self.sat=0
    def add(self,i,n):
        assert 0<=n<=MAX
        if not 0<=i<11:self.sat=1;return
        if n>MAX-self.c[i]:self.c[i]=MAX;self.sat=1
        else:self.c[i]+=n
    def request(self,n,txs,returns):
        assert 0<n<=MAX and 0<=txs<=MAX
        k=0;retried=False;partial=False
        for r in returns:
            assert k<n,'input continues after request completed'
            if r is None or r==0:
                retried=True
                if k==0:self.add(4,1)
                else:self.add(5,1);self.add(6,k);partial=True
                k=0
            else:
                assert 0<r<=n-k
                self.add(0,r);self.add(1,1);k+=r
        if n>0 and k==n:
            self.add(2,1);self.add(3,txs)
            if retried:self.add(7,1);self.add(8,txs)
            if partial:self.add(9,1);self.add(10,txs)
        return k==n
    def row(self):return dict(zip(KEYS,self.c+[self.sat]))

class Static(unittest.TestCase):
    def test_source_purity(self):
        self.assertEqual(TEXT.count(SOCKET_SEND),1)
        self.assertEqual(len(ADDED),7)
        self.assertEqual(hashlib.sha256(ORIGINAL.encode()).hexdigest(),BASE_SHA)
    def test_final_T_only_append(self):
        self.assertEqual(TEXT.count('    lg_wreport();'),1)
        self.assertIn('    lg_wreport();',body('main'))
        self.assertNotIn('lg_wreport',body('lg_line'))
        self.assertEqual(ADDED[-1].splitlines()[1],'    lg_wreport();')
    def test_no_new_syscalls_timers_or_delays(self):
        for block in ADDED:
            self.assertNotRegex(block,r'\b(?:syscall6|lg_now|lg_unix|sleep|nanosleep)\s*\(')
    def test_no_new_legacy_write_locals(self):
        self.assertEqual(re.findall(r'\blet (\w+)\s*=',body('lg_write')),['lost','p','n','k','r'])
    def test_bounded_saturating_helper(self):
        helper=body('lg_wadd')
        self.assertIn('if i >= LG_WCN',helper)
        self.assertIn('n > 0xffffffffffffffff - v',helper)
        self.assertIn('lg_wc[i] = 0xffffffffffffffff;',helper)
        self.assertIn('var lg_wc: [u64; 11];',TEXT)
        self.assertIn('const LG_WCN = 11;',TEXT)
    def test_key_storage_and_report_offsets(self):
        value=re.search(r'var lg_wkeys: \[u8; (\d+)\] = "([^"\n]*)";',TEXT)
        self.assertIsNotNone(value);literal=value[2].replace('\\0','\0')
        self.assertLessEqual(len(literal),int(value[1]));self.assertEqual(literal,''.join(x+'\0' for x in KEYS))
        report=body('lg_wreport');off=0
        for i,key in enumerate(KEYS):
            self.assertLessEqual(len(key),16)
            self.assertIn(f'lg_kv(k + {off}, '+(f'lg_wc[{i}]' if i<11 else 'lg_wsat')+');',report)
            off+=len(key)+1
    def test_positive_and_complete_guards(self):
        write=body('lg_write')
        self.assertIn('lg_wretry = 0;\n    lg_wpartial = 0;',write)
        self.assertIn('if n > 0 && k == n',write)
        pos=write.index('lg_wadd(0, r);');self.assertLess(write.index('} else {',write.index('lost = lost + lg_lose(c)')),pos)
        self.assertLess(pos,write.index('k = k + r;'))
        completed=write[write.index('if n > 0 && k == n'):]
        for i in (2,3,7,8,9,10):self.assertIn(f'lg_wadd({i},',completed)
    def test_zero_partial_reset_guards(self):
        write=body('lg_write');retry=write[write.index('if lg_bad(r) || r == 0'):write.index('lost = lost + lg_lose(c);')]
        self.assertIn('if k == 0 {\n                lg_wadd(4, 1);',retry)
        self.assertIn('lg_wadd(5, 1);\n                lg_wadd(6, k);\n                lg_wpartial = 1;',retry)
    def test_benchmark_instrumentation_anchors_unchanged(self):
        self.assertEqual(TEXT.count('    let t0 = lg_now();'),1)
        self.assertEqual(TEXT.count('            while lg_q[c] < depth && next < nb fuel LG_QD {'),1)

class Algebra(unittest.TestCase):
    def test_normal(self):
        x=Model();self.assertTrue(x.request(8,3,[8]));self.assertEqual(x.c,[8,1,1,3,0,0,0,0,0,0,0])
    def test_positive_short_writes_are_not_retries(self):
        x=Model();x.request(8,3,[3,5]);self.assertEqual(x.c,[8,2,1,3,0,0,0,0,0,0,0])
    def test_zero_byte_failed_attempts_do_not_inflate(self):
        x=Model();x.request(8,3,[0,None,8]);self.assertEqual(x.c,[8,1,1,3,2,0,0,1,3,0,0])
    def test_partial_failure_then_full_resend(self):
        x=Model();x.request(8,3,[3,None,8]);self.assertEqual(x.c,[11,2,1,3,0,1,3,1,3,1,3])
    def test_multiple_partial_and_zero_resets(self):
        x=Model();x.request(8,3,[2,None,0,5,None,8]);self.assertEqual(x.c,[15,3,1,3,1,2,7,1,3,1,3])
    def test_incomplete_prefix_is_not_a_completed_request(self):
        x=Model();self.assertFalse(x.request(8,3,[3]));self.assertEqual(x.c,[3,1,0,0,0,0,0,0,0,0,0])
    def test_flags_reset_between_requests(self):
        x=Model();x.request(8,3,[3,None,8]);x.request(8,2,[8]);self.assertEqual(x.c,[19,3,2,5,0,1,3,1,3,1,3])
    def test_app_byte_decomposition_for_completed_requests(self):
        x=Model();x.request(8,3,[2,None,8]);x.request(10,2,[0,10]);self.assertEqual(x.c[0],8+10+x.c[6]);self.assertEqual(x.c[2:4],[2,5])
    def test_exact_u64_max_then_saturate(self):
        x=Model();x.add(0,MAX-1);x.add(0,1);self.assertEqual((x.c[0],x.sat),(MAX,0));x.add(0,1);self.assertEqual((x.c[0],x.sat),(MAX,1));x.add(0,3);self.assertEqual(x.c[0],MAX)
    def test_every_counter_saturates_and_flag_persists(self):
        for i in range(11):
            x=Model();x.add(i,MAX);x.add(i,1);x.add(i,0);self.assertEqual((x.c[i],x.sat),(MAX,1))
    def test_bad_counter_index_does_not_access_array(self):
        for i in (11,MAX):
            x=Model();x.add(i,1);self.assertEqual(x.c,[0]*11);self.assertEqual(x.sat,1)

if __name__=='__main__':
    suite=unittest.defaultTestLoader.loadTestsFromModule(__import__(__name__))
    result=unittest.TextTestRunner(verbosity=1).run(suite)
    print(json.dumps({'scope':'Static source text + independent counter algebra ONLY; no TL compile/native/socket execution','tests_run':result.testsRun,'passed':result.wasSuccessful(),'driver_sha256':hashlib.sha256(SOURCE.read_bytes()).hexdigest(),'stripped_driver_sha256':hashlib.sha256(ORIGINAL.encode()).hexdigest()}))
    raise SystemExit(not result.wasSuccessful())
