import SwiftUI
import UniformTypeIdentifiers
import UIKit

// MARK: - ライブラリ（最初の画面）
//
// 読み込んだ文書の一覧。右上の「＋」から PDF・テキスト・URL を読み込む。
// 他のアプリ（ファイル、Safari など）の共有メニューから PDF を開いたときもここで受け取る。

@MainActor
final class ImportState: ObservableObject {
    @Published var busy = false
    @Published var message = ""
    @Published var error: String? = nil

    /// showAd = true なら、読み込んでいる間に全画面広告を出す（広告が閉じられ、読み込みも終わってから開く）
    func run(store: DocumentStore, showAd: Bool = false, onDone: @escaping (UUID) -> Void,
             _ work: @escaping @Sendable (@escaping @Sendable (String) -> Void) async throws -> ReaderDocument) {
        busy = true
        message = "読み込み中…"
        Task {
            do {
                let progress: @Sendable (String) -> Void = { s in Task { @MainActor in self.message = s } }
                // 重い処理（PDFの解析など）は画面を止めないよう別スレッドで行う
                let job = Task.detached(priority: .userInitiated) { try await work(progress) }
                if showAd { await AdManager.shared.showInterstitialAndWait() }
                let doc = try await job.value
                store.add(doc)
                busy = false
                onDone(doc.id)
            } catch {
                busy = false
                self.error = error.localizedDescription
            }
        }
    }
}

struct LibraryView: View {
    @EnvironmentObject var store: DocumentStore
    @StateObject private var importer = ImportState()
    @State private var path: [UUID] = []
    @State private var showFilePicker = false
    @State private var showPaste = false
    @State private var showURL = false

    var body: some View {
        NavigationStack(path: $path) {
            List {
                if store.summaries.isEmpty {
                    Section {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("英文を読み込みましょう").font(.headline)
                            Text("右上の ＋ から、PDF・テキスト・URL を読み込めます。英文と日本語訳が1文ずつ交互に並び、読み上げに合わせて画面が進みます。")
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 6)
                    }
                }
                ForEach(store.summaries) { s in
                    NavigationLink(value: s.id) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(s.title).font(.body).lineLimit(2)
                            Text(s.source).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                }
                .onDelete { idx in
                    let ids = idx.map { store.summaries[$0].id }
                    for id in ids { store.delete(id) }
                }
            }
            .navigationTitle("英文リーダー")
            .navigationDestination(for: UUID.self) { id in ReaderScreen(docID: id) }
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button { showFilePicker = true } label: { Label("PDF・テキストファイル", systemImage: "doc") }
                        Button { showURL = true } label: { Label("URL（Webページ・PDF）", systemImage: "link") }
                        Button { showPaste = true } label: { Label("テキストを貼り付け", systemImage: "doc.on.clipboard") }
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
            .fileImporter(isPresented: $showFilePicker, allowedContentTypes: [.pdf, .plainText, .text]) { result in
                if case .success(let url) = result { importFile(url) }
            }
            .sheet(isPresented: $showPaste) {
                PasteSheet { text, title in
                    importer.run(store: store, onDone: open) { _ in
                        try Importer.fromText(text, title: title.isEmpty ? nil : title, source: "貼り付けたテキスト")
                    }
                }
            }
            .sheet(isPresented: $showURL) {
                URLSheet { url in
                    importer.run(store: store, showAd: true, onDone: open) { progress in
                        try await Importer.fromURL(url, progress: progress)
                    }
                }
            }
            .overlay {
                if importer.busy {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text(importer.message).font(.subheadline)
                    }
                    .padding(24)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                }
            }
            .alert("読み込めませんでした", isPresented: Binding(get: { importer.error != nil }, set: { if !$0 { importer.error = nil } })) {
                Button("OK") { importer.error = nil }
            } message: {
                Text(importer.error ?? "")
            }
            .onOpenURL { url in importFile(url) }
        }
    }

    private func open(_ id: UUID) { path = [id] }

    /// ファイルを一時フォルダにコピーしてから読み込む（他のアプリのファイルは直接読めないことがあるため）
    private func importFile(_ url: URL) {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "-" + url.lastPathComponent)
        do {
            try FileManager.default.copyItem(at: url, to: tmp)
        } catch {
            importer.error = "ファイルを開けませんでした：\(error.localizedDescription)"
            return
        }
        let name = url.deletingPathExtension().lastPathComponent
        let isPDF = url.pathExtension.lowercased() == "pdf"
        importer.run(store: store, showAd: isPDF, onDone: open) { progress in
            defer { try? FileManager.default.removeItem(at: tmp) }
            if isPDF {
                return try await Importer.fromPDF(url: tmp, displayName: name, progress: progress)
            }
            let data = try Data(contentsOf: tmp)
            let text = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
            return try Importer.fromText(text, title: name, source: url.lastPathComponent)
        }
    }
}

struct PasteSheet: View {
    var onSubmit: (String, String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var title = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("タイトル（省略可）") { TextField("例：ニュース記事", text: $title) }
                Section {
                    TextEditor(text: $text).frame(minHeight: 260)
                    Button("クリップボードから貼り付け") { text = UIPasteboard.general.string ?? text }
                } header: {
                    Text("英文")
                } footer: {
                    Text("空行で段落が分かれます。段落の中の改行はそのまま残ります。")
                }
            }
            .navigationTitle("テキストを貼り付け")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("キャンセル") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("読み込む") { dismiss(); onSubmit(text, title) }
                        .disabled(text.trimmed.isEmpty)
                }
            }
        }
    }
}

struct URLSheet: View {
    var onSubmit: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var url = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("https://", text: $url)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } footer: {
                    Text("Webページは本文だけを取り出します。PDFのURL（arXiv の論文ページも）はPDFとして読み込みます。")
                }
            }
            .navigationTitle("URLから読み込む")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("キャンセル") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("読み込む") { dismiss(); onSubmit(url) }.disabled(url.trimmed.isEmpty)
                }
            }
            .onAppear {
                if url.isEmpty, let s = UIPasteboard.general.string, s.hasPrefix("http") { url = s }
            }
        }
    }
}
