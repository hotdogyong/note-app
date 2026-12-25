import SwiftUI
import UIKit

// StudyPage.swift（v12.17.73）：番茄鐘的設定頁，和日誌面板裡「這一天」的那一塊（念了多久、番茄鐘、心情）。

private let studyOrange = Color(red: 0.95, green: 0.42, blue: 0.27)

/// 選歌單的那一頁自己跳出來（點寵物 → 音樂 → 選歌單）
@MainActor
enum StudyMusicSheet {
    static func present() {
        let vc = UIHostingController(rootView: StudyMusicShell())
        vc.modalPresentationStyle = .formSheet
        Presenter.present(vc)
    }
}

private struct StudyMusicShell: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            StudyMusicPage()
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
    }
}

/// 設定頁自己跳出來（點寵物 → 番茄鐘 → 調時間）
@MainActor
enum StudyPage {
    static func present() {
        let vc = UIHostingController(rootView: StudyPageShell())
        vc.modalPresentationStyle = .formSheet
        Presenter.present(vc)
    }
}

private struct StudyPageShell: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            StudyForm()
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
    }
}

struct StudyForm: View {
    @ObservedObject private var study = StudyCenter.shared

    var body: some View {
        Form {
            Section {
                ForEach($study.saved.modes) { $mode in
                    HStack(spacing: 14) {
                        Stepper(value: $mode.focus, in: 5 ... 180, step: 5) {
                            Text("念 \(mode.focus) 分").monospacedDigit()
                        }
                        Stepper(value: $mode.rest, in: 1 ... 60) {
                            Text("休 \(mode.rest) 分").monospacedDigit()
                        }
                        Button {
                            study.saved.modes.removeAll { $0.id == mode.id }
                        } label: {
                            Image(systemName: "minus.circle.fill").foregroundStyle(.red)
                        }
                        .buttonStyle(.borderless)
                        .disabled(study.saved.modes.count == 1)
                        .accessibilityLabel("刪掉這一種")
                    }
                }
                if study.saved.modes.count < 4 {
                    Button {
                        study.saved.modes.append(StudyMode(focus: 40, rest: 10))
                    } label: {
                        Label("加一種", systemImage: "plus")
                    }
                }
            } header: {
                Text("番茄鐘")
            } footer: {
                Text("點寵物 →「番茄鐘」開始。倒數在牠腳邊，點倒數可以暫停、多 5 分鐘、結束。念書的時候牠不說話也不走動；時間到會跳起來叫你。")
            }
            Section {
                Stepper(value: $study.saved.goal, in: 0 ... 960, step: 30) {
                    Text(study.saved.goal == 0 ? "不要目標" : "每天念 \(StudyText.long(Double(study.saved.goal) * 60))")
                }
            } header: {
                Text("每天的目標")
            } footer: {
                Text("番茄鐘的時間，加上沒開番茄鐘時真的在寫、在翻的時間（太久沒動的不算，下面可以調）。沒開番茄鐘時，一本一天不到 10 分鐘的不記。念到了寵物會慶祝，行事曆上那天會打勾。")
            }
            Section {
                NavigationLink {
                    StudyMusicPage()
                } label: {
                    HStack {
                        Label("歌單", systemImage: "music.note.list")
                        Spacer()
                        Text(study.saved.songs.isEmpty ? "還沒選" : study.saved.songs.map(\.name).joined(separator: "、")).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                if !study.saved.songs.isEmpty {
                    Toggle("隨機播放", isOn: $study.saved.shuffle)
                        .onChange(of: study.saved.shuffle) { _, _ in StudyMusic.shared.changed() }
                    Toggle("休息時繼續放", isOn: $study.saved.musicInRest)
                }
            } header: {
                Text("音樂（Apple Music）")
            } footer: {
                Text("可以選好幾個。不會自己開始放：點寵物 →「🎵 音樂」，挑一個才放；開始番茄鐘的時候也會問。番茄鐘暫停、念完會跟著停。你自己在「音樂」App 放的歌 Notee 不會動。切到別的 App 時音樂會繼續放，但時間到停不下來，要回到 Notee 才會停。")
            }
            Section {
                Picker("多久沒動就不算", selection: $study.saved.still) {
                    ForEach([3, 5, 10, 15], id: \.self) { Text("\($0) 分鐘").tag($0) }
                    Text("照樣算").tag(0)
                }
            } header: {
                Text("版面沒動")
            } footer: {
                Text("碰螢幕、下筆、打字、捲頁、語音輸入、播影片都算有動。太久沒動，從最後一次有動開始的時間都不算，番茄鐘也停在那裡；碰一下會自己接著數，寵物會說一聲，如果是在想題目，按一下就補算進去。iPad 放旁邊、看紙本課本的時候選「照樣算」（沒開番茄鐘的話還是 5 分鐘）。")
            }
            Section {
                Picker("離開 App 的時間", selection: $study.saved.awayRule) {
                    Text("回來時問我").tag(0)
                    Text("都算念書").tag(1)
                    Text("都不算").tag(2)
                }
                if study.saved.awayRule != 1 {
                    Toggle("離開 5 分鐘叫我回來", isOn: $study.saved.awayCall)
                    if study.saved.awayCall {
                        NavigationLink { TonePage(title: "叫我回來的聲音", chosen: $study.saved.awayTone, silent: true) } label: { tone("聲音", study.saved.awayTone) }
                    }
                }
            } header: {
                Text("念到一半離開")
            } footer: {
                Text("番茄鐘念到一半去看別的 App、鎖螢幕，超過 2 分鐘才算離開。iPad 不會告訴 Notee 你去了哪裡，所以預設先不算、番茄鐘停在那裡等你，回來時問一句是不是在念書（例如看紙本課本）。沒開番茄鐘的時候，離開的時間本來就不算。")
            }
            Section {
                Toggle("時間到響一聲", isOn: $study.saved.sound)
                if study.saved.sound {
                    NavigationLink { TonePage(title: "念完、休息完的聲音", chosen: $study.saved.tone) } label: { tone("聲音", study.saved.tone) }
                }
                Toggle("休息完自動開始下一輪", isOn: $study.saved.autoNext)
                Toggle("晚上問今天的心情", isOn: $study.saved.askMood)
                if study.muted {
                    Button("通知關著：切到別的 App 時提醒不到，打開設定") {
                        if let url = URL(string: UIApplication.openNotificationSettingsURLString) { UIApplication.shared.open(url) }
                    }
                }
            } header: {
                Text("提醒")
            } footer: {
                Text("切到別的 App、鎖螢幕的時候，由 iPad 的通知提醒。iPad 靜音就不會有聲音。")
            }
        }
        .navigationTitle("番茄鐘、每天的目標")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { study.checkPermission() }
    }

    private func tone(_ title: String, _ id: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(ToneBox.name(id)).foregroundStyle(.secondary).lineLimit(1)
        }
    }
}

/// 日誌面板裡「這一天」：念了多久、離目標多少、番茄鐘幾輪、每一本各多久、心情；今天的可以直接開始番茄鐘
struct StudyDayCard: View {
    let day: Date
    @EnvironmentObject private var library: LibraryModel
    @ObservedObject private var music = StudyMusic.shared
    @ObservedObject private var study = StudyCenter.shared
    @ObservedObject private var pet = PetCenter.shared

