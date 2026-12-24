import SwiftUI
import UniformTypeIdentifiers

// HomeDrag.swift（v12.17.74 重寫，使用者：主畫面拖資料夾、筆記本不順，要放進另一個資料夾會一直閃）
// 首頁長按拖曳，參考 iPad 主畫面：
// ・手指停一下，其他項目才讓開（以前一碰到就換位置：要進資料夾一定先經過邊緣，資料夾每次都從手指底下跑掉）
// ・資料夾中間一大塊＝放進去，馬上亮起來；亮著的時候手指小小晃動不會跑掉；再停久一點資料夾自己打開
// ・資料夾左右兩條細邊停久一點＝換位置
// ・狀態放在這裡，不放 LibraryModel：變了只有那一格重畫，不會整個首頁、側邊欄跟著重畫

@MainActor
final class HomeDrag: ObservableObject {
    static let shared = HomeDrag()

    /// 手指底下是哪一格、打算做什麼
    private struct Spot: Equatable {
        let target: UUID
        let into: Bool
    }

    /// 真的拖起來了（長按只是要看選單的時候還是 nil）
    @Published private(set) var active: UUID?
    /// 亮著的資料夾：放開就放進去
    @Published private(set) var hover: UUID?
    /// 長按拿起來的項目
    private(set) var id: UUID?

    private var spot: Spot?
    private var token = 0
    private var seen = Date.distantPast

    func lift(_ new: UUID) {
        end()
        id = new
    }

    /// 還在拖（進到任何一格都會叫）
    func alive() {
        seen = Date()
        if active != id { active = id }
        watch()
    }

    /// 手指停在「放到最後」「回到上一層」上面
    var onBar = false { didSet { seen = Date() } }
    private var watching = false
    static let quiet = 6.0

    /// 保險（使用者：沒在拖，「放到最後」還留在畫面上）：6 秒沒動靜就把那兩塊收掉，再有動靜會回來；一分鐘還沒有就當作結束了
    private func watch() {
        guard !watching else { return }
        watching = true
        Task { @MainActor [weak self] in
            while let self = self, self.id != nil {
                try? await Task.sleep(for: .seconds(0.5))
                guard !self.onBar else { continue }
                let idle = Date().timeIntervalSince(self.seen)
                if idle > 60 { self.end() }
                if idle > Self.quiet, self.active != nil {
                    self.rest()
                    withAnimation(.easeOut(duration: 0.18)) { self.active = nil }
                }
            }
            self?.watching = false
        }
    }

    /// 手指在這一格。into：放進資料夾；wait：停多久才做 act
    func over(_ target: UUID, into: Bool, wait: Double, act: @escaping @MainActor () -> Void) {
        let new = Spot(target: target, into: into)
        guard spot != new else { return }
        spot = new
        token += 1
        if hover != nil, !(into && hover == target) { hover = nil }
        let mine = token
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard let self = self, self.token == mine, self.id != nil else { return }
            if into { self.hover = target }
            act()
        }
    }

    /// 資料夾亮著、停久一點：打開
    func later(_ seconds: Double, _ target: UUID, _ act: @escaping @MainActor () -> Void) {
        let mine = token
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard let self = self, self.token == mine, self.hover == target else { return }
            self.hover = nil
            act()
        }
    }

    /// 手指離開這一格（換到下一格時，新的那一格可能先通知）
    func leave(_ target: UUID) {
        guard spot?.target == target else { return }
        rest()
    }

    func rest() {
        spot = nil
        token += 1
        if hover != nil { hover = nil }
    }

    func end() {
        rest()
        id = nil
        onBar = false
        if active != nil { withAnimation(.easeOut(duration: 0.18)) { active = nil } }
    }

    /// 系統把拖的東西收掉了：放在不能放的地方、只是長按看選單，都不會有「放下」，在這裡收尾
    func released() {
        let was = id
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(0.7))
            guard let self = self, let was = was, self.id == was, Date().timeIntervalSince(self.seen) > 0.6 else { return }
            self.end()
        }
    }
}

/// 拖的東西。拖曳結束時系統會放掉它，用這個知道「結束了」
final class HomeDragItem: NSItemProvider, @unchecked Sendable {
    deinit { Task { @MainActor in HomeDrag.shared.released() } }
}

/// 一格在拖曳時的樣子：正在拖的變淡、可以放進去的資料夾亮起來
struct DragLook: ViewModifier {
    let id: UUID
    @ObservedObject private var drag = HomeDrag.shared

    func body(content: Content) -> some View {
        let lit = drag.hover == id
        content
            .overlay(
                RoundedRectangle(cornerRadius: 16)
                    .stroke(Color.accentColor, lineWidth: 4)
                    .background(RoundedRectangle(cornerRadius: 16).fill(Color.accentColor.opacity(0.12)))
                    .padding(-8)
                    .opacity(lit ? 1 : 0)
                    .allowsHitTesting(false)
            )
            .scaleEffect(lit ? 1.06 : 1)
            .opacity(drag.active == id ? 0.35 : 1)
            .animation(.easeOut(duration: 0.16), value: lit)
            .animation(.easeOut(duration: 0.16), value: drag.active == id)
    }
}

