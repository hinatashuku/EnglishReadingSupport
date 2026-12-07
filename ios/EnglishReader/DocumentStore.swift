import Foundation

// MARK: - 保存（ライブラリ）
//
// アプリの書類フォルダに、文書ごとのフォルダを作って保存する。
//   Documents/Library/<文書ID>/doc.json   … 本文・翻訳（翻訳はキャッシュとして再利用）
//   Documents/Library/<文書ID>/meta.json  … 一覧表示用の小さな情報
//   Documents/Library/<文書ID>/fig0.jpg … … 図の画像

@MainActor
final class DocumentStore: ObservableObject {
    @Published var summaries: [DocumentSummary] = []

    nonisolated static var root: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return docs.appendingPathComponent("Library", isDirectory: true)
    }

    nonisolated static func folder(for id: UUID) -> URL {
        root.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    init() { reload() }

    func reload() {
        let fm = FileManager.default
        try? fm.createDirectory(at: Self.root, withIntermediateDirectories: true)
        let dirs = (try? fm.contentsOfDirectory(at: Self.root, includingPropertiesForKeys: nil)) ?? []
        let dec = JSONDecoder()
        summaries = dirs.compactMap { (dir: URL) -> DocumentSummary? in
            guard let data = try? Data(contentsOf: dir.appendingPathComponent("meta.json")) else { return nil }
            return try? dec.decode(DocumentSummary.self, from: data)
        }.sorted { $0.createdAt > $1.createdAt }
    }

    nonisolated static func save(_ doc: ReaderDocument) {
        let dir = folder(for: doc.id)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let enc = JSONEncoder()
        if let data = try? enc.encode(doc) { try? data.write(to: dir.appendingPathComponent("doc.json"), options: .atomic) }
        let meta = DocumentSummary(id: doc.id, title: doc.title, source: doc.source, createdAt: doc.createdAt)
        if let data = try? enc.encode(meta) { try? data.write(to: dir.appendingPathComponent("meta.json"), options: .atomic) }
    }

    nonisolated static func load(_ id: UUID) -> ReaderDocument? {
        guard let data = try? Data(contentsOf: folder(for: id).appendingPathComponent("doc.json")) else { return nil }
        return try? JSONDecoder().decode(ReaderDocument.self, from: data)
    }

    func add(_ doc: ReaderDocument) {
        Self.save(doc)
        reload()
    }

    func delete(_ id: UUID) {
        try? FileManager.default.removeItem(at: Self.folder(for: id))
        reload()
    }
}
