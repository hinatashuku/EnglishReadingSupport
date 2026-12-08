import Foundation
import SwiftUI
import Translation

// MARK: - 読んでいる文書の状態と翻訳
//
// ・文書（ブロックの並び）を、画面に並べる「行」と、読み上げる「文の一覧」に展開する
// ・Apple の翻訳（端末内で動く無料の翻訳）で、まだ訳していない段落を訳す
//   訳は文書と一緒に保存されるので、同じ文書をもう一度開いても訳し直さない

@MainActor
final class ReaderModel: ObservableObject {
    @Published private(set) var doc: ReaderDocument
    @Published private(set) var rows: [Row] = []
    @Published var translationStatus: String? = nil
    /// これを設定（または invalidate）すると、画面側の .translationTask が翻訳を始める
    @Published var translationConfig: TranslationSession.Configuration? = nil

    /// 読んでいる文の番号（翻訳をこの近くから始めるため）
    var readingPosition = 0
    @Published private(set) var chapters: [Chapter] = []
    /// 表示中の章（-1 = 全文を表示）
    @Published var currentChapter: Int = -1
    private var blockChapter: [Int] = []
    private(set) var speech: [SpeechItem] = []
    private(set) var rowForSpeech: [Int] = []

    init(doc: ReaderDocument) {
        self.doc = doc
        rebuildRows()
        detectChapters()
    }

    var folder: URL { DocumentStore.folder(for: doc.id) }

    /// 読み上げる文（引用などを除いたもの）
    var speechTexts: [String] {
        speech.map { TextProcessing.speechText(doc.blocks[$0.block].sentences[$0.sentence].text) }
    }

    /// 目次に出す見出し（見出しと、その最初の文番号）
    var outline: [(title: String, ja: String?, speechIndex: Int, rowID: Int)] {
        rows.compactMap { (row: Row) -> (title: String, ja: String?, speechIndex: Int, rowID: Int)? in
            switch row.content {
            case .heading(let t, let ja), .title(let t, let ja):
                return (t, ja, row.speechRange.lowerBound, row.id)
            default:
                return nil
            }
        }
    }

    func rebuildRows() {
        var rows: [Row] = []
        var speech: [SpeechItem] = []
        var rowForSpeech: [Int] = []

        for (bi, b) in doc.blocks.enumerated() {
            let base = speech.count
            if b.isReadable {
                for si in b.sentences.indices { speech.append(SpeechItem(block: bi, sentence: si)) }
            }
            func range(_ from: Int, _ to: Int) -> Range<Int> {
                b.isReadable ? (base + from)..<(base + to) : base..<base
            }
            func add(_ content: RowContent, _ r: Range<Int>, first: Bool) {
                let id = rows.count
                rows.append(Row(id: id, block: bi, firstInBlock: first, content: content, speechRange: r))
                for _ in r { rowForSpeech.append(id) }
            }
            let jaAll = b.groups?.map(\.ja).joined()
            switch b.kind {
            case .title:
                add(.title(b.text, ja: jaAll), range(0, b.sentences.count), first: true)
            case .heading:
                add(.heading(b.text, ja: jaAll), range(0, b.sentences.count), first: true)
            case .figure, .paragraph:
                var first = true
                if b.kind == .figure {
                    add(.figureImage(file: b.figureFile, isTable: b.isTable, eqWidth: b.equationWidth), base..<base, first: true)
                    first = false
                }
                // 訳の組（groups）ごとに1行。まだ訳がなければ1文ずつ
                var groups: [TransGroup?] = b.sentences.map { _ in nil }
                if let g = b.groups, g.reduce(0, { $0 + $1.count }) == b.sentences.count {
                    groups = g
                }
                var from = 0
                for g in groups {
                    let n = g?.count ?? 1
                    let to = from + n
                    add(.pair(from: from, to: to, ja: g?.ja,
                              pending: g == nil && b.needsTranslation && !b.translationFailed,
                              failed: g == nil && b.translationFailed),
                        range(from, to), first: first)
                    first = false
                    from = to
                }
            }
        }
        self.rows = rows
        self.speech = speech
        self.rowForSpeech = rowForSpeech
    }

