import Foundation
// 用 App 裡那份假的 Notion（Sources/NotionFake.swift）走一遍：分批、只看最近改過的、關聯分頁、錯誤、25 篇內文轉換、新舊比較
final class Score: @unchecked Sendable { var bad = 0 }
let score = Score()
func ck(_ ok: Bool, _ s: String) { if !ok { score.bad += 1 }; print((ok ? "✅ " : "❌ ") + s) }
func err(_ f: () async throws -> Void) async -> NotionError? { do { try await f(); return nil } catch { return error as? NotionError ?? .other("\(error)") } }
let fake = NotionFake(NotionFake.ideas, batch: 10)
fake.delay = 0.001
final class Waits: @unchecked Sendable { var said: [Int] = []; let lock = NSLock() }
let waits = Waits()
let c = NotionClient(key: "test", transport: fake.transport, onWait: { n in waits.lock.withLock { waits.said.append(n) } }, sleep: { _ in try await Task.sleep(nanoseconds: 1_000_000) })
let list = try await c.sources()
ck(list.map(\.name) == ["想法", "讀書紀錄", "考古題"] && list[0].shown == "💡 想法" && list[2].icon == nil, "三個資料庫")
let (s, f) = try await c.open(NotionFake.source)
ck(s.name == "想法" && f.prefix(4).map(\.name) == ["想法", "主題", "類型", "講過了"] && Set(f.map(\.name)) == ["想法", "主題", "類型", "講過了", "相關", "被誰相關", "一句話", "寫的時間"], "欄位 \(f.map(\.name))")
ck(f[1].options.count == 5 && f[4].kind == .relation && f[4].target == NotionParse.id(NotionFake.source) && !f[5].isTag, "選項、關聯指到哪裡")
final class Rows: @unchecked Sendable { var r: [NotionRow] = []; var n = 0 }
let all = Rows()
let whole = try await c.rows(of: s.id, fields: f) { all.r += $0; all.n += 1 }
let by = Dictionary(uniqueKeysWithValues: all.r.map { ($0.id, $0) })
func row(_ k: String) -> NotionRow { by[NotionFake.page(k)]! }
ck(whole && all.r.count == 25 && all.n == 3 && all.r.first?.id == NotionFake.page("n2") && all.r.last?.id == NotionFake.page("q1"), "三批共 25 列，新的在前面")
ck(row("q2").title == "$\\delta$ 位能為什麼只有一個束縛態" && row("q2").plain == "\\delta 位能為什麼只有一個束縛態", "標題的公式：\(row("q2").title)")
ck(row("n2").title.isEmpty && row("n1").icon == "🌀" && row("n1").tags[NotionFake.topicField] == nil, "沒有標題、有圖示、沒有主題")
ck(row("q1").first(NotionFake.topicField) == NotionOption(name: "量子力學", color: "blue") && row("q1").tagNames(f, grouped: NotionFake.topicField) == ["問題", "推導"], "主題、其他標籤")
ck(row("q4").tagNames(f, grouped: NotionFake.kindField) == ["量子力學", "重要", "講過了"], "照類型分：第一個標籤是那一群，其他寫在下面 \(row("q4").tagNames(f, grouped: NotionFake.kindField))")
ck(row("q1").links[NotionFake.linkField] == [NotionFake.page("q2")] && row("t1").links[NotionFake.linkField]?.count == 3 && row("t1").more.isEmpty, "關聯")
ck(row("q1").created == "2026-10-03T02:10:00.000Z", "什麼時候寫的")
// 自己連自己的雙向關聯在 Notion 裡是兩個欄位：只看一個（留自己取名的那個），不然每條線都變成互相指
let link = f.first { $0.name == "相關" }!, back = f.first { $0.name == "被誰相關" }!
ck(link.twin == back.id && back.twin == link.id && NotionField.lines(f).map(\.name) == ["相關"], "雙向關聯兩個欄位認得出來是一對，只看「相關」")
ck(row("q4").links[NotionFake.backField] == [NotionFake.page("t1")] && row("q4").links[NotionFake.linkField] == nil, "另一邊的欄位內容是反過來的")
func rel(_ id: String, _ name: String, _ twin: String? = nil) -> NotionField { NotionField(id: id, name: name, kind: .relation, target: "x", twin: twin) }
ck(NotionField.lines([rel("a", "Parent item", "b"), rel("b", "Sub-item", "a")]).map(\.name) == ["Sub-item"]
   && NotionField.lines([rel("a", "上層", "b"), rel("b", "下層", "a")]).map(\.name) == ["下層"], "上層、下層：留下層（箭頭由上往下）")
