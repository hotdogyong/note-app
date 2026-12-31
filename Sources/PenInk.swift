import SwiftUI
import UIKit

// PenInk.swift（v12.17.86）：一支筆換好幾個顏色。
// 使用者：「像筆粗細那樣點一下可以換顏色」「超過三個就適合整排放在旁邊，長壓顏色出盤，還要能收回去」。
// 每支筆有自己的常用顏色，照筆的編號記，每一本筆記本都一樣；「現在用哪一個」跟粗細一樣，在筆記本裡換只影響那一本。
// 筆盒的顏色鈕：
//   三個以內：點一下換下一個；按住（或往畫面裡面拉）整排拿出來，滑到要的顏色放開就選好、自己收回去；沒有選就留在外面。
//   四個以上：點一下就整排拿出來，留在筆盒旁邊，點了直接換。
//   整排在外面的時候：再點一下顏色鈕、或點箭頭，收回去。

/// 常用顏色的一個：一個顏色，或「萬用」（淺色頁面、深色頁面各一個）
struct PenInk: Codable, Hashable {
    var rgb: [Double]            // 單色；萬用的話是淺色頁面那一個
    var dark: [Double]?          // 有＝萬用，深色頁面用這個

    init(_ rgb: [Double], dark: [Double]? = nil) {
        self.rgb = rgb
        self.dark = dark
    }

    /// 這支筆現在的顏色
    init(_ p: PenPreset) {
        if p.isAdaptive {
            self.init(Array(p.lightValues.prefix(3)), dark: Array(p.darkValues.prefix(3)))
        } else {
            self.init(Array(p.rgba.prefix(3)))
        }
    }

    /// 存檔壞掉的不要（少一個數字，拿來畫就會當掉）
    var isWhole: Bool { rgb.count >= 3 && (dark?.count ?? 3) >= 3 && (rgb + (dark ?? [])).allSatisfy(\.isFinite) }

    private static func same(_ a: [Double], _ b: [Double]) -> Bool {
        a.count >= 3 && b.count >= 3 && (0 ..< 3).allSatisfy { abs(a[$0] - b[$0]) < 0.005 }
    }

    /// 看起來是不是同一個顏色（單色和萬用不算同一個）
    func same(_ o: PenInk) -> Bool {
        guard Self.same(rgb, o.rgb) else { return false }
        guard let a = dark, let b = o.dark else { return dark == nil && o.dark == nil }
        return Self.same(a, b)
    }

    /// 套到筆上：粗細、不透明度、線條照舊
    func on(_ p: PenPreset) -> PenPreset {
        var q = p
        q.rgba = [rgb[0], rgb[1], rgb[2], p.opacity]
        if let d = dark {
            q.adaptive = true
            q.lightRGB = rgb
            q.darkRGB = d
        } else {
            q.adaptive = nil
        }
        return q
    }

    /// 念給旁白聽的名字
    var name: String {
        guard let d = dark else { return Self.word(rgb) }
        return "萬用（\(Self.word(rgb))／\(Self.word(d))）"
    }

    private static func word(_ c: [Double]) -> String {
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0
        UIColor(red: c[0], green: c[1], blue: c[2], alpha: 1).getHue(&h, saturation: &s, brightness: &b, alpha: nil)
        if b < 0.15 { return "黑" }
        if s < 0.12 { return b > 0.9 ? "白" : "灰" }
        let angle = h * 360
        if angle < 15 || angle >= 345 { return "紅" }
        if angle < 45 { return "橘" }
        if angle < 70 { return "黃" }
        if angle < 165 { return "綠" }
        if angle < 195 { return "青" }
        if angle < 255 { return "藍" }
        if angle < 290 { return "紫" }
        return "粉紅"
    }
}

extension InkDot {
    /// 常用顏色的圓點：不管筆多透明都畫實心的，螢光筆的顏色才認得出來
    init(_ ink: PenInk, line: CGFloat = 1) {
        let c = Color(uiColor: PenPreset.color(ink.rgb))
        self.init(color: c, adaptive: ink.dark != nil, light: c, dark: Color(uiColor: PenPreset.color(ink.dark ?? ink.rgb)), line: line)
    }
}

