import UIKit
import PencilKit

// StrokeBatch.swift：一次改很多筆筆跡（v12.17.69，使用者：筆跡多的時候要順）
// （筆記 App 的一部分；版本號與檔案清單在 ContentView.swift 開頭）
//
// PKDrawing.strokes 每讀一次，都把整頁的筆跡重新轉成一個新陣列；每改一次（strokes[i] = …、remove(at:)、append）
// 是「讀一次＋整份重建一次」。以前很多地方在迴圈裡一筆一筆改：選 300 筆、整頁 8000 筆，就是整頁轉 600 次，
// 選取的東西一拖就停住一兩秒。一律改成：陣列拿一次 → 在陣列上改完 → 只重建一次。

extension PKDrawing {
    /// 拿掉這幾筆，其他的順序不變
    func removingStrokes<S: Sequence>(_ indices: S) -> PKDrawing where S.Element == Int {
        let drop = Set(indices)
        if drop.isEmpty { return self }
        let all = strokes
        var kept: [PKStroke] = []
        kept.reserveCapacity(all.count)
        for (i, stroke) in all.enumerated() where !drop.contains(i) { kept.append(stroke) }
        return kept.count == all.count ? self : withStrokes(kept)
    }

    /// 拿掉這幾筆，順便把拿掉的照原本的順序交出來
    func takingStrokes<S: Sequence>(_ indices: S) -> (rest: PKDrawing, taken: [PKStroke]) where S.Element == Int {
        let pick = Set(indices)
        if pick.isEmpty { return (self, []) }
        let all = strokes
        var kept: [PKStroke] = []
        var taken: [PKStroke] = []
        kept.reserveCapacity(all.count)
        taken.reserveCapacity(pick.count)
        for (i, stroke) in all.enumerated() {
            if pick.contains(i) { taken.append(stroke) } else { kept.append(stroke) }
        }
        return taken.isEmpty ? (self, []) : (withStrokes(kept), taken)
    }

    /// 這幾筆換成 change 回傳的樣子（位置不變）
    func changingStrokes<S: Sequence>(_ indices: S, _ change: (PKStroke) -> PKStroke) -> PKDrawing where S.Element == Int {
        var all = strokes
        var changed = false
        for i in indices where all.indices.contains(i) {
            all[i] = change(all[i])
            changed = true
        }
        return changed ? withStrokes(all) : self
    }

    /// 這幾筆套上變換（搬、縮放）：建新的筆跡物件（PencilKit 才會重畫），筆畫點原封不動
    func movingStrokes<S: Sequence>(_ indices: S, by t: CGAffineTransform) -> PKDrawing where S.Element == Int {
        changingStrokes(indices) { $0.moved(by: t) }
    }

    /// 兩份筆跡合在一起：自己的在下面，another 裡面自己沒有的接在上面
    func combined(with another: PKDrawing) -> PKDrawing {
        let mine = strokes
        let keys = Set(mine.map { StrokeKey($0) })
        return withStrokes(mine + another.strokes.filter { !keys.contains(StrokeKey($0)) })
    }

    /// 接在最後面（最上層）
    func addingStrokes(_ more: [PKStroke]) -> PKDrawing {
        more.isEmpty ? self : withStrokes(strokes + more)
    }

    /// 同一份筆跡換成這些筆（跟以前的 drawing.strokes = … 一樣，只寫一次）
    func withStrokes(_ all: [PKStroke]) -> PKDrawing {
        var d = self
        d.strokes = all
        return d
    }
}

extension PKStroke {
    /// 同一筆套上變換：墨水、筆畫點、擦掉的地方、鉛筆的紋路都一樣
    func moved(by t: CGAffineTransform) -> PKStroke {
        PKStroke(ink: ink, path: path, transform: transform.concatenating(t), mask: mask, randomSeed: randomSeed)
    }
}

/// 一筆的外框當鑰匙（比對兩份筆跡差在哪；以前用 [CGFloat]，每一筆都要多配置一個陣列）
struct StrokeRectKey: Hashable {
    let x: CGFloat, y: CGFloat, w: CGFloat, h: CGFloat

    init(_ r: CGRect) {
        x = r.minX
        y = r.minY
        w = r.width
        h = r.height
    }

    init(_ stroke: PKStroke) { self.init(stroke.renderBounds) }
}

/// 一筆的身分：外框、點數、下筆時間（PKStroke 不能直接比；以前組成一串字，幾千筆很慢）
struct StrokeKey: Hashable {
    let rect: StrokeRectKey
    let points: Int
    let time: TimeInterval

    init(_ stroke: PKStroke) {
        rect = StrokeRectKey(stroke)
        let path = stroke.path
        points = path.count
        time = path.creationDate.timeIntervalSinceReferenceDate
    }
}
