import Foundation
import PDFKit
import UIKit

// MARK: - 論文PDFの構造解析
//
// Web版（improve-readability ブランチ）で評価の高かった処理を、PDFKit で書き直したもの。
//  1. 1文字ずつ位置・大きさ・太字かどうかを取り出す
//  2. 同じ高さの文字を「行」にまとめる（二段組の溝で行を分ける）
//  3. 二段組を「左の段 → 右の段」の順に並べ替える
//  4. ヘッダー・フッター・ページ番号・数式・脚注を除き、見出しと段落を判定する
//  5. 「Fig. 1.」「Table 2」などのキャプションから図表の領域を推定し、画像として切り出す

final class PLine {
    var text: String
    var x0: CGFloat, x1: CGFloat, top: CGFloat, bottom: CGFloat
    var size: CGFloat
    var bold: Bool, italic: Bool
    var isolated = false
    var col = ""
    var capOf: PFig? = nil
    var capStart = false
    var inFig = false

    init(text: String, x0: CGFloat, x1: CGFloat, top: CGFloat, bottom: CGFloat, size: CGFloat, bold: Bool, italic: Bool) {
        self.text = text; self.x0 = x0; self.x1 = x1; self.top = top; self.bottom = bottom
        self.size = size; self.bold = bold; self.italic = italic
    }
}

final class PFig {
    var isTable: Bool
    var page: Int
    var x0: CGFloat, x1: CGFloat, top: CGFloat, bottom: CGFloat
    var caption: String
    var imageFile: String? = nil
    init(isTable: Bool, page: Int, x0: CGFloat, x1: CGFloat, top: CGFloat, bottom: CGFloat, caption: String) {
        self.isTable = isTable; self.page = page; self.x0 = x0; self.x1 = x1
        self.top = top; self.bottom = bottom; self.caption = caption
    }
}

struct PPage {
    var lines: [PLine]
    var w: CGFloat
    var h: CGFloat
}

private struct Run {
    var str: String
    var x: CGFloat, y: CGFloat, w: CGFloat
    var size: CGFloat
    var bold: Bool, italic: Bool
    var isSpace: Bool
}

private final class Cluster {
    var y: CGFloat
    var size: CGFloat
    var items: [Run]
    init(y: CGFloat, size: CGFloat, items: [Run]) { self.y = y; self.size = size; self.items = items }
}

enum PaperPDFParser {

    static let bracketCite = #"\s*\[\s*\d{1,3}(?:\s*[,–—-]\s*\d{1,3})*\s*\]"#
    static let captionRe = #"(?i)^(Fig(?:ure)?s?\.?|Table|Scheme|Chart|Listing|Algorithm|Supplementary\s+Fig)\s*\.?\s*[0-9IVX]+\s*[.:|]?"#
    static let pageNumRe = #"(?i)^\s*(?:page\s*)?[0-9]{1,4}(?:\s*(?:of|/)\s*[0-9]{1,4})?\s*$"#
    static let eqNumEnd = #"\(\s*[A-Z]?\.?\d{1,3}[a-z]?\s*\)\s*$"#
    static let sectionRe = #"^(?:(?:\d{1,2}(?:\.\d{1,2})*\.?)|[IVX]{1,4}\.?|[A-H]\.)\s+[A-Z]"#
    static let copyrightRe = #"(?i)(?:©|Ó|\(c\))\s*\d{4}|All rights reserved|Contents lists available at|journal homepage"#
    static let refsHead = #"(?i)^(?:\d{1,2}\.?\s+)?(References|Bibliography|Works\s+Cited)\b\.?\s*$"#
    static let sectionWordRe = #"(?i)^(Abstract|Introduction|Conclusions?|References|Acknowledg\w*|Appendix|Related\s+Works?|Methods?|Results|Discussion|Background|Bibliography)\b"#
    static let supCite = #"^[\d,–\-\s*†‡§]+$"#
    static let figCap = #"(?i)^(Fig(?:ure)?s?\.?|Scheme|Chart|Plate)\s*[0-9IVX]+[a-z]?\s*[.:|]"#
    static let tabCap = #"(?i)^Table\s*[0-9IVX]+[a-z]?\s*([.:|]|$)"#
    static let mathChars: Set<Character> = Set(
        "=+−-×·*/<>≤≥≈≃≅≠∼∝±∓∑∏∫∮∂∇√∞∈∉⊂⊆∪∩∀∃→←↔⇒⇔≡⟨⟩|‖{}^_" +
        "λμσπθαβγδεζηκνξρτφχψωΓΔΘΛΞΠΣΦΨΩ" +
        "⋅∘⊙⊗⊕⊖⁎∗†‡¹²³⁴ⁿ⁰₀₁₂₃₄°′″ℓℏ∆" +
        "¼ðÞ")

