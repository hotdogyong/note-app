import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass
import PencilKit
import ObjectiveC
import PDFKit
import UniformTypeIdentifiers
import WebKit

// NotebookEditor.swift：筆記本畫面的 SwiftUI 外框：NotebookModel、NotebookEditorView、「⋯」選單、新增頁面選單、面板（縮略圖／書籤／大綱／旁頁）、分享
// （筆記 App 的一部分；版本號與檔案清單在 ContentView.swift 開頭）

/// 右上角的新增頁面：向上、向下、向左、向右（左右以目前這一頁為準）
struct NewPageMenu: View {
    @ObservedObject var model: NotebookModel

    var body: some View {
        Menu {
            Button {
                model.documentView?.insertRow(at: model.focusRow)
            } label: {
                Label("向上新增頁面", systemImage: "arrow.up.doc")
            }
            Button {
                model.documentView?.insertRow(at: model.focusRow + 1)
            } label: {
                Label("向下新增頁面", systemImage: "arrow.down.doc")
            }
            Button {
                model.documentView?.addSidePageNextToCurrent(left: true)
            } label: {
                Label("向左新增旁頁", systemImage: "arrow.left.square")
            }
            Button {
                model.documentView?.addSidePageNextToCurrent(left: false)
            } label: {
                Label("向右新增旁頁", systemImage: "arrow.right.square")
            }
            Divider()
            Button {
                model.documentView?.insertMarkdownPage()
            } label: {
                Label("向下新增 Markdown 頁", systemImage: "doc.richtext")
            }
            PastePageItems(model: model, row: model.focusRow, page: model.focusPage)       // 拷貝過頁才有（v12.17.85）
        } label: {
            Image(systemName: "doc.badge.plus")
        }
    }
}

/// 左上角的剪刀：開關截圖模式
struct CropButton: View {
    @ObservedObject var model: NotebookModel

    var body: some View {
        let active: Bool = model.cropActive
        return Button {
            model.documentView?.setCropMode(!active)
        } label: {
            Image(systemName: active ? "scissors.circle.fill" : "scissors")
        }
    }
}

/// 跳回記號 🚩（v12.16.0；v12.16.1 換成旗子，使用者：↩︎ 看起來像上一步）：
/// 點一下＝插旗子／跳回最新的旗子（再點跳回來）；長按＝全部記號。都在右上（筆記本 v12.20.1 起在以前圖釘的位子）
struct PlaceMarkButton: View {
    @ObservedObject var model: NotebookModel
    @State private var holding = false
    @State private var heldAt = Date.distantPast             // 長按放開的時間

    var body: some View {
        let marks = model.placeMarks
        // 白板（v12.17.38，使用者：要像圖釘一樣按了出選單）：點一下就是清單
        // 筆記本（v12.17.54，使用者：筆記本的旗子像以前一樣）：點一下＝插旗子／跳回並互換，長按 0.35 秒才出清單
        let board = model.isBoard
        return Button {
            if board {
                model.placeMarkListShown = true
            } else {
                // 長按放開時不要再算一次點（v12.17.87 改成看時間：以前記一個「長按過」，系統沒有把放開算成點的時候會吃掉下一次點）
                guard !holding, Date().timeIntervalSince(heldAt) > 0.3 else { return }
                model.documentView?.placeMarkTapped()
            }
        } label: {
            HStack(spacing: 2) {
                Image(systemName: marks.isEmpty ? "flag" : "flag.fill")
                if marks.count > 1 {
                    Text("\(marks.count)")
                        .font(.caption2.weight(.bold))
                        .monospacedDigit()
                }
            }
            .foregroundStyle(marks.isEmpty ? Color.primary : Color.orange)
        }
        .gesture(OutlineLongPress(onButton: true) { state, _ in
            guard !board else { return }
            if state == .began {
                holding = true
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                model.placeMarkListShown = true
            } else if state != .changed {
                holding = false
                heldAt = Date()
            }
        })
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { Self.place = $0 }
        .popover(isPresented: $model.placeMarkListShown) {
            PlaceMarkList(model: model)
        }
    }

    static var place = CGRect.zero                           // 自動測試用：這顆在螢幕上的哪裡
}

/// ⋯ 裡的旗子（v12.17.85）：浮動視窗太窄、工具列放不下 🚩 的時候
struct PlaceMarkMenu: View {
    @ObservedObject var model: NotebookModel

    var body: some View {
        let marks = Array(model.placeMarks.reversed())
        let names = model.documentView?.placeTitles(marks) ?? [:]                    // 白板：附近最大的字（v12.19.0）
        let rows = model.notebook.rows
        return Menu {
            Button { model.documentView?.addPlaceMarkHere() } label: { Label("在這裡插旗子", systemImage: "plus") }
            if !marks.isEmpty {
                Button { model.documentView?.placeMarkTapped() } label: {
                    Label("跳回最新的旗子", systemImage: "arrow.uturn.backward")
                }
                Section("旗子") {
                    ForEach(marks) { mark in
                        Button { model.documentView?.goToPlaceMark(mark.id) } label: {
                            Label((model.isBoard ? names[mark.id] ?? "白板上的位置" : NotebookView.pageLabel(mark.page, in: rows))
                                    + "　" + mark.date.formatted(date: .omitted, time: .shortened),
                                  systemImage: mark.auto ? "flag" : "flag.fill")
                        }
                    }
                }
                Button(role: .destructive) {
                    model.placeMarks = []
                    model.documentView?.refreshPlaceFlags()
                } label: {
                    Label("拿掉全部", systemImage: "trash")
                }
            }
        } label: {
            Label(marks.isEmpty ? "旗子" : "旗子（\(marks.count)）", systemImage: marks.isEmpty ? "flag" : "flag.fill")
        }
    }
}

/// 按 🚩 跳出的旗子清單：跳回、點一個跳過去、× 拿掉那一個、在這裡插旗子、拿掉全部、顯示在畫面上
struct PlaceMarkList: View {
    @ObservedObject var model: NotebookModel
    @State private var shown = NotebookView.placeFlagsShown

    var body: some View {
        let marks = Array(model.placeMarks.reversed())
        let names = model.documentView?.placeTitles(marks) ?? [:]                    // 白板：附近最大的字（v12.19.0）
        let rows = model.notebook.rows
        let board = model.isBoard
        return VStack(spacing: 0) {
            HStack {
                Text(marks.isEmpty ? "還沒有旗子" : "旗子（\(marks.count)）")
                    .font(.headline)
                Spacer()
                if !marks.isEmpty {
                    Button(role: .destructive) {
                        model.placeMarks = []
                        model.documentView?.refreshPlaceFlags()
                    } label: {
                        Label("拿掉全部", systemImage: "trash")
                            .font(.subheadline)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            Divider()
            Toggle(isOn: $shown) {
                Label("旗子顯示在頁面上", systemImage: "eye")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .onChange(of: shown) { _, on in model.documentView?.setPlaceFlagsShown(on) }
            Divider()
            if !marks.isEmpty {
                Button {
                    model.placeMarkListShown = false
                    model.documentView?.placeMarkTapped()
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "arrow.uturn.backward.circle.fill").foregroundStyle(Color.orange)
                        Text(marks.first.flatMap { names[$0.id] }.map { "跳回「\($0)」" } ?? "跳回最新的旗子")
                            .foregroundStyle(Color.primary)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 16)
                .padding(.vertical, 11)
                Divider()
            }
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(marks) { mark in
                        HStack(spacing: 10) {
                            Button {
                                model.placeMarkListShown = false
                                model.documentView?.goToPlaceMark(mark.id)
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: mark.auto ? "flag" : "flag.fill").foregroundStyle(Color.orange)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(board ? names[mark.id] ?? "白板上的位置" : NotebookView.pageLabel(mark.page, in: rows))
                                            .lineLimit(1)
                                            .foregroundStyle(Color.primary)
                                        Text(mark.date.formatted(date: .omitted, time: .shortened) + (mark.auto ? "（跳過去之前自動插的）" : ""))
                                            .font(.caption).foregroundStyle(Color.secondary)
                                    }
                                    Spacer(minLength: 0)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            Button {
                                model.placeMarks.removeAll { $0.id == mark.id }
                                model.documentView?.refreshPlaceFlags()
                            } label: {
                                Image(systemName: "xmark.circle.fill").foregroundStyle(Color.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        Divider().padding(.leading, 16)
                    }
                }
            }
            .frame(maxHeight: 360)
            HStack {
                Button {
                    model.placeMarkListShown = false
                    model.documentView?.addPlaceMarkHere()
                } label: {
                    Label("在這裡插旗子", systemImage: "plus")
                }
                Spacer()
            }
            .padding(16)
        }
        .frame(width: 320)
        .presentationCompactAdaptation(.popover)
    }
}

/// 左上的「選取文字」（v12.15.11）：課本上的字可以選、拷貝；開著時寫字、長按都暫停
struct TextSelectButton: View {
    @ObservedObject var model: NotebookModel

    var body: some View {
        let active: Bool = model.textSelectActive
        return Button {
            model.documentView?.setTextSelectMode(!active)
        } label: {
            Image(systemName: active ? "character.cursor.ibeam" : "character.cursor.ibeam")
                .foregroundStyle(active ? Color.accentColor : Color.primary)
        }
    }
}

/// 膠囊的底：iOS 26 以上用系統的玻璃（跟以前系統工具列一樣），以前的系統用毛玻璃
struct GlassCapsule: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular, in: Capsule())
        } else {
            content.background(.regularMaterial, in: Capsule())
        }
    }
}

/// 筆記本左下角的 %：點了跳到哪個大小（v12.8.4）。貼合整頁、貼合寬度，或記住現在的大小
struct ZoomPresetMenu: View {
    @ObservedObject var model: NotebookModel
    @AppStorage("notebookZoomPreset") private var preset = "width"          // 跟 NotebookView.zoomPresetKey 一樣

    private var custom: Double? { (preset == "page" || preset == "width") ? nil : Double(preset) }

    private var currentName: String {
        if preset == "page" { return "貼合整頁" }
        if preset == "width" { return "100%" }
        if let z = custom { return "\(Int((z * 100).rounded()))%" }
        return "100%"
    }

    var body: some View {
        Menu {
            Button {
                preset = "width"
            } label: {
                Label("100%（貼合寬度）", systemImage: preset == "width" ? "checkmark" : "arrow.left.and.right")
            }
            Button {
                preset = "page"
            } label: {
                Label("貼合整頁", systemImage: preset == "page" ? "checkmark" : "rectangle.portrait")
            }
            Button {
                if let z = model.documentView?.currentZoom { preset = String(format: "%.4f", Double(z)) }
            } label: {
                let now = Int(((model.documentView?.currentZoom ?? 1) * 100).rounded())
                Label("記住現在的大小（\(now)%）", systemImage: custom != nil ? "checkmark" : "plus.magnifyingglass")
            }
        } label: {
            Label("左下角 % 點了跳到：\(currentName)", systemImage: "percent")
        }
    }
}

/// 白板的「⋯」最上面（v12.8）：加大、格線、底色。筆記本的「頁面」那一區（變更範本、旁頁、移頁）白板用不到
struct BoardMenuSection: View {
    @ObservedObject var model: NotebookModel

    private var paper: PaperStyle { model.notebook.rows.first?.pages.first?.paperStyle ?? PaperStyle() }

    private var patternBinding: Binding<Int> {
        Binding(get: { paper.pattern }, set: { value in
            var p = paper
            p.pattern = value
            model.documentView?.setBoardPaper(p)
        })
    }

    private var colorBinding: Binding<Int> {
        Binding(get: { paper.color }, set: { value in
            var p = paper
            p.color = value
            model.documentView?.setBoardPaper(p)
        })
    }

    var body: some View {
        Section("白板") {
            Picker(selection: patternBinding) {
                ForEach(0..<PaperStyle.patternNames.count, id: \.self) { (i: Int) in
                    Text(PaperStyle.patternNames[i]).tag(i)
                }
            } label: {
                Label("格線", systemImage: "grid")
            }
            .pickerStyle(.menu)
            Picker(selection: colorBinding) {
                ForEach(0..<PaperStyle.colorNames.count, id: \.self) { (i: Int) in
                    Text(PaperStyle.colorNames[i]).tag(i)
                }
            } label: {
                Label("底色", systemImage: "paintpalette")
            }
            .pickerStyle(.menu)
            Button {
                model.documentView?.enlargeBoard()
            } label: {
                Label("加大白板（往右、往下各加一倍）", systemImage: "arrow.up.left.and.arrow.down.right")
            }
        }
    }
}

/// 筆記本右上角「⋯」：分成頁面、編輯、檢視、匯出、刪除幾個區塊
/// 每本筆記本自己的設定（v12.9）：在筆記本裡改的存在「<鍵>.<筆記本編號>」，只影響那一本；
/// 沒改過的跟著預設（首頁「設定」裡的，存在「<鍵>」）。新文字方塊的預設、頁面後面的底色用這個；
/// 筆、停筆、套索各自有自己的一套（penOwn.、snapOwn.、lassoOwn.）
@MainActor
enum NotebookPrefs {
    static let keys = [TextDefaults.sizeKey, TextDefaults.colorKey, TextDefaults.boldKey, "notebookBackdrop"]

    static func key(_ base: String, _ id: UUID) -> String { base + "." + id.uuidString }

    static func object(_ base: String, _ id: UUID?) -> Any? {
        let d = UserDefaults.standard
        if let id = id, let v = d.object(forKey: key(base, id)) { return v }
        return d.object(forKey: base)
    }

    static func set(_ value: Any, _ base: String, _ id: UUID?) {
        if base == TextDefaults.sizeKey {                     // 記下什麼時候改的：跟「存成預設」存的字級比，後設定的算（v12.17.77）
            let k = id.map { key(TextDefaults.sizeAtKey, $0) } ?? TextDefaults.sizeAtKey
            UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: k)
        }
        if let id = id {
            UserDefaults.standard.set(value, forKey: key(base, id))
        } else {
            UserDefaults.standard.set(value, forKey: base)
        }
    }

    /// 這本有沒有自己改過
    static func hasOwn(_ id: UUID) -> Bool {
        keys.contains { UserDefaults.standard.object(forKey: key($0, id)) != nil }
            || UserDefaults.standard.object(forKey: "lassoOwn." + id.uuidString) != nil
    }

    /// 這本回到預設
    static func reset(_ id: UUID) {
        for k in keys + [TextDefaults.sizeAtKey] { UserDefaults.standard.removeObject(forKey: key(k, id)) }
    }

    /// 這本的設定變成預設（其他沒改過的筆記本也跟著用）
    static func makeDefault(_ id: UUID) {
        for k in keys {
            if let v = UserDefaults.standard.object(forKey: key(k, id)) { set(v, k, nil) }
        }
    }
}

/// 新文字方塊的預設字級、顏色、粗體（v11.30；v12.9 起每本筆記本各自記住，見 NotebookPrefs）
@MainActor
enum TextDefaults {
    static let sizeKey = "textDefaultSize"
    static let sizeAtKey = "textDefaultSizeAt"    // 字級是什麼時候改的（v12.17.77）
    static let colorKey = "textDefaultColor"      // "auto" 或 6 位色碼
    static let boldKey = "textDefaultBold"
    static let handwritingKey = "textDefaultHandwriting"     // 輸入時方塊外面多一圈手寫區（v12.15.0；預設關）

    static var handwriting: Bool { UserDefaults.standard.bool(forKey: handwritingKey) }
    static let sizes: [Int] = [8, 10, 12, 14, 16, 18, 20, 24, 28]

    /// 某一本筆記本的預設（v12.9：每本各自記住）
    static func size(_ id: UUID?) -> CGFloat {
        let v = (NotebookPrefs.object(sizeKey, id) as? Double) ?? 0
        return v > 0 ? CGFloat(v) : 16             // v12.14.0：沒設定過的預設字級 16（使用者要求；v12.12.3 是 20）
    }

    /// 新方塊的字級（v12.17.77，使用者：存卡片樣式預設的時候文字大小也要一起存）：
    /// 「存成預設」存的、設定裡「新文字方塊的字級」選的，哪個比較晚設定就用哪個
    static func size(_ id: UUID?, dark: Bool) -> CGFloat {
        let style = TextStyleDefault.load(dark: dark)
        guard let saved = style.fontSize, saved > 0 else { return size(id) }
        let d = UserDefaults.standard
        let own = id.map { d.double(forKey: NotebookPrefs.key(sizeAtKey, $0)) } ?? 0
        return max(own, d.double(forKey: sizeAtKey)) > (style.sizeAt ?? 0) ? size(id) : CGFloat(saved)
    }

    static func bold(_ id: UUID?) -> Bool { (NotebookPrefs.object(boldKey, id) as? Bool) ?? false }

    static func rgba(_ id: UUID?) -> [Double]? {
        guard let hex = NotebookPrefs.object(colorKey, id) as? String, hex != "auto",
              let c = PenSettingsView.parseHex(hex) else { return nil }
        return [c[0], c[1], c[2], 1]
    }

    /// 字級（以 A4 為準）；沒設定過＝20
    static var size: CGFloat {
        let v = UserDefaults.standard.double(forKey: sizeKey)
        return v > 0 ? CGFloat(v) : 16             // v12.14.0：沒設定過的預設字級 16（使用者要求；v12.12.3 是 20）
    }

    static var bold: Bool { UserDefaults.standard.bool(forKey: boldKey) }

    /// 顏色；nil＝自動（深色紙白字、淺色紙黑字）
    static var rgba: [Double]? {
        guard let hex = UserDefaults.standard.string(forKey: colorKey), hex != "auto",
              let c = PenSettingsView.parseHex(hex) else { return nil }
        return [c[0], c[1], c[2], 1]
    }
}

/// 停筆的設定：要不要自動變形、哪些情況變形後要跳出調整框。
/// 每本筆記本各自記住（v12.2）：在筆記本裡改的項目存在 snapOwn.<筆記本編號>（一個 [項目: 開關]），只影響那一本；
/// 那一本沒改過的項目，跟著首頁「設定」裡的預設（存在 snap.<項目>）。
enum SnapSettings {
    enum Item: String, CaseIterable {
        case shapes          // 停住自動拉直、變成圖形
        case lineEditor      // 一般的筆畫出直線之後，跳出調整框
        case shapeEditor     // 畫出圖形（三角形、四邊形、圓）之後，跳出調整框
        case markerEditor    // 螢光筆拉直之後，跳出調整框
        case holdSelect      // Pencil 按在筆跡上不動：選取那一筆

        var title: String {
            switch self {
            case .shapes: return "停住自動拉直、變成圖形"
            case .lineEditor: return "直線"
            case .shapeEditor: return "圖形（三角形、四邊形、圓）"
            case .markerEditor: return "螢光筆"
            case .holdSelect: return "Pencil 按住筆跡來選取"
            }
        }

        var symbol: String {
            switch self {
            case .shapes: return "wand.and.stars"
            case .lineEditor: return "line.diagonal"
            case .shapeEditor: return "triangle"
            case .markerEditor: return "highlighter"
            case .holdSelect: return "hand.tap"
            }
        }
    }

    /// 還沒設定過時的預設值。直線、螢光筆預設不跳調整框（通常畫完就繼續寫）；
    /// 圖形和按住選取沿用 v11.17 的「變形後跳出調整框」開關
    private static func fallback(_ item: Item) -> Bool {
        let defaults = UserDefaults.standard
        switch item {
        case .shapes:
            return defaults.object(forKey: "snapShapes") as? Bool ?? true
        case .lineEditor, .markerEditor:
            return false
        case .shapeEditor, .holdSelect:
            return defaults.object(forKey: "snapShowEditor") as? Bool ?? true
        }
    }

    private static func globalKey(_ item: Item) -> String { "snap." + item.rawValue }
    private static func ownKey(_ notebook: UUID) -> String { "snapOwn." + notebook.uuidString }

