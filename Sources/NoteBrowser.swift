import SwiftUI
import UIKit

// NoteBrowser.swift：選筆記本、白板的畫面（v12.17.84）
// （筆記 App 的一部分；版本號與檔案清單在 ContentView.swift 開頭）
//
// 使用者：匯入筆記本那些要處理檔案的畫面感覺都純文字，參考 Mac、iPad 的「檔案」，至少要可以選風格。
// 照 Finder 的四種看法：圖示、列表、分欄、圖庫；左邊一欄是最近、釘選、所有文件、各個資料夾。看法、大小、排序都記住，全部的選檔畫面共用。
// 用在：白板「匯入現有的」（可以一次選好幾本）、白板裡的檔案、移出／複製頁面、跳轉捷徑。

enum BrowserStyle: String, CaseIterable, Identifiable {
    case icons, list, columns, gallery
    var id: String { rawValue }
    var name: String {
        switch self {
        case .icons: return "圖示"
        case .list: return "列表"
        case .columns: return "分欄"
        case .gallery: return "圖庫"
        }
    }
    var symbol: String {
        switch self {
        case .icons: return "square.grid.2x2"
        case .list: return "list.bullet"
        case .columns: return "rectangle.split.3x1"
        case .gallery: return "squares.below.rectangle"
        }
    }
}

enum BrowserSort: String, CaseIterable, Identifiable {
    case home, name, modified
    var id: String { rawValue }
    var name: String {
        switch self {
        case .home: return "跟首頁一樣"
        case .name: return "名稱"
        case .modified: return "最近改過的在前面"
        }
    }
}

enum BrowserSize: String, CaseIterable, Identifiable {
    case small, medium, large
    var id: String { rawValue }
    var name: String { self == .small ? "小" : self == .medium ? "中" : "大" }
    var cell: CGFloat { self == .small ? 92 : self == .medium ? 124 : 172 }
}

/// 現在看哪裡
enum BrowserPlace: Hashable {
    case folder(UUID?)
    case recent, pinned, boards
}

/// 選看法的四顆按鈕（Finder 右上角那一組）
struct BrowserStylePicker: View {
    @Binding var style: BrowserStyle
    var styles: [BrowserStyle] = BrowserStyle.allCases
    @Namespace private var space