    // MARK: 入口

    /// PDF を解析してブロック列を返す。図の画像は figureDir に保存する。
    /// 論文として読めなかった場合は、ページの文字列を整形したテキストから作る。
    static func parse(url: URL, figureDir: URL, progress: @escaping (String) -> Void) throws -> (title: String?, blocks: [Block]) {
        guard let doc = PDFDocument(url: url) else {
            throw NSError(domain: "EnglishReader", code: 1, userInfo: [NSLocalizedDescriptionKey: "PDFを開けませんでした"])
        }
        var pages: [PPage] = []
        for p in 0..<doc.pageCount {
            progress("PDFを解析中… \(p + 1) / \(doc.pageCount)")
            guard let page = doc.page(at: p) else { continue }
            pages.append(extractPageLines(page))
        }
        let bodySize = paperBodySize(pages)
        let repeated = paperRepeatedEdges(pages)
        var figs: [PFig] = []
        for (k, pg) in pages.enumerated() {
            figs.append(contentsOf: detectFigures(pg, bodySize: bodySize, repeated: repeated, pageNo: k))
        }
        if !figs.isEmpty {
            progress("図を切り出し中…")
            renderFigures(doc: doc, figs: figs, dir: figureDir)
        }
        var (title, blocks) = buildPaperDoc(pages, bodySize: bodySize, repeated: repeated)
        blocks = placeFiguresAfterMention(blocks)
        if !blocks.contains(where: { $0.kind == .paragraph }) {
            // 論文の形をしていない PDF：テキストを取り出して整形する
            let raw = (0..<doc.pageCount).compactMap { doc.page(at: $0)?.string }.joined(separator: "\n\n")
            blocks = TextProcessing.blocks(fromText: TextProcessing.cleanupText(raw))
            title = nil
        }
        return (title, TextProcessing.prepare(blocks))
    }

    // MARK: 1ページの文字 → 行

