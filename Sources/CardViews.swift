import SwiftUI
import UIKit

// CardViews.swift：首頁的卡片庫（雛形；設計寫在 docs/概念卡設計.md）

let cardLibraryID = UUID(uuidString: "00000000-0000-0000-0000-00000000CA2D")!

/// 卡片庫：搜尋、照標籤篩、格子
struct CardLibraryView: View {
    @ObservedObject private var store = CardStore.shared
    @State private var search = ""
    @State private var tag: String?
    @State private var showTrash = false
    @State private var gone: NoteCard?                     // 要永久刪除的：先確認

    private let columns = [GridItem(.adaptive(minimum: 220, maximum: 320), spacing: 20)]

    var body: some View {
        let cards = store.list(search: search, tag: showTrash ? nil : tag, trash: showTrash)
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if showTrash {
                    Text("刪掉的卡片放在這裡 \(LibraryModel.trashDays) 天，之後自動永久刪除。長按可以復原。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    tagBar
                }
                if cards.isEmpty { empty }
                LazyVGrid(columns: columns, spacing: 20) {
                    ForEach(cards) { card in
                        CardCell(card: card)
                            .contentShape(RoundedRectangle(cornerRadius: 14))
                            .onTapGesture { if !showTrash { open(card.id) } }
                            .contextMenu { menu(card) }
                    }
                }
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 16)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle(showTrash ? "刪掉的卡片" : "卡片庫")
        .searchable(text: $search, placement: .toolbar, prompt: "搜尋標題、內文、標籤")
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if showTrash {
                    Button("回卡片庫") { showTrash = false }
                } else {
                    Button {
                        let c = store.add(tags: tag.map { [$0] } ?? [])
                        open(c.id)
                    } label: {
                        Label("新卡片", systemImage: "plus")
                    }
                    Button {
                        let deck = CardReview.deck(cards)
                        if !deck.isEmpty { withAnimation(.easeInOut(duration: 0.22)) { CardNav.shared.review = deck } }
                    } label: {
                        Label("複習", systemImage: "rectangle.portrait.on.rectangle.portrait.angled")
                    }
                    .disabled(cards.isEmpty)
                    Menu {
                        Button { showTrash = true } label: { Label("刪掉的卡片", systemImage: "trash") }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                }
            }
        }
        .alert("永久刪除「\(gone?.shownTitle ?? "")」？", isPresented: Binding(get: { gone != nil }, set: { if !$0 { gone = nil } })) {
            Button("永久刪除", role: .destructive) { if let c = gone { store.deleteForever(c.id) } }
            Button("取消", role: .cancel) { }
        } message: {
            Text("圖片和手寫也會一起刪掉，不能復原。")
        }
    }

    private func open(_ id: UUID) {
        withAnimation(.spring(response: 0.36, dampingFraction: 0.92)) { CardNav.shared.open = id }
    }

    @ViewBuilder
    private var tagBar: some View {
        let tags = store.tags
        if !tags.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    chip("全部", nil, store.cards.values.filter { $0.deleted == nil }.count)
                    ForEach(tags, id: \.name) { t in chip("#" + t.name, t.name, t.count) }
                }
            }
        }
    }

    private func chip(_ title: String, _ value: String?, _ count: Int) -> some View {
        let on = tag == value
        return Button {
            withAnimation(.easeInOut(duration: 0.2)) { tag = on ? nil : value }
        } label: {
            HStack(spacing: 5) {
                Text(title).font(.subheadline.weight(.medium))
                Text("\(count)").font(.caption).opacity(0.65)
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 7)
            .foregroundStyle(on ? Color.white : Color.primary)
            .background(Capsule().fill(on ? Color.accentColor : Color(uiColor: .secondarySystemGroupedBackground)))
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var empty: some View {
        VStack(spacing: 10) {
            Image(systemName: showTrash ? "trash" : "rectangle.stack")
                .font(.system(size: 40, weight: .light))
            Text(!store.loaded ? "讀取中…" : showTrash ? "沒有刪掉的卡片" : search.isEmpty && tag == nil ? "還沒有卡片" : "找不到符合的卡片")
                .font(.headline)
            if store.loaded && !showTrash && search.isEmpty && tag == nil {
                Text("一張卡寫一個概念。按右上角的 ＋ 新增第一張。")
                    .font(.subheadline)
            }
        }
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity)
        .padding(.top, 120)
    }

    @ViewBuilder
    private func menu(_ card: NoteCard) -> some View {
        if showTrash {
            Button { store.restore(card.id) } label: { Label("復原", systemImage: "arrow.uturn.backward") }
            Button(role: .destructive) { gone = card } label: { Label("永久刪除…", systemImage: "trash") }
        } else {
            Button { open(card.id) } label: { Label("打開", systemImage: "rectangle.expand.vertical") }
            Menu {
                ForEach(store.tags, id: \.name) { t in
                    Button {
                        store.update(card.id) { c in
                            if c.tags.contains(t.name) { c.tags.removeAll { $0 == t.name } } else { c.tags.append(t.name) }
                        }
                    } label: {
                        if card.tags.contains(t.name) { Label(t.name, systemImage: "checkmark") } else { Text(t.name) }
                    }
                }
            } label: { Label("標籤", systemImage: "tag") }
            Button(role: .destructive) {
                withAnimation { store.moveToTrash(card.id) }
            } label: { Label("丟進最近刪除", systemImage: "trash") }
        }
    }
}

