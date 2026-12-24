import Foundation

// NotionFake.swift：假的 Notion（Notion 匯入分支的自動測試用，平常使用時不會碰到）
// 照 2026-12-01 版官方文件的格式回 JSON：找資料庫、欄位、一批一批的列、內文、關聯、各種錯誤。
// 內容都是編的，沒有任何人的真資料

final class NotionFake: @unchecked Sendable {
    struct Idea: Sendable {
        var key: String                      // 測試裡用的短名字（q1、e3…）
        var title: String                    // $…$ 的部分是公式
        var topic: String?
        var kinds: [String] = []
        var links: [String] = []             // 關聯到誰（短名字）
        var body = ""                        // Notion 的內文格式（v2）
        var created: String
        var edited: String
        var done = false
        var icon: String?
        var note = ""                        // 文字欄位「一句話」（**粗體**、$公式$）
    }

    /// 故意出的狀況
    enum Trouble: Sendable {
        case badKey                          // 401
        case hidden                          // 404：沒有分享給這個連線
        case tooFast(Int)                    // 429：再擋幾次
        case offline
    }

    static let source = "248104cd-477e-80af-bc30-000bd28de8f9"
    static let topicField = "%3AUPp"
    static let kindField = "Kq%5Ez"
    static let doneField = "dOnE"
    static let linkField = "r%7Cel"
    static let backField = "b%3Aak"          // 雙向關聯的另一邊（Notion 自動多出來的欄位）
    static let noteField = "n0te"
    static let topics = [("量子力學", "blue"), ("電磁學", "red"), ("熱統計", "orange"), ("數學方法", "green"), ("力學", "purple")]
    static let kinds = [("問題", "yellow"), ("類比", "pink"), ("推導", "purple"), ("重要", "red"), ("待查", "gray")]

    private let lock = NSLock()
    private var ideas: [Idea]
    private var troubles: [String: Trouble] = [:]
    private var log: [String] = []
    private var flying = 0
    private var top = 0
    private var wait = 0.012
    private var cap = 25
    private let batch: Int

    /// batch：一次最多給幾列（官方最多 100；測試用小一點的看得到一批一批進來）
    init(_ ideas: [Idea], batch: Int = 100) {
        self.ideas = ideas
        self.batch = batch
    }

    // MARK: 測試裡調整、偷看

    /// 每一次回應要多久（秒）
    var delay: Double { get { lock.withLock { wait } } set { lock.withLock { wait = newValue } } }
    /// 一列的關聯最多直接給幾個（官方 25）
    var relationCap: Int { get { lock.withLock { cap } } set { lock.withLock { cap = newValue } } }
    /// 同時最多有幾個連線
    var most: Int { lock.withLock { top } }

    func add(_ more: [Idea]) { lock.withLock { ideas += more } }

    func edit(_ key: String, _ change: (inout Idea) -> Void) {
        lock.withLock {
            if let i = ideas.firstIndex(where: { $0.key == key }) { change(&ideas[i]) }
        }
    }

    /// 網址裡有這段字的就出狀況；nil＝恢復正常
    func set(_ part: String, _ t: Trouble?) { lock.withLock { troubles[part] = t } }

    func count(_ part: String) -> Int { lock.withLock { log.count { $0.contains(part) } } }

    /// 頁面編號（App 裡用的寫法：沒有連字號）
    static func page(_ key: String) -> String { long(key).replacingOccurrences(of: "-", with: "") }

    private static func long(_ key: String) -> String {
        let hex = key.utf8.map { String(format: "%02x", $0) }.joined()
        return "1d3e07ac-5b1f-80c2-9f4e-" + String(repeating: "0", count: max(12 - hex.count, 0)) + hex.suffix(12)
    }

    // MARK: 回應

    var transport: NotionClient.Transport { { [self] request in try await answer(request) } }

