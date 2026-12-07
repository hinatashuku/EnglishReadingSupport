import Foundation
import NaturalLanguage

// MARK: - 正規表現の小さなヘルパー
//
// Swift の String に「正規表現で一致するか」「置き換え」「グループの取り出し」を足す。
// 同じパターンを何度も使うので、コンパイル済みの正規表現をキャッシュしておく。

private let regexCache = NSCache<NSString, NSRegularExpression>()

func regex(_ pattern: String) -> NSRegularExpression {
    if let re = regexCache.object(forKey: pattern as NSString) { return re }
    // パターンはすべてこのファイル群に書いた固定文字列なので、失敗したら書き間違い
    let re = try! NSRegularExpression(pattern: pattern)
    regexCache.setObject(re, forKey: pattern as NSString)
    return re
}

extension String {
    var nsRange: NSRange { NSRange(location: 0, length: (self as NSString).length) }

    /// パターンに一致する部分があるか
    func reMatch(_ pattern: String) -> Bool {
        regex(pattern).firstMatch(in: self, range: nsRange) != nil
    }

    /// パターンに一致する部分をすべて置き換える（$1 などでグループを参照できる）
    func reReplace(_ pattern: String, _ template: String) -> String {
        regex(pattern).stringByReplacingMatches(in: self, range: nsRange, withTemplate: template)
    }

    /// 最初に一致した部分の [全体, グループ1, グループ2, ...]（一致しなければ nil）
    func reGroups(_ pattern: String) -> [String]? {
        let ns = self as NSString
        guard let m = regex(pattern).firstMatch(in: self, range: nsRange) else { return nil }
        return (0..<m.numberOfRanges).map { i in
            let r = m.range(at: i)
            return r.location == NSNotFound ? "" : ns.substring(with: r)
        }
    }

    /// 一致した部分をすべて取り出す
    func reAll(_ pattern: String) -> [String] {
        let ns = self as NSString
        return regex(pattern).matches(in: self, range: nsRange).map { ns.substring(with: $0.range) }
    }

    /// 一致した部分を、関数で作った文字列に置き換える
    func reReplace(_ pattern: String, using transform: (String) -> String) -> String {
        let ns = self as NSString
        var out = ""
        var last = 0
        for m in regex(pattern).matches(in: self, range: nsRange) {
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            out += transform(ns.substring(with: m.range))
            last = m.range.location + m.range.length
        }
        out += ns.substring(from: last)
        return out
    }

    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

// MARK: - 文章の区切り（段落・文）

enum TextProcessing {

    // 箇条書きの行頭（"- " "1. " "(a) " など）
    static let listMark = #"^\s*(?:[-*•‣◦·–—]|\(?\d{1,3}[.)]|\(?[a-zA-Z][.)]|\([ivx]+\))\s+"#

    /// メールなどの「一定幅で折り返された文章」か
    static func isHardWrapped(_ lines: [String]) -> Bool {
        guard lines.count >= 3 else { return false }
        let lens = lines.map { $0.count }
        let maxLen = lens.max() ?? 0
        if maxLen < 40 || maxLen > 130 { return false }
        let body = lens.dropLast()                      // 最終行は短くてよい
        let nearMax = body.filter { Double($0) >= Double(maxLen) * 0.75 }.count
        return Double(nearMax) / Double(body.count) >= 0.6
    }

