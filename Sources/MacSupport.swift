import SwiftUI
import UIKit
import PencilKit
import UniformTypeIdentifiers

// MacSupport.swift：Mac 版（Mac Catalyst）才有的東西：選單列和快捷鍵、滑鼠當筆、打開備份的副本、尋找。
// 前面兩個小工具 iPad 版也會用到（內容跟以前一樣），其他全部包在 targetEnvironment(macCatalyst) 裡，iPad 版不會編進去。
// 右鍵選單、縮放寫在 NotebookView.swift 最後面（那裡才碰得到筆記本裡面的東西）。

/// 哪些觸控算「手指」、哪些算「筆」。iPad：手指＝直接觸控、筆＝Pencil（跟以前一樣）；Mac：滑鼠當手指，打開「用滑鼠畫」時當筆
enum PointerTypes {
#if targetEnvironment(macCatalyst)
    static let fingers = [NSNumber(value: UITouch.TouchType.direct.rawValue),
                          NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)]
    @MainActor static func isPen(_ touch: UITouch) -> Bool { touch.type == .pencil || MacPointer.drawing }
#else
    static let fingers = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
    @MainActor static func isPen(_ touch: UITouch) -> Bool { touch.type == .pencil }
#endif
}

extension View {
    /// 大一點的視窗（整頁大小）。macOS 14 沒有這個設定，用預設大小
    @ViewBuilder func pageSizedSheet() -> some View {
#if targetEnvironment(macCatalyst)
        if #available(iOS 18.0, *) { presentationSizing(.page) } else { self }
#else
        presentationSizing(.page)
#endif
    }
}

enum MacText {
#if targetEnvironment(macCatalyst)
    static let isMac = true
    static let device = "Mac"
#else
    static let isMac = false
    static let device = "iPad"
#endif
}

#if targetEnvironment(macCatalyst)

// MARK: - 滑鼠、鍵盤

@MainActor
enum MacPointer {
    /// 滑鼠最後在視窗的哪裡（⌘V 貼在滑鼠的位置）
    static var location: CGPoint?
    /// 選單「用滑鼠畫」。每次打開 App 都從關著開始
    static var drawing = false
    /// 為了用滑鼠畫而放寬的手勢（關掉時改回只收 Pencil）
    static let widened = NSHashTable<UIGestureRecognizer>.weakObjects()

    static func setDrawing(_ on: Bool) {
        drawing = on
        MacState.shared.drawing = on
        for v in NotebookView.openViews.allObjects { v.macApplyDrawing() }
    }
}

/// ⌘＋滾輪才縮放；按著 ⌘ 的時候頁面自己不捲
final class MacWheelGate: NSObject, UIGestureRecognizerDelegate {
    @MainActor static let shared = MacWheelGate()
    func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool { g.modifierFlags.contains(.command) }
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        other is UIPanGestureRecognizer && other.view is UIScrollView
    }
}

@MainActor
enum MacKeys {
    fileprivate static weak var found: UIResponder?