ck(NotionField.lines([rel("a", "前置"), rel("b", "延伸閱讀")]).count == 2 && NotionField.lines([rel("a", "相關", "a")]).count == 1, "兩個不相干的關聯都要；自己跟自己一對的也留著")
// 文字欄位：放在內文前面；只有一個就不寫欄位名
let n1 = row("n1")
ck(n1.text(f, body: "") == "### 今天上課聽到的：拓樸相變\n老師說**對稱破缺**解釋不了這種相變，要看渦旋（$T_{KT}$ 是什麼？）", "寫在文字欄位的：\(n1.text(f, body: ""))")
ck(row("q1").texts.isEmpty && row("q1").text(f, body: "內文") == "### 位能井變窄會怎樣\n內文", "沒寫的不多東西")
let two = f + [NotionField(id: "src", name: "來源", kind: .text)]
var both = n1
both.texts["src"] = "課本\n第 3 章"
ck(both.text(two, body: "內文") == "### 今天上課聽到的：拓樸相變\n**一句話**　" + n1.texts[NotionFake.noteField]! + "\n\n**來源**\n課本\n第 3 章\n\n內文", "兩個以上的寫欄位名：\(both.text(two, body: "內文"))")
func item(_ s: String, _ look: [String: Any] = [:], href: String? = nil) -> [String: Any] { ["type": "text", "plain_text": s, "annotations": look, "href": href ?? NSNull()] }
ck(NotionParser.prose([item("一 "), item("二", ["bold": true, "color": "yellow_background"]), item("三", ["italic": true, "color": "red"]), item("x=1", ["code": true]),
                       item("課本", href: "https://a.b/c"), item("另一頁", href: "/abc"), item("\n\n\n花了 $5 和 $6\n")])
   == "一 ==**二**==*三*`x=1`[課本](https://a.b/c)[另一頁](https://www.notion.so/abc)\n\n花了 ＄5 和 ＄6", "文字欄位的格式")
// 內文開頭又寫一次標題：不要重複；只是像標題的不動
ck(row("q1").text(f, body: "#### 位能井變窄會怎樣\n內文") == "### 位能井變窄會怎樣\n內文" && row("q1").text(f, body: "#### 位能井\n內文") == "### 位能井變窄會怎樣\n#### 位能井\n內文"
   && row("q1").text(f, body: "#### 位能井變窄會怎樣") == "### 位能井變窄會怎樣", "內文開頭又是標題的只留一次")
// 列裡的欄位編號寫法跟欄位表不一樣（沒編碼過）：用名稱對
let odd: [String: Any] = ["object": "page", "id": "1d3e07ac-5b1f-80c2-9f4e-0000000000aa", "last_edited_time": "2026-12-01T00:00:00.000Z", "properties": [
    "主題": ["id": ":UPp", "type": "select", "select": ["id": "x", "name": "電磁學", "color": "red"]] as [String: Any],
    "相關": ["id": "r|el", "type": "relation", "relation": [["id": "1d3e07ac-5b1f-80c2-9f4e-0000000000bb"]], "has_more": true] as [String: Any]] as [String: Any]]