/// 放在一格上
struct ReorderDropDelegate: DropDelegate {
    let target: UUID
    let folderID: UUID?
    let library: LibraryModel
    let isFolder: Bool
    let size: CGSize                      // 這一格的大小（判斷手指在資料夾中間還是邊緣）

    private var drag: HomeDrag { HomeDrag.shared }

    /// 放進資料夾的範圍：左右各留一條細邊給換位置；已經亮起來的整格都算（手指晃一下不會跳來跳去）
    private func inside(_ p: CGPoint) -> Bool {
        if drag.hover == target { return true }
        let w = max(size.width, 1)
        return p.x > w * 0.14 && p.x < w * 0.86
    }

    func handle(_ p: CGPoint) {
        guard let d = drag.id else { return }
        drag.alive()
        guard d != target else {
            drag.rest()
            return
        }
        if isFolder, library.canDrop(d, into: target), inside(p) {
            drag.over(target, into: true, wait: 0.12) {
                drag.later(1.3, target) { library.springRequest = LibraryModel.SpringRequest(openFolder: target) }
            }
        } else {
            drag.over(target, into: false, wait: isFolder ? 0.45 : 0.16) { place(d) }
        }
    }

    private func place(_ d: UUID) {
        library.bringHere(d, folder: folderID)          // 從別層彈開進來的：先搬進這一層
        library.reorder(d, to: target, in: folderID)
    }

    func dropEntered(info: DropInfo) { handle(info.location) }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        handle(info.location)
        return DropProposal(operation: .move)
    }

    func dropExited(info: DropInfo) { dropLeft() }
    func dropLeft() { drag.leave(target) }

    func performDrop(info: DropInfo) -> Bool {
        drop(info.location)
        return true
    }

    func drop(_ p: CGPoint) {
        defer { library.clearDrag() }
        guard let d = drag.id else { return }
        if d == target {
            library.bringHere(d, folder: folderID)
        } else if isFolder, library.canDrop(d, into: target), inside(p), let ref = library.ref(for: d) {
            withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) { library.moveItems([ref], to: target) }
        } else {
            place(d)                                    // 還沒停夠久就放開：直接放到這個位置
        }
    }
}

/// 拖曳中、在資料夾裡面時，上方出現「回到上一層」：停 1 秒回到上一層（像 Finder 拖到返回鈕），
/// 直接放開＝搬到上一層
struct UpDropBar: View {
    @EnvironmentObject private var library: LibraryModel
    @ObservedObject private var drag = HomeDrag.shared
    let folderID: UUID?
    @State private var targeted = false

    var body: some View {
        if drag.active != nil {
            let parent = folderID.flatMap { library.folder($0)?.parentID }
            let parentName = parent.flatMap { library.folder($0)?.name } ?? "文件"
            HStack(spacing: 8) {
                Image(systemName: "arrow.up.backward.circle.fill")
                Text("回到上一層「\(parentName)」：停 1 秒打開，放開＝搬過去")
                    .font(.callout)
                    .lineLimit(1)
            }
            .foregroundStyle(targeted ? Color.white : Color.accentColor)
            .padding(.horizontal, 22)
            .frame(height: 50)
            .background(Capsule().fill(targeted ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.regularMaterial)))
            .overlay(Capsule().strokeBorder(Color.accentColor.opacity(0.35)))
            .contentShape(Capsule())
            .padding(.top, 4)
            .transition(.opacity.combined(with: .move(edge: .top)))
            .onDrop(of: [UTType.text], isTargeted: $targeted) { _ in
                if let id = drag.id, let ref = library.ref(for: id), parent.map({ library.canDrop(id, into: $0) }) ?? true {
                    withAnimation(.easeInOut(duration: 0.2)) { library.moveItems([ref], to: parent) }
                }
                library.clearDrag()
                return true
            }
            .onChange(of: targeted) { _, on in
                drag.onBar = on
                guard on else { return }
                drag.rest()
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(1))
                    if targeted { library.springRequest = LibraryModel.SpringRequest(openFolder: nil) }
                }
            }
        }
    }
}

/// 拖曳中，最下面的「放到最後」
struct EndDropZone: View {
    @EnvironmentObject private var library: LibraryModel
    @ObservedObject private var drag = HomeDrag.shared
    let folderID: UUID?
    @State private var targeted = false

    var body: some View {
        if drag.active != nil {
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
                .foregroundStyle(targeted ? Color.accentColor : Color.secondary.opacity(0.5))
                .background(RoundedRectangle(cornerRadius: 14).fill(targeted ? Color.accentColor.opacity(0.1) : Color.clear))
                .frame(height: 90)
                .overlay(
                    Label("放到最後", systemImage: "arrow.down.to.line")
                        .foregroundStyle(targeted ? Color.accentColor : Color.secondary)
                )
                .contentShape(Rectangle())
                .padding(.horizontal, 32)
                .padding(.bottom, 16)
                .onDrop(of: [UTType.text], isTargeted: $targeted) { _ in
                    if let id = drag.id {
                        library.bringHere(id, folder: folderID)
                        withAnimation(.easeInOut(duration: 0.2)) { library.moveToEnd(id, in: folderID) }
                    }
                    library.clearDrag()
                    return true
                }
                .onChange(of: targeted) { _, on in drag.onBar = on }
        }
    }
}