    /// 預設（首頁「設定」改的）
    static func globalValue(_ item: Item) -> Bool {
        UserDefaults.standard.object(forKey: globalKey(item)) as? Bool ?? fallback(item)
    }

    /// 這本筆記本自己改過的項目
    private static func own(_ notebook: UUID) -> [String: Bool] {
        UserDefaults.standard.dictionary(forKey: ownKey(notebook)) as? [String: Bool] ?? [:]
    }

    /// 這本筆記本有沒有自己改過任何一項
    static func hasOwn(_ notebook: UUID?) -> Bool {
        guard let id = notebook else { return false }
        return !own(id).isEmpty
    }

    /// 這本筆記本全部回到預設
    static func resetOwn(_ notebook: UUID) {
        UserDefaults.standard.removeObject(forKey: ownKey(notebook))
    }

    /// 現在要用的值：這本筆記本改過就用它的，沒改過用預設。notebook = nil：只看預設
    static func value(_ item: Item, notebook: UUID?) -> Bool {
        if let id = notebook, let saved = own(id)[item.rawValue] { return saved }
        return globalValue(item)
    }

    /// 改設定。notebook 有值：只記在這本筆記本；nil：改預設
    static func set(_ item: Item, _ on: Bool, notebook: UUID?) {
        if let id = notebook {
            var dict = own(id)
            dict[item.rawValue] = on
            UserDefaults.standard.set(dict, forKey: ownKey(id))
        } else {
            UserDefaults.standard.set(on, forKey: globalKey(item))
        }
    }
}

/// 停筆設定的內容（幾個 Section），筆記本的「⋯ → 停筆設定」和首頁的「設定」共用。
/// notebookID 有值：顯示、修改的是這本筆記本的設定；nil：預設
struct SnapSettingsSections: View {
    let notebookID: UUID?
    @State private var revision = 0            // 改了設定就 +1，畫面重新讀一次

    private func binding(_ item: SnapSettings.Item) -> Binding<Bool> {
        let id = notebookID
        return Binding(get: { SnapSettings.value(item, notebook: id) },
                       set: { on in
                           SnapSettings.set(item, on, notebook: id)
                           revision += 1
                       })
    }

    private func row(_ item: SnapSettings.Item) -> some View {
        Toggle(isOn: binding(item)) {
            Label(item.title, systemImage: item.symbol)
        }
    }

    var body: some View {
        _ = revision                                                   // 讀一下：改了設定就會重畫
        let snapOn = SnapSettings.value(SnapSettings.Item.shapes, notebook: notebookID)
        let own = SnapSettings.hasOwn(notebookID)
        return Group {
            Section {
                row(SnapSettings.Item.shapes)
            } header: {
                Text("畫完停住不放")
            } footer: {
                Text("筆畫完先不要離開螢幕，停約半秒：直的線會拉直，像三角形、四邊形、圓的會變成標準圖形。框的左上角留給標題的，缺口會留著。")
            }
            Section {
                row(SnapSettings.Item.lineEditor)
                row(SnapSettings.Item.shapeEditor)
                row(SnapSettings.Item.markerEditor)
            } header: {
                Text("變形後跳出調整框")
            } footer: {
                Text(snapOn ? "調整框可以再拉長、旋轉、換顏色。直線通常畫完就繼續寫，可以關掉；之後要調整，用套索圈起來，或長按螢光筆。"
                     : "要先打開上面的「停住自動拉直、變成圖形」，這三項才有作用。")
            }
            .disabled(!snapOn)                                         // 防呆：沒開自動變形就不能選
            Section {
                Text("要調整已經畫好的一筆：用手指長按它（v12.3 起任何筆跡都可以），或用套索圈起來。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if let id = notebookID {
                Section {
                    Button {
                        SnapSettings.resetOwn(id)
                        revision += 1
                    } label: {
                        Label("這本筆記本回到預設", systemImage: "arrow.uturn.backward")
                    }
                    .disabled(!own)
                } footer: {
                    Text(own ? "這本筆記本有自己改過的項目，只影響這一本；沒改過的項目跟著首頁「設定」裡的預設。"
                         : "現在跟預設一樣。在這裡改的項目只會記在這本筆記本，下次打開還是這樣；其他筆記本不受影響。")
                }
            }
        }
    }
}

/// 筆記本裡的「⋯ → 停筆設定」
struct SnapSettingsSheet: View {
    let notebookID: UUID
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                SnapSettingsSections(notebookID: notebookID)
            }
            .navigationTitle("停筆設定")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}

/// 除錯用：看剪貼簿裡有什麼（首頁「設定 → 剪貼簿內容」）。貼上的結果不對時，截這一頁的圖給 Claude
struct ClipboardInfoView: View {
    @State private var info = "讀取中…"

    var body: some View {
        ScrollView {
            Text(info)
                .font(.callout)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
        }
        .navigationTitle("剪貼簿內容")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { info = ClipboardText.debugSummary() }
    }
}

struct NotebookMoreMenu: View {
    @ObservedObject var model: NotebookModel
    var flags = false                                        // 工具列放不下旗子：放在這裡（v12.17.85）
    @Binding var showPins: Bool
    @Binding var showDeleteConfirm: Bool
    @Binding var showTemplate: Bool
    @Binding var moveRequest: MoveRequest?
    // 新文字方塊的預設、頁面後面的底色：這本筆記本自己的（v12.9，見 NotebookPrefs）
    @State private var prefsTick = 0
    @State private var showPrefsReset = false
    @State private var showPrefsDefault = false

    private func prefBinding<T>(_ key: String, _ fallback: T, onSet: (() -> Void)? = nil) -> Binding<T> {
        let id = model.meta.id
        return Binding(get: {
            _ = prefsTick
            return (NotebookPrefs.object(key, id) as? T) ?? fallback
        }, set: { value in
            NotebookPrefs.set(value, key, id)
            prefsTick += 1
            onSet?()
        })
    }

    private var backdrop: Binding<String> {
        prefBinding("notebookBackdrop", "dark", onSet: { model.documentView?.applyBackdrop() })
    }
    @AppStorage(TextDefaults.handwritingKey) private var handwritingZone = false
    @AppStorage(DraftDrawerState.openFullKey) private var draftOpensFull = false
    private var textDefaultDark: Bool { model.currentPageID.flatMap { model.page($0) }?.isDarkBackground ?? true }
    private var textSize: Binding<Double> {                // 顯示真的會用的字級（含「存成預設」存的；v12.17.77）
        let own = prefBinding(TextDefaults.sizeKey, 16.0)
        let id = model.meta.id
        let dark = textDefaultDark
        return Binding(get: {
            _ = own.wrappedValue
            return Double(TextDefaults.size(id, dark: dark))
        }, set: { own.wrappedValue = $0 })
    }
    private var textColor: Binding<String> { prefBinding(TextDefaults.colorKey, "auto") }
    private var textBold: Binding<Bool> { prefBinding(TextDefaults.boldKey, false) }
    @State private var showHistory = false
    @State private var showSnap = false                      // 停筆設定（v12.2）
    @State private var showEngineTest = false                // 新白板引擎的測試（v12.8.8）
    @State private var showClearAll = false                  // 清除所有頁面（v12.17.55）

    /// 現在筆記本裡有的頁面（預覽歷史版本時標出「目前沒有這一頁」）
    private var currentPageIDs: Set<UUID> {
        var ids = Set<UUID>()
        for row in model.notebook.rows {
            for page in row.pages { ids.insert(page.id) }
        }
        return ids
    }

    private var currentIsPDF: Bool {
        guard let id = model.currentPageID, let page = model.page(id) else { return false }
        return page.pdf != nil
    }

    var body: some View {
        Menu {
            if flags { PlaceMarkMenu(model: model) }
            if let n = model.notebook.pins?.count, n > 0 {       // 以前釘的還在頁面上：清單留在這裡，都刪掉就不出現（v12.20.1）
                Button {
                    model.documentView?.flushAll()
                    showPins = true
                } label: {
                    Label("以前的圖釘（\(n)）", systemImage: "mappin.and.ellipse")
                }
            }
            if let ref = model.chapter {
                // 章節分冊（v12.17.36）：範圍前後加減一頁
                Section("分冊範圍：\(ref.title)") {
                    Button { model.documentView?.adjustChapter(before: 1, after: 0) } label: { Label("前面多一頁", systemImage: "arrow.up.to.line") }
                    Button { model.documentView?.adjustChapter(before: -1, after: 0) } label: { Label("前面少一頁", systemImage: "arrow.down.to.line") }
                    Button { model.documentView?.adjustChapter(before: 0, after: 1) } label: { Label("後面多一頁", systemImage: "arrow.down.to.line") }
                    Button { model.documentView?.adjustChapter(before: 0, after: -1) } label: { Label("後面少一頁", systemImage: "arrow.up.to.line") }
                }
            }
            if model.isBoard {
                BoardMenuSection(model: model)               // 白板自己的設定（v12.8）
                Section("實驗") {
                    Button {
                        model.documentView?.flushAll()
                        showEngineTest = true
                    } label: {
                        Label("試用新白板引擎（不會存檔）", systemImage: "flask")
                    }
                }
            } else {
                pageSection
            }
            Section("編輯") {
                Button {
                    model.documentView?.pasteClipboard()
                } label: {
                    Label("貼上", systemImage: "doc.on.clipboard")
                }
            }
            Section("檢視") {
                Button {
                    model.documentView?.resetZoom()
                } label: {
                    Label("縮放回 100%", systemImage: "arrow.down.right.and.arrow.up.left")
                }
                if !model.isBoard {
                    ZoomPresetMenu(model: model)                 // 左下角 % 點了跳到的大小（v12.8.4）
                }
                if !model.isBoard {                              // 白板鋪滿畫面，看不到頁面後面
                    Picker(selection: backdrop) {
                        Text("深灰").tag("dark")
                        Text("淺灰").tag("light")
                    } label: {
                        Label("頁面後面的底色", systemImage: "rectangle.on.rectangle")
                    }
                    .pickerStyle(.menu)
                }
            }
            snapSection
            textDefaultsSection
            prefsSection
            if model.chapter == nil {                            // 分冊只有一段：歷史版本到大本去用（v12.17.36）
            Section("歷史版本") {
                Button {
                    model.documentView?.manualSnapshot()
                } label: {
                    Label("保存目前版本", systemImage: "square.and.arrow.down.on.square")
                }
                Button {
                    model.documentView?.flushAll()
                    showHistory = true
                } label: {
                    Label("恢復歷史版本", systemImage: "clock.arrow.circlepath")
                }
            }
            }
            Section("紙膠帶") {
                Button {
                    model.documentView?.setAllTapes(revealed: true)
                } label: {
                    Label("全部打開", systemImage: "eye")
                }
                Button {
                    model.documentView?.setAllTapes(revealed: false)
                } label: {
                    Label("全部遮住", systemImage: "eye.slash")
                }
            }
            ExportMenuItems(model: model)                        // 匯出（v12.17.79；工具列的分享圖示也有）
            if !model.isBoard {                                  // 白板只有一張頁面，不能刪
                Section {
                    Button(role: .destructive) {
                        showDeleteConfirm = true
                    } label: {
                        Label("刪除目前頁面", systemImage: "trash")
                    }
                    if model.chapter == nil {                    // 分冊只是大本的一段，不能整本清（v12.17.55）
                        Button(role: .destructive) {
                            showClearAll = true
                        } label: {
                            Label("清除所有頁面…", systemImage: "trash.slash")
                        }
                    }
                }
            }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .sheet(isPresented: $showHistory) {
            HistorySheet(notebookID: model.meta.id, currentPages: currentPageIDs) { snapshot in
                model.documentView?.restoreSnapshot(snapshot)
            }
        }
        .sheet(isPresented: $showSnap) {
            SnapSettingsSheet(notebookID: model.meta.id)
        }
        .fullScreenCover(isPresented: $showEngineTest, onDismiss: { model.documentView?.refocus() }) {
            BoardEngineTestView(close: { showEngineTest = false })
        }
        .alert("清除所有頁面？", isPresented: $showClearAll) {
            Button("取消", role: .cancel) { }
            Button("全部清除", role: .destructive) { model.documentView?.clearAllPages() }
        } message: {
            Text("這本的 \(model.notebook.rows.reduce(0) { $0 + $1.pages.count }) 頁（含旁頁、手寫、文字、圖片）會全部拿掉，只留一張空白頁；大綱、書籤、旗子也清掉。清之前會自動存一份歷史版本，有內容的頁也會放進「最近刪除」；馬上反悔可以按上一步。")
        }
        .alert("這本的設定回到預設？", isPresented: $showPrefsReset) {
            Button("取消", role: .cancel) { }
            Button("回到預設", role: .destructive) {
                NotebookPrefs.reset(model.meta.id)
                PenBoxModel.shared.resetNotebookLasso(model.meta.id)
                prefsTick += 1
                model.documentView?.applyBackdrop()
            }
        } message: {
            Text("新文字方塊的字級、顏色、粗體，頁面後面的底色，套索要不要選到圖片、文字方塊，都改回首頁「設定」裡的預設。筆和停筆有自己的回到預設。")
        }
        .alert("把這本的設定設成預設？", isPresented: $showPrefsDefault) {
            Button("取消", role: .cancel) { }
            Button("設成預設") {
                NotebookPrefs.makeDefault(model.meta.id)
                PenBoxModel.shared.makeNotebookLassoDefault()
                prefsTick += 1
            }
        } message: {
            Text("其他沒有自己改過的筆記本也會跟著用這一組（新文字方塊的預設、底色、套索選項）。")
        }
    }

    /// 新文字方塊的預設：字級、顏色、粗體（已經有的文字方塊不會變）
    private var textDefaultsSection: some View {
        Section("新文字方塊的預設") {
            // 框（v12.16.4）：照目前這一頁是深色還是淺色的紙；其他樣式在文字方塊的卡片樣式面板按「存成預設」
            TextFrameDefaultMenuItems(dark: textDefaultDark)
            Picker(selection: textSize) {
                ForEach(TextDefaults.sizes, id: \.self) { size in
                    Text("\(size)").tag(Double(size))
                }
                if !TextDefaults.sizes.contains(where: { Double($0) == textSize.wrappedValue }) {
                    Text(textSize.wrappedValue.formatted()).tag(textSize.wrappedValue)
                }
            } label: {
                Label("字級：\(Int(textSize.wrappedValue))", systemImage: "textformat.size")
            }
            .pickerStyle(.menu)
            Picker(selection: textColor) {
                Text("自動（深色紙白、淺色紙黑）").tag("auto")
                Text("白").tag("FFFFFF")
                Text("黑").tag("000000")
                Text("藍 3F53D9").tag("3F53D9")
                Text("紅").tag("E05A5A")
                Text("綠").tag("5FA85F")
            } label: {
                Label("顏色", systemImage: "paintpalette")
            }
            .pickerStyle(.menu)
            Toggle(isOn: textBold) {
                Label("粗體", systemImage: "bold")
            }
            Toggle(isOn: $handwritingZone) {
                Label("輸入時外面多一圈手寫區（所有筆記本）", systemImage: "pencil.and.scribble")
            }
            Toggle(isOn: $draftOpensFull) {
                Label("隨手記拉出來就全螢幕（所有筆記本）", systemImage: "rectangle.righthalf.inset.filled")
            }
        }
    }

    /// 這本筆記本的設定（v12.9）：新文字方塊的預設、底色、套索選項 → 回到預設、設成預設
    private var prefsSection: some View {
        Section("這本筆記本的設定") {
            Button {
                showPrefsReset = true
            } label: {
                Label("這本的設定回到預設", systemImage: "arrow.uturn.backward")
            }
            .disabled(!NotebookPrefs.hasOwn(model.meta.id))
            Button {
                showPrefsDefault = true
            } label: {
                Label("把這本的設定設成預設", systemImage: "square.and.arrow.down")
            }
        }
    }

    /// 停筆（v12.2）：打開一張設定（這本筆記本自己的）；首頁的「設定」有同一組開關，那邊改的是預設
    private var snapSection: some View {
        Section("停筆") {
            Button {
                showSnap = true
            } label: {
                Label("停筆設定…", systemImage: "wand.and.stars")
            }
        }
    }

    private var pageSection: some View {
        Section("頁面") {
            if model.isOnSidePage {
                Button {
                    model.documentView?.returnToMain(row: model.focusRow)
                } label: {
                    Label("回到主頁", systemImage: "arrow.uturn.backward.square")
                }
            }
            Button {
                model.documentView?.flushAll()
                showTemplate = true
            } label: {
                Label("變更範本…", systemImage: "paintpalette")
            }
            .disabled(currentIsPDF)
            Button {
                if let id = model.currentPageID {
                    model.documentView?.flushAll()
                    moveRequest = MoveRequest(pageIDs: [id], within: true)
                }
            } label: {
                Label(model.isOnSidePage ? "把這張旁頁移到這本的其他位置…" : "把這頁移到這本的其他位置…",
                      systemImage: "arrow.up.arrow.down")
            }
            .disabled(model.isBoard)
            Button {
                if let id = model.currentPageID {
                    model.documentView?.flushAll()
                    moveRequest = MoveRequest(pageIDs: [id], copy: true)
                }
            } label: {
                Label(model.isOnSidePage ? "把這張旁頁複製到其他筆記本…" : "把這頁複製到其他筆記本…",
                      systemImage: "doc.on.doc")
            }
            .disabled(model.isBoard)
            Button {
                if let id = model.currentPageID {
                    model.documentView?.flushAll()
                    moveRequest = MoveRequest(pageIDs: [id])
                }
            } label: {
                Label(model.isOnSidePage ? "把這張旁頁移到其他筆記本…" : "把這頁移到其他筆記本…",
                      systemImage: "tray.and.arrow.up")
            }
        }
    }
}


// MARK: - 4. 筆記本畫面（SwiftUI 外框）

@MainActor
final class NotebookModel: ObservableObject {
    let meta: NotebookMeta
    @Published var notebook: NotebookData
    @Published var focusRow = 0
    @Published var focusPage = 0
    @Published var canPaste = false
    @Published var insertRequest: InsertKind?          // 要打開哪個選取畫面（相簿、相機、檔案；v12.3）
    @Published var exportRequest: ExportRequest?       // 打開匯出面板（v12.17.79）
    @Published var cardRequest: CardRequest?           // 白板：要放一張筆記本的卡片（v12.12.0；BoardCards.swift）
    @Published var cardOpen: CardOpen?                 // 白板：點了卡片，要開那一本的浮動視窗

    @Published var cardTab: CardOpen?                  // 白板：點了卡片的第二顆按鈕，要把那一本開成分頁（v12.12.2）

    func openCard(_ id: UUID, jumpTo: (page: UUID, rect: CGRect)? = nil, chapter: ChapterRef? = nil, card: UUID? = nil) {
        let stamp = (cardOpen?.stamp ?? 0) + 1
        cardOpen = CardOpen(notebookID: id, stamp: stamp,
                            jump: jumpTo.map { WindowJump(page: $0.page, rect: $0.rect, stamp: stamp) },
                            chapter: chapter, card: chapter == nil ? nil : card)
    }

    weak var library: LibraryModel?                    // 首頁的清單（v12.18.0：收進子白板要新增、收回一張白板）
    var embedded = false                               // 開在白板的浮動視窗裡（v12.15.0：不顯示左下角的百分比和鎖頭）
    /// 浮動視窗裡剪刀的「貼到白板」（v12.15.0）：圖、哪一本、哪一頁、頁面上的範圍
    var pasteToBoard: ((UIImage, UUID, UUID, CGRect) -> UUID?)?
    /// 剪去白板的框右下角的 →（v12.15.2）：外面的白板跳到那張圖
    var revealOnBoard: ((UUID) -> Void)?
    /// 這個浮動視窗現在在畫面上的位置（v12.15.2：貼到白板時讓開。以前只記得剛開時的位置，移動、分屏後就貼到視窗後面）
    var windowFrame = CGRect.zero

