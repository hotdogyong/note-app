import Foundation
import Security

// NotionAPI.swift：跟 Notion 拿資料（Notion 匯入分支）。只有讀，不會改 Notion 裡的任何東西
// 照官方文件寫的（2026-12-24 看的，Notion-Version 2026-12-01）：
//   找資料庫   POST /v1/search                         reference/post-search
//   欄位       GET  /v1/data_sources/{id}              reference/data-source
//   一列一列   POST /v1/data_sources/{id}/query        reference/query-a-data-source（一次 100 列）
//   內文       GET  /v1/pages/{id}/markdown            reference/retrieve-page-markdown
//   關聯       GET  /v1/pages/{id}/properties/{欄位}   一列超過 25 個關聯時
// 次數限制（reference/request-limits）：免費版每個連線 60 秒 180 次、查資料庫每秒約 3 次，超過會回 429 和要等幾秒
//   → 這裡一律排隊，兩次之間至少隔 0.4 秒（每秒最多 2.5 次）
//
// 跟網路要資料的那一段（Transport）可以換掉：自動測試給它假的回應，格式跟官方文件一樣，不用真的連 Notion

/// Notion 的金鑰：只放在這台 iPad 的鑰匙圈。不存進資料夾、不進備份、不進 repo；Mac 連進來也沒有讀它的指令
enum NotionKey {
    private static let service = "com.yuan.noteapp.notion"
    private static let account = "token"

    private static var base: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    /// 存好回傳 nil；存不進去回傳要跟使用者說的話
    static func save(_ value: String) -> String? {
        SecItemDelete(base as CFDictionary)
        var add = base
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly     // 不會跟著備份、換機搬走
        let status = SecItemAdd(add as CFDictionary, nil)
        return status == errSecSuccess ? nil : "鑰匙圈存不進去（錯誤 \(status)），金鑰沒有存起來"
    }

    static func load() -> String? {
        var q = base
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data,
              let s = String(data: d, encoding: .utf8), !s.isEmpty else { return nil }
        return s
    }

    static func delete() { SecItemDelete(base as CFDictionary) }

    /// 貼進來的金鑰：前後的空白、換行、引號拿掉
    static func clean(_ s: String) -> String {
        s.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'「」")))
    }

    /// 看起來像不像金鑰（貼錯東西時先擋下來）
    static func looksRight(_ s: String) -> Bool {
        s.count >= 20 && s.count < 300 && s.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }
    }
}

enum NotionError: Error, Equatable, Sendable {
    case noKey
    case badKey
    case noPermission            // 連線沒有「讀取內容」
    case notShared               // 找不到，或沒有把它加進連線
    case busy(Int)               // 太頻繁，要等幾秒
    case offline
    case other(String)

    var text: String {
        switch self {
        case .noKey: return "還沒設定 Notion 金鑰"
        case .badKey: return "Notion 說金鑰不對。到 Notion 開發者頁面這個連線的 Configuration 重新複製一次再貼上"
        case .noPermission: return "這個連線不能讀內容。到 Notion 開發者頁面這個連線的 Configuration，把 Read content 打開"
        case .notShared: return "讀不到：這個資料庫還沒有加進連線（或已經刪掉了）。到連線的 Content access → Edit access 把它勾起來"
        case .busy(let s): return s > 0 ? "Notion 說太頻繁了，要等 \(s) 秒，過一下再試" : "Notion 現在太忙，過一下再試"
        case .offline: return "連不到 Notion，看看 iPad 有沒有網路"
        case .other(let m): return m
        }
    }
}

/// 一個資料庫（Notion 現在叫 data source）
struct NotionSource: Identifiable, Hashable, Codable, Sendable {
    var id: String
    var name: String
    var icon: String?            // 只有表情符號的才留
    var url: String?

    var shown: String { (icon.map { $0 + " " } ?? "") + name }
}

struct NotionOption: Hashable, Codable, Sendable {
    var name: String
    var color: String            // default、gray、brown、orange、yellow、green、blue、purple、pink、red
}