// MARK: - 資料

/// 停在某一邊的時候蓋住螢幕的哪裡（沒有就是 .zero）
struct PenCover: Equatable {
    var dock = PenDock.trailing
    var rect = CGRect.zero
}

/// 筆盒現在蓋住哪裡，給要讓開的小東西看（放進 PenBoxModel 的 @Published，整個編輯畫面會跟著重算）
@MainActor
final class PenSpot: ObservableObject {
    static let shared = PenSpot()
    @Published var cover = PenCover()
}

extension PenBoxModel {
    static let inkKey = "penBoxInks"               // 「penBox」開頭的設定都會跟著備份
    /// 這麼多個以內：點一下換下一個。再多，要點好幾下才輪得到，改成點一下整排拿出來
    static let fewInks = 3
    static let mostInks = 12

    static func loadInks() -> [String: [PenInk]] {
        guard let data = UserDefaults.standard.data(forKey: inkKey),
              let saved = try? JSONDecoder().decode([String: [PenInk]].self, from: data) else { return [:] }
        return saved.mapValues { $0.filter(\.isWhole) }
    }

    /// 這支筆的常用顏色，照排好的順序
    func inkList(_ id: UUID) -> [PenInk] { inks[id.uuidString] ?? [] }

    func setInks(_ id: UUID, _ list: [PenInk]) {
        inks[id.uuidString] = list.isEmpty ? nil : list
        if let data = try? JSONEncoder().encode(inks) { UserDefaults.standard.set(data, forKey: Self.inkKey) }
    }

    /// 現在這支筆的常用顏色（橡皮擦、套索的時候沒有）
    var currentInks: [PenInk] { currentPreset.map { inkList($0.id) } ?? [] }

    /// 整排顏色現在看不看得到：拿出來了、筆盒沒有縮在角落、這支筆有兩個以上
    var showsInkTray: Bool { inkTray && !minimized && currentInks.count >= 2 }

    /// 筆盒停在左邊、右邊時佔掉多寬（文字工具列、影片視窗要讓開）；整排顏色拿出來的時候也算
    var sideCover: CGFloat { showsInkTray ? 76 + InkButton.across + InkButton.between : 76 }

    func setInkTray(_ on: Bool) {
        guard inkTray != on else { return }
        inkTray = on
        save()
        // 正開著的文字工具列跟著讓開
        UIView.animate(withDuration: 0.25, delay: 0, options: [.curveEaseInOut, .beginFromCurrentState, .allowUserInteraction]) {
            for v in NotebookView.openViews.allObjects where v.window != nil { v.positionTextBar() }
        }
    }

    /// 筆盒或整排顏色換了地方：左下角的百分比、右下角的位置預覽要不要動，重算一次
    /// （v12.17.87：平常是筆盒讓百分比；視窗很小放不下的時候才是它讓）。
    /// 換邊的時候按鈕的位置會分兩次更新，等這一輪都排好再一起算
    func coversMoved() {
        guard !clearingCorners else { return }
        clearingCorners = true
        DispatchQueue.main.async { [self] in
            clearingCorners = false
            UIView.animate(withDuration: 0.25, delay: 0, options: [.curveEaseInOut, .beginFromCurrentState, .allowUserInteraction]) {
                for v in NotebookView.openViews.allObjects where v.window != nil { v.layoutBoardHUD() }
            }
            for v in NotebookView.openViews.allObjects where v.window != nil { v.settleBars() }
        }
    }

    func useInk(_ ink: PenInk) {
        guard case .preset(let id) = selection, let i = presets.firstIndex(where: { $0.id == id }) else { return }
        presets[i] = ink.on(presets[i])
        changed()
    }

    /// 換到下一個常用顏色，最後一個之後回到第一個；現在的顏色不在裡面就從第一個開始
    func nextInk() {
        let list = currentInks
        guard list.count >= 2, let p = currentPreset else { return }
        let now = PenInk(p)
        let k = list.firstIndex { $0.same(now) }
        useInk(list[k.map { ($0 + 1) % list.count } ?? 0])
    }

