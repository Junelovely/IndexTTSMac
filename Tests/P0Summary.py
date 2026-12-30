"""Recompute P0 from numeric JSONL, rejecting mismatched or incomplete pairs."""
import json, statistics as st, sys, re
from pathlib import Path
from P0 import require

GROUPS = ['short','standard','mixed','batch','parts','redo','plain','solo0','solo1','solo2','solo3','emotion']
PROBES = ['short','standard','batch','parts','redo','emotion']

def read(paths):
    return [json.loads(s) for p in paths for s in p.read_text().splitlines()]

def events(x,k):
    return [t for t,key in x['marks'] if key==k]

def length(x):
    return (x['joined']['frames'] if x['name']=='parts' else sum(a['frames'] for a in x['items']))/22050

def check(rows,groups,n,baseline=None):
    by = {k:{} for k in groups}
    require(len({r['binary'] for r in rows})==1 and len({r['reference'] for r in rows})==1,'inconsistent-input')
    for r in rows:
        k,p,b = r['name'],r['pair'],r['on']
        require(k in groups and r.get('ok') and r['exit']==0 and r['checks']==11 and
                (p,b) not in by[k] and type(b) is bool and p>0,'bad-row')
        by[k][p,b] = r
        count = dict(batch=4,parts=10,plain=10).get(k,1)
        pieces = 1 if k=='plain' else count
        require(len(r['items'])==len(r['ready'])==pieces and
                r['ready']==events(r,'ready' if k in ('parts','redo','batch') else 'final') and
                0<r['ready'][0]<=r['ready'][-1]<r['wall'] and
                len(set(r['ready']))==pieces and sorted(r['ready'])==r['ready'],'ready')
        require(all(a['frames']>0 and re.fullmatch('[a-f0-9]{64}',a['pcm']) for a in r['items']),'bad-pcm')
        require(len(r['trace'])>2 and max(t[2] for t in r['trace'])>0 and r['rssMax']>0 and
                len(r['tokens'])==len(events(r,'generate'))==len(events(r,'cfm25'))==count and
                len(events(r,'verify'))==len(events(r,'load'))==1,'incomplete')
        require(b==('ms' in r)==('bytes' in r) and (not b or
                {'cfm','gpt','latent','vocoder','load','speaker','condition','verify','total','first','write'}<=r['ms'].keys()),'diagnostic')
        expected = 512 if k=='redo' else 478+int(k[-1]) if k.startswith('solo') else 478
        require(r['seed']==expected,'seed')
        if k=='standard':
            require(6<=length(r)<=12,'duration')
        if baseline:
            labels = [s[1] for s in r['mlx']]
            start = ['verified','load','speaker']
            cycle = ['generate','before','after','publish']
            require(labels==start+(['emotion','condition']+cycle*(10 if k=='parts' else 1))*(4 if k=='batch' else 1),'probe-coverage')
            require(baseline[k][1,b]['binary']!=r['binary'],'wrong-binary')
        else:
            require('mlx' not in r,'unexpected-probe')
    for k,table in by.items():
        require(len(table)>=2*n and set(table)=={(i,b) for i in range(1,1+max(p for p,b in table)) for b in [False,True]},'missing-pair')
        base = (baseline or by)[k][1,False]
        for q,r in table.items():
            for field in ['reference','items','tokens','seed','plan','original','joined']:
                require(r.get(field)==base.get(field),'mismatch-'+k+'-'+field)
            if k=='parts':
                require(r['joined']['frames']==sum(v['frames'] for v in r['items'])+9*4851 and
                        by['redo'][q]['original']==r['joined'],'redo-source')
                require(r['joined']==(baseline or by)['plain'][1,False]['items'][0],'plain-vs-parts')
            if k=='redo':
                orig = by['parts'][q]['items'][4]
                require(r['items'][0]!=orig and r['joined']['frames']==r['original']['frames']-orig['frames']+r['items'][0]['frames'],'redo-target')
            if k.startswith('solo'):
                require(r['items'][0]==by['batch'][1,False]['items'][int(k[-1])],'solo-vs-batch')
    return by