struct NotionField: Identifiable, Hashable, Sendable {
    enum Kind: String, Hashable, Sendable { case title, select, multi, status, checkbox, relation, text, other }
    var id: String               // Notion 已經編碼過的欄位編號，照原樣用
    var name: String
    var kind: Kind
    var options: [NotionOption] = []
    var target: String?          // relation 指到哪個資料庫
    var twin: String?            // 同一個資料庫的雙向關聯：另一邊的欄位編號

    /// 可以拿來分群、篩選
    var isTag: Bool { kind == .select || kind == .multi || kind == .status || kind == .checkbox }

    /// 要畫成線的關聯欄位。同一個資料庫的雙向關聯在 Notion 裡是兩個欄位（例如「上層」「下層」），
    /// 內容一樣只是反過來 → 只看一個，不然每條線都變成互相指。留哪一個：不是「上層」的（箭頭由上往下）、名字比較短的（自動多出來的那個名字比較長）
    static func lines(_ fields: [NotionField]) -> [NotionField] {
        let up = ["parent", "上層", "父", "母"]
        let list = fields.enumerated().filter { $0.element.kind == .relation }.sorted { a, b in
            func rank(_ f: (offset: Int, element: NotionField)) -> (Int, Int, Int) {
                let name = f.element.name.lowercased()
                return (up.contains { name.contains($0) } ? 1 : 0, name.count, f.offset)
            }
            return rank(a) < rank(b)
        }
        var out: [NotionField] = []
        for (_, f) in list where !out.contains(where: { $0.id == f.twin || $0.twin == f.id }) { out.append(f) }
        return out
    }
}

/// 一列＝一個想法（還沒有內文）
struct NotionRow: Identifiable, Hashable, Sendable {
    var id: String               // 沒有連字號的小寫
    var url: String?
    var created = ""             // 建立的時間（ISO）：上次匯入之後才寫的想法，再打開面板時先勾起來
    var edited: String           // ISO 時間，直接比字串就知道新舊
    var title: String            // 放進方塊用的（公式是 $…$）
    var plain: String            // 清單、搜尋用
    var icon: String?
    var tags: [String: [NotionOption]] = [:]     // 欄位編號 → 選到的
    var links: [String: [String]] = [:]          // relation 欄位編號 → 指到的頁面
    var more: Set<String> = []                   // 關聯太多、要另外再拿的欄位
    var texts: [String: String] = [:]            // 文字欄位（例如「說明」）寫的東西，已經換成方塊的格式

    /// 方塊裡的字：標題、資料庫的文字欄位、頁面內文。
    /// 有人把想法直接寫在文字欄位裡、頁面是空的 → 沒帶就只剩標題。只有一個文字欄位就不寫欄位名
    func text(_ fields: [NotionField], body: String) -> String {
        let list = fields.filter { $0.kind == .text }
        var parts = list.compactMap { f -> String? in
            guard let t = texts[f.id], !t.isEmpty else { return nil }
            return list.count == 1 ? t : "**" + NotionText.plain(f.name) + "**" + (t.contains("\n") ? "\n" : "　") + t
        }
        let rest = NotionText.withoutTitle(body, title: title)
        if !rest.isEmpty { parts.append(rest) }
        return NotionText.compose(title: title, body: parts.joined(separator: "\n\n"))
    }

    /// 某個欄位的第一個標籤（放哪一群）
    func first(_ field: String) -> NotionOption? { tags[field]?.first }

    /// 全部標籤，照欄位順序；leaving：已經拿來分群的那個不用再寫
    func tagNames(_ fields: [NotionField], grouped field: String? = nil) -> [String] {
        var out: [String] = []
        for f in fields where f.isTag {
            var list = tags[f.id] ?? []
            if f.id == field, !list.isEmpty { list.removeFirst() }
            if f.kind == .checkbox, list.first == f.options.last { continue }     // 沒打勾的不用寫
            for t in list where !out.contains(t.name) { out.append(t.name) }
        }
        return out
    }
}

struct NotionBody: Equatable, Sendable {
    var text: String
    var images: Int
    var missing: Int
}

// MARK: - 連線

