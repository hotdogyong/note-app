import SwiftUI
import UIKit
@preconcurrency import MediaPlayer

// StudyMusic.swift（v12.17.73，使用者：番茄鐘連動歌單，用 Apple Music）
// ・叫 iPad 內建的「音樂」App 放（systemMusicPlayer）：離開 Notee 照樣放，控制中心、耳機按鍵都能用。
// ・只看得到已經加進音樂資料庫的歌單；不用另外登入，第一次會問一次「可不可以取用音樂」。
// ・Notee 不在前景時不能替他按暫停：時間到只有通知，回來那一刻才停。
// ・模擬器沒有音樂資料庫，放音樂只能實機測。

/// 一個歌單。編號用文字存，數字太大怕存檔走樣
struct StudySong: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var name: String
    var count = 0
}

@MainActor
final class StudyMusic: ObservableObject {
    static let shared = StudyMusic()

    @Published private(set) var lists: [StudySong] = []
    @Published private(set) var loading = false
    @Published private(set) var status = MPMediaLibraryAuthorizationStatus.notDetermined

    private var testing: Bool { SelfTest.scene != nil }
    private lazy var player = MPMusicPlayerController.systemMusicPlayer
    /// 這次打開 App 之後放過的那個歌單：再開始時接著放，不用從頭
    private var loaded: String?
    /// 找歌單、等第一首下載的時候又按了暫停：就不要再放
    private var turn = 0

    private var song: StudySong? { StudyCenter.shared.saved.song }
    private var ready: Bool { !testing && song != nil && MPMediaLibrary.authorizationStatus() == .authorized }

    // MARK: 跟著番茄鐘

    func play() {
        guard ready, let song = song else { return }
        turn += 1
        if loaded == song.id, player.nowPlayingItem != nil {
            player.play()
            return
        }
        let mine = turn
        Task { @MainActor in
            let found = await Task.detached(priority: .userInitiated) { Self.find(song) }.value
            guard mine == turn else { return }
            guard let id = found else {
                tell("找不到「\(song.name)」這個歌單，可能改名或刪掉了")
                return
            }
            player.setQueue(with: Self.query(id))
            player.shuffleMode = StudyCenter.shared.saved.shuffle ? .songs : .off
            player.repeatMode = .all
            player.prepareToPlay { @Sendable error in          // 系統在別的執行緒叫
                let problem = error?.localizedDescription
                Task { @MainActor in StudyMusic.shared.start(mine, song.id, problem) }
            }
        }
    }

    private func start(_ mine: Int, _ id: String, _ problem: String?) {
        guard mine == turn else { return }
        if let p = problem {
            loaded = nil
            tell("音樂放不出來：\(p)")
            return
        }
        loaded = id
        player.play()
    }

    func pause() {
        turn += 1
        guard ready, player.playbackState == .playing else { return }
        player.pause()
    }

    func next() {
        guard ready else { return }
        player.skipToNextItem()
    }

    /// 換了歌單、改了隨機：下次重新排
    func changed() { loaded = nil }

    /// 正在放的那一首
    var now: String? {
        guard ready, player.playbackState == .playing else { return nil }
        return player.nowPlayingItem?.title
    }

    private func tell(_ text: String) {
        PetCenter.shared.say(PetSay(text: text, choices: [.init(title: "換歌單") { StudyPage.present() }], seconds: 12))
    }

    // MARK: 找歌單

    func load() async {
        guard !testing else { return }
        status = MPMediaLibrary.authorizationStatus()
        if status == .notDetermined { status = await MPMediaLibrary.requestAuthorization() }
        guard status == .authorized else { return }
        loading = lists.isEmpty
        lists = await Task.detached(priority: .userInitiated) { Self.all() }.value
        loading = false
    }

    nonisolated private static func all() -> [StudySong] {
        (MPMediaQuery.playlists().collections ?? []).compactMap { c in
            guard let list = c as? MPMediaPlaylist, list.count > 0 else { return nil }
            return StudySong(id: String(list.persistentID), name: list.name ?? "沒有名字的歌單", count: list.count)
        }
    }

    nonisolated private static func query(_ id: UInt64) -> MPMediaQuery {
        let q = MPMediaQuery.playlists()
        q.addFilterPredicate(MPMediaPropertyPredicate(value: NSNumber(value: id), forProperty: MPMediaPlaylistPropertyPersistentID))
        return q
    }

    /// 編號找不到（重新同步過音樂資料庫）就照名稱找
    nonisolated private static func find(_ song: StudySong) -> UInt64? {
        if let id = UInt64(song.id), query(id).collections?.isEmpty == false { return id }
        return all().first { $0.name == song.name }.flatMap { UInt64($0.id) }
    }

    func testLists(_ fake: [StudySong]) {
        lists = fake
        status = .authorized
    }
}

/// 選歌單
struct StudyMusicPage: View {
    @ObservedObject private var music = StudyMusic.shared
    @ObservedObject private var study = StudyCenter.shared
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""

    var body: some View {
        List {
            Section {
                row(nil)
                if music.status == .denied || music.status == .restricted {
                    Button("Notee 還不能取用音樂，打開設定") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                    }
                } else if music.loading {
                    HStack { ProgressView(); Text("正在找歌單…").foregroundStyle(.secondary) }
                }
                ForEach(music.lists.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }) { row($0) }
            } footer: {
                Text("這裡是「音樂」App 資料庫裡的歌單。Apple Music 上別人做的歌單，先在「音樂」App 按「＋」加進資料庫就會出現。")
            }
        }
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "找歌單")
        .navigationTitle("念書時放的歌單")
        .navigationBarTitleDisplayMode(.inline)
        .task { await music.load() }
    }

    private func row(_ song: StudySong?) -> some View {
        Button {
            study.saved.song = song
            music.changed()
            dismiss()
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text(song?.name ?? "不放音樂").foregroundStyle(Color.primary)
                    if let s = song { Text("\(s.count) 首").font(.caption).foregroundStyle(Color.secondary) }
                }
                Spacer()
                if study.saved.song?.id == song?.id { Image(systemName: "checkmark").fontWeight(.semibold) }
            }
        }
    }
}