    /// 點一下顏色鈕（Pencil Pro 握一下也是走這裡）。這支筆還沒有常用顏色：什麼都不做，回傳 false
    @discardableResult
    func tapInk() -> Bool {
        let n = currentInks.count
        guard n >= 2 else { return false }
        if minimized {
            nextInk()                                  // 筆盒縮在角落，沒有地方排：直接換下一個
        } else if inkTray {
            setInkTray(false)
        } else if n > Self.fewInks {
            setInkTray(true)
        } else {
            nextInk()
        }
        return true
    }
}

// MARK: - 筆盒的顏色鈕

struct InkButton: View {
    @ObservedObject var box: PenBoxModel
    let containerSize: CGSize
    let corner: CGFloat                                  // 停在兩邊的時候，最下面留多少給角落的百分比、位置預覽
    let origin: CGPoint                                  // 筆盒那一層在螢幕上的左上角
    let moving: Bool                                     // 筆盒正被拖著走

    /// 手指還按著。被系統打斷（跳通知、手掌）會自己變回 false，不會一直停在「按著」
    @GestureState private var touching = false
    @State private var down = false                      // 這一下已經開始了
    @State private var hold: Task<Void, Never>?          // 按住多久才整排拿出來
    @State private var sliding = false                   // 整排拿出來了、手指還沒放開
    @State private var over: Int?                        // 手指滑到第幾個
    @State private var wasOut = false                    // 按下去之前就已經在外面
    @State private var pulledAt: TimeInterval = 0        // 用拉的拿出來的時間（按住拿出來的是 0）
    @State private var picking = false                   // 挑常用顏色的視窗
    @State private var spot: CGRect = .zero              // 這顆鈕在哪裡（筆盒的座標）

    static let side: CGFloat = 40
    static let cell: CGFloat = 38                        // 整排裡的一格
    static let pad: CGFloat = 7
    static let tail: CGFloat = 30                        // 後面的 ＋、箭頭各佔多長
    static let across: CGFloat = cell + pad * 2          // 整排多寬
    static let between: CGFloat = 8                      // 跟筆盒隔多遠

    /// 自動測試用：這顆鈕、整排顏色在螢幕的哪裡
    static var onScreen: CGRect = .zero
    static var trayOnScreen: CGRect = .zero