    /// 現在鍵盤打的字送給誰
    static var firstResponder: UIResponder? {
        found = nil
        UIApplication.shared.sendAction(#selector(UIResponder.macReportFirst), to: nil, from: nil, for: nil)
        return found
    }

    /// 正在打字的地方（文字方塊、搜尋欄、卡片裡的網頁）；沒有的話是 nil
    static var typing: UIResponder? {
        guard let r = firstResponder else { return nil }
        if r is UITextInput || String(describing: type(of: r)).hasPrefix("WK") { return r }
        return nil
    }
}

extension UIResponder {
    @objc fileprivate func macReportFirst() { MacKeys.found = self }
}

// MARK: - 選單列

@MainActor
final class MacState: ObservableObject {
    static let shared = MacState()
    @Published var drawing = false
    @Published var copies: [String] = MacLibrary.copyNames()
    @Published var current: String = MacLibrary.currentName
}

struct MacCommands: Commands {
    @ObservedObject private var state = MacState.shared

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("新增筆記本") { MacApp.newNotebook() }.keyboardShortcut("n")
            Button("新增白板") { MacApp.newBoard() }.keyboardShortcut("n", modifiers: [.command, .shift])
            Button("回到首頁") { MacApp.library?.goHome() }.keyboardShortcut("t")
            Button("關閉這個分頁") { MacApp.closeTab() }.keyboardShortcut("w", modifiers: [.command, .option])
            Divider()
            Button("匯入 PDF、Markdown…") { MacApp.pickDocuments() }.keyboardShortcut("o")
            Divider()
            Button("打開 iPad 的備份（複製一份）…") { MacApp.pickBackup() }.keyboardShortcut("o", modifiers: [.command, .shift])
            Menu("換到哪一份筆記") {
                Button((state.current == MacLibrary.mineName ? "✓ " : "") + MacLibrary.mineName) { MacApp.use(copy: nil) }
                if !state.copies.isEmpty { Divider() }
                ForEach(state.copies, id: \.self) { name in
                    Button((state.current == name ? "✓ " : "") + name) { MacApp.use(copy: name) }
                }
            }
            Button("在 Finder 顯示筆記的位置") { MacLibrary.reveal() }
        }
        CommandGroup(replacing: .undoRedo) {
            Button("還原") { MacApp.undo() }.keyboardShortcut("z")
            Button("重做") { MacApp.redo() }.keyboardShortcut("z", modifiers: [.command, .shift])
        }
        CommandGroup(replacing: .pasteboard) {
            Button("剪下") { MacApp.edit(#selector(UIResponderStandardEditActions.cut(_:)), .cut) }.keyboardShortcut("x")
            Button("拷貝") { MacApp.edit(#selector(UIResponderStandardEditActions.copy(_:)), .copy) }.keyboardShortcut("c")
            Button("貼上") { MacApp.paste() }.keyboardShortcut("v")
            Button("複製一份") { MacApp.front?.macPerform(.duplicate) }.keyboardShortcut("d")
            Button("全選") { MacApp.selectAll() }.keyboardShortcut("a")
            Divider()
            Button("尋找…") { MacApp.find() }.keyboardShortcut("f")
        }
        CommandGroup(before: .toolbar) {
            Button("放大") { MacApp.front?.macZoom(by: 1.25) }.keyboardShortcut("=")
            Button("縮小") { MacApp.front?.macZoom(by: 0.8) }.keyboardShortcut("-")
            Button("預設大小") { MacApp.front?.zoomToPreset() }.keyboardShortcut("0")
            Divider()
            Button(state.drawing ? "✓ 用滑鼠畫" : "用滑鼠畫") { MacPointer.setDrawing(!MacPointer.drawing) }
                .keyboardShortcut("p", modifiers: [.command, .option])
            Divider()
        }
    }
}

/// 首頁下面：正在看副本的時候說清楚，也可以從這裡換回來
struct MacCopyNote: View {
    @ObservedObject private var state = MacState.shared
    var body: some View {
        if state.current != MacLibrary.mineName {
            VStack(spacing: 8) {
                Text("正在看備份的副本「\(state.current)」").font(.callout.weight(.semibold))
                Text("在這裡改的東西不會回到 iPad，也不會動到原本的備份檔。").font(.footnote).foregroundStyle(.secondary)
                Button("換回這台 Mac 的筆記") { MacApp.use(copy: nil) }.font(.callout)
            }
            .padding(16)
            .background(RoundedRectangle(cornerRadius: 14).fill(Color.orange.opacity(0.14)))
            .padding(.vertical, 12)
        }
    }
}

// MARK: - 選單要做的事

@MainActor
enum MacApp {
    static weak var library: LibraryModel?
    private static let picker = MacPicker()
    private static var started = false

    /// 畫面上那一本（白板的浮動視窗不算）
    static var front: NotebookView? { RemoteAPI.frontView() }

    static func start(_ library: LibraryModel) {
        self.library = library
        guard !started else { return }
        started = true
        for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
            scene.sizeRestrictions?.minimumSize = CGSize(width: 900, height: 620)
            scene.title = MacLibrary.windowTitle
            scene.titlebar?.titleVisibility = .hidden              // 深色的筆記本畫面上標題是黑字、看不清楚；「視窗」選單裡還看得到
        }
        // ⌘Q：正在寫的先存完再關
        NotificationCenter.default.addObserver(forName: UIApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { MacApp.saveEverything() }
        }
        MacSelfTest.run(library)
    }

    static func saveEverything() {
        for v in NotebookView.openViews.allObjects { v.flushAll() }
        Store.finishPendingSaves()
    }

    static func newNotebook() {
        guard let library = library else { return }
        library.openNotebook = library.addNotebook(in: nil)
    }

    static func newBoard() {
        guard let library = library else { return }
        library.openNotebook = library.addBoard(in: nil, title: "未命名白板", width: 100 * 842, height: 100 * 595)
    }

    static func closeTab() {
        guard let library = library, let id = library.openNotebook?.id else { return }
        saveEverything()
        library.closeTab(id)
    }

    // MARK: 編輯選單：正在打字就交給系統，不然作用在筆記本裡選取的東西

    static func send(_ action: Selector) {
        UIApplication.shared.sendAction(action, to: nil, from: nil, for: nil)
    }

    static func edit(_ action: Selector, _ mine: NotebookView.MacAction) {
        if MacKeys.typing != nil { send(action); return }
        front?.macPerform(mine)
    }

    static func paste() {
        if MacKeys.typing != nil { send(#selector(UIResponderStandardEditActions.paste(_:))); return }
        front?.macPaste()
    }

    static func selectAll() {
        if MacKeys.typing != nil { send(#selector(UIResponderStandardEditActions.selectAll(_:))) }
    }

    static func undo() {
        if let r = MacKeys.typing, let m = r.undoManager, m.canUndo { m.undo(); return }
        front?.performUndo()
    }

    static func redo() {
        if let r = MacKeys.typing, let m = r.undoManager, m.canRedo { m.redo(); return }
        front?.performRedo()
    }

    static func find(_ text: String = "") {
        let host = UIHostingController(rootView: MacFindView(start: text))
        host.modalPresentationStyle = .formSheet
        host.preferredContentSize = CGSize(width: 620, height: 560)
        Presenter.present(host)
    }

    // MARK: 檔案

    static func pickDocuments() {
        let types = [UTType.pdf, .plainText, UTType(filenameExtension: "md")].compactMap { $0 }
        picker.open(types, many: true) { urls in
            guard let library = library else { return }
            var made: NotebookMeta?
            var failed: [String] = []
            for url in urls {
                if let meta = library.importDocument(from: url, into: nil) { made = meta } else { failed.append(url.lastPathComponent) }
            }
            if !failed.isEmpty { say("讀不進來", failed.joined(separator: "\n")) }
            if urls.count == 1, let meta = made { library.openNotebook = meta }
        }
    }

    static func pickBackup() {
        picker.open([.zip, .folder], many: false) { urls in
            guard let url = urls.first else { return }
            openBackup(url)
        }
    }

    /// 複製（或解壓縮）一份到 App 自己的位置，再打開那一份。原本的檔案只讀、不動
    static func openBackup(_ url: URL, done: ((String?) -> Void)? = nil) {
        saveEverything()
        let wait = UIAlertController(title: "正在複製…", message: "「\(url.lastPathComponent)」\n原本的檔案不會被改到。", preferredStyle: .alert)
        if SelfTest.scene == nil { Presenter.present(wait) }
        Task { @MainActor in
            let result = await Task.detached(priority: .userInitiated) { MacLibrary.makeCopy(of: url) }.value
            if wait.presentingViewController != nil {
                await withCheckedContinuation { c in wait.dismiss(animated: true) { c.resume() } }
            }
            switch result {
            case .success(let name):
                use(copy: name)
                done?(nil)
            case .failure(let error):
                if done == nil { say("打不開這份備份", error.message) }
                done?(error.message)
            }
        }
    }

    /// 換到哪一份筆記（nil：這台 Mac 自己的）
    static func use(copy name: String?) {
        guard let library = library else { return }
        saveEverything()
        library.openNotebook = nil
        // 等筆記本的畫面拿掉、最後的存檔寫完，再換資料夾（不然會寫到新的那一份裡）
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            MainActor.assumeIsolated {
                saveEverything()
                Store.useFolder(name.flatMap { MacLibrary.root(ofCopy: $0) })
                MacLibrary.remember(name)
                library.reload()
                MacState.shared.copies = MacLibrary.copyNames()
                MacState.shared.current = MacLibrary.currentName
                for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
                    scene.title = MacLibrary.windowTitle
                }
            }
        }
    }

    static func say(_ title: String, _ message: String) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "好", style: .default))
        Presenter.present(alert)
    }
}

/// 系統的「打開」視窗
@MainActor
private final class MacPicker: NSObject, UIDocumentPickerDelegate {
    private var picked: (([URL]) -> Void)?

