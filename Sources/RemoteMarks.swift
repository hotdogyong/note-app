import Foundation
import UIKit

// v12.17.43（使用者：可以多一些讓 Claude 操作的功能嗎，比如圖釘）
// 圖釘、區塊（白板的框）：讀、加、改、刪、跳過去。
//   GET  /notebooks/{id}/marks                     → {pins: [...], frames: [...], colors, symbols}
//   POST /notebooks/{id}/marks                     → {pins: {add, update, delete}, frames: {add, update, delete}}
//        打開中的那本走畫面改，一次是一步「上一步」；沒打開的直接寫進檔案
//   POST /notebooks/{id}/marks/jump                → {pin: id 或名稱} 或 {frame: id 或名稱}：iPad 跳過去（跳之前插旗子）
extension RemoteAPI {

    static let pinColorNames = ["藍", "黃", "紅橘", "粉紅", "淡紫", "橘", "淡黃", "綠", "黑", "灰"]

    static func pinDict(_ p: BoardPin, in t: Target) -> [String: Any] {
        var d: [String: Any] = ["id": p.id.uuidString, "name": p.name, "x": round1(p.x), "y": round1(p.y),
                                "color": pinColorNames[min(max(p.colorIndex, 0), pinColorNames.count - 1)],
                                "symbol": p.symbolName]
        if let g = p.group { d["group"] = g }
        if p.isHidden { d["hidden"] = true }
        if let pid = p.pageID, let loc = locate(pid, in: t.data) { d["page"] = loc + 1 }
        return d
    }

    static func frameDict(_ f: BoardFrame) -> [String: Any] {
        var d: [String: Any] = ["id": f.id.uuidString, "name": f.name, "x": round1(f.x), "y": round1(f.y),
                                "w": round1(f.width), "h": round1(f.height),
                                "color": BoardFrame.palette[min(max(f.color, 0), BoardFrame.palette.count - 1)].name]
        if f.isLocked { d["locked"] = true }
        if f.isCollapsed { d["collapsed"] = true }
        if let rgb = f.fill, let h = hex(rgb) { d["fill"] = h }
        if f.fillAlpha == 0 { d["fill"] = "none" }
        if let a = f.fillAlpha, a > 0 { d["fillLevel"] = a }
        return d
    }


    /// 頁的 id → 第幾個主頁（0 開始）
    private static func locate(_ pageID: UUID, in data: NotebookData) -> Int? {
        data.rows.firstIndex { row in row.pages.contains { $0.id == pageID } }
    }

    /// GET /notebooks/{id}/marks
    static func marks(_ key: String) throws -> [String: Any] {
        let t = try target(key)
        let data = t.view?.model.notebook ?? t.data
        let live = Target(meta: t.meta, view: t.view, data: data)
        return ["board": t.isBoard,
                "pins": (data.pins ?? []).map { pinDict($0, in: live) },
                "frames": (data.frames ?? []).map { frameDict($0) },
                "pinColors": pinColorNames,
                "pinSymbols": PinStyle.symbols,
                "frameColors": BoardFrame.palette.map { $0.name },
                "frameFills": BoardFrame.fillNames,
                "frameFillLevels": BoardFrame.fillLevels.map { $0.name }]
    }

    /// 顏色：名稱（藍、紅橘…）或第幾個（0 開始）
    private static func colorIndex(_ v: Any?, names: [String]) -> Int? {
        if let i = v as? Int { return min(max(i, 0), names.count - 1) }
        if let s = v as? String {
            if let i = Int(s) { return min(max(i, 0), names.count - 1) }
            if let i = names.firstIndex(of: s) { return i }
            if let i = names.firstIndex(where: { $0.contains(s) || s.contains($0) }) { return i }
        }
        return nil
    }

    private static func findIndex<T>(_ key: Any?, in list: [T], id: (T) -> UUID, name: (T) -> String) -> Int? {
        guard let s = key as? String else { return nil }
        if let u = UUID(uuidString: s), let i = list.firstIndex(where: { id($0) == u }) { return i }
        let same = list.indices.filter { name(list[$0]) == s }
        return same.count == 1 ? same[0] : nil
    }

