import Foundation
import WebKit

// MARK: - Web版と同じ pdf.js で PDF の文字を取り出す
//
// iPhone 標準の PDF 部品（PDFKit）は、PDF によって
//   ・文字の位置が数文字ぶんずれる
//   ・単語の間の空白がなくなる（"SARinterferometryusing…"）
//   ・太字かどうか・文字の大きさが分からない
// ことがある。Web版は pdf.js（Firefox の PDF 表示部品）で文字を取り出していて、これらが起きない。
// そこでアプリにも同じ pdf.js を入れ、画面に出さない WebView の中で動かして、
// 「文字列・位置・幅・大きさ・太字/斜体」を受け取る。ネット接続は不要。

struct JSTextItem: Decodable {
    let s: String
    let x: Double, y: Double, w: Double
    let size: Double
    let b: Bool, i: Bool
}

struct JSTextPage: Decodable {
    let items: [JSTextItem]
}

@MainActor
final class PDFJSText: NSObject, WKNavigationDelegate {
    static let shared = PDFJSText()

    private var web: WKWebView?
    private var loaded = false
    private var waiters: [CheckedContinuation<Void, Error>] = []

    /// PDF の全ページの文字を取り出す。うまくいかなければ nil（そのときは PDFKit で読む）
    static func extract(url: URL) async -> [JSTextPage]? {
        do {
            return try await shared.run(url: url)
        } catch {
            print("pdf.js extraction failed: \(error)")
            return nil
        }
    }

    private func run(url: URL) async throws -> [JSTextPage] {
        let web = try await prepare()
        let b64 = try Data(contentsOf: url).base64EncodedString()
        let result = try await web.callAsyncJavaScript("return await extractAll(b64);",
                                                       arguments: ["b64": b64], contentWorld: .page)
        guard let json = result as? String else {
            throw NSError(domain: "EnglishReader", code: 2, userInfo: [NSLocalizedDescriptionKey: "pdf.js の結果を読めませんでした"])
        }
        return try JSONDecoder().decode([JSTextPage].self, from: Data(json.utf8))
    }

    private func prepare() async throws -> WKWebView {
        if let web, loaded { return web }
        if web == nil {
            guard let html = Bundle.main.url(forResource: "pdfjs", withExtension: "html") else {
                throw NSError(domain: "EnglishReader", code: 3, userInfo: [NSLocalizedDescriptionKey: "pdfjs.html がありません"])
            }
            let w = WKWebView(frame: CGRect(x: 0, y: 0, width: 10, height: 10), configuration: WKWebViewConfiguration())
            w.navigationDelegate = self
            web = w
            w.loadFileURL(html, allowingReadAccessTo: html.deletingLastPathComponent())
        }
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in waiters.append(c) }
        return web!
    }

    nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task { @MainActor in
            self.loaded = true
            let w = self.waiters; self.waiters = []
            for c in w { c.resume() }
        }
    }

    nonisolated func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        Task { @MainActor in self.failAll(error) }
    }

    nonisolated func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        Task { @MainActor in self.failAll(error) }
    }

    nonisolated func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        // メモリ不足などで WebView が落ちたら、次回作り直す
        Task { @MainActor in self.web = nil; self.loaded = false }
    }

    private func failAll(_ error: Error) {
        web = nil; loaded = false
        let w = waiters; waiters = []
        for c in w { c.resume(throwing: error) }
    }
}