    func openCardAsTab(_ id: UUID) {
        cardTab = CardOpen(notebookID: id, stamp: (cardTab?.stamp ?? 0) + 1)
    }

    /// 這是白板（只有一張大頁面）
    var isBoard: Bool { notebook.board ?? false }
    @Published var canUndo = false
    /// 頁面反相（v12.15.11）：每一本自己記
    @Published var inverted = false {
        didSet {
            UserDefaults.standard.set(inverted, forKey: "pageInverted." + meta.id.uuidString)
            documentView?.setPagesInverted(inverted)
        }
    }
    @Published var cropActive = false                  // 截圖工具開著
    @Published var textSelectActive = false            // 選取 PDF 文字中（v12.15.11）
    @Published var ocrResult: OCRResult?               // 辨識出來的文字（v12.15.11）
    @Published var openJump: PageJump?                 // 跳轉捷徑指到別本：開成分頁再跳（v12.15.11）
    @Published var jumpRequest: JumpPick?              // 長按空白處「跳轉」：選要跳到哪裡
    @Published var canRedo = false
    /// 跳回記號（v12.16.0）：只記到關掉這一本；最新的在最後面
    @Published var placeMarkListShown = false            // 🚩 的清單（v12.17.35；v12.17.38 起點一下就出來）
    @Published var chapterPick: ChapterPickRequest?      // 卡片的「做成章節分冊」：選章（v12.17.36）
    @Published var placeMarks: [PlaceMark] = [] {
        didSet { documentView?.refreshPlaceFlags() }   // 頁面上的旗子（v12.16.1）
    }
    weak var documentView: NotebookView?
    /// 刪掉的頁放進最近刪除（v12.9.2）：由編輯畫面接到首頁的資料（NotebookView 拿不到首頁）
    var trashPages: (@MainActor ([PageRow]) -> Void)?
    /// 白板：一份文件變成「家在這張白板裡」的筆記本（拖進來用，v12.17.2）：由編輯畫面接到首頁的資料
    var importDocument: (@MainActor (URL) -> NotebookMeta?)?

    /// 章節分冊（v12.17.36）：有值＝只拿大本的這一段出來；存檔時換回大本
    @Published private(set) var chapter: ChapterRef?
    private var chapterRows: [UUID] = []                // 分冊上次讀出來、存進去時有哪些列
    private var chapterAt = 0                           // 分冊在大本的第幾列開始（大本裡找不到原本的列時用）
    /// 分冊的範圍改了（前後加減頁）：外面白板上的卡片跟著記
    var chapterChanged: ((ChapterRef) -> Void)?

    init(meta: NotebookMeta, chapter: ChapterRef? = nil) {
        self.meta = meta
        let full = Store.loadNotebook(meta.id)
        if let ref = chapter, let part = Chapters.subset(full, ref) {
            self.chapter = ref
            self.notebook = part
            self.chapterRows = part.rows.map(\.id)
            self.chapterAt = Chapters.range(ref, in: full)?.lowerBound ?? 0
        } else {
            self.notebook = full
        }
        self.inverted = UserDefaults.standard.bool(forKey: "pageInverted." + meta.id.uuidString)
    }

    /// 整本（歷史版本一定要存整本；分冊＝把這一段合回大本的樣子）
    var wholeNotebook: NotebookData {
        guard chapter != nil else { return notebook }
        return Chapters.merge(notebook, into: Store.loadNotebook(meta.id), oldRows: chapterRows, fallbackAt: chapterAt)
    }

    /// 分冊裡的第幾列 → 大本的第幾列
    func fullRowIndex(_ i: Int) -> Int { chapter == nil ? i : chapterAt + i }

    /// 視窗上的名稱：分冊是「書名 章名」
    var displayTitle: String { chapter.map { Chapters.caption(meta, $0) } ?? meta.title }

    func save() {
        // 關掉之後才回來的事（語音整理、Markdown 頁量高度…）：同一本已經重新打開了，這份是舊的，不可以再存（v12.17.69）
        if let view = documentView, view.isReplaced { return }
        guard chapter != nil else { Store.saveNotebook(notebook, id: meta.id); return }
        let full = Store.loadNotebook(meta.id)
        let merged = Chapters.merge(notebook, into: full, oldRows: chapterRows, fallbackAt: chapterAt)
        Store.saveNotebook(merged, id: meta.id)
        chapterRows = notebook.rows.map(\.id)
        if let first = chapterRows.first, let i = merged.rows.firstIndex(where: { $0.id == first }) { chapterAt = i }
    }

    /// 重新從檔案讀（別的地方改了頁面之後）；分冊照範圍重新拿那一段
    func reloadFromDisk() {
        let full = Store.loadNotebook(meta.id)
        if let ref = chapter, let part = Chapters.subset(full, ref) {
            notebook = part
            chapterRows = part.rows.map(\.id)
            chapterAt = Chapters.range(ref, in: full)?.lowerBound ?? chapterAt
        } else if chapter == nil {
            notebook = full
        }
    }

    /// 分冊前後加減一頁：先存、改範圍、重新拿那一段
    func adjustChapter(before db: Int, after da: Int) -> Bool {
        guard var ref = chapter else { return false }
        save()
        let full = Store.loadNotebook(meta.id)
        guard let now = Chapters.range(ref, in: full) else { return false }
        ref.before += db
        ref.after += da
        guard let next = Chapters.range(ref, in: full), next != now, next.count >= 1,
              let part = Chapters.subset(full, ref) else { return false }
        chapter = ref
        notebook = part
        chapterRows = part.rows.map(\.id)
        chapterAt = next.lowerBound
        chapterChanged?(ref)
        return true
    }

    /// 目前看的那一頁（主頁或旁頁）
    var currentPageID: UUID? {
        guard notebook.rows.indices.contains(focusRow) else { return nil }
        let row = notebook.rows[focusRow]
        return row.pages.indices.contains(focusPage) ? row.pages[focusPage].id : nil
    }

    var isBookmarked: Bool {
        guard let id = currentPageID else { return false }
        return notebook.bookmarks?.contains(id) ?? false
    }

    func toggleBookmark() {
        guard let id = currentPageID else { return }
        var marks = notebook.bookmarks ?? []
        if let i = marks.firstIndex(of: id) { marks.remove(at: i) } else { marks.append(id) }
        notebook.bookmarks = marks
        save()
    }

    func toggleBookmark(pageID id: UUID) {
        var marks = notebook.bookmarks ?? []
        if let i = marks.firstIndex(of: id) { marks.remove(at: i) } else { marks.append(id) }
        notebook.bookmarks = marks
        save()
    }

    func addOutline(title: String, pageID: UUID) {
        var items = notebook.outline ?? []
        items.append(OutlineItem(title: title, pageID: pageID))
        notebook.outline = items
        save()
    }

    func removeBookmark(_ id: UUID) {
        notebook.bookmarks?.removeAll { $0 == id }
        save()
    }

    /// 每一頁在第幾列、第幾張，一次算好（v12.17.69：大綱幾百項、課本幾百頁時，不要每一項都從頭找一遍）
    func pageLocations() -> [UUID: (row: Int, page: Int)] {
        var map: [UUID: (row: Int, page: Int)] = [:]
        for (r, row) in notebook.rows.enumerated() {
            for (p, page) in row.pages.enumerated() where map[page.id] == nil { map[page.id] = (r, p) }
        }
        return map
    }

    /// 某一頁在第幾列、列裡的第幾張
    func location(of pageID: UUID) -> (row: Int, page: Int)? {
        for (r, row) in notebook.rows.enumerated() {
            if let p = row.pages.firstIndex(where: { $0.id == pageID }) { return (r, p) }
        }
        return nil
    }

    /// 頁碼文字，例如「3」「3 右 1」
    func label(row r: Int, page p: Int) -> String {
        guard notebook.rows.indices.contains(r) else { return "" }
        let d = p - notebook.rows[r].mainIndex
        if d < 0 { return "\(r + 1)　左 \(-d)" }
        if d > 0 { return "\(r + 1)　右 \(d)" }
        return "\(r + 1)"
    }

    /// parent：加在哪一項底下（v12.11.0）；nil：最外層
    func addOutline(title: String, parent: UUID? = nil) {
        guard let id = currentPageID else { return }
        var items = notebook.outline ?? []
        var item = OutlineItem(title: title, pageID: id)
        item.parentID = parent
        // 照拖的順序排的大綱（v12.16.4）：新加的還是插在照頁碼該在的位置（同一層裡第一個頁碼比它後面的前面）
        if notebook.outlineManual == true, let here = location(of: id),
           let at = items.firstIndex(where: { other in
               guard other.parentID == parent, let loc = location(of: other.pageID) else { return false }
               return (loc.row, loc.page) > (here.row, here.page)
           }) {
            items.insert(item, at: at)
        } else {
            items.append(item)
        }
        if let parent = parent, let i = items.firstIndex(where: { $0.id == parent }) { items[i].collapsed = nil }   // 上一層打開，才看得到剛加的
        notebook.outline = items
        save()
    }

    /// 收合／展開
    func toggleOutline(_ id: UUID) {
        guard let i = notebook.outline?.firstIndex(where: { $0.id == id }) else { return }
        let folded = notebook.outline?[i].collapsed == true
        notebook.outline?[i].collapsed = folded ? nil : true
        save()
    }

    // MARK: 大綱的拖曳（v12.16.4，使用者：要像資料夾那樣拖；選了「拖到哪就停在哪」）
    // 以前同一層永遠照頁碼排。第一次拖（或升降一層）時，先把現在看到的順序存成大綱本身的順序，之後就照這個順序顯示

    /// 照頁碼排好的大綱（同一層照頁碼，同一頁照原本的先後）
    private func outlinePageOrder() -> [OutlineItem] {
        let items = notebook.outline ?? []
        let places = pageLocations()
        let keys = items.indices.map { i -> (Int, Int, Int) in
            let loc = places[items[i].pageID]
            return (loc?.row ?? Int.max, loc?.page ?? 0, i)
        }
        return items.indices.sorted { keys[$0] < keys[$1] }.map { items[$0] }
    }

    func ensureOutlineManual() {
        guard notebook.outlineManual != true else { return }
        notebook.outline = outlinePageOrder()
        notebook.outlineManual = true
    }

    /// 拖曳放下：這一項（連同底下全部）搬到 parent 底下，排在 before 前面（nil：排在那一層最後）
    func moveOutline(_ id: UUID, parent: UUID?, before: UUID?) {
        if let p = parent, p == id || outlineDescendants(id).contains(p) { return }   // 不能拖進自己底下
        if before == id { return }
        ensureOutlineManual()
        guard var items = notebook.outline, items.contains(where: { $0.id == id }) else { return }
        var moving = outlineDescendants(id)
        moving.insert(id)
        var block = items.filter { moving.contains($0.id) }
        items.removeAll { moving.contains($0.id) }
        if let i = block.firstIndex(where: { $0.id == id }) { block[i].parentID = parent }
        var at = items.count
        if let b = before, let i = items.firstIndex(where: { $0.id == b }) {
            at = i
        } else if let p = parent {
            // 那一層的最後：上一層那一項、和它底下全部的後面
            let parentOf = Dictionary(items.map { ($0.id, $0.parentID) }, uniquingKeysWith: { a, _ in a })
            func under(_ x: UUID) -> Bool {
                var cur: UUID? = x
                var steps = 0
                while let c = cur, steps < 64 {
                    if c == p { return true }
                    cur = parentOf[c] ?? nil
                    steps += 1
                }
                return false
            }
            if let last = items.lastIndex(where: { under($0.id) }) { at = last + 1 }
        }
        items.insert(contentsOf: block, at: min(at, items.count))
        if let p = parent, let j = items.firstIndex(where: { $0.id == p }) { items[j].collapsed = nil }   // 拖進去的那一項打開
        notebook.outline = items
        save()
    }

    /// 升一層：排在原本上一層那一項的後面
    func outdentOutline(_ id: UUID) {
        let items = notebook.outline ?? []
        guard let item = items.first(where: { $0.id == id }), let p = item.parentID,
              let parentItem = items.first(where: { $0.id == p }) else { return }
        ensureOutlineManual()
        let ordered = notebook.outline ?? []
        let siblings = ordered.filter { $0.parentID == parentItem.parentID }
        let next = siblings.firstIndex(where: { $0.id == p }).flatMap { i in i + 1 < siblings.count ? siblings[i + 1].id : nil }
        moveOutline(id, parent: parentItem.parentID, before: next)
    }

    /// 改上一層（v12.16.3：升一層、降一層）；不能接到自己底下
    func setOutlineParent(_ id: UUID, to parent: UUID?) {
        guard let i = notebook.outline?.firstIndex(where: { $0.id == id }) else { return }
        if let p = parent, p == id || outlineDescendants(id).contains(p) { return }
        notebook.outline?[i].parentID = parent
        if let p = parent, let j = notebook.outline?.firstIndex(where: { $0.id == p }) {
            notebook.outline?[j].collapsed = nil                // 接過去的那一項展開，看得到剛移進去的
        }
        save()
    }

    func renameOutline(_ id: UUID, to title: String) {
        guard let i = notebook.outline?.firstIndex(where: { $0.id == id }) else { return }
        notebook.outline?[i].title = title
        save()
    }

    /// 這一項底下（所有層）的項目
    func outlineDescendants(_ id: UUID) -> Set<UUID> {
        let items = notebook.outline ?? []
        var found: Set<UUID> = []
        var grew = true
        while grew {
            grew = false
            for item in items {
                guard let parent = item.parentID, !found.contains(item.id), item.id != id else { continue }
                if parent == id || found.contains(parent) {
                    found.insert(item.id)
                    grew = true
                }
            }
        }
        return found
    }

    /// 刪掉一項，底下的項目一起刪（v12.11.1：使用者確認要一起刪）
    func removeOutline(_ id: UUID) {
        var doomed = outlineDescendants(id)
        doomed.insert(id)
        notebook.outline?.removeAll { doomed.contains($0.id) }
        save()
    }

    /// PDF 自帶的目錄整份搬進「我的大綱」（v12.11.1）：搬過來之後每一項都能改名、加下一層、刪除。
    /// 層級照 PDF 的；folded：面板上收合著的項目，搬過來維持收合。回傳「PDF 的項目 → 搬過來的項目」的編號對照
    func importPDFOutline(_ entries: [PDFOutlineEntry], folded: Set<UUID>) -> [UUID: UUID] {
        var items = notebook.outline ?? []
        var map: [UUID: UUID] = [:]
        var stack: [(depth: Int, id: UUID)] = []
        for entry in entries {
            while let last = stack.last, last.depth >= entry.depth { stack.removeLast() }
            var item = OutlineItem(title: entry.title, pageID: entry.pageID)
            item.parentID = stack.last?.id
            if folded.contains(entry.id) { item.collapsed = true }
            items.append(item)
            map[entry.id] = item.id
            stack.append((entry.depth, item.id))
        }
        notebook.outline = items
        notebook.pdfOutlineImported = true
        save()
        return map
    }

    func texts(of pageID: UUID) -> [TextBox] {
        guard let loc = location(of: pageID) else { return [] }
        return notebook.rows[loc.row].pages[loc.page].texts ?? []
    }

    /// 這一本裡以前就在、沒有記錄的方塊和照片（v12.20.0；InkTie.swift）
    private var untied = Set<UUID>()

    /// exact：上一步、重做放回來的
    func setTexts(_ given: [TextBox], pageID: UUID, exact: Bool = false) {
        guard let loc = location(of: pageID) else { return }
        let previous = notebook.rows[loc.row].pages[loc.page].texts ?? []
        var texts = given
        InkTie.stamp(&texts, previous: previous, seen: &untied, exact: exact)
        if previous != texts {
            notebook.rows[loc.row].pages[loc.page].modified = Date()
            ActivityLog.touch(pageID: pageID)                  // 修改紀錄（v12.9.5）
        }
        notebook.rows[loc.row].pages[loc.page].texts = texts
        save()
    }

    /// 剪去白板的範圍（v12.15.1）
    func clips(of pageID: UUID) -> [PageClip] {
        guard let loc = location(of: pageID) else { return [] }
        let list = notebook.rows[loc.row].pages[loc.page].clips ?? []
        guard list.contains(where: { $0.imageID != nil }) else { return list }
        let gone = ClipSync.removed                            // 白板上那張圖刪掉了：框不顯示（v12.15.3）
        return list.filter { clip in clip.imageID.map { !gone.contains($0) } ?? true }
    }

    func setClips(_ clips: [PageClip], pageID: UUID) {
        guard let loc = location(of: pageID) else { return }
        notebook.rows[loc.row].pages[loc.page].clips = clips.isEmpty ? nil : clips
        save()
    }

    /// 文字方塊之間的連線（v12.13.0；TextLinks.swift）
    func links(of pageID: UUID) -> [BoxLink] {
        guard let loc = location(of: pageID) else { return [] }
        return notebook.rows[loc.row].pages[loc.page].links ?? []
    }

    func setLinks(_ links: [BoxLink], pageID: UUID) {
        guard let loc = location(of: pageID) else { return }
        if notebook.rows[loc.row].pages[loc.page].links ?? [] != links {
            notebook.rows[loc.row].pages[loc.page].modified = Date()
            ActivityLog.touch(pageID: pageID)
        }
        notebook.rows[loc.row].pages[loc.page].links = links.isEmpty ? nil : links
        save()
    }

    func images(of pageID: UUID) -> [ImageBox] {
        guard let loc = location(of: pageID) else { return [] }
        return notebook.rows[loc.row].pages[loc.page].images ?? []
    }

    /// 打開之後從頁面上拿掉過的 HTML 卡片：這一本還開著就可能按上一步拿回來，原始碼不能清（v12.17.81；HTMLSweep.swift）
    private(set) var droppedHTML = Set<String>()
    func selfTestForgetDropped() { droppedHTML = [] }

    func setImages(_ given: [ImageBox], pageID: UUID, exact: Bool = false) {
        guard let loc = location(of: pageID) else { return }
        var images = given
        ImageBox.fitGroupMinis(&images)                        // 整組縮成的小圖（v12.17.85）
        let previous = notebook.rows[loc.row].pages[loc.page].images ?? []
        InkTie.stamp(&images, previous: previous, seen: &untied, exact: exact)
        if previous != images {
            let lost = HTMLSweep.changed(from: previous, to: images, notebook: meta.id)
            droppedHTML.formUnion(lost.ids)
            droppedHTML.formUnion(lost.files)                 // 圖檔也一樣（v12.17.82）
            notebook.rows[loc.row].pages[loc.page].modified = Date()
            ActivityLog.touch(pageID: pageID)                  // 修改紀錄（v12.9.5）
            if isBoard {
                // 從筆記本剪過來的圖刪掉／拿回來：告訴筆記本那邊的框（v12.15.3）
                // 收在小標籤裡的還在（v12.19.0），不算刪掉
                let before = Set(ImageBox.everything(previous).filter { $0.sourceNotebook != nil }.map(\.id))
                let after = Set(ImageBox.everything(images).filter { $0.sourceNotebook != nil }.map(\.id))
                ClipSync.update(removed: before.subtracting(after), added: after.subtracting(before))
            }
        }
        notebook.rows[loc.row].pages[loc.page].images = images
        save()
        // 剛收起來（或重做、復原攤開）：內容先寫進檔案，外面的筆跡之後才拿掉（v12.19.0；BoardPack.swift）
        let packs = Set(images.filter { $0.pack != nil }.map(\.id))
        if !packs.isEmpty, !packs.isSubset(of: previous.filter { $0.pack != nil }.map(\.id)) {
            Store.writeNotebookFirst(meta.id)
            PackPicture.keep(meta.id)                          // 再畫一張給舊版看的（v12.20.1）
        }
    }