    /// POST /notebooks/{id}/marks
    static func editMarks(_ key: String, _ body: [String: Any]) throws -> [String: Any] {
        let t = try target(key)
        let data = t.view?.model.notebook ?? t.data
        var pins = data.pins ?? []
        var frames = data.frames ?? []
        var added: [String: [String]] = ["pins": [], "frames": []]
        var counts: [String: Int] = [:]
        // 要在畫面上做的（v12.17.63）：連內容一起移動、收合／展開、貼合內容。只有打開中的白板能做
        var frameMoves: [(UUID, CGPoint)] = []
        var frameActions: [(UUID, Bool?, Bool)] = []

        // 白板的中心（沒給位置時放在畫面中間）
        var center = CGPoint(x: (data.rows.first?.pages.first?.spec.width ?? 842) / 2,
                             y: (data.rows.first?.pages.first?.spec.height ?? 595) / 2)
        if t.isBoard, let r = t.view?.remoteVisibleRect()?.rect { center = CGPoint(x: r.midX, y: r.midY) }

        if let p = body["pins"] as? [String: Any] {
            for d in (p["delete"] as? [Any]) ?? [] {
                guard let i = findIndex(d, in: pins, id: { $0.id }, name: { $0.name }) else {
                    throw RemoteError(404, "找不到圖釘「\(d)」")
                }
                pins.remove(at: i)
                counts["pinsDeleted", default: 0] += 1
            }
            for case let d as [String: Any] in (p["update"] as? [Any]) ?? [] {
                guard let i = findIndex(d["id"] ?? d["name"], in: pins, id: { $0.id }, name: { $0.name }) else {
                    throw RemoteError(404, "找不到圖釘「\(d["id"] ?? d["name"] ?? "")」")
                }
                try applyPin(d, to: &pins[i], t: t, isNew: false)
                counts["pinsUpdated", default: 0] += 1
            }
            for case let d as [String: Any] in (p["add"] as? [Any]) ?? [] {
                var pin = BoardPin(name: (d["name"] as? String) ?? "圖釘 \(pins.count + 1)",
                                   x: number(d["x"]) ?? center.x, y: number(d["y"]) ?? center.y)
                if let last = pins.last { pin.color = last.color; pin.symbol = last.symbol }
                if !t.isBoard && d["page"] == nil { throw RemoteError(400, "筆記本的圖釘要有 page（第幾頁）") }
                try applyPin(d, to: &pin, t: t, isNew: true)
                pins.append(pin)
                added["pins"]?.append(pin.id.uuidString)
            }
        }
        if let f = body["frames"] as? [String: Any] {
            guard t.isBoard else { throw RemoteError(400, "區塊只有白板有") }
            for d in (f["delete"] as? [Any]) ?? [] {
                guard let i = findIndex(d, in: frames, id: { $0.id }, name: { $0.name }) else {
                    throw RemoteError(404, "找不到區塊「\(d)」")
                }
                if frames[i].isLocked { throw RemoteError(400, "區塊「\(frames[i].name)」鎖住了，要先 locked:false") }
                frames.remove(at: i)
                counts["framesDeleted", default: 0] += 1
            }
            for case let d as [String: Any] in (f["update"] as? [Any]) ?? [] {
                guard let i = findIndex(d["id"] ?? d["name"], in: frames, id: { $0.id }, name: { $0.name }) else {
                    throw RemoteError(404, "找不到區塊「\(d["id"] ?? d["name"] ?? "")」")
                }
                if frames[i].isCollapsed, d["x"] != nil || d["y"] != nil || d["w"] != nil || d["h"] != nil {
                    throw RemoteError(400, "區塊「\(frames[i].name)」收合著，不能移動、改大小")
                }
                try applyFrame(d, to: &frames[i])
                let dx = number(d["dx"]) ?? 0, dy = number(d["dy"]) ?? 0
                let collapse = d["collapsed"] as? Bool
                let fit = d["fit"] as? Bool == true
                if dx != 0 || dy != 0 || collapse != nil || fit {
                    guard t.view != nil else { throw RemoteError(400, "dx、dy（連裡面一起移動）、collapsed、fit 要白板打開著才能做（先 notes_open）") }
                    if dx != 0 || dy != 0 { frameMoves.append((frames[i].id, CGPoint(x: dx, y: dy))) }
                    if collapse != nil || fit { frameActions.append((frames[i].id, collapse, fit)) }
                }
                counts["framesUpdated", default: 0] += 1
            }
            for case let d as [String: Any] in (f["add"] as? [Any]) ?? [] {
                guard let w = number(d["w"]), let h = number(d["h"]), w > 0, h > 0 else {
                    throw RemoteError(400, "新的區塊要有 w、h")
                }
                var frame = BoardFrame(name: (d["name"] as? String) ?? "區塊 \(frames.count + 1)",
                                       x: number(d["x"]) ?? center.x - w / 2, y: number(d["y"]) ?? center.y - h / 2,
                                       width: w, height: h)
                try applyFrame(d, to: &frame)
                frames.append(frame)
                added["frames"]?.append(frame.id.uuidString)
            }
        }
        let changed = (added["pins"]?.count ?? 0) + (added["frames"]?.count ?? 0) + counts.values.reduce(0, +)
        guard changed > 0 else { throw RemoteError(400, "要有 pins 或 frames 的 add、update、delete") }
        // 新的分組名稱登記起來（v12.17.65：以前沒登記，圖釘清單裡看不到這些圖釘）
        let known = (t.view?.model.notebook ?? t.data).pinGroups ?? []
        var newGroups: [String] = []
        for p in pins { if let g = p.group, !known.contains(g), !newGroups.contains(g) { newGroups.append(g) } }
        if let view = t.view {
            for g in newGroups { view.addPinGroup(g) }
            view.history.beginUndoGrouping()
            view.setBoardMarks(frames: frames, pins: pins)        // 一步上一步
            do {
                for (id, d) in frameMoves { try view.remoteMoveFrame(id, by: d) }
                for (id, c, fit) in frameActions { try view.remoteFrameAction(id, collapse: c, fit: fit) }
            } catch {
                view.history.endUndoGrouping()
                throw error
            }
            view.history.endUndoGrouping()
        } else {
            var stored = Store.loadNotebook(t.meta.id)
            if !newGroups.isEmpty { stored.pinGroups = (stored.pinGroups ?? []) + newGroups }
            stored.pins = pins
            stored.frames = t.isBoard ? frames : stored.frames
            Store.saveNotebook(stored, id: t.meta.id)
        }
        RemoteAccess.shared.note("「\(t.meta.title)」改了圖釘、區塊")
        var result: [String: Any] = ["addedPins": added["pins"] ?? [], "addedFrames": added["frames"] ?? []]
        for (k, v) in counts { result[k] = v }
        if t.view != nil { result["undo"] = "iPad 上按一次上一步就全部還原" }
        return result
    }

