# 試設定：tune.py <聲音> <輸出> <repo> <檔案> <簡稱> <第幾份> <共幾份> <條件,條件…> [final]
import json, random, sys, time, numpy as np, soundfile as sf, transcribe_cpp
from huggingface_hub import hf_hub_download
d, out, repo, fn, tag, k, n, conds = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4], sys.argv[5], int(sys.argv[6]), int(sys.argv[7]), sys.argv[8].split(",")
final = len(sys.argv) > 9
allitems = [i for i in json.load(open(f'{d}/items.json')) if (i['set'] == 'final') == final]
items = allitems[k::n]
app = [l.strip() for l in open('bench/terms.txt') if l.strip()] + [l.strip() for l in open('bench/english.txt') if l.strip()]
try: picked = json.load(open(f'bench/picked-{tag}.json'))          # App 自己挑的詞（Swift 算好的）
except Exception: picked = {}
def vocab(i, size, relevant):
    r = random.Random(i['id']); rel = list(i['terms']) if relevant else []
    flat = ''.join(i['ref'].split()).lower()
    rest = [t for t in app if t not in rel and ''.join(t.split()).lower() not in flat]
    v = rel + r.sample(rest, max(0, size - len(rel))); r.shuffle(v); return v
def room(x, seed):                                           # 放在桌上講：回音（0.4 秒）＋雜音（12 dB）
    g = np.random.default_rng(seed); h = g.normal(0, 1, 6400) * np.exp(-6.9 * np.arange(6400) / 6400) * 0.25; h[0] = 1
    y = np.convolve(x, h)[:len(x) + 1600]; w = np.cumsum(g.normal(0, 1, len(y))); w -= np.convolve(w, np.ones(200) / 200, 'same'); w /= np.std(w) + 1e-9
    y = y + w * np.sqrt(np.mean(y ** 2)) * 10 ** (-12 / 20); return (y / (np.max(np.abs(y)) + 1e-9) * 0.2).astype('float32')
res, T = {}, {}
with transcribe_cpp.Model(hf_hub_download(repo, fn)) as m:
    with m.session() as s:
        for i in items:
            pcm = sf.read(f"{d}/{i['id']}.wav", dtype='float32')[0]; noisy = room(pcm, int(''.join(c for c in i['id'] if c.isdigit())))
            for c in conds:
                kw, x, base = {}, pcm, c
                if base.endswith('n'): x, base = noisy, base[:-1]
                if 'z' in base: kw['language'] = 'zh'
                if 'v' in base: kw['vocabulary'] = vocab(i, 32, True)
                if 'd' in base: kw['vocabulary'] = vocab(i, 32, False)
                if 'p' in base: kw['vocabulary'] = picked.get(i['id'], [])
                if 'c' in base: kw['prompt'] = '以下是物理系學生的筆記聽寫，中文夾英文術語。'
                if 'v' in base and not i['terms']: continue
                if 'p' in base and not picked.get(i['id']): continue
                t = time.time(); r = s.run(x, **kw); T.setdefault(c, []).append(time.time() - t)
                res.setdefault(f'{tag}.{c}', {})[i['id']] = r.text
for a, b in T.items(): print(tag, a, '平均', round(sum(b) / len(b), 2), '秒，', len(b), '句')
for a, b in res.items(): json.dump(b, open(f'{out}/hyp-{a}-{k}.json', 'w'), ensure_ascii=False)