    func open(_ types: [UTType], many: Bool, _ done: @escaping ([URL]) -> Void) {
        picked = done
        let vc = UIDocumentPickerViewController(forOpeningContentTypes: types)
        vc.allowsMultipleSelection = many
        vc.delegate = self
        Presenter.present(vc)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        let run = picked
        picked = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { MainActor.assumeIsolated { run?(urls) } }
    }
}

// MARK: - 筆記放在哪裡、備份的副本

enum MacLibrary {
    struct Problem: Error { let message: String }
    static let mineName = "這台 Mac 的筆記"
    private static let key = "macLibraryCopy"

    /// ~/Library/Application Support/Notee（自動測試時另外放，不碰真的筆記）
    static let support: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let testing = UserDefaults.standard.string(forKey: "selftest") != nil
        return base.appendingPathComponent(testing ? "Notee-自動測試" : "Notee", isDirectory: true)
    }()
    /// Mac 自己的筆記
    static let mine: URL = made(support.appendingPathComponent("筆記", isDirectory: true))
    static var copiesDir: URL { support.appendingPathComponent("備份副本", isDirectory: true) }

    private static func made(_ url: URL) -> URL {
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func copyNames() -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: copiesDir.path)) ?? []
        return names.filter { !$0.hasPrefix(".") }.sorted(by: >)
    }

    static var remembered: String? { UserDefaults.standard.string(forKey: key) }
    static func remember(_ name: String?) {
        if let name = name { UserDefaults.standard.set(name, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
    }
    static func rememberedCopy() -> URL? { remembered.flatMap { root(ofCopy: $0) } }
    static var currentName: String {
        guard let name = remembered, root(ofCopy: name) != nil else { return mineName }
        return name
    }
    static var windowTitle: String { currentName == mineName ? "Notee" : "Notee（副本：\(currentName)）" }

    @MainActor static func reveal() { UIApplication.shared.open(Store.dir) }

    /// 那一份副本裡，真正放筆記的那一層（有 _App資料/library.json 的）
    static func root(ofCopy name: String) -> URL? { findRoot(in: copiesDir.appendingPathComponent(name, isDirectory: true)) }

    static func findRoot(in folder: URL) -> URL? {
        var level = [folder]
        for _ in 0 ..< 4 {
            if let hit = level.first(where: { Store.hasLibrary(at: $0) }) { return hit }
            level = level.flatMap { dir -> [URL] in
                let items = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
                return items.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true && $0.lastPathComponent != "__MACOSX" }
            }
        }
        return nil
    }

    private static func size(of url: URL) -> Int64 {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { return 0 }
        if !isDir.boolValue {
            return ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value ?? 0
        }
        var sum: Int64 = 0
        let walk = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey])
        while let item = walk?.nextObject() as? URL {
            sum += Int64((try? item.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        return sum
    }

    /// 複製一份進來，回傳副本的名稱。先寫到暫時的名稱，全部成功才改成正式的
    static func makeCopy(of source: URL) -> Result<String, Problem> {
        let fm = FileManager.default
        let access = source.startAccessingSecurityScopedResource()
        defer { if access { source.stopAccessingSecurityScopedResource() } }
        let isZip = source.pathExtension.lowercased() == "zip"
        if !isZip, findRoot(in: source) == nil {
            return .failure(Problem(message: "這個資料夾裡找不到筆記（要選裡面有「_App資料」的那一個，或 App 匯出的備份 zip）。"))
        }
        let folder = made(copiesDir)
        let need = size(of: source) * (isZip ? 3 : 1) / (isZip ? 2 : 1) + 200_000_000
        let free = (try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage ?? 0
        if free > 0, free < need {
            func mb(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }
            return .failure(Problem(message: "這台 Mac 的空間不夠複製一份（大約要 \(mb(need))，現在剩 \(mb(free))）。"))
        }
        let base = source.deletingPathExtension().lastPathComponent
        var name = base
        var n = 2
        while fm.fileExists(atPath: folder.appendingPathComponent(name).path) {
            name = "\(base)（\(n)）"
            n += 1
        }
        let temp = folder.appendingPathComponent(".正在複製-" + UUID().uuidString, isDirectory: true)
        func fail(_ text: String) -> Result<String, Problem> {
            try? fm.removeItem(at: temp)                          // 只刪這次複製到一半的
            return .failure(Problem(message: text))
        }
        if isZip {
            try? fm.createDirectory(at: temp, withIntermediateDirectories: true)
            guard unzip(source, to: temp) else { return fail("zip 解不開（檔案可能沒有下載完整）。") }
        } else {
            do { try fm.copyItem(at: source, to: temp) } catch { return fail("複製到一半失敗：\(error.localizedDescription)") }
        }
        guard findRoot(in: temp) != nil else { return fail("這個 zip 裡找不到筆記（要選 App「設定 → 備份」匯出的那一個）。") }
        do { try fm.moveItem(at: temp, to: folder.appendingPathComponent(name, isDirectory: true)) } catch {
            return fail("放不進去：\(error.localizedDescription)")
        }
        return .success(name)
    }

    /// 用 macOS 內建的 ditto 解壓縮
    private static func unzip(_ zip: URL, to folder: URL) -> Bool {
        var args: [UnsafeMutablePointer<CChar>?] = ["/usr/bin/ditto", "-x", "-k", zip.path, folder.path].map { strdup($0) }
        args.append(nil)
        defer { args.forEach { free($0) } }
        var pid: pid_t = 0
        guard posix_spawn(&pid, "/usr/bin/ditto", nil, nil, args, environ) == 0 else { return false }
        var status: Int32 = 0
        while waitpid(pid, &status, 0) == -1 { if errno != EINTR { return false } }
        return status == 0
    }
}

// MARK: - 尋找（⌘F）：所有筆記本的名稱、文字方塊、大綱

private struct MacFindView: View {
    var start = ""
    struct Hit: Identifiable {
        let id = UUID()
        let notebook: String, notebookID: String, kind: String, text: String
        let page: Int?
        let x: Double?, y: Double?
    }
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var hits: [Hit] = []
    @State private var searched = false
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("找筆記本名稱、文字方塊、大綱（按 Return）", text: $query)
                    .textFieldStyle(.plain)
                    .focused($focused)
                    .onSubmit(run)
                Button("關閉") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .font(.title3)
            .padding(16)
            Divider()
            if hits.isEmpty {
                Spacer()
                Text(searched ? "沒有找到" : "手寫和課本 PDF 裡的字找不到").foregroundStyle(.secondary)
                Spacer()
            } else {
                List(hits) { hit in
                    Button { open(hit) } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(hit.text.isEmpty ? hit.notebook : hit.text).lineLimit(2)
                            Text(hit.notebook + (hit.page.map { "　第 \($0) 頁" } ?? "") + "　" + hit.kind)
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .listStyle(.plain)
            }
        }
        .onAppear {
            focused = true
            if !start.isEmpty { query = start; run() }
        }
    }

    private func run() {
        MacApp.saveEverything()
        let found = (try? RemoteAPI.search(["q": query, "limit": "200"]))?["hits"] as? [[String: Any]] ?? []
        func number(_ v: Any?) -> Double? { (v as? NSNumber)?.doubleValue }
        hits = found.map {
            Hit(notebook: $0["notebook"] as? String ?? "", notebookID: $0["notebookID"] as? String ?? "",
                kind: $0["kind"] as? String ?? "", text: $0["text"] as? String ?? "", page: $0["page"] as? Int,
                x: number($0["x"]), y: number($0["y"]))
        }
        searched = true
    }

    private func open(_ hit: Hit) {
        dismiss()
        var body: [String: Any] = ["notebook": hit.notebookID]
        if let p = hit.page { body["page"] = p }
        if let x = hit.x, let y = hit.y { body["rect"] = ["x": x, "y": y, "w": 300.0, "h": 120.0] }
        _ = try? RemoteAPI.openNotebook(body)
    }
}

// MARK: - 自動測試（ci/scenes-mac.txt；平常不會做任何事）

@MainActor
enum MacSelfTest {
    static func run(_ library: LibraryModel) {
        guard let scene = SelfTest.scene else { return }
        // 測試時印出來的字馬上寫進檔案（外面的腳本等著看）
        Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in fflush(nil) }
        // -macshot 檔案：App 自己把視窗畫成圖（在別人的 Mac 上測試時，不用截整個螢幕）
        if let path = UserDefaults.standard.string(forKey: "macshot") {
            let wait = max(UserDefaults.standard.double(forKey: "macshotAfter"), 5)
            DispatchQueue.main.asyncAfter(deadline: .now() + wait) {
                MainActor.assumeIsolated {
                    guard let window = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first?.keyWindow else { return }
                    let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                        _ = window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
                    }
                    try? image.pngData()?.write(to: URL(fileURLWithPath: path))
                }
            }
        }
        guard scene.hasPrefix("mac") else { return }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            switch scene {
            case "macmouse", "macboard": await board(library, mouse: scene == "macmouse")
            case "macbackup": await backup(library)
            case "macfind": await find(library)
            default: break
            }
        }
    }

    private static func pause(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }
    private static func mark(_ ok: Bool) -> String { ok ? "✓ " : "✗ " }

    /// 白板：右鍵選單有哪些、拷貝貼上刪除、縮放。macmouse 另外把座標印出來，讓外面的腳本用真的滑鼠點
    private static func board(_ library: LibraryModel, mouse: Bool) async {
        let meta = library.addBoard(in: nil, title: "Mac 測試白板", width: 100 * 842, height: 100 * 595)
        library.openNotebook = meta
        await pause(3)
        guard let view = MacApp.front else { SelfTest.show("✗ 白板沒打開"); return }
        guard let page = view.model.notebook.rows.first?.pages.first, let visible = view.remoteVisibleRect()?.rect else { return }
        _ = try? await RemoteAPI.addTexts(meta.id.uuidString, ["boxes": [
            ["text": "### 薛丁格方程式\n\n$$i\\hbar\\frac{\\partial\\Psi}{\\partial t}=\\hat H\\Psi$$", "x": Double(visible.midX - 260), "y": Double(visible.midY - 120), "w": 290.0, "markdown": true, "frame": "blue"],
            ["text": "滑鼠點我", "x": Double(visible.midX + 60), "y": Double(visible.midY - 100), "frame": "blue", "size": 24]
        ]])
        await pause(3)
        if mouse {
            let p = view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
            print("[滑鼠測試] window=\(view.window?.bounds.size ?? .zero) center=\(p)")
            MacMouseLog.start(view)
            return
        }
        var lines: [String] = []
        func texts() -> Int { view.model.texts(of: page.id).count }
        func titles(_ menu: UIMenu?) -> String {
            (menu?.children ?? []).flatMap { e -> [String] in
                if let m = e as? UIMenu { return m.children.map { $0.title } }
                return [e.title]
            }.joined(separator: "、")
        }
        let blank = CGPoint(x: view.bounds.midX, y: view.bounds.maxY - 120)
        lines.append("空白處右鍵：" + titles(view.macMenu(at: blank)))
        let box = view.model.texts(of: page.id).last
        if let b = box, let p = view.macScreenPoint(of: b, page: page.id) {
            lines.append("文字方塊右鍵：" + titles(view.macMenu(at: p)))
            let n = texts()
            view.macPerform(.copy)
            await pause(0.4)
            MacPointer.location = view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY + 140), to: nil)
            MacApp.paste()
            await pause(1)
            lines.append(mark(texts() == n + 1) + "⌘C、⌘V：方塊 \(n) → \(texts())")
            MacApp.undo()
            await pause(0.6)
            lines.append(mark(texts() == n) + "⌘Z：\(texts())")
            MacApp.redo()
            await pause(0.6)
            lines.append(mark(texts() == n + 1) + "⇧⌘Z：\(texts())")
            if let last = view.model.texts(of: page.id).last, let q = view.macScreenPoint(of: last, page: page.id) {
                _ = view.macMenu(at: q)
                let did = view.macPerform(.delete)
                await pause(0.6)
                lines.append(mark(did && texts() == n) + "刪除：\(texts())")
            }
        } else {
            lines.append("✗ 找不到文字方塊的位置")
        }
        let before = view.remoteVisibleRect()?.rect.width ?? 1
        view.macZoom(by: 1.25)
        await pause(1)
        let after = view.remoteVisibleRect()?.rect.width ?? 1
        lines.append(mark(abs(before / after - 1.25) < 0.04) + String(format: "⌘＋ 放大：%.2f 倍", before / after))
        SelfTest.show(lines.joined(separator: "\n"))
    }

    /// 備份：做一份 → 壓成 zip → 打開副本 → 改副本 → 原本的 zip 和資料夾都沒變
    private static func backup(_ library: LibraryModel) async {
        var lines: [String] = []
        let meta = library.addNotebook(in: nil, title: "量子力學（備份測試）")
        _ = library.addBoard(in: nil, title: "備份裡的白板", width: 100 * 842, height: 100 * 595)
        MacApp.saveEverything()
        let source = Store.dir
        let zipResult = await Task.detached { BackupManager.makeZip(source: source) }.value
        guard case .success(let zip) = zipResult else { SelfTest.show("✗ 做不出測試用的 zip"); return }
        let bytes = try? Data(contentsOf: zip)
        let why: String? = await withCheckedContinuation { c in MacApp.openBackup(zip) { c.resume(returning: $0) } }
        await pause(2)
        lines.append(mark(why == nil && Store.customDir != nil) + "打開 zip：" + (why ?? MacLibrary.currentName))
        lines.append(mark(library.notebook(meta.id) != nil) + "副本裡讀得到「\(library.notebook(meta.id)?.title ?? "沒有")」")
        _ = library.addNotebook(in: nil, title: "只加在副本裡")
        MacApp.saveEverything()
        lines.append(mark((try? Data(contentsOf: zip)) == bytes && bytes != nil) + "原本的 zip 一個位元組都沒變")
        MacApp.use(copy: nil)
        await pause(1.5)
        let mineHas = library.library.notebooks.contains { $0.title == "只加在副本裡" }
        lines.append(mark(!mineHas && Store.customDir == nil) + "換回這台 Mac 的筆記，沒有混在一起")
        let folderWhy: String? = await withCheckedContinuation { c in MacApp.openBackup(source) { c.resume(returning: $0) } }
        await pause(2)
        lines.append(mark(folderWhy == nil && library.notebook(meta.id) != nil) + "打開資料夾：" + (folderWhy ?? MacLibrary.currentName))
        let bad: String? = await withCheckedContinuation { c in
            MacApp.openBackup(FileManager.default.temporaryDirectory) { c.resume(returning: $0) }
        }
        lines.append(mark(bad != nil) + "選錯資料夾會說：" + (bad ?? "（沒有擋下來）"))
        SelfTest.show(lines.joined(separator: "\n"))
    }

    private static func find(_ library: LibraryModel) async {
        let meta = library.addNotebook(in: nil, title: "線性代數")
        library.openNotebook = meta
        await pause(2.5)
        _ = try? await RemoteAPI.addTexts(meta.id.uuidString, ["boxes": [["text": "零空間（null space）的維度叫 nullity"]]])
        await pause(1)
        MacApp.find("nullity")
        await pause(1.5)
        let hits = (try? RemoteAPI.search(["q": "nullity"]))?["hits"] as? [Any]
        SelfTest.show(mark(hits?.count == 1) + "尋找 nullity：\(hits?.count ?? -1) 筆")
    }
}

/// macmouse：外面的腳本動了滑鼠、鍵盤之後，把看到的狀態每秒印出來
@MainActor
enum MacMouseLog {
    static func start(_ view: NotebookView) {
        guard let page = view.model.notebook.rows.first?.pages.first else { return }
        let first = view.model.texts(of: page.id).last
        if let b = first, let p = view.macScreenPoint(of: b, page: page.id) {
            print("[滑鼠測試] box=\(view.convert(p, to: nil))")
        }
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak view] _ in
            MainActor.assumeIsolated {
                guard let view = view else { return }
                let v = view.remoteVisibleRect()?.rect ?? .zero
                let t = view.model.texts(of: page.id)
                print(String(format: "[狀態] 左上=(%.0f,%.0f) 寬=%.0f 方塊=%d 位置=%.0f,%.0f 筆跡=%d 選取=%@ 打字=%@ 字=%@", v.minX, v.minY, v.width, t.count, view.macTextOrigin(page.id).x, view.macTextOrigin(page.id).y,
                             view.macStrokeCount(page.id), view.macSelectionName, MacKeys.typing == nil ? "否" : "是", t.last?.text ?? ""))
            }
        }
    }
}
#endif