    func tapes(of pageID: UUID) -> [TapeBox] {
        guard let loc = location(of: pageID) else { return [] }
        return notebook.rows[loc.row].pages[loc.page].tapes ?? []
    }

    func setTapes(_ tapes: [TapeBox], pageID: UUID) {
        guard let loc = location(of: pageID) else { return }
        if notebook.rows[loc.row].pages[loc.page].tapes ?? [] != tapes {
            notebook.rows[loc.row].pages[loc.page].modified = Date()
            ActivityLog.touch(pageID: pageID)                  // 修改紀錄（v12.9.5）
        }
        notebook.rows[loc.row].pages[loc.page].tapes = tapes
        save()
    }

    func page(_ id: UUID) -> NotePage? {
        guard let loc = location(of: id) else { return nil }
        return notebook.rows[loc.row].pages[loc.page]
    }

    var isOnSidePage: Bool {
        guard notebook.rows.indices.contains(focusRow) else { return false }
        return focusPage != notebook.rows[focusRow].mainIndex
    }

    /// 右上角的頁碼，例如「3 / 10　右 2」
    var pageLabel: String {
        guard notebook.rows.indices.contains(focusRow) else { return "" }
        let row = notebook.rows[focusRow]
        var text = "\(focusRow + 1) / \(notebook.rows.count)"
        let d = focusPage - row.mainIndex
        if d < 0 { text += "　左 \(-d)" }
        if d > 0 { text += "　右 \(d)" }
        return text
    }

    /// 移出頁面的說明（照實際要搬的頁）：「第 3 頁（含 2 張旁頁）」「第 3 頁（只有主頁）」「3　右 1」「共 5 頁」
    func moveSummary(_ pageIDs: [UUID]) -> String {
        let selected = Set(pageIDs)
        var hits: [(row: Int, page: Int)] = []
        for (r, row) in notebook.rows.enumerated() {
            for (p, page) in row.pages.enumerated() where selected.contains(page.id) { hits.append((r, p)) }
        }
        guard let first = hits.first else { return "沒有選到頁面" }
        if hits.count == 1 {
            let row = notebook.rows[first.row]
            if first.page == row.mainIndex {
                return row.pages.count > 1 ? "第 \(first.row + 1) 頁（只有主頁）" : "第 \(first.row + 1) 頁"
            }
            return label(row: first.row, page: first.page)
        }
        let rowsHit = Set(hits.map { $0.row })
        if rowsHit.count == 1 {
            let row = notebook.rows[first.row]
            if hits.count == row.pages.count {
                return "第 \(first.row + 1) 頁（含 \(row.pages.count - 1) 張旁頁）"
            }
        }
        return "共 \(hits.count) 頁"
    }

    /// 加上「這些主頁的所有旁頁」
    func withSidePages(_ pageIDs: [UUID]) -> [UUID] {
        var result = pageIDs
        var seen = Set(pageIDs)
        for row in notebook.rows where row.pages.indices.contains(row.mainIndex) {
            guard seen.contains(row.pages[row.mainIndex].id) else { continue }
            for page in row.pages where !seen.contains(page.id) {
                result.append(page.id)
                seen.insert(page.id)
            }
        }
        return result
    }

    /// 這些頁裡，主頁還有幾張旁頁沒選到（移出時問要不要一起搬）
    func unselectedSideCount(_ pageIDs: [UUID]) -> Int {
        withSidePages(pageIDs).count - Set(pageIDs).count
    }

    var deleteMessage: String {
        guard notebook.rows.indices.contains(focusRow) else { return "刪除目前頁面？" }
        let row = notebook.rows[focusRow]
        if focusPage == row.mainIndex && row.pages.count > 1 {
            return "刪除主頁會連同 \(row.pages.count - 1) 張旁頁一起刪除，無法復原。"
        }
        return "刪除目前頁面？無法復原。"
    }
}

struct NotebookEditorView: View {
    @EnvironmentObject private var library: LibraryModel
    @StateObject private var model: NotebookModel
    @State private var showOverview = false
    @State private var showDeleteConfirm = false
    @State private var showTemplate = false
    @ObservedObject private var penBox = PenBoxModel.shared
    @State private var showPanel = false
    @State private var moveRequest: MoveRequest?            // 移出頁面（⋯ → 移到其他筆記本）
    @State private var showPins = false                     // 白板的圖釘清單（v12.7）
    @State private var showFrames = false                   // 白板的區塊清單
    @AppStorage("tabsCollapsed") private var tabsCollapsed = false      // 分頁那一排收起來（v12.8.4）
    @State private var fullTabsShown = false        // 白板全屏時把分頁那一排叫回來（v12.15.3，視窗左上的 ﹀）
    // 白板上面左右兩個膠囊可以收起來（v12.15.1，使用者要求）：都收起來時那一條不佔位置，浮動視窗可以往上放
    @AppStorage("boardLeftToolsHidden") private var leftToolsHidden = false
    @AppStorage("boardRightToolsHidden") private var rightToolsHidden = false
    @State private var toolRowHeight: CGFloat = 58
    @State private var barsHeight: CGFloat = 72            // 白板上面兩排（含留白）的高度（v12.17.84）
    @State private var barWidth: CGFloat = 0
    private let onClose: (() -> Void)?
    /// 內嵌模式（v12.12.0）：開在白板的浮動視窗裡。沒有分頁那一排、沒有自己的筆盒（用白板的），不鋪滿螢幕
    private let embedded: Bool
    // 白板上開著的浮動視窗（v12.12.0）
    @State private var windows: [BoardWindow] = []
    @State private var tuck = WindowTuck()                 // 視窗先收到左下角（v12.17.85：不放 @State 的開關，按的時候整個編輯畫面才不用重算）
    @StateObject private var drawer = DraftDrawerState()   // 右邊的隨手記（v12.16.0；Drafts.swift）
    @State private var showCardPicker = false
    @State private var cardPickerBoards = false        // 選取畫面列的是白板（子白板的「匯入現有的」）
    @State private var showCardPDF = false

    /// 開在浮動視窗裡時：工具列最左邊的「關閉、放大」由視窗提供（v12.12.3，照 GUGA 排成一排）
    private let windowActions: BoardWindowActions?

    private let jump: WindowJump?

    init(meta: NotebookMeta, onClose: (() -> Void)? = nil, embedded: Bool = false,
         chapter: ChapterRef? = nil, chapterCard: UUID? = nil,
         windowActions: BoardWindowActions? = nil, jump: WindowJump? = nil) {
        // v12.17.69：NotebookModel 一建立就會把整本從檔案讀出來。以前寫在這裡，外面每重畫一次就讀一次
        // （拖白板的浮動視窗、拉隨手記時每一格都讀一次）→ 包進 StateObject 裡，只有第一次才真的建
        _model = StateObject(wrappedValue: Self.makeModel(meta: meta, embedded: embedded, chapter: chapter,
                                                          chapterCard: chapterCard, windowActions: windowActions))
        self.onClose = onClose
        self.embedded = embedded
        self.windowActions = windowActions
        self.jump = jump
    }

    private static func makeModel(meta: NotebookMeta, embedded: Bool, chapter: ChapterRef?, chapterCard: UUID?,
                                  windowActions: BoardWindowActions?) -> NotebookModel {
        let made = NotebookModel(meta: meta, chapter: chapter)
        SelfTest.modelsMade += 1
        made.embedded = embedded
        if let card = chapterCard {
            // 分冊的範圍改了（v12.17.36）：白板上那張卡片跟著記、封面重畫
            made.chapterChanged = { ref in
                for view in NotebookView.openViews.allObjects where view.isBoard {
                    view.updateChapterCard(card, ref: ref)
                }
            }
        }
        if let actions = windowActions {
            made.windowFrame = actions.frame
            let paste = actions.pasteToBoard
            let reveal = actions.revealOnBoard
            made.pasteToBoard = { [weak made] image, notebook, page, rect in
                paste(image, notebook, page, rect, made?.windowFrame ?? CGRect.zero)
            }
            made.revealOnBoard = { [weak made] id in reveal(id, made?.windowFrame ?? CGRect.zero) }
        }
        return made
    }

    /// 分頁下面那一排工具（v12.8.4，以前在系統的工具列裡）
    /// 隨手記抽屜裡的那一本（v12.16.1）
    private var isDraftDrawer: Bool { embedded && model.meta.draftOf != nil }