    var body: some View {
        HStack(spacing: 2) {
            ForEach(styles) { s in
                Button {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) { style = s }
                } label: {
                    Image(systemName: s.symbol)
                        .font(.system(size: 15, weight: .medium))
                        .frame(width: 40, height: 30)
                        .foregroundStyle(style == s ? Color.accentColor : Color.secondary)
                        .background {
                            if style == s {
                                RoundedRectangle(cornerRadius: 8).fill(Color(.systemBackground))
                                    .shadow(color: .black.opacity(0.14), radius: 2, y: 1)
                                    .matchedGeometryEffect(id: "on", in: space)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(s.name)
            }
        }
        .padding(3)
        .background(RoundedRectangle(cornerRadius: 11).fill(Color(.tertiarySystemFill)))
    }
}

struct NoteBrowser: View {
    @ObservedObject var library: LibraryModel
    /// 哪些可以選
    let allow: (NotebookMeta) -> Bool
    /// 只列這幾本，沒有資料夾（白板裡的檔案）
    var fixed: [NotebookMeta]? = nil
    /// 可以選好幾本：點一下打勾；不是的話點一下就是選它
    var multi = false
    @Binding var picked: [UUID]
    var search = ""
    var empty = "這裡沒有筆記本"
    /// 左邊那一欄多放的（例如「隨手記」）
    var shortcuts: [NotebookMeta] = []
    /// 「新筆記本」那一格：放在哪個資料夾
    var create: ((UUID?) -> Void)? = nil
    var menu: ((NotebookMeta) -> AnyView)? = nil
    let choose: (NotebookMeta) -> Void

    @AppStorage("browserStyle") private var style = BrowserStyle.icons
    @AppStorage("browserSort") private var sort = BrowserSort.home
    @AppStorage("browserSize") private var size = BrowserSize.medium
    @State private var place = BrowserPlace.folder(nil)
    @State private var focus: UUID?                      // 分欄、圖庫：現在看的那一本
    @State private var width: CGFloat = 700

    // MARK: 這一次要列的東西

    private struct Shelf {
        var all: [NotebookMeta] = []
        var inFolder: [UUID?: [NotebookMeta]] = [:]
        var count: [UUID?: Int] = [:]                    // 連子資料夾一起算
    }

    private func shelf() -> Shelf {
        var s = Shelf()
        let lib = library.library
        for m in fixed ?? lib.notebooks where m.deletedAt == nil && m.draftOf == nil && allow(m) {
            if fixed == nil, BackupReader.gone(m.folderID, in: lib) { continue }
            s.all.append(m)
            guard fixed == nil, m.boardID == nil else { continue }
            s.inFolder[m.folderID, default: []].append(m)
            var at = m.folderID, steps = 0
            while let id = at, steps < 50 {
                s.count[id, default: 0] += 1
                at = library.folder(id)?.parentID
                steps += 1
            }
            s.count[nil, default: 0] += 1
        }
        return s
    }

    private func sorted(_ list: [NotebookMeta], recent: Bool = false) -> [NotebookMeta] {
        if recent || sort == .modified { return list.sorted { $0.modified > $1.modified } }
        return list.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    private func books(_ p: BrowserPlace, _ s: Shelf) -> [NotebookMeta] {
        let key = search.trimmingCharacters(in: .whitespaces)
        if !key.isEmpty { return sorted(s.all.filter { $0.title.localizedCaseInsensitiveContains(key) }) }
        if fixed != nil { return sorted(s.all) }
        switch p {
        case .recent: return Array(sorted(s.all, recent: true).prefix(30))
        case .pinned: return sorted(s.all.filter { $0.pinned != nil })
        case .boards: return sorted(s.all.filter { $0.boardID != nil })
        case .folder(let id):
            let here = s.inFolder[id] ?? []
            guard sort == .home else { return sorted(here) }
            var byID: [UUID: NotebookMeta] = [:]
            for m in here { byID[m.id] = m }
            return library.items(in: id).compactMap { if case .notebook(let n) = $0 { return byID[n] } else { return nil } }
        }
    }

    private func folders(_ p: BrowserPlace) -> [NoteFolder] {
        guard fixed == nil, search.trimmingCharacters(in: .whitespaces).isEmpty, case .folder(let id) = p else { return [] }
        let list = library.items(in: id).compactMap { ref -> NoteFolder? in
            if case .folder(let f) = ref { return library.folder(f) } else { return nil }
        }
        return sort == .name ? list.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending } : list
    }

    /// 從最外面到這個資料夾
    private func trail(_ id: UUID?) -> [NoteFolder] {
        var out: [NoteFolder] = [], at = id
        while let now = at, let f = library.folder(now), out.count < 50 {
            out.insert(f, at: 0)
            at = f.parentID
        }
        return out
    }

    private var searching: Bool { !search.trimmingCharacters(in: .whitespaces).isEmpty }
    /// 不在同一個資料夾裡的清單：要寫在哪裡
    private var mixed: Bool { if searching { return true }; if case .folder = place { return false }; return fixed == nil }

    var body: some View {
        let s = shelf()
        VStack(spacing: 0) {
            bar(s)
            Divider()
            HStack(spacing: 0) {
                if showsSide {
                    side(s)
                    Divider()
                }
                Group {
                    if searching && style == .columns { grid(s) } else {
                        switch style {
                        case .icons: grid(s)
                        case .list: list(s)
                        case .columns: columns(s)
                        case .gallery: gallery(s)
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Color(.systemBackground))
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .onChange(of: search) { _, _ in focus = nil }
    }

    private var showsSide: Bool { fixed == nil && !searching && width >= 620 && style != .columns }

    // MARK: 上面那一條

    private func bar(_ s: Shelf) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                crumbs
                Spacer(minLength: 8)
                Menu {
                    Picker("排序", selection: $sort) {
                        ForEach(BrowserSort.allCases) { Text($0.name).tag($0) }
                    }
                    if style == .icons {
                        Picker("大小", selection: $size) {
                            ForEach(BrowserSize.allCases) { Text($0.name).tag($0) }
                        }
                        .pickerStyle(.segmented)
                    }
                } label: {
                    Image(systemName: "arrow.up.arrow.down")
                        .font(.system(size: 15, weight: .medium))
                        .frame(width: 36, height: 36)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("排序、大小")
                BrowserStylePicker(style: $style)
            }
            if fixed == nil, !searching, !showsSide {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(places(s), id: \.place) { p in
                            chip(p.name, p.symbol, p.tint, on: place == p.place) { go(p.place) }
                        }
                        ForEach(shortcuts) { m in chip(m.title, "bolt.fill", .orange, on: false) { choose(m) } }
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private func chip(_ name: String, _ symbol: String, _ tint: Color, on: Bool, _ tap: @escaping () -> Void) -> some View {
        Button(action: tap) {
            Label { Text(name).lineLimit(1) } icon: { Image(systemName: symbol).foregroundStyle(on ? Color.white : tint) }
                .font(.subheadline.weight(.medium))
                .foregroundStyle(on ? Color.white : Color.primary)
                .padding(.horizontal, 12)
                .frame(height: 32)
                .background(Capsule().fill(on ? Color.accentColor : Color(.tertiarySystemFill)))
        }
        .buttonStyle(.plain)
    }

    /// 走到哪裡：所有文件 › 物理 › 量子
    @ViewBuilder
    private var crumbs: some View {
        if searching {
            Label("搜尋結果", systemImage: "magnifyingglass").font(.headline)
        } else if fixed != nil {
            Text("\(fixed?.count ?? 0) 本").font(.headline).foregroundStyle(.secondary)
        } else if case .folder(let id) = place {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    crumb("所有文件", "tray.full.fill", .accentColor, last: id == nil) { go(.folder(nil)) }
                    let list = trail(id)
                    ForEach(list) { f in
                        Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(.tertiary)
                        crumb(f.name, "folder.fill", folderColor(f.colorIndex), last: f.id == list.last?.id) { go(.folder(f.id)) }
                    }
                }
            }
            .defaultScrollAnchor(.trailing)
            .defaultScrollAnchor(.leading, for: .alignment)          // 放得下就靠左
            .fixedSize(horizontal: false, vertical: true)
        } else {
            let p = places(Shelf(), all: true).first { $0.place == place }
            Label(p?.name ?? "", systemImage: p?.symbol ?? "clock").font(.headline)
        }
    }

    private func crumb(_ name: String, _ symbol: String, _ tint: Color, last: Bool, _ tap: @escaping () -> Void) -> some View {
        Button(action: tap) {
            HStack(spacing: 5) {
                Image(systemName: symbol).foregroundStyle(tint)
                Text(name).foregroundStyle(last ? Color.primary : Color.secondary)
            }
            .font(last ? .headline : .subheadline)
            .lineLimit(1)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func go(_ p: BrowserPlace) {
        withAnimation(.easeOut(duration: 0.18)) {
            place = p
            focus = nil
        }
    }

    // MARK: 左邊那一欄

    private struct Spot { let place: BrowserPlace; let name: String; let symbol: String; let tint: Color; let count: Int }

    private func places(_ s: Shelf, all: Bool = false) -> [Spot] {
        var out = [Spot(place: .folder(nil), name: "所有文件", symbol: "tray.full.fill", tint: .accentColor, count: s.count[nil] ?? 0),
                   Spot(place: .recent, name: "最近改過", symbol: "clock.fill", tint: .indigo, count: 0)]
        let pins = s.all.filter { $0.pinned != nil }.count, inBoards = s.all.filter { $0.boardID != nil }.count
        if pins > 0 || all { out.append(Spot(place: .pinned, name: "釘選", symbol: "pin.fill", tint: .orange, count: pins)) }
        if inBoards > 0 || all { out.append(Spot(place: .boards, name: "放在白板裡的", symbol: "rectangle.on.rectangle.angled", tint: .teal, count: inBoards)) }
        return out
    }

    private func side(_ s: Shelf) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(places(s), id: \.place) { p in
                    sideRow(p.name, p.symbol, p.tint, p.count, on: place == p.place) { go(p.place) }
                }
                ForEach(shortcuts) { m in sideRow(m.title, "bolt.fill", .orange, 0, on: false) { choose(m) } }
                let top = folders(.folder(nil))
                if !top.isEmpty {
                    Text("資料夾").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                        .padding(.horizontal, 10).padding(.top, 14).padding(.bottom, 4)
                    ForEach(top) { f in
                        sideRow(f.name, "folder.fill", folderColor(f.colorIndex), s.count[f.id] ?? 0, on: inside(f.id)) { go(.folder(f.id)) }
                    }
                }
            }
            .padding(10)
        }
        .frame(width: 196)
        .background(Color(.secondarySystemBackground).ignoresSafeArea(edges: .bottom))
    }

    private func inside(_ id: UUID) -> Bool {
        if case .folder(let now) = place { return trail(now).first?.id == id }
        return false
    }

    private func sideRow(_ name: String, _ symbol: String, _ tint: Color, _ count: Int, on: Bool, _ tap: @escaping () -> Void) -> some View {
        Button(action: tap) {
            HStack(spacing: 10) {
                Image(systemName: symbol).foregroundStyle(on ? Color.white : tint).frame(width: 22)
                Text(name).lineLimit(1).foregroundStyle(on ? Color.white : Color.primary)
                Spacer(minLength: 4)
                if count > 0 { Text("\(count)").font(.footnote.monospacedDigit()).foregroundStyle(on ? Color.white.opacity(0.85) : Color.secondary) }
            }
            .font(.subheadline)
            .padding(.horizontal, 10)
            .frame(height: 38)
            .background(RoundedRectangle(cornerRadius: 9).fill(on ? Color.accentColor : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: 點了

    private func tap(_ m: NotebookMeta) {
        if multi { toggle(m) } else { choose(m) }
    }

    private func toggle(_ m: NotebookMeta) {
        UISelectionFeedbackGenerator().selectionChanged()
        withAnimation(.spring(response: 0.25, dampingFraction: 0.8)) {
            if let i = picked.firstIndex(of: m.id) { picked.remove(at: i) } else { picked.append(m.id) }
        }
    }

    private func order(_ m: NotebookMeta) -> Int? { multi ? picked.firstIndex(of: m.id).map { $0 + 1 } : nil }

    private func whereIs(_ m: NotebookMeta) -> String {
        if let b = m.boardID, let board = library.notebook(b) { return "白板「\(board.title)」裡" }
        return library.folderPathText(m.folderID)
    }

    @ViewBuilder
    private func withMenu<V: View>(_ m: NotebookMeta, _ v: V) -> some View {
        if let menu { v.contextMenu { menu(m) } } else { v }
    }

    private func nothing(_ books: [NotebookMeta], _ folders: [NoteFolder]) -> some View {
        Group {
            if books.isEmpty && folders.isEmpty {
                ContentUnavailableView(searching ? "找不到「\(search)」" : empty,
                                       systemImage: searching ? "magnifyingglass" : "books.vertical")
                    .frame(maxWidth: .infinity)
                    .padding(.top, 40)
            }
        }
    }

    // MARK: 圖示

    private func grid(_ s: Shelf) -> some View {
        let fs = folders(place), bs = books(place, s)
        let side = size.cell
        return ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: side, maximum: side * 1.35), spacing: 18, alignment: .top)], spacing: 22) {
                ForEach(fs) { f in
                    Button { go(.folder(f.id)) } label: { folderTile(f, s, side) }.buttonStyle(PressDown())
                }
                if let create, !searching, case .folder(let id) = place {
                    Button { create(id) } label: { newTile(side) }.buttonStyle(PressDown())
                }
                ForEach(bs) { m in
                    withMenu(m, Button { tap(m) } label: { bookTile(m, side) }.buttonStyle(PressDown()))
                }
            }
            .padding(20)
            nothing(bs, fs)
        }
        .id(place)
    }

    private func folderTile(_ f: NoteFolder, _ s: Shelf, _ side: CGFloat) -> some View {
        let n = s.count[f.id] ?? 0
        return VStack(spacing: 6) {
            FolderArt(library: library, color: folderColor(f.colorIndex), inside: Array((s.inFolder[f.id] ?? []).prefix(2)))
                .frame(width: side, height: side * 0.8)
                .frame(height: side * 1.2, alignment: .bottom)
            Text(f.name).font(.subheadline.weight(.medium)).lineLimit(2).multilineTextAlignment(.center)
            Text(n > 0 ? "\(n) 本" : create == nil ? "沒有可以選的" : "空的").font(.caption).foregroundStyle(.secondary)
        }
        .opacity(n == 0 && create == nil ? 0.45 : 1)
        .contentShape(Rectangle())
    }

    private func newTile(_ side: CGFloat) -> some View {
        VStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [7, 5]))
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.accentColor.opacity(0.07)))
                .overlay { Image(systemName: "plus").font(.system(size: 26, weight: .medium)).foregroundStyle(Color.accentColor) }
                .frame(width: side * 0.82, height: side * 1.14)
                .frame(height: side * 1.2, alignment: .bottom)
            Text("新筆記本").font(.subheadline.weight(.medium)).foregroundStyle(Color.accentColor)
        }
        .contentShape(Rectangle())
    }

    private func bookTile(_ m: NotebookMeta, _ side: CGFloat) -> some View {
        let n = order(m)
        return VStack(spacing: 6) {
            ShelfCover(library: library, meta: m)
                .overlay { if n != nil { RoundedRectangle(cornerRadius: 7).stroke(Color.accentColor, lineWidth: 4) } }
                .overlay(alignment: .topTrailing) { if multi { PickMark(order: n).offset(x: 8, y: -8) } }
                .frame(width: side, height: side * 1.2, alignment: .bottom)
            Text(m.title)
                .font(.subheadline.weight(.medium))
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .foregroundStyle(n != nil ? Color.white : Color.primary)
                .padding(.horizontal, 6)
                .padding(.vertical, 1)
                .background(RoundedRectangle(cornerRadius: 5).fill(n != nil ? Color.accentColor : Color.clear))
            Text(mixed ? whereIs(m) : shortTime(m.modified))
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .contentShape(Rectangle())
    }

    // MARK: 列表

    private func list(_ s: Shelf) -> some View {
        let fs = folders(place), bs = books(place, s)
        return VStack(spacing: 0) {
            HStack(spacing: 12) {
                head("名稱", .name).frame(maxWidth: .infinity, alignment: .leading)
                if width >= 760 || (fixed != nil && width >= 560) { Text("在哪裡").frame(width: 150, alignment: .leading) }
                head("修改時間", .modified).frame(width: 120, alignment: .leading)
            }
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 20)
            .frame(height: 32)
            Divider()
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(fs) { f in
                        Button { go(.folder(f.id)) } label: {
                            HStack(spacing: 12) {
                                if multi { Color.clear.frame(width: 26, height: 1) }
                                Image(systemName: "folder.fill").font(.system(size: 30)).foregroundStyle(folderColor(f.colorIndex)).frame(width: 44, height: 48)
                                Text(f.name).font(.body.weight(.medium)).lineLimit(1)
                                Spacer(minLength: 8)
                                Text("\(s.count[f.id] ?? 0) 本").font(.subheadline).foregroundStyle(.secondary)
                                Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.tertiary)
                            }
                            .modifier(RowLook(on: false))
                        }
                        .buttonStyle(.plain)
                    }
                    if let create, !searching, case .folder(let id) = place {
                        Button { create(id) } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "plus.rectangle.portrait.fill").font(.system(size: 28)).frame(width: 44, height: 48)
                                Text("新筆記本").font(.body.weight(.medium))
                                Spacer()
                            }
                            .foregroundStyle(Color.accentColor)
                            .modifier(RowLook(on: false))
                        }
                        .buttonStyle(.plain)
                    }
                    ForEach(bs) { m in withMenu(m, Button { tap(m) } label: { bookRow(m) }.buttonStyle(.plain)) }
                }
                nothing(bs, fs)
            }
            .id(place)
        }
    }

    private func head(_ name: String, _ key: BrowserSort) -> some View {
        Button { sort = sort == key ? .home : key } label: {
            HStack(spacing: 4) {
                Text(name)
                if sort == key { Image(systemName: key == .name ? "chevron.up" : "chevron.down").font(.caption2.bold()) }
            }
            .foregroundStyle(sort == key ? Color.accentColor : Color.secondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func bookRow(_ m: NotebookMeta) -> some View {
        let n = order(m)
        return HStack(spacing: 12) {
            if multi { PickMark(order: n) }
            ShelfCover(library: library, meta: m, small: true).frame(width: 44, height: 48)
            VStack(alignment: .leading, spacing: 2) {
                Text(m.title).font(.body.weight(.medium)).lineLimit(2)
                if mixed && width < 760 { Text(whereIs(m)).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if width >= 760 || (fixed != nil && width >= 560) {
                Text(whereIs(m)).font(.subheadline).foregroundStyle(.secondary).lineLimit(1).frame(width: 150, alignment: .leading)
            }
            Text(shortTime(m.modified))
                .font(.subheadline.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1).frame(width: 120, alignment: .leading)
        }
        .modifier(RowLook(on: n != nil))
    }

    // MARK: 分欄

    private func columns(_ s: Shelf) -> some View {
        var chain: [BrowserPlace] = [place]
        var open: [UUID] = []
        if case .folder(let id) = place {
            let t = trail(id)
            open = t.map(\.id)
            chain = [.folder(nil)] + t.map { .folder($0.id) }
        }
        let shown = focus.flatMap { id in s.all.first { $0.id == id } }
        return ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: 0) {
                    ForEach(chain, id: \.self) { p in
                        column(p, s, open: open)
                        Divider()
                    }
                    if let m = shown {
                        BookPreview(library: library, meta: m, place: whereIs(m), cover: 210, on: picked.contains(m.id) && multi, multi: multi) { tap(m) }
                            .frame(width: 280)
                            .id("看")
                    } else {
                        Text("點一本，這裡會出現大的封面").font(.subheadline).foregroundStyle(.tertiary)
                            .frame(width: 280).frame(maxHeight: .infinity)
                    }
                }
            }
            .onChange(of: place) { _, p in withAnimation { proxy.scrollTo(p, anchor: .trailing) } }
            .onChange(of: focus) { _, f in if f != nil { withAnimation { proxy.scrollTo("看", anchor: .trailing) } } }
        }
    }

    private func column(_ p: BrowserPlace, _ s: Shelf, open: [UUID]) -> some View {
        let fs = folders(p), bs = books(p, s)
        return ScrollView {
            LazyVStack(spacing: 1) {
                ForEach(fs) { f in
                    let on = open.contains(f.id)
                    Button { go(.folder(f.id)) } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "folder.fill").foregroundStyle(on ? Color.white : folderColor(f.colorIndex)).frame(width: 26)
                            Text(f.name).lineLimit(1)
                            Spacer(minLength: 4)
                            Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(on ? Color.white.opacity(0.8) : Color.secondary.opacity(0.6))
                        }
                        .modifier(ColumnRow(on: on))
                    }
                    .buttonStyle(.plain)
                }
                ForEach(bs) { m in
                    let on = focus == m.id
                    withMenu(m, Button {
                        if p != place { go(p) }          // 點前面那一欄的：後面開的資料夾收起來
                        withAnimation(.easeOut(duration: 0.15)) { focus = m.id }
                    } label: {
                        HStack(spacing: 8) {
                            ShelfCover(library: library, meta: m, small: true).frame(width: 26, height: 32)
                            Text(m.title).lineLimit(1)
                            Spacer(minLength: 4)
                            if multi, let n = order(m) { PickMark(order: n) }
                        }
                        .modifier(ColumnRow(on: on))
                    }
                    .buttonStyle(.plain))
                }
                if let create, case .folder(let id) = p {
                    Button { create(id) } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "plus").frame(width: 26)
                            Text("新筆記本")
                            Spacer()
                        }
                        .foregroundStyle(Color.accentColor)
                        .modifier(ColumnRow(on: false))
                    }
                    .buttonStyle(.plain)
                }
                if fs.isEmpty && bs.isEmpty { Text("空的").font(.subheadline).foregroundStyle(.tertiary).padding(.top, 24) }
            }
            .padding(8)
        }
        .frame(width: 236)
        .id(p)
    }

    // MARK: 圖庫

    private func gallery(_ s: Shelf) -> some View {
        let fs = folders(place), bs = books(place, s)
        let now = bs.first { $0.id == focus } ?? bs.first
        return VStack(spacing: 0) {
            if let m = now {
                GeometryReader { geo in
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: 0) {
                            ForEach(bs) { b in
                                BookPreview(library: library, meta: b, place: whereIs(b), cover: max(geo.size.height - 150, 120),
                                            on: picked.contains(b.id) && multi, multi: multi) { tap(b) }
                                    .frame(width: geo.size.width, height: geo.size.height)
                            }
                        }
                        .scrollTargetLayout()
                    }
                    .scrollTargetBehavior(.paging)
                    .scrollPosition(id: Binding(get: { m.id }, set: { if let id = $0 { focus = id } }))
                }
            } else {
                nothing(bs, fs).frame(maxHeight: .infinity)
            }
            Divider()
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 12) {
                        ForEach(fs) { f in
                            Button { go(.folder(f.id)) } label: {
                                VStack(spacing: 3) {
                                    FolderArt(library: library, color: folderColor(f.colorIndex), inside: []).frame(width: 66, height: 54)
                                    Text(f.name).font(.caption).lineLimit(1).frame(width: 74)
                                }
                            }
                            .buttonStyle(PressDown())
                        }
                        if let create, !searching, case .folder(let id) = place {
                            Button { create(id) } label: { Image(systemName: "plus").font(.title2).frame(width: 52, height: 70)
                                .background(RoundedRectangle(cornerRadius: 7).strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))) }
                                .accessibilityLabel("新筆記本")
                        }
                        ForEach(bs) { b in
                            Button { withAnimation(.easeOut(duration: 0.2)) { focus = b.id } } label: {
                                ShelfCover(library: library, meta: b, small: true)
                                    .frame(maxWidth: 96, maxHeight: 74)
                                    .padding(4)
                                    .background(RoundedRectangle(cornerRadius: 8).fill(b.id == now?.id ? Color.accentColor : Color.clear))
                                    .overlay(alignment: .topTrailing) { if multi, let n = order(b) { PickMark(order: n) } }
                            }
                            .buttonStyle(.plain)
                            .id(b.id)
                        }
                    }
                    .padding(.horizontal, 16)
                }
                .frame(height: 100)
                .onChange(of: focus) { _, id in if let id { withAnimation { proxy.scrollTo(id, anchor: .center) } } }
            }
            .background(Color(.secondarySystemBackground))
        }
    }
}

