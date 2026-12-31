#!/usr/bin/env python3
"""數 App 裡的型別包了幾層（v12.17.86）。

SwiftUI 的畫面每接一個修飾（.sheet、.onChange、.padding…），型別就多包一層。iPad 執行到那個畫面時要一層一層解開，
一層用掉十幾 KB 的堆疊，主執行緒只有 1008 KB：
    v12.17.83 最深 63 層，還能用；v12.17.84、v12.17.85 是 72 層，一打開筆記本就閃退；v12.17.86 拆開之後 44 層。
太深就把那個 body 拆成幾段、每段用 AnyView 收起來（看 NotebookEditorView.body）。

用法：python3 -I tools/typedepth.py [--limit 50] <安裝檔.ipa 或 App 的執行檔> …
超過 --limit 的話最後結束碼是 1。只讀檔案，不執行裡面的東西。
"""
import struct
import sys
import zipfile

SHOW = 8                                                    # 印出最深的幾個


def load(path):
    if path.endswith('.ipa'):
        return zipfile.ZipFile(path).read('Payload/NoteApp.app/NoteApp')
    with open(path, 'rb') as f:
        return f.read()


class Image:
    """執行檔（Mach-O，64 位元）裡用得到的幾塊"""

    def __init__(self, data):
        if struct.unpack_from('<I', data, 0)[0] != 0xfeedfacf:
            raise SystemExit('不是 64 位元的執行檔')
        self.data, self.segments, self.sections, self.stack = data, [], {}, None
        off = 32
        for _ in range(struct.unpack_from('<I', data, 16)[0]):
            command, size = struct.unpack_from('<2I', data, off)
            if command == 0x19:                             # LC_SEGMENT_64
                address, length, start, _ = struct.unpack_from('<4Q', data, off + 24)
                self.segments.append((address, length, start))
                for i in range(struct.unpack_from('<I', data, off + 64)[0]):
                    s = off + 72 + i * 80
                    name = data[s:s + 16].rstrip(b'\0').decode()
                    self.sections[name] = struct.unpack_from('<QQI', data, s + 32)
            elif command == 0x80000028:                     # LC_MAIN
                self.stack = struct.unpack_from('<2Q', data, off + 8)[1]
            off += size

    def position(self, address):
        for start, length, file in self.segments:
            if start <= address < start + length:
                return file + address - start
        return None

    def type_name(self, address):
        """App 自己的型別叫什麼（系統的型別這裡讀不到名字）"""
        p = self.position(address)
        if p is None:
            return None
        flags, _, name = struct.unpack_from('<Iii', self.data, p)
        if flags & 31 not in (3, 16, 17, 18):
            return None
        p += 8 + name
        return self.data[p:self.data.index(b'\0', p)].decode('utf-8', 'replace')


def types(image):
    """每一個型別：最深幾層、裡面有哪些 App 自己的型別"""
    address, length, start = image.sections['__swift5_typeref']
    b = image.data[start:start + length]
    i = depth = deepest = 0
    names, some = [], False
    while i < len(b):
        c = b[i]
        if c == 0:                                          # 一個型別的名稱到這裡結束
            if some:
                yield deepest, names
            i, depth, deepest, names, some = i + 1, 0, 0, [], False
            continue
        some = True
        if 1 <= c <= 0x17:                                  # 後面 4 個位元組指到型別的說明
            if c == 1:
                name = image.type_name(address + i + 1 + struct.unpack_from('<i', b, i + 1)[0])
                if name:
                    names.append(name)
            i += 5
        elif 0x18 <= c <= 0x1f:
            i += 9
        elif c == 0x79:                                     # y：裡面再包一層
            depth += 1
            deepest = max(deepest, depth)
            i += 1
        else:                                               # G、Qo：收掉一層
            if (c == 0x47 or b[i:i + 2] == b'Qo') and depth > 0:
                depth -= 1
            i += 1


def main():
    args, limit, files = sys.argv[1:], 0, []
    while args:
        a = args.pop(0)
        if a == '--limit':
            limit = int(args.pop(0))
        else:
            files.append(a)
    if not files:
        raise SystemExit(__doc__)
    bad = False
    for path in files:
        image = Image(load(path))
        found = {}
        for n, names in types(image):
            key = tuple(dict.fromkeys(names))[:9]
            found[key] = max(found.get(key, 0), n)
        top = sorted(found.items(), key=lambda row: -row[1])
        if not top:
            raise SystemExit('讀不到型別的名稱（編譯設定變了？），沒辦法檢查')
        stack = f'{image.stack // 1024} KB' if image.stack else '沒寫（iPad 給 1008 KB）'
        print(f"{path.split('/')[-1]}：型別最深 {top[0][1]} 層；主執行緒的堆疊 {stack}")
        for key, n in top[:SHOW]:
            print(f"   {n} 層：{'、'.join(key) or '（沒有 App 自己的型別）'}")
        if limit and top[0][1] > limit:
            bad = True
            print(f"不對：型別包了 {top[0][1]} 層，超過 {limit} 層，iPad 上一打開那個畫面可能就閃退；把那個 body 拆開（看 tools/typedepth.py 開頭）")
    raise SystemExit(1 if bad else 0)


if __name__ == '__main__':
    main()