    private var key: String { ActivityLog.dayKey(day) }
    private var isToday: Bool { key == ActivityLog.dayKey(StudyCenter.now()) }

    var body: some View {
        let log = study.day(key)
        let future = day > StudyCenter.now() && !isToday
        VStack(alignment: .leading, spacing: 13) {
            ForEach(pet.data.exams.filter { ActivityLog.dayKey($0.day) == key }) { exam in
                Label(exam.name.isEmpty ? "考試" : "考試：" + exam.name, systemImage: "flag.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.red)
            }
            if future {
                Text("這天還沒到").font(.callout).foregroundStyle(.secondary)
            } else {
                time(log)
                if isToday { timer }
                Divider()
                mood(log)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(Color(uiColor: .systemBackground)))
    }

    @ViewBuilder
    private func time(_ log: StudyDay) -> some View {
        let goal = Double(study.saved.goal) * 60
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text("讀書時間").font(.system(size: 14)).foregroundStyle(.secondary)
                Spacer()
                if log.goal {
                    Label("達成目標", systemImage: "checkmark.circle.fill").font(.system(size: 13, weight: .semibold)).foregroundStyle(.green)
                } else if goal > 0, isToday {
                    Text("目標 \(StudyText.long(goal))").font(.system(size: 13)).foregroundStyle(.secondary)
                }
            }
            Text(StudyText.long(log.seconds))
                .font(.system(size: 26, weight: .bold, design: .rounded))
            if goal > 0, isToday {
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color(uiColor: .systemGray5))
                        Capsule().fill(log.goal ? Color.green : studyOrange)
                            .frame(width: max(min(log.seconds / goal, 1), 0) * g.size.width)
                    }
                }
                .frame(height: 7)
                .padding(.top, 4)
            }
        }
        if !log.rounds.isEmpty {
            let early = log.rounds.count - log.fullRounds
            Label("番茄鐘 \(log.fullRounds) 輪" + (early > 0 ? "，另外 \(early) 輪提早結束" : ""), systemImage: "timer")
                .font(.system(size: 14))
                .foregroundStyle(.secondary)
        }
        let books = log.shown
        if !books.isEmpty {
            let top = books[0].value
            VStack(alignment: .leading, spacing: 9) {
                ForEach(books.prefix(6), id: \.key) { book in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(title(book.key)).lineLimit(1)
                            Spacer()
                            Text(StudyText.long(book.value)).foregroundStyle(.secondary).monospacedDigit()
                        }
                        .font(.system(size: 14))
                        GeometryReader { g in
                            Capsule().fill(studyOrange.opacity(book.key.isEmpty ? 0.3 : 0.65)).frame(width: max(book.value / top * g.size.width, 5))
                        }
                        .frame(height: 5)
                    }
                }
            }
        }
    }

    private func title(_ id: String) -> String {
        if id.isEmpty { return "沒開筆記本（紙本、別的 App）" }
        return UUID(uuidString: id).flatMap { library.notebook($0)?.title } ?? "已經刪掉的筆記本"
    }

    // MARK: 今天：番茄鐘

    @ViewBuilder
    private var timer: some View {
        if let clock = study.clock {
            HStack(spacing: 10) {
                TimelineView(.periodic(from: Date(), by: 1)) { _ in
                    let left = Int(clock.left(StudyCenter.now()).rounded(.up))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(!clock.running ? "暫停中" : clock.phase == .focus ? "專心念書" : "休息中").font(.system(size: 13)).foregroundStyle(.secondary)
                        Text(String(format: "%d:%02d", left / 60, left % 60))
                            .font(.system(size: 22, weight: .semibold, design: .rounded).monospacedDigit())
                    }
                }
                Spacer()
                if !study.saved.songs.isEmpty {
                    Menu {
                        if music.on { Button("停音樂", systemImage: "pause.fill") { music.stop() } }
                        ForEach(study.saved.songs) { one in Button(one.name, systemImage: "music.note.list") { music.play(one) } }
                    } label: {
                        Image(systemName: music.on ? "music.note" : "music.note.list").font(.system(size: 15, weight: .semibold)).frame(width: 36, height: 34)
                    }
                    .foregroundStyle(music.on ? studyOrange : Color.secondary)
                    .accessibilityLabel("音樂")
                }
                if clock.phase == .focus {
                    chip(clock.running ? "暫停" : "繼續") { clock.running ? study.pause() : study.resume() }
                }
                chip("結束") { study.stop() }
            }
        } else {
            VStack(alignment: .leading, spacing: 7) {
                Text("開始番茄鐘").font(.system(size: 14)).foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    ForEach(study.saved.modes.prefix(3)) { mode in
                        chip(mode.title) { study.start(mode) }
                    }
                    Button { StudyPage.present() } label: {
                        Image(systemName: "slider.horizontal.3").font(.system(size: 15, weight: .semibold)).frame(width: 36, height: 34)
                    }
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("調時間")
                }
            }
        }
    }

    private func chip(_ text: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Text(text)
                .font(.system(size: 15, weight: .semibold))
                .lineLimit(1)
                .padding(.horizontal, 13)
                .frame(height: 34)
                .background(Capsule().fill(studyOrange.opacity(0.14)))
                .foregroundStyle(studyOrange)
        }
        .buttonStyle(.plain)
    }

    // MARK: 心情

    private func mood(_ log: StudyDay) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(isToday ? "今天的心情" : "這天的心情").font(.system(size: 14)).foregroundStyle(.secondary)
            HStack(spacing: 8) {
                ForEach(StudyMood.allCases, id: \.self) { m in
                    let on = log.mood == m
                    Button {
                        study.setMood(on ? nil : m, day: key)
                        if !on, isToday { pet.answer(m) }
                    } label: {
                        VStack(spacing: 2) {
                            Text(m.face).font(.system(size: 27))
                            Text(m.title).font(.system(size: 12, weight: on ? .semibold : .regular)).foregroundStyle(on ? studyOrange : Color.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(on ? studyOrange.opacity(0.13) : Color(uiColor: .systemGray6)))
                        .overlay { if on { RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(studyOrange, lineWidth: 1.6) } }
                        .opacity(log.mood == nil || on ? 1 : 0.55)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(m.title)
                }
            }
        }
    }
}
