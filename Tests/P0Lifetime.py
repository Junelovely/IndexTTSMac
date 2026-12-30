"""Check supplemental weak-reference observations against the original data."""
from pathlib import Path
import sys
from P0 import require
from P0Summary import check, read, GROUPS

d = Path(sys.argv[1])
rows = read([d/'lifetime.jsonl'])
base = check(read(sorted(d.glob('original*.jsonl'))),GROUPS,3)
print('lifetime probe SHA256',rows[0]['binary'])
samples = []
for r in rows:
    m = r['mlx']
    require(m[1][1]=='base' and m[2][1]=='load','missing-encoder-baseline')
    a,b = m[1],m[2]
    records = [x for x in m if x[1].startswith(('held','gone'))]
    require(len(records)==len(r['items'])*4,'missing-weak-sample')
    print(r['name'],r['on'],'live/observations',sum(v[1].startswith('held') for v in records),
          len(records),'load delta bytes active/footprint',b[2]-a[2],b[5]-a[5],
          'before-clear active range',min(x[2] for x in records if x[1].endswith('before')),
          max(x[2] for x in records if x[1].endswith('before')))
    # Normalize a copy for identical stage-coverage and output checks.
    r['mlx'] = [[t,tag.removeprefix('held').removeprefix('gone'),*v] for t,tag,*v in m if tag!='base']
    samples.append(r)
check(samples,['parts','redo','emotion'],1,base)
print('PASS weak sampled; snapshots, reference, plans, seeds, PCM and frame counts match original')