actor NotionClient {
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    static let version = "2026-12-01"
    static let perMinute = 170               // 官方上限 180，留一點
    static let gap = 0.4                     // 兩次之間至少隔幾秒（查資料庫官方上限每秒約 3 次）

    private let key: String
    private let transport: Transport
    private let onWait: (@Sendable (Int) -> Void)?       // Notion 叫我們等幾秒（0＝等完了）
    private let clock: @Sendable (Double) async throws -> Void
    private var sent: [Date] = []
    private var slot = Date.distantPast      // 下一次最早什麼時候可以送
    private var pauseUntil = Date.distantPast

    init(key: String, transport: @escaping Transport = NotionClient.network, onWait: (@Sendable (Int) -> Void)? = nil,
         sleep: @escaping @Sendable (Double) async throws -> Void = { try await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) }) {
        self.key = key
        self.transport = transport
        self.onWait = onWait
        clock = sleep
    }

    /// 不留快取、不留 cookie：系統共用的那個會把整個請求（連金鑰）寫進快取檔
    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.urlCache = nil
        c.httpCookieStorage = nil
        c.httpShouldSetCookies = false
        return URLSession(configuration: c)
    }()

    static let network: Transport = { request in
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw NotionError.other("Notion 的回應看不懂") }
        return (data, http)
    }

    // MARK: 拿資料

    /// 加進這個連線的資料庫（最近改過的在前面）
    func sources() async throws -> [NotionSource] {
        var out: [NotionSource] = []
        var cursor: String?
        repeat {
            var body: [String: Any] = ["filter": ["property": "object", "value": "data_source"],
                                       "sort": ["timestamp": "last_edited_time", "direction": "descending"],
                                       "page_size": 100]
            if let c = cursor { body["start_cursor"] = c }
            let page = try NotionParse.list(try await send("POST", "search", body: body), NotionParse.source)
            out += page.items.filter { s in !out.contains { $0.id == s.id } }
            cursor = page.next
        } while cursor != nil && out.count < 500
        return out
    }

    func fields(of source: String) async throws -> [NotionField] {
        try NotionParse.fields(try await send("GET", "data_sources/" + source))
    }

    /// 記住的那個資料庫：名字、圖示和欄位（同一次就拿得到）
    func open(_ id: String) async throws -> (source: NotionSource, fields: [NotionField]) {
        let data = try await send("GET", "data_sources/" + id)
        guard let d = NotionParse.object(data), let s = NotionParse.source(d) else { throw NotionError.notShared }     // 丟進垃圾桶的也算讀不到
        return (s, try NotionParse.fields(data))
    }

    /// 全部的列（一次 100 列，每拿到一批就通知一次）。新增的在前面。
    /// since：只要這個時間之後改過的（最近改的在前面，看到更舊的就停；檢查更新用，不用整個資料庫都拿）。
    /// 回傳 false＝超過 Notion 一次能給的 10,000 列，後面的沒有拿到
    @discardableResult
    func rows(of source: String, fields: [NotionField], since: String? = nil, page got: @escaping @Sendable ([NotionRow]) async -> Void) async throws -> Bool {
        // 2026-12-01 版起不說要哪些欄位就只給標題；欄位編號已經編碼過，照原樣放
        let wanted = fields.filter { $0.kind != .other }.prefix(60)
        let query = wanted.map { "filter_properties=" + Self.queryValue($0.id) }.joined(separator: "&")
        var cursor: String?
        var whole = true
        repeat {
            var body: [String: Any] = ["page_size": 100, "sorts": [["timestamp": since == nil ? "created_time" : "last_edited_time", "direction": "descending"]]]
            if let c = cursor { body["start_cursor"] = c }
            let data = try await send("POST", "data_sources/" + source + "/query", query: query, body: body)
            let page = try NotionParse.list(data) { NotionParse.row($0, fields: fields) }
            if NotionParse.incomplete(data) { whole = false }
            await got(page.items)
            cursor = page.next
            if let since, let last = page.items.last, last.edited < since { break }
        } while cursor != nil
        return whole
    }

    /// 一頁的內文，換成 App 的 Markdown。太長、Notion 沒一次給完的不再追（App 本來就只帶前面一段）
    func body(of page: String) async throws -> NotionBody {
        let data = try await send("GET", "pages/" + page + "/markdown", query: "markdown_version=v2")
        guard let d = NotionParse.object(data), let md = d["markdown"] as? String else { throw NotionError.other("Notion 的內文看不懂") }
        let r = NotionText.convert(md)
        return NotionBody(text: r.text, images: r.images, missing: r.missing)
    }

    /// 一列的關聯超過 25 個：一次 100 個拿完
    func links(of page: String, field: String) async throws -> [String] {
        var out: [String] = []
        var cursor: String?
        repeat {
            let q = "page_size=100" + (cursor.map { "&start_cursor=" + Self.queryValue($0) } ?? "")
            let part = try NotionParse.list(try await send("GET", "pages/" + page + "/properties/" + Self.queryValue(field), query: q)) { item in
                ((item["relation"] as? [String: Any])?["id"] as? String).map(NotionParse.id)
            }
            out += part.items
            cursor = part.next
        } while cursor != nil && out.count < 2000
        return out
    }

    // MARK: 送出去

    private static func queryValue(_ s: String) -> String {
        // 已經是 %5C 這種的不要再編碼一次；真的有不能放在網址裡的字才編碼
        let ok = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~%")
        return s.unicodeScalars.allSatisfy(ok.contains) ? s : (s.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")) ?? s)
    }

    private func send(_ method: String, _ path: String, query: String = "", body: [String: Any]? = nil) async throws -> Data {
        guard !key.isEmpty else { throw NotionError.noKey }
        guard let url = URL(string: "https://api.notion.com/v1/" + path + (query.isEmpty ? "" : "?" + query)) else { throw NotionError.other("網址不對：\(path)") }
        var request = URLRequest(url: url, timeoutInterval: 65)            // Notion 一次最久 60 秒
        request.httpMethod = method
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        request.setValue(Self.version, forHTTPHeaderField: "Notion-Version")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        var tries = 0
        while true {
            try await turn()
            let answer: (Data, HTTPURLResponse)
            do {
                answer = try await transport(request)
            } catch let e as NotionError {
                throw e
            } catch {
                if Task.isCancelled || (error as? URLError)?.code == .cancelled { throw CancellationError() }
                let again: [URLError.Code] = [.timedOut, .networkConnectionLost, .cannotConnectToHost]
                if let code = (error as? URLError)?.code, again.contains(code), tries < 2 {
                    tries += 1
                    try await clock(Double(tries))
                    continue
                }
                throw NotionError.offline
            }
            let (data, response) = answer
            let info = NotionParse.object(data)
            switch response.statusCode {
            case 200 ..< 300:
                return data
            case 429, 529, 500, 502, 503, 504:            // 我們只有讀，重試不會出事
                let extra = info?["additional_data"] as? [String: Any]
                if extra?["rate_limit_reason"] as? String == "public_api_request_blocked" {
                    throw NotionError.other("Notion 停用了這個連線的 API，要問 Notion 客服")
                }
                let said = (response.value(forHTTPHeaderField: "Retry-After") ?? extra?["retry_after"] as? String).flatMap(Double.init)
                let wait = said ?? min(pow(2, Double(tries)), 20)
                tries += 1
                if tries > 5 || wait > 90 { throw NotionError.busy(Int(said ?? 0)) }
                pauseUntil = max(pauseUntil, Date().addingTimeInterval(wait + Double.random(in: 0 ... 0.25)))
                if wait >= 2 { onWait?(Int(wait.rounded(.up))) }
                try await clock(wait)
                if wait >= 2 { onWait?(0) }
            case 401:
                throw NotionError.badKey
            case 403:
                throw NotionError.noPermission
            case 404:
                throw NotionError.notShared
            default:
                let message = info?["message"] as? String ?? ""
                throw NotionError.other("Notion 回了錯誤 \(response.statusCode)" + (message.isEmpty ? "" : "：" + message.prefix(160)))
            }
        }
    }

    /// 排隊：最近 60 秒送太多就等一下；Notion 說要等的時候大家一起等
    private func turn() async throws {
        while true {
            try Task.checkCancellation()
            let now = Date()
            let hold = pauseUntil.timeIntervalSince(now)
            if hold > 0, hold < 90 {
                try await clock(hold)
                if pauseUntil.timeIntervalSinceNow > 0 { pauseUntil = .distantPast }     // 測試的時鐘不會真的等
                continue
            }
            sent.removeAll { now.timeIntervalSince($0) >= 60 }
            if sent.count < Self.perMinute { break }
            let wait = max(60 - now.timeIntervalSince(sent[0]), 0.2)
            onWait?(Int(wait.rounded(.up)))
            try await clock(wait)
            onWait?(0)
            if Date().timeIntervalSince(sent.first ?? .distantPast) < 60 { sent.removeFirst() }
        }
        // 先佔好自己的時間再等：好幾個一起要的時候一個接一個排開，不會擠在同一秒
        let now = Date()
        let mine = max(now, slot)
        slot = mine.addingTimeInterval(Self.gap)
        sent.append(mine)
        let wait = mine.timeIntervalSince(now)
        if wait > 0 { try await clock(wait) }
        // 等的時候別的請求被 Notion 說太頻繁了：這個也一起停
        if pauseUntil > Date() { try await turn() }
    }
}

