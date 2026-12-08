import Foundation

// MARK: - 文書のデータ構造
//
// 読み込んだ英文は「ブロック」の並びとして保存する。
//   title   : 論文タイトル
//   heading : 見出し（Abstract / 1 Introduction など）
//   paragraph : 本文の段落
//   figure  : 図・表（画像＋キャプション。キャプションは訳すが読み上げない）
//             数式も figure として画像だけ持つ（equationWidth あり。訳さない・読み上げない）
//   参考文献は paragraph（isReference）で1件1ブロック。タイトルだけ訳す
// 各ブロックは文（Sentence）に分けて持ち、翻訳結果は TransGroup として保存する。

/// 1文。br = 段落内の改行の直後から始まる文（表示で改行を保つため）
struct Sentence: Codable, Hashable {
    var text: String
    var br: Bool = false
}

/// 訳の単位。英文 count 文ぶんに、訳 ja を対応させる。
/// ふつうは count = 1（英1文→日1文）。訳側で2文が1文にまとまったときだけ 2 以上になる。
struct TransGroup: Codable, Hashable {
    var count: Int
    var ja: String
}

enum BlockKind: String, Codable {
    case title, heading, paragraph, figure
}

struct Block: Codable, Identifiable {
    var id: Int
    var kind: BlockKind
    var text: String                 // 英文（図ならキャプション）
    var sentences: [Sentence]
    var figureFile: String? = nil    // 図の画像ファイル名（文書フォルダ内）
    var isTable: Bool = false
    var isReference: Bool = false    // 参考文献リスト（読み上げ・翻訳しない）
    var groups: [TransGroup]? = nil  // 翻訳結果（nil = まだ訳していない）
    var translationFailed: Bool = false
    /// 参考文献1件のタイトル（これだけを訳して「題：…」と表示する）
    var refTitle: String? = nil
    /// 数式の画像の表示幅（PDF上のポイント）。nil でなければ数式のブロック（訳さない・読み上げない）
    var equationWidth: Double? = nil

    var isEquation: Bool { equationWidth != nil }
    /// 読み上げの対象か
    var isReadable: Bool { kind != .figure && !isReference }
    /// 翻訳の対象か（参考文献はタイトルがあるときだけ）
    var needsTranslation: Bool {
        guard groups == nil && !sentences.isEmpty else { return false }
        return !isReference || !(refTitle ?? "").isEmpty
    }
}

struct ReaderDocument: Codable, Identifiable {
    var id: UUID
    var title: String
    var source: String               // ファイル名や URL
    var createdAt: Date
    var blocks: [Block]
    var lastSentence: Int = 0        // 前回どこまで読んだか（全体の文番号）
    /// ハイライト（お気に入り）。キーは "ブロック番号:文番号"（その行の最初の文）。古い文書には無いので省略可にしている
    var notes: [String: StickyNote]? = nil
}

/// 文につけるハイライト（お気に入り）。text は以前の付箋のメモ（今は使わない）
struct StickyNote: Codable, Hashable {
    var text: String
    var color: String = "yellow"
    var createdAt: Date = Date()

    static let colors: [(id: String, name: String)] = [
        ("yellow", "黄"), ("pink", "ピンク"), ("blue", "青"), ("green", "緑")
    ]
}

/// 一覧表示用の軽い情報
struct DocumentSummary: Codable, Identifiable, Hashable {
    var id: UUID
    var title: String
    var source: String
    var createdAt: Date
}

// MARK: - 表示・読み上げ用の「行」
//
// 画面には、ブロックを「行」に展開して並べる。対訳ペア1組が1行。
// 1行ずつに ID を振っておくと、読み上げに合わせてその行へスクロールできる。

struct SpeechItem {
    var block: Int
    var sentence: Int
}

enum RowContent {
    case title(String, ja: String?)
    case heading(String, ja: String?)
    case figureImage(file: String?, isTable: Bool, eqWidth: Double?)
    /// 英文 sentences[from..<to] と、その訳
    case pair(from: Int, to: Int, ja: String?, pending: Bool, failed: Bool)
}

struct Row: Identifiable {
    var id: Int
    var block: Int
    var firstInBlock: Bool
    var content: RowContent
    /// この行に含まれる読み上げ文の全体番号（読まない行は空）
    var speechRange: Range<Int>
}