    var body: some View {
        let preset = box.currentPreset
        let list = box.currentInks
        let out = box.showsInkTray
        face(preset, list, out)
            .contentShape(Rectangle())
            .gesture(press)
            .allowsHitTesting(preset != nil)
            .opacity(preset == nil ? 0.4 : 1)
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(label(preset, list, out))
            .accessibilityAction { if !box.tapInk() { picking = true } }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("penbox")) } action: { spot = $0 }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { Self.onScreen = $0 }
            .overlay(alignment: .topLeading) {
                ZStack(alignment: .topLeading) {
                    if out, spot.width > 0, let p = preset {
                        let r = tray(list.count)
                        colors(list, PenInk(p), r)
                            .offset(x: r.minX - spot.minX, y: r.minY - spot.minY)
                            // 從這顆鈕長出來、縮回去：縮放的中心是鈕的正中間（還沒往外移之前的座標）
                            .transition(.scale(scale: 0.12, anchor: UnitPoint(x: Self.side / 2 / r.width, y: Self.side / 2 / r.height)).combined(with: .opacity))
                    }
                }
                .animation(PenBoxView.trayMotion, value: out)
                .animation(PenBoxView.trayMotion, value: list)
            }
            .popover(isPresented: $picking) {
                if let id = preset?.id { PenColorsView(box: box, id: id) }
            }
            .onChange(of: touching) { _, on in
                if !on, down { letGo() }                 // 沒有正常放開（被系統打斷）
            }
            .onChange(of: cover(out, list.count), initial: true) { _, c in box.inkCover = c }
    }

    private func label(_ preset: PenPreset?, _ list: [PenInk], _ out: Bool) -> String {
        guard let p = preset else { return "顏色" }
        let now = "顏色：" + PenInk(p).name
        if list.count < 2 { return now + "，挑常用顏色" }
        return now + (out ? "，收回去" : (list.count > PenBoxModel.fewInks ? "，整排拿出來" : "，換下一個"))
    }

    // MARK: 樣子

    /// 上面一顆大的是現在的顏色；下面小的是其他常用顏色，最前面那顆是點下去會換到的
    private func face(_ preset: PenPreset?, _ list: [PenInk], _ out: Bool) -> some View {
        VStack(spacing: 3) {
            if let p = preset {
                // 滑著選的時候手指會蓋住顏色：這裡先換給他看
                InkDot(over.flatMap { list.indices.contains($0) ? list[$0] : nil } ?? PenInk(p)).frame(width: 19, height: 19)
            } else {
                Circle().fill(Color.gray.opacity(0.4)).frame(width: 19, height: 19)
            }
            Group {
                if out {
                    Image(systemName: backSymbol).font(.system(size: 10, weight: .bold))
                } else if let p = preset, list.count >= 2 {
                    HStack(spacing: 2) {
                        ForEach(following(list, PenInk(p)), id: \.self) { InkDot($0, line: 0.5).frame(width: 6, height: 6) }
                    }
                } else {
                    Image(systemName: "plus").font(.system(size: 8, weight: .bold)).foregroundStyle(.secondary)
                }
            }
            .frame(height: 8)
        }
        .foregroundStyle(.primary)
        .frame(width: Self.side, height: Self.side)
        .background(RoundedRectangle(cornerRadius: 8).fill(out ? Color.accentColor.opacity(0.28) : Color.clear))
        .background(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.5), lineWidth: 1))
        .scaleEffect(touching && !sliding ? 0.93 : 1)
    }

    /// 現在這個後面接著的（最多畫四個）
    private func following(_ list: [PenInk], _ now: PenInk) -> [PenInk] {
        let k = list.firstIndex { $0.same(now) }
        let rest = k.map { i in (1 ..< list.count).map { list[(i + $0) % list.count] } } ?? list
        return Array(rest.prefix(4))
    }

    /// 往筆盒的方向
    private var backSymbol: String {
        switch box.dock {
        case .trailing: return "chevron.right"
        case .leading: return "chevron.left"
        case .top: return "chevron.up"
        case .bottom: return "chevron.down"
        }
    }

    // MARK: 按、按住、滑

    private var press: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named("penbox"))
            .updating($touching) { _, state, _ in state = true }
            .onChanged { value in
                if !down { begin() }
                if !sliding, pulls(value.translation) {                   // 往畫面裡面拉：不用等，直接拿出來
                    pullOut()
                    pulledAt = CACurrentMediaTime()
                }
                if sliding { over = index(at: value.location) }
            }
            .onEnded { value in
                hold?.cancel()
                let slid = sliding
                // 快快拉一下就放開：只是要拿出來，不是要選手指剛好停著的那個
                let picked = pulledAt > 0 && CACurrentMediaTime() - pulledAt < 0.25 ? nil : over
                letGo()
                if slid {
                    let list = box.currentInks
                    guard let k = picked, list.indices.contains(k) else { return }      // 沒有選：留在外面，之後慢慢點
                    box.useInk(list[k])
                    if !wasOut { box.setInkTray(false) }
                } else if hypot(value.translation.width, value.translation.height) < 16 {
                    if !box.tapInk() { picking = true }                   // 還沒有常用顏色：先挑幾個
                }
            }
    }

    private func begin() {
        down = true
        wasOut = box.showsInkTray
        guard box.currentInks.count >= 2 else { return }
        hold = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(260))
            if !Task.isCancelled { pullOut() }
        }
    }

    private func pullOut() {
        hold?.cancel()
        hold = nil
        guard down, !sliding, box.currentInks.count >= 2 else { return }
        sliding = true
        box.setInkTray(true)
    }

    private func letGo() {
        hold?.cancel()
        hold = nil
        down = false
        sliding = false
        over = nil
        pulledAt = 0
    }

    private func pulls(_ t: CGSize) -> Bool {
        switch box.dock {
        case .trailing: return t.width < -12 && -t.width > abs(t.height)
        case .leading: return t.width > 12 && t.width > abs(t.height)
        case .top: return t.height > 12 && t.height > abs(t.width)
        case .bottom: return t.height < -12 && -t.height > abs(t.width)
        }
    }

    // MARK: 整排顏色

    /// 整排佔哪裡（筆盒的座標）：在筆盒靠畫面裡面那一邊，中間對著這顆鈕，太靠邊就往裡面移；放不下就短一點、裡面用滑的
    private func tray(_ count: Int) -> CGRect {
        let vertical = box.dock.isVertical
        let last = vertical ? containerSize.height - corner : containerSize.width - 8      // 最遠排到哪裡（v12.17.87：不擋到角落的百分比）
        let length = max(min(Self.full(count), last - 8), 120)
        let middle = vertical ? spot.midY : spot.midX
        let start = max(min(middle - length / 2, last - length), 8)
        let off = 6 + Self.between                       // 6：筆盒自己的留白
        switch box.dock {
        case .trailing: return CGRect(x: spot.minX - off - Self.across, y: start, width: Self.across, height: length)
        case .leading: return CGRect(x: spot.maxX + off, y: start, width: Self.across, height: length)
        case .top: return CGRect(x: start, y: spot.maxY + off, width: length, height: Self.across)
        case .bottom: return CGRect(x: start, y: spot.minY - off - Self.across, width: length, height: Self.across)
        }
    }

    private func cover(_ out: Bool, _ count: Int) -> PenCover {
        guard out, !moving, spot.width > 0 else { return PenCover(dock: box.dock) }
        return PenCover(dock: box.dock, rect: tray(count).offsetBy(dx: origin.x, dy: origin.y))
    }

    private static func full(_ count: Int) -> CGFloat { pad * 2 + CGFloat(count) * cell + tail * 2 }

    /// 手指在第幾個顏色上面。離筆盒遠的那一邊可以多滑出去一點；靠筆盒這一邊要真的滑進去才算
    private func index(at p: CGPoint) -> Int? {
        let count = box.currentInks.count
        let r = tray(count)
        let vertical = box.dock.isVertical
        let length = vertical ? r.height : r.width
        let far: CGFloat = 24
        var area = r
        switch box.dock {
        case .trailing: area.origin.x -= far; area.size.width += far
        case .leading: area.size.width += far
        case .top: area.size.height += far
        case .bottom: area.origin.y -= far; area.size.height += far
        }
        guard length >= Self.full(count) - 1,            // 要用滑的才放得下：不知道捲到哪裡，放開後再點
              area.contains(p) else { return nil }
        let k = Int(((vertical ? p.y - r.minY : p.x - r.minX) - Self.pad) / Self.cell)
        return (0 ..< count).contains(k) ? k : nil
    }

    private func colors(_ list: [PenInk], _ now: PenInk, _ r: CGRect) -> some View {
        let vertical = box.dock.isVertical
        let layout = vertical ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
        let fits = (vertical ? r.height : r.width) >= Self.full(list.count) - 1
        let row = layout {
            ForEach(Array(list.enumerated()), id: \.element) { item in
                swatch(item.element, on: sliding && over != nil ? item.offset == over : item.element.same(now), lifted: sliding && item.offset == over)
            }
        }
        return layout {
            if fits {
                row
            } else {
                ScrollView(vertical ? .vertical : .horizontal, showsIndicators: false) { row }
            }
            end("plus", "加顏色、換順序") { picking = true }
            end(backSymbol, "收回去") { box.setInkTray(false) }
        }
        .padding(Self.pad)
        .frame(width: r.width, height: r.height)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(.regularMaterial))      // 影子跟著筆盒的，不用再加
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { Self.trayOnScreen = $0 }
    }

    private func swatch(_ ink: PenInk, on: Bool, lifted: Bool) -> some View {
        Button {
            box.useInk(ink)
        } label: {
            InkDot(ink)
                .frame(width: 25, height: 25)
                .padding(4)
                .overlay(Circle().stroke(Color.accentColor, lineWidth: 2.5).opacity(on ? 1 : 0))
                .scaleEffect(lifted ? 1.12 : 1)
                .animation(.easeOut(duration: 0.12), value: lifted)
                .frame(width: Self.cell, height: Self.cell)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(ink.name)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func end(_ symbol: String, _ name: String, action: @escaping () -> Void) -> some View {
        let vertical = box.dock.isVertical
        return Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: vertical ? Self.cell : Self.tail, height: vertical ? Self.tail : Self.cell)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
    }

    /// 自動測試用：整排裡第幾個顏色在螢幕的哪裡（count＝＋、count＋1＝箭頭）
    static func center(_ k: Int, of count: Int, vertical: Bool) -> CGPoint {
        let r = trayOnScreen
        let along = k < count ? pad + (CGFloat(k) + 0.5) * cell : pad + CGFloat(count) * cell + (CGFloat(k - count) + 0.5) * tail
        return vertical ? CGPoint(x: r.midX, y: r.minY + along) : CGPoint(x: r.minX + along, y: r.midY)
    }
}

