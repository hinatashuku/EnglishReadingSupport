import Foundation

// MARK: - 読み込み（PDF・テキスト・URL）
//
// どの入力も最後は「ブロックの並び」にして ReaderDocument を作る。

enum ImportError: LocalizedError {
    case empty, badURL, http(Int)
    var errorDescription: String? {
        switch self {
        case .empty: return "英文が見つかりませんでした"
        case .badURL: return "URLが正しくありません"
        case .http(let code): return "ページを取得できませんでした（HTTP \(code)）"
        }
    }
}

enum Importer {

    /// テキスト（貼り付け・.txt）から
    static func fromText(_ text: String, title: String?, source: String, id: UUID = UUID()) throws -> ReaderDocument {
        let blocks = TextProcessing.blocks(fromText: text)
        if blocks.isEmpty { throw ImportError.empty }
        let t = title ?? blocks.first.map { String($0.text.prefix(60)) } ?? "無題"
        return ReaderDocument(id: id, title: t, source: source, createdAt: Date(), blocks: blocks)
    }

    /// PDF ファイルから（図の画像は文書フォルダに保存）
    static func fromPDF(url: URL, displayName: String, progress: @escaping (String) -> Void) async throws -> ReaderDocument {
        let id = UUID()
        let dir = DocumentStore.folder(for: id)
        // Web版と同じ pdf.js で文字を取り出す（失敗したら PDFKit で取り出す）
        progress("PDFの文字を読み取り中…")
        let jsPages = await PDFJSText.extract(url: url)
        let (title, blocks) = try PaperPDFParser.parse(url: url, figureDir: dir, jsPages: jsPages, progress: progress)
        if blocks.isEmpty { throw ImportError.empty }
        return ReaderDocument(id: id, title: title ?? displayName, source: displayName, createdAt: Date(), blocks: blocks)
    }

    /// URL から。PDF ならPDFとして、Webページなら本文を取り出す
    static func fromURL(_ string: String, progress: @escaping (String) -> Void) async throws -> ReaderDocument {
        var s = string.trimmed
        if !s.lowercased().hasPrefix("http") { s = "https://" + s }
        // arXiv の概要ページは PDF に読み替える
        if let m = s.reGroups(#"^https?://(?:www\.)?arxiv\.org/abs/([^?#]+)"#) { s = "https://arxiv.org/pdf/" + m[1] }
        guard let url = URL(string: s) else { throw ImportError.badURL }
        progress("ページを取得中…")
        var req = URLRequest(url: url)
        req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1", forHTTPHeaderField: "User-Agent")
        let (data, resp) = try await URLSession.shared.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { throw ImportError.http(http.statusCode) }
        let mime = (resp as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type")?.lowercased() ?? ""
        let isPDF = mime.contains("pdf") || data.prefix(5) == Data("%PDF-".utf8)
        if isPDF {
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
            try data.write(to: tmp)
            defer { try? FileManager.default.removeItem(at: tmp) }
            return try await fromPDF(url: tmp, displayName: url.lastPathComponent, progress: progress)
        }
        let html = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
        let (title, blocks) = HTMLExtractor.extract(html)
        if blocks.isEmpty { throw ImportError.empty }
        return ReaderDocument(id: UUID(), title: title ?? url.host ?? "Webページ", source: url.absoluteString,
                              createdAt: Date(), blocks: TextProcessing.prepare(blocks))
    }
}

// MARK: - Webページから本文を取り出す（簡易版）
//
// <article> か <main> があればその中だけを見る。見出し（h1〜h4）と段落（p, li, blockquote）を拾い、
// メニューやボタンのような短い項目は捨てる。

enum HTMLExtractor {

    static func extract(_ input: String) -> (String?, [Block]) {
        var html = input
        let title = html.reGroups(#"(?is)<title[^>]*>(.*?)</title>"#).map { decode(stripTags($0[1])).trimmed }
        for tag in ["script", "style", "noscript", "svg", "nav", "header", "footer", "aside", "form", "button", "figure"] {
            html = html.reReplace("(?is)<\(tag)\\b[^>]*>.*?</\(tag)>", " ")
        }
        html = html.reReplace(#"(?s)<!--.*?-->"#, " ")
        if let a = html.reGroups(#"(?is)<article\b[^>]*>(.*)</article>"#) { html = a[1] }
        else if let m = html.reGroups(#"(?is)<main\b[^>]*>(.*)</main>"#) { html = m[1] }

        var blocks: [Block] = []
        var inRefs = false
        let ns = html as NSString
        let re = regex(#"(?is)<(h[1-4]|p|li|blockquote|pre)\b[^>]*>(.*?)</\1>"#)
        for m in re.matches(in: html, range: html.nsRange) {
            let tag = ns.substring(with: m.range(at: 1)).lowercased()
            var inner = ns.substring(with: m.range(at: 2))
            inner = inner.reReplace(#"(?i)<br\s*/?>"#, "\n")
            var text = decode(stripTags(inner))
            text = text.components(separatedBy: "\n").map { $0.reReplace(#"[ \t ]+"#, " ").trimmed }
                .filter { !$0.isEmpty }.joined(separator: "\n")
            if text.isEmpty { continue }
            if tag.hasPrefix("h") {
                if text.count > 150 { continue }
                inRefs = text.reMatch(#"(?i)^(\d+\.?\s+)?(References|Bibliography|Notes)\s*$"#)
                blocks.append(Block(id: 0, kind: .heading, text: text, sentences: [Sentence(text: text)]))
            } else {
                // 短すぎる項目（メニュー・ボタン類）は捨てる
                let minLen = tag == "li" ? 40 : 20
                if text.count < minLen && !text.reMatch(#"[.!?]$"#) { continue }
                var b = Block(id: 0, kind: .paragraph, text: text, sentences: TextProcessing.splitParagraphSentences(text))
                b.isReference = inRefs
                blocks.append(b)
            }
        }
        // 本文が1つもない見出しの連続は意味がないので、段落がなければ空にする
        if !blocks.contains(where: { $0.kind == .paragraph }) { return (title, []) }
        // 先頭の見出しの前にある見出し以外の短いゴミは残してよい（実害が小さいため）
        return (title?.isEmpty == true ? nil : title, blocks)
    }

    static func stripTags(_ s: String) -> String {
        s.reReplace(#"(?s)<[^>]+>"#, "")
    }

    static func decode(_ s: String) -> String {
        var out = s
        let named = ["&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#39;": "'", "&apos;": "'",
                     "&nbsp;": " ", "&ndash;": "–", "&mdash;": "—", "&lsquo;": "‘", "&rsquo;": "’",
                     "&ldquo;": "“", "&rdquo;": "”", "&hellip;": "…", "&shy;": ""]
        out = out.reReplace(#"&#(x?[0-9A-Fa-f]+);"#) { m in
            let body = String(m.dropFirst(2).dropLast())
            let value = body.lowercased().hasPrefix("x") ? UInt32(body.dropFirst(), radix: 16) : UInt32(body)
            if let v = value, let scalar = Unicode.Scalar(v) { return String(Character(scalar)) }
            return m
        }
        for (k, v) in named { out = out.replacingOccurrences(of: k, with: v) }
        return out
    }
}