    private var toolRow: some View {
        Group {
            if isDraftDrawer {
                ViewThatFits(in: .horizontal) {
                    draftRowContent(gap: 16)
                    draftRowContent(gap: 11)
                    ScrollView(.horizontal, showsIndicators: false) {
                        draftRowContent(gap: 9)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }
            } else {
                normalToolRow
            }
        }
        .tint(Color.primary)
        .padding(.horizontal, embedded ? 8 : 16)
        .padding(.vertical, embedded ? 4 : 6)
        .background {
            if !model.isBoard {
                Color.black.ignoresSafeArea(edges: embedded && windowActions?.mode == .float ? [] : .top)      // 筆記本：黑色的工具列（跟以前系統的一樣）；白板：浮在白板上
            }
        }
    }

    /// 隨手記抽屜裡只留一排（v12.16.1，使用者：上面太亂，選字、剪刀不用）：
    /// 左：收起、全螢幕、四方格＋頁數；右：上一步、下一步、新的一頁、放進筆記本
    private func draftRowContent(gap: CGFloat) -> some View {
        HStack(spacing: 8) {
            if let actions = windowActions {
                toolCapsule(gap) {
                    Button(action: actions.close) {
                        Image(systemName: "chevron.right.2")              // 收回右邊
                    }
                    Button(action: actions.mode == .full ? actions.back : actions.expand) {
                        Image(systemName: actions.mode == .full ? "arrow.down.right.and.arrow.up.left"
                                                                : "arrow.up.left.and.arrow.down.right")
                    }
                }
            }
            toolCapsule(gap) {
                Button {
                    model.documentView?.flushAll()
                    withAnimation(.easeOut(duration: 0.2)) { showPanel.toggle() }
                } label: {
                    Label(model.pageLabel, systemImage: "square.grid.2x2")
                        .labelStyle(.titleAndIcon)
                        .monospacedDigit()
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            Spacer(minLength: 0)
            toolCapsule(gap) {
                Button {
                    model.documentView?.performUndo()
                } label: {
                    Image(systemName: "arrow.uturn.backward")
                }
                .disabled(!model.canUndo)
                Button {
                    model.documentView?.performRedo()
                } label: {
                    Image(systemName: "arrow.uturn.forward")
                }
                .disabled(!model.canRedo)
                Button {
                    guard let doc = model.documentView else { return }
                    doc.insertRow(at: doc.model.notebook.rows.count)      // 新的一頁（加在最後面）
                } label: {
                    Image(systemName: "plus.rectangle")
                }
                Menu {
                    Button {
                        Drafts.sendCurrentPage()
                    } label: {
                        Label("這一頁放進筆記本（插在目前這頁後面）", systemImage: "doc.badge.plus")
                    }
                    Text("要放一小塊：用套索圈起來，按「放進筆記本」")
                } label: {
                    Image(systemName: "arrow.left.doc.on.clipboard")
                }
                // v12.17.10（使用者：隨手記要能選範本；預設跟外面那本同方向，要改去範本改）：這一頁換紙張、大小、直橫
                Button {
                    model.documentView?.flushAll()
                    showTemplate = true
                } label: {
                    Image(systemName: "paintpalette")
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    /// 浮動視窗比較窄：旗子、匯出放得下才放（v12.17.85，使用者：話說 flag 不見了——以前視窗放到全螢幕也沒有）
    private enum RowExtras { case all, flag, none }

    @ViewBuilder
    private var normalToolRow: some View {
        // v12.12.1：這一排放不下的時候（直式、分頁收起來、名稱又長），以前整排被擠壓，
        // 左邊的「四宮格＋頁數」變成上下疊、頁數不見，兩邊還超出畫面。
        // 現在準備四種寬度，由寬到窄，用第一個放得下的：按鈕間隔 30 → 20 → 13 → 9，名稱 16 字 → 10 → 6 → 不顯示
        if embedded {
            // 浮動視窗、全屏、分屏：先擠一點，再放不下先收匯出、再收旗子（都在 ⋯ 裡）
            ViewThatFits(in: .horizontal) {
                toolRowContent(gap: 15, titleMax: 0)
                toolRowContent(gap: 11, titleMax: 0)
                toolRowContent(gap: 11, titleMax: 0, extras: .flag)
                toolRowContent(gap: 7, titleMax: 0, extras: .flag)
                toolRowContent(gap: 11, titleMax: 0, extras: .none)
                toolRowContent(gap: 8, titleMax: 0, extras: .none)
                toolRowContent(gap: 6, titleMax: 0, extras: .none)
                // 再窄都放不下：整排可以左右滑（v12.15.1，使用者：放不下就要可以滑）
                ScrollView(.horizontal, showsIndicators: false) {
                    toolRowContent(gap: 6, titleMax: 0, extras: .flag)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
        } else {
            ViewThatFits(in: .horizontal) {
                toolRowContent(gap: model.isBoard ? 22 : 30, titleMax: 16)
                toolRowContent(gap: 20, titleMax: 10)
                toolRowContent(gap: 13, titleMax: 6)
                toolRowContent(gap: 9, titleMax: 0)
                ScrollView(.horizontal, showsIndicators: false) {
                    toolRowContent(gap: 9, titleMax: 0)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
        }
    }

    /// 這一排的內容。gap：膠囊裡按鈕的間隔；titleMax：左上角名稱最多幾個字（0：不顯示名稱）
    /// （AnyView：外面有五到八種寬度可以選，型別不要整排抄好幾次；見 body 上面的說明）
    private func toolRowContent(gap: CGFloat, titleMax: Int, extras: RowExtras = .all) -> AnyView {
        AnyView(toolRowParts(gap: gap, titleMax: titleMax, extras: extras))
    }

    private func toolRowParts(gap: CGFloat, titleMax: Int, extras: RowExtras) -> some View {
        HStack(spacing: embedded ? 8 : (gap < 15 ? 8 : 12)) {
            if showsCloseCapsule {
                if boardCollapsible && leftToolsHidden {
                    revealPill("chevron.right") { leftToolsHidden = false }
                } else {
                    closeAndTitle(titleMax)                        // 分頁收起來時：左上「× │ 名稱」（照 GUGA）
                }
            }
            if embedded, let actions = windowActions {
                toolCapsule(gap) {
                    // 浮著：× 關閉、↗ 全屏。全屏、分屏（v12.15.0，照 GUGA）：‹ 回到浮著的大小；分屏另外有 ↗ 全屏
                    if actions.mode == .float {
                        Button(action: actions.close) {
                            Image(systemName: "xmark")
                        }
                    } else {
                        Button(action: actions.back) {
                            Image(systemName: "chevron.left")
                        }
                    }
                    if actions.mode != .full {
                        Button(action: actions.expand) {
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                        }
                    } else if let toggle = actions.toggleTabs {
                        // 全屏：分頁那一排先收起來，﹀ 叫回來、︿ 再收（v12.15.3，使用者要求）
                        Button(action: toggle) {
                            Image(systemName: actions.tabsShown ? "chevron.up" : "chevron.down")
                        }
                    }
                }
            }
            if !model.isBoard {
                toolCapsule(gap) { leadingTools(extras) }
            }
            Spacer(minLength: 0)
            if boardCollapsible && rightToolsHidden {
                revealPill("chevron.left") { rightToolsHidden = false }
            } else {
                toolCapsule(gap) {
                    trailingTools(extras)
                    if boardCollapsible {
                        Button {
                            withAnimation(.easeInOut(duration: 0.2)) { rightToolsHidden = true }
                        } label: {
                            Image(systemName: "chevron.right")
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    /// 左上「× │ 名稱」那一個膠囊有沒有出來：分頁收起來、或白板分屏（分頁那一排先藏起來）
    private var showsCloseCapsule: Bool { !embedded && (tabsCollapsed || hasSplitWindow) }

    /// 白板藏了狀態列（v12.15.4）：上面那兩排離螢幕上緣留一點距離（v12.15.5，使用者：不要太貼）
    static let topGap: CGFloat = 14
    private var boardTopGap: CGFloat { model.isBoard && !embedded ? Self.topGap : 0 }

    /// 浮動視窗分屏、全屏時蓋到螢幕最上面：它自己的工具列也往下留一點
    private var embeddedTopGap: CGFloat {
        guard embedded, let mode = windowActions?.mode, mode != .float else { return 0 }
        return Self.topGap
    }

    /// 白板工具列那一條的高度（分屏的視窗往上蓋過它；左上空著時浮著的視窗也可以往上移進去）
    private var windowTopExtend: CGFloat { (hasFullWindow || boardToolsFloating) ? 0 : toolRowHeight }

    /// 白板（不是浮動視窗裡的）上面的膠囊可以收起來
    private var boardCollapsible: Bool { model.isBoard && !embedded }

    /// 收起來的膠囊：一顆小圓鈕，點了放回來
    private func revealPill(_ symbol: String, show: @escaping () -> Void) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.2)) { show() }
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .bold))
                .frame(width: 40, height: 40)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .modifier(GlassCapsule())
    }

    /// 白板上面兩個膠囊都收起來了：那一條不放在上面佔位置，兩顆小圓鈕浮在白板上
    private var boardToolsFloating: Bool {
        boardCollapsible && rightToolsHidden && (leftToolsHidden || !showsCloseCapsule)
    }

    /// 分屏時白板的東西讓到右半邊
    private var splitPad: CGFloat {
        guard hasSplitWindow else { return 0 }
        let fraction = windows.first(where: { $0.mode == .split })?.split ?? 0.5
        let width = max(barWidth, model.documentView?.bounds.width ?? 0)
        return (width * fraction).rounded()
    }

    private var splitWindowID: UUID? { hasSplitWindow ? windows.first(where: { $0.mode == .split })?.id : nil }

    /// 白板上有分屏的浮動視窗
    private var hasSplitWindow: Bool { model.isBoard && !embedded && windows.contains(where: { $0.mode == .split }) }

    /// 一個膠囊（v12.8.7：符號粗一點；iOS 26 以上用系統的玻璃，跟以前系統工具列的樣子一樣）
    private func toolCapsule<Content: View>(_ gap: CGFloat, @ViewBuilder _ content: () -> Content) -> AnyView {
        let row = HStack(spacing: gap) {                           // v12.9.8：筆記本的按鈕比較多，間隔拉開
            content()
        }
        .font(.system(size: embedded ? 16 : 19, weight: .semibold))
        .padding(.horizontal, embedded ? 12 : 18)
        .frame(height: embedded ? 38 : 46)
        return AnyView(row.modifier(GlassCapsule()))
    }

    /// 分頁收起來時左上角（v12.8.8，照 GUGA）：× 回首頁，右邊是名稱
    /// 改這一本的名字（左上的名稱點兩下）
    private func renameThis() {
        let id = model.meta.id
        let current = library.notebook(id)?.title ?? model.meta.title
        TextPrompt.show(title: model.isBoard ? "白板名稱" : "筆記本名稱", initial: current) { text in
            let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, name != current else { return }
            model.documentView?.flushAll()
            library.renameNotebook(id, to: name)
        }
    }

    private func closeAndTitle(_ titleMax: Int) -> some View {
        HStack(spacing: 14) {
            Button {
                library.goHome()
            } label: {
                Image(systemName: "xmark")
            }
            if titleMax > 0 {
                Rectangle()
                    .fill(Color.secondary.opacity(0.4))
                    .frame(width: 1, height: 22)
                let title = model.chapter != nil ? model.displayTitle : (library.notebook(model.meta.id)?.title ?? model.meta.title)
                Text(title.count > titleMax ? String(title.prefix(titleMax - 1)) + "…" : title)
                    .font(.system(size: 17, weight: .semibold))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) { renameThis() }       // 點兩下改名（v12.15.3，使用者要求）
            }
            if boardCollapsible {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) { leftToolsHidden = true }
                } label: {
                    Image(systemName: "chevron.left")
                }
            }
        }
        .font(.system(size: 19, weight: .semibold))
        .padding(.horizontal, 18)
        .frame(height: 46)
        .modifier(GlassCapsule())
    }

    /// 分頁收起來時：﹀ 放回來（放在 ＋ 的右邊）
    @ViewBuilder
    private var expandTabsButton: some View {
        if tabsCollapsed && !embedded {                           // 浮動視窗裡不放（v12.15.0）
            Button {
                withAnimation(.easeInOut(duration: 0.2)) { tabsCollapsed = false }
            } label: {
                Image(systemName: "chevron.down")
            }
        }
    }

    /// 左邊：面板（顯示頁數）、概覽、剪刀（白板沒有）
    @ViewBuilder
    private func leadingTools(_ extras: RowExtras) -> some View {
        Button {
            model.documentView?.flushAll()
            withAnimation(.easeOut(duration: 0.2)) { showPanel.toggle() }
        } label: {
            Label(model.pageLabel, systemImage: "square.grid.2x2")
                .labelStyle(.titleAndIcon)
                .monospacedDigit()
                .lineLimit(1)
                .fixedSize()                                   // v12.12.1：不管多擠，圖示和頁數都排成一列、不換行
        }
        Button {
            model.documentView?.flushAll()
            showOverview = true
        } label: {
            Image(systemName: "rectangle.split.3x3")
        }
        CropButton(model: model)
        if !model.isBoard { TextSelectButton(model: model) }
    }

    /// 右邊：復原、重做；白板：旗子、圖釘、區塊、＋；筆記本：反相、書籤、旗子、新增頁面；最後是 ⋯
    @ViewBuilder
    private func trailingTools(_ extras: RowExtras) -> some View {
        Button {
            model.documentView?.performUndo()
        } label: {
            Image(systemName: "arrow.uturn.backward")
        }
        .disabled(!model.canUndo)
        Button {
            model.documentView?.performRedo()
        } label: {
            Image(systemName: "arrow.uturn.forward")
        }
        .disabled(!model.canRedo)
        if model.isBoard {
            if extras != .none { PlaceMarkButton(model: model) }     // 白板也有跳回記號（v12.16.1，使用者要求）
            BoardToolbarButtons(model: model, showPins: $showPins, showFrames: $showFrames)
            expandTabsButton
        } else {
            InvertButton(model: model)                         // 頁面反相（v12.15.11）；長按選哪一種（v12.19.0，PageInvert.swift）
            Button {
                model.toggleBookmark()
            } label: {
                Image(systemName: model.isBookmarked ? "bookmark.fill" : "bookmark")
                    .foregroundStyle(model.isBookmarked ? Color.orange : Color.primary)
            }
            // 筆記本不放圖釘了，這個位子放旗子（v12.20.1，使用者）；浮動視窗太窄的時候旗子在 ⋯ 裡（v12.17.85）
            if extras != .none { PlaceMarkButton(model: model) }
            NewPageMenu(model: model)
            expandTabsButton
        }
        if extras == .all { ExportToolButton(model: model) }       // 匯出放到外面（v12.17.79，使用者要求）；放不下的時候在 ⋯ 裡
        if model.isBoard {
            BoardSettingsButton(model: model)                 // 白板：齒輪 → 白板樣式的面板（v12.9.1，照 GUGA）
        } else {
            NotebookMoreMenu(model: model, flags: extras == .none, showPins: $showPins,
                             showDeleteConfirm: $showDeleteConfirm, showTemplate: $showTemplate,
                             moveRequest: $moveRequest)
            .popover(isPresented: $showPins) {
                PinListView(model: model, close: { showPins = false })
            }
        }
    }

    /// 白板的分頁、工具列畫在浮動視窗底下（v12.17.84，使用者：浮窗要可以再上一層，蓋住左上右上）
    private var barsUnder: Bool { model.isBoard && !embedded }

    /// 上面兩排：分頁、工具列
    private var topBars: some View {
        VStack(spacing: 0) {
            // 分頁那一排可以收起來（︿）；浮動視窗裡沒有；白板分屏時先藏起來（v12.15.1，左半邊整個給視窗）
            // 全屏（v12.15.2，使用者要求）也先把分頁那一排收起來
            // 全屏時可以從視窗左上的 ﹀ 叫回來（v12.15.3）
            // 隨手記全開（v12.17.42）：分頁、工具列都藏起來，抽屜蓋滿整個畫面
            if !embedded && !hasSplitWindow && !drawer.coversBars && (hasFullWindow ? fullTabsShown : !tabsCollapsed) { NotebookTabBar() }
            // 白板上有全屏的視窗：白板自己的工具列先收起來（v12.15.0）；兩個膠囊都收起來也不佔位置（v12.15.1）
            if !hasFullWindow && !boardToolsFloating && !drawer.coversBars {
                toolRow
                    .padding(.top, embeddedTopGap)
                    .modifier(SplitPad(tuck: tuck, window: splitWindowID, pad: splitPad))
                    .background(GeometryReader { g in
                        Color.clear
                            .onAppear { toolRowHeight = g.size.height }
                            .onChange(of: g.size.height) { _, h in toolRowHeight = h }
                    })
            }
        }
        .padding(.top, drawer.coversBars ? 0 : boardTopGap)   // 白板沒有狀態列：上面留一點距離，不要貼著螢幕邊（v12.15.5）
        .background(
            // 量上面兩排的高度，告訴白板：那一塊的觸控交給按鈕（v12.8.8）
            GeometryReader { g in
                Color.clear
                    .onAppear {
                        model.documentView?.topBarHeight = g.size.height; barsHeight = g.size.height
                        if g.size.width > 0 { barWidth = g.size.width }
                    }
                    .onChange(of: g.size) { _, size in
                        model.documentView?.topBarHeight = size.height; barsHeight = size.height
                        // 上面兩排都藏起來時這裡量到 0：保留上一次的寬度（v12.15.2：分屏時左邊的小圓鈕跑到視窗上面）
                        if size.width > 0 { barWidth = size.width }
                    }
            }
        )
    }

    /// v12.17.86：一定要像這樣分段，不可以再接成一長串。
    /// 每接一個 .sheet、.overlay、.onChange，整個畫面的型別就多包一層；第一次顯示時系統要把型別從外往內一層一層解開，
    /// 一層用掉十幾 KB 的堆疊。實機的主執行緒只有 1 MB（模擬器是 8 MB，所以以前測不出來），包到六十層就用完，一打開筆記本就閃退
    /// （v12.17.84、v12.17.85）。AnyView 把前面包好的收起來，後面從第一層重新算。用了多少看 StackGauge，每個場景都會印
    var body: some View {
        let board = AnyView(boardPart)
        let bars = AnyView(barsPart(board))
        let sheets = AnyView(sheetsPart(bars))
        let life = AnyView(lifePart(sheets))
        let cards = AnyView(cardsPart(life))
        morePart(cards)
    }

    /// 一：紙（白板或一頁一頁）、上面兩排、白板上的浮動視窗
    private var boardPart: some View {
        DocumentRepresentable(model: model)
            // 白板（v12.8）：白板一路鋪到最上面，工具列浮在白板上（上面不要有一條黑色）
            .ignoresSafeArea(edges: embedded ? Edge.Set() : (model.isBoard ? Edge.Set.all : Edge.Set.bottom))
            .modifier(BoardStatusBar(hidden: model.isBoard && !embedded))   // 白板：最上面時間、網路那一列拿掉（v12.15.4，使用者要求）
            .background {
                // 筆記本裡隨手記全開：分頁、工具列收起來後，時間那一列會露出白底，鋪成黑的跟抽屜一樣（v12.17.69）
                if drawer.coversBars && !model.isBoard { Color.black.ignoresSafeArea(edges: .top) }
            }
            .overlay(alignment: .top) {
                if barsUnder { AnyView(topBars).offset(y: -barsHeight) }
            }
            .overlay(alignment: .top) {
                // 白板上面兩個膠囊都收起來（v12.15.1）：兩顆小圓鈕浮在白板上，點了放回來
                if boardToolsFloating {
                    HStack {
                        if showsCloseCapsule {
                            revealPill("chevron.right") { leftToolsHidden = false }
                        }
                        Spacer()
                        revealPill("chevron.left") { rightToolsHidden = false }
                    }
                    .padding(.leading, 16)
                    .modifier(SplitPad(tuck: tuck, window: splitWindowID, pad: splitPad))
                    .padding(.trailing, 16)
                    .padding(.top, 6 + boardTopGap)
                }
            }
            .overlay {
                // 白板上的浮動視窗（v12.12.0）：在白板、上面兩排的上面、筆盒下面
                if model.isBoard && !embedded {
                    BoardWindowsLayer(windows: $windows, tuck: tuck,
                                      topExtend: windowTopExtend + Self.topGap,
                                      floatTop: 6 - barsHeight,          // 可以一路拖到螢幕最上面（v12.17.84）
                                      snapTop: (showsCloseCapsule && !leftToolsHidden) ? 8 : 6 - windowTopExtend,
                                      tabsShown: fullTabsShown,
                                      toggleTabs: { withAnimation(.easeInOut(duration: 0.2)) { fullTabsShown.toggle() } },
                                      openCard: { id, target in openWindow(id, jump: target) },
                                      pasteToBoard: { image, notebook, page, rect, windowFrame in
                                          model.documentView?.placeClip(image, notebook: notebook, page: page, rect: rect,
                                                                        avoiding: windowFrame)
                                      },
                                      revealOnBoard: { id, windowFrame in
                                          model.documentView?.revealBoardImage(id, avoiding: windowFrame)
                                      },
                                      close: { closeWindow($0) },
                                      openAsTab: { window in
                                          closeWindow(window)
                                          model.documentView?.flushAll()
                                          library.expandOpen(window.meta)       // 放大成整個畫面（v12.12.3：從中間放大，不是從右邊滑進來）
                                      },
                                      renameCard: { window in
                                          TextPrompt.show(title: "卡片上的標題", initial: window.meta.title) { text in
                                              model.documentView?.updateCards(for: window.meta, caption: text)
                                          }
                                      },
                                      moveHome: { window in
                                          library.setBoardHome(window.meta.id, board: nil)
                                          model.documentView?.showMessage("house", "「\(window.meta.title)」搬到首頁了，卡片還是連得到")
                                      },
                                      isInBoard: { library.notebook($0.meta.id)?.boardID != nil })
                }
            }
    }

    /// 二：隨手記、筆盒、左邊的面板、上面兩排的位置
    private func barsPart(_ inner: AnyView) -> some View {
        inner
            .overlay {
                // 隨手記（v12.16.0）：右邊緣的小把手、拉出來的抽屜；在筆盒下面
                if !embedded && model.meta.draftOf == nil {
                    DraftDrawerLayer(parent: model, state: drawer)
                }
            }
            .overlay {
                // 筆盒：拖把手可以停靠在上下左右（浮動視窗裡不放：用白板的那一個）
                if !embedded {
                    GeometryReader { geo in
                        // 下面留多少問視窗：GeometryReader 的會把鍵盤也算進去，筆盒就會跟著鍵盤動
                        PenBoxView(box: penBox, containerSize: geo.size,
                                   bottomInset: model.documentView?.window?.safeAreaInsets.bottom ?? geo.safeAreaInsets.bottom,
                                   leftCorner: model.isBoard && !windows.isEmpty ? 220 : 170)      // 開著浮動視窗：左下角多一顆「收起視窗」
                            .frame(width: geo.size.width, height: geo.size.height)
                    }
                    .coordinateSpace(name: "penbox")
                    .ignoresSafeArea(.keyboard)                    // v12.9.8：鍵盤出來時筆盒留在原地，不要被推上去蓋住文字工具列
                }
            }
            .overlay(alignment: .topLeading) {
                // 左邊的面板：縮略圖、書籤、大綱
                if showPanel {
                    NotePanel(model: model, close: { withAnimation(.easeOut(duration: 0.2)) { showPanel = false } },
                          onMove: { id in
                              model.documentView?.flushAll()
                              moveRequest = MoveRequest(pageIDs: [id])
                          })
                        .frame(width: 340)
                        .frame(maxHeight: .infinity)
                        .padding(12)
                        .transition(.move(edge: .leading).combined(with: .opacity))
                }
            }
            // v12.8.4：系統的工具列（navigation bar）會被上面的分頁蓋住、看不到，改成自己排：
            // 最上面一排分頁，下面一排工具（兩個膠囊：左邊面板、概覽、剪刀；右邊復原、重做…⋯）。白板的話兩排都浮在白板上
            .toolbar(.hidden, for: .navigationBar)
            .safeAreaInset(edge: .top, spacing: 0) {
                // 白板（v12.17.84）：這裡只留位置，真的那兩排畫在浮動視窗底下（topBars），視窗才蓋得過去
                if barsUnder { Color.clear.frame(height: barsHeight).allowsHitTesting(false) } else { AnyView(topBars) }
            }
    }

    /// 三：跳出來的畫面（概覽、搬頁、匯出、範本、相簿）
    private func sheetsPart(_ inner: AnyView) -> some View {
        inner
            .fullScreenCover(isPresented: $showOverview, onDismiss: { model.documentView?.refocus() }) {
                OverviewSheet(model: model, library: library)
            }
            .sheet(item: $moveRequest) { request in
                if request.within {
                    WithinMoveSheet(model: model, request: request) { count in
                        model.documentView?.showMessage("arrow.up.arrow.down", "已移動 \(count) 頁")
                    }
                } else {
                MovePagesSheet(library: library, sourceID: model.meta.id,
                               summary: { sides in model.moveSummary(sides ? model.withSidePages(request.pageIDs) : request.pageIDs) },
                               sideCount: request.askSides ? model.unselectedSideCount(request.pageIDs) : 0,
                               copy: request.copy) { target, sides, at in
                    let ids = request.askSides && sides ? model.withSidePages(request.pageIDs) : request.pageIDs
                    let count = request.copy ? (model.documentView?.copyPages(ids, to: target.id, at: at) ?? 0)
                                             : (model.documentView?.movePages(ids, to: target.id, at: at) ?? 0)
                    if count > 0 {
                        library.touchNotebook(target.id)
                        model.documentView?.showMessage(request.copy ? "doc.on.doc" : "tray.and.arrow.up",
                                                        (request.copy ? "已複製到「" : "已移到「") + "\(target.title)」\(count) 頁")
                    }
                }
                }
            }
            // 匯出面板（v12.17.79）
            .sheet(item: $model.exportRequest, onDismiss: { model.documentView?.refocus() }) { request in
                ExportSheet(model: model, request: request)
                    .presentationSizing(.page)
            }
            .overlay(alignment: .bottom) { ExportProgressPill(notebook: model.meta.id) }
            .sheet(isPresented: $showTemplate) {
                templateSheet
            }
            .confirmationDialog(model.deleteMessage, isPresented: $showDeleteConfirm, titleVisibility: .visible) {
                Button("刪除", role: .destructive) { model.documentView?.deleteCurrentPage() }
            }
            .overlay(alignment: .top) {
                // 最近刪除裡打開的（v12.6）：只能看
                if model.meta.deletedAt != nil {
                    Label("最近刪除裡的筆記本只能看；要改請先在「最近刪除」長按復原", systemImage: "lock")
                        .font(.callout)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Capsule().fill(.regularMaterial))
                        .padding(.top, 8)
                }
            }
            .modifier(InsertPickers(model: model))               // 相簿、相機、檔案的選取畫面（v12.3）
    }

    /// 四：打開、關掉時要做的事；筆盒變了
    private func lifePart(_ inner: AnyView) -> some View {
        inner
            .onAppear {
                if let target = jump {
                    // 開視窗時就要跳到某個地方（白板上剪下來的圖的 ‹）：等這一本回到上次的位置之後再跳
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
                        model.documentView?.jumpTo(pageID: target.page, rect: target.rect)
                    }
                }
                if !embedded, let pending = library.pendingJump, pending.notebook == model.meta.id {
                    // 從別本的跳轉捷徑打開的（v12.15.11）：等回到上次的位置之後跳到那一頁
                    library.pendingJump = nil
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                        model.documentView?.followJump(PageJump(notebook: nil, page: pending.page))
                    }
                }
                if SelfTest.scene == "pagepos", !embedded, model.notebook.rows.count > 3 {   // 自動測試：位置選單
                    let id = model.notebook.rows[3].pages[0].id
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { moveRequest = MoveRequest(pageIDs: [id], within: true) }
                }
                if SelfTest.scene == "outline" || SelfTest.scene == "pdfoutline" || SelfTest.scene == "outlinedrag" {   // 自動測試：打開左邊面板（NotePanel 會自己切到大綱）
                    DispatchQueue.main.asyncAfter(deadline: .now() + 3) { showPanel = true }
                }
                if SelfTest.scene == "overviewlook", !embedded {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { showOverview = true }
                }
                if SelfTest.scene == "copypage", !embedded { PageCopySelfTest.openPanel = { showPanel = true } }
                if !embedded && model.meta.draftOf == nil {
                    // 隨手記（v12.16.0）：換了一本、或隔很久才進來 → 上一次的主題結束；右邊緣往內滑拉出來
                    Drafts.library = library
                    Drafts.enter(model.meta.id)
                    let state = drawer
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                        // 從右邊緣往內滑：抽屜跟著手指出來（v12.16.1）
                        model.documentView?.onRightEdgePan = { phase, x, velocity in
                            switch phase {
                            case .began, .changed: state.drag = x
                            case .ended: state.drag = x; state.released = velocity
                            default: state.drag = x; state.released = 2000          // 被打斷：收回去
                            }
                        }
                    }
                    if SelfTest.scene == "drafts" || (SelfTest.scene == "draftend" && !SelfTest.sceneDone) {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { state.open = true }
                    }
                    if SelfTest.scene == "draftfull" {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 9) {
                            let w = model.documentView?.window?.bounds.width ?? 1
                            let left = Drafts.edgeX ?? -1
                            SelfTest.show("設定：拉出來就全螢幕＝\(DraftDrawerState.opensFull ? "開" : "關")\n"
                                          + "拉到 55% 放手 → 全開＝\(state.full ? "是" : "否")（應該是）、抽屜左邊 \(Int(left))（應該 0）、畫面寬 \(Int(w))\n"
                                          + "上面分頁、工具列藏起來＝\(state.coversBars ? "是" : "否")（應該是）")
                        }
                    }
                    if SelfTest.scene == "draftpull" || SelfTest.scene == "draftfull" {
                        // 自動測試：假裝手指從右邊緣拉到畫面 55% 的地方放開
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                            let w = model.documentView?.window?.bounds.width ?? 1000
                            Task { @MainActor in
                                var x = w
                                while x > w * 0.55 {
                                    x -= w * 0.45 / 30
                                    state.drag = x
                                    try? await Task.sleep(nanoseconds: 16_000_000)
                                }
                                state.released = 0
                            }
                        }
                    }
                }
                if !embedded, model.isBoard, let saved = SessionRestore.takeWindows(board: model.meta.id) {
                    // v12.16.0：6 小時內重進 App，離開時開著的浮動視窗照原樣開回來
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { restoreWindows(saved) }
                }
                if !embedded {                                   // 浮動視窗裡：筆盒是白板的，不要換成這一本的筆
                    penBox.onBoard = model.isBoard
                    penBox.enterNotebook(model.meta.id)          // 這本筆記本自己的筆（v12.3）
                }
                applyPenBoxTool()
                let lib = library
                model.library = lib
                let title = model.meta.title
                let folder = model.meta.folderID
                model.trashPages = { [weak lib] rows in
                    lib?.trashDeletedPages(rows, title: title, folder: folder)
                }
                let boardID = model.meta.id
                model.importDocument = { [weak lib] url in
                    guard let lib = lib, let meta = lib.importDocument(from: url, into: folder) else { return nil }
                    lib.setBoardHome(meta.id, board: boardID)
                    return lib.notebook(meta.id) ?? meta
                }
            }
            .onChange(of: penBox.version) { _, _ in
                applyPenBoxTool()
            }
            // 左下角、右下角那幾顆讓開筆盒。v12.17.86：慢慢移過去，以前是一下子跳過去
            .onChange(of: penBox.dock) { _, _ in penBox.coversMoved() }
            .onChange(of: penBox.minimized) { _, _ in penBox.coversMoved() }
            .onChange(of: penBox.corner) { _, _ in penBox.coversMoved() }
            .onChange(of: library.openNotebook?.id) { old, new in
                // v12.17.50：換掉正在看的白板（回首頁、換分頁）那一刻白板還在畫面上 → 拍下來當封面
                // （關掉後 SwiftUI 不一定把畫面拿掉，所以不能等 willMove(toWindow:)）
                if !embedded, old == model.meta.id, new != old { model.documentView?.saveLeaveCover() }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
                // 開著白板直接回 iPad 主畫面：也存一張
                if !embedded, library.openNotebook?.id == model.meta.id { model.documentView?.saveLeaveCover() }
            }
            .onDisappear {
                model.documentView?.closeVoice()
                model.documentView?.flushAll()
                if !embedded { penBox.leaveNotebook(model.meta.id) }
                if model.meta.deletedAt == nil { library.touchNotebook(model.meta.id) }
            }
    }

    /// 五：白板上放筆記本（v12.12.0）、浮動視窗、跳到別的地方
    private func cardsPart(_ inner: AnyView) -> some View {
        inner
            .onChange(of: model.cardRequest) { _, request in
                guard let request = request else { return }
                model.cardRequest = nil
                handleCardRequest(request)
            }
            .onChange(of: model.cardOpen) { _, open in
                if let open = open { openWindow(open.notebookID, jump: open.jump, chapter: open.chapter, card: open.card) }
            }
            .onChange(of: hasFullWindow) { _, full in
                if full { fullTabsShown = false }
            }
            .onChange(of: windows) { _, list in
                if list.isEmpty { tuckWindows(false, animated: false) }
                if !embedded, model.isBoard { SessionRestore.saveWindows(board: model.meta.id, list, tucked: tuck.tucked) }
                // 分屏（v12.15.0）：白板左下角的按鈕讓到右半邊
                guard let doc = model.documentView else { return }
                updateBoardLeftInset(list, tucked: tuck.tucked)
                // 左下角第一顆「收起視窗」：有視窗才出現
                doc.boardWindowCount = list.count
                doc.boardWindowsTucked = tuck.tucked
                doc.onToggleWindows = { tuckWindows(!tuck.tucked) }
            }
            .onChange(of: windowActions?.frame) { _, frame in
                if let frame = frame { model.windowFrame = frame }
            }
            .onChange(of: jump) { _, target in
                if let target = target { model.documentView?.jumpTo(pageID: target.page, rect: target.rect) }
            }
            .onChange(of: model.openJump) { _, target in
                // 跳轉捷徑指到別本（v12.15.11）：開成分頁，打開後跳到那一頁
                guard let target = target, let id = target.notebook else { return }
                model.openJump = nil
                guard let meta = library.notebook(id), meta.deletedAt == nil else {
                    model.documentView?.showMessage("questionmark.folder", "找不到那本筆記本（可能被刪掉了）")
                    return
                }
                library.pendingJump = target
                model.documentView?.flushAll()
                library.openNotebook = meta
            }
    }

    /// 六：認字的結果、捷徑、選取文字、選筆記本、選章
    private func morePart(_ inner: AnyView) -> some View {
        inner
            .sheet(item: $model.ocrResult) { result in
                OCRSheet(result: result)
            }
            .sheet(item: $model.jumpRequest) { request in
                JumpPickerSheet(library: library, currentID: model.meta.id, currentTitle: model.meta.title,
                                currentRows: model.notebook.rows, isBoard: model.isBoard,
                                frames: model.notebook.frames ?? [], pins: model.notebook.pins ?? []) { jump, label in
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                        model.documentView?.placeJump(jump, label: label, at: request.point)
                    }
                }
            }
            .overlay(alignment: .bottom) {
                if model.textSelectActive && !embedded {
                    // 選取文字中：下面一條說明、辨識文字、完成
                    HStack(spacing: 14) {
                        Image(systemName: "character.cursor.ibeam")
                        Text("長按字開始選，選好按「拷貝」")
                            .font(.callout)
                        Button {
                            model.documentView?.recognizeCurrentPage()
                        } label: {
                            Label("辨識這頁的文字", systemImage: "text.viewfinder")
                        }
                        .buttonStyle(.bordered)
                        Button("完成") { model.documentView?.setTextSelectMode(false) }
                            .buttonStyle(.borderedProminent)
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                    .modifier(GlassCapsule())
                    .padding(.bottom, 24)
                }
            }
            .onChange(of: model.cardTab) { _, open in
                guard let open = open else { return }
                guard let meta = library.notebook(open.notebookID), meta.deletedAt == nil else {
                    model.documentView?.showMessage("questionmark.folder", "找不到這本筆記本（可能被刪掉了）")
                    return
                }
                if let window = windows.first(where: { $0.meta.id == meta.id }) { closeWindow(window) }
                model.documentView?.flushAll()
                library.expandOpen(meta)
            }
            .sheet(isPresented: $showCardPicker) {
                CardNotebookPicker(library: library, boardID: model.meta.id, boards: cardPickerBoards, pick: { metas in
                    if metas.count == 1 { model.documentView?.placeCard(for: metas[0]) } else { model.documentView?.placeCards(for: metas) }
                }, pickChapters: { meta, refs in
                    model.documentView?.placeChapterCards(for: meta, refs)
                })
            }
            .sheet(item: $model.chapterPick) { req in
                ChapterPickSheet(meta: req.meta) { refs in
                    model.documentView?.placeChapterCards(for: req.meta, refs, at: req.at)
                }
            }
    }

    // MARK: 白板上的筆記本（v12.12.0）

    /// 6 小時內重進 App：把離開時開著的浮動視窗開回來（找不到、被刪掉的那本就跳過）
    private func restoreWindows(_ saved: SavedBoardWindows) {
        guard windows.isEmpty else { return }
        var list: [BoardWindow] = []
        for item in saved.windows.prefix(3) {
            guard item.notebook != model.meta.id, let meta = library.notebook(item.notebook), meta.deletedAt == nil else { continue }
            var window = BoardWindow(meta: meta, frame: item.frame)
            window.chapter = item.chapter
            window.card = item.card
            window.mode = SessionRestore.mode(item.mode)
            window.aspect = item.aspect
            window.split = item.split
            list.append(window)
        }
        guard !list.isEmpty else { return }
        windows = list
        if saved.tucked { tuckWindows(true, animated: false, list: list) }
    }

    /// 左下角那顆：視窗全部先收起來、再拿出來（v12.17.85：縮進那顆按鈕、從那顆按鈕長出來）
    private func tuckWindows(_ on: Bool, animated: Bool = true, list: [BoardWindow]? = nil) {
        guard on != tuck.tucked else { return }
        let list = list ?? windows
        let doc = model.documentView
        let moves = animated && doc != nil
        tuck.set(on, windows: list.map(\.id), at: doc?.windowsTuckPoint ?? .zero, animated: moves)
        if !embedded, model.isBoard { SessionRestore.saveWindows(board: model.meta.id, list, tucked: on) }
        updateBoardLeftInset(list, tucked: on)            // v12.16.0：視窗收起來時，百分比那一排回到左下角
        doc?.setWindowsTucked(on, animated: moves)
    }

    /// 分屏時白板左下角那一排（收起視窗、百分比、鎖頭）往右讓開；視窗收起來（暫時全部不顯示）時回到左下角
    private func updateBoardLeftInset(_ list: [BoardWindow], tucked: Bool) {
        guard let doc = model.documentView else { return }
        let fraction = tucked ? nil : list.first(where: { $0.mode == .split })?.split
        doc.boardLeftInset = fraction.map { (doc.bounds.width * $0).rounded() } ?? 0
    }

    private func handleCardRequest(_ request: CardRequest) {
        switch request {
        case .newNotebook:
            TextPrompt.show(title: "新筆記本的名稱（放在這張白板裡）", initial: "未命名筆記本") { text in
                let created = library.addNotebook(inBoard: model.meta, title: text)
                model.documentView?.placeCard(for: created)
                openWindow(created.id)
            }
        case .importExisting:
            cardPickerBoards = false
            showCardPicker = true
        case .importBoard:
            cardPickerBoards = true
            showCardPicker = true
        case .newBoard:
            // 子白板（v12.14.0）：一張新的白板，家在這張白板裡（首頁不列，「白板裡的檔案」看得到），跟新白板一樣大
            TextPrompt.show(title: "子白板的名稱（放在這張白板裡）", initial: "未命名白板") { text in
                let created = library.addBoard(in: model.meta.folderID, title: text, width: 100 * 842, height: 100 * 595)
                library.setBoardHome(created.id, board: model.meta.id)
                let meta = library.notebook(created.id) ?? created
                model.documentView?.placeCard(for: meta)
                openWindow(meta.id)
            }
        case .closeWindow(let id):
            for window in windows where window.meta.id == id { closeWindow(window) }
        case .importPDF:
            // v12.14.0：跟「文件」同一個選取畫面（白板上可以選 PDF、Markdown、圖片）。
            // 以前另外掛一個選取畫面，同一個畫面掛兩個同類的只有一個會作用
            model.documentView?.insertFromToolbar(InsertKind.filesMany)
        }
    }

    /// 開一本的浮動視窗（已經開著就拿到最上面）。最多同時 3 個，超過就收掉最早開的
    /// 白板上有全屏的浮動視窗
    private var hasFullWindow: Bool { model.isBoard && !embedded && windows.contains(where: { $0.mode == .full }) }

    private func openWindow(_ id: UUID, jump target: WindowJump? = nil, chapter: ChapterRef? = nil, card: UUID? = nil) {
        // 浮動視窗裡的白板（白板裡放白板）：自己沒有地方放視窗，交給最外面那張白板開（v12.13.0；以前按了沒反應）
        if embedded {
            if let actions = windowActions {
                actions.openCard(id, target)
            } else {
                model.documentView?.showMessage("macwindow.on.rectangle", "這裡不能再開浮動視窗")
            }
            return
        }
        guard id != model.meta.id else {
            model.documentView?.showMessage("rectangle.dashed", "這張卡片連到的就是現在這張白板")
            return
        }
        guard let meta = library.notebook(id), meta.deletedAt == nil else {
            model.documentView?.showMessage("questionmark.folder", "找不到這本筆記本（可能被刪掉了）")
            return
        }
        tuckWindows(false)
        // 同一本的整本、各章分冊是不同的視窗；同一本開兩個視窗，兩邊同時寫同一頁會互相蓋掉 → 先關掉另一個（v12.17.36）
        if let i = windows.firstIndex(where: { $0.meta.id == id && $0.card == card && $0.chapter == chapter }) {
            var existing = windows.remove(at: i)
            if let target = target { existing.jump = target }     // 已經開著：直接跳過去
            windows.append(existing)
            return
        }
        if windows.contains(where: { $0.meta.id == id }) {
            // 先把開著的那個存好，新的視窗才讀得到最新的
            for v in NotebookView.openViews.allObjects where v.model.meta.id == id && v.model.embedded {
                v.flushAll()
                v.model.save()
            }
            for other in windows where other.meta.id == id { closeWindow(other) }
        }
        if windows.count >= 3 { closeWindow(windows[0]) }
        var window = BoardWindow(meta: meta, frame: nil)
        window.chapter = chapter
        window.card = card
        window.jump = target
        // 預設的視窗照第一頁的比例（v12.15.1）；白板沒有比例
        let data = Store.loadNotebook(meta.id)
        if data.board != true, let first = data.rows.first?.pages.first, first.spec.width > 0 {
            window.aspect = first.spec.height / first.spec.width
        }
        if let forced = SelfTest.windowFrame { window.frame = forced }
        if let forced = SelfTest.windowMode { window.mode = forced }   // 自動測試：一開就是分屏／全屏
        windows.append(window)
    }

    /// 關掉浮動視窗：裡面的筆記本會自己存檔；白板上那張卡片的封面換成最新的
    private func closeWindow(_ window: BoardWindow) {
        windows.removeAll { $0.id == window.id }
        let meta = library.notebook(window.meta.id) ?? window.meta
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {       // 等那一本存好
            model.documentView?.updateCards(for: meta, caption: nil)
        }
    }

    private func applyPenBoxTool() {
        guard let doc = model.documentView else { return }
        if penBox.selection == .frame && !model.isBoard { return }   // 浮動視窗裡的筆記本：區塊工具是白板的，不理它（v12.12.0）
        doc.setCutterMode(penBox.selection == .cutter)        // 割刀（v12.17.12）
        if penBox.selection == .cutter {
            doc.setTapeMode(false)
            doc.setLassoMode(false)
            doc.leaveFrameTool()
            return
        }
        if penBox.selection == .frame {                        // 區塊工具（v12.10）
            doc.setTapeMode(false)
            doc.setLassoMode(false)
            doc.startFrameMode()
            return
        }
        doc.leaveFrameTool()
        if penBox.selection == .lasso {
            doc.setTapeMode(false)
            doc.setLassoMode(true)
            return
        }
        if penBox.selection == .tape {
            doc.setLassoMode(false)
            doc.setTapeMode(true)
            return
        }
        doc.setTapeMode(false)
        if penBox.selection != .apple { doc.setLassoMode(false) }
        if let tool = penBox.currentTool { doc.setTool(tool, adaptive: penBox.currentAdaptive) }
    }

    /// 變更範本的視窗（目前這一頁）
    @ViewBuilder
    private var templateSheet: some View {
        if let id = model.currentPageID, let page = model.page(id) {
            ChangeTemplateSheet(page: page) { paper, cover, toAll, size, swapInk in
                model.documentView?.applyTemplate(paper: paper, cover: cover, toAll: toAll, size: size, swapInk: swapInk)
            }
        }
    }
}

// MARK: - 左邊的面板：縮略圖、書籤、大綱

/// 大綱每一列在螢幕上的位置（v12.17.69）。不是 @State：捲動時每一列的位置每一格都在變，
/// 以前記在 @State 裡，每變一次整個面板就重算一次（幾百項的課本目錄捲起來會頓）
@MainActor
final class OutlineFrames {
    var rows: [UUID: CGRect] = [:]
}

/// 大綱面板上的一列（我的大綱；v12.11.0）
/// 大綱的拖曳（v12.16.4）
struct OutlineDrag: Equatable {
    var id: UUID
    var title: String
    var depth: Int
    var startX: CGFloat?
    var location: CGPoint          // 手指，螢幕座標
    var target: OutlineDrop?
}

enum OutlineDrop: Equatable {
    case into(UUID)                                                     // 放到這一項上面：變成它的下一層（排最後）
    case between(parent: UUID?, before: UUID?, lineY: CGFloat, depth: Int)   // 放到兩項中間
}

struct OutlineLine: Identifiable {
    let item: OutlineItem
    let row: Int
    let page: Int
    let depth: Int
    let hasChildren: Bool
    var id: UUID { item.id }
}

/// 大綱面板上的一列（PDF 自帶的目錄）
struct PDFOutlineLine: Identifiable {
    let id: UUID
    let title: String
    let row: Int
    let page: Int
    let depth: Int
    let hasChildren: Bool
}

/// 往左滑露出來的按鈕
struct SwipeRowAction {
    let symbol: String
    let tint: Color
    let background: Color
    let run: () -> Void
}

/// 一列內容，往左滑露出右邊的按鈕（v12.11.0，大綱用；照 GUGA）。同一時間只有一列是滑開的（openID）
struct SwipeRow<Content: View>: View {
    let id: UUID
    @Binding var openID: UUID?
    let actions: [SwipeRowAction]
    @ViewBuilder let content: () -> Content
    // 放手時拖曳量歸零也用動畫（v12.11.1：以前是瞬間歸零，滑回去會跳一下）
    @GestureState(resetTransaction: Transaction(animation: .easeOut(duration: 0.2))) private var drag: CGFloat = 0
    private static var slack: CGFloat { 14 }             // 手指要先移動這麼多才算開始滑；算位置時扣掉，起步不會跳

    private var actionsWidth: CGFloat { CGFloat(actions.count) * 54 }

    var body: some View {
        let open = openID == id
        let shift = min(0, max(-actionsWidth - 24, (open ? -actionsWidth : 0) + drag))
        return content()
            .overlay {
                if open {
                    // 滑開的時候點內容：先收回去
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture { withAnimation(.easeOut(duration: 0.2)) { openID = nil } }
                }
            }
            .offset(x: shift)
            .background(alignment: .trailing) {
                HStack(spacing: 0) {
                    ForEach(actions.indices, id: \.self) { i in
                        Button {
                            withAnimation(.easeOut(duration: 0.2)) { openID = nil }
                            actions[i].run()
                        } label: {
                            Image(systemName: actions[i].symbol)
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundStyle(actions[i].tint)
                                .frame(width: 54)
                                .frame(maxHeight: .infinity)
                                .background(actions[i].background)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .frame(width: max(-shift, 0), alignment: .trailing)
                .clipped()
            }
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .simultaneousGesture(
                DragGesture(minimumDistance: Self.slack)
                    .updating($drag) { value, state, _ in
                        let w = value.translation.width
                        if abs(w) > abs(value.translation.height) {
                            state = w > 0 ? max(0, w - Self.slack) : min(0, w + Self.slack)
                        }
                    }
                    .onEnded { value in
                        guard abs(value.translation.width) > abs(value.translation.height) else { return }
                        // 放手時看「現在的位置」和一點點慣性，過一半就開、沒過就關
                        let now = (open ? -actionsWidth : 0) + value.translation.width
                        let push = (value.predictedEndTranslation.width - value.translation.width) * 0.3
                        let end = now + push
                        withAnimation(.easeOut(duration: 0.2)) {
                            if end < -actionsWidth / 2 {
                                openID = id
                            } else if openID == id {
                                openID = nil
                            }
                        }
                    }
            )
    }
}

/// PDF 自帶的目錄（書籤）
struct PDFOutlineEntry: Identifiable {
    let id = UUID()
    let title: String
    let pageID: UUID
    let depth: Int
}

@MainActor
enum PDFOutlineReader {
    static func entries(for notebook: NotebookData) -> [PDFOutlineEntry] {
        // 每個 PDF 檔的第幾頁 → 筆記本裡的哪一頁；檔案照在筆記本裡出現的順序
        var files: [String] = []
        var map: [String: [Int: UUID]] = [:]
        for row in notebook.rows {
            for page in row.pages {
                guard let ref = page.pdf else { continue }
                if map[ref.file] == nil { files.append(ref.file) }
                map[ref.file, default: [:]][ref.index] = page.id
            }
        }
        var result: [PDFOutlineEntry] = []
        for file in files {
            guard let doc = PDFStore.document(file), let root = doc.outlineRoot, let pages = map[file] else { continue }
            func walk(_ item: PDFOutline, depth: Int) {
                for i in 0..<item.numberOfChildren {
                    guard let child = item.child(at: i) else { continue }
                    let target = child.destination?.page ?? (child.action as? PDFActionGoTo)?.destination.page
                    if let target = target, let pageID = pages[doc.index(for: target)] {
                        result.append(PDFOutlineEntry(title: child.label ?? "", pageID: pageID, depth: depth))
                    }
                    walk(child, depth: depth + 1)
                }
            }
            walk(root, depth: 0)
        }
        return result
    }
}

/// 白板把狀態列藏起來；其他時候（包括白板上的浮動視窗）完全不碰，免得蓋掉白板的設定
struct BoardStatusBar: ViewModifier {
    let hidden: Bool

    func body(content: Content) -> some View {
        if hidden {
            content.statusBarHidden(true)
        } else {
            content
        }
    }
}

/// 輸入一段文字的小視窗（可以用鍵盤，也可以用 Apple Pencil 直接在框裡手寫）
@MainActor
enum TextPrompt {
    static func show(title: String, initial: String, confirm: String = "確定", message: String? = nil, done: @escaping (String) -> Void) {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first,
              let root = (scene.windows.first { $0.isKeyWindow } ?? scene.windows.first)?.rootViewController else { return }
        var top = root
        while let next = top.presentedViewController { top = next }
        let alert = UIAlertController(title: title, message: message ?? "鍵盤叫不出來的話，可以用 Apple Pencil 直接在框裡寫字。",
                                      preferredStyle: .alert)
        alert.addTextField { field in
            field.text = initial
            field.clearButtonMode = .whileEditing
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: confirm, style: .default) { _ in
            let text = alert.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            done(text.isEmpty ? initial : text)
        })
        top.present(alert, animated: true)
    }
}

/// 問一次「確定嗎」的小視窗
@MainActor
enum ConfirmPrompt {
    static func show(title: String, message: String, confirm: String, done: @escaping () -> Void) {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first,
              let root = (scene.windows.first { $0.isKeyWindow } ?? scene.windows.first)?.rootViewController else { return }
        var top = root
        while let next = top.presentedViewController { top = next }
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: confirm, style: .destructive) { _ in done() })
        top.present(alert, animated: true)
    }
}

struct NotePanel: View {
    @ObservedObject var model: NotebookModel
    let close: () -> Void
    var onMove: (UUID) -> Void = { _ in }          // 移到其他筆記本（這一頁）
    @State private var dropRow: UUID?              // 縮略圖拖曳排列：正停在哪一頁上
    @State private var tab = 0
    @StateObject private var thumbs = OverviewThumbStore()   // 每次打開面板重新產生，所以會是最新的筆跡
    @State private var pdfOutline: [PDFOutlineEntry] = []
    @State private var pdfFolded: Set<UUID> = []      // PDF 目錄收合起來的項目（v12.11.0；只記到面板關掉）
    @State private var openOutline: UUID?             // 往左滑開、露出按鈕的那一項
    @State private var outlineDrag: OutlineDrag?      // 大綱正在拖的那一項（v12.16.4）
    @State private var outlineFrames = OutlineFrames()       // 每一列在螢幕上的位置
    @State private var outlineListFrame = CGRect.zero
    @State private var pendingDelete: (row: Int, page: Int)?
    @State private var showDelete = false
    @State private var sideRowID: UUID?               // 「旁頁」分頁要看哪一列；沒指定＝目前這一列

    private var deleteTitle: String {
        guard let d = pendingDelete, model.notebook.rows.indices.contains(d.row) else { return "刪除這一頁？" }
        let row = model.notebook.rows[d.row]
        if d.page == row.mainIndex && row.pages.count > 1 {
            return "刪除主頁會連同 \(row.pages.count - 1) 張旁頁一起刪除，無法復原。"
        }
        return "刪除這一頁？無法復原。"
    }

    private let columns = [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $tab) {
                Text("縮略圖").tag(0)
                Text("旁頁").tag(3)
                Text("書籤").tag(1)
                Text("大綱").tag(2)
            }
            .pickerStyle(.segmented)
            .padding(12)

            switch tab {
            case 0: thumbnailsTab
            case 3: sidePagesTab
            case 1: bookmarksTab
            default: outlineTab
            }
        }
        .background(Color(.systemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .shadow(color: .black.opacity(0.25), radius: 12, y: 4)
        .onAppear {
            pdfOutline = PDFOutlineReader.entries(for: model.notebook)
            // v12.16.2（使用者：大綱不用分自帶的還是我的）：PDF 的目錄第一次就整份併進大綱，照頁碼排在一起，只有一個列表
            // 分冊（只有一段）不併：整本的目錄在建分冊之前就併好了，在這裡再併一次大本會多一份（v12.17.69）
            if model.chapter == nil, model.notebook.pdfOutlineImported != true, !pdfOutline.isEmpty, SelfTest.scene != "pdfoutline" {
                _ = model.importPDFOutline(pdfOutline, folded: [])
            }
            if SelfTest.scene == "outline" {                     // 自動測試：直接看大綱，第一項滑開
                tab = 2
                openOutline = model.notebook.outline?.first?.id
            }
            if SelfTest.scene == "outlinedrag" {
                // 自動測試（v12.16.4）：「沒有下一層的一項」拖進「1.2 電荷守恆」；「1.2」拖到「1.1」前面；
                // 再假裝正拖著「第二章」停在「1.1 電荷」上面（應該亮起來）
                tab = 2
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    let items = model.notebook.outline ?? []
                    func id(_ prefix: String) -> UUID? { items.first { $0.title.hasPrefix(prefix) }?.id }
                    if let g = id("沒有下一層"), let d = id("1.2") { model.moveOutline(g, parent: d, before: nil) }
                    if let d = id("1.2"), let a = id("第一章"), let b = id("1.1 ") { model.moveOutline(d, parent: a, before: b) }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                        let lines = outlineTree()
                        let text = lines.map { String(repeating: "　", count: $0.depth) + $0.item.title }.joined(separator: " / ")
                        SelfTest.show("大綱：" + text + "\n（應該：第一章 / 　1.2 / 　　沒有下一層 / 　1.1 / 　　1.1.1 / 第二章）")
                        if let e = lines.first(where: { $0.item.title.hasPrefix("第二章") }),
                           let target = lines.first(where: { $0.item.title.hasPrefix("1.1 ") }),
                           let f = outlineFrames.rows[target.id] {
                            outlineDrag = OutlineDrag(id: e.id, title: e.item.title, depth: e.depth, startX: f.midX,
                                                      location: CGPoint(x: f.midX, y: f.midY), target: nil)
                            updateOutlineDrag(CGPoint(x: f.midX, y: f.midY), lines: lines)
                        }
                    }
                }
            }
            if SelfTest.scene == "pdfoutline" {                  // 自動測試：等於在 PDF 目錄的「1.2」那一列按改名
                tab = 2
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                    guard let target = pdfOutline.first(where: { $0.title.hasPrefix("1.2") }) else { return }
                    editPDFLine(target.id) { model.renameOutline($0.id, to: "1.2（搬過來之後改了名）") }
                }
            }
        }
        .confirmationDialog(deleteTitle, isPresented: $showDelete, titleVisibility: .visible) {
            Button("刪除", role: .destructive) {
                guard let d = pendingDelete, model.notebook.rows.indices.contains(d.row) else { return }
                if d.page == model.notebook.rows[d.row].mainIndex {
                    model.documentView?.deleteRow(d.row)
                } else {
                    model.documentView?.deleteSidePage(row: d.row, page: d.page)
                }
                pendingDelete = nil
            }
        }
    }

