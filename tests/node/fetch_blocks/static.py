#!/usr/bin/env python3
"""No compiler: list/reference/declared string sizes/braces/policy invariants."""
import ast
import hashlib
import json
from pathlib import Path
import re

ROOT = Path(__file__).resolve().parents[3]
source_list = ROOT/'src-tl/fetch_blocks/sources.list'
paths = source_list.read_text().splitlines()
assert len(paths) == len(set(paths)) and all(paths)
for path in paths:
    assert (ROOT/path).is_file(), path
new = [ROOT/path for path in paths if path.startswith('src-tl/fetch_blocks/') or path == 'src-tl/drivers/fetch_blocks.tl']
for path in new:
    text = path.read_text()
    assert '@trusted' not in text, path
    # Purely lexical brace check, not a parser/typechecker/proof checker.
    stripped = re.sub(r'//[^\n]*|"(?:\\.|[^"\\])*"|\'(?:\\.|[^\'\\])*\'', '', text)
    assert stripped.count('{') == stripped.count('}'), path
    for size, literal in re.findall(r'\[u8; (\d+)\]\s*=\s*("(?:\\.|[^"\\])*")', text):
        assert len(ast.literal_eval(literal).encode()) < int(size), (path, literal)
original = ROOT/'src-tl/node/fetch.sh'
reference = ROOT/'tests/node/fetch_blocks/reference.sh'
# Historical f19 blob b52962d7089e294d46fa4a9c3f47b88d26fd6c10, not current launcher.
assert len(reference.read_bytes()) == 4742
assert hashlib.sha256(reference.read_bytes()).hexdigest() == 'fb950b96c7aac0b51dd064b39cf57ee8fd0e3269a62339544d7e779cac99625f', 'historical reference drift'
assert not (ROOT/'src-tl/fetch_blocks/bootstrap.sh').exists(), 'redundant runtime bootstrap'
assert 'src-tl/fetch_blocks/bootstrap.sh' not in original.read_text(), 'dormant hash dependency'
activation = json.loads((ROOT/'docs/node-source-inventory/fetch-blocks-activation.json').read_text())
baseline = json.loads((ROOT/activation['historical_inventory']).read_text())
assert activation['inherit_all_baseline_rows_tiers_roots_edges_unknowns_exclusions'] is True
assert activation['historical_counts'] == json.loads((ROOT/'docs/node-source-inventory/expanded-runtime/counts.json').read_text())
def measure(path):
    data = (ROOT/path).read_bytes()
    return {'path': path, 'bytes': len(data), 'physical_lines': len(data.splitlines()), 'sha256': hashlib.sha256(data).hexdigest()}
for row in activation['preserved_files'] + activation['row_replacements'] + activation['added_build_data'] + activation['ordered_tl_sources']:
    assert all(row[k] == v for k, v in measure(row['path']).items()), row['path']
assert len(activation['preserved_files']) == 8
assert {r['path'] for r in activation['preserved_files']} == {
    'docs/node-source-inventory/README.md', 'scripts/inventory-runtime.py',
    *('docs/node-source-inventory/expanded-runtime/' + p for p in
      ('README.md','counts.json','edges.csv','embedded-jq.csv','files.csv','inventory.json'))}
assert activation['runtime_dependencies'] == ['src-tl/node/fetch.sh','src-tl/fetch_blocks/sources.list',
    'scripts/build0.sh','tests/spf/tlc.sh','tests/crypto/tlc.sh']
assert [r['path'] for r in activation['row_replacements']] == ['src-tl/node/fetch.sh']
assert [r['path'] for r in activation['added_build_data']] == ['src-tl/fetch_blocks/sources.list']
assert [r['path'] for r in activation['ordered_tl_sources']] == paths
# Every baseline row remains inherited; only fetch.sh changes and the manifest is added.
for row in baseline['rows']:
    if row['path'] != 'src-tl/node/fetch.sh':
        assert all(row[k] == v for k, v in measure(row['path']).items()), row['path']
for path, row in baseline['embedded_source_containers'].items():
    assert row['sha256'] == measure(path)['sha256'], path
assert len(baseline['edges']) == 59 and len(baseline['unknown_dynamic_calls']) == 6
assert activation['embedded_foreign'] == baseline['embedded_foreign'] == {'programs': 11, 'physical_definition_lines': 11, 'payload_bytes': 625}
assert activation['closure_proven'] is False and activation['whole_repo_foreign_runtime_total'] is None
lines = 1506 - 67 + len(original.read_bytes().splitlines())
assert activation['current_known_root_closure_plus_operational'] == {'files': 34, 'physical_lines': lines}
assert activation['current_broad_known_shell_including_configured_frontend'] == {'files': 35, 'physical_lines': lines + 14}
assert lines < 1506
manifest = json.loads((ROOT/'tests/node/fetch_blocks/MANIFEST.json').read_text())
for row in manifest:
    assert all(row[k] == measure(row['path'])[k] for k in ('bytes','sha256')), row['path']
dispatch = (ROOT/'scripts/test.sh').read_text()
assert dispatch.count('fee fetch_blocks fetch_live') == 1
assert dispatch.count('fetch_blocks) set -- sh tests/node/fetch_blocks/run.sh --compiler "$TL0C" --out "$T/fetch-blocks" --phase all ;;') == 1
for path in [ROOT/'src-tl/node/fetch.sh', ROOT/'tests/node/fetch_blocks/reference.sh', ROOT/'tests/node/fetch_blocks/run.sh']:
    assert path.stat().st_mode & 0o111, path
print('STATIC-ONLY: canonical list, balanced braces, literal capacities, no new trusted policy, historical reference + current activation inventory: PASS')
print('reference_sha256=' + hashlib.sha256(reference.read_bytes()).hexdigest())
print('sources_sha256=' + hashlib.sha256(source_list.read_bytes()).hexdigest())