// MARK: - 小零件

/// 12/29 06:36；不是今年的加上年
func shortTime(_ d: Date) -> String {
    let c = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: d)
    let day = "\(c.month ?? 1)/\(c.day ?? 1)"
    return c.year == Calendar.current.component(.year, from: Date())
        ? day + String(format: " %02d:%02d", c.hour ?? 0, c.minute ?? 0) : "\(c.year ?? 0)/" + day
}

/// 一條橫的細線（Divider 放在 overlay 裡會照外面那一排的方向變成直的）
struct HairLine: View {
    var body: some View { Rectangle().fill(Color(.separator)).frame(height: 0.5) }
}

/// 按下去縮一點點
struct PressDown: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.95 : 1)
            .opacity(configuration.isPressed ? 0.8 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

private struct RowLook: ViewModifier {
    let on: Bool
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 20)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(on ? Color.accentColor.opacity(0.14) : Color.clear)
            .overlay(alignment: .bottom) { HairLine().padding(.leading, 76) }
            .contentShape(Rectangle())
    }
}

private struct ColumnRow: ViewModifier {
    let on: Bool
    func body(content: Content) -> some View {
        content
            .font(.subheadline)
            .foregroundStyle(on ? Color.white : Color.primary)
            .padding(.horizontal, 8)
            .frame(height: 42)
            .background(RoundedRectangle(cornerRadius: 8).fill(on ? Color.accentColor : Color.clear))
            .contentShape(Rectangle())
    }
}

