import PencilKit
import SwiftUI
import UIKit

// PageCopy.swift（v12.17.85，使用者：左上縮列圖裡面的三個點要有「拷貝這頁」）
// 拷貝：把那一刻的內容記下來（筆跡、文字、圖片、課本頁、便利貼、紙膠帶），之後原本那頁再改、刪掉，貼出來的都不會變。
// 貼上：做一頁編號全新的，放進現在這一本（同一本、別本都可以），按一次「上一步」就拿掉。
// 那一頁的圖也會放進剪貼簿：在頁面、白板上長按 →「貼上」是一張圖，也可以貼到別的 App。
// 用在：左上四方格面板（縮略圖、旁頁、書籤）、概覽每一頁的 ⋯，貼上另外放在右上角的新增頁面

@MainActor
final class PageClipboard: ObservableObject {
    static let shared = PageClipboard()

    struct Copied {
        let id = UUID()
        let row: PageRow                       // 只拷貝一張的時候就只有那一張
        let ink: [UUID: PKDrawing]
        let book: UUID
        let title: String                      // 哪一本
        let place: String                      // 第幾頁
        var sides: Int { row.pages.count - 1 }
    }

    @Published private(set) var copied: Copied?
    /// 剛拷貝的那一頁：縮圖上跳一下「已拷貝」
    @Published private(set) var flash: UUID?
    var flashSeconds = 1.3                     // 自動測試會改久一點，才拍得到

    func keep(_ new: Copied, shown page: UUID) {
        copied = new
        flash = page
        let mine = new.id
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(self?.flashSeconds ?? 1.3))
            if self?.copied?.id == mine { self?.flash = nil }
        }
    }

    /// 原本那一本已經永久刪掉：圖、課本頁的檔案跟著不見了，貼出來會缺東西。這種的不貼，也不再放在選單裡
    func dropIfGone() -> Bool {
        guard let copied, !Store.libraryCache.notebooks.contains(where: { $0.id == copied.book }),
              copied.row.pages.contains(where: { $0.pdf != nil || !($0.images ?? []).isEmpty }) else { return false }
        self.copied = nil
        return true
    }

    /// 照拷貝的內容做一列新的，檔案放進 book 那一本。存不進去回傳 nil（做到一半的已經收掉）
    func make(for book: UUID) -> PageRow? {
        guard let copied, var row = Store.cloneRows([copied.row], to: book, ink: copied.ink)?.first else { return nil }
        row.pages = row.pages.map(Self.renewed)
        return row
    }

    /// 同一本裡會有兩張一樣的頁：方塊、圖片、連線、紙膠帶的編號都換新的，兩張才不會互相牽動。
    /// 剪去白板的框不帶過來（那張圖是從原本那頁剪的）
    static func renewed(_ old: NotePage) -> NotePage {
        var page = old
        var ids: [UUID: UUID] = [:], groups: [UUID: UUID] = [:]
        page.texts = old.texts?.map { (t: TextBox) -> TextBox in
            var b = t
            b.id = UUID()
            ids[t.id] = b.id
            return b
        }
        page.images = old.images?.map { (i: ImageBox) -> ImageBox in
            var b = i
            b.id = UUID()
            ids[i.id] = b.id
            if let g = i.groupID {
                let new = groups[g] ?? UUID()
                groups[g] = new
                b.groupID = new
            }
            return b
        }
        page.tapes = old.tapes?.map { (t: TapeBox) -> TapeBox in
            var b = t
            b.id = UUID()
            return b
        }
        page.links = old.links?.map { (l: BoxLink) -> BoxLink in
            var b = l
            b.id = UUID()
            b.from = ids[l.from] ?? l.from
            b.to = ids[l.to] ?? l.to
            return b
        }
        page.clips = nil
        page.modified = Date()
        return page
    }
}

extension NotebookView {
    /// 拷貝一頁；sides：連那一列的旁頁一起
    func copyPage(_ pageID: UUID, sides: Bool = false) {
        guard !isBoard, let at = model.location(of: pageID) else { return }
        endTextSelection()                                     // 正在打的字、正在調的圖形先收進頁面
        dismissShapeEditor()
        flushAll()
        let stored = model.notebook.rows[at.row].withValidMain
        let picked = sides ? stored : PageRow(pages: [stored.pages[at.page]], mainIndex: 0)
        var ink: [UUID: PKDrawing] = [:]
        for page in picked.pages {
            let drawing = Store.loadDrawing(page.id)
            guard Store.unreadableReason(Store.drawingURL(page.id)) == nil else {
                showMessage("exclamationmark.triangle", "這一頁的筆跡現在讀不出來，沒有拷貝")
                return
            }
            ink[page.id] = drawing
        }
        let place = "第 \(at.row + 1) 頁" + (at.page == stored.mainIndex ? "" : (at.page < stored.mainIndex ? "左 \(stored.mainIndex - at.page)" : "右 \(at.page - stored.mainIndex)"))
            + (picked.pages.count > 1 ? "和 \(picked.pages.count - 1) 張旁頁" : "")
        let new = PageClipboard.Copied(row: picked, ink: ink, book: model.meta.id, title: model.displayTitle, place: place)
        PageClipboard.shared.keep(new, shown: pageID)
        showMessage("doc.on.doc", "已拷貝" + place)
        // 那一頁的圖放進剪貼簿：在背景畫，畫好之前又拷貝了別的就不放
        Self.clipboard = []
        Self.clearMixedClipboard()
        Self.textClipboard = nil
        Self.imageClipboard = nil
        let stamp = UIPasteboard.general.changeCount
        Self.ownPasteboardChange = stamp
        model.canPaste = false
        let item = ExportItem(id: pageID.uuidString, page: stored.pages[at.page])
        Task { [weak model] in
            var style = ExportStyle()
            style.image = true
            style.label = false
            guard let image = try? await Exporter.picture(item, style: style, most: 4_000_000) else { return }
            let data = await Task.detached(priority: .userInitiated) { image.pngData() }.value
            guard let data, PageClipboard.shared.copied?.id == new.id, UIPasteboard.general.changeCount == stamp, !NotebookView.hasClipboard else { return }
            UIPasteboard.general.items = [["public.png": data]]
            NotebookView.imageClipboard = image
            NotebookView.ownPasteboardChange = UIPasteboard.general.changeCount
            model?.canPaste = true
        }
    }

