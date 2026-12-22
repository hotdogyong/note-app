import SwiftUI
import UIKit

// CardReview.swift：複習（雛形第 5 步）：先只看標題，自己想一遍，再翻開對答案
// 記得幾次、上次什麼時候看，寫在卡片的檔頭（review_level、reviewed）

enum CardReview {
    /// 排順序：沒看過、忘記的先；同樣的，越久沒看越前面
    static func deck(_ cards: [NoteCard]) -> [UUID] {
        cards.filter { !$0.body.isEmpty }.sorted { a, b in
            let la = a.level ?? 0, lb = b.level ?? 0
            if la != lb { return la < lb }
            return (a.reviewed ?? .distantPast) < (b.reviewed ?? .distantPast)
        }.map { $0.id }
    }

    enum Answer: Int, CaseIterable {
        case forgot, vague, good
        var title: String { ["忘了", "有點模糊", "記得"][rawValue] }
        var symbol: String { ["xmark", "tilde", "checkmark"][rawValue] }
        var color: Color { [Color.red, .orange, .green][rawValue] }
    }

    @MainActor static func record(_ id: UUID, _ a: Answer) {
        CardStore.shared.update(id) { c in
            switch a {
            case .forgot: c.level = 0
            case .vague: c.level = min(c.level ?? 0, 1)
            case .good: c.level = (c.level ?? 0) + 1
            }
            c.reviewed = NoteCard.now()
        }
    }
}

struct CardReviewView: View {
    let deck: [UUID]
    @EnvironmentObject private var library: LibraryModel
    @ObservedObject private var store = CardStore.shared
    @State private var queue: [UUID] = []
    @State private var index = 0
    @State private var open = false
    @State private var counts = [0, 0, 0]
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: 0) {
            header
            if index < queue.count, let card = store.card(queue[index]) {
                ZStack {
                    if open {
                        CardPageHost(cardID: card.id, compact: true, close: { withAnimation(.easeInOut(duration: 0.2)) { open = false } },
                                     openBoard: { meta in NoteCardCover.go(meta, card: card.id, library); CardNav.shared.review = nil },
                                     openSource: { source in if NoteCardCover.go(source, library) { CardNav.shared.review = nil } })
                            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                            .transition(.opacity)
                    } else {
                        front(card)
                            .transition(.opacity)
                    }
                }
                .id(card.id)
                .frame(maxWidth: 780)
                .padding(.horizontal, 24)
                .padding(.vertical, 12)
                bottom(card)
            } else {
                done
            }
        }
        .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
        .onAppear { if queue.isEmpty { queue = deck } }
    }

    private var header: some View {
        HStack {
            Button("結束") { withAnimation(.easeInOut(duration: 0.2)) { CardNav.shared.review = nil } }
                .font(.body.weight(.medium))
            Spacer()
            if index < queue.count { Text("\(index + 1) / \(queue.count)").font(.subheadline.monospacedDigit()).foregroundStyle(.secondary) }
        }
        .overlay {
            ProgressView(value: Double(min(index, queue.count)), total: Double(max(queue.count, 1)))
                .frame(maxWidth: 320)
        }
        .padding(.horizontal, 24)
        .frame(height: 52)
    }

    private func front(_ card: NoteCard) -> some View {
        Button { flip() } label: {
            VStack(spacing: 18) {
                Spacer()
                CardTitleImage(card: card, width: 560)
                if !card.tags.isEmpty {
                    Text(card.tags.map { "#" + $0 }.joined(separator: "  ")).font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                Text("先自己講一遍，再點一下翻開").font(.subheadline).foregroundStyle(.tertiary).padding(.bottom, 24)
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color(uiColor: CardTheme(dark: scheme == .dark).background)))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(Color(uiColor: CardTheme(dark: scheme == .dark).border), lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func flip() { withAnimation(.easeInOut(duration: 0.22)) { open = true } }

    @ViewBuilder
    private func bottom(_ card: NoteCard) -> some View {
        HStack(spacing: 14) {
            if open {
                ForEach(CardReview.Answer.allCases, id: \.rawValue) { a in
                    Button {
                        CardReview.record(card.id, a)
                        counts[a.rawValue] += 1
                        if a == .forgot, queue.filter({ $0 == card.id }).count < 3 { queue.append(card.id) }     // 忘了的，最後再來一次
                        withAnimation(.easeInOut(duration: 0.22)) { open = false; index += 1 }
                    } label: {
                        Label(a.title, systemImage: a.symbol).frame(maxWidth: 170).padding(.vertical, 6)
                    }
                    .buttonStyle(.bordered)
                    .tint(a.color)
                }
            } else {
                Button { flip() } label: { Text("翻開").frame(maxWidth: 260).padding(.vertical, 6) }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.space, modifiers: [])
            }
        }
        .font(.body.weight(.semibold))
        .padding(.bottom, 18)
        .padding(.top, 6)
    }

    private var done: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: "checkmark.circle").font(.system(size: 52, weight: .light)).foregroundStyle(.green)
            Text("這一疊看完了").font(.title2.weight(.semibold))
            Text("記得 \(counts[2])、有點模糊 \(counts[1])、忘了 \(counts[0])").foregroundStyle(.secondary)
            Button("回卡片庫") { withAnimation(.easeInOut(duration: 0.2)) { CardNav.shared.review = nil } }
                .buttonStyle(.borderedProminent)
                .padding(.top, 8)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }
}

/// 卡片的標題畫成圖（標題裡可以有數學式）
struct CardTitleImage: View {
    let card: NoteCard
    let width: CGFloat
    @Environment(\.colorScheme) private var scheme
    @State private var image: UIImage?
    @State private var tick = 0

    var body: some View {
        Group {
            if CardText.hasMath(card.title), let image = image {
                Image(uiImage: image).resizable().scaledToFit().frame(maxWidth: width)
            } else {
                Text(card.shownTitle).font(.system(size: 34, weight: .bold)).multilineTextAlignment(.center)
            }
        }
        .task(id: "\(card.version)|\(scheme == .dark)|\(tick)") {
            guard CardText.hasMath(card.title) else { return }
            let w = width / 1.8
            let h = CardFaces.shared.height(card, width: w, titleOnly: true).height
            if let made = await CardFaces.shared.render(card, .init(card: card.id, version: card.version, width: w, height: h, dark: scheme == .dark, titleOnly: true, px: 4)),
               !made.waiting { image = made.image }
        }
        .onReceive(NotificationCenter.default.publisher(for: CardFaces.webReady)) { _ in if image == nil { tick += 1 } }
    }
}