    /// 縮圖下面的「⋯」：大綱、書籤、新增頁面、刪除
    private func pageMenu(row r: Int, page p: Int) -> some View {
        let page = model.notebook.rows[r].pages[p]
        let marked = model.notebook.bookmarks?.contains(page.id) ?? false
        return Menu {
            Button {
                TextPrompt.show(title: "添加到大綱", initial: "第 \(r + 1) 頁") { text in
                    model.addOutline(title: text, pageID: page.id)
                }
            } label: {
                Label("添加到大綱", systemImage: "list.bullet.indent")
            }
            Button {
                model.toggleBookmark(pageID: page.id)
            } label: {
                Label(marked ? "移除書籤" : "加入書籤", systemImage: marked ? "bookmark.slash" : "bookmark")
            }
            if model.notebook.rows[r].pages.count > 1 {
                Button {
                    sideRowID = model.notebook.rows[r].id
                    tab = 3
                } label: {
                    Label("看這一頁的旁頁", systemImage: "square.on.square")
                }
            }
            CopyPageItems(model: model, row: r, page: p)       // v12.17.85（使用者要求）
            Button {
                onMove(page.id)
            } label: {
                Label("移到其他筆記本…", systemImage: "tray.and.arrow.up")
            }
            PastePageItems(model: model, row: r, page: p)
            Divider()
            Button {
                model.documentView?.insertRow(at: r)
            } label: {
                Label("在上方新增頁面", systemImage: "arrow.up.doc")
            }
            Button {
                model.documentView?.insertRow(at: r + 1)
            } label: {
                Label("在下方新增頁面", systemImage: "arrow.down.doc")
            }
            Divider()
            Button(role: .destructive) {
                pendingDelete = (r, p)
                showDelete = true
            } label: {
                Label("刪除這一頁", systemImage: "trash")
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.body.weight(.semibold))
                .frame(width: 36, height: 28)
                .contentShape(Rectangle())
        }
    }