// MARK: - 挑常用顏色

/// 常用顏色那一排（筆的設定、挑顏色的視窗都有）：點一下換成它；長按往前移、往後移、拿掉
struct InkFavorites: View {
    @ObservedObject var box: PenBoxModel
    let id: UUID

    var body: some View {
        let list = box.inkList(id)
        let now = box.presets.first { $0.id == id }.map { PenInk($0) }
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("常用顏色")
                    .font(.callout)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(Array(list.enumerated()), id: \.element) { item in
                            chip(item.element, item.offset, list, on: now.map { item.element.same($0) } ?? false)
                        }
                        if let c = now, !list.contains(where: { $0.same(c) }), list.count < PenBoxModel.mostInks {
                            Button {
                                box.setInks(id, list + [c])
                            } label: {
                                Label("目前", systemImage: "plus")
                                    .font(.caption)
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                    .padding(3)
                }
            }
            Text(note(list.count))
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func note(_ n: Int) -> String {
        if n < 2 { return "放兩個以上，筆盒的顏色鈕就能換顏色。" }
        let how = n > PenBoxModel.fewInks ? "點一下顏色鈕，整排拿出來留在筆盒旁邊；再點一下收回去。"
            : "點一下顏色鈕換下一個；按住整排拿出來，滑到要的顏色放開。"
        return how + "長按這裡的顏色可以移動、拿掉。每一本筆記本都一樣。"
    }

    private func use(_ ink: PenInk) {
        guard let p = box.presets.first(where: { $0.id == id }) else { return }
        box.update(ink.on(p))
    }

    private func move(_ ink: PenInk, by step: Int) {
        var l = box.inkList(id)
        guard let i = l.firstIndex(where: { $0.same(ink) }), l.indices.contains(i + step) else { return }
        l.swapAt(i, i + step)
        box.setInks(id, l)
    }

    private func chip(_ ink: PenInk, _ i: Int, _ list: [PenInk], on: Bool) -> some View {
        InkDot(ink)
            .frame(width: 24, height: 24)
            .padding(3)
            .overlay(Circle().stroke(Color.accentColor, lineWidth: 2).opacity(on ? 1 : 0))
            .contentShape(Circle())
            .onTapGesture { use(ink) }
            .contextMenu {
                if i > 0 {
                    Button { move(ink, by: -1) } label: { Label("往前移", systemImage: "arrow.left") }
                }
                if i < list.count - 1 {
                    Button { move(ink, by: 1) } label: { Label("往後移", systemImage: "arrow.right") }
                }
                Button(role: .destructive) {
                    box.setInks(id, list.filter { !$0.same(ink) })
                } label: {
                    Label("拿掉", systemImage: "trash")
                }
            }
            .accessibilityLabel(ink.name)
    }
}

/// 挑這支筆的常用顏色：點一下加進來（照點的順序排），再點一次拿掉
struct PenColorsView: View {
    @ObservedObject var box: PenBoxModel
    let id: UUID
    @State private var custom = Color(red: 0.45, green: 0.72, blue: 1)
    @State private var extra: [PenInk] = []              // 內建以外的：其他筆用的顏色、自己調的
    @State private var height: CGFloat = 430