/// 卡片庫的一格：卡片的上半部，太長的下面淡掉
struct CardCell: View {
    let card: NoteCard
    @Environment(\.colorScheme) private var scheme
    @State private var image: UIImage?
    @State private var waiting = false
    @State private var ready = -1                          // 上次重畫時排好幾段式子
    @State private var tick = 0

    private static let size = CGSize(width: 300, height: 250)

    var body: some View {
        let dark = scheme == .dark
        let theme = CardTheme(dark: dark)
        VStack(spacing: 0) {
            Color(uiColor: theme.background)
                .aspectRatio(Self.size.width / Self.size.height, contentMode: .fit)
                .overlay(alignment: .topLeading) {
                    if let image = image {
                        Image(uiImage: image).resizable().scaledToFit()
                    }
                }
                .overlay(alignment: .bottom) {
                    LinearGradient(colors: [Color(uiColor: theme.background).opacity(0), Color(uiColor: theme.background)], startPoint: .top, endPoint: .bottom)
                        .frame(height: 34)
                }
            HStack(spacing: 6) {
                ForEach(card.tags.prefix(3), id: \.self) { t in
                    Text("#" + t).lineLimit(1).foregroundStyle(Color(uiColor: theme.link))
                }
                Spacer(minLength: 4)
                Text(card.modified, format: .dateTime.month(.defaultDigits).day())
                    .foregroundStyle(.secondary)
            }
            .font(.caption)
            .padding(.horizontal, 14)
            .padding(.bottom, 11)
            .padding(.top, 4)
        }
        .background(Color(uiColor: theme.background))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Color(uiColor: theme.border).opacity(0.7), lineWidth: 1))
        .shadow(color: .black.opacity(dark ? 0 : 0.05), radius: 6, y: 2)
        .task(id: "\(card.version)|\(dark)|\(tick)") {
            let want = CardFaces.Want(card: card.id, version: card.version, width: Self.size.width, height: Self.size.height, dark: dark, titleOnly: false, px: 2)
            if let hit = CardFaces.shared.cached(want) { image = hit; waiting = false; return }
            guard let made = await CardFaces.shared.render(card, want), !Task.isCancelled else { return }
            image = made.image
            waiting = made.waiting
            again()
        }
        .onReceive(NotificationCenter.default.publisher(for: CardFaces.webReady)) { _ in again() }
    }

    /// 等的式子都排好了：重畫一次
    private func again() {
        guard waiting, let n = CardFaces.shared.readyCount(card, width: Self.size.width, titleOnly: false), n != ready else { return }
        ready = n
        tick += 1
    }
}

/// 從卡片庫打開的那一張（蓋住整個首頁）
struct NoteCardCover: View {
    @EnvironmentObject private var library: LibraryModel
    let cardID: UUID

    var body: some View {
        CardPageHost(cardID: cardID, close: Self.close,
                     openBoard: { meta in Self.go(meta, card: cardID, library); Self.close() },
                     openSource: { source in if Self.go(source, library) { Self.close() } })
        .ignoresSafeArea()
    }

    /// 打開白板，跳到這張卡片
    static func go(_ meta: NotebookMeta, card: UUID, _ library: LibraryModel) {
        CardNav.shared.focus = card
        library.openNotebook = meta
    }

    /// 打開出處那一頁；那本不見了就跳提示、回 false
    static func go(_ source: CardSource, _ library: LibraryModel) -> Bool {
        guard let meta = library.notebook(source.notebook), meta.deletedAt == nil else {
            let a = UIAlertController(title: "找不到那本筆記本", message: "可能已經刪掉了。", preferredStyle: .alert)
            a.addAction(UIAlertAction(title: "知道了", style: .cancel))
            Presenter.present(a)
            return false
        }
        library.pendingJump = PageJump(notebook: source.notebook, page: source.page)
        library.openNotebook = meta
        return true
    }

    static func close() {
        withAnimation(.spring(response: 0.34, dampingFraction: 0.95)) { CardNav.shared.open = nil }
    }
}

struct CardPageHost: UIViewRepresentable {
    let cardID: UUID
    var compact = false
    var close: () -> Void
    var openBoard: (NotebookMeta) -> Void
    var openSource: (CardSource) -> Void

    func makeUIView(context: Context) -> CardPageView {
        let v = CardPageView(card: cardID, compact: compact)
        v.onClose = close
        v.onOpenBoard = openBoard
        v.onOpenSource = openSource
        // 從左邊緣往右滑：回卡片庫
        let edge = UIScreenEdgePanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.back(_:)))
        edge.edges = .left
        v.addGestureRecognizer(edge)
        context.coordinator.view = v
        if CardSelfTest.active { CardSelfTest.page = v }
        return v
    }
    func updateUIView(_ v: CardPageView, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator() }

    @MainActor
    final class Coordinator: NSObject {
        weak var view: CardPageView?
        @objc func back(_ g: UIScreenEdgePanGestureRecognizer) {
            guard let v = view else { return }
            let x = max(0, g.translation(in: v.superview).x)
            switch g.state {
            case .changed: v.transform = CGAffineTransform(translationX: x, y: 0)
            case .ended, .cancelled:
                if g.state == .ended, x > 120 || g.velocity(in: v.superview).x > 500 { v.close() } else {
                    UIView.animate(withDuration: 0.25) { v.transform = .identity }
                }
            default: break
            }
        }
    }
}