    // 一張縮圖 + 頁碼；目前所在的頁用藍框
    /// closeAfter：點了跳過去之後收起面板（v12.16.0：書籤、大綱跳完收起來；縮略圖常連點比較，不收）
    private func cell(row r: Int, page p: Int, closeAfter: Bool = false) -> some View {
        let page = model.notebook.rows[r].pages[p]
        let current = r == model.focusRow && p == model.focusPage
        let marked = model.notebook.bookmarks?.contains(page.id) ?? false
        let row = model.notebook.rows[r]
        let sideCount = p == row.mainIndex ? row.pages.count - 1 : 0
        return VStack(alignment: .leading, spacing: 2) {
            Button {
                model.documentView?.navigate(toRow: r, page: p)
                if closeAfter { close() }
            } label: {
                OverviewThumb(page: page, width: 140, store: thumbs, fixed: false)
                    .overlay { CopiedFlash(pageID: page.id) }
                    .overlay(alignment: .bottomLeading) {
                        // 這一頁有幾張旁頁
                        if sideCount > 0 {
                            Label("\(sideCount) 張旁頁", systemImage: "square.on.square")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 3)
                                .background(Capsule().fill(Color.black.opacity(0.7)))
                                .padding(5)
                        }
                    }
                    .overlay(alignment: .topTrailing) {
                        if marked {
                            Image(systemName: "bookmark.fill")
                                .foregroundStyle(.orange)
                                .padding(4)
                        }
                    }
                    .overlay(
                        RoundedRectangle(cornerRadius: 4)
                            .stroke(current ? Color.accentColor : Color.gray.opacity(0.35), lineWidth: current ? 3 : 1)
                    )
            }
            .buttonStyle(.plain)
            HStack {
                Text(model.label(row: r, page: p))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                pageMenu(row: r, page: p)
            }
        }
    }

