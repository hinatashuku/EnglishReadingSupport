import SwiftUI
import UIKit
import GoogleMobileAds

// MARK: - 広告（Google AdMob）
//
// ・PDF などを読み込んでいる間に、全画面の広告（動画のこともある）を1回出す
// ・読む画面の下（再生ボタンの上）にバナー広告を出す
//
// いまは Google が用意している「テスト用の広告ID」を使っている（本物の広告は出ず、お金も発生しない）。
// AdMob に登録したら、下の ID を自分のものに置き換える（Info.plist の GADApplicationIdentifier も）。

enum AdConfig {
    /// 全画面広告（インタースティシャル）の広告ユニットID（テスト用）
    static let interstitialUnitID = "ca-app-pub-3940256099942544/4411468910"
    /// バナー広告の広告ユニットID（テスト用）
    static let bannerUnitID = "ca-app-pub-3940256099942544/2934735716"
}

@MainActor
final class AdManager: NSObject, FullScreenContentDelegate {
    static let shared = AdManager()

    private var interstitial: InterstitialAd?
    private var loading = false
    private var dismissWaiters: [CheckedContinuation<Void, Never>] = []

    private var started = false

    /// アプリ起動時に呼ぶ（2回目以降は何もしない）
    func startOnce() {
        guard !started else { return }
        started = true
        MobileAds.shared.start()
        preload()
    }

    /// 次に出す全画面広告を先に読み込んでおく
    func preload() {
        guard interstitial == nil, !loading else { return }
        loading = true
        Task {
            defer { loading = false }
            do {
                let ad = try await InterstitialAd.load(with: AdConfig.interstitialUnitID, request: Request())
                ad.fullScreenContentDelegate = self
                interstitial = ad
                NSLog("[Ads] interstitial loaded")
            } catch {
                NSLog("[Ads] interstitial load failed: %@", error.localizedDescription)
            }
        }
    }

    /// 全画面広告を出し、閉じられるまで待つ。読み込めていなければすぐ戻る
    func showInterstitialAndWait() async {
        guard let ad = interstitial else { NSLog("[Ads] interstitial not ready"); preload(); return }
        interstitial = nil
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            dismissWaiters.append(c)
            ad.present(from: nil)
        }
        preload()
    }

    private func finish() {
        let w = dismissWaiters; dismissWaiters = []
        for c in w { c.resume() }
    }

    nonisolated func adDidDismissFullScreenContent(_ ad: FullScreenPresentingAd) {
        Task { @MainActor in self.finish() }
    }

    nonisolated func ad(_ ad: FullScreenPresentingAd, didFailToPresentFullScreenContentWithError error: Error) {
        NSLog("[Ads] present failed: %@", error.localizedDescription)
        Task { @MainActor in self.finish() }
    }
}

/// バナー広告（高さ 50）
struct BannerAdView: UIViewRepresentable {
    func makeUIView(context: Context) -> BannerView {
        let v = BannerView(adSize: AdSizeBanner)
        v.adUnitID = AdConfig.bannerUnitID
        v.load(Request())
        return v
    }
    func updateUIView(_ uiView: BannerView, context: Context) {}
}