    func rowID(forSpeech i: Int) -> Int? {
        rowForSpeech.indices.contains(i) ? rowForSpeech[i] : nil
    }

    // MARK: 付箋

    static func noteKey(block: Int, sentence: Int) -> String { "\(block):\(sentence)" }

    func note(block: Int, sentence: Int) -> StickyNote? {
        doc.notes?[Self.noteKey(block: block, sentence: sentence)]
    }

    /// 付箋を保存する。text が空なら削除する
    func setNote(block: Int, sentence: Int, text: String, color: String) {
        let key = Self.noteKey(block: block, sentence: sentence)
        var notes = doc.notes ?? [:]
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty {
            notes[key] = nil
        } else {
            var n = notes[key] ?? StickyNote(text: t)
            n.text = t
            n.color = color
            notes[key] = n
        }
        doc.notes = notes.isEmpty ? nil : notes
        DocumentStore.save(doc)
    }

    /// 付箋の一覧（文書の順）。行の ID と、読み上げの文番号つき
    var noteList: [(key: String, note: StickyNote, rowID: Int, speechIndex: Int, english: String)] {
        guard let notes = doc.notes, !notes.isEmpty else { return [] }
        var out: [(key: String, note: StickyNote, rowID: Int, speechIndex: Int, english: String)] = []
        for row in rows {
            guard case .pair(let from, _, _, _, _) = row.content,
                  let n = notes[Self.noteKey(block: row.block, sentence: from)] else { continue }
            let s = doc.blocks[row.block].sentences
            out.append((Self.noteKey(block: row.block, sentence: from), n, row.id, row.speechRange.lowerBound,
                        s.indices.contains(from) ? s[from].text : ""))
        }
        return out
    }

    func saveProgress(_ sentence: Int) {
        doc.lastSentence = sentence
        DocumentStore.save(doc)
    }

    // MARK: 翻訳

    func startTranslation() {
        guard doc.blocks.contains(where: { $0.needsTranslation }) else { return }
        if translationConfig == nil {
            translationConfig = Self.makeConfiguration()
        } else {
            translationConfig?.invalidate()
        }
    }

