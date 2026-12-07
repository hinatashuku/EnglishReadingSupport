import SwiftUI
import AVFoundation

// MARK: - 設定（声・速さ・文字の大きさ・ハイライト色）
//
// @AppStorage を使うと、値が自動で端末に保存され、次回起動時も残る。

enum AppSettings {
    static let rateKey = "speechRate"
    static let voiceKey = "voiceID"
    static let fontSizeKey = "fontSize"
    static let highlightKey = "highlight"
    static let showJaKey = "showJapanese"
    static let autoScrollKey = "autoScroll"
    static let translationQualityKey = "translationHighQuality"

    static let defaultRate = 0.48          // AVSpeechUtterance の標準は 0.5
    static let defaultFontSize = 18.0

    /// 英語の声の一覧。品質の高い順（プレミアム → 拡張 → 標準）
    static func englishVoices() -> [AVSpeechSynthesisVoice] {
        AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.hasPrefix("en") }
            .sorted {
                if $0.quality.rawValue != $1.quality.rawValue { return $0.quality.rawValue > $1.quality.rawValue }
                if ($0.language == "en-US") != ($1.language == "en-US") { return $0.language == "en-US" }
                return $0.name < $1.name
            }
    }

    static func selectedVoice() -> AVSpeechSynthesisVoice? {
        if let id = UserDefaults.standard.string(forKey: voiceKey), let v = AVSpeechSynthesisVoice(identifier: id) {
            return v
        }
        return englishVoices().first ?? AVSpeechSynthesisVoice(language: "en-US")
    }

    static func qualityLabel(_ v: AVSpeechSynthesisVoice) -> String {
        switch v.quality {
        case .premium: return "プレミアム"
        case .enhanced: return "拡張"
        default: return "標準"
        }
    }

    /// ハイライト色。目に優しい薄い色（既定は薄い黄色）
    static let highlightChoices: [(id: String, name: String)] = [
        ("yellow", "薄い黄色"), ("green", "薄い緑"), ("pink", "薄いピンク"), ("gray", "グレー")
    ]

    static func highlightColor(_ id: String, dark: Bool) -> Color {
        switch id {
        case "green": return dark ? Color(red: 0.47, green: 0.78, blue: 0.43).opacity(0.22) : Color(red: 0.86, green: 0.95, blue: 0.83)
        case "pink": return dark ? Color(red: 0.94, green: 0.55, blue: 0.69).opacity(0.22) : Color(red: 0.99, green: 0.89, blue: 0.93)
        case "gray": return dark ? Color.white.opacity(0.12) : Color(red: 0.90, green: 0.90, blue: 0.88)
        default: return dark ? Color(red: 0.98, green: 0.84, blue: 0.31).opacity(0.22) : Color(red: 1.0, green: 0.96, blue: 0.72)
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject var speech: SpeechController
    @Environment(\.dismiss) private var dismiss
    @AppStorage(AppSettings.rateKey) private var rate = AppSettings.defaultRate
    @AppStorage(AppSettings.voiceKey) private var voiceID = ""
    @AppStorage(AppSettings.fontSizeKey) private var fontSize = AppSettings.defaultFontSize
    @AppStorage(AppSettings.highlightKey) private var highlight = "yellow"
    @AppStorage(AppSettings.showJaKey) private var showJa = true
    @AppStorage(AppSettings.autoScrollKey) private var autoScroll = true

    private let voices = AppSettings.englishVoices()

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("声", selection: $voiceID) {
                        Text("おまかせ（いちばん高品質な声）").tag("")
                        ForEach(voices, id: \.identifier) { v in
                            Text("\(v.name)（\(v.language)・\(AppSettings.qualityLabel(v))）").tag(v.identifier)
                        }
                    }
                    VStack(alignment: .leading) {
                        Text("速さ \(String(format: "%.2f", rate / 0.5))倍")
                        Slider(value: $rate, in: 0.3...0.62, step: 0.01)
                    }
                    Button("この設定で試しに読む") { speech.settingsChanged() }
                } header: {
                    Text("読み上げ")
                } footer: {
                    Text("より自然な声は、設定アプリ →［アクセシビリティ］→［読み上げコンテンツ］→［声］→［英語］から「拡張」や「プレミアム」の声をダウンロードすると選べるようになります。")
                }
                Section("表示") {
                    Toggle("日本語訳を表示", isOn: $showJa)
                    Toggle("読み上げに合わせて自動スクロール", isOn: $autoScroll)
                    Stepper("文字の大きさ \(Int(fontSize))", value: $fontSize, in: 13...30)
                    Picker("ハイライトの色", selection: $highlight) {
                        ForEach(AppSettings.highlightChoices, id: \.id) { c in Text(c.name).tag(c.id) }
                    }
                }
            }
            .navigationTitle("設定")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完了") { dismiss() } }
            }
            .onChange(of: voiceID) { _, _ in speech.settingsChanged() }
        }
    }
}
