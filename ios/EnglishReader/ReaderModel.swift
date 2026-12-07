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
    private(set) var speech: [SpeechItem] = []
    private(set) var rowForSpeech: [Int] = []

    init(doc: ReaderDocument) {
        self.doc = doc
        rebuildRows()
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

    func saveProgress(_ sentence: Int) {
        doc.lastSentence = sentence
        DocumentStore.save(doc)
    }

    // MARK: 翻訳

    func startTranslation() {
        guard doc.blocks.contains(where: { $0.needsTranslation }) else { return }
        if translationConfig == nil {
            translationConfig = TranslationSession.Configuration(
                source: Locale.Language(identifier: "en"),
                target: Locale.Language(identifier: "ja"))
        } else {
            translationConfig?.invalidate()
        }
    }

    func retryFailed() {
        for i in doc.blocks.indices where doc.blocks[i].translationFailed { doc.blocks[i].translationFailed = false }
        rebuildRows()
        startTranslation()
    }

    /// 段落を訳すための入力。長い段落は文の切れ目で 1500 文字程度ずつに分ける
    private func chunks(of block: Block) -> [[Sentence]] {
        var out: [[Sentence]] = []
        var cur: [Sentence] = []
        var len = 0
        for s in block.sentences {
            if !cur.isEmpty && len + s.text.count > 1500 { out.append(cur); cur = []; len = 0 }
            cur.append(s); len += s.text.count + 1
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }

    private func joinForTranslation(_ sents: [Sentence]) -> String {
        sents.enumerated().map { k, s in (k == 0 ? "" : (s.br ? "\n" : " ")) + s.text }.joined()
    }

    /// 画面の .translationTask から呼ばれる。読んでいる位置の近くから順に訳す
    func translate(using session: TranslationSession) async {
        let currentSpeech = readingPosition
        do {
            // 初回は「英語・日本語の翻訳データをダウンロードしますか？」が表示される
            try await session.prepareTranslation()
        } catch {
            translationStatus = "翻訳の準備ができませんでした（設定アプリ → 翻訳 で英語と日本語をダウンロードしてください）"
            return
        }
        let startBlock = speech.indices.contains(currentSpeech) ? speech[currentSpeech].block : 0
        let all = doc.blocks.indices.filter { doc.blocks[$0].needsTranslation && !doc.blocks[$0].translationFailed }
        let order = all.filter { $0 >= startBlock } + all.filter { $0 < startBlock }
        var done = 0
        let batchSize = 6
        var index = 0
        while index < order.count {
            if Task.isCancelled { break }
            let batch = Array(order[index..<min(index + batchSize, order.count)])
            index += batch.count
            translationStatus = "翻訳中… \(done) / \(order.count)"

            var requests: [TranslationSession.Request] = []
            var plan: [(block: Int, chunks: [[Sentence]])] = []
            for bi in batch {
                let block = doc.blocks[bi]
                if block.isReference {
                    // 参考文献はタイトルだけを訳す
                    let title = block.refTitle ?? ""
                    plan.append((bi, [[Sentence(text: title)]]))
                    requests.append(TranslationSession.Request(sourceText: title, clientIdentifier: "\(bi):0"))
                    continue
                }
                let cs = chunks(of: block)
                plan.append((bi, cs))
                for (ci, c) in cs.enumerated() {
                    requests.append(TranslationSession.Request(sourceText: joinForTranslation(c), clientIdentifier: "\(bi):\(ci)"))
                }
            }
            do {
                let responses = try await session.translations(from: requests)
                var byID: [String: String] = [:]
                for r in responses { if let id = r.clientIdentifier { byID[id] = r.targetText } }
                for (bi, cs) in plan {
                    var groups: [TransGroup] = []
                    var ok = true
                    for (ci, c) in cs.enumerated() {
                        guard let ja = byID["\(bi):\(ci)"] else { ok = false; break }
                        let block = doc.blocks[bi]
                        if block.isReference {
                            groups.append(TransGroup(count: block.sentences.count, ja: "題：" + ja.trimmed))
                        } else if block.kind == .heading || block.kind == .title || c.count == 1 {
                            groups.append(TransGroup(count: c.count, ja: ja.trimmed))
                        } else {
                            groups.append(contentsOf: Aligner.align(en: c.map(\.text), ja: TextProcessing.splitJapanese(ja)))
                        }
                    }
                    if ok { doc.blocks[bi].groups = groups } else { doc.blocks[bi].translationFailed = true }
                }
            } catch {
                if Task.isCancelled { break }
                for bi in batch { doc.blocks[bi].translationFailed = true }
            }
            done += batch.count
            rebuildRows()
            doc.lastSentence = readingPosition
            DocumentStore.save(doc)
        }
        let failed = doc.blocks.filter { $0.translationFailed }.count
        translationStatus = failed > 0 ? "\(failed) 段落を翻訳できませんでした" : nil
    }
}
