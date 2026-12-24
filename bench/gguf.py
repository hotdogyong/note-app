# 真的會放進 iPad 的組合：transcribe.cpp＋壓縮過的 GGUF 檔。gguf.py <聲音> <輸出> <檔案> <簡稱> <第幾份> <共幾份>
import json, sys, time, numpy as np, soundfile as sf, transcribe_cpp
from huggingface_hub import hf_hub_download
d, out, fn, tag, k, n = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4], int(sys.argv[5]), int(sys.argv[6])
allitems = json.load(open(f'{d}/items.json')); items = allitems[k::n]
app = [l.strip() for l in open('bench/terms.txt') if l.strip()]
test = [t for i in allitems for t in i['terms']]
full = list(dict.fromkeys(app + test))
miss = [t for t in dict.fromkeys(test) if t not in app]
if k == 0: print('App 現在的詞庫', len(app), '個；考題的詞裡不在詞庫的', len(miss), '個：', '、'.join(miss))
path = hf_hub_download('Maxkuo/Qwen3-ASR-0.6B-zh-TW-GGUF', fn)
res, T = {}, {}
with transcribe_cpp.Model(path) as m:
    print('支援詞彙', m.supports('vocabulary'))
    with m.session() as s:
        def go(name, pcm, voc):
            t = time.time(); r = s.run(pcm, vocabulary=voc) if voc else s.run(pcm); T.setdefault(name, []).append((time.time() - t, len(pcm) / 16000)); return r.text
        for i in items:
            pcm = sf.read(f"{d}/{i['id']}.wav", dtype='float32')[0]
            res.setdefault(tag, {})[i['id']] = go(tag, pcm, None)
            res.setdefault(tag + '+整份詞庫', {})[i['id']] = go(tag + '+整份詞庫', pcm, full)
            if i['set'] == 'ph': res.setdefault(tag + '+現在的詞庫', {})[i['id']] = go(tag + '+現在的詞庫', pcm, app)
        # 沒人講話的時候會不會亂寫（最怕把詞庫念出來）
        g = np.random.default_rng(k)
        for name, x in [('全靜音 2 秒', np.zeros(32000)), ('很小的雜音 3 秒', g.normal(0, 0.002, 48000)), ('雜音 3 秒', g.normal(0, 0.01, 48000)), ('大雜音 5 秒', g.normal(0, 0.04, 80000)), ('嗡嗡聲 3 秒', 0.02 * np.sin(2 * np.pi * 120 * np.arange(48000) / 16000))]:
            print('沒人講話｜', name, '｜沒詞庫：', repr(go('x', x.astype('float32'), None)[:60]), '｜有詞庫：', repr(go('x', x.astype('float32'), full)[:80]))
for a, b in T.items():
    if a != 'x': print(a, '平均每句', round(sum(x for x, _ in b) / len(b), 2), '秒（聲音平均', round(sum(y for _, y in b) / len(b), 1), '秒；雲端 CPU，不是 iPad）')
for a, b in res.items(): json.dump(b, open(f'{out}/hyp-{a}-{k}.json', 'w'), ensure_ascii=False)
