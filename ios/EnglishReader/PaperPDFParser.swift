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
    /// 式番号 "(3)" と同じ高さにある行（数式の一部とみなす）
    var eqRow = false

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
    /// 数式の切り出し（図表ではない）
    var isEquation = false
    /// 数式の表示幅の目安（PDF上のポイント。余白を削ったあとの幅）
    var displayWidth: CGFloat = 0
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
    // "Fig. 3." "Figure 3:" のほか、Springer の "Fig. 3 Path and ..."（番号のあとに区切りなし）も
    static let figCap = #"(?i)^(Fig(?:ure)?s?\.?|Scheme|Chart|Plate)\s*[0-9IVX]+[a-z]?(?:\s*[.:|]|\s+(?-i:[A-Z]))"#
    static let tabCap = #"(?i)^Table\s*[0-9IVX]+[a-z]?\s*([.:|]|$)"#
    static let mathChars: Set<Character> = Set(
        "=+−-×·*/<>≤≥≈≃≅≠∼∝±∓∑∏∫∮∂∇√∞∈∉⊂⊆∪∩∀∃→←↔⇒⇔≡⟨⟩|‖{}^_" +
        "λμσπθαβγδεζηκνξρτφχψωΓΔΘΛΞΠΣΦΨΩ" +
        "⋅∘⊙⊗⊕⊖⁎∗†‡¹²³⁴ⁿ⁰₀₁₂₃₄°′″ℓℏ∆" +
        "¼ðÞ")

    // MARK: 入口

    /// PDF を解析してブロック列を返す。図の画像は figureDir に保存する。
    /// 論文として読めなかった場合は、ページの文字列を整形したテキストから作る。
    /// jsPages：Web版と同じ pdf.js で取り出した文字（あればこちらを使う。なければ PDFKit で取り出す）
    static func parse(url: URL, figureDir: URL, jsPages: [JSTextPage]? = nil,
                      progress: @escaping (String) -> Void) throws -> (title: String?, blocks: [Block]) {
        guard let doc = PDFDocument(url: url) else {
            throw NSError(domain: "EnglishReader", code: 1, userInfo: [NSLocalizedDescriptionKey: "PDFを開けませんでした"])
        }
        var pages: [PPage] = []
        for p in 0..<doc.pageCount {
            progress("PDFを解析中… \(p + 1) / \(doc.pageCount)")
            guard let page = doc.page(at: p) else { continue }
            if let jsPages, jsPages.count == doc.pageCount {
                pages.append(extractPageLines(page, items: jsPages[p].items))
            } else {
                pages.append(extractPageLines(page))
            }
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
        var (title, blocks, eqFigs) = buildPaperDoc(pages, bodySize: bodySize, repeated: repeated)
        if !eqFigs.isEmpty {
            // 数式の領域を画像として切り出す（本文の流れの中、出てきた位置に置く）
            progress("数式を切り出し中…")
            let names = eqFigs.map { $0.imageFile }
            for f in eqFigs { f.imageFile = nil }
            renderFigures(doc: doc, figs: eqFigs, dir: figureDir, prefix: "eq")
            var width: [String: Double] = [:]
            for (k, f) in eqFigs.enumerated() where f.imageFile != nil {
                if let n = names[k] { width[n] = Double(f.displayWidth) }
            }
            // 切り出せなかった数式は残さない
            blocks = blocks.compactMap { b in
                guard b.isEquation else { return b }
                guard let file = b.figureFile, let w = width[file] else { return nil }
                var nb = b
                nb.equationWidth = w
                return nb
            }
        }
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
            || name.reMatch(#"[-,](I|It|BI|BIt|Ita|Ital|BoldItal)$"#) || traits.contains(.traitItalic)
        return (bold, italic)
    }

    /// pdf.js で取り出した文字のかたまりから行を作る（Web版の extractPaperPageLines と同じ）
    static func extractPageLines(_ page: PDFPage, items: [JSTextItem]) -> PPage {
        let box = page.bounds(for: .mediaBox)
        let runs = items.map { it in
            Run(str: it.s, x: CGFloat(it.x) - box.minX, y: CGFloat(it.y) - box.minY, w: CGFloat(it.w),
                size: CGFloat(it.size), bold: it.b, italic: it.i, isSpace: false)
        }
        return linesFromRuns(runs, pageW: box.width, pageH: box.height, gapFactor: 0.12)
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
            // characterBounds(at:) は PDF によって位置が数文字ぶんずれる（PDFKit の不具合）ため、
            // 1文字ぶんの選択範囲の位置を使う。こちらは文字と位置が正しく対応する
            guard let sel = page.selection(for: r) else { continue }
            let rect = sel.bounds(for: page)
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

        return linesFromRuns(runs, pageW: pageW, pageH: pageH, gapFactor: 0.15)
    }

    private static func linesFromRuns(_ runsIn: [Run], pageW: CGFloat, pageH: CGFloat, gapFactor: CGFloat) -> PPage {
        var runs = runsIn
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

        // 段組みの溝（左右の段の間のすき間）をページ全体から探す。溝が狭い論文では行内の空白と区別できないため
        let gutter = findColumnGutter(clusters, pageW: pageW)

        // まとまり → 行。大きな横の隙間（段の間の溝）で分ける
        var lines: [PLine] = []
        for c in clusters {
            let items = c.items.sorted { $0.x < $1.x }
            var segs: [[Run]] = []
            var seg: [Run] = []
            var prev: Run? = nil
            for r in items {
                if !r.isSpace {
                    // 段の間の溝：大きな隙間、または、ページ中央付近にある文字1つぶん以上の隙間
                    // （溝が狭い二段組で、左右の段の行が1行につながるのを防ぐ）
                    let gap = r.x - ((prev?.x ?? 0) + (prev?.w ?? 0))
                    let midGutter = gap > max(8, c.size * 0.9) && prev.map { $0.x + $0.w } ?? 0 < pageW * 0.62
                        && r.x > pageW * 0.38
                    let prevEnd = (prev?.x ?? 0) + (prev?.w ?? 0)
                    let crossGutter = gutter.map { prevEnd <= $0.x0 + 1 && r.x >= $0.x1 - 1 } ?? false
                    if prev != nil, gap > max(10, c.size * 2.2) || midGutter || crossGutter {
                        if !seg.isEmpty { segs.append(seg) }
                        seg = []
                    }
                    prev = r
                }
                seg.append(r)
            }
            if !seg.isEmpty { segs.append(seg) }
            var rowLines: [PLine] = []
            for sg in segs {
                if let ln = segToLine(sg, cluster: c, pageH: pageH, gapFactor: gapFactor) { lines.append(ln); rowLines.append(ln) }
            }
            // 同じ高さの右端に "(3)" だけの行がある = 数式の行。その左にある部分も数式とみなす
            if rowLines.count >= 2, let last = rowLines.last,
               last.text.reMatch(#"^\(\s*[A-Z]?\.?\d{1,3}[a-z]?\s*\)$"#) {
                for ln in rowLines where last.x0 - ln.x1 < pageW * 0.6 { ln.eqRow = true }
            }
        }
        return PPage(lines: lines, w: pageW, h: pageH)
    }

    /// 2段組みの溝を探す：ページ中央付近（35〜65%）で、多くの行が「左右に文字があるのにそこだけ空いている」
    /// 幅6pt以上の縦の帯を溝とみなす（Web版 findColumnGutter と同じ）。見つからなければ nil
    private static func findColumnGutter(_ clusters: [Cluster], pageW: CGFloat) -> (x0: CGFloat, x1: CGFloat)? {
        let lo = Int((pageW * 0.35).rounded(.down)), hi = Int((pageW * 0.65).rounded(.up)), n = hi - lo
        if n <= 0 { return nil }
        var cover = [Int](repeating: 0, count: n), both = [Int](repeating: 0, count: n)
        for c in clusters {
            var minX = CGFloat.infinity, maxX = -CGFloat.infinity
            var cov = [Bool](repeating: false, count: n)
            for r in c.items where !r.isSpace {
                minX = min(minX, r.x); maxX = max(maxX, r.x + r.w)
                let a = max(lo, Int(r.x.rounded(.down))), b = min(hi, Int((r.x + r.w).rounded(.up)))
                if a < b { for x in a..<b { cov[x - lo] = true } }
            }
            for i in 0..<n {
                if cov[i] { cover[i] += 1 }
                else if minX < CGFloat(lo + i - 20) && maxX > CGFloat(lo + i + 20) { both[i] += 1 }
            }
        }
        var best: (x0: CGFloat, x1: CGFloat, rows: Int)? = nil
        var start = -1
        for i in 0...n {
            let ok = i < n && both[i] >= 8 && Double(both[i]) >= Double(cover[i]) * 0.7
            if ok && start < 0 { start = i }
            if !ok && start >= 0 {
                if i - start >= 6 {
                    // 帯の中で「すき間のある行」が最も多い部分だけを溝とする
                    let rows = both[start..<i].max() ?? 0
                    var a = start, b = i - 1
                    while Double(both[a]) < Double(rows) * 0.9 { a += 1 }
                    while Double(both[b]) < Double(rows) * 0.9 { b -= 1 }
                    if best == nil || rows > best!.rows { best = (CGFloat(lo + a), CGFloat(lo + b + 1), rows) }
                }
                start = -1
            }
        }
        return best.map { ($0.x0, $0.x1) }
    }

    private static func segToLine(_ seg: [Run], cluster: Cluster, pageH: CGFloat, gapFactor: CGFloat) -> PLine? {
        // 上付きの小さな数字（引用番号）を除く。1文字ずつなので、上付きの連続をまとめて判定する
        let kept = seg.filter { r in
            !(r.size < cluster.size * 0.82 && r.y - cluster.y > cluster.size * 0.15 && !r.isSpace
              && r.str.trimmed.reMatch(supCite))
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
                if gap > max(1, cluster.size * gapFactor) && !text.hasSuffix(" ") && !r.str.hasPrefix(" ") { text += " " }
            }
            text += r.str
            let n = r.str.count
            let key = (r.size * 10).rounded() / 10
            sizeCount[key, default: 0] += n
            if r.bold { boldChars += n }
            if r.italic { italicChars += n }
            total += n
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

    /// 1段組のページか（幅いっぱいの行が、長い行の文字数の6割を超える）
    static func isSingleColumnPage(_ lines: [PLine], pageW: CGFloat) -> Bool {
        let mid = pageW / 2
        var full = 0, total = 0
        for ln in lines where ln.text.count >= 30 {
            total += ln.text.count
            if ln.x0 < mid - 30 && ln.x1 > mid + 30 { full += ln.text.count }
        }
        return total > 0 && Double(full) / Double(total) > 0.6
    }

    static func orderLines(_ lines: [PLine], pageW: CGFloat) -> [PLine] {
        let mid = pageW / 2
        // 1段組のページ：上から順（同じ高さなら左から）。式番号 "(1)" も式と同じ位置で読む。
        // 幅いっぱいの行と短い行（見出し・段落末・式の一部）は別のまとまりにして、見出しを単独行として判定できるようにする
        if isSingleColumnPage(lines, pageW: pageW) {
            for ln in lines { ln.col = ln.x0 < mid - 30 && ln.x1 > mid + 30 ? "full" : "S" }
            return lines.sorted { a, b in abs(a.top - b.top) < 1.5 ? a.x0 < b.x0 : a.top < b.top }
        }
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

        // 段の左右の端（本文行から求める）。中央寄せのキャプションの判定に使う
        let colL = bodyLines.filter { ($0.x0 + $0.x1) / 2 < mid }, colR = bodyLines.filter { ($0.x0 + $0.x1) / 2 >= mid }
        let lEnd = colL.map(\.x1).max() ?? mid
        let rStart = colR.map(\.x0).min() ?? mid
        func isCenteredInColumn(_ ln: PLine) -> Bool {
            var a = left, b = right
            if !(ln.x0 < mid - 10 && ln.x1 > mid + 10) { if (ln.x0 + ln.x1) / 2 < mid { b = lEnd } else { a = rStart } }
            return ln.x0 > a + 5 && ln.x1 < b - 1 && abs((ln.x0 - a) - (b - ln.x1)) < 15
        }

        var caps: [Cap] = []
        for ln in sorted {
            let isFig = ln.text.reMatch(figCap), isTab = ln.text.reMatch(tabCap)
            if !isFig && !isTab { continue }
            if ln.size > bodySize + 0.5 { continue }
            // 本文と同じ大きさ・太字でもないキャプション（ISPRS など）は、段の中で中央寄せの行に限って認める
            if ln.size > bodySize - 0.3 && !ln.bold && !(isTab && ln.text.count < 12) && !isCenteredInColumn(ln) { continue }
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
                // 本文と同じ字体の中央寄せキャプションは、中央寄せでない行（＝本文）が来たら終わり
                if last.size > bodySize - 0.3 && !last.bold && isCenteredInColumn(last) && !isCenteredInColumn(ln) { break }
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

        // 本文と同じ字体のキャプション（ISPRS など）は表の下に付く。表の上の行を集める
        // （表のセルも本文と同じ字体なので、段の左端から始まる行を本文とみなして止める）
        func tableAbove(_ c: Cap) -> [PLine] {
            let colStart = c.x0 <= left + 2 ? left : rStart
            var rows: [PLine] = []
            var lastTop = c.capTop
            for ln in sorted.reversed() {
                if ln.bottom >= c.capTop || !overlapsX(ln, c) || c.capLines.contains(where: { $0 === ln }) { continue }
                if isCapLine(ln) || (abs(ln.size - bodySize) <= 0.6 && abs(ln.x0 - colStart) <= 3) { break }
                if lastTop - ln.bottom > max(18, (ln.bottom - ln.top) * 3) { break }
                rows.append(ln); lastTop = min(lastTop, ln.top)
            }
            return rows
        }

        // 1) 表：キャプションの下に続く「本文ではない行」
        for c in caps where c.isTable {
            if c.ln.size > bodySize - 0.3 && !c.ln.bold && isCenteredInColumn(c.ln) {
                let above = tableAbove(c)
                if above.count >= 2 {
                    addFig(c, above.map(\.top).min()! - 4, c.capTop - 1,
                           above.map(\.x0).min()! - 2, above.map(\.x1).max()! + 6)
                    continue
                }
            }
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
    static func renderFigures(doc: PDFDocument, figs: [PFig], dir: URL, prefix: String = "fig") {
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
            // 数式は、まわりの白い余白を削る（図形で描かれた式も入るよう広めに切り出しているため）
            var final = image
            if f.isEquation {
                final = trimWhite(image)
                f.displayWidth = final.size.width / scale
            }
            if let data = final.jpegData(compressionQuality: 0.85) {
                let name = "\(prefix)\(n).jpg"
                if (try? data.write(to: dir.appendingPathComponent(name))) != nil { f.imageFile = name }
            }
        }
    }

    /// 画像のまわりの白い余白を削る（数式用）。少しだけ余白（pad ピクセル）を残す
    static func trimWhite(_ image: UIImage, pad: Int = 8) -> UIImage {
        guard let cg = image.cgImage else { return image }
        let w = cg.width, h = cg.height
        var px = [UInt8](repeating: 255, count: w * h * 4)
        let drawn: Bool = px.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        if !drawn { return image }
        // 白っぽくない画素が入っている範囲を探す（メモリ上は上の行から並んでいる）
        var x0 = w, x1 = -1, y0 = h, y1 = -1
        for y in 0..<h {
            let row = y * w * 4
            for x in 0..<w {
                let k = row + x * 4
                if px[k] < 200 || px[k + 1] < 200 || px[k + 2] < 200 {
                    if x < x0 { x0 = x }
                    if x > x1 { x1 = x }
                    if y < y0 { y0 = y }
                    if y > y1 { y1 = y }
                }
            }
        }
        if x1 < 0 { return image }
        x0 = max(0, x0 - pad); y0 = max(0, y0 - pad)
        x1 = min(w - 1, x1 + pad); y1 = min(h - 1, y1 + pad)
        guard let cropped = cg.cropping(to: CGRect(x: x0, y: y0, width: x1 - x0 + 1, height: y1 - y0 + 1)) else { return image }
        return UIImage(cgImage: cropped, scale: image.scale, orientation: .up)
    }

    // MARK: 数式の切り出し範囲
    //
    // 数式の行の上下にある「数式以外の行」までを範囲にする（同じ段の幅いっぱい）。
    // 線や記号を図形として描いている数式も入るように広めに取り、白い余白は画像にするときに削る。

    static func equationBox(_ region: [PLine], _ pg: PPage, pageNo: Int) -> PFig {
        let mid = pg.w / 2
        let wide = pg.lines.filter { $0.x1 - $0.x0 > pg.w * 0.2 }
        let base = wide.isEmpty ? pg.lines : wide
        let left = base.map(\.x0).min() ?? 0
        let right = base.map(\.x1).max() ?? pg.w
        let rx0 = region.map(\.x0).min()!, rx1 = region.map(\.x1).max()!
        let rTop = region.map(\.top).min()!, rBottom = region.map(\.bottom).max()!
        var x0: CGFloat, x1: CGFloat
        if isSingleColumnPage(pg.lines, pageW: pg.w) || (rx0 < mid - 10 && rx1 > mid + 10) { x0 = left; x1 = right }
        else if (rx0 + rx1) / 2 < mid { x0 = left; x1 = mid - 4 }
        else { x0 = mid + 4; x1 = right }
        let inRegion = Set(region.map { ObjectIdentifier($0) })
        var top = rTop - 150, bottom = rBottom + 150
        for l in pg.lines {
            if inRegion.contains(ObjectIdentifier(l)) || l.x1 < x0 || l.x0 > x1 { continue }
            // 数式の一部（分数の上下・添字・式番号など）は境界にしない
            if l.eqRow || looksLikeEquation(l) || isFragment(l.text) { continue }
            let cy = (l.top + l.bottom) / 2
            if cy < rTop { top = max(top, l.bottom + 2) }              // 上の行
            else if cy > rBottom { bottom = min(bottom, l.top - 1) }   // 下の行
        }
        if top >= rBottom { top = rTop - 2 }
        if bottom <= rTop { bottom = rBottom + 2 }
        let f = PFig(isTable: false, page: pageNo, x0: x0 - 4, x1: x1 + 4, top: top, bottom: bottom, caption: "")
        f.isEquation = true
        return f
    }

    // MARK: 参考文献：1件ずつに分け、タイトルを取り出す
    //
    // 番号つき（"1." "[1]"）なら番号が 1, 2, 3… と続くところで区切る。
    // 番号なし（著者-年形式）なら、ぶら下げインデント（2行目以降が字下げ）で区切る。

    static let refJunk = #"(?i)creativecommons|Creative Commons|licensee MDPI|This article is an open access"#

    struct RefLine {
        var text: String
        var x0: CGFloat
        var key: String      // ページ:段（段ごとに左端が違うため）
    }

    static func refNum(_ t: String) -> Int? {
        if let m = t.reGroups(#"^\[(\d{1,3})\]"#) { return Int(m[1]) }
        if let m = t.reGroups(#"^(\d{1,3})\.\s+\S"#) { return Int(m[1]) }
        return nil
    }

    static func splitRefEntries(_ lines: [RefLine]) -> [String] {
        if lines.isEmpty { return [] }
        let nums = lines.map { refNum($0.text) }
        let numbered = nums.compactMap { $0 }.count >= 3 && nums.contains(1)
        var left: [String: CGFloat] = [:]
        for l in lines { left[l.key] = min(left[l.key] ?? .infinity, l.x0) }
        // ぶら下げインデント：字下げした行がある程度の割合あるときだけ（1〜2行だけ字下げされているのは別の理由）
        let indented = lines.filter { $0.x0 - (left[$0.key] ?? $0.x0) > 4 }.count
        let hanging = indented >= max(2, lines.count / 5)
        var entries: [String] = []
        var cur: String? = nil
        var expect: Int? = nil
        for (k, l) in lines.enumerated() {
            var start: Bool
            if numbered {
                start = nums[k] != nil && (expect == nil || nums[k] == expect)
                if start, let n = nums[k] { expect = n + 1 }
            } else if hanging {
                start = l.x0 - (left[l.key] ?? l.x0) < 2.5
            } else {
                start = (cur ?? ".").reMatch(#"[.)]$"#)
                    && l.text.reMatch(#"^[A-Z][\p{L}'’\-]+,?\s+(?:[A-Z]\.|[A-Z][a-z])"#)
            }
            if start || cur == nil {
                if let c = cur { entries.append(c) }
                cur = l.text
            } else {
                cur = dehyphenateJoin(cur!, l.text)
            }
        }
        if let c = cur { entries.append(c) }
        return entries.map { $0.reReplace(#"\s+"#, " ").trimmed }.filter { !$0.isEmpty }
    }

    /// タイトルの終わり（". " の後に大文字・数字が続く位置。"U.S." などの略語では切らない）
    static func refTitleUntilEnd(_ input: String) -> String {
        // 本の "Title; Springer: Dordrecht, …" は ";" の前まで
        var rest = input
        if let r = regex(#";\s(?=[A-Z][^;]{2,60}:\s)"#).firstMatch(in: rest, range: rest.nsRange) {
            rest = (rest as NSString).substring(to: r.range.location)
        }
        // 1文字の大文字＋ピリオド（"U.S." "J." など）は略語なので区切らない
        var t = rest
        if let m = rest.reGroups(#"^(.{8,}?(?<![\s.][A-Z])[^\s.][.?!])(?=\s+[A-Z0-9(\[]|\s*$)"#) { t = m[1] }
        return t.reReplace(#"(?i)\s*\(accessed[^)]*\)"#, "").reReplace(#"<[^>]*>?"#, "")
            .reReplace(#"[.,;]$"#, "").trimmed
    }

    static func extractRefTitle(_ entry: String) -> String {
        let t = entry.reReplace(#"^\[\d{1,3}\]\s*"#, "").reReplace(#"^\d{1,3}\.\s+"#, "")
        // "Title," のように引用符で囲まれている形式（IEEE など）
        if let q = t.reGroups(#"[“"]([^”"]{10,})[”"]"#) {
            return q[1].reReplace(#"[,.]\s*$"#, "").trimmed
        }
        // 著者名の並び（"Avtar, R., Yunus, A.P.," "Werninghaus, R.; Buckreuss, S." "& Sawada, H."）を読み飛ばす
        let auth = #"^(?:(?:and\s+|&\s*)?\p{Lu}[\p{L}'’\-]+(?:\s\p{Lu}[\p{L}'’\-]+)*,\s(?:\p{Lu}\.\s?-?)+(?:,\s*|;\s*|\s+and\s+|\s*&\s*)?)+(?:et al\.,?\s*)?"#
        if let a = t.reGroups(auth), a[0].count >= 4 {
            var rest = String(t.dropFirst(a[0].count)).trimmed
            rest = rest.reReplace(#"^\(?\d{4}[a-z]?\)?[.,:]?\s*"#, "")   // 著者のすぐ後の年
            if rest.count >= 8 {
                let title = refTitleUntilEnd(rest)
                // 著者名の読み飛ばしに失敗した（著者名や年で終わる）ときは、下の「年の後ろ」で探し直す
                if !title.reMatch(#"\b(?:19|20)\d{2}[a-z]?$"#) && !title.reMatch(#"^\p{Lu}\p{L}+,?\s(?:\p{Lu}\.)"#) {
                    return title
                }
            }
        }
        // 年の後ろにタイトルがある形式
        if let y = t.reGroups(#"^(.{3,300}?)\(?(?:19|20)\d{2}[a-z]?\)?[.,]\s+(.+)$"#),
           !y[1].reMatch(#"\.\s+[A-Z][a-z]+\s+[a-z]+\s+[a-z]+"#) {
            return refTitleUntilEnd(y[2])
        }
        // 見つからなければ、". " で区切った中で一番長い部分
        let parts = regex(#"(?<=[^A-Z\s][.?!])\s+(?=[A-Z])"#).splitString(t)
            .filter { $0.split(separator: " ").count >= 4 }
        guard let longest = parts.max(by: { $0.count < $1.count }) else { return "" }
        return longest.reReplace(#"[.,]$"#, "").trimmed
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
        case heading(String), para(String), eq([String], PFig), figure(PFig), ref(String)
    }

    static func buildPaperDoc(_ pages: [PPage], bodySize: CGFloat, repeated: Set<String>) -> (String?, [Block], [PFig]) {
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
        // 参考文献：行をためておき、1件ずつの塊に分けてから出力する
        var refLines: [RefLine] = []
        func pushRef(_ ln: PLine, _ pageIdx: Int) {
            if ln.text.reMatch(refJunk) { return }
            refLines.append(RefLine(text: ln.text, x0: ln.x0, key: "\(pageIdx):\(ln.col)"))
        }
        func flushRefs() {
            for r in splitRefEntries(refLines) { out.append(.ref(r)) }
            refLines = []
        }
        for (pageIdx, pg) in pages.enumerated() {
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
                // 図表キャプションは除去。ただしキャプションのすぐ下に本文が続いて同じブロックになった場合は、
                // キャプションの行だけを外す（段の幅いっぱいでない行＝キャプションの最終行とみなす）
                if lines[0].text.reMatch(captionRe) && lines[0].size <= bodySize + 0.5 {
                    let bl = lines.map(\.x0).min()!, br = lines.map(\.x1).max()!
                    var n = 0
                    while n < lines.count {
                        let ln = lines[n]; n += 1
                        if ln.x0 > bl + 5 || ln.x1 < br - 20 { break }
                    }
                    lines.removeFirst(n)
                    if lines.isEmpty { continue }
                }

                // 参考文献の中：見出し（Appendix など）が来るまで、すべて参考文献の行として集める（小さい文字も）
                if inRefs {
                    for ln in lines {
                        if inRefs && looksLikeHeading(ln, bodySize: bodySize) && ln.size >= bodySize - 0.3 && refNum(ln.text) == nil {
                            flushRefs(); flushPara()
                            inRefs = ln.text.trimmed.reMatch(refsHead)
                            out.append(.heading(cleanInline(ln.text)))
                        } else if inRefs {
                            pushRef(ln, pageIdx)
                        } else {
                            paraLines.append(ln.text)
                        }
                    }
                    continue
                }

                let blockLeft = lines.map(\.x0).min()!
                let blockRight = lines.map(\.x1).max()!
                let blockW = max(1, blockRight - blockLeft)
                let labels = lines.map { ln -> String in
                    if looksLikeEquation(ln) || (ln.eqRow && ln.text.reAll("[a-z]{3,}").count <= 6) { return "eq" }
                    return isFragment(ln.text) ? "frag" : "text"
                }

                var prevLn: PLine? = nil
                var i = 0
                while i < lines.count {
                    if labels[i] != "text" {
                        var j = i
                        while j < lines.count && labels[j] != "text" { j += 1 }
                        var nums: [String] = []
                        for k in i..<j { for n in extractEqNums(lines[k].text) where !nums.contains(n) { nums.append(n) } }
                        // 数式らしさ：数式行を含む／式番号がある／2行以上／数式記号を含む
                        let region = Array(lines[i..<j])
                        let mathy = !nums.isEmpty || j - i >= 2 || labels[i..<j].contains("eq")
                            || region.contains { $0.text.contains { mathChars.contains($0) } }
                        if mathy && !inRefs {
                            flushPara()
                            out.append(.eq(nums, equationBox(region, pg, pageNo: pageIdx)))
                            prevLn = nil
                        }
                        i = j
                        continue
                    }
                    let ln = lines[i]
                    i += 1
                    let t = ln.text
                    // 番号つきの小見出し（"2.1.1. TerraSAR-X/TanDEM-X" のように本文と同じ字体のもの）：
                    // 段落の切れ目にあり、行の途中で終わり、文末記号で終わらない短い行
                    let lineW = ln.x1 - ln.x0
                    let lastParaEnds = paraLines.last.map { $0.reMatch(#"[.!?:]["')\]]?$"#) } ?? true
                    // "1. Introduction" のような大見出しも同じ字体のことがある（PDFKit が太字を教えてくれない PDF も多い）
                    let shortLine = lineW < blockW * 0.75 || lineW < pg.w * 0.35
                    let numberedSub = t.reMatch(#"^\d{1,2}(?:\.\d{1,2}){0,3}\.?\s+[A-Z]"#) && t.count < 90
                        && !t.reMatch(#"[.,;:!?]$"#) && shortLine
                        && lastParaEnds && abs(ln.size - bodySize) <= 0.6
                    // 番号のない決まった見出し（Abstract / Acknowledgements / References など）だけの短い行
                    let namedHead = t.count < 50 && shortLine && lastParaEnds
                        && TextProcessing.stripHeadNum(t.trimmed).reMatch(TextProcessing.sectionName)
                    // 太字だけの短い行（番号のない小見出し。Springer の論文など）
                    let boldHead = ln.bold && t.count < 80 && shortLine && lastParaEnds && t.reMatch("^[A-Z]")
                        && !t.reMatch(#"[.,;:!?]$"#) && ln.size >= bodySize - 1.2
                        && t.split(separator: " ").count <= 12
                    if numberedSub || namedHead || boldHead || looksLikeHeading(ln, bodySize: bodySize) {
                        flushPara()
                        inRefs = t.trimmed.reMatch(refsHead)
                        out.append(.heading(cleanInline(t)))
                        prevLn = nil
                        // 同じまとまりに続く行は参考文献として集める
                        if inRefs { while i < lines.count { pushRef(lines[i], pageIdx); i += 1 } }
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
        flushRefs()
        flushPara()

        // 同じページの、上下に近い数式の断片は1つの画像にまとめる
        var merged: [OutItem] = []
        for item in out {
            if case .eq(let nums, let box) = item, let last = merged.last, case .eq(let lnums, let lb) = last,
               lb.page == box.page && box.top - lb.bottom < 30 && lb.top - box.bottom < 30
                && box.x0 < lb.x1 && box.x1 > lb.x0 {
                lb.x0 = min(lb.x0, box.x0); lb.x1 = max(lb.x1, box.x1)
                lb.top = min(lb.top, box.top); lb.bottom = max(lb.bottom, box.bottom)
                merged[merged.count - 1] = .eq(lnums + nums.filter { !lnums.contains($0) }, lb)
                continue
            }
            merged.append(item)
        }

        // 断片だけの段落を除く。数式は画像のブロックにする（訳さない・読み上げない）
        var blocks: [Block] = []
        let title = titleLines.isEmpty ? nil : titleLines.map(\.text).joined(separator: " ")
        if let title {
            blocks.append(Block(id: 0, kind: .title, text: title, sentences: [Sentence(text: title)]))
        }
        var refs = false
        var eqFigs: [PFig] = []
        for item in merged {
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
            case .eq(_, let box):
                box.imageFile = "eq\(eqFigs.count).jpg"     // 切り出しの前に名前を決めておく
                eqFigs.append(box)
                var b = Block(id: 0, kind: .figure, text: "", sentences: [], figureFile: box.imageFile)
                b.equationWidth = 0
                blocks.append(b)
            case .ref(let r):
                // 参考文献：1件を1塊のまま表示し、タイトルだけを訳す（読み上げない）
                var b = Block(id: 0, kind: .paragraph, text: r, sentences: [Sentence(text: r)])
                b.isReference = true
                let title = extractRefTitle(r)
                b.refTitle = title
                if title.isEmpty { b.groups = [TransGroup(count: 1, ja: "")] }
                blocks.append(b)
            }
        }
        return (title, blocks, eqFigs)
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
        // 数式は本文の流れの中に置いたままにする（移動するのは図表だけ）
        let rest = items.filter { $0.kind != .figure || $0.isEquation }
        var firstMention: [String: Int] = [:]      // ラベル → 最初に言及した段落（rest 内の位置）
        for (k, it) in rest.enumerated() where it.kind == .paragraph && !it.isReference {
            for lb in mentionedLabels(it.text) where firstMention[lb] == nil { firstMention[lb] = k }
        }
        // それぞれの図表を、どの本文要素の後ろに置くか（-1 = 先頭）
        var anchored: [(anchor: Int, block: Block)] = []
        var lastRest = -1
        for it in items {
            if it.kind == .figure && !it.isEquation {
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
