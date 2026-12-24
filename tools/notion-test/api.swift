import Foundation
// 假的 Notion：回應照官方文件的格式
final class Box: @unchecked Sendable { var log: [String] = []; var waits: [Double] = []; var n = 0; let lock = NSLock()
  func add(_ s: String) { lock.lock(); log.append(s); lock.unlock() } }
let box = Box()
func J(_ s: String) -> Data { Data(s.utf8) }
func rt(_ s: String) -> String { "{\"type\":\"text\",\"text\":{\"content\":\"\(s)\",\"link\":null},\"annotations\":{\"bold\":false,\"italic\":false,\"strikethrough\":false,\"underline\":false,\"code\":false,\"color\":\"default\"},\"plain_text\":\"\(s)\",\"href\":null}" }
let src = """
{"object":"data_source","id":"248104cd-477e-80af-bc30-000bd28de8f9","title":[\(rt("想法"))],"description":[],"parent":{"type":"database_id","database_id":"248104cd-477e-80fd-b757-e945d38000bd"},"in_trash":false,"icon":{"type":"emoji","emoji":"💡"},"url":"https://www.notion.so/x","properties":{
"Name":{"id":"title","name":"Name","description":null,"type":"title","title":{}},
"科目":{"id":"f%5C%5C%3Ap","name":"科目","description":null,"type":"select","select":{"options":[{"id":"1","name":"量子","color":"blue","description":null},{"id":"2","name":"電磁","color":"red","description":null}]}},
"標籤":{"id":"tags","name":"標籤","description":null,"type":"multi_select","multi_select":{"options":[{"id":"3","name":"重要","color":"yellow","description":null}]}},
"狀態":{"id":"stat","name":"狀態","description":null,"type":"status","status":{"default_option":"未開始","options":[{"id":"4","name":"未開始","color":"default","description":null}],"groups":[]}},
"看過":{"id":"done","name":"看過","description":null,"type":"checkbox","checkbox":{}},
"相關":{"id":"rel_","name":"相關","description":null,"type":"relation","relation":{"database_id":"a","data_source_id":"248104cd-477e-80af-bc30-000bd28de8f9","limit":null,"type":"dual_property","dual_property":{"synced_property_id":"x","synced_property_name":"y"}}},
"日期":{"id":"dueD","name":"日期","description":null,"type":"date","date":{}}}}
"""
func page(_ i: Int) -> String { """
{"object":"page","id":"dd456007-6c66-4bba-957e-ea501dcda3\(String(format:"%02d",i))","created_time":"2026-09-01T09:00:00.000Z","last_edited_time":"2026-09-04T14:30:00.000Z","in_trash":false,"is_archived":false,"is_locked":false,"url":"https://www.notion.so/p\(i)","public_url":null,"parent":{"type":"data_source_id","data_source_id":"x","database_id":"y"},"icon":null,"cover":null,"properties":{
"Name":{"id":"title","type":"title","title":[\(rt("想法 \(i) ")),{"type":"equation","equation":{"expression":"E = mc^2"},"annotations":{},"plain_text":"E = mc^2","href":null}]},
"科目":{"id":"f%5C%5C%3Ap","type":"select","select":\(i % 3 == 0 ? "null" : "{\"id\":\"1\",\"name\":\"量子\",\"color\":\"blue\"}")},
"標籤":{"id":"tags","type":"multi_select","multi_select":[{"id":"3","name":"重要","color":"yellow"},{"id":"9","name":"複習","color":"pink"}]},
"狀態":{"id":"stat","type":"status","status":null},
"看過":{"id":"done","type":"checkbox","checkbox":\(i % 2 == 0)},
"相關":{"id":"rel_","type":"relation","relation":[{"id":"dd456007-6c66-4bba-957e-ea501dcda300"}],"has_more":\(i == 1)}}}
""" }
let fake: NotionClient.Transport = { r in
  let u = r.url!.absoluteString; box.add((r.httpMethod ?? "") + " " + u + " " + (r.httpBody.map { String(data: $0, encoding: .utf8)! } ?? ""))
  func ok(_ s: String, _ code: Int = 200, _ h: [String:String] = [:]) -> (Data, HTTPURLResponse) { (J(s), HTTPURLResponse(url: r.url!, statusCode: code, httpVersion: nil, headerFields: h)!) }
  guard r.value(forHTTPHeaderField: "Authorization") == "Bearer good", r.value(forHTTPHeaderField: "Notion-Version") == "2026-12-01" else { return ok("{\"object\":\"error\",\"status\":401,\"code\":\"unauthorized\",\"message\":\"API token is invalid.\"}", 401) }
  let body = r.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
  if u.hasSuffix("/v1/search") { return ok("{\"type\":\"page_or_data_source\",\"page_or_data_source\":{},\"object\":\"list\",\"next_cursor\":null,\"has_more\":false,\"results\":[\(src)]}") }
  if u.contains("/data_sources/") && u.contains("/query") {
    let n = box.lock.withLock { box.n += 1; return box.n }
    if n == 1 { return ok("{\"object\":\"error\",\"status\":429,\"code\":\"rate_limited\",\"message\":\"x\",\"additional_data\":{\"rate_limit_reason\":\"public_api_endpoint_rate_limit\",\"retry_after\":\"3\"}}", 429, ["Retry-After":"3"]) }
    let second = body["start_cursor"] as? String == "c2"
    let items = (second ? 3..<5 : 0..<3).map(page).joined(separator: ",")
    return ok("{\"object\":\"list\",\"results\":[\(items)],\"next_cursor\":\(second ? "null" : "\"c2\""),\"has_more\":\(!second),\"type\":\"page_or_data_source\"}") }
  if u.contains("/data_sources/") { return u.contains("nope") ? ok("{\"object\":\"error\",\"status\":404,\"code\":\"object_not_found\",\"message\":\"x\"}", 404) : ok(src) }
  if u.contains("/markdown") { return ok("{\"object\":\"page_markdown\",\"id\":\"x\",\"markdown\":\"內文 <b>粗</b>\\n\\n$$\\nx=1\\n$$\\n\\n![](https://a)\",\"truncated\":false,\"unknown_block_ids\":[]}") }
  if u.contains("/properties/rel_") { let second = u.contains("start_cursor=n2"); return ok("{\"object\":\"list\",\"results\":[{\"object\":\"property_item\",\"type\":\"relation\",\"relation\":{\"id\":\"AA-\(second ? 2 : 1)\"}}],\"next_cursor\":\(second ? "null" : "\"n2\""),\"has_more\":\(!second),\"type\":\"property_item\"}") }
  return ok("{\"object\":\"error\",\"status\":400,\"code\":\"validation_error\",\"message\":\"body failed\"}", 400)
}
final class Score: @unchecked Sendable { var bad = 0 }
let score = Score()
func ck(_ ok: Bool, _ s: String) { if !ok { score.bad += 1 }; print((ok ? "✅ " : "❌ ") + s) }
let c = NotionClient(key: "good", transport: fake, onWait: { box.add("等 \($0)") }, sleep: { s in box.lock.withLock { box.waits.append(s) } })
let s = try await c.sources()
ck(s.count == 1 && s[0].name == "想法" && s[0].icon == "💡", "資料庫清單")
let f = try await c.fields(of: s[0].id)
ck(f.map(\.name) == ["Name", "科目", "標籤", "狀態", "看過", "相關", "日期"], "欄位順序 \(f.map(\.name))")
ck(f[1].options.map(\.color) == ["blue", "red"] && f[5].target == "248104cd477e80afbc30000bd28de8f9" && f[4].options.map(\.name) == ["看過", "沒有看過"], "選項、關聯、勾選")
final class Rows: @unchecked Sendable { var r: [NotionRow] = []; var pages = 0 }
let rows = Rows()
try await c.rows(of: s[0].id, fields: f) { rows.r += $0; rows.pages += 1 }
ck(rows.r.count == 5 && rows.pages == 2, "兩頁共 5 列（\(rows.r.count)）")
ck(rows.r[1].title == "想法 1 $E = mc^2$" && rows.r[1].plain == "想法 1 E = mc^2" && rows.r[1].id == "dd4560076c664bba957eea501dcda301", "標題有公式：\(rows.r[1].title)")
ck(rows.r[0].first("f%5C%5C%3Ap") == nil && rows.r[1].first("f%5C%5C%3Ap")?.name == "量子", "沒有標籤是空的")
ck(rows.r[1].tagNames(f, grouped: "tags") == ["量子", "複習"] && rows.r[2].tagNames(f, grouped: "tags") == ["量子", "複習", "看過"], "其他標籤（沒打勾的不寫）\(rows.r[1].tagNames(f, grouped: "tags"))")
ck(rows.r[1].more == ["rel_"] && rows.r[2].more.isEmpty, "關聯太多要再拿")
ck(box.waits.contains { $0 >= 3 } && box.log.contains("等 3") && box.log.contains("等 0"), "429 照 Retry-After 等再重試 \(box.waits)")
let q = box.log.first { $0.contains("/query") } ?? ""
ck(q.contains("filter_properties=f%5C%5C%3Ap&") && !q.contains("%255C") && !q.contains("dueD"), "欄位編號沒有編碼兩次、不要的欄位不拿：\(q.prefix(230))")
let l = try await c.links(of: rows.r[1].id, field: "rel_")
ck(l == ["aa1", "aa2"], "關聯分頁 \(l)")
let b = try await c.body(of: rows.r[1].id)
ck(b.text == "內文 **粗**\n\n$$x=1$$" && b.images == 1, "內文 \(b)")
@MainActor func err(_ f: () async throws -> Void) async -> NotionError? { do { try await f(); return nil } catch { return error as? NotionError } }
ck(await err { _ = try await NotionClient(key: "bad", transport: fake).sources() } == .badKey, "金鑰錯")
ck(await err { _ = try await NotionClient(key: "", transport: fake).sources() } == .noKey, "沒有金鑰")
ck(await err { _ = try await c.fields(of: "nope") } == .notShared, "沒分享")
let off = NotionClient(key: "good", transport: { _ in throw URLError(.notConnectedToInternet) }, sleep: { _ in })
ck(await err { _ = try await off.sources() } == .offline, "沒網路")
let busy = NotionClient(key: "good", transport: { r in (Data("{}".utf8), HTTPURLResponse(url: r.url!, statusCode: 529, httpVersion: nil, headerFields: ["Retry-After": "1"])!) }, sleep: { _ in })
ck(await err { _ = try await busy.sources() } == .busy(1), "一直忙線會放棄")
// 限速：一次送 200 個（時鐘是假的），每分鐘不超過 170，兩次之間排開 0.4 秒
let many = Box()
let fast = NotionClient(key: "good", transport: { r in many.add("x"); return (Data("{\"markdown\":\"a\"}".utf8), HTTPURLResponse(url: r.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!) }, sleep: { s in many.lock.withLock { many.waits.append(s) } })
await withTaskGroup(of: Void.self) { g in for i in 0..<200 { g.addTask { _ = try? await fast.body(of: "\(i)") } } }
ck(many.log.count == 200 && many.waits.contains { $0 > 60 }, "一次 200 個：都有送出去，後面的排到一分鐘以後（最長等 \(Int(many.waits.max() ?? 0)) 秒）")
// 真的時鐘：6 個一起要，也是一個一個隔 0.4 秒送出去
final class Times: @unchecked Sendable { var t: [Date] = []; let lock = NSLock() }
let times = Times()
let real = NotionClient(key: "good", transport: { r in times.lock.withLock { times.t.append(Date()) }; return (Data("{\"markdown\":\"a\"}".utf8), HTTPURLResponse(url: r.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!) })
await withTaskGroup(of: Void.self) { g in for i in 0..<6 { g.addTask { _ = try? await real.body(of: "\(i)") } } }
let gaps = zip(times.t.dropFirst(), times.t).map { $0.timeIntervalSince($1) }
ck(gaps.count == 5 && gaps.allSatisfy { $0 > 0.3 } && gaps.reduce(0, +) > 1.95, "真的時鐘：間隔 " + gaps.map { String(format: "%.2f", $0) }.joined(separator: "、") + " 秒")
ck(NotionKey.clean(" \"ntn_abc\"\n") == "ntn_abc" && NotionKey.looksRight("ntn_123456789012345678901234") && !NotionKey.looksRight("https://www.notion.so/abcdefghijklmnop"), "貼金鑰")
print(score.bad == 0 ? "全部通過" : "\(score.bad) 項不對")
