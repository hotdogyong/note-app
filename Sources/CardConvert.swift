import SwiftUI
import UIKit

// CardConvert.swift：文字方塊變成概念卡、連到課本的某一頁（雛形第 3 步）

extension NotebookView {
    /// 選取中的文字方塊變成一張卡片。
    /// 白板：方塊換成卡片，放在同一個地方，連線照舊（卡片沿用方塊的編號）；一步復原（卡片留在卡片庫）。
    /// 筆記本：方塊留著，卡片進卡片庫，最下面自動加一條「出處」連回這一頁
    func textToNoteCard() {
        guard !readOnly, let tv = activeText, let pv = pageViews[tv.pageID] else { return }
        let box0 = tv.box, pageID = tv.pageID
        guard box0.jump == nil, box0.url == nil, !box0.isMarkdownPage else {
            showMessage("rectangle.stack", "這種方塊不能變成概念卡")
            return
        }
        let text = (tv.textView.text ?? box0.text).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let outer = textInkFrame(tv, on: pv)
        tv.textView.resignFirstResponder()
        endTextSelection()
        dismissShapeEditor()
        var (title, body) = CardText.titleAndBody(text)
        if !isBoard {
            let page = CardPageView.linkText(model.meta.title + " " + Self.pageLabel(pageID, in: model.notebook.rows))
            body += (body.isEmpty ? "" : "\n\n") + "[\(page)](\(CardSource(notebook: model.meta.id, page: pageID).url))"
        }
        let card = CardStore.shared.add(title: title, body: body)
        if title.isEmpty { title = "沒有標題" }
        guard isBoard else {
            showMessage("rectangle.stack.badge.plus", "放進卡片庫了：\(title)")
            cardKeeper.open(card.id, editTitle: card.title.isEmpty)
            return
        }
        let texts = model.texts(of: pageID)
        history.beginUndoGrouping()
        defer { history.endUndoGrouping() }
        // 先拿掉方塊（連線留著：兩頭是編號，卡片沿用同一個編號就接回來）
        model.setTexts(texts.filter { $0.id != box0.id }, pageID: pageID)
        pv.syncTexts(model.texts(of: pageID))
        history.registerUndo(withTarget: self) { notebook in notebook.restoreTexts(pageID: pageID, to: texts) }
        let center = pv.convert(CGPoint(x: pv.bounds.midX, y: pv.bounds.midY), to: self)
        guard let placed = placeNoteCard(card.id, at: center, width: min(max((outer.width / 10).rounded() * 10, 320), 640)) else { return }
        var images = model.images(of: pageID)
        if let i = images.firstIndex(where: { $0.id == placed.id }) {
            images[i].id = box0.id
            images[i].x = outer.x
            images[i].y = outer.y
            model.setImages(images, pageID: pageID)
            pv.syncImages(images)
            pv.syncLinks(model.links(of: pageID))
            cardKeeper.needsPreview(box0.id)
            selectImage(images[i], on: pv)
        }
        showMessage("rectangle.stack.badge.plus", "變成概念卡了，卡片庫裡也找得到")
        if card.title.isEmpty { cardKeeper.open(card.id, editTitle: true) }
    }
}

/// 出處：選哪一本、哪一頁
struct CardSourceSheet: View {
    @ObservedObject var library: LibraryModel
    var done: (CardSource, String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var target: (meta: NotebookMeta, rows: [PageRow])?

    var body: some View {
        NavigationStack {
            if let t = target {
                PageChoicePicker(title: t.meta.title, rows: t.rows) { index in
                    let row = t.rows[index]
                    let page = row.pages.indices.contains(row.mainIndex) ? row.pages[row.mainIndex] : row.pages[0]
                    dismiss()
                    done(CardSource(notebook: t.meta.id, page: page.id), CardPageView.linkText("\(t.meta.title) 第 \(index + 1) 頁"))
                }
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button { target = nil } label: { Label("換一本", systemImage: "chevron.left") }
                    }
                }
            } else {
                MoveFolderLevel(library: library, folderID: nil, sourceID: cardLibraryID,
                                pick: { meta in
                                    let rows = Store.peekNotebook(meta.id).rows
                                    if !rows.isEmpty { target = (meta, rows) }
                                },
                                pickSection: "筆記本", rootTitle: "出處在哪一本？", allowCreate: false)
                    .toolbar { ToolbarItem(placement: .topBarLeading) { Button("取消") { dismiss() } } }
            }
        }
    }
}
