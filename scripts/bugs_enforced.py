#!/usr/bin/env python3
# docs/BUGS.md's "What the compiler enforces, by class": every class of past
# bug, the rules that reject its real (not planted) bugs at compile time, one
# such bug and its bugrev case, and the counts, from tests/bugrev/*.rev
# (class=, and the rule: expect=, spec=, gen0= or ct=) and a light-gate
# run's (or tests/bugrev/run.sh's) PASS/FAIL lines. A case is planted when
# docs/BUGS.md names it only under a "Planted" heading.
#
#   python3 scripts/bugs_enforced.py LINES COMMIT RUN   prints the section
import collections, json, os, re, subprocess, sys
root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
lines, commit, runid = sys.argv[1], sys.argv[2], sys.argv[3]
sh = r"""for f in tests/bugrev/*.rev; do n=$(basename "$f" .rev); ( class= fix= file= expect= test= run= spec= gen0= ct= diag=; . "./$f" 2>/dev/null
 if [ -n "$expect" ]; then m=compile; r="error $expect"; elif [ -n "$spec" ]; then m=compile; r="tlc check: $diag"; elif [ -n "$gen0" ]; then m=compile; r="gen0: $diag"
 elif [ -n "$ct" ]; then m=compile; r="ctx86/cttaint:$diag"; elif [ -n "$test" ]; then m=test; r=test; elif [ -n "$run" ]; then m=run; r=run; else m=?; r=?; fi
 printf '%s	%s	%s	%s	%s	%s
' "$n" "$class" "$m" "$r" "$file$spec$gen0" "$fix" ); done"""
out = subprocess.run(['sh', '-c', sh], cwd=root, capture_output=True, text=True).stdout
doc = open(os.path.join(root, 'docs/BUGS.md')).read()
sec = None; where = collections.defaultdict(set)
for line in doc.split('\n'):
    if line.startswith('## '): sec = line[3:].strip()
    if sec and (sec.startswith('What the compiler enforces') or sec.startswith('Bugs the compiler caught')): continue
    for m in re.findall(r'bugrev/([a-z0-9_]+)', line): where[m].add(sec)
ci = {}
for l in open(lines):
    m = re.search(r'(PASS|FAIL) bugrev/([a-z0-9_]+)\s*(.*)', l.strip())
    if m: ci[m.group(2)] = (m.group(1), m.group(3))
rows = []
for l in out.splitlines():
    n, cl, mode, rule, f, fix = l.split('\t')
    s = where.get(n, set())
    rows.append(dict(n=n, cl=cl, mode=mode, rule=rule, file=f, fix=fix, planted=bool(s) and all(x.startswith('Planted') for x in s), ci=ci.get(n, ('NONE', ''))))
B=chr(96)
ER={'43':'an undeclared name: test-only state is not linked into node builds','61':'run-phase allocation: no mmap, brk or arena growth reachable from the block path (@run)','61x':'x','65':'checked by default: every trap site (bounds, overflow, loop fuel, recursion) proven unreachable','80':'exhaustive match: a match on an enum handles every variant','89':'a folded fork variant cannot be compared','90':'@effect capability used outside its grants','111':'a unit used as another (sealed nonce gas the gas total cannot add)','112':'units on keys and slots: a struct key or header slot of the wrong kind','115':'sealed token: only its validator makes it','116':'sealed token: used only once its check ran','124':'session: a token left unended at an exit','127':'session: a step taken from the wrong state','128':'probe table: a store after a probe needs the full-table halt','132':'@after path order: the call comes after its prerequisite on every path','136':'static cost (AARA): a loop or callee over its budget','147':'a narrowed unit decides nothing alone (masked counter compared as the full one)','163':'a fork schedule built only through the chainspec (V lines) reader','71':'a session token stored in memory the checker cannot follow','72':'a call that does not prove its callee\'s @pre','74':'a @capacity counter grown without its eviction or halt','118':'a token used after a fork (until fork)','121':'session: a step from a state with no such transition','122':'session: a token stored outside its steps','123':'a linear token used twice or after its end','130':'@ensures not proven at a return','131':'@modifies leaves out a written global','155':'a cached value kept without its generation stamp','211':'an untrusted value with no bound','218':'a copy before its gas is charged','224':'a halt in @total code without @halts','237':'an error result that falls through','261':'state machine: a place given a value outside its states','262':'state machine: an illegal transition'}
def rulename(r):
    m=re.match(r'error (\d+)',r['rule'])
    if m: return 'tl0c error '+m.group(1)+' ('+ER.get(m.group(1),'?')+')'
    if r['rule'].startswith('tlc check'): return 'tlc check, two-state spec ('+r['rule'].split(':',1)[1].strip()[:40].split(':')[0]+')'
    if r['rule'].startswith('gen0'): return 'gen0 '+re.sub(r'^gen0: (error\[[a-z_]+\]).*',r'\1',r['rule'])
    if r['rule'].startswith('ctx86'): return 'cttaint / ctx86 constant time ('+r['rule'].split(':')[-1].strip()+')'
    return r['rule']
