import SwiftUI
import UIKit
import PhotosUI

/// 首頁封面（v12.17.50）
/// - 白板預設：離開白板時看到的畫面（`NotebookView.saveLeaveCover`），存成 `_App資料/封面/<id>-畫面.jpg`
/// - 長按 →「封面」：自動（白板＝離開時的畫面、筆記本＝第一頁）、選一張照片（`<id>-照片.jpg`）、純色＋名稱
/// 這些是使用者選的，放在 `_App資料/封面`（不是會被清掉的「封面快取」）
@MainActor
enum CoverStore {
    static let changed = Notification.Name("CoverStore.changed")

    static var dir: URL { Store.systemDir.appendingPathComponent("封面", isDirectory: true) }
    nonisolated static func viewURL(_ id: UUID, in dir: URL) -> URL { dir.appendingPathComponent(id.uuidString + "-畫面.jpg") }
    nonisolated static func photoURL(_ id: UUID, in dir: URL) -> URL { dir.appendingPathComponent(id.uuidString + "-照片.jpg") }

    /// 純色封面的顏色
    static let colors: [(name: String, color: UIColor)] = [
        ("藍", UIColor(red: 0.33, green: 0.55, blue: 0.93, alpha: 1)),
        ("天藍", UIColor(red: 0.45, green: 0.72, blue: 1.0, alpha: 1)),
        ("綠", UIColor(red: 0.30, green: 0.69, blue: 0.47, alpha: 1)),
        ("黃", UIColor(red: 0.96, green: 0.76, blue: 0.26, alpha: 1)),
        ("橘", UIColor(red: 0.96, green: 0.55, blue: 0.25, alpha: 1)),
        ("紅", UIColor(red: 0.89, green: 0.33, blue: 0.33, alpha: 1)),
        ("紫", UIColor(red: 0.60, green: 0.45, blue: 0.85, alpha: 1)),
        ("灰", UIColor(red: 0.42, green: 0.45, blue: 0.50, alpha: 1)),
        ("黑", UIColor(red: 0.13, green: 0.14, blue: 0.16, alpha: 1)),
    ]

    /// 存離開時的畫面（主執行緒拍、縮小、編碼（440 像素，幾毫秒）；寫檔在背景）
    static var lastViewSave = "還沒存過"          // 場景 boardcover 看哪一步出問題
    static func saveView(_ image: UIImage, id: UUID) {
        guard let jpg = image.jpegData(compressionQuality: 0.8) else {
            lastViewSave = "編碼失敗（\(Int(image.size.width))×\(Int(image.size.height))，scale \(image.scale)）"
            return
        }
        let folder = dir
        lastViewSave = "編碼好 \(jpg.count / 1024) KB，寫檔中"
        Task.detached(priority: .utility) {
            let result: String
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try jpg.write(to: viewURL(id, in: folder), options: .atomic)
                result = "寫好 \(jpg.count / 1024) KB"
            } catch {
                result = "寫檔失敗：\(error.localizedDescription)"      // 封面只是方便看，寫不進去就照舊的樣子
            }
            await MainActor.run {
                lastViewSave = result
                NotificationCenter.default.post(name: changed, object: id)
            }
        }
    }

    /// 選的照片：縮到長邊 900 像素再存
    static func savePhoto(_ data: Data, id: UUID) async -> Bool {
        let folder = dir
        return await Task.detached(priority: .userInitiated) { () -> Bool in
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,      // 照片的方向
                kCGImageSourceThumbnailMaxPixelSize: 900,
                kCGImageSourceShouldCache: false,
            ]
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
                  let jpg = UIImage(cgImage: image).jpegData(compressionQuality: 0.85) else { return false }
            Store.ensureDir(folder)
            do {
                try jpg.write(to: photoURL(id, in: folder), options: .atomic)
                return true
            } catch {
                return false
            }
        }.value
    }

    /// 讀檔（背景）
    static func load(_ url: URL) async -> UIImage? {
        await Task.detached(priority: .userInitiated) { () -> ImageBoxSendable? in
            guard let data = try? Data(contentsOf: url), let image = UIImage(data: data, scale: 2) else { return nil }
            return ImageBoxSendable(image: image.preparingForDisplay() ?? image)   // 解碼也在背景（v12.17.69；捲首頁時不頓）
        }.value?.image
    }

    /// 純色＋名稱（A4 比例）
    static func colorCover(title: String, color index: Int) -> UIImage {
        let size = CGSize(width: 220, height: 311)
        let color = colors[max(0, min(index, colors.count - 1))].color
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            color.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            UIColor.black.withAlphaComponent(0.12).setFill()
            ctx.fill(CGRect(x: 14, y: 0, width: 6, height: size.height))          // 書背的線
            let style = NSMutableParagraphStyle()
            style.alignment = .center
            style.lineBreakMode = .byWordWrapping
            let attrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 26, weight: .bold),
                .foregroundColor: UIColor.white,
                .paragraphStyle: style,
            ]
            let box = CGRect(x: 30, y: 0, width: size.width - 46, height: size.height)
            let text = NSAttributedString(string: title, attributes: attrs)
            let h = min(box.height - 40, text.boundingRect(with: CGSize(width: box.width, height: .greatestFiniteMagnitude),
                                                          options: [.usesLineFragmentOrigin], context: nil).height)
            text.draw(with: CGRect(x: box.minX, y: (size.height - h) / 2 - 20, width: box.width, height: h),
                      options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], context: nil)
        }
    }
}

/// 長按 →「封面」選照片用的
struct CoverPhotoRequest: Identifiable {
    let id: UUID
}
