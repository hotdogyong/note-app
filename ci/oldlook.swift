import UIKit

// 只有編舊版的時候才放進去（sim.yml 的 old；v12.20.1）：在舊版裡打開新版收起來的白板，把那張圖搬一點點、存檔。只能用舊版也有的東西
@MainActor
enum OldLook {
    static func run(_ library: LibraryModel) {
        Task { @MainActor in
            func wait(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
            print("舊版 \(appVersion)")
            guard let meta = library.library.notebooks.last(where: { $0.title == "相容測試" }) else { return print("不對：找不到那張白板\n[場景結果]") }
            library.openNotebook = meta
            await wait(5)
            guard let v = NotebookView.openViews.allObjects.first(where: { $0.window != nil && $0.model.meta.id == meta.id }),
                  let page = v.model.notebook.rows.first?.pages.first else { return print("不對：白板打不開\n[場景結果]") }
            var images = v.model.images(of: page.id)
            guard let i = images.firstIndex(where: { $0.file.hasPrefix("pack-") }) else { return print("不對：沒有那張圖\n[場景結果]") }
            let b = images[i]
            print("對：舊版裡是一張 \(Int(b.width))×\(Int(b.height)) 點的圖，名稱「\(b.caption ?? "")」")
            images[i].x += 30
            images[i].y += 20
            v.model.setImages(images, pageID: page.id)
            Store.finishPendingSaves()
            // 重新打開：看到的是舊版自己存的、自己讀的
            library.openNotebook = nil
            await wait(1.5)
            library.openNotebook = meta
            await wait(4)
            if let v = NotebookView.openViews.allObjects.first(where: { $0.window != nil && $0.model.meta.id == meta.id }) {
                v.boardShow(center: CGPoint(x: b.x + b.width / 2 + 60, y: b.y + b.height / 2), zoom: v.zoom)
            }
            await wait(3)
            print("[場景結果]")
        }
    }
}
