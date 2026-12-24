# 放在桌上講：回音＋雜音（跟 tune.py 的 room 一樣）：noisy.py <聲音> <輸出>
import json, sys, os, shutil, numpy as np, soundfile as sf
d, o = sys.argv[1], sys.argv[2]; os.makedirs(o, exist_ok=True); shutil.copy(f'{d}/items.json', f'{o}/items.json')
for i in json.load(open(f'{d}/items.json')):
    x = sf.read(f"{d}/{i['id']}.wav", dtype='float32')[0]; g = np.random.default_rng(int(''.join(c for c in i['id'] if c.isdigit())))
    x = np.concatenate([np.zeros(8000, 'float32'), x, np.zeros(16000, 'float32')])
    h = g.normal(0, 1, 6400) * np.exp(-6.9 * np.arange(6400) / 6400) * 0.25; h[0] = 1
    y = np.convolve(x, h)[:len(x)]; w = np.cumsum(g.normal(0, 1, len(y))); w -= np.convolve(w, np.ones(200) / 200, 'same'); w /= np.std(w) + 1e-9
    y = y + w * np.sqrt(np.mean(y ** 2)) * 10 ** (-12 / 20); sf.write(f"{o}/{i['id']}.wav", (y / (np.max(np.abs(y)) + 1e-9) * 0.2).astype('float32'), 16000)