def short(f):
    m=re.findall(r'#\d+|\b[0-9a-f]{8}\b',f)
    return ' '.join(m[:2]) if m else f[:40]
def realfix(f): return bool(re.search(r'#\d+|\b[0-9a-f]{7,40}\b',f))
CL=[('out-of-order-state','out-of-order / wrong state'),('resource-lifecycle','resource lifecycle (workers, children, waits)'),('missing-validation','missing validation'),('capacity','capacity'),('stale-read','stale read'),('unbounded-cost','unbounded cost'),('unchecked-index-bounds','unchecked index / bounds'),('constant-time','constant time'),('missing-gas-charge','missing gas charge (incl. a read the reference charges)'),('gas-order','gas order'),('wrong-fork-gate','wrong fork gate'),('parity-semantics','reference parity'),('overflow-width','overflow / width'),('unit-mixup','unit mix-up and narrowed counter wrap'),('run-phase-allocation','run-phase allocation'),('validate-before-access','validate before access'),('uncleared-padding','uncleared padding'),('checker-unsound','checker unsound'),('test-only-in-node','test-only code in node builds'),('wrong-state-write','wrong state write'),('harness','harness and config')]
HARN='the bench harness and lints refuse them (tests/harness/guards.sh: inline_root, self_verify, bench_self, bench_chain, unverified, rustreplay, doc_cut, doc_append, generic_env, preflight); bugrev/list_deleted_file'
alias={'missed-gas-read':'missing-gas-charge'}
for r in rows: r['cl2']=alias.get(r['cl'],r['cl'])
out=[]; unenf=[]
tot=collections.Counter()
for slug,name in CL:
    rs=[r for r in rows if r['cl2']==slug]
    real=[r for r in rs if not r['planted']]
    rc=[r for r in real if r['mode']=='compile' and r['ci'][0]=='PASS']
    rt=[r for r in real if r['mode']!='compile' and r['ci'][0]=='PASS']
    fl=[r for r in rs if r['ci'][0]!='PASS']
    pl=[r for r in rs if r['planted']]
    tot['rc']+=len(rc); tot['rt']+=len(rt); tot['pl']+=len(pl); tot['fl']+=len(fl)
    if rc:
        rc.sort(key=lambda r:(not realfix(r['fix']), r['n']))
        e=rc[0]; status='enforced'
        nums=sorted(set(int(m.group(1)) for r in rc for m in [re.match(r'error (\d+)',r['rule'])] if m))
        other=sorted(set(rulename(r) for r in rc if not re.match(r'error \d',r['rule'])))
        ctk=sorted(set(o.split('(')[-1].rstrip(')') for o in other if o.startswith('cttaint')))
        other=[o for o in other if not o.startswith('cttaint')]+(['cttaint and ctx86 ('+', '.join(ctk)+')'] if ctk else [])
        ruletxt='; '.join((['tl0c '+', '.join(map(str,nums))] if nums else [])+other)
        ex='%s, fixed in %s: bugrev/%s, %s'%(e['file'], short(e['fix']), e['n'], e['ci'][1].strip('() ').split(': ',1)[-1][:90])
    else:
        status='test only' if rt else ('planted only' if pl else 'unenforced'); ruletxt='none at compile time'
        e=(rt or pl or [None])[0]
        ex=('bugrev/%s (%s)'%(e['n'], e['ci'][1].strip('() ')[:90])) if e else '-'
        if slug=='harness': ruletxt='none at compile time: '+HARN; ex='src-tl/tests/aara.files naming a deleted file, fixed in fa968fa0: bugrev/list_deleted_file, FAIL lint/files'
        unenf.append((name,status,len(rt),len(pl)))
    failtxt=(', failing: '+', '.join('bugrev/'+r['n'] for r in fl)) if fl else ''
    out.append('| %s | %s | %s | %s | %d / %d / %d%s |'%(name,status,ruletxt.replace('|','/'),ex.replace('|','/'),len(rc),len(rt),len(pl),failtxt))
