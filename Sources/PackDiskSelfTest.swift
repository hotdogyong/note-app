import PencilKit
import UIKit

// PackDiskSelfTest.swift（v12.20.1）：收起來的東西在舊版看得到、存過也不會丟（PackPicture.swift）。平常使用時什麼都不會做。
//   packdisk：檔案裡是什麼樣子；假裝舊版存過（把舊版不認得的欄位拿掉再寫回去）、搬過、改過名稱、刪掉；v12.20.0 收的；圖檔壞掉；抄到別本；歷史版本
//   packsave → @old → oldlook → @new → packback：真的裝一次舊版（sim.yml 的 old），在舊版裡打開、搬動、存檔，再裝回新版核對。
//     oldlook 的程式在 ci/oldlook.swift，編舊版的時候才放進去
extension PackSelfTest {
    private static let wanted = "packtest.pack", place = "packtest.place", ink = "packtest.ink"

    private static func quiet() async {
        await wait(1.2)
        for _ in 0 ..< 200 where !PackPicture.isIdle { await wait(0.2) }
        Store.finishPendingSaves()
    }

    /// 檔案裡真正寫的（不經過 folded）
    private static func raw(_ id: UUID) -> NotebookData? {
        (try? Data(contentsOf: Store.notebookURL(id))).flatMap { try? JSONDecoder().decode(NotebookData.self, from: $0) }
    }
    private static func rawBox(_ id: UUID) -> ImageBox? { raw(id)?.allImages.first { $0.pack != nil || PackPicture.owns($0.file) } }

    /// 假裝舊版存過：不認得的欄位拿掉。edit：在舊版裡動了什麼
    private static func oldSave(_ id: UUID, drop: Set<String> = ["pack", "slim", "tie"], edit: (inout [String: Any]) -> Void = { _ in }) {
        func strip(_ any: Any) -> Any {
            if let list = any as? [Any] { return list.map(strip) }
            guard var d = any as? [String: Any] else { return any }
            if let f = d["file"] as? String, d["width"] != nil {
                for k in drop { d[k] = nil }
                if f.hasPrefix(PackPicture.prefix) { edit(&d) }
            }
            return d.mapValues(strip)
        }
        do {
            let url = Store.notebookURL(id)
            let json = try JSONSerialization.jsonObject(with: Data(contentsOf: url))
            try JSONSerialization.data(withJSONObject: strip(json)).write(to: url, options: .atomic)
        } catch { say(false, "假裝舊版存檔失敗：\(error)") }
    }
    private static func shift(_ dx: Double, _ dy: Double) -> (inout [String: Any]) -> Void {
        { d in
            d["x"] = (d["x"] as? Double ?? 0) + dx
            d["y"] = (d["y"] as? Double ?? 0) + dy
        }
    }

    private static func close(_ library: LibraryModel) async {
        await quiet()
        library.openNotebook = nil
        await wait(1.2)
        Store.finishPendingSaves()
    }
    private static func open(_ library: LibraryModel, _ id: UUID) async -> NotebookView? {
        library.openNotebook = library.notebook(id)
        for _ in 0 ..< 60 {
            await wait(0.25)
            if let v = S.view(id), v.boardPV != nil, v.boardVisibleRect() != nil { await wait(1.5); return v }
        }
        say(false, "白板打不開")
        return nil
    }