    private static func applyPin(_ d: [String: Any], to pin: inout BoardPin, t: Target, isNew: Bool) throws {
        if let n = d["rename"] as? String ?? (isNew ? nil : d["newName"] as? String), !n.isEmpty { pin.name = n }
        if isNew, let n = d["name"] as? String, !n.isEmpty { pin.name = n }
        if let x = number(d["x"]) { pin.x = x }
        if let y = number(d["y"]) { pin.y = y }
        if let c = colorIndex(d["color"], names: pinColorNames) { pin.color = c }
        if let s = d["symbol"] as? String {
            guard PinStyle.symbols.contains(s) else { throw RemoteError(400, "symbol 只能是：\(PinStyle.symbols.joined(separator: "、"))") }
            pin.symbol = s
        }
        if d.keys.contains("group") { pin.group = (d["group"] as? String).flatMap { $0.isEmpty ? nil : $0 } }
        if let h = d["hidden"] as? Bool { pin.hidden = h ? true : nil }
        if !t.isBoard, d["page"] != nil {
            let loc = try page(d["page"], in: t)
            pin.pageID = t.data.rows[loc.row].pages[loc.index].id
        }
    }

    private static func applyFrame(_ d: [String: Any], to frame: inout BoardFrame) throws {
        // 裡面的顏色（v12.17.63）：none、default、名稱（frameFills）、#RRGGBB；深淺 fillLevel：淡／中／深／實心 或 0～1
        if let v = d["fill"] {
            if v is NSNull || (v as? String) == "default" {
                frame.fill = nil
                frame.fillAlpha = nil
            } else if (v as? String) == "none" {
                frame.fillAlpha = 0
            } else if let name = v as? String, let i = BoardFrame.fillNames.firstIndex(of: name) {
                frame.fill = TextBoxStyle.palette.compactMap { $0 }[i]
                if frame.fillAlpha == 0 { frame.fillAlpha = nil }
            } else if let c = color(v) {
                frame.fill = Array(c.prefix(3))
                if frame.fillAlpha == 0 { frame.fillAlpha = nil }
            } else {
                throw RemoteError(400, "fill 只能是 none、default、\(BoardFrame.fillNames.joined(separator: "、")) 或 #RRGGBB")
            }
        }
        if let v = d["fillLevel"] {
            if let name = v as? String, let l = BoardFrame.fillLevels.first(where: { $0.name == name }) {
                frame.fillAlpha = l.alpha
            } else if let a = number(v), a > 0, a <= 1 {
                frame.fillAlpha = Double(a)
            } else {
                throw RemoteError(400, "fillLevel 只能是 淡、中、深、實心 或 0～1 的數字")
            }
        }
        if let n = d["rename"] as? String, !n.isEmpty { frame.name = n }
        if let x = number(d["x"]) { frame.x = x }
        if let y = number(d["y"]) { frame.y = y }
        if let w = number(d["w"]), w > 20 { frame.width = w }
        if let h = number(d["h"]), h > 20 { frame.height = h }
        if let c = colorIndex(d["color"], names: BoardFrame.palette.map { $0.name }) { frame.color = c }
        if let l = d["locked"] as? Bool { frame.locked = l ? true : nil }
    }

