import UIKit

// MARK: - 書き出し（対訳PDF・テキスト）
//
// 読んでいる文書を「英1文 → 日1文」の対訳のまま、ファイルに書き出す。
//   ・PDF  : A4。見出し・図表も入れる。印刷や、他のアプリでの閲覧向け
//   ・テキスト : 見出しに # を付けた Markdown 風のテキスト。メモアプリなどに貼る向け
// まだ訳していない部分は英文だけを書き出す。
// 作ったファイルは一時フォルダに置き、共有シート（AirDrop・ファイルに保存など）で渡す。

@MainActor
enum Exporter {

    /// 英文と訳の組（表示と同じ単位）
    struct Pair {
        var en: String
        var ja: String?
    }

    /// ブロックを対訳の組に分ける。訳があれば訳の組（TransGroup）ごと、なければ1文ずつ
    static func pairs(of b: Block) -> [Pair] {
        func english(_ from: Int, _ to: Int) -> String {
            var out = ""
            for si in from..<min(to, b.sentences.count) {
                let s = b.sentences[si]
                if si > from { out += s.br ? "\n" : " " }
                out += s.text
            }
            return out
        }
        if let groups = b.groups, groups.reduce(0, { $0 + $1.count }) == b.sentences.count {
            var result: [Pair] = []
            var i = 0
            for g in groups {
                result.append(Pair(en: english(i, i + g.count), ja: g.ja.isEmpty ? nil : g.ja))
                i += g.count
            }
            return result
        }
        if b.sentences.isEmpty { return b.text.isEmpty ? [] : [Pair(en: b.text, ja: nil)] }
        return b.sentences.indices.map { Pair(en: english($0, $0 + 1), ja: nil) }
    }

    /// 見出し・タイトルの訳（訳の組をつなげたもの）
    private static func headingJa(_ b: Block) -> String? {
        guard let g = b.groups else { return nil }
        let ja = g.map(\.ja).joined()
        return ja.isEmpty ? nil : ja
    }