def mean(xs):
    return round(st.mean(xs),3)

def summary(rows,probe):
    by = check(rows,GROUPS,3)
    copy = check(probe,PROBES,1,by)
    print('PASS',len(rows),'original',len(probe),'probe, matched reference, outputs, joins, tokens, seeds, checks, profiles')
    print('original',rows[0]['binary'],'probe',probe[0]['binary'])
    print('group pairs sec frames first_run_off_ms repeat_off_ms all_off_ms sd_ms cv_pct on_ms paired_delta_pct individual_pct ready_ms rtf verify_to_load_ms')
    for k,d in by.items():
        off,on = ([r for (p,b),r in sorted(d.items()) if b==flag] for flag in (False,True))
        times = [r['wall'] for r in off]
        delta = [100*(b['wall']/a['wall']-1) for a,b in zip(off,on)]
        print(k,len(times),round(length(off[0]),3),[x['frames'] for x in off[0]['items']],times[0],mean(times[1:]),mean(times),
              round(st.stdev(times),2),round(st.stdev(times)*100/st.mean(times),2),mean(x['wall'] for x in on),
              mean(delta),[round(d,2) for d in delta],mean(r['ready'][0] for r in off),mean(t/1000/length(off[0]) for t in times),
              mean(events(x,'load')[0]-events(x,'verify')[0] for x in off))
    print('pair outliers over 5%, on minus off ms: wall, pre-generate, generate to step1, step1 to step25, remainder, pageins off/on')
    def isolate(r):
        first = events(r,'generate')[0]
        def span(a,b):
            return sum(v-u for u,v in zip(events(r,a),events(r,b)))
        early = span('generate','cfm')
        diffusion = span('cfm','cfm25')
        return [r['wall'],first,early,diffusion,r['wall']-first-early-diffusion]
    for k,d in by.items():
        for (p,b),r in sorted(d.items()):
            if b and abs(r['wall']/d[p,False]['wall']-1)>.05:
                a = d[p,False]
                print(k,p,[round(y-x) for x,y in zip(isolate(a),isolate(r))],a['trace'][-1][3],r['trace'][-1][3])
    print('diagnostic stage ms (profile ON only)')
    for k,d in by.items():
        print(k,*[name+'='+str(mean(r['ms'][name] for (p,b),r in d.items() if b)) for name in sorted(d[1,True]['ms'])])
    print('diagnostic % share in gpt + latent + cfm + vocoder, decimal MB mlxPeak and lifetime peak')
    for k,d in by.items():
        stages = [sum(r['ms'][key] for (p,b),r in d.items() if b) for key in ['gpt','latent','cfm','vocoder']]
        print(k,[round(100*x/sum(stages),1) for x in stages],
              *[mean(r['bytes'][key]/1e6 for (p,b),r in d.items() if b) for key in ['mlxPeak','footprintPeak']])
    print('OFF external, sample maxima per run then means in decimal MB: footprint lifetimePeak rss wait4MaxRSS, pageins_last, max pressure level')
    for k,d in by.items():
        off = [r for (p,b),r in d.items() if not b]
        print(k,*[mean(max(s[i] for s in r['trace'])/1e6 for r in off) for i in [1,2,4]],mean(r['rssMax']/1e6 for r in off),
              [r['trace'][-1][3] for r in off],max(s[5] for r in off for s in r['trace']))
    print('External trace all original runs: intervals median/max ms, pressure max, max current/lifetime MB, pageins range at last sample')
    intervals = [v[0]-u[0] for r in rows for u,v in zip(r['trace'],r['trace'][1:])]
    samples = [s for r in rows for s in r['trace']]
    pageins = [r['trace'][-1][3] for r in rows]
    print(round(st.median(intervals),2),round(max(intervals),2),max(s[5] for s in samples),
          *[round(max(s[i] for s in samples)/1e6,1) for i in [1,2]],min(pageins),max(pageins))
    print('OFF memory by externally visible marker, median nearest footprint MB, max sample distance ms')
    for k in ['standard','parts','batch','emotion']:
        off = [r for (p,b),r in by[k].items() if not b]
        for tag in ['load','loaded','speaker','emotion','generate','cfm','cfm25','ready','final']:
            points = [(t,min(r['trace'],key=lambda s:abs(s[0]-t))) for r in off for t in events(r,tag)]
            if points:
                print(k,tag,round(st.median(s[1] for t,s in points)/1e6),round(max(abs(t-s[0]) for t,s in points),1))
    print('OFF published segments, intervals, generate to ready, min ideal extra buffer, subsequent wall / audio, first gain ms')
    for (p,b),r in sorted(by['parts'].items()):
        if b: continue
        a = [i['frames']/22.05 for i in r['items']]
        t = r['ready']
        buffer = max(t[i]-t[0]-sum(a[:i])-220*i for i in range(10))
        print(p,[round(v) for v in t],[round(v-u) for u,v in zip(t,t[1:])],
              [round(v-u) for u,v in zip(events(r,'generate'),t)],round(buffer),round((t[-1]-t[0])/sum(a[1:]),3),
              round(by['plain'][p,b]['ready'][0]-t[0]))
    for key in ['batch','redo']:
        print(key,'OFF ready ms',[[round(t) for t in r['ready']] for (p,b),r in sorted(by[key].items()) if not b])
    print('OFF independent total ms, batch ms, savings pct, independent start to generate pct')
    for p,b in sorted(by['solo0']):
        if b: continue
        jobs = [by['solo'+str(i)][p,b] for i in range(4)]
        total = sum(x['wall'] for x in jobs)
        one = by['batch'][p,b]['wall']
        print(p,round(total),round(one),round(100*(1-one/total),2),round(100*sum(events(x,'generate')[0] for x in jobs)/total,2))
    off = [r for (p,b),r in by['parts'].items() if not b]
    print('parts OFF mean per-ready intervals ms, from launch then from previous ready',
          [mean(r['ready'][i]-(r['ready'][i-1] if i else 0) for r in off) for i in range(10)])
    print('parts OFF final ready/assembly means ms',mean(r['ready'][-1] for r in off),mean(events(r,'final')[0] for r in off))
    print('redo OFF mean join tool ms',mean(r['joinToolMs'] for (p,b),r in by['redo'].items() if not b))
    print('OFF aggregate RTF subsequent including nine gaps, min extra ideal initial buffer, equal-text normalized first vs 5 vs 10')
    for (p,b),r in sorted(by['parts'].items()):
        if b: continue
        ts = r['ready']
        lengths = [x['frames']/22.05 for x in r['items']]
        generation = events(r,'generate')
        print(p,round((ts[-1]-ts[0])/(sum(lengths[1:])+1980),3),
              round(max(t-ts[0]-sum(lengths[:i])-i*220 for i,t in enumerate(ts))),
              [round((ts[i]-generation[i])/lengths[i],3) for i in [0,4,9]])
    print('probe off and on ms vs original mean, supplemental only')
    for k,d in copy.items():
        for (p,b),r in d.items():
            print(k,b,r['wall'],round(100*(r['wall']/mean(x['wall'] for (_,on),x in by[k].items() if on==b)-1),2))
    print('isolated MLX probe OFF, MB active cache peak footprint lifetime pageins rss')
    for k,d in copy.items():
        for t,tag,*sample in d[1,False]['mlx']:
            print(k,tag,*[round(n/1e6,1) if i!=5 else n for i,n in enumerate(sample)])

if __name__=='__main__':
    folder = Path(sys.argv[1])
    summary(read(sorted(folder.glob('original*.jsonl'))),read([folder/'probe.jsonl']))