    private func answer(_ r: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let url = r.url!
        let path = String((url.absoluteString.components(separatedBy: "/v1/").last ?? ""))
        let seconds = lock.withLock { () -> Double in
            log.append((r.httpMethod ?? "") + " " + path)
            flying += 1
            top = max(top, flying)
            return wait
        }
        defer { lock.withLock { flying -= 1 } }
        try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        let trouble = lock.withLock { () -> Trouble? in
            guard let hit = troubles.first(where: { path.contains($0.key) }) else { return nil }
            if case .tooFast(let n) = hit.value { troubles[hit.key] = n > 1 ? .tooFast(n - 1) : nil }
            return hit.value
        }
        func reply(_ json: [String: Any], _ status: Int = 200, _ headers: [String: String] = [:]) throws -> (Data, HTTPURLResponse) {
            (try JSONSerialization.data(withJSONObject: json), HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/2", headerFields: headers)!)
        }
        func refuse(_ status: Int, _ code: String, _ message: String, _ headers: [String: String] = [:]) throws -> (Data, HTTPURLResponse) {
            try reply(["object": "error", "status": status, "code": code, "message": message, "request_id": "0f3b7c1e"], status, headers)
        }
        switch trouble {
        case .badKey: return try refuse(401, "unauthorized", "API token is invalid.")
        case .hidden: return try refuse(404, "object_not_found", "Could not find page. Make sure the relevant pages and databases are shared with your connection.")
        case .tooFast: return try refuse(429, "rate_limited", "You have been rate limited. Please try again in a few minutes.", ["Retry-After": "2"])
        case .offline: throw URLError(.notConnectedToInternet)
        case nil: break
        }
        guard r.value(forHTTPHeaderField: "Notion-Version") == "2026-12-01", r.value(forHTTPHeaderField: "Authorization")?.hasPrefix("Bearer ") == true else {
            return try refuse(400, "missing_version", "Notion-Version header failed validation")
        }
        let parts = path.components(separatedBy: "?")
        let steps = parts[0].components(separatedBy: "/")
        let query = parts.count > 1 ? parts[1].components(separatedBy: "&") : []
        let body = r.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        switch (r.httpMethod ?? "", steps[0], steps.count > 2 ? steps[2] : "") {
        case ("POST", "search", _):
            return try reply(Self.list(Self.sources, next: nil))
        case ("GET", "data_sources", ""):
            guard let s = Self.sources.first(where: { $0["id"] as? String == steps[1] }) else {
                return try refuse(404, "object_not_found", "Could not find data source")
            }
            return try reply(s)
        case ("POST", "data_sources", "query"):
            guard steps[1] == Self.source else { return try reply(Self.list([], next: nil)) }
            let sort = ((body["sorts"] as? [[String: Any]])?.first?["timestamp"] as? String) ?? "created_time"
            let all = lock.withLock { ideas }.sorted { sort == "created_time" ? $0.created > $1.created : $0.edited > $1.edited }
            let start = (body["start_cursor"] as? String).flatMap { Int($0.dropFirst(4)) } ?? 0
            let end = min(start + min(batch, body["page_size"] as? Int ?? 100), all.count)
            let wanted = Set(query.filter { $0.hasPrefix("filter_properties=") }.map { String($0.dropFirst(18)) })
            return try reply(Self.list(all[start ..< end].map { row($0, wanted) }, next: end < all.count ? "cur-\(end)" : nil))
        case ("GET", "pages", "markdown"):
            guard let i = lock.withLock({ ideas.first { Self.page($0.key) == NotionParse.id(steps[1]) } }) else {
                return try refuse(404, "object_not_found", "Could not find page")
            }
            return try reply(["object": "page_markdown", "id": Self.long(i.key), "markdown": i.body, "truncated": false, "unknown_block_ids": [String]()])
        case ("GET", "pages", "properties"):
            guard steps.count > 3, steps[3] == Self.linkField, let i = lock.withLock({ ideas.first { Self.page($0.key) == NotionParse.id(steps[1]) } }) else {
                return try refuse(404, "object_not_found", "Could not find property")
            }
            // 一次給兩個，看得出有沒有拿完
            let start = query.first { $0.hasPrefix("start_cursor=") }.flatMap { Int($0.dropFirst(17)) } ?? 0
            let end = min(start + 2, i.links.count)
            let items = i.links[start ..< end].map { ["object": "property_item", "id": Self.linkField, "type": "relation", "relation": ["id": Self.long($0)]] as [String: Any] }
            return try reply(Self.list(items, next: end < i.links.count ? "cur-\(end)" : nil, type: "property_item"))
        default:
            return try refuse(400, "invalid_request_url", "Invalid request URL.")
        }
    }

    private static func list(_ items: [[String: Any]], next: String?, type: String = "page_or_data_source") -> [String: Any] {
        ["object": "list", "results": items, "next_cursor": next ?? NSNull(), "has_more": next != nil, "type": type, type: [String: Any]()]
    }

    /// 一段一段的文字：**…** 是粗體、$…$ 是公式
    private static func rich(_ s: String) -> [[String: Any]] {
        var out: [[String: Any]] = []
        for (k, piece) in s.components(separatedBy: "**").enumerated() {
            let look: [String: Any] = ["bold": k % 2 == 1, "italic": false, "strikethrough": false, "underline": false, "code": false, "color": "default"]
            for (i, part) in piece.components(separatedBy: "$").enumerated() where !part.isEmpty {
                if i % 2 == 1 {
                    out.append(["type": "equation", "equation": ["expression": part], "annotations": look, "plain_text": part, "href": NSNull()])
                } else {
                    out.append(["type": "text", "text": ["content": part, "link": NSNull()] as [String: Any], "annotations": look, "plain_text": part, "href": NSNull()])
                }
            }
        }
        return out
    }

    private static func options(_ list: [(String, String)]) -> [String: Any] {
        ["options": list.enumerated().map { i, o in ["id": "o\(i)", "name": o.0, "color": o.1, "description": NSNull()] as [String: Any] }]
    }

    private static func property(_ name: String, _ id: String, _ type: String, _ config: [String: Any] = [:]) -> [String: Any] {
        ["id": id, "name": name, "description": NSNull(), "type": type, type: config]
    }

    private static func source(_ id: String, _ name: String, _ icon: String?, _ properties: [String: Any]) -> [String: Any] {
        ["object": "data_source", "id": id, "title": rich(name), "description": [Any](), "in_trash": false, "is_archived": false,
         "parent": ["type": "database_id", "database_id": "248104cd-477e-80fd-b757-e945d38000bd"],
         "icon": icon.map { ["type": "emoji", "emoji": $0] as [String: Any] } ?? NSNull(),
         "url": "https://www.notion.so/" + id.replacingOccurrences(of: "-", with: ""), "properties": properties]
    }

    private static var sources: [[String: Any]] {
        [source(Self.source, "想法", "💡", [
            "想法": property("想法", "title", "title"),
            "主題": property("主題", topicField, "select", options(topics)),
            "類型": property("類型", kindField, "multi_select", options(kinds)),
            "講過了": property("講過了", doneField, "checkbox"),
            // 自己連自己的雙向關聯：兩個欄位，內容反過來
            "相關": property("相關", linkField, "relation", ["database_id": "248104cd-477e-80fd-b757-e945d38000bd", "data_source_id": Self.source, "type": "dual_property",
                                                       "dual_property": ["synced_property_id": "b:ak", "synced_property_name": "被誰相關"]]),
            "被誰相關": property("被誰相關", backField, "relation", ["database_id": "248104cd-477e-80fd-b757-e945d38000bd", "data_source_id": Self.source, "type": "dual_property",
                                                           "dual_property": ["synced_property_id": linkField, "synced_property_name": "相關"]]),
            "一句話": property("一句話", noteField, "rich_text"),
            "寫的時間": property("寫的時間", "CrTm", "created_time")
        ]),
         source("31b204cd-477e-80af-bc30-000bd28de8aa", "讀書紀錄", "📚", ["名稱": property("名稱", "title", "title")]),
         source("31b204cd-477e-80af-bc30-000bd28de8bb", "考古題", nil, ["題目": property("題目", "title", "title")])]
    }

    private func row(_ i: Idea, _ wanted: Set<String>) -> [String: Any] {
        func tag(_ name: String, _ list: [(String, String)]) -> [String: Any] {
            ["id": "x", "name": name, "color": list.first { $0.0 == name }?.1 ?? "default"]
        }
        let cap = relationCap
        let some = i.links.prefix(cap)
        let back = lock.withLock { ideas }.filter { $0.links.contains(i.key) }.map(\.key)
        let all: [String: [String: Any]] = [
            "想法": ["id": "title", "type": "title", "title": Self.rich(i.title)],
            "主題": ["id": Self.topicField, "type": "select", "select": i.topic.map { tag($0, Self.topics) } ?? NSNull()],
            "類型": ["id": Self.kindField, "type": "multi_select", "multi_select": i.kinds.map { tag($0, Self.kinds) }],
            "講過了": ["id": Self.doneField, "type": "checkbox", "checkbox": i.done],
            "一句話": ["id": Self.noteField, "type": "rich_text", "rich_text": Self.rich(i.note)],
            "相關": ["id": Self.linkField, "type": "relation", "relation": some.map { ["id": Self.long($0)] }, "has_more": some.count < i.links.count],
            "被誰相關": ["id": Self.backField, "type": "relation", "relation": back.prefix(cap).map { ["id": Self.long($0)] }, "has_more": back.count > cap]
        ]
        let shown = all.filter { wanted.isEmpty ? $0.value["id"] as? String == "title" : wanted.contains($0.value["id"] as? String ?? "") }
        return ["object": "page", "id": Self.long(i.key), "created_time": i.created, "last_edited_time": i.edited, "in_trash": false, "is_archived": false,
                "is_locked": false, "url": "https://www.notion.so/" + Self.page(i.key), "public_url": NSNull(), "cover": NSNull(),
                "icon": i.icon.map { ["type": "emoji", "emoji": $0] as [String: Any] } ?? NSNull(),
                "parent": ["type": "data_source_id", "data_source_id": Self.source, "database_id": "248104cd-477e-80fd-b757-e945d38000bd"], "properties": shown]
    }
}

// MARK: - 編的想法

extension NotionFake {
    private static func idea(_ key: String, _ day: String, _ title: String, _ topic: String?, _ kinds: [String], _ links: [String] = [], done: Bool = false,
                             icon: String? = nil, note: String = "", _ body: String) -> Idea {
        let time = "2026-" + day + ":00.000Z"
        return Idea(key: key, title: title, topic: topic, kinds: kinds, links: links, body: body, created: time, edited: time, done: done, icon: icon, note: note)
    }