// MARK: - 看懂回來的 JSON

enum NotionParse {
    static func object(_ data: Data) -> [String: Any]? { (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] }

    /// 編號統一成沒有連字號的小寫（網址裡、欄位裡寫法不一樣）
    static func id(_ s: String) -> String { s.replacingOccurrences(of: "-", with: "").lowercased() }

    static func list<T>(_ data: Data, _ one: ([String: Any]) -> T?) throws -> (items: [T], next: String?) {
        guard let d = object(data), let results = d["results"] as? [[String: Any]] else { throw NotionError.other("Notion 的回應看不懂") }
        let more = d["has_more"] as? Bool ?? false
        return (results.compactMap(one), more ? d["next_cursor"] as? String : nil)
    }

    /// 一個查詢最多給 10,000 列，超過會註明沒有給完
    static func incomplete(_ data: Data) -> Bool {
        (object(data)?["request_status"] as? [String: Any])?["type"] as? String == "incomplete"
    }

    static func source(_ d: [String: Any]) -> NotionSource? {
        guard d["object"] as? String == "data_source", let id = d["id"] as? String, d["in_trash"] as? Bool != true else { return nil }
        let name = plain(d["title"])
        return NotionSource(id: id, name: name.isEmpty ? "（沒有名字的資料庫）" : name, icon: emoji(d["icon"]), url: d["url"] as? String)
    }

