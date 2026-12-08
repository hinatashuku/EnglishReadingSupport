import SwiftUI
import Translation
import UIKit

// MARK: - 対訳ビュー（読む画面）
//
// 英文1文 → 日本語訳1文 を交互に並べる。読み上げ中の文は薄い色でハイライトし、
// その文が画面の上から 3 割ほどの位置に来るよう自動でスクロールする。
// 文をタップすると、そこから読み上げる。自分でスクロールした直後は自動スクロールを少し控える。

/// 文書を読み込んでから ReaderView を表示する
struct ReaderScreen: View {
    let docID: UUID
    @State private var doc: ReaderDocument? = nil
    @State private var failed = false

    var body: some View {
        Group {
            if let doc {
                ReaderView(doc: doc)
            } else if failed {
                ContentUnavailableView("文書を開けませんでした", systemImage: "exclamationmark.triangle")
            } else {
                ProgressView()
            }
        }
        .task {
            if doc == nil {
                let id = docID
                let loaded = await Task.detached { DocumentStore.load(id) }.value
                if let loaded { doc = loaded } else { failed = true }
            }
        }
    }
}

struct ReaderView: View {
    @StateObject private var model: ReaderModel
    @EnvironmentObject var speech: SpeechController
    @Environment(\.colorScheme) private var scheme

    @AppStorage(AppSettings.fontSizeKey) private var fontSize = AppSettings.defaultFontSize
    @AppStorage(AppSettings.highlightKey) private var highlight = "yellow"
    @AppStorage(AppSettings.showJaKey) private var showJa = true
    @AppStorage(AppSettings.autoScrollKey) private var autoScroll = true
    @AppStorage(AppSettings.translationQualityKey) private var translationHighQuality = false

    @State private var userScrolledAt = Date.distantPast
    @State private var showSettings = false
    @State private var showOutline = false
    @State private var jumpRow: Int? = nil
    /// true のとき、jumpRow へは「画面の上から3割」の位置に合わせて移動する（現在地点へ戻るとき）
    @State private var jumpToReadingPoint = false
    @State private var noteTarget: NoteTarget? = nil
    @State private var zoomFile: String? = nil
    @State private var exportURL: URL? = nil
    @State private var exporting = false
    @State private var exportFailed = false