hdr=f'''## What the compiler enforces, by class

Every class of past bug, with the rule that now rejects it and one real
bug the rule rejects: its bugrev case puts the fixed bug back into the real
file, and the build must stop with that rule on the bug's line. "enforced"
means at least one real (not planted) bug of the class is rejected at
compile time: by tl0c (an error number), tlc check (a two-state spec),
gen0 (a record rule) or cttaint and ctx86 (constant time). "test only"
means the class's real bugs are caught only by a test the case runs
(refinement checkers, crash and model checkers, differential runs).
"planted only" means only planted bugs (no past bug) exercise the rule.
Results are from the light gate on main at {B}{commit}{B} (run {runid}),
which runs every case; the last column counts real bugs rejected at
compile time / real bugs caught by a test / planted cases, and names any
case that did not pass there.

| class | status | rule that rejects it | one real bug: file, fix, case, result | compile / test / planted |
|---|---|---|---|---|
'''
classes_listed=set(n for _,n in CL)
extra=[('codegen','test only','none at compile time','tests/dst imm_rdx_ptr and scripts/tv.sh translation validation catch #62 (d4b30c68) at run time','0 / 0 / 0'),
('dropped result','unenforced','tl0c error 95 rejects a dropped pure result (tests/safety/reject_pure_drop), but the class\'s one real bug is a written flag never read, which 95 does not cover','c639e65a (node/rpc_trace_struct.tl tr_over): caught by tests/node/rpc only','0 / 0 / 0'),
('use before set (init order)','test only','none at compile time','8208c413 (xe/xe_in.tl xin_pub_facts before gas_set_fork): bugrev/xe_gas_table_early, the refinement checker refck_xein','0 / 1 / 0'),
('duplicate unchecked path','unenforced','scorecard.sh duplicates ratchet (not a compile rule)','#57 string tails: one store, np_store_str (bugrev/str_tail_57 is uncleared padding)','0 / 0 / 0')]
used=sorted(set(int(m.group(1)) for r in rows if not r['planted'] and r['mode']=='compile' for m in [re.match(r'error (\d+)',r['rule'])] if m))
legend='\n\nThe tl0c errors above, by number:\n\n| error | what it rejects |\n|---|---|\n'+'\n'.join('| %d | %s |'%(n,ER.get(str(n),'see the case')) for n in used)
body='\n'.join(out)+'\n'+'\n'.join('| %s | %s | %s | %s | %s |'%x for x in extra)
for x in extra: unenf.append((x[0],x[1],0,0))
summ=f'''

In all: {tot['rc']} real bugs are rejected at compile time, {tot['rt']} more are caught
only by a test, {tot['pl']} cases are planted; {tot['fl']} cases did not pass at
{B}{commit}{B}. Classes with no compile-time rule for a real bug:
{', '.join(n+' ('+s+')' for n,s,_,_ in unenf)}. The target corpus's
open rows (docs/TYPES_LEDGER.md) are the bugs no case puts back yet.
'''
print(hdr+body+legend+summ, end='')
