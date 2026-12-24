# 開源模型：open.py <聲音資料夾> <輸出資料夾> <模型> <第幾份> <共幾份>
import json, sys, time
import soundfile as sf
d, out, name, k, n = sys.argv[1], sys.argv[2], sys.argv[3], int(sys.argv[4]), int(sys.argv[5])
items = json.load(open(f'{d}/items.json'))[k::n]
terms = sorted({t for i in json.load(open(f'{d}/items.json')) for t in i['terms']})
res = {}; t0 = time.time()
if name.startswith('qwen'):
    import torch
    from qwen_asr import Qwen3ASRModel
    m = Qwen3ASRModel.from_pretrained({'qwen06': 'Qwen/Qwen3-ASR-0.6B', 'qwen17': 'Qwen/Qwen3-ASR-1.7B', 'qwen06tw': 'Maxkuo/Qwen3-ASR-0.6B-zh-TW', 'qwen17tw': 'Maxkuo/Qwen3-ASR-1.7B-zh-TW'}[name], dtype=torch.float32, device_map='cpu', max_new_tokens=200)
    run = lambda f, hint: m.transcribe(audio=f, language=None if name.endswith('tw') else 'Chinese', context='、'.join(terms) if hint else '')[0].text
else:
    from faster_whisper import WhisperModel
    m = WhisperModel({'breeze25': 'SoybeanMilk/faster-whisper-Breeze-ASR-25', 'turbo': 'large-v3-turbo', 'v3': 'large-v3', 'small': 'small', 'turbotw': 'iblislin/whisper-turbo-zhtw-ct2'}[name], device='cpu', compute_type='int8', cpu_threads=4, **({'revision': 'r7.1'} if name == 'turbotw' else {}))
    prompt = '以下是物理系學生的筆記，常出現：' + '、'.join(terms)
    def run(f, hint):
        s, _ = m.transcribe(sf.read(f, dtype='float32')[0], language='zh', beam_size=1, without_timestamps=True, condition_on_previous_text=False, initial_prompt=prompt[:330] if hint else '以下是台灣繁體中文的句子。')
        return ''.join(x.text for x in s)
print('模型載入', round(time.time() - t0, 1), '秒'); t0 = time.time()
for i in items:
    f = f"{d}/{i['id']}.wav"
    res.setdefault(name, {})[i['id']] = run(f, False)
    if i['set'] == 'ph': res.setdefault(name + '+詞庫', {})[i['id']] = run(f, True)
print('跑完', len(items), '句', round(time.time() - t0, 1), '秒')
for a, b in res.items(): json.dump(b, open(f'{out}/hyp-{a}-{k}.json', 'w'), ensure_ascii=False)