    /// ファイル名に使えない文字を除いた名前
    private static func fileBaseName(_ title: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\?%*|\"<>:\n\r\t")
        let cleaned = title.components(separatedBy: bad).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        let short = String(cleaned.prefix(60))
        return short.isEmpty ? "対訳" : "\(short)（対訳）"
    }

    private static func tempURL(_ title: String, ext: String) -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("export", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent(fileBaseName(title)).appendingPathExtension(ext)
    }

    // MARK: テキスト

    static func text(doc: ReaderDocument) -> URL? {
        var lines: [String] = []
        for b in doc.blocks {
            switch b.kind {
            case .title:
                lines.append("# " + b.text)
                if let ja = headingJa(b) { lines.append(ja) }
            case .heading:
                lines.append("## " + b.text)
                if let ja = headingJa(b) { lines.append(ja) }
            case .figure:
                lines.append(b.isEquation ? "［数式］" : (b.isTable ? "［表］" : "［図］"))
                for p in pairs(of: b) {
                    lines.append(p.en)
                    if let ja = p.ja { lines.append(ja) }
                }
            case .paragraph:
                for p in pairs(of: b) {
                    lines.append(p.en)
                    if let ja = p.ja { lines.append(ja) }
                }
            }
            lines.append("")   // ブロックの区切りは空行
        }
        let url = tempURL(doc.title, ext: "txt")
        do {
            try lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
            return url
        } catch {
            return nil
        }
    }

    // MARK: PDF

    // A4（ポイント単位）と余白
    private static let pageRect = CGRect(x: 0, y: 0, width: 595.2, height: 841.8)
    private static let margin: CGFloat = 50
    private static var contentSize: CGSize {
        CGSize(width: pageRect.width - margin * 2, height: pageRect.height - margin * 2 - 16) // 下の16はページ番号の分
    }

    /// 対訳の文章を、PDFに流し込む「装飾つき文字列」にする
    static func attributedText(doc: ReaderDocument, folder: URL) -> NSAttributedString {
        let out = NSMutableAttributedString()

        func style(before: CGFloat, after: CGFloat = 0, line: CGFloat = 2) -> NSParagraphStyle {
            let p = NSMutableParagraphStyle()
            p.paragraphSpacingBefore = before
            p.paragraphSpacing = after
            p.lineSpacing = line
            p.lineBreakMode = .byWordWrapping
            return p
        }
        func add(_ s: String, font: UIFont, color: UIColor = .black, para: NSParagraphStyle) {
            out.append(NSAttributedString(string: s + "\n", attributes: [
                .font: font, .foregroundColor: color, .paragraphStyle: para,
            ]))
        }
        let jaColor = UIColor(white: 0.35, alpha: 1)
        let body = UIFont.systemFont(ofSize: 10.5)
        let jaFont = UIFont.systemFont(ofSize: 9.5)

        for b in doc.blocks {
            switch b.kind {
            case .title:
                add(b.text, font: .boldSystemFont(ofSize: 18), para: style(before: 0, after: 2))
                if let ja = headingJa(b) { add(ja, font: .systemFont(ofSize: 12), color: jaColor, para: style(before: 0)) }
            case .heading:
                add(b.text, font: .systemFont(ofSize: 13, weight: .semibold), para: style(before: 16))
                if let ja = headingJa(b) { add(ja, font: .systemFont(ofSize: 10.5, weight: .medium), color: jaColor, para: style(before: 0)) }
            case .figure:
                if let file = b.figureFile,
                   let img = UIImage(contentsOfFile: folder.appendingPathComponent(file).path) {
                    // ページに収まるよう縮める（横は本文の幅、縦はページの6割まで）
                    // 数式は PDF 上の元の大きさ程度に
                    let maxW = b.isEquation ? min(contentSize.width, CGFloat(max(b.equationWidth ?? 0, 40)) * 1.1) : contentSize.width
                    let maxH = contentSize.height * 0.6
                    let scale = min(maxW / img.size.width, maxH / img.size.height, 1)
                    let att = NSTextAttachment()
                    att.image = img
                    att.bounds = CGRect(x: 0, y: 0, width: img.size.width * scale, height: img.size.height * scale)
                    let p = style(before: b.isEquation ? 4 : 10)
                    out.append(NSAttributedString(attachment: att))
                    out.append(NSAttributedString(string: "\n", attributes: [.paragraphStyle: p]))
                    out.addAttribute(.paragraphStyle, value: p,
                                     range: NSRange(location: out.length - 2, length: 2))
                }
                for p in pairs(of: b) {
                    add(p.en, font: .systemFont(ofSize: 9), color: .darkGray, para: style(before: 3))
                    if let ja = p.ja { add(ja, font: .systemFont(ofSize: 8.5), color: jaColor, para: style(before: 1)) }
                }
            case .paragraph:
                var first = true
                for p in pairs(of: b) {
                    if b.isReference {
                        // 参考文献：小さめの文字で、1件ずつ。訳はタイトルのみ（題：…）
                        add(p.en, font: .systemFont(ofSize: 8.5), color: .darkGray, para: style(before: 4))
                        if let ja = p.ja { add(ja, font: .systemFont(ofSize: 8), color: jaColor, para: style(before: 1)) }
                        continue
                    }
                    add(p.en, font: body, color: .black, para: style(before: first ? 10 : 5))
                    if let ja = p.ja { add(ja, font: jaFont, color: jaColor, para: style(before: 1)) }
                    first = false
                }
            }
        }
        return out
    }

    /// 対訳PDFを作って、そのファイルの場所を返す
    static func pdf(doc: ReaderDocument, folder: URL) -> URL? {
        let text = attributedText(doc: doc, folder: folder)

        // 文字のレイアウト（TextKit）。1ページ = 1つの枠（テキストコンテナ）として、全文が入るまで枠を足していく
        let storage = NSTextStorage(attributedString: text)
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        var containers: [NSTextContainer] = []
        while containers.count < 3000 {
            let c = NSTextContainer(size: contentSize)
            c.lineFragmentPadding = 0
            layout.addTextContainer(c)
            let range = layout.glyphRange(for: c)
            if range.length == 0 {
                // これ以上入らない（空のページ）なら止める
                layout.removeTextContainer(at: layout.textContainers.count - 1)
                break
            }
            containers.append(c)
            if NSMaxRange(range) >= layout.numberOfGlyphs { break }
        }

        let format = UIGraphicsPDFRendererFormat()
        format.documentInfo = [
            kCGPDFContextTitle as String: doc.title,
            kCGPDFContextCreator as String: "英文リーダー",
        ]
        let renderer = UIGraphicsPDFRenderer(bounds: pageRect, format: format)
        let url = tempURL(doc.title, ext: "pdf")
        let numberAttrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 8), .foregroundColor: UIColor.gray,
        ]
        do {
            try renderer.writePDF(to: url) { ctx in
                for (i, c) in containers.enumerated() {
                    ctx.beginPage()
                    let range = layout.glyphRange(for: c)
                    let origin = CGPoint(x: margin, y: margin)
                    layout.drawBackground(forGlyphRange: range, at: origin)
                    layout.drawGlyphs(forGlyphRange: range, at: origin)
                    // ページ番号（下中央）
                    let num = NSAttributedString(string: "\(i + 1) / \(containers.count)", attributes: numberAttrs)
                    let size = num.size()
                    num.draw(at: CGPoint(x: (pageRect.width - size.width) / 2,
                                         y: pageRect.height - margin + 10))
                }
            }
            return url
        } catch {
            return nil
        }
    }
}