    init(doc: ReaderDocument) {
        _model = StateObject(wrappedValue: ReaderModel(doc: doc))
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(model.visibleRows) { row in
                        RowView(row: row,
                                block: model.doc.blocks[row.block],
                                activeIndex: row.speechRange.contains(speech.current) ? speech.current : nil,
                                fontSize: fontSize,
                                highlight: AppSettings.highlightColor(highlight, dark: scheme == .dark),
                                showJa: showJa,
                                folder: model.folder,
                                onTap: { speech.play(from: $0) },
                                onImageTap: { zoomFile = $0 },
                                note: noteForRow(row),
                                onNote: { noteTarget = noteTargetForRow(row) })
                            .id(row.id)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 60)
            }
            .onScrollPhaseChange { _, phase in
                if phase == .interacting { userScrolledAt = Date() }
            }
            .onChange(of: speech.current) { _, new in
                model.readingPosition = new
                // 読み上げが次の章に進んだら、自動でページ（章）を送る
                var chapterChanged = false
                if model.currentChapter >= 0 {
                    let c = model.chapter(ofSpeech: new)
                    if c != model.currentChapter { model.currentChapter = c; chapterChanged = true }
                }
                guard let id = model.rowID(forSpeech: new) else { return }
                if chapterChanged {
                    // 新しい章の行が並ぶのを待ってから移動する
                    DispatchQueue.main.async { proxy.scrollTo(id, anchor: UnitPoint(x: 0.5, y: 0.3)) }
                    return
                }
                guard autoScroll, Date().timeIntervalSince(userScrolledAt) > 4 else { return }
                withAnimation(.easeInOut(duration: 0.4)) {
                    proxy.scrollTo(id, anchor: UnitPoint(x: 0.5, y: 0.3))
                }
            }
            .onChange(of: jumpRow) { _, id in
                guard let id else { return }
                let anchor = jumpToReadingPoint ? UnitPoint(x: 0.5, y: 0.3) : .top
                DispatchQueue.main.async { withAnimation(.easeInOut(duration: 0.3)) { proxy.scrollTo(id, anchor: anchor) } }
                jumpRow = nil
                jumpToReadingPoint = false
            }
            .onAppear {
                // 前回読んでいた位置へ
                if let id = model.rowID(forSpeech: model.doc.lastSentence), model.doc.lastSentence > 0 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { proxy.scrollTo(id, anchor: UnitPoint(x: 0.5, y: 0.3)) }
                }
            }
        }
        .safeAreaInset(edge: .top) { if model.chapters.count >= 2 { chapterBar } }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 0) {
                playerBar
                BannerAdView().frame(height: 50).frame(maxWidth: .infinity).background(.bar)
            }
        }
        .navigationTitle(model.doc.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                exportMenu
                Button { showOutline = true } label: { Image(systemName: "list.bullet") }
                Button { showSettings = true } label: { Image(systemName: "textformat.size") }
            }
        }
        .sheet(isPresented: $showSettings) { SettingsView().presentationDetents([.medium, .large]) }
        .sheet(isPresented: $showOutline) { outlineSheet }
        .sheet(isPresented: Binding(get: { zoomFile != nil }, set: { if !$0 { zoomFile = nil } })) {
            if let f = zoomFile, let img = UIImage(contentsOfFile: model.folder.appendingPathComponent(f).path) {
                ZoomImageView(image: img)
            }
        }
        // 書き出したファイルを共有シートで渡す（ファイルに保存・AirDrop・印刷など）
        .sheet(isPresented: Binding(get: { exportURL != nil }, set: { if !$0 { exportURL = nil } })) {
            if let url = exportURL { ShareSheet(items: [url]) }
        }
        .sheet(item: $noteTarget) { t in
            NoteEditor(target: t) { text, color in
                model.setNote(block: t.block, sentence: t.sentence, text: text, color: color)
            }
            .presentationDetents([.medium])
        }
        .alert("書き出せませんでした", isPresented: $exportFailed) { Button("OK") {} }
        // Apple の翻訳（端末内・無料）。translationConfig が設定されると動き出す
        .translationTask(model.translationConfig) { session in
            await model.translate(using: session)
        }
        .onChange(of: translationHighQuality) { _, _ in model.translationSettingChanged() }
        .onAppear {
            speech.load(texts: model.speechTexts, start: model.doc.lastSentence, title: model.doc.title)
            model.readingPosition = model.doc.lastSentence
            model.startTranslation()
        }
        .onDisappear {
            model.saveProgress(speech.current)
            speech.stop()
        }
    }

    // MARK: 書き出し

    private var exportMenu: some View {
        Menu {
            Button { export(pdf: true) } label: { Label("対訳PDFを書き出す", systemImage: "doc.richtext") }
            Button { export(pdf: false) } label: { Label("テキストで書き出す", systemImage: "doc.plaintext") }
            if model.translationStatus != nil {
                Text("まだ訳していない部分は英文のみになります")
            }
        } label: {
            if exporting { ProgressView() } else { Image(systemName: "square.and.arrow.up") }
        }
        .disabled(exporting)
    }

    private func export(pdf: Bool) {
        exporting = true
        // 「作成中」の表示を先に出してから、ファイルを作る
        Task { @MainActor in
            await Task.yield()
            let url = pdf ? Exporter.pdf(doc: model.doc, folder: model.folder)
                          : Exporter.text(doc: model.doc)
            exporting = false
            if let url { exportURL = url } else { exportFailed = true }
        }
    }

    // MARK: 上の章送りバー（Web版と同じ：1章ずつ表示し、前後の章へ送る）

    private var chapterBar: some View {
        HStack(spacing: 10) {
            Button { setChapter((model.currentChapter >= 0 ? model.currentChapter : model.chapter(ofSpeech: speech.current)) - 1) } label: {
                Image(systemName: "chevron.left")
            }
            .disabled(model.currentChapter == 0)
            Menu {
                Button("全文を表示（スクロール）") { setChapter(-1) }
                ForEach(Array(model.chapters.enumerated()), id: \.offset) { i, c in
                    Button(c.title) { setChapter(i) }
                }
            } label: {
                VStack(spacing: 1) {
                    Text(model.currentChapter >= 0 && model.chapters.indices.contains(model.currentChapter)
                         ? model.chapters[model.currentChapter].title : "全文を表示")
                        .font(.subheadline.weight(.medium)).lineLimit(1)
                    Text(model.currentChapter >= 0 ? "\(model.currentChapter + 1) / \(model.chapters.count) 章" : "全 \(model.chapters.count) 章")
                        .font(.caption2).foregroundStyle(.secondary).monospacedDigit()
                }
                .frame(maxWidth: .infinity)
            }
            Button { setChapter((model.currentChapter >= 0 ? model.currentChapter : model.chapter(ofSpeech: speech.current)) + 1) } label: {
                Image(systemName: "chevron.right")
            }
            .disabled(model.currentChapter == model.chapters.count - 1)
        }
        .font(.title3)
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .background(.bar)
    }

    /// 章を切り替える（-1 = 全文表示）。手動で章を送ったら、その章の先頭の文へ移る
    private func setChapter(_ c: Int) {
        guard model.chapters.count >= 2 else { return }
        let target = c == -1 ? -1 : min(max(0, c), model.chapters.count - 1)
        guard target != model.currentChapter else { return }
        model.currentChapter = target
        if target == -1 {
            jumpRow = model.rowID(forSpeech: speech.current)
            return
        }
        let start = model.chapters[target].startSpeech
        speech.move(to: start)
        jumpRow = model.visibleRows.first?.id
    }

    // MARK: 下の再生バー

    private var playerBar: some View {
        VStack(spacing: 6) {
            if let status = model.translationStatus {
                HStack {
                    Text(status).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    if status.contains("できません") {
                        Button("再試行") { model.retryFailed() }.font(.caption)
                    }
                }
            }
            HStack(spacing: 28) {
                // 現在地点（読み上げ中の文）に戻る
                Button { goToReadingPoint() } label: { Image(systemName: "scope") }
                    .accessibilityLabel("現在地点に戻る")
                Button { speech.previous() } label: { Image(systemName: "backward.end.fill") }
                Button { speech.toggle() } label: {
                    Image(systemName: speech.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                        .font(.system(size: 44))
                }
                Button { speech.next() } label: { Image(systemName: "forward.end.fill") }
                // 左右の釣り合いをとるための空き
                Image(systemName: "scope").hidden()
            }
            .font(.title2)
            Text("\(min(speech.current + 1, max(speech.count, 1))) / \(speech.count) 文")
                .font(.caption2).foregroundStyle(.secondary).monospacedDigit()
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 8)
        .padding(.bottom, 4)
        .background(.bar)
    }

    // MARK: 現在地点・付箋

    /// 読み上げ中（止めているときは最後に読んだ）文へ戻る。別の章を見ていたらその章に切り替える
    private func goToReadingPoint() {
        if model.currentChapter >= 0 {
            model.currentChapter = model.chapter(ofSpeech: speech.current)
        }
        userScrolledAt = .distantPast          // 自動スクロールもすぐ再開する
        jumpToReadingPoint = true
        jumpRow = model.rowID(forSpeech: speech.current)
    }

    private func noteForRow(_ row: Row) -> StickyNote? {
        guard case .pair(let from, _, _, _, _) = row.content else { return nil }
        return model.note(block: row.block, sentence: from)
    }

    private func noteTargetForRow(_ row: Row) -> NoteTarget? {
        guard case .pair(let from, let to, _, _, _) = row.content else { return nil }
        let b = model.doc.blocks[row.block]
        let en = (from..<min(to, b.sentences.count)).map { b.sentences[$0].text }.joined(separator: " ")
        let existing = model.note(block: row.block, sentence: from)
        return NoteTarget(block: row.block, sentence: from, english: en,
                          text: existing?.text ?? "", color: existing?.color ?? "yellow")
    }

    // MARK: 目次

    private var outlineSheet: some View {
        NavigationStack {
            List {
                let notes = model.noteList
                if !notes.isEmpty {
                    Section("付箋") {
                        ForEach(notes, id: \.key) { n in
                            Button {
                                showOutline = false
                                if model.currentChapter >= 0, let row = model.rows.first(where: { $0.id == n.rowID }) {
                                    model.currentChapter = model.chapter(ofBlock: row.block)
                                }
                                jumpToReadingPoint = true
                                jumpRow = n.rowID
                            } label: {
                                HStack(alignment: .top, spacing: 8) {
                                    RoundedRectangle(cornerRadius: 2).fill(NoteStyle.color(n.note.color)).frame(width: 6)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(n.note.text).foregroundStyle(.primary).lineLimit(3)
                                        Text(n.english).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                }
                            }
                        }
                    }
                }
                Section(notes.isEmpty ? "" : "目次") {
                ForEach(Array(model.outline.enumerated()), id: \.offset) { _, item in
                    Button {
                        showOutline = false
                        if model.currentChapter >= 0, let row = model.rows.first(where: { $0.id == item.rowID }) {
                            model.currentChapter = model.chapter(ofBlock: row.block)
                        }
                        speech.move(to: item.speechIndex)
                        jumpRow = item.rowID
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title).foregroundStyle(.primary)
                            if let ja = item.ja { Text(ja).font(.caption).foregroundStyle(.secondary) }
                        }
                    }
                }
                }
            }
            .navigationTitle("目次")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("閉じる") { showOutline = false } } }
        }
    }
}

