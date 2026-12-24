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
ck(s.name == "想法" && f.map(\.name) == ["想法", "主題", "類型", "講過了", "相關", "寫的時間"], "欄位 \(f.map(\.name))")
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
