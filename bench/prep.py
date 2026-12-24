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
# 物理句子：在 Mac 上用系統的台灣國語聲音「美佳」念好的（雲端機器沒有裝這個聲音，念出來是空的）
for k, (text, terms) in enumerate(l.rstrip('\n').split('|') for l in open('bench/physics.txt') if l.strip()):
    wav(f'bench/ph/ph{k:02d}.flac', f'{out}/ph{k:02d}.wav')
    items.append(dict(id=f'ph{k:02d}', set='ph', ref=text, terms=terms.split('、')))
# 新考題（v12.17.70）：tune＝調設定用、math＝口述數學式、final＝最後才用來驗收（平常不跑）
for s in ('tune', 'math', 'final', 'trap'):
    for k, l in enumerate(l for l in open(f'bench/{s}.txt') if l.strip()):
        text, terms = l.rstrip('\n').split('|')
        wav(f'bench/say/{s}{k:02d}.flac', f'{out}/{s}{k:02d}.wav')
        items.append(dict(id=f'{s}{k:02d}', set=s, ref=text, terms=[x for x in terms.split('、') if x]))
json.dump(items, open(f'{out}/items.json', 'w'), ensure_ascii=False, indent=0)
print('句數', len(items))
