# 算錯誤率：中文一個字、英文一個詞算一個單位；標點、大小寫、繁簡、數字寫法不算錯
import glob, json, re, sys, unicodedata
from opencc import OpenCC
cc = OpenCC('t2s'); d, hyp = sys.argv[1], sys.argv[2]
items = {i['id']: i for i in json.load(open(f'{d}/items.json'))}
NUM = dict(zip('0123456789', '零一二三四五六七八九'))
def toks(s):
    s = cc.convert(unicodedata.normalize('NFKC', s).lower()).replace("'s", 's')
    s = re.sub(r'\d', lambda m: NUM[m.group()], s)
    return re.findall(r"[a-z]+|[\u4e00-\u9fff]", s)
def align(r, h):
    D = [[0] * (len(h) + 1) for _ in range(len(r) + 1)]
    for i in range(len(r) + 1): D[i][0] = i
    for j in range(len(h) + 1): D[0][j] = j
    for i in range(1, len(r) + 1):
        for j in range(1, len(h) + 1): D[i][j] = min(D[i-1][j] + 1, D[i][j-1] + 1, D[i-1][j-1] + (r[i-1] != h[j-1]))
    i, j, ok = len(r), len(h), [False] * len(r)
    while i and j:
        if D[i][j] == D[i-1][j-1] + (r[i-1] != h[j-1]): ok[i-1] = r[i-1] == h[j-1]; i -= 1; j -= 1
        elif D[i][j] == D[i-1][j] + 1: i -= 1
        else: j -= 1
    return D[-1][-1], ok
H = {}
for f in glob.glob(f'{hyp}/**/hyp-*.json', recursive=True):
    n = re.sub(r'-\d+$', '', f.split('hyp-')[-1][:-5]); H.setdefault(n, {}).update(json.load(open(f)))
rows = []
for n, h in H.items():
    r = {}
    for s in ('ml', 'ph'):
        ids = [i for i in items if items[i]['set'] == s and i in h]
        if not ids: continue
        e = tot = en = enok = 0; hit = tt = 0; good = 0
        for i in ids:
            R, X = toks(items[i]['ref']), toks(h[i]); c, ok = align(R, X); e += c; tot += len(R); good += c == 0
            for w, o in zip(R, ok):
                if w[0].isascii(): en += 1; enok += o
            flat = ''.join(X)
            for t in items[i]['terms']: tt += 1; hit += ''.join(toks(t)) in flat
        r[s] = dict(n=len(ids), err=e / tot, eng=enok / max(en, 1), perfect=good / len(ids), term=hit / tt if tt else None)
    rows.append((n, r))
pc = lambda v: '   — ' if v is None else f'{v*100:5.1f}'
print(f"{'引擎':<22}| 真人錄音：錯誤率 英文對 | 物理句：錯誤率 術語對 整句全對 | 句數")
for n, r in sorted(rows, key=lambda x: x[1].get('ml', {}).get('err', 9)):
    m, p = r.get('ml', {}), r.get('ph', {})
    print(f"{n:<22}| {pc(m.get('err'))}  {pc(m.get('eng'))} | {pc(p.get('err'))}  {pc(p.get('term'))}  {pc(p.get('perfect'))} | {m.get('n', 0)}+{p.get('n', 0)}")
print('\n=== 物理句逐句')
for i in [x for x in items if items[x]['set'] == 'ph']:
    print('\n正確　', items[i]['ref'])
    for n, _ in sorted(rows, key=lambda x: x[0]):
        if i in H[n]: print(f'  {n:<20}', H[n][i].strip())
print('\n=== 真人錄音前 14 句')
for i in [x for x in items if items[x]['set'] == 'ml'][::4][:14]:
    print('\n正確　', items[i]['ref'].replace(' ', ''))
    for n in sorted(H):
        if i in H[n]: print(f'  {n:<20}', H[n][i].strip())