    static func fontStyle(_ font: UIFont?) -> (bold: Bool, italic: Bool) {
        guard let font else { return (false, false) }
        let name = font.fontName.reReplace(#"^[A-Z]{6}\+"#, "")
        let traits = font.fontDescriptor.symbolicTraits
        let bold = name.reMatch(#"(?i)bold|black|heavy|semibold|demi"#)
            || name.reMatch(#"[-,](B|Bd|BI|BIt|SB|Sb|Hv|Medi)$"#) || traits.contains(.traitBold)
        let italic = name.reMatch(#"(?i)italic|oblique"#)
            || name.reMatch(#"[-,](I|It|BI|BIt|Ita)$"#) || traits.contains(.traitItalic)
        return (bold, italic)
    }

    static func extractPageLines(_ page: PDFPage) -> PPage {
        let box = page.bounds(for: .mediaBox)
        let pageW = box.width, pageH = box.height
        let str = page.string ?? ""
        let ns = str as NSString
        let attr = page.attributedString
        let attrOK = attr != nil && attr!.length == ns.length

        var runs: [Run] = []
        var i = 0
        while i < ns.length {
            let r = ns.rangeOfComposedCharacterSequence(at: i)
            defer { i = r.location + r.length }
            let ch = ns.substring(with: r)
            if ch == "\n" || ch == "\r" { continue }
            let rect = page.characterBounds(at: r.location)
            if rect.isNull || rect.isInfinite || (rect.width <= 0 && rect.height <= 0) { continue }
            let isSpace = ch.trimmingCharacters(in: .whitespaces).isEmpty
            var font: UIFont? = nil
            if attrOK { font = attr!.attribute(.font, at: r.location, effectiveRange: nil) as? UIFont }
            let size = font?.pointSize ?? rect.height
            if size <= 0 { continue }
            // 縦向きの文字（arXiv の透かしなど）は除く
            if !isSpace && rect.height > 0 && rect.width > rect.height * 2.5 && rect.width > size * 1.2 { continue }
            let st = fontStyle(font)
            runs.append(Run(str: ch, x: rect.minX - box.minX, y: rect.minY - box.minY, w: rect.width,
                            size: size, bold: st.bold, italic: st.italic, isSpace: isSpace))
        }

        // 高さ（y座標）でまとめる。PDF の座標は y が大きいほど上
        runs.sort { $0.y != $1.y ? $0.y > $1.y : $0.x < $1.x }
        var clusters: [Cluster] = []
        for r in runs {
            var target: Cluster? = nil
            var k = clusters.count - 1
            while k >= 0 {
                let c = clusters[k]
                let ref = max(c.size, r.size)
                if c.y - r.y > ref * 2.5 { break }
                if abs(r.y - c.y) <= max(2.5, ref * 0.45) { target = c; break }
                k -= 1
            }
            if let t = target {
                t.items.append(r)
                if !r.isSpace && r.size > t.size + 0.1 { t.size = r.size; t.y = r.y }
            } else if !r.isSpace {
                clusters.append(Cluster(y: r.y, size: r.size, items: [r]))
            }
        }

        // まとまり → 行。大きな横の隙間（段の間の溝）で分ける
        var lines: [PLine] = []
        for c in clusters {
            let items = c.items.sorted { $0.x < $1.x }
            var segs: [[Run]] = []
            var seg: [Run] = []
            var prev: Run? = nil
            for r in items {
                if !r.isSpace {
                    if let p = prev, r.x - (p.x + p.w) > max(10, c.size * 2.2) {
                        if !seg.isEmpty { segs.append(seg) }
                        seg = []
                    }
                    prev = r
                }
                seg.append(r)
            }
            if !seg.isEmpty { segs.append(seg) }
            for sg in segs {
                if let ln = segToLine(sg, cluster: c, pageH: pageH) { lines.append(ln) }
            }
        }
        return PPage(lines: lines, w: pageW, h: pageH)
    }

    private static func segToLine(_ seg: [Run], cluster: Cluster, pageH: CGFloat) -> PLine? {
        // 上付きの小さな数字（引用番号）を除く。1文字ずつなので、上付きの連続をまとめて判定する
        let kept = seg.filter { r in
            !(r.size < cluster.size * 0.82 && r.y - cluster.y > cluster.size * 0.15 && !r.isSpace
              && r.str.reMatch(supCite))
        }
        let nonSpace = kept.filter { !$0.isSpace }
        guard let first = nonSpace.first, let last = nonSpace.last else { return nil }

        var text = ""
        var prev: Run? = nil
        var sizeCount: [CGFloat: Int] = [:]
        var boldChars = 0, italicChars = 0, total = 0
        for r in kept {
            if r.isSpace {
                if !text.isEmpty && !text.hasSuffix(" ") { text += " " }
                continue
            }
            if let p = prev {
                let gap = r.x - (p.x + p.w)
                if gap > max(1, cluster.size * 0.15) && !text.hasSuffix(" ") { text += " " }
            }
            text += r.str
            let key = (r.size * 10).rounded() / 10
            sizeCount[key, default: 0] += 1
            if r.bold { boldChars += 1 }
            if r.italic { italicChars += 1 }
            total += 1
            prev = r
        }
        text = TextProcessing.normalizeChars(text).reReplace(#"\s+"#, " ").trimmed
        if text.isEmpty { return nil }
        var domSize = cluster.size, domN = -1
        for (s, n) in sizeCount where n > domN { domN = n; domSize = s }
        let yTop = pageH - cluster.y      // 上を原点にした座標へ
        return PLine(text: text, x0: first.x, x1: last.x + last.w,
                     top: yTop - domSize * 0.8, bottom: yTop + domSize * 0.25, size: domSize,
                     bold: total > 0 && Double(boldChars) / Double(total) > 0.6,
                     italic: total > 0 && Double(italicChars) / Double(total) > 0.6)
    }

    // MARK: 二段組の並べ替え

    static func orderLines(_ lines: [PLine], pageW: CGFloat) -> [PLine] {
        let mid = pageW / 2
        let sorted = lines.sorted { $0.top < $1.top }
        var segs: [[PLine]] = []
        var cur: [PLine] = []
        for ln in sorted {
            if ln.x0 < mid - 30 && ln.x1 > mid + 30 {     // 中央をまたぐ = 全幅の行
                if !cur.isEmpty { segs.append(cur); cur = [] }
                ln.col = "full"
                segs.append([ln])
            } else {
                ln.col = (ln.x0 + ln.x1) / 2 <= mid ? "L" : "R"
                cur.append(ln)
            }
        }
        if !cur.isEmpty { segs.append(cur) }
        var ordered: [PLine] = []
        for sg in segs {
            if sg.count == 1 && sg[0].col == "full" { ordered.append(sg[0]); continue }
            ordered.append(contentsOf: sg.filter { $0.col == "L" }.sorted { $0.top < $1.top })
            ordered.append(contentsOf: sg.filter { $0.col == "R" }.sorted { $0.top < $1.top })
        }
        return ordered
    }

    static func groupBlocks(_ ordered: [PLine]) -> [[PLine]] {
        var blocks: [[PLine]] = []
        var cur: [PLine] = []
        for ln in ordered {
            if let prev = cur.last {
                let lh = max(1, prev.bottom - prev.top)
                let gap = ln.top - prev.bottom
                if ln.col != prev.col || gap > lh * 1.8 || gap < -lh * 0.6 {
                    blocks.append(cur); cur = []
                }
            }
            cur.append(ln)
        }
        if !cur.isEmpty { blocks.append(cur) }
        for b in blocks where b.count == 1 { b[0].isolated = true }
        return blocks
    }

    // MARK: 文書全体の統計

    static func paperBodySize(_ pages: [PPage]) -> CGFloat {
        var count: [CGFloat: Int] = [:]
        for pg in pages { for ln in pg.lines { count[(ln.size * 10).rounded() / 10, default: 0] += ln.text.count } }
        return count.max { $0.value < $1.value }?.key ?? 10
    }

    static func edgeKey(_ t: String) -> String { t.reReplace(#"\d+"#, "#").trimmed.lowercased() }

    static func paperRepeatedEdges(_ pages: [PPage]) -> Set<String> {
        var seen: [String: Int] = [:]
        for pg in pages {
            var keys = Set<String>()
            for ln in pg.lines where ln.top < pg.h * 0.08 || ln.top > pg.h * 0.92 {
                let k = edgeKey(ln.text)
                if !k.isEmpty { keys.insert(k) }
            }
            for k in keys { seen[k, default: 0] += 1 }
        }
        let n = Double(max(1, pages.count))
        return Set(seen.filter { Double($0.value) >= max(2, n * 0.4) }.keys)
    }

    static func isHeaderFooter(_ ln: PLine, _ pg: PPage, _ repeated: Set<String>) -> Bool {
        if !(ln.top < pg.h * 0.08 || ln.top > pg.h * 0.92) { return false }
        if ln.text.reMatch(pageNumRe) { return true }
        return repeated.contains(edgeKey(ln.text))
    }

    // MARK: 図・表の検出
    //
    // キャプション（本文より小さい "Fig. 3." "Table 2" など）を手がかりに、
    // 図はキャプションの上、表はキャプションの下を図の領域とみなす。

    private struct Cap {
        var ln: PLine
        var isTable: Bool
        var capLines: [PLine] = []
        var capTop: CGFloat = 0, capBottom: CGFloat = 0
        var x0: CGFloat = 0, x1: CGFloat = 0
        var caption = ""
    }

    static func detectFigures(_ pg: PPage, bodySize: CGFloat, repeated: Set<String>, pageNo: Int) -> [PFig] {
        var figs: [PFig] = []
        let lines = pg.lines.filter { !isHeaderFooter($0, pg, repeated) }
        if lines.isEmpty { return figs }
        let mid = pg.w / 2
        let bodyLines = lines.filter { abs($0.size - bodySize) <= 0.6 && ($0.x1 - $0.x0) > pg.w * 0.12 }
        let base = bodyLines.isEmpty ? lines : bodyLines
        let left = base.map(\.x0).min()!, right = base.map(\.x1).max()!
        let headerBottom = pg.h * 0.075
        let sorted = lines.sorted { $0.top != $1.top ? $0.top < $1.top : $0.x0 < $1.x0 }

        var caps: [Cap] = []
        for ln in sorted {
            let isFig = ln.text.reMatch(figCap), isTab = ln.text.reMatch(tabCap)
            if !isFig && !isTab { continue }
            if ln.size > bodySize + 0.5 { continue }
            if ln.size > bodySize - 0.3 && !ln.bold && !(isTab && ln.text.count < 12) { continue }
            caps.append(Cap(ln: ln, isTable: !isFig))
        }
        if caps.isEmpty { return figs }
        var capLineSet = Set<ObjectIdentifier>()

        for ci in caps.indices {
            let c = caps[ci]
            var capLines = [c.ln]
            var last = c.ln
            for ln in sorted {
                if ln.top <= last.top + 0.5 || capLines.contains(where: { $0 === ln }) { continue }
                let lh = last.bottom - last.top
                if ln.top - last.bottom > lh * 0.9 { break }
                if abs(ln.size - c.ln.size) > 0.4 { continue }
                if ln.x0 > c.ln.x1 || ln.x1 < c.ln.x0 { continue }
                let sameRow = sorted.filter { abs($0.top - ln.top) < 1 }.count
                if c.isTable && sameRow > 1 { break }
                if abs(ln.x0 - c.ln.x0) > 12 && c.isTable { break }
                capLines.append(ln); last = ln
                if capLines.count >= 8 { break }
            }
            capLines.forEach { capLineSet.insert(ObjectIdentifier($0)) }
            let capX0 = capLines.map(\.x0).min()!, capX1 = capLines.map(\.x1).max()!
            var x0: CGFloat, x1: CGFloat
            if capX0 < mid - 10 && capX1 > mid + 10 { x0 = left; x1 = right }
            else if (capX0 + capX1) / 2 < mid { x0 = left; x1 = mid }
            else { x0 = mid; x1 = right }
            caps[ci].capLines = capLines
            caps[ci].capTop = capLines.map(\.top).min()!
            caps[ci].capBottom = capLines.map(\.bottom).max()!
            caps[ci].x0 = x0; caps[ci].x1 = x1
            caps[ci].caption = capLines.map(\.text).joined(separator: " ").reReplace(#"\s+"#, " ").trimmed
        }

        func overlapsX(_ ln: PLine, _ c: Cap) -> Bool { ln.x1 > c.x0 + 2 && ln.x0 < c.x1 - 2 }
        func isCapLine(_ ln: PLine) -> Bool { capLineSet.contains(ObjectIdentifier(ln)) }
        func isBody(_ ln: PLine) -> Bool {
            !isCapLine(ln) && abs(ln.size - bodySize) <= 0.6 && (ln.x1 - ln.x0) > pg.w * 0.2
        }
        func addFig(_ c: Cap, _ top: CGFloat, _ bottom: CGFloat, _ x0: CGFloat, _ x1: CGFloat) {
            if bottom - top < 20 { return }
            let fig = PFig(isTable: c.isTable, page: pageNo, x0: x0 - 2, x1: x1 + 2, top: top - 2, bottom: bottom, caption: c.caption)
            figs.append(fig)
            for (k, l) in c.capLines.enumerated() { l.capOf = fig; l.capStart = k == 0 }
        }

        // 1) 表：キャプションの下に続く「本文ではない行」
        for c in caps where c.isTable {
            var lastBottom = c.capBottom
            var rows: [PLine] = []
            for ln in sorted {
                if ln.top <= c.capBottom || !overlapsX(ln, c) || c.capLines.contains(where: { $0 === ln }) { continue }
                if isBody(ln) || isCapLine(ln) { break }
                if ln.top - lastBottom > max(18, (ln.bottom - ln.top) * 3) { break }
                rows.append(ln); lastBottom = max(lastBottom, ln.bottom)
            }
            if rows.isEmpty { continue }
            // 段をはみ出す広い表
            let tops = Array(Set(rows.map { $0.top.rounded() }))
            let extra = sorted.filter { ln in
                !rows.contains(where: { $0 === ln }) && !isBody(ln) && !isCapLine(ln)
                    && tops.contains(where: { abs($0 - ln.top) < 1.5 })
            }
            let matched = tops.filter { t in extra.contains(where: { abs(t - $0.top) < 1.5 }) }.count
            if Double(matched) >= Double(tops.count) * 0.6 { rows.append(contentsOf: extra) }
            addFig(c, c.capBottom + 3, rows.map(\.bottom).max()! + 2,
                   rows.map(\.x0).min()! - 2, rows.map(\.x1).max()! + 6)
        }
        let tables = figs

        // 2) 図：キャプションの上。上にある本文行・別のキャプション・表の下端まで
        for c in caps where !c.isTable {
            var top = headerBottom
            for ln in sorted {
                if ln.bottom >= c.capTop || !overlapsX(ln, c) { continue }
                if isBody(ln) || (isCapLine(ln) && !c.capLines.contains(where: { $0 === ln })) {
                    top = max(top, ln.bottom + 1)
                }
            }
            for t in tables where t.bottom < c.capTop && t.x1 > c.x0 && t.x0 < c.x1 { top = max(top, t.bottom + 1) }
            addFig(c, top, c.capTop - 2, c.x0, c.x1)
        }
        // 図の領域の中の文字（軸ラベル・表のセル）は本文から外す
        for ln in lines where ln.capOf == nil {
            let cy = (ln.top + ln.bottom) / 2, cx = (ln.x0 + ln.x1) / 2
            if figs.contains(where: { cy > $0.top && cy < $0.bottom && cx > $0.x0 && cx < $0.x1 }) { ln.inFig = true }
        }
        return figs
    }

    /// 図の領域をページから画像（JPEG）として切り出して保存する
    static func renderFigures(doc: PDFDocument, figs: [PFig], dir: URL) {
        let scale: CGFloat = 2
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for (n, f) in figs.enumerated() {
            guard let page = doc.page(at: f.page) else { continue }
            let box = page.bounds(for: .mediaBox)
            let x0 = max(0, f.x0), x1 = min(box.width, f.x1)
            let top = max(0, f.top), bottom = min(box.height, f.bottom)
            let w = x1 - x0, h = bottom - top
            if w < 5 || h < 5 { continue }
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = true
            let renderer = UIGraphicsImageRenderer(size: CGSize(width: w * scale, height: h * scale), format: format)
            let image = renderer.image { ctx in
                UIColor.white.setFill()
                ctx.fill(CGRect(x: 0, y: 0, width: w * scale, height: h * scale))
                let cg = ctx.cgContext
                cg.scaleBy(x: scale, y: scale)
                // PDF（下が原点）→ 画像（上が原点）。切り出す範囲の左上が (0,0) に来るようにする
                cg.translateBy(x: -x0 - box.minX, y: (box.height - top) + box.minY)
                cg.scaleBy(x: 1, y: -1)
                page.draw(with: .mediaBox, to: cg)
            }
            if let data = image.jpegData(compressionQuality: 0.85) {
                let name = "fig\(n).jpg"
                if (try? data.write(to: dir.appendingPathComponent(name))) != nil { f.imageFile = name }
            }
        }
    }

    // MARK: 行の分類（数式・断片・見出し）

    static func extractEqNums(_ text: String) -> [String] {
        var out: [String] = []
        for m in text.reAll(#"\(\s*[A-Z]?\.?\d{1,3}[a-z]?\s*\)"#) {
            let n = m.reReplace(#"[()\s]"#, "")
            if !out.contains(n) { out.append(n) }
        }
        return out
    }

    static func isFragment(_ text: String) -> Bool {
        let stripped = text.trimmed
        if stripped.isEmpty { return true }
        if stripped.contains("ffiffi") { return true }
        if stripped.reMatch(#"^\(?\d{4}[a-z]?(?:[,;]\s*\d{4}[a-z]?)*\)?[.,;:]?$"#) { return false }
        let reduced = stripped.reReplace(#"(?i)\b(sin|cos|tan|cot|sec|csc|sinh|cosh|tanh|exp|log|ln|lim|max|min|arg|det|sup|inf|mod|softmax|const)\b"#, "")
        if reduced.reMatch("[A-Za-z]{3,}") { return false }
        let compact = reduced.replacingOccurrences(of: " ", with: "")
        if compact.count <= 4 { return true }
        var n = 0
        for ch in compact where mathChars.contains(ch) || ch.isNumber || ".,;:()[]".contains(ch) { n += 1 }
        return Double(n) / Double(compact.count) > 0.6
    }

    static func looksLikeEquation(_ ln: PLine) -> Bool {
        let t = ln.text
        let stripped = t.reReplace(eqNumEnd, "").trimmed
        if stripped.isEmpty { return false }
        let nMath = stripped.filter { mathChars.contains($0) }.count
        let funcs: Set<String> = ["exp","log","sin","cos","tan","max","min","arg","det","sup","inf","lim","sinh","cosh","softmax"]
        let realWords = stripped.reAll("[a-z]{3,}").filter { !funcs.contains($0) }
        let density = Double(nMath) / Double(max(1, stripped.replacingOccurrences(of: " ", with: "").count))
        if t.reMatch(eqNumEnd) && (density > 0.04 || realWords.count <= 2) { return true }
        return density > 0.15 && realWords.count <= 2
    }

    static func looksLikeHeading(_ ln: PLine, bodySize: CGFloat) -> Bool {
        let t = ln.text
        if t.count > 120 { return false }
        let big = ln.size >= bodySize + 1.0
        let alone = ln.isolated && !t.reMatch(#"[.!?…:;,]["'”’)\]]?$"#)
        let emph = big || ln.bold || alone
        if t.reMatch(sectionWordRe) && emph && t.count < 60 { return true }
        if t.reMatch(sectionRe) && (emph || ln.italic) && t.count < 100 && !t.reMatch(#"[.,;:]$"#) { return true }
        return big && (ln.bold || alone) && t.count < 80
    }

    static func dehyphenateJoin(_ prev: String, _ nxt: String) -> String {
        if prev.hasSuffix("-") && nxt.reMatch("^[a-z]") { return String(prev.dropLast()) + nxt }
        return prev + " " + nxt
    }

    static func cleanInline(_ text: String) -> String {
        text.reReplace(bracketCite, "").reReplace(#"\s{2,}"#, " ").reReplace(#"\s+([,.;:)\]])"#, "$1").trimmed
    }

    // MARK: 本文の組み立て

    private enum OutItem {
        case heading(String), para(String), eq([String]), figure(PFig)
    }

    static func buildPaperDoc(_ pages: [PPage], bodySize: CGFloat, repeated: Set<String>) -> (String?, [Block]) {
        // タイトル：1ページ目の上半分で、大きい文字のうち文字数が最も多いサイズ
        var titleLines: [PLine] = []
        var preTitle = Set<ObjectIdentifier>()
        if let p0 = pages.first, !p0.lines.isEmpty {
            var bySize: [CGFloat: Int] = [:]
            for ln in p0.lines where ln.top < p0.h * 0.45 && ln.size >= bodySize + 2 {
                bySize[(ln.size * 2).rounded() / 2, default: 0] += ln.text.count
            }
            if let best = bySize.max(by: { $0.value < $1.value })?.key {
                titleLines = p0.lines.filter { abs(($0.size * 2).rounded() / 2 - best) < 0.01 && $0.top < p0.h * 0.45 }
                let titleTop = titleLines.map(\.top).min() ?? 0
                for ln in p0.lines where ln.top < titleTop - 1 { preTitle.insert(ObjectIdentifier(ln)) }
            }
        }
        let titleSet = Set(titleLines.map { ObjectIdentifier($0) })

        var out: [OutItem] = []
        var paraLines: [String] = []
        var pendingFigs: [PFig] = []
        func flushPara() {
            if !paraLines.isEmpty {
                var merged = paraLines[0]
                for k in 1..<paraLines.count { merged = dehyphenateJoin(merged, paraLines[k]) }
                merged = cleanInline(merged)
                if !merged.isEmpty { out.append(.para(merged)) }
                paraLines = []
            }
            // 段落が終わったところで、待っていた図を差し込む
            while !pendingFigs.isEmpty { out.append(.figure(pendingFigs.removeFirst())) }
        }

        var inRefs = false
        for pg in pages {
            let ordered = orderLines(pg.lines, pageW: pg.w)
            for blk in groupBlocks(ordered) {
                for ln in blk where ln.capStart { if let f = ln.capOf { pendingFigs.append(f) } }
                var lines = blk.filter { ln in
                    !isHeaderFooter(ln, pg, repeated) && !titleSet.contains(ObjectIdentifier(ln))
                        && !preTitle.contains(ObjectIdentifier(ln)) && !ln.text.reMatch(copyrightRe)
                        && ln.capOf == nil && !ln.inFig
                }
                // "a b s t r a c t" のような字間の空いた見出しを詰める
                for ln in lines where ln.text.reMatch(#"^(?:\S ){4,}\S$"#) {
                    let w = ln.text.replacingOccurrences(of: " ", with: "")
                    ln.text = w.lowercased() == "abstract" ? "Abstract" : (w.lowercased() == "articleinfo" ? "" : w)
                }
                lines.removeAll { $0.text.isEmpty }
                if lines.isEmpty { continue }
                if lines[0].text.reMatch(captionRe) && lines[0].size <= bodySize + 0.5 { continue }

                let blockLeft = lines.map(\.x0).min()!
                let blockRight = lines.map(\.x1).max()!
                let blockW = max(1, blockRight - blockLeft)
                let labels = lines.map { looksLikeEquation($0) ? "eq" : (isFragment($0.text) ? "frag" : "text") }

                var prevLn: PLine? = nil
                var i = 0
                while i < lines.count {
                    if labels[i] != "text" {
                        var j = i
                        while j < lines.count && labels[j] != "text" { j += 1 }
                        var nums: [String] = []
                        for k in i..<j { for n in extractEqNums(lines[k].text) where !nums.contains(n) { nums.append(n) } }
                        if !nums.isEmpty && !inRefs { flushPara(); out.append(.eq(nums)); prevLn = nil }
                        i = j
                        continue
                    }
                    let ln = lines[i]
                    i += 1
                    let t = ln.text
                    if looksLikeHeading(ln, bodySize: bodySize) {
                        flushPara()
                        inRefs = t.trimmed.reMatch(refsHead)
                        out.append(.heading(cleanInline(t)))
                        prevLn = nil
                        continue
                    }
                    if ln.size < bodySize - 1.2 { continue }     // 脚注など小さい文字
                    var newPara = false
                    if !paraLines.isEmpty {
                        let indent = ln.x0 - blockLeft > 6
                        let prevEnds = paraLines.last!.reMatch(#"[.!?]["')\]]?$"#)
                        if let p = prevLn {
                            let gap = ln.top - p.bottom
                            let lineH = max(1, p.bottom - p.top)
                            if gap > lineH * 0.8 { newPara = true }
                            if prevEnds && blockRight - p.x1 > blockW * 0.15 { newPara = true }
                        }
                        if indent && prevEnds { newPara = true }
                    }
                    if newPara { flushPara() }
                    paraLines.append(t)
                    prevLn = ln
                }
                // ブロックの終わりでは段落を切らない（段・ページをまたぐ文をつなぐため）
            }
        }
        flushPara()

        // 断片だけの段落を除く（数式は表示しない）
        var blocks: [Block] = []
        let title = titleLines.isEmpty ? nil : titleLines.map(\.text).joined(separator: " ")
        if let title {
            blocks.append(Block(id: 0, kind: .title, text: title, sentences: [Sentence(text: title)]))
        }
        var refs = false
        for item in out {
            switch item {
            case .heading(let t):
                refs = t.trimmed.reMatch(refsHead)
                blocks.append(Block(id: 0, kind: .heading, text: t, sentences: [Sentence(text: t)]))
            case .para(let t):
                if isFragment(t) { continue }
                var b = Block(id: 0, kind: .paragraph, text: t, sentences: TextProcessing.splitParagraphSentences(t))
                b.isReference = refs
                blocks.append(b)
            case .figure(let f):
                blocks.append(Block(id: 0, kind: .figure, text: f.caption,
                                    sentences: TextProcessing.splitParagraphSentences(f.caption),
                                    figureFile: f.imageFile, isTable: f.isTable))
            case .eq:
                continue
            }
        }
        return (title, blocks)
    }

    // MARK: 図表を「本文で最初に言及された段落の直後」へ移す
    //
    // キャプションの "Fig. 3." "Table 2" から番号を読み取り、本文の段落の中で
    // "Fig. 3" "Figs. 3 and 4" "Figure 3a" "Tables 2–3" などと最初に出てくる段落を探す。
    // 言及が見つからない図表は、PDF上の位置のまま残す。

    /// キャプションから "F3"（図3）や "T2"（表2）のようなラベルを作る
    static func figLabel(_ caption: String) -> (kind: Int, num: Int)? {
        guard let m = caption.reGroups(#"(?i)^(Fig(?:ure)?s?\.?|Table|Scheme|Chart|Plate)\s*([0-9]+)"#),
              let n = Int(m[2]) else { return nil }
        return (m[1].lowercased().hasPrefix("tab") ? 1 : 0, n)
    }

    static func labelKey(_ l: (kind: Int, num: Int)) -> String { (l.kind == 1 ? "T" : "F") + String(l.num) }

    /// 段落の中で言及されている図表のラベルの集合
    static func mentionedLabels(_ text: String) -> Set<String> {
        var out = Set<String>()
        let ns = text as NSString
        let re = regex(#"(?i)\b(Fig(?:ure)?s?\.?|Tables?)\s*((?:\d+[a-z]?(?:\s*(?:,|and|&|–|-|to)\s*(?=\d))?)+)"#)
        for m in re.matches(in: text, range: text.nsRange) {
            let kind = ns.substring(with: m.range(at: 1)).lowercased().hasPrefix("tab") ? "T" : "F"
            let list = ns.substring(with: m.range(at: 2))
            for part in regex(#"\s*(?:,|and|&)\s*"#).splitString(list) where part.reMatch(#"\d"#) {
                if let r = part.reGroups(#"(\d+)[a-z]?\s*(?:–|-|to)\s*(\d+)"#), let a = Int(r[1]), let b = Int(r[2]), a <= b {
                    for n in a...min(b, a + 29) { out.insert(kind + String(n)) }
                } else if let d = part.reGroups(#"^\s*(\d+)"#), let n = Int(d[1]) {
                    out.insert(kind + String(n))
                }
            }
        }
        return out
    }

    static func placeFiguresAfterMention(_ items: [Block]) -> [Block] {
        let rest = items.filter { $0.kind != .figure }
        var firstMention: [String: Int] = [:]      // ラベル → 最初に言及した段落（rest 内の位置）
        for (k, it) in rest.enumerated() where it.kind == .paragraph && !it.isReference {
            for lb in mentionedLabels(it.text) where firstMention[lb] == nil { firstMention[lb] = k }
        }
        // それぞれの図表を、どの本文要素の後ろに置くか（-1 = 先頭）
        var anchored: [(anchor: Int, block: Block)] = []
        var lastRest = -1
        for it in items {
            if it.kind == .figure {
                var anchor = lastRest
                if let l = figLabel(it.text), let k = firstMention[labelKey(l)] { anchor = k }
                anchored.append((anchor, it))
            } else {
                lastRest += 1
            }
        }
        func sortKey(_ b: Block) -> (Int, Int) {
            guard let l = figLabel(b.text) else { return (2, 0) }
            return (l.kind, l.num)
        }
        func figs(at k: Int) -> [Block] {
            // 同じ段落の後ろに複数あるときは、図 → 表、番号順
            anchored.filter { $0.anchor == k }.map { $0.block }.sorted { sortKey($0) < sortKey($1) }
        }
        var out = figs(at: -1)
        for (k, it) in rest.enumerated() {
            out.append(it)
            out.append(contentsOf: figs(at: k))
        }
        return out
    }
}
