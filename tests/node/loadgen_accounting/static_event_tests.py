#!/usr/bin/env python3
"""Static source checks + independent event-clock model ONLY. No TL/native/sockets."""
from pathlib import Path
import hashlib, importlib.util, json, random, re, unittest
O=Path(__file__).resolve().parent
R=O.parents[2]
SRC=(R/'src-tl/drivers/loadgen.tl').read_text()
from refill_layer import reverse_refill_layer
SRC=reverse_refill_layer(SRC)

def original_source(text):
    # Reconstruct c37 only through the pinned, exact-once reviewed layer.
    # Never replace the source with a complete baseline snapshot.
    raw=(O/'event_bins_layer.json').read_bytes()
    if hashlib.sha256(raw).hexdigest()!='b72fe5e0b3778fd5db6d1a6b95f020e1360373d8ebf658c8ec9b18e766a13697':
        raise ValueError('event-bin layer fixture SHA256 mismatch')
    layer=json.loads(raw)
    if set(layer)!={'version','old_source_sha256','new_source_sha256','pairs'} or layer['version']!=1:
        raise ValueError('event-bin layer schema mismatch')
    if hashlib.sha256(text.encode()).hexdigest()!=layer['new_source_sha256']:
        raise ValueError('event-bin candidate source SHA256 mismatch')
    for pair in reversed(layer['pairs']):
        if (set(pair)!={'name','old','new'} or not pair['old'] or not pair['new'] or
                pair['old']==pair['new'] or text.count(pair['new'])!=1):
            raise ValueError('event-bin exact-once mismatch')
        text=text.replace(pair['new'],pair['old'],1)
    if hashlib.sha256(text.encode()).hexdigest()!='c37fb9679a8aa22b7dfbb84cebcda047e23e84f6c2e3ce4b5213559ab6639419':
        raise ValueError('event-bin baseline changed')
    return text

OLD=original_source(SRC)
NS=1000000000

def function(text,name):
    start=text.index('fn '+name+'('); start=text.index('{',start); level=1; i=start+1
    while level:
        level+=(text[i]=='{')-(text[i]=='}'); i+=1
    return text[start+1:i-1]

