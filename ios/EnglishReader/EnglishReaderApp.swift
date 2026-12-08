import SwiftUI
import AVFoundation

// アプリの入口。ライブラリ（読み込んだ文書の一覧）から始まる。
@main
struct EnglishReaderApp: App {
    @StateObject private var store = DocumentStore()
    @StateObject private var speech = SpeechController()

    init() {
        // 消音スイッチがオンでも読み上げが聞こえ、画面を消しても続くようにする
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
        #if DEBUG
        DebugParse.runIfRequested()
        #endif
    }

    var body: some Scene {
        WindowGroup {
            LibraryView()
                .environmentObject(store)
                .environmentObject(speech)
                // 広告の準備は画面が出てから始める（起動を遅くしないため）
                .task { AdManager.shared.startOnce() }
        }
    }
}
