import Foundation
// 概念卡純資料的測試（本機跑：tools/cardtest/run.sh）
nonisolated(unsafe) var bad = 0
func check(_ name: String, _ ok: Bool, _ info: @autoclosure () -> String = "") {
    if !ok { bad += 1; print("✗", name, info()) } else { print("✓", name) }
}
let body = """
能量算符是 $\\hat H=-\\frac{\\hbar^2}{2m}\\nabla^2+V$，對應**總能量**。
同一段第二行

## 性質
- 厄米
- 本徵值是實數
  續行
1. 第一
2. 第二

> 引用
> 第二行

$$
E=\\hbar\\omega

x
$$
$$a=b$$

| a | b |
|---|---|
| 1 | 2 |

```swift
let a = 1

let b = 2
```
![圖說](附件/A/img-1.jpg)
![手寫](附件/A/sketch-1.png)
[工數 第 12 頁](notee://page/11111111-1111-1111-1111-111111111111/22222222-2222-2222-2222-222222222222)
---
尾巴
"""
let b = CardText.blocks(body)
let kinds = b.map { CardText.kind($0) }
check("塊數", b.count == 13, "\(b.count) \(b)")
check("種類", kinds.map { String("\($0)".prefix(4)) } == ["para", "head", "list", "quot", "math", "math", "tabl", "code", "imag", "sket", "link", "rule", "para"], "\(kinds)")
print(kinds.map { String("\($0)".prefix(12)) })
check("接回去再切一樣", CardText.blocks(CardText.join(b)) == b)
for (t, s) in CardText.split(body) {
    let u = Array(body.utf16)
    let n = t.utf16.count
    check("位置 \(s)", String(utf16CodeUnits: Array(u[s ..< s + n]), count: n) == t)
}
var c = NoteCard()
c.title = "能量算符：$E$"
c.tags = ["量子力學", "a, b", "x:y"]
c.body = body
c.extra = ["aliases: [能量]", "cssclass: x"]
c.level = 2
c.created = Date(timeIntervalSince1970: 1_700_000_000)
c.modified = Date(timeIntervalSince1970: 1_700_000_500)
let (d, had) = NoteCard.parse(c.fileText(), file: "x.md", fileDate: Date())
c.file = "x.md"
check("寫出讀回一樣", d == c && had, "\(d)")
let e = NoteCard.parse("沒有檔頭的內文\n第二行", file: "外面來的.md", fileDate: Date())
check("沒有檔頭", e.card.title == "外面來的" && e.card.body == "沒有檔頭的內文\n第二行" && !e.hadID)
let f = NoteCard.parse("---\ntags:\n  - 甲\n  - 乙\nfoo: bar\n---\n# 標題\n\n內文", file: "f.md", fileDate: Date())
check("一行一個的標籤", f.card.tags == ["甲", "乙"] && f.card.extra == ["foo: bar"] && f.card.title == "標題" && f.card.body == "內文", "\(f)")
let r = CardText.runs("普通**粗==標==體**尾 `a**b` $x*y*z$ [連](http://a) ~~刪~~ 3*4=12 a * b")
print(r.map { "\($0.text)|\($0.style.rawValue)" })
check("行內", r.first?.text == "普通" && r[1] == .init(text: "粗", style: .bold) && r[2] == .init(text: "標", style: [.bold, .mark]) && r.contains(.init(text: "a**b", style: .code)))
let src = "a**粗**b ==螢== [t](u) \\*x `c` **沒關"
check("保留記號＝原文", CardText.runs(src, keepSyntax: true).map { $0.text }.joined() == src)
check("接條列", CardText.continuation(of: "  3. 甲") == "  4. " && CardText.continuation(of: "- [x] 做") == "- [ ] " && CardText.continuation(of: "> a") == "> " && CardText.continuation(of: "abc") == nil)
check("空項目", CardText.isEmptyItem("- ") && CardText.isEmptyItem("2. ") && CardText.isEmptyItem("- [ ] ") && !CardText.isEmptyItem("- a"))
var p = CardPlace(card: UUID())
p.color = 3; p.titleOnly = true; p.fixedHeight = true; p.fullHeight = 320; p.version = 1_700_000_500_123
check("白板記法", CardPlace(p.url) == p && CardPlace("htmlcard:abc") == nil, p.url)
let s = CardSource(notebook: UUID(), page: UUID())
check("出處", CardSource(s.url) == s)
check("搜尋", c.matches("量子 厄米") && !c.matches("量子 電磁"))
check("檔名", NoteCard.fileStem(" a/b:c ") == "a／b：c" && NoteCard.fileStem("") == "未命名卡片")
check("打到一半的式子不會切", CardText.blocks("$$\na\n\nb").count == 1)
check("水平線不是條列", CardText.kind("---") == .rule && CardText.kind("- a") == .list && CardText.kind("**粗** a") == .paragraph)
print(CardText.plain(body))
let tb = CardText.titleAndBody("### ==歸一化==\n\n$\\int|\\psi|^2=1$")
check("文字方塊變卡片：標題", tb.title == "歸一化" && tb.body == "$\\int|\\psi|^2=1$", "\(tb)")
check("一長段：標題留空", CardText.titleAndBody(String(repeating: "很長", count: 30)).title == "" && CardText.titleAndBody("- a\n- b").body == "- a\n- b")
func R(_ a: Int, _ b: Int) -> NSRange { NSRange(location: a, length: b) }
var w = CardEdit.wrap("甲乙丙", R(1, 1), "**")
check("加粗", w.text == "甲**乙**丙" && w.range == R(3, 1))
w = CardEdit.wrap(w.text, w.range, "**")
check("再按一次拿掉", w.text == "甲乙丙" && w.range == R(1, 1))
w = CardEdit.wrap("甲", R(1, 0), "==")
check("沒選字放一對", w.text == "甲====" && w.range == R(3, 0))
var l = CardEdit.toggleList("a\nb\nc", R(0, 3), .number)
check("編號", l.text == "1. a\n2. b\nc", l.text)
l = CardEdit.toggleList(l.text, l.range, .bullet)
check("編號換點", l.text == "- a\n- b\nc", l.text)
l = CardEdit.toggleList(l.text, l.range, .bullet)
check("再按拿掉", l.text == "a\nb\nc", l.text)
check("標題", CardEdit.heading("- a", R(3, 0), 2).text == "## a" && CardEdit.heading("## a", R(4, 0), 0).text == "a")
check("縮排", CardEdit.indent("- a\n- b", R(6, 0), out: false).text == "- a\n    - b" && CardEdit.indent("    - b", R(6, 0), out: true).text == "- b")
check("補收尾", CardEdit.closed("```c\nint a;") == "```c\nint a;\n```" && CardEdit.closed("$$\na") == "$$\na\n$$" && CardEdit.closed("$$a$$") == "$$a$$" && CardEdit.closed("```\na\n```") == "```\na\n```" && CardEdit.closed("```") == "```\n```")
if case .newline(let x) = CardEdit.onReturn("- a", R(3, 0)) { check("條列換行", x == "- ") } else { check("條列換行", false) }
if case .split(let a, let b) = CardEdit.onReturn("- a\n- \n- c", R(6, 0)) { check("空項目結束條列", a == "- a" && b == "- c", "\(a)|\(b)") } else { check("空項目結束條列", false) }
if case .split(let a, let b) = CardEdit.onReturn("甲乙", R(1, 0)) { check("段落分開", a == "甲" && b == "乙") } else { check("段落分開", false) }
if case .replace(let a, let k) = CardEdit.onReturn("$$", R(2, 0)) { check("式子補好", a == "$$\n\n$$" && k == 3) } else { check("式子補好", false) }
check("退格拿掉記號", CardEdit.markerBefore("a\n- [ ] b", caret: 8) == R(2, 6) && CardEdit.markerBefore("## a", caret: 3) == R(0, 3) && CardEdit.markerBefore("- a", caret: 3) == nil)
// 速度：1000 張 2000 字的卡片
let big = c.fileText() + String(repeating: "\n\n這是一段**文字**，介紹算符的性質和 $x$ 的關係。", count: 60)
let t0 = Date()
for _ in 0 ..< 200 { _ = NoteCard.parse(big, file: "a", fileDate: Date()) }
let t1 = Date()
for _ in 0 ..< 200 { _ = CardText.blocks(big) }
print("讀 200 張", Int(t1.timeIntervalSince(t0) * 1000), "ms；切塊 200 張", Int(Date().timeIntervalSince(t1) * 1000), "ms（沒最佳化）")
print(bad == 0 ? "全部通過" : "失敗 \(bad) 項")