    // 縮略圖：每一列的主頁
    private var thumbnailsTab: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVGrid(columns: columns, spacing: 14) {
                    ForEach(Array(model.notebook.rows.enumerated()), id: \.element.id) { r, row in
                        cell(row: r, page: row.mainIndex)
                            .id(row.id)
                            // 長按拖到另一頁上：整列（含旁頁）移到那個位置
                            .draggable(row.id.uuidString)
                            .dropDestination(for: String.self) { items, _ in
                                guard let text = items.first, let id = UUID(uuidString: text) else { return false }
                                model.documentView?.moveRow(id: id, toIndex: r)
                                return true
                            } isTargeted: { on in
                                if on { dropRow = row.id } else if dropRow == row.id { dropRow = nil }
                            }
                            .overlay(
                                RoundedRectangle(cornerRadius: 6)
                                    .stroke(dropRow == row.id ? Color.orange : Color.clear, lineWidth: 3)
                            )
                    }
                }
                .padding(12)
            }
            .onAppear {
                if model.notebook.rows.indices.contains(model.focusRow) {
                    proxy.scrollTo(model.notebook.rows[model.focusRow].id, anchor: .center)
                }
            }
        }
    }

    /// 旁頁：一列的所有頁面（由左到右），點一下跳過去。旁頁很多時不用一張一張滑
    private var sidePagesTab: some View {
        let rows = model.notebook.rows
        let fallback = rows.indices.contains(model.focusRow) ? model.focusRow : 0
        let r: Int = sideRowID.flatMap { id in rows.firstIndex(where: { $0.id == id }) } ?? fallback
        return Group {
            if rows.indices.contains(r) {
                sidePagesList(row: r)
            } else {
                Color.clear
            }
        }
    }

    private func sidePagesList(row r: Int) -> some View {
        let row = model.notebook.rows[r]
        return VStack(spacing: 0) {
            HStack {
                Text("第 \(r + 1) 頁：\(row.pages.count - 1) 張旁頁")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                if sideRowID != nil {
                    Button("看目前這一頁") { sideRowID = nil }
                        .font(.caption)
                }
            }
            .padding(.horizontal, 14)
            if row.pages.count <= 1 {
                VStack(spacing: 8) {
                    Image(systemName: "square.on.square")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                    Text("這一頁還沒有旁頁")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVGrid(columns: columns, spacing: 14) {
                            ForEach(row.pages.indices, id: \.self) { p in
                                cell(row: r, page: p).id(row.pages[p].id)
                            }
                        }
                        .padding(12)
                    }
                    .onAppear {
                        if r == model.focusRow, row.pages.indices.contains(model.focusPage) {
                            proxy.scrollTo(row.pages[model.focusPage].id, anchor: .center)
                        }
                    }
                }
            }
        }
    }

    // 書籤：照頁面順序排；長按可以拿掉
    private var bookmarksTab: some View {
        let marks = Set(model.notebook.bookmarks ?? [])
        var items: [(Int, Int, UUID)] = []
        var clips: [ClipLine] = []
        for (r, row) in model.notebook.rows.enumerated() {
            for (p, page) in row.pages.enumerated() {
                if marks.contains(page.id) { items.append((r, p, page.id)) }
                for clip in page.clips ?? [] { clips.append(ClipLine(row: r, page: p, pageID: page.id, clip: clip)) }
            }
        }
        return Group {
            if items.isEmpty && clips.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "bookmark")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                    Text("按右上角的書籤，把這一頁加進來")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 14) {
                        ForEach(items, id: \.2) { item in
                            cell(row: item.0, page: item.1, closeAfter: true)
                                .contextMenu {
                                    Button(role: .destructive) {
                                        model.removeBookmark(item.2)
                                    } label: {
                                        Label("移除書籤", systemImage: "bookmark.slash")
                                    }
                                }
                        }
                    }
                    .padding(12)
                    if !clips.isEmpty {
                        clipList(clips)
                    }
                }
            }
        }
    }

    /// 書籤面板下面：剪去白板的範圍（v12.15.1）。點一下跳過去；長按可以拿掉頁面上的虛線框
    private func clipList(_ clips: [ClipLine]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("剪去白板的")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)
            ForEach(clips) { line in
                Button {
                    model.documentView?.rememberPlace(before: line.pageID)
                    model.documentView?.jumpTo(pageID: line.pageID, rect: line.clip.rect)
                    close()
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "scissors")
                            .foregroundStyle(.secondary)
                        Text(line.page == 0 ? "第 \(line.row + 1) 頁" : "第 \(line.row + 1) 頁的旁頁 \(line.page)")
                        Spacer()
                        Text(line.clip.date, format: Date.FormatStyle(date: .numeric, time: .shortened))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 12)
                    .frame(height: 40)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color.gray.opacity(0.14)))
                }
                .buttonStyle(.plain)
                .contextMenu {
                    Button(role: .destructive) {
                        model.documentView?.removeClipMark(line.clip.id, pageID: line.pageID)
                    } label: {
                        Label("拿掉頁面上的虛線框", systemImage: "rectangle.dashed")
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 12)
    }

    // 大綱：自己加的 + PDF 自帶的（打開就併在一起）；點一下跳過去
    // v12.16.3（使用者：往左滑編輯不了、要能改上下層級）：改用系統的列表（List）和它的滑動按鈕，比自己寫的手勢可靠；
    // 往左滑：改名、加下一層、刪除；往右滑：升一層（往左縮）、降一層（往右縮）。長按的選單也有同樣的事
    private var outlineTab: some View {
        let mine = outlineTree()
        let mineIndent = mine.contains { $0.hasChildren || $0.depth > 0 }
        // PDF 的目錄已經搬進我的大綱的話不再列一份（我的大綱全部刪光了才會再出現）
        let fromPDF = (model.notebook.pdfOutlineImported == true && !mine.isEmpty) ? [] : pdfLines()
        let pdfIndent = fromPDF.contains { $0.hasChildren }
        let moving: Set<UUID> = outlineDrag.map { model.outlineDescendants($0.id).union([$0.id]) } ?? []
        return VStack(spacing: 0) {
            ScrollViewReader { proxy in
            List {
                if mine.isEmpty && fromPDF.isEmpty {
                    Text("還沒有大綱。按下面的「添加大綱」，把目前這一頁加進來。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .padding(.top, 20)
                        .outlineListRow()
                } else {
                    sectionTitle("長按拖曳：放到一項上面＝變成它的下一層，放到兩項中間＝插在那裡（往左右移決定哪一層）。往左滑：改名、加下一層、刪除；往右滑：升一層、降一層")
                        .outlineListRow()
                }
                ForEach(Array(mine.enumerated()), id: \.element.id) { index, line in
                    let up = outlineCanOutdent(line)
                    let down = outlinePreviousSibling(mine, index) != nil
                    outlineRow(title: line.item.title, row: line.row, page: line.page, depth: line.depth,
                               folded: line.hasChildren ? (line.item.collapsed == true) : nil,
                               reserveChevron: mineIndent) {
                        model.toggleOutline(line.id)
                    }
                    .opacity(moving.contains(line.id) ? 0.3 : 1)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { outlineFrames.rows[line.id] = $0 }
                    // v12.17.2：改用系統的長按（以前 SwiftUI 的長按＋拖曳會把列表的捲動吃掉，長的大綱滑不下去）
                    .gesture(OutlineLongPress { state, p in outlinePress(state, p, line: line, lines: mine) })
                    .outlineListRow()
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button(role: .destructive) {
                            deleteOutline(line.item)
                        } label: {
                            Label("刪除", systemImage: "trash.fill")
                        }
                        Button {
                            addOutlineChild(line.item)
                        } label: {
                            Label("加下一層", systemImage: "plus")
                        }
                        .tint(.yellow)
                        Button {
                            renameOutline(line.item)
                        } label: {
                            Label("改名", systemImage: "square.and.pencil")
                        }
                        .tint(.gray)
                    }
                    .swipeActions(edge: .leading, allowsFullSwipe: false) {
                        if up {
                            Button {
                                outdentOutline(line)
                            } label: {
                                Label("升一層", systemImage: "arrow.left.to.line")
                            }
                            .tint(.blue)
                        }
                        if down {
                            Button {
                                indentOutline(mine, index)
                            } label: {
                                Label("降一層", systemImage: "arrow.right.to.line")
                            }
                            .tint(.indigo)
                        }
                    }
                    // 長按改成拖曳（v12.16.4），原本長按的選單拿掉；同樣的事在往左、往右滑的按鈕裡
                }
                // PDF 的目錄（還沒併進來時）：一編輯就整份搬進大綱，再對那一項做事
                ForEach(fromPDF) { line in
                    outlineRow(title: line.title, row: line.row, page: line.page, depth: line.depth,
                               folded: line.hasChildren ? pdfFolded.contains(line.id) : nil,
                               reserveChevron: pdfIndent) {
                        if pdfFolded.contains(line.id) { pdfFolded.remove(line.id) } else { pdfFolded.insert(line.id) }
                    }
                    .outlineListRow()
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button(role: .destructive) {
                            editPDFLine(line.id) { deleteOutline($0) }
                        } label: {
                            Label("刪除", systemImage: "trash.fill")
                        }
                        Button {
                            editPDFLine(line.id) { addOutlineChild($0) }
                        } label: {
                            Label("加下一層", systemImage: "plus")
                        }
                        .tint(.yellow)
                        Button {
                            editPDFLine(line.id) { renameOutline($0) }
                        } label: {
                            Label("改名", systemImage: "square.and.pencil")
                        }
                        .tint(.gray)
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .environment(\.defaultMinListRowHeight, 10)
            .scrollDisabled(outlineDrag != nil)                // 拖著的時候列表不要跟著捲
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { outlineListFrame = $0 }
            .overlay(alignment: .topLeading) { outlineDragOverlay }
            .task(id: outlineDrag?.id) {
                // 拖到列表上下緣：手指不動也一直捲
                while outlineDrag != nil, !Task.isCancelled {  // 拖到一半面板關掉：不看取消的話 sleep 會馬上回來，一直空轉
                    outlineAutoScroll(mine, proxy: proxy)
                    try? await Task.sleep(nanoseconds: 220_000_000)
                }
            }
            }
            Divider()
            Button {
                let initial = "第 \(model.focusRow + 1) 頁"
                TextPrompt.show(title: "添加大綱", initial: initial) { text in
                    model.addOutline(title: text)
                }
            } label: {
                Label("添加大綱", systemImage: "plus")
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
            }
        }
    }

    /// 同一層、排在這一項前面最近的那一項（降一層就變成它的下一層）
    private func outlinePreviousSibling(_ lines: [OutlineLine], _ index: Int) -> OutlineLine? {
        let depth = lines[index].depth
        var i = index - 1
        while i >= 0 {
            if lines[i].depth == depth { return lines[i] }
            if lines[i].depth < depth { return nil }
            i -= 1
        }
        return nil
    }

    private func outlineCanOutdent(_ line: OutlineLine) -> Bool { line.depth > 0 && line.item.parentID != nil }

    // MARK: 大綱的拖曳（v12.16.4）

    /// 長按一項 0.35 秒開始拖（手指先動就是捲動，不會變成拖）；p 是螢幕座標
    private func outlinePress(_ state: UIGestureRecognizer.State, _ p: CGPoint, line: OutlineLine, lines: [OutlineLine]) {
        switch state {
        case .began:
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            let f = outlineFrames.rows[line.id] ?? .zero
            outlineDrag = OutlineDrag(id: line.id, title: line.item.title, depth: line.depth, startX: nil,
                                      location: CGPoint(x: f.midX, y: f.midY), target: nil)
            updateOutlineDrag(p, lines: lines)
        case .changed:
            updateOutlineDrag(p, lines: lines)
        case .ended:
            finishOutlineDrag()
        case .cancelled, .failed:
            outlineDrag = nil
        default:
            break
        }
    }

    /// 手指在 p（螢幕座標）：放下會到哪裡
    private func updateOutlineDrag(_ p: CGPoint, lines: [OutlineLine]) {
        guard var drag = outlineDrag else { return }
        drag.location = p
        if drag.startX == nil { drag.startX = p.x }
        drag.target = outlineTarget(p, lines: lines, drag: drag)
        outlineDrag = drag
    }

    private func outlineTarget(_ p: CGPoint, lines: [OutlineLine], drag: OutlineDrag) -> OutlineDrop? {
        let moving = model.outlineDescendants(drag.id).union([drag.id])
        let order = lines.filter { !moving.contains($0.id) }
        let visible = order.indices.filter { i in
            guard let f = outlineFrames.rows[order[i].id] else { return false }
            return f.intersects(outlineListFrame)
        }
        guard let firstVisible = visible.first, let lastVisible = visible.last else {
            return .between(parent: nil, before: nil, lineY: p.y, depth: 0)
        }
        var aIdx: Int?
        var bIdx: Int?
        if let i = visible.first(where: { i in
            guard let f = outlineFrames.rows[order[i].id] else { return false }
            return p.y >= f.minY - 3 && p.y <= f.maxY + 3
        }), let f = outlineFrames.rows[order[i].id] {
            let rel = (p.y - f.minY) / max(f.height, 1)
            if rel > 0.28 && rel < 0.72 { return .into(order[i].id) }
            if rel <= 0.28 {
                aIdx = i > 0 ? i - 1 : nil
                bIdx = i
            } else {
                aIdx = i
                bIdx = i + 1 < order.count ? i + 1 : nil
            }
        } else if let f = outlineFrames.rows[order[firstVisible].id], p.y < f.minY {
            aIdx = firstVisible > 0 ? firstVisible - 1 : nil
            bIdx = firstVisible
        } else {
            aIdx = lastVisible
            bIdx = lastVisible + 1 < order.count ? lastVisible + 1 : nil
        }
        let a = aIdx.map { order[$0] }
        let b = bIdx.map { order[$0] }
        // 可以放的層級：最深＝上面那一項的下一層，最淺＝下面那一項的那一層；手指往右移一格（36 點）深一層
        let maxDepth = a.map { $0.depth + 1 } ?? 0
        let minDepth = min(b?.depth ?? 0, maxDepth)
        let want = drag.depth + Int(((p.x - (drag.startX ?? p.x)) / 36).rounded())
        let depth = min(max(want, minDepth), maxDepth)
        var parent: UUID?
        let before: UUID? = (b?.depth == depth) ? b?.id : nil
        if let a = a, let ai = aIdx {
            if depth == a.depth + 1 {
                parent = a.id
            } else {
                var k = ai
                while k >= 0 && order[k].depth != depth { k -= 1 }
                parent = (depth == 0 || k < 0) ? nil : order[k].item.parentID
            }
        }
        let fa = a.flatMap { outlineFrames.rows[$0.id] }
        let fb = b.flatMap { outlineFrames.rows[$0.id] }
        let y: CGFloat
        if let fa = fa, let fb = fb { y = (fa.maxY + fb.minY) / 2 } else { y = fa?.maxY ?? fb?.minY ?? p.y }
        return .between(parent: parent, before: before, lineY: y, depth: depth)
    }

    private func finishOutlineDrag() {
        guard let drag = outlineDrag else { return }
        outlineDrag = nil
        guard let target = drag.target else { return }
        withAnimation(.easeInOut(duration: 0.2)) {
            switch target {
            case .into(let id):
                model.moveOutline(drag.id, parent: id, before: nil)
            case .between(let parent, let before, _, _):
                model.moveOutline(drag.id, parent: parent, before: before)
            }
        }
    }

    /// 拖到列表上下緣：往那邊捲
    private func outlineAutoScroll(_ lines: [OutlineLine], proxy: ScrollViewProxy) {
        guard let drag = outlineDrag else { return }
        let p = drag.location
        let visible = lines.indices.filter { i in outlineFrames.rows[lines[i].id].map { $0.intersects(outlineListFrame) } ?? false }
        if p.y < outlineListFrame.minY + 50, let v = visible.first, v > 0 {
            withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(lines[v - 1].id, anchor: .top) }
        } else if p.y > outlineListFrame.maxY - 50, let w = visible.last, w + 1 < lines.count {
            withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(lines[w + 1].id, anchor: .bottom) }
        }
    }

    /// 拖曳中：手指下面浮著那一項；放到一項上面＝那一項亮起來；放到中間＝一條藍線（往右縮＝更深一層）
    @ViewBuilder
    private var outlineDragOverlay: some View {
        if let drag = outlineDrag {
            let o = outlineListFrame.origin
            ZStack(alignment: .topLeading) {
                if case .into(let id)? = drag.target, let f = outlineFrames.rows[id] {
                    RoundedRectangle(cornerRadius: 10)
                        .fill(Color.accentColor.opacity(0.14))
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.accentColor, lineWidth: 2.5))
                        .frame(width: f.width, height: f.height)
                        .offset(x: f.minX - o.x, y: f.minY - o.y)
                }
                if case .between(_, _, let y, let depth)? = drag.target {
                    let x0 = 12 + CGFloat(depth) * 14 + 6
                    HStack(spacing: 0) {
                        Circle()
                            .stroke(Color.accentColor, lineWidth: 2.5)
                            .frame(width: 10, height: 10)
                        Rectangle()
                            .fill(Color.accentColor)
                            .frame(height: 3)
                    }
                    .frame(width: max(outlineListFrame.width - x0 - 12, 40), height: 10)
                    .offset(x: x0, y: y - o.y - 5)
                }
                Text(drag.title.isEmpty ? "（沒有標題）" : drag.title)
                    .lineLimit(1)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color(uiColor: .systemBackground))
                        .shadow(color: .black.opacity(0.3), radius: 8, y: 3))
                    .fixedSize()
                    .offset(x: max(drag.location.x - o.x - 40, 4), y: drag.location.y - o.y - 22)
            }
            .allowsHitTesting(false)
        }
    }

    /// 降一層：變成上一項（同一層的）的下一層，底下的項目跟著走
    private func indentOutline(_ lines: [OutlineLine], _ index: Int) {
        guard let previous = outlinePreviousSibling(lines, index) else { return }
        withAnimation(.easeInOut(duration: 0.2)) { model.moveOutline(lines[index].id, parent: previous.id, before: nil) }
    }

    /// 升一層：變成上一層的同一層（排在它後面），底下的項目跟著走
    private func outdentOutline(_ line: OutlineLine) {
        withAnimation(.easeInOut(duration: 0.2)) { model.outdentOutline(line.id) }
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.top, 8)
    }

    /// 大綱的一列。folded：有下一層的項目，目前是不是收合（左邊多一個箭頭，點它收合／展開）；nil：沒有下一層。
    /// reserveChevron：這份大綱有分層，沒有箭頭的列也留箭頭的位置，標題才會對齊
    private func outlineRow(title: String, row r: Int, page p: Int, depth: Int, folded: Bool? = nil,
                            reserveChevron: Bool = false, toggle: @escaping () -> Void = { }) -> some View {
        HStack(spacing: 0) {
            if let folded = folded {
                Button(action: toggle) {
                    Image(systemName: folded ? "chevron.right" : "chevron.down")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 30, height: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            // v12.16.4：點一下跳過去用點按手勢（不是按鈕），長按才能拖曳
            HStack {
                Text(title.isEmpty ? "（沒有標題）" : title)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Spacer()
                Text(model.label(row: r, page: p))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 10)
            .padding(.leading, folded != nil ? 0 : (reserveChevron ? 30 : 12))
            .padding(.trailing, 12)
            .contentShape(Rectangle())
            .onTapGesture {
                model.documentView?.navigate(toRow: r, page: p)
                close()                                        // v12.16.0：跳過去之後收起四方格面板
            }
        }
        .padding(.leading, CGFloat(depth) * 14)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.gray.opacity(0.1)))
    }

    /// PDF 自帶的目錄要編輯：先整份搬進「我的大綱」，再對搬過來的那一項做事
    private func editPDFLine(_ id: UUID, _ action: (OutlineItem) -> Void) {
        let map = model.importPDFOutline(pdfOutline, folded: pdfFolded)
        guard let new = map[id], let item = model.notebook.outline?.first(where: { $0.id == new }) else { return }
        action(item)
    }

    /// 刪除一項：底下還有項目的話先問一次（會一起刪）
    private func deleteOutline(_ item: OutlineItem) {
        let below = model.outlineDescendants(item.id).count
        if below == 0 {
            model.removeOutline(item.id)
            return
        }
        ConfirmPrompt.show(title: "刪除「\(item.title)」？", message: "底下的 \(below) 項會一起刪除。", confirm: "刪除") {
            model.removeOutline(item.id)
        }
    }

    private func renameOutline(_ item: OutlineItem) {
        TextPrompt.show(title: "重新命名", initial: item.title) { text in
            model.renameOutline(item.id, to: text)
        }
    }

    /// 在這一項底下加一項，指到目前這一頁
    private func addOutlineChild(_ item: OutlineItem) {
        TextPrompt.show(title: "加在「\(item.title)」底下", initial: "第 \(model.focusRow + 1) 頁") { text in
            model.addOutline(title: text, parent: item.id)
        }
    }

    /// 我的大綱排成一層一層（v12.11.0）：同一層照頁面先後；收合的不列出底下的
    private func outlineTree() -> [OutlineLine] {
        var located: [(item: OutlineItem, row: Int, page: Int, order: Int)] = []
        let places = model.pageLocations()
        for (i, item) in (model.notebook.outline ?? []).enumerated() {
            guard let loc = places[item.pageID] else { continue }
            located.append((item, loc.row, loc.page, i))
        }
        let ids = Set(located.map { $0.item.id })
        var children: [UUID?: [(item: OutlineItem, row: Int, page: Int, order: Int)]] = [:]
        for entry in located {
            var parent = entry.item.parentID
            if let p = parent, !ids.contains(p) || p == entry.item.id { parent = nil }   // 上一層不見了：放回最外層
            children[parent, default: []].append(entry)
        }
        var out: [OutlineLine] = []
        var seen = Set<UUID>()
        func visit(_ parent: UUID?, _ depth: Int) {
            let manual = model.notebook.outlineManual == true    // 照拖的順序（v12.16.4）
            let list = (children[parent] ?? []).sorted { a, b in
                manual ? a.order < b.order : (a.row, a.page, a.order) < (b.row, b.page, b.order)
            }
            for entry in list where !seen.contains(entry.item.id) {
                seen.insert(entry.item.id)
                let has = !(children[entry.item.id] ?? []).isEmpty
                out.append(OutlineLine(item: entry.item, row: entry.row, page: entry.page, depth: depth, hasChildren: has))
                if has && entry.item.collapsed != true { visit(entry.item.id, depth + 1) }
            }
        }
        visit(nil, 0)
        return out
    }

    /// PDF 自帶的目錄：收合的項目底下不列出來
    private func pdfLines() -> [PDFOutlineLine] {
        var list: [(entry: PDFOutlineEntry, row: Int, page: Int)] = []
        let places = model.pageLocations()
        for entry in pdfOutline {
            guard let loc = places[entry.pageID] else { continue }
            list.append((entry, loc.row, loc.page))
        }
        var out: [PDFOutlineLine] = []
        var hiddenBelow: Int?
        for (i, item) in list.enumerated() {
            if let d = hiddenBelow {
                if item.entry.depth > d { continue }
                hiddenBelow = nil
            }
            let has = i + 1 < list.count && list[i + 1].entry.depth > item.entry.depth
            out.append(PDFOutlineLine(id: item.entry.id, title: item.entry.title, row: item.row, page: item.page,
                                      depth: item.entry.depth, hasChildren: has))
            if has && pdfFolded.contains(item.entry.id) { hiddenBelow = item.entry.depth }
        }
        return out
    }
}

struct DocumentRepresentable: UIViewRepresentable {
    let model: NotebookModel

    func makeUIView(context: Context) -> NotebookView {
        let view = NotebookView(model: model)
        model.documentView = view
        if model.inverted { view.setPagesInverted(true) }
        model.canPaste = NotebookView.hasClipboard
        return view
    }

    func updateUIView(_ uiView: NotebookView, context: Context) {}

    static func dismantleUIView(_ uiView: NotebookView, coordinator: ()) {
        uiView.flushAll()
        uiView.onToggleWindows = nil                           // 這兩個抓著外面那一層，關掉就放開（v12.17.85）
        uiView.onRightEdgePan = nil
        uiView.toolPicker.setVisible(false, forFirstResponder: uiView)
        uiView.resignFirstResponder()
    }
}

/// 白板右上角的按鈕（v12.7）：圖釘清單、區塊清單、新增
struct BoardToolbarButtons: View {
    @ObservedObject var model: NotebookModel
    @Binding var showPins: Bool
    @Binding var showFrames: Bool

    var body: some View {
        HStack(spacing: 22) {
            pinsButton
            framesButton
            addMenu
        }
    }

    private var pinsButton: some View {
        Button {
            model.documentView?.flushAll()
            showPins = true
        } label: {
            Image(uiImage: PinStyle.toolbarIcon)                    // 圖釘清單（新增圖釘在清單右上角；v12.8.2 換成 GUGA 那種圖示）
                .renderingMode(.template)
        }
        .popover(isPresented: $showPins) {
            PinListView(model: model, close: { showPins = false })
        }
    }

    private var framesButton: some View {
        Button {
            showFrames = true
        } label: {
            Image(systemName: "rectangle.3.group")
        }
        .popover(isPresented: $showFrames) {
            FrameListView(model: model, close: { showFrames = false })
        }
    }

    /// ＋（v12.8）：放東西到白板上（照片、圖片檔；筆記本、PDF、子白板下一版）。
    /// 圖釘、區塊改在各自的清單裡新增
    private var addMenu: some View {
        Menu {
            Section("放到畫面中間") {
                Button {
                    model.documentView?.insertFromToolbar(InsertKind.photos)
                } label: {
                    Label("相簿的照片、影片", systemImage: "photo")
                }
                Button {
                    model.documentView?.insertFromToolbar(InsertKind.camera)
                } label: {
                    Label("拍照", systemImage: "camera")
                }
                Button {
                    model.documentView?.insertFromToolbar(InsertKind.files)
                } label: {
                    Label("檔案裡的圖片、影片", systemImage: "folder")
                }
                Button {
                    model.documentView?.insertFromToolbar(InsertKind.photosMany)
                } label: {
                    Label("相簿（一次選很多個）", systemImage: "photo.on.rectangle.angled")
                }
                Button {
                    model.documentView?.insertFromToolbar(InsertKind.filesMany)
                } label: {
                    Label("檔案：圖片、影片、PDF、Markdown（一次選很多個）", systemImage: "folder.badge.plus")
                }
            }
            Section("筆記本（變成白板上的一張卡片，點了開浮動視窗）") {
                Button {
                    model.documentView?.requestCard(CardRequest.newNotebook)
                } label: {
                    Label("新筆記本（放在這張白板裡）", systemImage: "book.closed")
                }
                Button {
                    model.documentView?.requestCard(CardRequest.importExisting)
                } label: {
                    Label("現有的筆記本", systemImage: "square.and.arrow.down")
                }
                Button {
                    model.documentView?.requestCard(CardRequest.importPDF)
                } label: {
                    Label("匯入文件：PDF、Markdown（放在這張白板裡）", systemImage: "doc.richtext")
                }
            }
            Section("白板（變成一張卡片，點了開浮動視窗）") {
                Button {
                    model.documentView?.requestCard(CardRequest.newBoard)
                } label: {
                    Label("子白板（放在這張白板裡）", systemImage: "rectangle.on.rectangle.angled")
                }
                Button {
                    model.documentView?.requestCard(CardRequest.importBoard)
                } label: {
                    Label("現有的白板", systemImage: "square.and.arrow.down")
                }
            }
        } label: {
            Image(systemName: "plus")
        }
    }
}

/// 大綱列表的一列：不要系統的分隔線、底色，左右留一點（v12.16.3）
extension View {
    func outlineListRow() -> some View {
        self.listRowInsets(EdgeInsets(top: 3, leading: 12, bottom: 3, trailing: 12))
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
    }
}


/// 大綱一項的長按拖曳（v12.17.2）：系統的長按手勢，手指先移動就失敗、讓列表捲動
struct OutlineLongPress: UIGestureRecognizerRepresentable {
    var onButton = false                                 // 掛在按鈕上的（看 ButtonPress）
    var onChange: (UIGestureRecognizer.State, CGPoint) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> ButtonPress { ButtonPress() }

    func makeUIGestureRecognizer(context: Context) -> UILongPressGestureRecognizer {
        let g = UILongPressGestureRecognizer()
        g.minimumPressDuration = 0.35
        g.allowableMovement = 10
        if onButton { g.delegate = context.coordinator }
        return g
    }

    func handleUIGestureRecognizerAction(_ recognizer: UILongPressGestureRecognizer, context: Context) {
        onChange(recognizer.state, context.converter.location(in: .global))
    }
}