/// 選到的打勾；寫第幾個選的
struct PickMark: View {
    let order: Int?
    var body: some View {
        ZStack {
            Circle().fill(order != nil ? Color.accentColor : Color(.systemBackground).opacity(0.9))
            Circle().strokeBorder(order != nil ? Color.white : Color.secondary.opacity(0.6), lineWidth: 2)
            if let order { Text("\(order)").font(.system(size: 13, weight: .bold)).foregroundStyle(.white) }
        }
        .frame(width: 26, height: 26)
        .shadow(color: .black.opacity(order != nil ? 0.25 : 0.1), radius: 2, y: 1)
    }
}

/// 一本的封面：筆記本左邊有書背，白板是一張橫的板子
struct ShelfCover: View {
    let library: LibraryModel
    let meta: NotebookMeta
    var small = false
    @State private var image: UIImage?

    var body: some View {
        let board = meta.isBoard == true
        let r: CGFloat = small ? 3 : 7
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFit()
            } else {
                Rectangle().fill(Color(.tertiarySystemFill)).aspectRatio(board ? 1.4 : 0.72, contentMode: .fit)
                    .overlay { Image(systemName: board ? "rectangle.dashed" : "book.closed").foregroundStyle(.tertiary) }
            }
        }
        .overlay(alignment: .leading) {
            if !board {
                LinearGradient(colors: [.black.opacity(0.28), .black.opacity(0.04), .white.opacity(0.16), .clear], startPoint: .leading, endPoint: .trailing)
                    .frame(width: small ? 5 : 13)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: r))
        .overlay { RoundedRectangle(cornerRadius: r).strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.7) }
        .overlay(alignment: .bottomTrailing) {
            if board && !small {
                Image(systemName: "rectangle.on.rectangle.angled").font(.system(size: 11, weight: .bold)).foregroundStyle(.white)
                    .padding(5).background(Circle().fill(Color.teal)).padding(5)
            }
        }
        .shadow(color: .black.opacity(small ? 0.1 : 0.2), radius: small ? 1 : 4, x: 0, y: small ? 0.5 : 2)
        .task(id: "\(meta.id)-\(meta.modified.timeIntervalSince1970)-\(library.coverVersion[meta.id] ?? 0)") { image = await library.cover(for: meta) }
    }
}

