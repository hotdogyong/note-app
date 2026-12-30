import SwiftUI

// MyApp.swift：App 的進入點。
// 用 GitHub 編譯時需要這個檔案；Swift Playgrounds 的專案裡本來就有一個同樣作用的檔案，
// 所以這個檔案不要貼進 Swift Playgrounds。

@main
struct MyApp: App {
    /// v12.17.75：有等著換的備份就先換，一定要在任何人讀筆記之前（Restore.swift）
    init() {
        RestoreLaunch.run()
        RestoreSelfTest.rightAfterSwap()               // 自動測試才會做事
        InkRecognition.install()                       // 系統背景的手寫辨識用不到、很耗電：不要做（v12.17.85；要在第一張畫布之前）
    }

    var body: some Scene {
        WindowGroup {
            if case .stuck(let why) = RestoreLaunch.outcome {
                RestoreStuckView(why: why)
            } else {
                ContentView()
            }
        }
    }
}