    /// 25 個：四個主題、好幾個類型、沒有主題的、沒有標題的、頁面是空的只寫在文字欄位的、有公式、表格、程式碼、提示框、收合、圖片
    static let ideas: [Idea] = [
        idea("q1", "10-03T02:10", "位能井變窄會怎樣", "量子力學", ["問題", "推導"], ["q2"], """
        把位能井的寬度慢慢變小、同時把深度加深，讓兩個的乘積固定，最後會變成 $\\delta$ 位能，束縛態只剩<b>一個</b>。

        $$
        \\psi(x)=\\sqrt{\\kappa}\\,e^{-\\kappa|x|}
        $$

        - 斜率差 $\\Delta\\psi'=-\\frac{2m\\alpha}{\\hbar^2}\\psi(0)$
        - 能量 $E=-\\frac{m\\alpha^2}{2\\hbar^2}$
        """),
        idea("q2", "10-04T03:20", "$\\delta$ 位能為什麼只有一個束縛態", "量子力學", ["推導"], ["q1"], """
        波函數兩邊都要衰減，連續條件只剩一個未知數，斜率不連續剛好把 $\\kappa$ 定下來。

        $$
        \\kappa=\\frac{m\\alpha}{\\hbar^2}
        $$
        """),
        idea("q3", "10-09T12:05", "穿隧像不像全反射的漸逝波", "量子力學", ["類比"], ["e3"], """
        兩邊都是波數變成虛數：$k\\to i\\kappa$，振幅照 $e^{-\\kappa x}$ 衰減。

        差別在機率流：漸逝波單獨存在時沒有能量流過去，要有第二個介面才會「漏」。
        """),
        idea("q4", "10-15T01:45", "諧振子的階梯算符", "量子力學", ["推導", "重要"], [], done: true, """
        $$
        \\begin{aligned}
        a_\\pm &= \\frac{1}{\\sqrt{2\\hbar m\\omega}}\\left(\\mp ip+m\\omega x\\right) \\\\
        H &= \\hbar\\omega\\left(a_+a_-+\\tfrac12\\right)
        \\end{aligned}
        $$

        不用解微分方程就能把整個能譜爬完，關鍵只有 $[a_-,a_+]=1$。
        """),
        idea("q5", "10-21T08:30", "不確定性原理不是量測干擾", "量子力學", ["重要"], [], """
        <callout icon="💡" color="yellow_bg">
        不確定性是狀態本身的性質，不是儀器不夠好。
        </callout>

        兩個算符不對易，就找不到同時是兩邊本徵態的狀態：

        $$
        \\sigma_A\\sigma_B\\ge\\left|\\frac{1}{2i}\\langle[A,B]\\rangle\\right|
        $$

        <toggle>
        常見的誤會

        海森堡顯微鏡講的是擾動，跟這個不等式不是同一件事。
        </toggle>
        """),
        idea("q6", "11-02T14:12", "自旋要轉 720 度才回到原樣", "量子力學", ["問題", "待查"], ["zz"], """
        拿皮帶或手掌托盤子都可以做出來。

        ![皮帶戲法](https://example.com/belt.png)

        ![](https://example.com/plate.png)

        因為 $SU(2)$ 是 $SO(3)$ 的雙重覆蓋。
        """),
        idea("q7", "11-10T06:00", "簡併微擾要先對角化", "量子力學", ["推導"], [], """
        在簡併的子空間裡先把 $H'$ 對角化，挑對基底，分母才不會是零。

        | 情況 | 一階修正 |
        | --- | --- |
        | 沒有簡併 | $\\langle n\\|H'\\|n\\rangle$ |
        | 有簡併 | 解 $\\det(W-E)=0$ |
        """),
        idea("e1", "10-05T09:00", "高斯定律什麼時候好用", "電磁學", ["重要"], [], """
        - 球對稱：同心球殼
        - 圓柱對稱：同軸圓柱
        - 平面對稱：藥盒

        其他形狀式子還是對，只是積分拆不開，算不出電場。
        """),
        idea("e2", "10-12T11:40", "位移電流不是真的電流", "電磁學", ["問題"], [], """
        沒有電荷在動，只是 $\\varepsilon_0\\,\\partial\\mathbf{E}/\\partial t$ 會生磁場。少了這一項，安培定律跟電荷守恆會打架。
        """),
        idea("e3", "10-09T13:00", "全反射的漸逝波", "電磁學", ["類比"], ["q3"], """
        入射角超過臨界角，折射波沿著介面走、往外指數衰減。

        把另一塊玻璃靠近到波長尺度，光就穿過去了（受抑全反射）。
        """),
        idea("e4", "10-28T07:25", "鏡像法為什麼可以亂放電荷", "電磁學", ["問題", "推導"], ["m3"], """
        > 唯一性定理：邊界條件對了，裡面的解就只有一個。

        所以在<u>不關心的區域</u>放什麼都可以，只要邊界上的電位湊得對。
        """),
        idea("e5", "11-05T10:10", "介面的邊界條件一次記", "電磁學", ["重要"], [], """
        | 場 | 垂直 | 平行 |
        | --- | --- | --- |
        | $\\mathbf E$ | 差 $\\sigma/\\varepsilon_0$ | 連續 |
        | $\\mathbf B$ | 連續 | 差 $\\mu_0 K$ |
        """),
        idea("e6", "11-18T15:30", "波導的截止頻率", "電磁學", ["推導"], ["t4"], """
        橫向要塞得下半個波長，太低頻的塞不進去。

        $$
        \\omega_{mn}=c\\pi\\sqrt{\\left(\\frac{m}{a}\\right)^2+\\left(\\frac{n}{b}\\right)^2}
        $$
        """),
        idea("t1", "10-07T04:00", "熵是還缺多少資訊", "熱統計", ["重要", "類比"], ["q4", "m1", "t2"], """
        > 熵不是亂度，是你還不知道的東西。

        $$
        S=-k_B\\sum_i p_i\\ln p_i
        $$
        """),
        idea("t2", "10-19T05:15", "波茲曼因子從哪裡來", "熱統計", ["推導"], [], """
        把大系統的 $\\ln\\Omega$ 對能量展開一次就出來了：$P\\propto e^{-E/k_BT}$。

        1. 小系統拿走能量 $E$
        2. 熱庫的狀態數少了一點
        3. 少的倍數就是波茲曼因子
        """),
        idea("t3", "10-30T16:45", "化學勢的直覺", "熱統計", ["問題"], [], """
        多放一個粒子進去、熵和體積不變，能量要改多少。粒子從 $\\mu$ 高的地方流到低的地方，跟溫度之於熱一樣。
        """),
        idea("t4", "11-12T02:50", "黑體輻射就是數箱子裡的模態", "熱統計", ["類比"], [], """
        每個模態是一個諧振子，平均能量 $\\dfrac{\\hbar\\omega}{e^{\\hbar\\omega/k_BT}-1}$，乘上模態密度 $\\propto\\omega^2$。
        """),
        idea("t5", "11-25T09:05", "負溫度比無限大還熱", "熱統計", ["問題", "待查"], [], """
        能量有上限的系統（像自旋）才可能。粒子大多擠在高能態時 $\\partial S/\\partial E<0$，碰到正溫度的東西，熱一定往外流。
        """),
        idea("m1", "10-11T00:30", "傅立葉變換就是換基底", "數學方法", ["類比", "重要"], ["q5"], """
        $e^{ikx}$ 是平移算符的本徵向量，所以平移不變的問題換到這組基底會<b>對角化</b>。
        """),
        idea("m2", "10-24T13:35", "留數定理算實積分", "數學方法", ["推導"], [], """
        先看分母有幾個極點在上半平面。

        ```py
        import sympy as sp
        x = sp.symbols("x", real=True)
        sp.integrate(1/(x**2 + 1), (x, -sp.oo, sp.oo))
        ```

        答案是 $\\pi$。
        """),
        idea("m3", "11-01T07:00", "格林函數是微分算符的反矩陣", "數學方法", ["類比"], [], """
        $L\\,G(x,x')=\\delta(x-x')$，就是 $LL^{-1}=1$ 的連續版。每個點源的反應疊起來就是解。
        """),
        idea("m4", "11-15T12:20", "Sturm–Liouville 一次看懂", "數學方法", ["推導"], ["m1"], """
        - 本徵值是實數
        - 不同本徵值的函數正交（要乘權重 $w(x)$）
        - 可以拿來展開任何函數
          - 勒讓德、貝索、厄米都是特例
        """),
        idea("m5", "12-01T03:10", "圓柱座標的拉普拉斯方程什麼時候會跑出貝索函數、什麼時候只有對數", "數學方法", ["問題"], [], """
        看 $z$ 方向有沒有變化。沒有的話徑向只剩 $\\ln s$ 和 $s^{\\pm n}$。
        """),
        idea("n1", "12-05T10:00", "今天上課聽到的：拓樸相變", nil, ["待查"], [], icon: "🌀",
             note: "老師說**對稱破缺**解釋不了這種相變，要看渦旋（$T_{KT}$ 是什麼？）", ""),
        idea("n2", "12-09T22:15", "", nil, [], [], """
        突然想到：守恆律都對應一個對稱，那<i>資訊守恆</i>對應什麼？
        """)
    ]