/// 資料夾：後面一片、露出裡面前兩本的封面、前面一片
struct FolderArt: View {
    let library: LibraryModel
    let color: Color
    let inside: [NotebookMeta]

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            ZStack(alignment: .bottom) {
                FolderBack().fill(color).overlay(FolderBack().fill(Color.black.opacity(0.2)))
                HStack(alignment: .top, spacing: w * 0.05) {
                    ForEach(inside) { m in
                        ShelfCover(library: library, meta: m, small: true)
                            .frame(width: w * 0.36, height: h * 0.72, alignment: .top)
                            .clipped()
                    }
                }
                .offset(y: -h * 0.16)
                RoundedRectangle(cornerRadius: w * 0.07)
                    .fill(color)
                    .overlay(RoundedRectangle(cornerRadius: w * 0.07)
                        .fill(LinearGradient(colors: [.white.opacity(0.26), .white.opacity(0.03)], startPoint: .top, endPoint: .bottom)))
                    .frame(height: h * (inside.isEmpty ? 0.76 : 0.58))
                    .shadow(color: .black.opacity(0.22), radius: 2, y: -1)
            }
            .frame(width: w, height: h, alignment: .bottom)
        }
    }

    private struct FolderBack: Shape {
        func path(in r: CGRect) -> Path {
            var p = Path(roundedRect: CGRect(x: r.minX, y: r.minY + r.height * 0.11, width: r.width, height: r.height * 0.89), cornerRadius: r.width * 0.07)
            p.addPath(Path(roundedRect: CGRect(x: r.minX, y: r.minY, width: r.width * 0.42, height: r.height * 0.3), cornerRadius: r.width * 0.06))
            return p
        }
    }
}

