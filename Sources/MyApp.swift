import SwiftUI

// MyApp.swift：App 的進入點。
// 用 GitHub 編譯時需要這個檔案；Swift Playgrounds 的專案裡本來就有一個同樣作用的檔案，
// 所以這個檔案不要貼進 Swift Playgrounds。

@main
struct MyApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
        }
#if targetEnvironment(macCatalyst)
        .defaultSize(width: 1280, height: 860)
        .commands { MacCommands() }
#endif
    }
}