    /// 一大批（量速度用）：25 個重複好幾次，標題加上編號，每個都要重新排版
    static func many(_ n: Int) -> [Idea] {
        (0 ..< n).map { k in
            let round = k / ideas.count
            var i = ideas[k % ideas.count]
            func key(_ old: String) -> String { ideas.firstIndex { $0.key == old }.map { "x\(round * ideas.count + $0)" } ?? old }
            i.key = "x\(k)"
            if !i.title.isEmpty { i.title += "（\(k + 1)）" }
            i.links = i.links.map(key)
            return i
        }
    }

    /// 後來才寫的（再匯入時要先勾起來）
    static let later: [Idea] = [
        idea("a1", "12-20T08:00", "絕熱定理的鐘擺例子", "量子力學", ["類比"], ["q4"], """
        慢慢把擺線收短，振幅會變，但 $E/\\omega$ 不變：量子數沒有跳。
        """),
        idea("a2", "12-21T09:30", "電容的邊緣場到底多大", "電磁學", ["問題"], ["e1", "a1"], """
        間距比邊長小很多才能忽略，修正大約是 $d/L$ 的量級。
        """),
        idea("a3", "12-22T11:45", "平均場在低維為什麼會錯", "熱統計", ["問題", "重要"], [], """
        漲落沒有被平均掉。一維的易辛模型根本沒有相變，平均場卻說有。
        """)
    ]
}