/// 分欄最右邊、圖庫中間：大的封面、名稱、幾頁、在哪裡、什麼時候改的
struct BookPreview: View {
    let library: LibraryModel
    let meta: NotebookMeta
    let place: String
    let cover: CGFloat
    let on: Bool
    let multi: Bool
    let tap: () -> Void
    @State private var pages: Int?

    var body: some View {
        VStack(spacing: 12) {
            ShelfCover(library: library, meta: meta).frame(maxHeight: cover)
            VStack(spacing: 3) {
                Text(meta.title).font(.title3.weight(.semibold)).lineLimit(2).multilineTextAlignment(.center)
                Text([meta.isBoard == true ? "白板" : pages.map { "\($0) 頁" }, place, shortTime(meta.modified)]
                    .compactMap { $0 }.joined(separator: "・"))
                    .font(.footnote).foregroundStyle(.secondary).lineLimit(2).multilineTextAlignment(.center)
            }
            Button(action: tap) {
                Label(on ? "已經選了" : multi ? "選這一本" : "就是這一本", systemImage: on ? "checkmark.circle.fill" : "plus.circle")
                    .font(.subheadline.weight(.semibold)).padding(.horizontal, 6)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .tint(on ? Color.green : Color.accentColor)
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: meta.id) {
            guard meta.isBoard != true else { return }
            let id = meta.id
            pages = await Task.detached(priority: .utility) { Store.peekNotebook(id).rows.count }.value
        }
    }
}