let same = NotionParse.row(odd, fields: f)
ck(same?.first(NotionFake.topicField)?.name == "電磁學" && same?.links[NotionFake.linkField]?.count == 1 && same?.more == [NotionFake.linkField], "欄位編號寫法不一樣也對得起來")
// 關聯太多：先給一個、另外再拿
fake.relationCap = 1
let few = Rows()
try await c.rows(of: s.id, fields: f) { few.r += $0 }
let t1 = few.r.first { $0.id == NotionFake.page("t1") }!
let full = try await c.links(of: t1.id, field: NotionFake.linkField)
ck(t1.links[NotionFake.linkField]?.count == 1 && t1.more == [NotionFake.linkField] && full == ["q4", "m1", "t2"].map(NotionFake.page), "關聯沒給完 → 分兩頁拿完 \(full.count) 個")
// 只看最近改過的
let before = fake.count("/query")
let recent = Rows()
try await c.rows(of: s.id, fields: f, since: "2026-12-01T00:00:00.000Z") { recent.r += $0 }
ck(fake.count("/query") == before + 1 && recent.r.first?.id == NotionFake.page("n2"), "檢查更新只拿一批（最近改的在前面）")
// 25 篇內文：沒有剩下的標籤、公式成對
var images = 0
for i in NotionFake.ideas {
    let b = try await c.body(of: NotionFake.page(i.key))
    images += b.images
    let left = ["<b>", "</", "<callout", "<toggle", "<br", "```py", "](https://example"].filter { b.text.contains($0) }
    let dollars = b.text.filter { $0 == "$" }.count
    if !left.isEmpty || dollars % 2 != 0 || b.missing != 0 { ck(false, "\(i.key) 轉換後還有 \(left)、\(dollars) 個 $：\n\(b.text)") }
}
ck(images == 2, "25 篇都轉得乾淨，圖片 2 張只算張數")
let q7 = try await c.body(of: NotionFake.page("q7")).text
ck(q7.contains("| 沒有簡併 | $\\langle n|H'|n\\rangle$ |"), "表格裡的公式：\(q7.components(separatedBy: "\n").last ?? "")")
let q5 = try await c.body(of: NotionFake.page("q5")).text
ck(q5.hasPrefix("> 💡 不確定性是狀態本身的性質") && q5.contains("▸ 常見的誤會"), "提示框、收合")
// 出狀況
fake.set("/query", .tooFast(2))
let again = Rows()
try await c.rows(of: s.id, fields: f) { again.r += $0 }
ck(again.r.count == 25 && waits.said.contains(2) && waits.said.last == 0, "太頻繁（429）：照 Retry-After 等，再試就好 \(waits.said)")
fake.set(NotionFake.page("e1"), .hidden)
ck(await err { _ = try await c.body(of: NotionFake.page("e1")) } == .notShared, "沒分享的那一頁")
fake.set("search", .badKey)
ck(await err { _ = try await c.sources() } == .badKey, "金鑰不對")
fake.set("search", .offline)
ck(await err { _ = try await c.sources() } == .offline, "沒有網路")
// 剛改完兩分鐘內的，下次還要再看
let iso = ISO8601DateFormatter(); iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
let now = Date()
ck(NotionParse.settled(iso.string(from: now.addingTimeInterval(-50)), now: now) == "" && NotionParse.settled("2026-10-03T02:10:00.000Z", now: now) == "2026-10-03T02:10:00.000Z", "剛改完兩分鐘內的先不記時間")
// 新舊比較
func shape(_ p: [NotionDiff.Piece]) -> String { p.map { ($0.changed ? "＊" : "－") + $0.text.replacingOccurrences(of: "\n", with: "⏎") }.joined(separator: " ") }
let old = "### 高斯定律\n對稱才好用\n\n$$\\oint E=Q$$\n\n- 球\n- 圓柱"
var d = NotionDiff.split(old, old)
ck(!d.mine.contains { $0.changed } && !d.theirs.contains { $0.changed } && d.mine.count == 1, "一樣的：沒有標底色")
d = NotionDiff.split(old, old.replacingOccurrences(of: "對稱才好用", with: "對稱夠好才好用"))
ck(shape(d.mine) == "－### 高斯定律 ＊對稱才好用 －$$\\oint E=Q$$⏎⏎- 球⏎- 圓柱" && d.theirs.filter(\.changed).map(\.text) == ["對稱夠好才好用"], "改一行：只標那一行 \(shape(d.mine))")
d = NotionDiff.split(old, old + "\n- 平面")
ck(!d.mine.contains { $0.changed } && d.theirs.filter(\.changed).map(\.text) == ["- 平面"], "多一項：只有右邊標")
d = NotionDiff.split("### 表\n| a | b |\n|---|---|\n| 1 | 2 |\n結尾", "### 表\n| a | b |\n|---|---|\n| 1 | 3 |\n結尾")
ck(d.theirs.filter(\.changed).map(\.text) == ["| a | b |\n|---|---|\n| 1 | 3 |"], "表格整個算一段")
d = NotionDiff.split("### 甲", "### 乙\n新的")
ck(d.mine.map(\.changed) == [true] && d.theirs.map(\.text) == ["### 乙\n新的"], "整篇換掉")
print(score.bad == 0 ? "全部通過" : "\(score.bad) 項不對")
