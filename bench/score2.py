# 每一組考題分開算：score2.py <items.json> <資料夾> [只看哪些引擎…]
import glob, json, re, sys, unicodedata
from opencc import OpenCC
cc = OpenCC('t2s'); items = {i['id']: i for i in json.load(open(sys.argv[1]))}; only = sys.argv[3:]
NUM = dict(zip('0123456789', '零一二三四五六七八九'))
def toks(s):
    s = cc.convert(unicodedata.normalize('NFKC', s).lower()).replace("'s", 's'); s = re.sub(r'\d', lambda m: NUM[m.group()], s)
    return re.findall(r"[a-z]+|[\u4e00-\u9fff]", s)
def ed(r, h):
    p = list(range(len(h) + 1))
    for i, x in enumerate(r, 1):
        q = [i]
        for j, y in enumerate(h, 1): q.append(min(p[j] + 1, q[-1] + 1, p[j-1] + (x != y)))
        p = q
    return p[-1]
H = {}
for f in glob.glob(f'{sys.argv[2]}/hyp-*.json'):
    n = re.sub(r'-\d+$', '', f.split('hyp-')[-1][:-5]); H.setdefault(n, {}).update(json.load(open(f)))
sets = [s for s in ('ml', 'ph', 'tune', 'final') if any(i['set'] == s for i in items.values())]
print(f"{'設定':<16}|" + '|'.join(f" {s}：錯誤 術語 全對 n " for s in sets))
for n in sorted(H):
    if only and n not in only: continue
    row = []
    for s in sets:
        ids = [i for i in H[n] if i in items and items[i]['set'] == s]
        if not ids: row.append(' ' * 24); continue
        e = t = g = hit = tt = 0
        for i in ids:
            R, X = toks(items[i]['ref']), toks(H[n][i]); c = ed(R, X); e += c; t += len(R); g += c == 0
            for w in items[i]['terms']: tt += 1; hit += ' '.join(toks(w)) in ' '.join(X)
        row.append(f" {e/t*100:5.1f} {hit/tt*100 if tt else 0:5.1f} {g/len(ids)*100:5.1f} {len(ids):3d} ")
    print(f'{n:<16}|' + '|'.join(row))