class Bins:
    """Single-thread event accounting spec, not a simulation of socket return values."""
    def __init__(self):
        self.ns=0; self.sec=0; self.c=[0,0,0]; self.wait=0; self.wn=0
        self.total=[0,0,0]; self.rows=[]; self.events=[]; self.flush_advance=0
    def emit(self,partial=False):
        self.rows.append(dict(timestamp=1700000000+self.sec, sent=self.c[0],ok=self.c[1],err=self.c[2],
                              wait_ms=self.wait//self.wn//1000000 if self.wn else 0,partial=partial))
        self.c=[0,0,0]; self.wait=0; self.wn=0
        self.ns+=self.flush_advance; self.flush_advance=0
    def at(self,ns):
        assert ns>=self.ns
        self.ns=ns; return self
    def tick(self):
        observed=self.ns; target=observed//NS
        while self.sec<target:
            self.emit(); self.sec+=1
        return observed
    def event(self,sent=0,ok=0,err=0,wait=None):
        observed=self.tick()
        self.events.append((observed,[sent,ok,err],wait))
        for i,n in enumerate([sent,ok,err]):self.c[i]+=n;self.total[i]+=n
        if wait is not None:self.wait+=wait;self.wn+=1
    def finish(self):
        self.tick(); self.emit(True)
        return self.rows

class Static(unittest.TestCase):
    def test_explicit_layer_roundtrip(self):
        layer=json.loads((O/'event_bins_layer.json').read_text()); actual=SRC
        self.assertEqual(hashlib.sha256(actual.encode()).hexdigest(),layer['new_source_sha256'])
        for pair in reversed(layer['pairs']):
            self.assertEqual(actual.count(pair['new']),1,pair['name'])
            actual=actual.replace(pair['new'],pair['old'],1)
        self.assertEqual(actual,OLD)
        self.assertEqual(hashlib.sha256(actual.encode()).hexdigest(),'c37fb9679a8aa22b7dfbb84cebcda047e23e84f6c2e3ce4b5213559ab6639419')
    def test_write_accounting_blocks_unchanged(self):
        pat=r'^[ \t]*// write-accounting: begin\n.*?^[ \t]*// write-accounting: end\n'
        self.assertEqual(re.findall(pat,SRC,re.M|re.S),re.findall(pat,OLD,re.M|re.S))
        self.assertEqual(len(re.findall(pat,SRC,re.M|re.S)),7)
    def test_unrelated_functions_exact(self):
        for name in ('lg_pop','lg_lose','lg_now','lg_unix','lg_show','lg_read','lg_key','lg_count','lg_render','lg_next','lg_connect'):
            self.assertEqual(function(SRC,name),function(OLD,name),name)
    def test_all_mutations_in_a_ticked_event(self):
        write=function(SRC,'lg_write'); answer=function(SRC,'lg_answer'); fail=function(SRC,'lg_fail')
        self.assertIn('    lg_tick();\n    lg_ssent = lg_ssent +',write)
        self.assertTrue(answer.lstrip().startswith('lg_tick();'))
        self.assertTrue(fail.lstrip().startswith('lg_tick();'))
        for counter in ('ssent','sok','serr','swsum','swn'):
            # Only the known event updates and the line reset may assign these.
            expected=3 if counter=='serr' else 2
            self.assertEqual(len(re.findall(r'\blg_'+counter+r'\s*=',SRC)),expected,counter)
        take=function(SRC,'lg_take')
        self.assertIn('lg_answer(0, txs, w);\n        lg_show(b, he + cl);',take)
        self.assertIn('lg_answer(ok, er, w);\n    if er > 0',take)
        self.assertNotIn('lg_fail(',take)  # No second tick splitting the same answer.
        self.assertNotRegex(answer,r'\b(?:syscall6|lg_show|lg_line|flush)\s*\(')
    def test_capture_once_and_partial(self):
        tick=function(SRC,'lg_tick');main=function(SRC,'main')
        self.assertEqual(tick.count('lg_now()'),1)
        self.assertIn('while lg_bsec < sec',tick)
        self.assertIn('lg_line(lg_bu0 + lg_bsec, 0);',tick)
        self.assertIn('if lg_bsec != sec {\n        exit(3);',tick)
        self.assertIn('lg_line(lg_bu0 + lg_bsec, 1);',main)
        self.assertNotIn('lg_line(sec)',main)
        self.assertIn('lg_bt0 = t0;\n    lg_bu0 = u0;\n    lg_bsec = 0;',main)

class EventModel(unittest.TestCase):
    def assert_bins(self,b):
        rows=b.finish()
        self.assertEqual([r['timestamp'] for r in rows],list(range(1700000000,1700000000+len(rows))))
        self.assertEqual([r['partial'] for r in rows],[False]*(len(rows)-1)+[True])
        self.assertEqual([sum(r[k] for r in rows) for k in ('sent','ok','err')],b.total)
        # Independent grouping by recorded OBSERVATION timestamps, not by emitted labels.
        for sec,row in enumerate(rows):
            events=[e for e in b.events if e[0]//NS==sec]
            self.assertEqual([row[k] for k in ('sent','ok','err')],[sum(e[1][i] for e in events) for i in range(3)])
            waits=[e[2] for e in events if e[2] is not None]
            self.assertEqual(row['wait_ms'],sum(waits)//len(waits)//1000000 if waits else 0)
        return rows
    def test_injected_blocking_gap(self):
        b=Bins();b.at(NS//5).event(sent=3);b.at(3*NS+NS//5).event(ok=3,wait=3*NS)
        rows=self.assert_bins(b)
        self.assertEqual([r['sent'] for r in rows],[3,0,0,0])
        self.assertEqual([r['ok'] for r in rows],[0,0,0,3])
    def test_request_completes_after_boundary(self):
        b=Bins();b.at(900000000)  # write starts; NO completion counter yet
        b.at(2100000000).event(sent=4);b.at(2200000000).event(ok=4,wait=100000000)
        rows=self.assert_bins(b)
        self.assertEqual([r['sent'] for r in rows],[0,0,4])
    def test_read_answer_rollover_same_buffer(self):
        b=Bins();b.at(100000000).event(sent=6)
        b.at(999999999).event(ok=3,wait=2000000)
        b.at(1000000001).event(err=3,wait=8000000)
        rows=self.assert_bins(b)
        self.assertEqual([(r['ok'],r['err'],r['wait_ms']) for r in rows],[(3,0,2),(0,3,8)])
    def test_non200_waits_and_errors_indivisible(self):
        b=Bins();b.at(10).event(sent=3);b.at(NS).event(err=3,wait=1000000000)
        rows=self.assert_bins(b);self.assertEqual((rows[1]['err'],rows[1]['wait_ms']),(3,1000))
    def test_lost_fifo_with_blocked_first_diagnostic(self):
        b=Bins();b.at(1).event(sent=6);b.at(900000000).event(err=3)
        b.at(2200000000).event(err=3)
        rows=self.assert_bins(b);self.assertEqual([r['err'] for r in rows],[3,0,3])
    def test_exact_boundary_and_zero_duration_tail(self):
        b=Bins();b.at(NS).event(sent=1)
        rows=self.assert_bins(b);self.assertEqual([(r['sent'],r['partial']) for r in rows],[(0,False),(1,True)])
        b=Bins();b.at(NS).tick();rows=self.assert_bins(b)
        self.assertEqual(len(rows),2);self.assertEqual(rows[-1]['sent'],0)
    def test_final_subsecond_partial(self):
        b=Bins();b.at(10).event(sent=1);b.at(20).event(ok=1,wait=10)
        rows=self.assert_bins(b);self.assertEqual(len(rows),1);self.assertTrue(rows[0]['partial'])
    def test_flush_crosses_boundary_but_cannot_retime_observed_event(self):
        b=Bins();b.at(100000000).event(sent=1)
        b.at(1100000000);b.flush_advance=2100000000
        b.event(ok=1,wait=1000000000)  # emission blocks; event stays in observed interval 1
        b.tick();rows=self.assert_bins(b)
        self.assertEqual([r['ok'] for r in rows],[0,1,0,0])
    def test_repeated_idle_tick_no_duplicate(self):
        b=Bins();b.at(NS).tick();b.tick();b.tick()
        rows=self.assert_bins(b);self.assertEqual(len(rows),2)
    def test_many_traces(self):
        r=random.Random(20261119)
        for _ in range(100):
            b=Bins()
            for _ in range(100):
                b.at(b.ns+r.randrange(0,3*NS))
                kind=r.randrange(4)
                if kind==0:b.event(sent=r.randrange(1,10))
                elif kind==1:b.event(ok=r.randrange(1,10),wait=r.randrange(5*NS))
                elif kind==2:b.event(err=r.randrange(1,10),wait=r.randrange(5*NS))
                else:b.event(err=r.randrange(1,10))
            self.assert_bins(b)

class Parser(unittest.TestCase):
    def test_candidate_and_legacy_fixture_parser(self):
        from check import parse_output,sample_output
        from event_bins_check import parse_bins
        legacy=sample_output(); candidate=legacy.replace(b'wait_ms=0\n',b'wait_ms=0 partial=1\n',1)
        self.assertEqual(parse_output(legacy),parse_output(candidate))
        self.assertEqual(parse_bins(candidate)[0][0]['partial'],True)
        with self.assertRaises(ValueError):parse_bins(legacy)
    def test_reject_invalid_bins(self):
        from check import sample_output
        from event_bins_check import parse_bins
        good=sample_output().replace(b'wait_ms=0\n',b'wait_ms=0 partial=1\n',1)
        zero=b'B 0 sent=0 ok=0 err=0 wait_ms=0\n'
        self.assertEqual(len(parse_bins(zero+good)[0]),2)
        bad=[good.replace(b'B 1 ',b'B -1 '),
             good.replace(b'partial=1',b'partial=0'),
             good.replace(b'partial=1',b'partial=1 partial=1'),
             zero.replace(b'B 0 ',b'B 1 ')+good, # duplicate
             zero.replace(b'B 0 ',b'B 3 ')+good, # backwards
             zero+good.replace(b'B 1 ',b'B 2 '), # gap
             zero.replace(b'wait_ms=0',b'wait_ms=0 partial=1')+good,
             good.replace(b'sent=7',b'sent=8',1)]
        for raw in bad:
            with self.subTest(raw=raw),self.assertRaises(ValueError):parse_bins(raw)

if __name__=='__main__':
    result=unittest.TextTestRunner(verbosity=2).run(unittest.defaultTestLoader.loadTestsFromModule(__import__(__name__)))
    print(json.dumps(dict(scope='Static source + independent Python event-clock model ONLY; no compiler/native/network',
                         passed=result.wasSuccessful(),tests_run=result.testsRun,
                         source_sha256=hashlib.sha256((R/'src-tl/drivers/loadgen.tl').read_bytes()).hexdigest(),
                         event_layer_source_sha256=hashlib.sha256(SRC.encode()).hexdigest())))
    raise SystemExit(not result.wasSuccessful())