    /// 圖裡有幾種顏色（一片空白的只有一種）
    private static func colours(_ image: UIImage) -> Int {
        guard let cg = image.cgImage, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return 0 }
        let w = 120, h = 120
        var px = [UInt8](repeating: 0, count: w * h * 4)
        px.withUnsafeMutableBytes { b in
            CGContext(data: b.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        var seen = Set<Int>()
        for i in 0 ..< w * h { seen.insert(Int(px[i * 4] >> 5) << 6 | Int(px[i * 4 + 1] >> 5) << 3 | Int(px[i * 4 + 2] >> 5)) }
        return seen.count
    }

    // MARK: packdisk

    static func disk(_ library: LibraryModel, _ first: NotebookView, _ pv: NotePageView) async {
        var v = first
        let book = v.model.meta.id, page = pv.page.id, folder = Store.imagesFolder(book)
        let m = await S.fill(v, pv)
        PenBoxModel.shared.select(.lasso)
        guard let before = S.now(v) else { return }
        let beforeInk = pv.canvas.drawing.strokes
        v.selfTestLasso(m.ring)
        await wait(0.4)
        guard let e = v.shapeEditor, v.pack(e.picked, name: "推導過程"), let tag = label(v), let pack = tag.pack else { return say(false, "沒有收起來") }

        // 1. 檔案裡是攤開的圖
        await quiet()
        let url = folder.appendingPathComponent(PackPicture.name(pack.id))
        guard let b = rawBox(book), let picture = ImageDisplay.decode(url, maxPixel: 1600), let plain = UIImage(contentsOfFile: url.path) else { return say(false, "沒有畫好攤開的圖") }
        say(b.file == url.lastPathComponent && b.width > 200 && b.height > 200 && b.pack?.label?.file == tag.file, "檔案裡寫的是攤開的圖，\(Int(b.width))×\(Int(b.height)) 點，小標籤另外記著")
        say(CGRect(x: b.x, y: b.y, width: b.width, height: b.height).contains(pack.rect.insetBy(dx: 1, dy: 1)), "圖放在原本那一坨的位置")
        let ratio = plain.size.width / plain.size.height
        say(abs(ratio - b.width / b.height) < 0.02 && colours(picture) > 8 && colours(plain) > 8, "圖讀得出來、有內容（\(Int(plain.size.width))×\(Int(plain.size.height)) 像素，\(colours(picture)) 種顏色）")
        let bytes = (try? Data(contentsOf: url).count) ?? 0
        print("　　圖檔 \(bytes / 1024) KB")
        say(Store.diskNotebook(book)?.allImages == v.model.notebook.allImages, "新版讀回來：跟畫面上的完全一樣")

        // 2. 舊版（v12.18.0 以前）存過、還搬過
        await close(library)
        oldSave(book, edit: shift(40, 30))
        say(rawBox(book)?.pack == nil, "假裝舊版存過：檔案裡只剩一張圖")
        guard let v2 = await open(library, book), let pv2 = v2.boardPV else { return }
        v = v2
        guard let back = label(v) else { return say(false, "回到新版：小標籤沒有回來") }
        say(back.pack == pack, "回到新版：裡面的每一樣都一樣")
        say(abs(back.x - tag.x - 40) < 0.01 && abs(back.y - tag.y - 30) < 0.01 && abs(back.width - tag.width) < 0.01 && back.file == tag.file && back.id == tag.id,
            "小標籤跟著舊版裡搬的位置（\(Int((back.x - tag.x).rounded())), \(Int((back.y - tag.y).rounded()))）")
        await quiet()
        say(rawBox(book)?.pack?.label != nil, "檔案又補回完整的")
        v.unpack(back.id)
        await wait(1)
        if let now = S.now(v) {
            let d = differ(before, beforeInk, now, pv2.canvas.drawing.strokes, dx: 40, dy: 30)
            say(d.isEmpty, "攤回白板：跟收之前一樣，整坨移了 40、30　\(d)")
        }
        v.history.undo()
        await wait(1)

        // 3. v12.19.0、v12.20.0 存過（認得 pack、不認得 label）
        await close(library)
        restoreForm(book, pack, back, old20: true)
        if let seen = raw(book)?.allImages.first(where: { $0.pack != nil }), let p = seen.pack {
            let dx = seen.x + seen.width / 2 - p.spot.x, want = back.x + back.width / 2 - pack.spot.x
            say(p.label == nil && PackPicture.owns(seen.file) && abs(dx - want) < 0.01, "在 v12.20.0 裡按攤回，位置也是對的（移 \(Int(dx.rounded()))）")
        }
        guard let v3 = await open(library, book) else { return }
        v = v3
        say(label(v)?.pack == pack && abs((label(v)?.x ?? 0) - back.x) < 0.01, "v12.20.0 存過再回來：小標籤、內容都一樣")

        // 4. 舊版裡改了名稱
        await close(library)
        oldSave(book, edit: { $0["caption"] = "改過的很長很長的名稱" })
        guard let v4 = await open(library, book) else { return }
        v = v4
        if let t = label(v) {
            say(t.caption == "改過的很長很長的名稱" && t.pack == pack && t.file != tag.file && t.width > tag.width + 20 && !t.file.isEmpty, "舊版裡改過名稱：小標籤照新的名稱重畫")
        } else { say(false, "改過名稱之後沒有回來") }

        // 5. v12.20.0 收的、還沒有圖：打開 App 就補（不用打開那張白板）
        await close(library)
        restoreForm(book, pack, tag, old20: false)
        do { try FileManager.default.removeItem(at: url) } catch { say(false, "\(error)") }
        say(rawBox(book)?.file == tag.file && rawBox(book)?.pack?.label == nil && !Store.exists(url), "換成 v12.20.0 存的樣子（沒有圖）")
        UserDefaults.standard.removeObject(forKey: "packPicturesChecked")
        PackPicture.checkAll()
        await wait(2)
        await quiet()
        say(Store.exists(url) && rawBox(book)?.pack?.label != nil && Store.diskNotebook(book)?.allImages.first?.pack == pack, "沒有打開那張白板，圖也補好了、檔案換成新的樣子")

        // 6. 抄到別本（搬頁、複製）：圖也跟著
        let other = library.addBoard(in: nil, title: "別張白板", width: 20 * 842, height: 20 * 595)
        if let rows = Store.diskNotebook(book)?.rows, let copies = Store.cloneRows(rows, to: other.id) {
            var data = Store.peekNotebook(other.id)
            data.rows = copies
            Store.saveNotebook(data, id: other.id)
            Store.finishPendingSaves()
            say(rawBox(other.id)?.pack?.label != nil, "抄到別本：檔案裡也是攤開的圖")
            oldSave(other.id)
            say(Store.diskNotebook(other.id)?.allImages.first?.pack?.texts.count == pack.texts.count, "那一本被舊版存過：一樣拿得回來")
        } else { say(false, "抄不過去") }

        // 7. 歷史版本
        if let d = Store.diskNotebook(book), let snap = Store.makeSnapshot(d, id: book, manual: true, reason: "測試") {
            let file = Store.historyDir(book).appendingPathComponent(snap.id).appendingPathComponent("notebook.json")
            let inside = Store.decode(NotebookData.self, file)?.allImages.first
            say(inside?.pack?.label != nil && Store.snapshotNotebook(snap, notebook: book)?.allImages == d.allImages, "歷史版本：舊版也看得到，讀回來一樣")
        } else { say(false, "歷史版本存不起來") }

        // 8. 收合的區塊裡面的
        if var d = Store.diskNotebook(book), var t = d.allImages.first {
            t.id = UUID()
            var f = BoardFrame(name: "收合的", x: 0, y: 0, width: 100, height: 100)
            f.stash = FrameStash(originX: 0, originY: 0, drawing: Data(), images: [t])
            d.frames = (d.frames ?? []) + [f]
            let o = d.opened(folder)
            say(PackPicture.owns(o.frames?.last?.stash?.images.first?.file ?? "") && o.folded(folder).allImages == d.allImages, "收合的區塊裡的小標籤也一樣處理")
        }

        // 9. 在舊版刪掉的，不會又跑回來
        let whole = try? Data(contentsOf: Store.notebookURL(book))
        if var d = raw(book) {
            d.rows[0].pages[0].images?.removeAll { $0.pack != nil }
            Store.encode(d, to: Store.notebookURL(book))
            say(Store.diskNotebook(book)?.allImages.contains { $0.pack != nil } == false, "在舊版刪掉的不會又跑回來")
        }
        // 10. 圖檔後面壞掉：至少圖還看得到，不會變成空的
        if let whole, let good = try? Data(contentsOf: url) {
            try? whole.write(to: Store.notebookURL(book))
            oldSave(book)
            try? good.dropLast(10).write(to: url)
            let left = Store.diskNotebook(book)?.allImages.first
            say(left?.pack == nil && left?.file == url.lastPathComponent && ImageDisplay.decode(url, maxPixel: 400) != nil, "圖檔後面壞掉：照樣是一張看得到的圖")
            try? good.write(to: url)
            say(Store.diskNotebook(book)?.allImages.first?.pack == pack, "圖檔好了就接回來")
        }
        _ = page
        // 最後停在舊版看到的樣子（那張圖直接放在畫面上）
        if let window = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first {
            let view = UIImageView(image: plain)
            view.contentMode = .scaleAspectFit
            view.backgroundColor = .darkGray
            view.frame = window.bounds.insetBy(dx: 40, dy: 120)
            window.addSubview(view)
        }
    }

    /// 直接寫成某一版存的樣子。old20：v12.20.0 讀過新版的檔再存（攤開的圖、有 pack、沒有 label）；不是的話是它自己收的（小標籤、有 pack）
    private static func restoreForm(_ book: UUID, _ pack: BoardPack, _ tag: ImageBox, old20: Bool) {
        guard var d = Store.diskNotebook(book), let i = d.rows[0].pages[0].images?.firstIndex(where: { $0.pack != nil || PackPicture.owns($0.file) }) else { return say(false, "檔案裡沒有小標籤") }
        var t = tag
        t.pack = pack
        if old20 {
            t = t.opened(Store.imagesFolder(book))
            t.pack?.label = nil
        }
        d.rows[0].pages[0].images?[i] = t
        Store.encode(d, to: Store.notebookURL(book))
    }

    // MARK: 真的裝舊版

    static func save(_ library: LibraryModel, _ v: NotebookView, _ pv: NotePageView) async {
        let m = await S.fill(v, pv)
        PenBoxModel.shared.select(.lasso)
        UserDefaults.standard.set(pv.canvas.drawing.strokes.count, forKey: ink)
        v.selfTestLasso(m.ring)
        await wait(0.4)
        guard let e = v.shapeEditor, v.pack(e.picked, name: "推導過程"), let tag = label(v), let pack = tag.pack else { return say(false, "沒有收起來") }
        await quiet()
        UserDefaults.standard.set(try? Store.json(pack), forKey: wanted)
        UserDefaults.standard.set([Double(tag.x), Double(tag.y)], forKey: place)
        UserDefaults.standard.synchronize()
        say(rawBox(v.model.meta.id)?.pack?.label != nil, "收好了，檔案裡是攤開的圖")
    }

    static func back(_ library: LibraryModel) async {
        guard let meta = library.library.notebooks.last(where: { $0.title == "相容測試" }) else { return say(false, "找不到那張白板") }
        let b = rawBox(meta.id)
        print("　　舊版存過的檔案：\(b?.file.prefix(9) ?? "沒有")…，pack \(b?.pack == nil ? "不見了" : "還在")，label \(b?.pack?.label == nil ? "不見了" : "還在")")
        say(b != nil && b?.pack?.label == nil, "舊版真的存過檔了")
        let want = UserDefaults.standard.data(forKey: wanted).flatMap { try? JSONDecoder().decode(BoardPack.self, from: $0) }
        let at = UserDefaults.standard.array(forKey: place) as? [Double] ?? [0, 0]
        guard let v = await open(library, meta.id), let pv = v.boardPV, let tag = label(v) else { return say(false, "小標籤沒有回來") }
        say(want != nil && tag.pack == want, "裝回新版：小標籤回來了，裡面 \(tag.pack?.texts.count ?? 0) 個方塊、\(tag.pack?.images.count ?? 0) 張圖都一樣")
        say(abs(tag.x - at[0] - 30) < 0.02 && abs(tag.y - at[1] - 20) < 0.02, "位置跟著舊版裡搬的（移 \(Int((tag.x - at[0]).rounded())), \(Int((tag.y - at[1]).rounded()))）")
        v.unpack(tag.id)
        await wait(1)
        say(pv.canvas.drawing.strokes.count == UserDefaults.standard.integer(forKey: ink), "攤回白板：\(pv.canvas.drawing.strokes.count) 筆都在")
        v.history.undo()
        await wait(1)
        v.boardShow(center: CGPoint(x: tag.x + tag.width / 2, y: tag.y + tag.height / 2), zoom: v.zoom)
        v.peek(tag.id)
        say(await ready(v)?.isReady == true, "點開看得到")
        await wait(1)
    }
}
