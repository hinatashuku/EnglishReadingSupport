import Foundation
import AVFoundation
import MediaPlayer
import UIKit

// MARK: - 読み上げ
//
// iPhone に入っている英語の音声（AVSpeechSynthesizer）で1文ずつ読み上げる。
// 次の文を少し先まで予約しておくことで、文と文の間が途切れにくくなる。
// 「いま読んでいる文」の番号（current）が変わると、画面がその文へスクロールする。

@MainActor
final class SpeechController: NSObject, ObservableObject {
    @Published private(set) var current: Int = 0
    @Published private(set) var isPlaying = false

    private let synth = AVSpeechSynthesizer()
    private var texts: [String] = []
    private var queued: [(AVSpeechUtterance, Int)] = []   // 予約済みの発話と、その文番号
    private var nextToQueue = 0
    private var paused = false
    var title: String = ""

    override init() {
        super.init()
        synth.delegate = self
        setupRemoteCommands()
    }

    var count: Int { texts.count }

    func load(texts: [String], start: Int, title: String) {
        stop()
        self.texts = texts
        self.title = title
        current = min(max(0, start), max(0, texts.count - 1))
    }

    // MARK: 操作

    func play(from i: Int) {
        guard !texts.isEmpty else { return }
        cancelAll()
        current = min(max(0, i), texts.count - 1)
        nextToQueue = current
        isPlaying = true
        paused = false
        activateAudio()
        fillQueue()
        updateNowPlaying()
    }

    func toggle() {
        if isPlaying {
            synth.pauseSpeaking(at: .word)
            isPlaying = false
            paused = true
            UIApplication.shared.isIdleTimerDisabled = false
            updateNowPlaying()
        } else if paused && synth.isPaused {
            synth.continueSpeaking()
            isPlaying = true
            paused = false
            UIApplication.shared.isIdleTimerDisabled = true
            updateNowPlaying()
        } else {
            play(from: current)
        }
    }

    func stop() {
        cancelAll()
        isPlaying = false
        paused = false
        UIApplication.shared.isIdleTimerDisabled = false
    }

    func next() { move(to: current + 1) }
    func previous() { move(to: current - 1) }

    /// 再生中ならその文から読み直し、停止中なら位置だけ動かす
    func move(to i: Int) {
        guard !texts.isEmpty else { return }
        let target = min(max(0, i), texts.count - 1)
        if isPlaying { play(from: target) } else { stop(); current = target }
    }

    /// 速さや声を変えたとき、いまの文から読み直す
    func settingsChanged() {
        if isPlaying { play(from: current) }
    }

    // MARK: 内部

    private func cancelAll() {
        queued.removeAll()
        if synth.isSpeaking || synth.isPaused { synth.stopSpeaking(at: .immediate) }
    }

    private func fillQueue() {
        while queued.count < 3 && nextToQueue < texts.count {
            let text = texts[nextToQueue]
            if !text.isEmpty {
                let u = makeUtterance(text)
                queued.append((u, nextToQueue))
                synth.speak(u)
            }
            nextToQueue += 1
        }
        if queued.isEmpty && nextToQueue >= texts.count {
            isPlaying = false
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }

    private func makeUtterance(_ text: String) -> AVSpeechUtterance {
        let u = AVSpeechUtterance(string: text)
        let defaults = UserDefaults.standard
        let rate = defaults.object(forKey: AppSettings.rateKey) as? Double ?? AppSettings.defaultRate
        u.rate = Float(rate)
        u.voice = AppSettings.selectedVoice()
        u.postUtteranceDelay = 0.05
        return u
    }

    private func activateAudio() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .spokenAudio)
        try? session.setActive(true)
        UIApplication.shared.isIdleTimerDisabled = true   // 読み上げ中は画面を消さない
    }

    fileprivate func didStart(_ u: AVSpeechUtterance) {
        if let item = queued.first(where: { $0.0 === u }) { current = item.1 }
    }

    fileprivate func didFinish(_ u: AVSpeechUtterance) {
        guard let k = queued.firstIndex(where: { $0.0 === u }) else { return }
        queued.remove(at: k)
        if isPlaying { fillQueue() }
    }

    // MARK: ロック画面・イヤホンからの操作

    private func setupRemoteCommands() {
        let cc = MPRemoteCommandCenter.shared()
        cc.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in if self?.isPlaying == false { self?.toggle() } }
            return .success
        }
        cc.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in if self?.isPlaying == true { self?.toggle() } }
            return .success
        }
        cc.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.toggle() }
            return .success
        }
        cc.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.next() }
            return .success
        }
        cc.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.previous() }
            return .success
        }
    }

    private func updateNowPlaying() {
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: title,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0
        ]
    }
}

extension SpeechController: AVSpeechSynthesizerDelegate {
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        let ref = UtteranceRef(utterance)
        Task { @MainActor in self.didStart(ref.u) }
    }
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let ref = UtteranceRef(utterance)
        Task { @MainActor in self.didFinish(ref.u) }
    }
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        let ref = UtteranceRef(utterance)
        Task { @MainActor in self.didFinish(ref.u) }
    }
}

/// 発話オブジェクトをメインスレッドへ渡すための入れ物
private final class UtteranceRef: @unchecked Sendable {
    let u: AVSpeechUtterance
    init(_ u: AVSpeechUtterance) { self.u = u }
}
