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
    /// おもちゃのような声（Bells, Bad News など）と、機械的な Eloquence の声（Eddy, Flo など）は除く
    static func englishVoices() -> [AVSpeechSynthesisVoice] {
        AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.hasPrefix("en") }
            .filter { !$0.voiceTraits.contains(.isNoveltyVoice) && !$0.identifier.lowercased().contains("eloquence") }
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

    /// 「拡張」以上の自然な声が入っているか
    static var hasNaturalVoice: Bool {
        englishVoices().contains { $0.quality == .premium || $0.quality == .enhanced }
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
    @AppStorage(AppSettings.translationQualityKey) private var translationHighQuality = false

    private let voices = AppSettings.englishVoices()
    @State private var sampler = AVSpeechSynthesizer()

    /// 声の見本を読む
    private func preview(_ v: AVSpeechSynthesisVoice?) {
        sampler.stopSpeaking(at: .immediate)
        let u = AVSpeechUtterance(string: "This is how I sound when I read the paper aloud for you.")
        u.voice = v
        u.rate = Float(rate)
        sampler.speak(u)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if !AppSettings.hasNaturalVoice {
                        Label("いま入っている英語の声は「標準」だけです。下の手順で「拡張」か「プレミアム」の声を入れると、ずっと自然になります。", systemImage: "exclamationmark.circle")
                            .font(.footnote).foregroundStyle(.orange)
                    }
                    Picker("声", selection: $voiceID) {
                        Text("おまかせ（いちばん高品質な声）").tag("")
                        ForEach(voices, id: \.identifier) { v in
                            Text("\(v.name)（\(v.language)・\(AppSettings.qualityLabel(v))）").tag(v.identifier)
                        }
                    }
                    .pickerStyle(.navigationLink)
                    VStack(alignment: .leading) {
                        Text("速さ \(String(format: "%.2f", rate / 0.5))倍")
                        Slider(value: $rate, in: 0.3...0.62, step: 0.01)
                    }
                    Button("この声を試しに聞く") { preview(AppSettings.selectedVoice()) }
                } header: {
                    Text("読み上げ")
                } footer: {
                    Text("自然な声の入れ方：設定アプリ →［アクセシビリティ］→［読み上げコンテンツ］→［声］→［英語］→ 好きな声（おすすめは Ava・Zoe・Evan・Nathan など）を開き、「プレミアム」または「拡張」の ⬇︎ をタップ。ダウンロード後にこのアプリを開き直すと、上の一覧に出てきます。")
                }
                if #available(iOS 26.4, *) {
                    Section {
                        Toggle("翻訳の質を優先する（遅くなります）", isOn: $translationHighQuality)
                    } header: {
                        Text("翻訳")
                    } footer: {
                        Text("オフ（おすすめ）は速さ優先です。オンにすると、まだ訳していない部分をより丁寧な（そのぶん時間のかかる）方法で訳します。")
                    }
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
            .onChange(of: voiceID) { _, _ in
                if speech.isPlaying { speech.settingsChanged() } else { preview(AppSettings.selectedVoice()) }
            }
            .onDisappear { sampler.stopSpeaking(at: .immediate) }
        }
    }
}