// MARK: - 1行ぶんの表示

struct RowView: View {
    let row: Row
    let block: Block
    let activeIndex: Int?
    let fontSize: Double
    let highlight: Color
    let showJa: Bool
    let folder: URL
    let onTap: (Int) -> Void
    let onImageTap: (String) -> Void
    let note: StickyNote?
    let onNote: () -> Void

    private var isPair: Bool { if case .pair = row.content { return true } else { return false } }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            content
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture {
                    if !row.speechRange.isEmpty { onTap(row.speechRange.lowerBound) }
                }
                // 長押しで付箋をつける
                .contextMenu {
                    if isPair {
                        Button { onNote() } label: {
                            Label(note == nil ? "付箋をつける" : "付箋を編集", systemImage: "note.text.badge.plus")
                        }
                    }
                }
            if let note {
                Text(note.text)
                    .font(.system(size: fontSize * 0.8))
                    .foregroundStyle(Color.black.opacity(0.8))
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(NoteStyle.color(note.color), in: RoundedRectangle(cornerRadius: 4))
                    .shadow(color: .black.opacity(0.12), radius: 1.5, x: 0, y: 1)
                    .onTapGesture { onNote() }
            }
        }
    }

    @ViewBuilder private var content: some View {
        switch row.content {
        case .title(let en, let ja):
            VStack(alignment: .leading, spacing: 6) {
                Text(en).font(.system(size: fontSize + 6, weight: .bold))
                    .background(activeIndex != nil ? highlight : .clear)
                if showJa, let ja { Text(ja).font(.system(size: fontSize)).foregroundStyle(.secondary) }
            }
            .padding(.top, 12).padding(.bottom, 6)

        case .heading(let en, let ja):
            VStack(alignment: .leading, spacing: 3) {
                Text(en).font(.system(size: fontSize + 2, weight: .semibold))
                    .background(activeIndex != nil ? highlight : .clear)
                if showJa, let ja { Text(ja).font(.system(size: fontSize * 0.85, weight: .medium)).foregroundStyle(.secondary) }
            }
            .padding(.top, 26).padding(.bottom, 2)

        case .figureImage(let file, let isTable, let eqWidth):
            Group {
                if let eqWidth, let file, let img = UIImage(contentsOfFile: folder.appendingPathComponent(file).path) {
                    // 数式：PDF上の大きさの約1.4倍（画面より広ければ画面幅）。枠は付けない
                    Image(uiImage: img)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: CGFloat(max(eqWidth, 40) * 1.4))
                        .frame(maxWidth: .infinity)
                        .onTapGesture { onImageTap(file) }
                } else if let file, let img = UIImage(contentsOfFile: folder.appendingPathComponent(file).path) {
                    Image(uiImage: img)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: .infinity)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(.quaternary))
                        .onTapGesture { onImageTap(file) }
                } else {
                    Text(isTable ? "［表］" : "［図］").foregroundStyle(.secondary)
                }
            }
            .padding(.top, eqWidth != nil ? 8 : 18)

        case .pair(let from, let to, let ja, let pending, let failed):
            let isCaption = block.kind == .figure
            let small = isCaption || block.isReference     // キャプションと参考文献は小さめ
            VStack(alignment: .leading, spacing: 3) {
                Text(english(from: from, to: to))
                    .font(.system(size: small ? fontSize * 0.85 : fontSize))
                    .foregroundStyle(small ? .secondary : .primary)
                    .lineSpacing(3)
                if showJa {
                    if let ja, !ja.isEmpty {
                        Text(ja)
                            .font(.system(size: (small ? fontSize * 0.85 : fontSize) * 0.88))
                            .foregroundStyle(.secondary)
                            .lineSpacing(2)
                    } else if pending {
                        Text("…").foregroundStyle(.tertiary)
                    } else if failed {
                        Text("翻訳できませんでした").font(.caption).foregroundStyle(.red)
                    }
                }
            }
            .padding(.top, row.firstInBlock ? (isCaption ? 6 : (block.isReference ? 8 : 16)) : 7)
        }
    }

    /// 英文（from..<to 番目の文）。読み上げ中の文だけ背景色をつける。段落内の改行は保つ
    private func english(from: Int, to: Int) -> AttributedString {
        var out = AttributedString()
        for si in from..<to where si < block.sentences.count {
            let s = block.sentences[si]
            if si > from { out += AttributedString(s.br ? "\n" : " ") }
            var piece = AttributedString(s.text)
            if let a = activeIndex, a == row.speechRange.lowerBound + (si - from) {
                piece.backgroundColor = highlight
            }
            out += piece
        }
        return out
    }
}