    private static let base: [PenInk] = [PenInk(PenPreset.black, dark: PenPreset.white), PenInk(PenPreset.blue3F53D9, dark: PenPreset.white)]
        + PenSettingsView.swatches.map { PenInk($0) }

    var body: some View {
        ScrollView(.vertical) {
            content
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(width: 320)
        .frame(idealHeight: height, maxHeight: height)
        .onPreferenceChange(SettingsHeightKey.self) { h in
            if h > 0 { height = h }
        }
        .onAppear {
            // 第一次來：現在這個顏色先放進去當第一個
            if box.inkList(id).isEmpty, let p = box.presets.first(where: { $0.id == id }) { box.setInks(id, [PenInk(p)]) }
            for ink in box.inkList(id) + box.presets.map({ PenInk($0) }) { note(ink) }
        }
    }

    /// 內建沒有的顏色也排進格子裡，才點得掉
    private func note(_ ink: PenInk) {
        if !Self.base.contains(where: { $0.same(ink) }), !extra.contains(where: { $0.same(ink) }) { extra.append(ink) }
    }

    private var content: some View {
        let list = box.inkList(id)
        return VStack(alignment: .leading, spacing: 14) {
            Text("這支筆的顏色")
                .font(.headline)
                .frame(maxWidth: .infinity)
            InkFavorites(box: box, id: id)
            Divider()
            Text(list.count < PenBoxModel.mostInks ? "點一下加進來，再點一次拿掉" : "最多 \(PenBoxModel.mostInks) 個，再點一次可以拿掉")
                .font(.caption)
                .foregroundStyle(.secondary)
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(34), spacing: 12), count: 6), spacing: 12) {
                ForEach(Self.base + extra, id: \.self) { ink in
                    cell(ink, list)
                }
            }
            .frame(maxWidth: .infinity)
            Text("半黑半白的是「萬用」：白紙、課本上是黑的，深色紙上是白的。")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                ColorPicker("自訂顏色", selection: $custom, supportsOpacity: false)
                Button("加進來") { addCustom() }
                    .buttonStyle(.bordered)
                    .disabled(list.count >= PenBoxModel.mostInks)
            }
        }
        .padding(16)
        .frame(width: 320)
        .background(GeometryReader { g in
            Color.clear.preference(key: SettingsHeightKey.self, value: g.size.height)
        })
    }

    private func cell(_ ink: PenInk, _ list: [PenInk]) -> some View {
        let k = list.firstIndex { $0.same(ink) }
        let full = k == nil && list.count >= PenBoxModel.mostInks
        return Button {
            toggle(ink)
        } label: {
            InkDot(ink)
                .frame(width: 30, height: 30)
                .overlay(Circle().stroke(Color.accentColor, lineWidth: 3).opacity(k == nil ? 0 : 1))
                .overlay(alignment: .topTrailing) {
                    if let k {
                        Text("\(k + 1)")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(minWidth: 16, minHeight: 16)
                            .background(Circle().fill(Color.accentColor))
                            .offset(x: 6, y: -6)
                    }
                }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .opacity(full ? 0.35 : 1)
        .disabled(full)
        .accessibilityLabel(ink.name)
        .accessibilityAddTraits(k == nil ? [] : .isSelected)
    }

    private func toggle(_ ink: PenInk) {
        var l = box.inkList(id)
        if let k = l.firstIndex(where: { $0.same(ink) }) {
            l.remove(at: k)
        } else if l.count < PenBoxModel.mostInks {
            l.append(ink)
        }
        box.setInks(id, l)
    }

    private func addCustom() {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0
        UIColor(custom).getRed(&r, green: &g, blue: &b, alpha: nil)
        // 廣色域挑到的顏色會超出 0～1
        let ink = PenInk([r, g, b].map { Double(min(max($0, 0), 1)) })
        note(ink)
        if !box.inkList(id).contains(where: { $0.same(ink) }) { toggle(ink) }
    }
}
