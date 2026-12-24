# 準備聲音：ML2021（台大機器學習上課錄音，MIT 授權）挑 60 段中英夾雜的，加上用系統聲音念的 30 句物理句子
import json, os, re, subprocess, sys, time, urllib.request
out = sys.argv[1]; os.makedirs(out, exist_ok=True)
def get(u, binary=False):
    for k in range(5):
        try:
            d = urllib.request.urlopen(urllib.request.Request(u, headers={'User-Agent': 'bench'}), timeout=60).read()
            return d if binary else json.loads(d)
        except Exception as e:
            err = e; time.sleep(3 * (k + 1))
    raise err
def wav(src, dst): subprocess.run(['afconvert', '-f', 'WAVE', '-d', 'LEI16@16000', '-c', '1', src, dst], check=True)
items = []
from concurrent.futures import ThreadPoolExecutor
base = 'https://datasets-server.huggingface.co/rows?dataset=ky552%2FML2021_ASR_ST&config=default&split=test'
def pick(off):
    got = []
    for r in get(f'{base}&offset={off}&length=100')['rows']:
        t = r['row']['transcription']
        han = len(re.findall('[\u4e00-\u9fff]', t)); eng = re.findall('[A-Za-z]{3,}', t)
        if han >= 7 and eng and len(got) < 10: got.append((f"ml{r['row_idx']}", t, r['row']['audio'][0]['src']))
    return got
def one(x):
    i, t, src = x
    open(f'/tmp/{i}-raw.wav', 'wb').write(get(src, True)); wav(f'/tmp/{i}-raw.wav', f'{out}/{i}.wav')
    return dict(id=i, set='ml', ref=t, terms=[])
with ThreadPoolExecutor(6) as ex:
    chosen = [x for g in ex.map(pick, [300, 2500, 5200, 7900, 10400, 13300]) for x in g]
    items = list(ex.map(one, chosen))
lines = [l.rstrip('\n').split('|') for l in open('bench/physics.txt') if l.strip()]
voices = subprocess.run(['say', '-v', '?'], capture_output=True, text=True).stdout
print([l for l in voices.split('\n') if 'zh_TW' in l])
voice = next(re.split(r'\s{2,}', l)[0] for l in voices.split('\n') if 'zh_TW' in l)
for k, (text, terms) in enumerate(lines):
    subprocess.run(['say', '-v', voice, '-r', '185', '-o', '/tmp/x.aiff', text], check=True)
    wav('/tmp/x.aiff', f'{out}/ph{k:02d}.wav'); items.append(dict(id=f'ph{k:02d}', set='ph', ref=text, terms=terms.split('、')))
json.dump(items, open(f'{out}/items.json', 'w'), ensure_ascii=False, indent=0)
print('句數', len(items), '聲音', voice)