    /// 欄位：照名字排不出原本的順序（JSON 物件沒有順序），所以標題先、標籤類照名字、關聯最後
    static func fields(_ data: Data) throws -> [NotionField] {
        guard let d = object(data), let props = d["properties"] as? [String: Any] else { throw NotionError.other("Notion 的欄位看不懂") }
        var out: [NotionField] = []
        var twins: [String: (id: String, name: String)] = [:]           // 雙向關聯：另一邊是誰
        for (key, value) in props {
            guard let p = value as? [String: Any], let id = p["id"] as? String, let type = p["type"] as? String else { continue }
            let name = p["name"] as? String ?? key
            let config = p[type] as? [String: Any] ?? [:]
            var f = NotionField(id: id, name: name, kind: .other)
            switch type {
            case "title": f.kind = .title
            case "select": f.kind = .select
            case "multi_select": f.kind = .multi
            case "status": f.kind = .status
            case "rich_text": f.kind = .text
            case "checkbox":
                f.kind = .checkbox
                f.options = [NotionOption(name: name, color: "green"), NotionOption(name: "沒有" + name, color: "default")]
            case "relation":
                f.kind = .relation
                f.target = (config["data_source_id"] as? String).map(self.id)
                if let two = config["dual_property"] as? [String: Any], let mine = d["id"] as? String, f.target == self.id(mine) {
                    twins[id] = (two["synced_property_id"] as? String ?? "", two["synced_property_name"] as? String ?? "")
                }
            default: break
            }
            if let options = config["options"] as? [[String: Any]] { f.options = options.compactMap(option) }
            out.append(f)
        }
        // 文件沒寫另一邊的編號有沒有編碼過：兩種都比，再不行就比名字
        for i in out.indices {
            guard let t = twins[out[i].id] else { continue }
            out[i].twin = out.first { o in
                o.id != out[i].id && o.kind == .relation
                    && ((!t.id.isEmpty && (o.id == t.id || o.id.removingPercentEncoding == t.id.removingPercentEncoding)) || (!t.name.isEmpty && o.name == t.name))
            }?.id
        }
        func rank(_ f: NotionField) -> Int {
            switch f.kind {
            case .title: return 0
            case .select: return 1
            case .multi: return 2
            case .status: return 3
            case .checkbox: return 4
            case .relation: return 5
            case .text: return 6
            case .other: return 7
            }
        }
        return out.sorted { rank($0) != rank($1) ? rank($0) < rank($1) : $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func option(_ d: [String: Any]) -> NotionOption? {
        guard let name = d["name"] as? String, !name.isEmpty else { return nil }
        return NotionOption(name: name, color: d["color"] as? String ?? "default")
    }

    static func row(_ d: [String: Any], fields: [NotionField]) -> NotionRow? {
        guard d["object"] as? String == "page", let id = d["id"] as? String, d["in_trash"] as? Bool != true else { return nil }
        var r = NotionRow(id: self.id(id), url: d["url"] as? String, created: d["created_time"] as? String ?? "",
                          edited: d["last_edited_time"] as? String ?? "", title: "", plain: "", icon: emoji(d["icon"]))
        let props = d["properties"] as? [String: Any] ?? [:]
        for (name, value) in props {
            guard let p = value as? [String: Any], let type = p["type"] as? String, let own = p["id"] as? String else { continue }
            // 文件沒保證這裡的編號跟欄位表的寫法一樣（有沒有編碼過）：對不上就用名稱對
            let key = (fields.first { $0.id == own } ?? fields.first { $0.name == name })?.id ?? own
            switch type {
            case "title":
                r.title = rich(p["title"])
                r.plain = plain(p["title"])
            case "select", "status":
                if let o = (p[type] as? [String: Any]).flatMap(option) { r.tags[key] = [o] }
            case "multi_select":
                let list = (p["multi_select"] as? [[String: Any]] ?? []).compactMap(option)
                if !list.isEmpty { r.tags[key] = list }
            case "checkbox":
                if let on = p["checkbox"] as? Bool, let f = fields.first(where: { $0.id == key }), f.options.count == 2 { r.tags[key] = [f.options[on ? 0 : 1]] }
            case "rich_text":
                let t = NotionParser.prose(p["rich_text"] as? [[String: Any]] ?? [])
                if !t.isEmpty { r.texts[key] = t }
            case "relation":
                let list = (p["relation"] as? [[String: Any]] ?? []).compactMap { ($0["id"] as? String).map(self.id) }
                if !list.isEmpty { r.links[key] = list }
                if p["has_more"] as? Bool == true { r.more.insert(key) }
            default: break
            }
        }
        return r
    }

    /// 一段一段的文字（標題）→ 方塊用的：公式包成 $…$，其他不要被當成公式、粗體
    static func rich(_ any: Any?) -> String {
        (any as? [[String: Any]] ?? []).map { item -> String in
            if item["type"] as? String == "equation", let e = (item["equation"] as? [String: Any])?["expression"] as? String {
                let m = NotionParser.oneLineMath(e)
                return m.isEmpty ? "" : "$" + m + "$"
            }
            return NotionText.plain(item["plain_text"] as? String ?? "")
        }
        .joined().trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func plain(_ any: Any?) -> String {
        (any as? [[String: Any]] ?? []).map { $0["plain_text"] as? String ?? "" }.joined()
            .components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces)
    }

    /// 剛改完不到兩分鐘就匯入：Notion 的時間只到分鐘，同一分鐘再改會看不出來 → 記成空的，下次檢查直接比內容
    static func settled(_ edited: String, now: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        guard let d = f.date(from: edited) else { return edited }
        return now.timeIntervalSince(d) < 120 ? "" : edited
    }

    static func emoji(_ any: Any?) -> String? {
        guard let d = any as? [String: Any], d["type"] as? String == "emoji", let e = d["emoji"] as? String, !e.isEmpty else { return nil }
        return e
    }
}