    /// 貼上拷貝的頁：插在第 position 列前面
    func pasteCopiedPage(at position: Int) {
        guard let row = madeFromCopy() else { return }
        placeRow(row, at: position)
        pasted(row.pages)
    }

    /// 貼上拷貝的頁：放在這一頁右邊當旁頁
    func pasteCopiedPage(beside pageID: UUID) {
        guard PageClipboard.shared.copied?.sides == 0, let at = model.location(of: pageID), let page = madeFromCopy()?.pages.first else { return }
        insertSidePage(rowID: model.notebook.rows[at.row].id, nextTo: at.page, left: false, page: page)
        pasted([page])
    }

    private func madeFromCopy() -> PageRow? {
        guard !readOnly, !isBoard, PageClipboard.shared.copied != nil else { return nil }
        if PageClipboard.shared.dropIfGone() {
            showMessage("exclamationmark.triangle", "拷貝的那一本已經刪掉了，圖和課本頁找不到，沒有貼上")
            return nil
        }
        endTextSelection()
        dismissShapeEditor()
        flushAll()
        guard let row = PageClipboard.shared.make(for: model.meta.id) else {
            showMessage("exclamationmark.triangle", "沒有貼上：檔案存不進去（iPad 空間不夠？）")
            return nil
        }
        return row
    }

    private func pasted(_ pages: [NotePage]) {
        for page in pages { ActivityLog.touch(pageID: page.id) }
        guard let first = pages.first, let at = model.location(of: first.id) else { return }
        showMessage("doc.on.clipboard", "貼上了：第 \(at.row + 1) 頁" + (pages.count == 1 && at.page != model.notebook.rows[at.row].mainIndex ? "的旁頁" : ""))
    }
}

// MARK: - 選單

/// 每一頁 ⋯ 裡的「拷貝這頁」；主頁有旁頁的話多一項連旁頁一起
struct CopyPageItems: View {
    let model: NotebookModel
    let row: Int
    let page: Int

    var body: some View {
        if model.notebook.rows.indices.contains(row), model.notebook.rows[row].pages.indices.contains(page) {
            let line = model.notebook.rows[row]
            Button {
                model.documentView?.copyPage(line.pages[page].id)
            } label: {
                Label("拷貝這頁", systemImage: "doc.on.doc")
            }
            if page == line.mainIndex, line.pages.count > 1 {
                Button {
                    model.documentView?.copyPage(line.pages[page].id, sides: true)
                } label: {
                    Label("拷貝這頁和 \(line.pages.count - 1) 張旁頁", systemImage: "doc.on.doc.fill")
                }
            }
        }
    }
}

/// 有拷貝過的頁才會出現：貼在這一頁的上面、下面、右邊（變成旁頁）
struct PastePageItems: View {
    let model: NotebookModel
    let row: Int
    let page: Int
    @ObservedObject private var clip = PageClipboard.shared

    var body: some View {
        if let copied = clip.copied, model.meta.deletedAt == nil, !model.isBoard,
           model.notebook.rows.indices.contains(row), model.notebook.rows[row].pages.indices.contains(page) {
            let target = model.notebook.rows[row].pages[page].id
            Section("貼上拷貝的" + (copied.book == model.meta.id ? "" : "「\(copied.title)」") + copied.place) {
                // 橫排一列：直排的話選單太長，「刪除這一頁」要滑才看得到。橫排時系統不顯示上面那行小標，按鈕自己要寫清楚是「貼」
                ControlGroup {
                    Button {
                        model.documentView?.pasteCopiedPage(at: row)
                    } label: {
                        Label("貼在上面", systemImage: "arrow.up.square")
                    }
                    Button {
                        model.documentView?.pasteCopiedPage(at: row + 1)
                    } label: {
                        Label("貼在下面", systemImage: "arrow.down.square")
                    }
                    if copied.sides == 0 {
                        Button {
                            model.documentView?.pasteCopiedPage(beside: target)
                        } label: {
                            Label("貼成旁頁", systemImage: "arrow.right.square")
                        }
                    }
                }
            }
        }
    }
}

/// 剛拷貝的那一頁：縮圖中間跳一下「已拷貝」
struct CopiedFlash: View {
    let pageID: UUID
    @ObservedObject private var clip = PageClipboard.shared

    var body: some View {
        ZStack {
            if clip.flash == pageID {
                Label("已拷貝", systemImage: "checkmark")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .fixedSize()
                    .background(Capsule().fill(Color.black.opacity(0.8)))
                    .transition(.scale(scale: 0.85).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.18), value: clip.flash)
        .allowsHitTesting(false)
    }
}