    /// POST /notebooks/{id}/marks/jump：{pin} 或 {frame}（id 或名稱）；沒打開會先打開
    static func jumpToMark(_ key: String, _ body: [String: Any]) throws -> [String: Any] {
        guard let library = library else { throw RemoteError(500, "首頁還沒準備好") }
        let t = try target(key)
        let data = t.view?.model.notebook ?? t.data
        var pinID: UUID?
        var frameID: UUID?
        var name = ""
        if let p = body["pin"] {
            let pins = data.pins ?? []
            guard let i = findIndex(p, in: pins, id: { $0.id }, name: { $0.name }) else { throw RemoteError(404, "找不到圖釘「\(p)」") }
            pinID = pins[i].id
            name = pins[i].name
        } else if let f = body["frame"] {
            let frames = data.frames ?? []
            guard let i = findIndex(f, in: frames, id: { $0.id }, name: { $0.name }) else { throw RemoteError(404, "找不到區塊「\(f)」") }
            frameID = frames[i].id
            name = frames[i].name
        } else {
            throw RemoteError(400, "要有 pin 或 frame")
        }
        let id = t.meta.id
        let front = frontView()?.model.meta.id == id
        if !front { library.openNotebook = library.notebook(id) ?? t.meta }
        let go: @MainActor () -> Void = {
            guard let view = RemoteAPI.openView(id) else { return }
            if let p = pinID { view.jumpToPin(p) }
            if let f = frameID { view.jumpToFrame(f) }
        }
        if front {
            go()
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.3) { MainActor.assumeIsolated { go() } }
        }
        RemoteAccess.shared.note("跳到「\(name)」")
        var result: [String: Any] = ["jumped": name, "notebook": t.meta.title]
        if !front { result["note"] = "剛打開，過 1～2 秒再讀 current" }
        return result
    }
}

/// 數學式排好的圖的記憶體快取（v12.17.43）：NSCache，照像素算成本，上限 160 MB
final class ImageMemory: @unchecked Sendable {      // NSCache 本身可以跨執行緒用
    private let cache = NSCache<NSString, UIImage>()
    init(limitMB: Int = 160) { cache.totalCostLimit = limitMB * 1_048_576 }
    func removeAll() { cache.removeAllObjects() }

    subscript(key: String) -> UIImage? {
        get { cache.object(forKey: key as NSString) }
        set {
            if let image = newValue {
                let cost = image.cgImage.map { $0.bytesPerRow * $0.height } ?? 0
                cache.setObject(image, forKey: key as NSString, cost: cost)
            } else {
                cache.removeObject(forKey: key as NSString)
            }
        }
    }
}
