#if DEBUG
import Foundation
import PDFKit
enum DebugParse {
    @MainActor static func runIfRequested() {
        guard let path = ProcessInfo.processInfo.environment["PARSE_PDF"] else { return }
        let out = ProcessInfo.processInfo.environment["PARSE_OUT"] ?? "/tmp/parse.json"
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dbgfig")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        Task { @MainActor in
            let url = URL(fileURLWithPath: path)
            let js = ProcessInfo.processInfo.environment["NO_PDFJS"] == nil ? await PDFJSText.extract(url: url) : nil
            print("pdfjs pages:", js?.count ?? -1, "bold items:", js?.reduce(0) { $0 + $1.items.filter(\.b).count } ?? -1)
            if let pg = ProcessInfo.processInfo.environment["DUMP_PAGE"], let k = Int(pg), let js, let doc = PDFDocument(url: url), let page = doc.page(at: k) {
                var txt = ""
                for it in js[k].items { txt += String(format: "ITEM x=%.1f y=%.1f w=%.1f s=%.1f %@\n", it.x, it.y, it.w, it.size, it.s) }
                let pp = PaperPDFParser.extractPageLines(page, items: js[k].items)
                for ln in pp.lines { txt += String(format: "LINE %.1f-%.1f top=%.1f sz=%.1f b=%d %@\n", ln.x0, ln.x1, ln.top, ln.size, ln.bold ? 1 : 0, ln.text) }
                try? txt.write(toFile: out + ".lines", atomically: true, encoding: .utf8)
            }
            do {
                let r = try PaperPDFParser.parse(url: url, figureDir: dir, jsPages: js) { _ in }
                let doc = ReaderDocument(id: UUID(), title: r.title ?? "", source: path, createdAt: Date(), blocks: r.blocks)
                try JSONEncoder().encode(doc).write(to: URL(fileURLWithPath: out))
            } catch { try? "ERR \(error)".write(toFile: out, atomically: true, encoding: .utf8) }
            exit(0)
        }
    }
}
#endif