    /// 英語→日本語の翻訳設定。iOS 26.4 以降は「速さ優先（従来の翻訳モデル）」を明示する。
    /// 何も指定しないと、Apple Intelligence 対応の iPhone では大きなモデル（高品質だが遅い）が使われることがある。
    static func makeConfiguration() -> TranslationSession.Configuration {
        let en = Locale.Language(identifier: "en"), ja = Locale.Language(identifier: "ja")
        #if compiler(>=6.3)
        if #available(iOS 26.4, *) {
            let quality = UserDefaults.standard.bool(forKey: AppSettings.translationQualityKey)
            return TranslationSession.Configuration(source: en, target: ja,
                                                    preferredStrategy: quality ? .highFidelity : .lowLatency)
        }
        #endif
        return TranslationSession.Configuration(source: en, target: ja)
    }

    /// 設定で翻訳の方式を変えたとき（まだ訳していない部分から新しい方式で訳す）
    func translationSettingChanged() {
        guard translationConfig != nil else { return }
        translationConfig = Self.makeConfiguration()
    }

    func retryFailed() {
        for i in doc.blocks.indices where doc.blocks[i].translationFailed { doc.blocks[i].translationFailed = false }
        rebuildRows()
        startTranslation()
    }

    /// 段落を訳すための入力。長い段落は文の切れ目で 800 文字程度ずつに分ける（長い文を一度に訳すほど遅くなるため）
    private func chunks(of block: Block) -> [[Sentence]] {
        var out: [[Sentence]] = []
        var cur: [Sentence] = []
        var len = 0
        for s in block.sentences {
            if !cur.isEmpty && len + s.text.count > 800 { out.append(cur); cur = []; len = 0 }
            cur.append(s); len += s.text.count + 1
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }

    private func joinForTranslation(_ sents: [Sentence]) -> String {
        sents.enumerated().map { k, s in (k == 0 ? "" : (s.br ? "\n" : " ")) + s.text }.joined()
    }

    /// 画面の .translationTask から呼ばれる。読んでいる位置の近くから順に訳す。
    /// 訳は段落ごとに届いた順で画面に出す（全部そろうまで待たない）。
    func translate(using session: TranslationSession) async {
        do {
            // 初回は「英語・日本語の翻訳データをダウンロードしますか？」が表示される
            try await session.prepareTranslation()
        } catch {
            translationStatus = "翻訳の準備ができませんでした（設定アプリ → 翻訳 で英語と日本語をダウンロードしてください）"
            return
        }
        let currentSpeech = readingPosition
        let startBlock = speech.indices.contains(currentSpeech) ? speech[currentSpeech].block : 0
        let all = doc.blocks.indices.filter { doc.blocks[$0].needsTranslation && !doc.blocks[$0].translationFailed }
        // いま読んでいる段落の少し手前から → 最後まで → 先頭に戻って残り
        let from = max(0, startBlock - 2)
        let order = all.filter { $0 >= from } + all.filter { $0 < from }
        let total = order.count
        var done = 0
        var lastSave = Date()
        let batchSize = 12
        var index = 0
        while index < order.count {
            if Task.isCancelled { break }
            let batch = Array(order[index..<min(index + batchSize, order.count)])
            index += batch.count
            translationStatus = "翻訳中… \(done) / \(total) 段落"

            var requests: [TranslationSession.Request] = []
            var plan: [Int: [[Sentence]]] = [:]
            for bi in batch {
                let block = doc.blocks[bi]
                if block.isReference {
                    // 参考文献はタイトルだけを訳す
                    plan[bi] = [[Sentence(text: block.refTitle ?? "")]]
                    requests.append(TranslationSession.Request(sourceText: block.refTitle ?? "", clientIdentifier: "\(bi):0"))
                    continue
                }
                let cs = chunks(of: block)
                plan[bi] = cs
                for (ci, c) in cs.enumerated() {
                    requests.append(TranslationSession.Request(sourceText: joinForTranslation(c), clientIdentifier: "\(bi):\(ci)"))
                }
            }
            var received: [Int: [Int: String]] = [:]     // 段落 → (かたまり番号 → 訳)
            do {
                // 1件訳せるたびに受け取る
                for try await r in session.translate(batch: requests) {
                    guard let id = r.clientIdentifier else { continue }
                    let parts = id.split(separator: ":").compactMap { Int($0) }
                    guard parts.count == 2, let cs = plan[parts[0]] else { continue }
                    let bi = parts[0]
                    received[bi, default: [:]][parts[1]] = r.targetText
                    if received[bi]!.count == cs.count {
                        finishBlock(bi, chunks: cs, translations: received[bi]!)
                        plan[bi] = nil
                        done += 1
                        translationStatus = "翻訳中… \(done) / \(total) 段落"
                        rebuildRows()
                    }
                }
            } catch {
                if Task.isCancelled { break }
            }
            // 届かなかった段落は失敗として残す（下のバーから再試行できる）
            for bi in plan.keys { doc.blocks[bi].translationFailed = true }
            if !plan.isEmpty { done += plan.count; rebuildRows() }
            if Date().timeIntervalSince(lastSave) > 3 || index >= order.count {
                doc.lastSentence = readingPosition
                DocumentStore.save(doc)
                lastSave = Date()
            }
        }
        doc.lastSentence = readingPosition
        DocumentStore.save(doc)
        let failed = doc.blocks.filter { $0.translationFailed }.count
        translationStatus = failed > 0 ? "\(failed) 段落を翻訳できませんでした" : nil
    }

    private func finishBlock(_ bi: Int, chunks cs: [[Sentence]], translations: [Int: String]) {
        let block = doc.blocks[bi]
        var groups: [TransGroup] = []
        for (ci, c) in cs.enumerated() {
            let ja = translations[ci] ?? ""
            if block.isReference {
                groups.append(TransGroup(count: block.sentences.count, ja: "題：" + ja.trimmed))
            } else if block.kind == .heading || block.kind == .title || c.count == 1 {
                groups.append(TransGroup(count: c.count, ja: ja.trimmed))
            } else {
                groups.append(contentsOf: Aligner.align(en: c.map(\.text), ja: TextProcessing.splitJapanese(ja)))
            }
        }
        doc.blocks[bi].groups = groups
    }

    // MARK: 章（Web版と同じ分け方）
    //
    // 大見出し（Abstract / 1 Introduction / Chapter 2 など）で区切り、本文が短すぎる章（1200字未満）は
    // 次の章とまとめる。章が2つ以上あれば、1章ずつ表示して、読み上げが次の章に進むと自動でページを送る。

    struct Chapter {
        var title: String
        var startBlock: Int
        var endBlock: Int          // この番号の手前まで
        var startSpeech: Int
    }

    static let minChapterChars = 1200
    static let topNumberedHead = #"^(?:\d{1,2}\.?|[IVX]{1,5}\.)\s+[A-Z]"#

    static func isChapterHead(_ b: Block) -> Bool {
        guard b.kind == .heading else { return false }
        let t = b.text.trimmed
        return TextProcessing.stripHeadNum(t).reMatch(TextProcessing.sectionName)
            || t.reMatch(topNumberedHead) || t.reMatch(TextProcessing.chapterWord)
    }

    func detectChapters() {
        let blocks = doc.blocks
        var starts = [0]
        for (i, b) in blocks.enumerated() where i > 0 && Self.isChapterHead(b) { starts.append(i) }
        var spans: [Chapter] = starts.enumerated().map { ci, s in
            Chapter(title: blocks.indices.contains(s) && blocks[s].kind == .heading ? blocks[s].text : "（冒頭）",
                    startBlock: s, endBlock: ci + 1 < starts.count ? starts[ci + 1] : blocks.count, startSpeech: 0)
        }
        func contentLen(_ c: Chapter) -> Int {
            (c.startBlock..<c.endBlock).reduce(0) { n, i in blocks[i].kind == .heading ? n : n + blocks[i].text.count }
        }
        // 短すぎる章は次の章とまとめる
        var merged: [Chapter] = []
        var k = 0
        while k < spans.count {
            var sp = spans[k]
            while contentLen(sp) < Self.minChapterChars && k + 1 < spans.count {
                let next = spans[k + 1]
                sp.title = sp.title == "（冒頭）" ? next.title : sp.title + " / " + next.title
                sp.endBlock = next.endBlock
                k += 1
            }
            merged.append(sp)
            k += 1
        }
        // 最後の章が短すぎれば前の章とまとめる
        while merged.count >= 2 && contentLen(merged[merged.count - 1]) < Self.minChapterChars {
            let tail = merged.removeLast()
            merged[merged.count - 1].endBlock = tail.endBlock
        }
        spans = merged
        blockChapter = Array(repeating: 0, count: blocks.count)
        for (ci, c) in spans.enumerated() {
            for i in c.startBlock..<c.endBlock { blockChapter[i] = ci }
            spans[ci].startSpeech = speech.firstIndex(where: { $0.block >= c.startBlock && $0.block < c.endBlock })
                ?? speech.firstIndex(where: { $0.block >= c.startBlock }) ?? max(0, speech.count - 1)
        }
        chapters = spans
        currentChapter = spans.count >= 2 ? chapter(ofSpeech: doc.lastSentence) : -1
    }

    func chapter(ofSpeech i: Int) -> Int {
        guard speech.indices.contains(i), blockChapter.indices.contains(speech[i].block) else { return 0 }
        return blockChapter[speech[i].block]
    }

    func chapter(ofBlock b: Int) -> Int {
        blockChapter.indices.contains(b) ? blockChapter[b] : 0
    }

    /// 画面に出す行（章ごと表示のときはその章の行だけ）
    var visibleRows: [Row] {
        guard currentChapter >= 0, chapters.indices.contains(currentChapter) else { return rows }
        let c = chapters[currentChapter]
        return rows.filter { $0.block >= c.startBlock && $0.block < c.endBlock }
    }
}
