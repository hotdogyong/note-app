import Foundation

// NotionModel.swift：從 Notion 匯入的方塊、白板記著的東西（Notion 匯入分支）
// 都是選填欄位：沒匯入過的方塊、白板不會多存東西，舊版 App 打開也讀得回來（只是看不到 Notion 的部分）。
// 金鑰不在這裡：只存在 iPad 的鑰匙圈（NotionKey，NotionAPI.swift）。

/// 方塊記著的原文資料
struct NotionRef: Codable, Hashable, Sendable {
    var page: String                     // Notion 頁面編號（32 碼小寫、沒有 -）：再匯入時認重複
    var source: String? = nil            // 哪個資料庫（data source 的編號）
    var url: String? = nil               // 原文連結
    var edited: String? = nil            // 放進來（或換成新的）那時原文的最後編輯時間（Notion 給的文字，直接比）
    var stamp: String? = nil             // 放進來的文字的指紋：原文的時間變了，內容真的不一樣才標記
    var tags: [String]? = nil            // 其他標籤：方塊最下面一行小字
    var group: String? = nil             // 放進來時照哪個欄位分群（那個標籤寫在區塊上，小字不重複寫）
    var images: Int? = nil               // 原文有幾張圖（這版不帶進來，只寫張數）
    var newer: NotionUpdate? = nil       // 原文改過了，還沒決定要不要換
    var kept: String? = nil              // 選過「保留我的」的那一版內容的指紋：內容再改才會又標

    /// 方塊最下面那行小字
    var note: String {
        var parts = tags ?? []
        if let n = images, n > 0 { parts.append("圖片 \(n) 張") }
        return parts.joined(separator: "　")
    }
}

/// 原文新的一份：先存著，沒有網路也能看差別
struct NotionUpdate: Codable, Hashable, Sendable {
    var edited: String
    var text: String                     // 已經轉成方塊的格式
    var tags: [String]? = nil
    var images: Int? = nil
}

/// 這張白板匯入過什麼（NotebookData.notion）
struct NotionBoard: Codable, Hashable, Sendable {
    var placed: [String] = []            // 放過的頁面編號：刪掉的再打開面板會標「之前放過」，不會自己又跑回來
    var source: String? = nil            // 上次選的資料庫
    var group: String? = nil             // 上次照哪個欄位分群
    var links: Bool? = nil               // 上次要不要畫關聯的線
    var rows: Int? = nil                 // 上次顯示幾行（-1＝全部）
    var seen: [String: String]? = nil    // 每個資料庫：上次放的時候最新的想法是什麼時候寫的（比這個新的，下次先勾起來）
}