/// 図をタップしたときの拡大表示（ピンチで拡大）
struct ZoomImageView: View {
    let image: UIImage
    @Environment(\.dismiss) private var dismiss
    @State private var scale: CGFloat = 1
    @GestureState private var pinch: CGFloat = 1

    var body: some View {
        NavigationStack {
            ScrollView([.horizontal, .vertical]) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(width: UIScreen.main.bounds.width * scale * pinch)
            }
            .gesture(MagnifyGesture()
                .updating($pinch) { v, s, _ in s = v.magnification }
                .onEnded { v in scale = min(5, max(1, scale * v.magnification)) })
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("閉じる") { dismiss() } } }
        }
    }
}

/// iOS 標準の共有シート（UIKit の画面を SwiftUI で使うための包み）
struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}

// MARK: - 付箋

struct NoteTarget: Identifiable {
    var block: Int
    var sentence: Int
    var english: String
    var text: String
    var color: String
    var id: String { "\(block):\(sentence)" }
}

enum NoteStyle {
    static func color(_ id: String) -> Color {
        switch id {
        case "pink": return Color(red: 1.0, green: 0.84, blue: 0.89)
        case "blue": return Color(red: 0.80, green: 0.90, blue: 1.0)
        case "green": return Color(red: 0.84, green: 0.95, blue: 0.80)
        default: return Color(red: 1.0, green: 0.94, blue: 0.62)
        }
    }
}

/// 付箋を書く画面（文を長押し →「付箋をつける」）
struct NoteEditor: View {
    let target: NoteTarget
    let onSave: (String, String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var color = "yellow"
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(target.english).font(.footnote).foregroundStyle(.secondary).lineLimit(4)
                }
                Section {
                    TextField("メモ", text: $text, axis: .vertical)
                        .lineLimit(3...8)
                        .focused($focused)
                    Picker("色", selection: $color) {
                        ForEach(StickyNote.colors, id: \.id) { c in Text(c.name).tag(c.id) }
                    }
                    .pickerStyle(.segmented)
                }
                if !target.text.isEmpty {
                    Section {
                        Button("付箋をはがす", role: .destructive) { onSave("", color); dismiss() }
                    }
                }
            }
            .navigationTitle(target.text.isEmpty ? "付箋をつける" : "付箋を編集")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("やめる") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { onSave(text, color); dismiss() }
                        .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .onAppear { text = target.text; color = target.color; focused = true }
        }
    }
}