    /// 空行を段落の切れ目とし、段落の中の改行（箇条書き・詩など）は残す
    static func splitParagraphs(_ input: String) -> [String] {
        let text = input.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .reReplace(#"(?m)[ \t]+$"#, "")
            .trimmed
        if text.isEmpty { return [] }
        let blocks: [String] = text.reMatch(#"\n\s*\n"#)
            ? regex(#"\n\s*\n+"#).splitString(text)
            : text.components(separatedBy: "\n")
        return blocks.compactMap { (b: String) -> String? in
            var lines = b.components(separatedBy: "\n")
                .map { $0.reReplace(#"[ \t]+"#, " ").trimmed }
                .filter { !$0.isEmpty }
            if isHardWrapped(lines) {
                var joined: [String] = []
                for l in lines {
                    if let prev = joined.last, !l.reMatch(listMark) {
                        if prev.reMatch(#"[A-Za-z]-$"#) && l.reMatch(#"^[a-z]"#) {
                            joined[joined.count - 1] = String(prev.dropLast()) + l
                        } else {
                            joined[joined.count - 1] = prev + " " + l
                        }
                    } else {
                        joined.append(l)
                    }
                }
                lines = joined
            }
            let p = lines.joined(separator: "\n")
            return p.isEmpty ? nil : p
        }
    }

    /// 段落（改行を含む）を文に分ける。改行の直後の文は br = true
    static func splitParagraphSentences(_ par: String) -> [Sentence] {
        var out: [Sentence] = []
        for (li, line) in par.components(separatedBy: "\n").enumerated() {
            for (si, s) in splitSentences(line).enumerated() {
                out.append(Sentence(text: s, br: li > 0 && si == 0))
            }
        }
        return out
    }

    // これで終わる切れ目は「文の途中」とみなす略語（小文字で比較）
    static let abbrevEnd: Set<String> = [
        "mr","mrs","ms","dr","prof","sr","jr","st","mt","vs","etc","cf","ca","approx","al",
        "fig","figs","eq","eqs","vol","vols","ch","sec","secs","ref","refs","pp","p",
        "inc","ltd","co","corp","univ","dept","gen","gov","sgt","capt","lt","col","rev",
        "jan","feb","mar","apr","jun","jul","aug","sep","sept","oct","nov","dec",
        "e.g","i.e","ph.d"
    ]
    // 直後が数字のときだけ略語とみなすもの（"No. 5"）
    static let abbrevBeforeNum: Set<String> = ["no","nos","art","tab","sect","approx"]
    static let sentenceStarters: Set<String> = Set(("The This These That Those It Its We Our They Their There Here He She His Her I In On At For As To By With From However Therefore Thus Hence Moreover Furthermore Also A An Such Some Many Most All Each Both One Two If When While Although Since Because After Before Finally First Second Third Then Yet But And Or Nor So").split(separator: " ").map(String.init))

    /// Apple の言語処理（NLTokenizer）で文に区切る
    static func rawSentences(_ text: String) -> [String] {
        let tok = NLTokenizer(unit: .sentence)
        tok.setLanguage(.english)
        tok.string = text
        var out: [String] = []
        tok.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            out.append(String(text[range]))
            return true
        }
        return out
    }

    /// 切れ目 prev|next が文の途中かどうか（略語・イニシャルなど）
    static func isFalseBreak(_ prev: String, _ next: String) -> Bool {
        let p = prev.trimmed
        let n = next.trimmed
        if n.isEmpty { return false }
        if n.reMatch(#"^[a-z0-9(,;:–—-]"#) { return true }          // 小文字・数字・記号始まり＝続き
        if !p.reMatch(#"\.["'”’)\]]?$"#) { return false }             // ! ? はそのまま文末
        guard let g = p.reGroups(#"([A-Za-z][A-Za-z.]*)\.["'”’)\]]?$"#) else { return false }
        let word = g[1]
        let w = word.lowercased()
        if abbrevEnd.contains(w) { return true }
        if abbrevBeforeNum.contains(w) && n.reMatch(#"^\d"#) { return true }
        // "U.S. National ..." は途中。次が文頭によく来る語（The, We…）なら文末
        if word.reMatch(#"^([A-Za-z]\.)+[A-Za-z]$"#) {
            let nextWord = n.reGroups(#"^[A-Za-z]+"#)?.first ?? ""
            return !sentenceStarters.contains(nextWord)
        }
        // "J. Smith" のようなイニシャル（ただし "than I." "Plan A." は文末）
        if word.reMatch(#"^[A-Z]$"#) && n.reMatch(#"^[A-Z]([a-z]|\.)"#) {
            return word != "I" && word != "A"
        }
        return false
    }

    static func splitSentences(_ text: String) -> [String] {
        let raw = rawSentences(text).filter { !$0.trimmed.isEmpty }
        var out: [String] = []
        for seg in raw {
            if let last = out.last, isFalseBreak(last, seg) {
                out[out.count - 1] = last + seg
            } else {
                out.append(seg)
            }
        }
        // 章番号だけ（"1." "IV."）や図番号だけ（"Fig. 2."）の切れ端は次の文とつなぐ
        var i = 0
        while i < out.count - 1 {
            if out[i].reMatch(#"^\s*(\d+(\.\d+)*|[IVXLC]+)\.\s*$"#)
                || out[i].reMatch(#"(?i)^\s*(Fig(ure)?s?\.?|Table|Scheme|Eq(uation)?\.?)\s*[0-9IVX]+[a-z]?\.\s*$"#) {
                out[i] += out[i + 1]
                out.remove(at: i + 1)
            } else {
                i += 1
            }
        }
        return out.map { $0.reReplace(#"\s+"#, " ").trimmed }.filter { !$0.isEmpty }
    }

    /// 訳文（日本語）を文に分ける。「。」「！」「？」と、それに続く閉じかっこで切る
    static func splitJapanese(_ text: String) -> [String] {
        var out: [String] = []
        for line in text.components(separatedBy: "\n") {
            let parts = regex(#"(?<=[。！？!?][」』）)"”’]{0,3})(?![」』）)"”’。！？!?])"#).splitString(line)
            out.append(contentsOf: parts.map { $0.trimmed }.filter { !$0.isEmpty })
        }
        return out
    }

    // MARK: 見出しの判定と辞書訳

    static let sectionName = #"(?i)^(Abstract|Introduction|Background|Related\s+Works?|Prior\s+Work|Preliminaries|Methods?|Methodology|Materials\s+and\s+Methods|Approach|Experiments?|Experimental\s+(?:Setup|Settings?|Results)|Evaluation|Results(?:\s+and\s+Discussion)?|Analysis|Discussion|Limitations|Future\s+Work|Conclusions?(?:\s+and\s+Future\s+Work)?|Summary|Acknowledge?ments?|References|Bibliography|Appendix(?:\s+[A-Z0-9]+)?|Supplementary\s+Materials?|Preface|Prologue|Epilogue|Foreword|Keywords|(?:Table\s+of\s+)?Contents)\s*[.:]?$"#
    static let numberedHead = #"^(?:\d{1,2}(?:\.\d{1,2})*\.?|[IVX]{1,5}\.|[A-H]\.)\s+[A-Z]"#
    static let chapterWord = #"(?i)^(?:Chapter|Part|Book)\s+(?:\d+|[IVXLC]+|One|Two|Three|Four|Five|Six|Seven|Eight|Nine|Ten)\b"#

    static func stripHeadNum(_ t: String) -> String {
        t.reReplace(#"^(?:\d{1,2}(?:\.\d{1,2})*\.?|[IVX]{1,5}\.|[A-H]\.)\s+"#, "")
    }

    /// 貼り付けたテキストの段落が見出しらしいか
    static func isHeadingParagraph(_ par: String) -> Bool {
        let t = par.trimmed
        if t.contains("\n") || t.count > 100 { return false }
        if t.reMatch(#"^[【\[（(『「].*[】\]）)』」]$"#) { return false }
        if stripHeadNum(t).reMatch(sectionName) { return true }
        if t.reMatch(#"[.!?…。！？,;、]["'”’)\]』」]?$"#) { return false }
        if t.reMatch(numberedHead) || t.reMatch(chapterWord) { return true }
        let words = t.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init).filter { $0.reMatch("[A-Za-z]") }
        if words.isEmpty || words.count > 10 { return false }
        if t == t.uppercased() && t.reMatch("[A-Z]{2}") { return true }
        let small = #"^(a|an|the|of|and|or|in|on|at|to|for|with|by|from|as|vs\.?|via|into)$"#
        let caps = words.filter { $0.reMatch("^[A-Z0-9]") || $0.reMatch(small) }.count
        return words.count >= 2 && caps == words.count
    }

    static let headingJa: [String: String] = [
        "abstract": "概要", "introduction": "はじめに", "background": "背景",
        "related work": "関連研究", "related works": "関連研究", "prior work": "先行研究",
        "preliminaries": "準備", "method": "手法", "methods": "手法", "methodology": "方法論",
        "materials and methods": "材料と方法", "approach": "アプローチ",
        "experiment": "実験", "experiments": "実験", "experimental setup": "実験設定",
        "experimental settings": "実験設定", "experimental setting": "実験設定",
        "experimental results": "実験結果", "evaluation": "評価", "results": "結果",
        "results and discussion": "結果と考察", "analysis": "分析", "discussion": "考察",
        "limitations": "限界", "future work": "今後の課題", "conclusion": "結論", "conclusions": "結論",
        "conclusion and future work": "結論と今後の課題", "conclusions and future work": "結論と今後の課題",
        "summary": "まとめ", "acknowledgments": "謝辞", "acknowledgements": "謝辞",
        "acknowledgment": "謝辞", "acknowledgement": "謝辞", "references": "参考文献",
        "bibliography": "参考文献", "appendix": "付録", "supplementary material": "補足資料",
        "supplementary materials": "補足資料", "preface": "序文", "prologue": "プロローグ",
        "epilogue": "エピローグ", "foreword": "序文", "keywords": "キーワード",
        "contents": "目次", "table of contents": "目次"
    ]
    static let numWords: [String: Int] = ["one": 1, "two": 2, "three": 3, "four": 4, "five": 5,
                                          "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10]

    /// 定番の見出しは辞書で訳す（Abstract → 概要）。辞書にない見出しは nil（通常の翻訳へ）
    static func translateHeadingLocally(_ text: String) -> String? {
        let t = text.trimmed
        guard let m = t.reGroups(#"^((?:\d{1,2}(?:\.\d{1,2})*\.?|[IVX]{1,5}\.|[A-H]\.)\s+)?(.*)$"#) else { return nil }
        let prefix = m[1].isEmpty ? "" : m[1].trimmed.reReplace(#"\.$"#, "") + " "
        let key = m[2].lowercased().reReplace(#"[.:]\s*$"#, "").reReplace(#"\s+"#, " ")
        if let ja = headingJa[key] { return prefix + ja }
        if let ap = key.reGroups(#"^appendix\s+([a-z0-9]+)$"#) { return "付録 " + ap[1].uppercased() }
        if let ch = t.reGroups(#"(?i)^(Chapter|Part)\s+(\d+|[IVXLC]+|\w+)\s*[.:]?\s*$"#) {
            let n = numWords[ch[2].lowercased()].map { String($0) } ?? ch[2]
            return "第\(n)" + (ch[1].lowercased() == "chapter" ? "章" : "部")
        }
        return nil
    }

    // MARK: 読み上げ用テキスト（引用を飛ばす）

    static let year = #"(?:1[89]|20)\d{2}[a-z]?"#
    static var parenCite: String {
        #"\s*\((?:e\.g\.,?\s*|i\.e\.,?\s*|see\s+|cf\.\s*)?"#
        + #"(?:[^()]*?\b"# + year + #"(?:,\s*"# + year + #")*)(?:\s*[;,]\s*[^()]*?\b"# + year + #"(?:,\s*"# + year + #")*)*\s*\)"#
    }
    static var looksCite: String {
        #"^(?:e\.g\.,?\s*|i\.e\.,?\s*|see\s+|cf\.\s*)?(?:(?:[A-Z][^;()]{0,80}?)?,?\s*"#
        + year + #"(?:,\s*"# + year + #")*\s*(?:;\s*|$))+$"#
    }

    /// 読み上げる文。(Smith et al., 2020) や [12] のような引用は読まない
    static func speechText(_ t: String) -> String {
        let cite = looksCite
        return t
            .reReplace(parenCite) { m in
                let inner = m.reReplace(#"^\s*\(|\)$"#, "").trimmed
                return inner.reMatch(cite) ? "" : m
            }
            .reReplace(#"\s*\[\s*\d{1,3}(?:\s*[,–-]\s*\d{1,3})*\s*\]"#, "")
            .reReplace(#"\s+([,.;:])"#, "$1")
            .reReplace(#"\s{2,}"#, " ")
            .trimmed
    }

    // MARK: PDF からコピーしたテキストの整形（論文として読めなかった PDF 用）

    static func looksLikeHeadingLine(_ l: String) -> Bool {
        if l.count > 70 || l.reMatch(#"[.!?…。！？,;:、]$"#) { return false }
        if l.reMatch(#"[\x{3000}-\x{30FF}\x{3400}-\x{9FFF}\x{F900}-\x{FAFF}\x{FF01}-\x{FF60}]"#) { return false }
        if l.reMatch(#"^\d+(\.\d+)*\.?\s+\S"#) { return true }
        if l.reMatch(#"^[IVXLC]+\.\s+\S"#) { return true }
        if l == l.uppercased() && l.reMatch("[A-Z]") { return true }
        let words = l.split(separator: " ").map(String.init).filter { $0.reMatch("[A-Za-z]") }
        if words.count >= 2 && words.count <= 10 {
            let caps = words.filter { $0.reMatch("^[A-Z]") }.count
            if Double(caps) / Double(words.count) >= 0.75 { return true }
        }
        return false
    }

    static func normalizeChars(_ s: String) -> String {
        s.replacingOccurrences(of: "\u{00AD}", with: "")
            .replacingOccurrences(of: "\u{200B}", with: "")
            .replacingOccurrences(of: "\u{FEFF}", with: "")
            .replacingOccurrences(of: "\u{00A0}", with: " ")
            .replacingOccurrences(of: "ﬁ", with: "fi").replacingOccurrences(of: "ﬂ", with: "fl")
            .replacingOccurrences(of: "ﬀ", with: "ff").replacingOccurrences(of: "ﬃ", with: "ffi")
            .replacingOccurrences(of: "ﬄ", with: "ffl")
    }

    static func cleanupText(_ raw: String) -> String {
        let text = normalizeChars(raw.replacingOccurrences(of: "\r\n", with: "\n"))
        let lines = text.components(separatedBy: "\n").map { $0.reReplace(#"[ \t\x{3000}]+"#, " ").trimmed }
        let pageNum = #"(?i)^[-–—(\[{\s]*(?:page|p\.?|pp\.?)?\s*\d{1,4}\s*(?:(?:of|/|-)\s*\d{1,4})?[-–—)\]}\s]*$"#
        var counts: [String: Int] = [:]
        for l in lines where !l.isEmpty && l.count <= 80 { counts[l, default: 0] += 1 }
        var kept: [String] = []
        for l in lines {
            if l.isEmpty { kept.append(""); continue }
            if l.reMatch(pageNum) { continue }
            if l.count <= 80 && (counts[l] ?? 0) >= 3 && !l.reMatch(#"[.!?…。]$"#) { continue }
            kept.append(l)
        }
        let lens = kept.filter { !$0.isEmpty }.map { $0.count }.sorted()
        let median = lens.isEmpty ? 0 : lens[lens.count / 2]
        let paraPerLine = median >= 120
        let shortEnd = max(45.0, Double(median) * 0.78)

        var paras: [String] = []
        var cur = ""
        func flush() { if !cur.trimmed.isEmpty { paras.append(cur.trimmed) }; cur = "" }
        for l in kept {
            if l.isEmpty { flush(); continue }
            if cur.isEmpty && looksLikeHeadingLine(l) { paras.append(l); continue }
            if !cur.isEmpty {
                if cur.reMatch(#"[A-Za-z]-$"#) && l.reMatch("^[a-z]") {
                    cur = String(cur.dropLast()) + l
                } else {
                    cur += " " + l
                }
            } else {
                cur = l
            }
            if paraPerLine || (l.reMatch(#"[.!?…。！？]["'”’)\]』」]?$"#) && Double(l.count) < shortEnd) { flush() }
        }
        flush()
        return paras.map { $0.reReplace(#"([a-z])- (?=[a-z])"#, "$1").reReplace(" {2,}", " ") }
            .joined(separator: "\n\n")
    }

    // MARK: テキスト → ブロック

    static func blocks(fromText text: String) -> [Block] {
        var blocks: [Block] = []
        var inRefs = false
        for p in splitParagraphs(text) {
            let isHead = isHeadingParagraph(p)
            if isHead { inRefs = p.trimmed.reMatch(#"(?i)^(\d+\.?\s+)?(References|Bibliography|Works\s+Cited)\b\.?\s*$"#) }
            var b = Block(id: blocks.count, kind: isHead ? .heading : .paragraph, text: p,
                          sentences: splitParagraphSentences(p))
            b.isReference = inRefs && !isHead
            blocks.append(b)
        }
        return prepare(blocks)
    }

    /// 見出しの辞書訳など、最初に済ませられる下ごしらえ
    static func prepare(_ input: [Block]) -> [Block] {
        var blocks = input
        for i in blocks.indices {
            blocks[i].id = i
            if blocks[i].kind == .heading, let ja = translateHeadingLocally(blocks[i].text) {
                blocks[i].groups = [TransGroup(count: max(1, blocks[i].sentences.count), ja: ja)]
            }
        }
        return blocks
    }
}

extension NSRegularExpression {
    /// 一致した位置で文字列を分割する（一致部分は捨てる）
    func splitString(_ s: String) -> [String] {
        let ns = s as NSString
        var out: [String] = []
        var last = 0
        for m in matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            out.append(ns.substring(with: NSRange(location: last, length: m.range.location - last)))
            last = m.range.location + m.range.length
        }
        out.append(ns.substring(from: last))
        return out
    }
}
