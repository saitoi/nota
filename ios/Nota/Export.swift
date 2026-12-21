import Foundation
import SwiftUI
import UIKit

/// Exportação de notas selecionadas num ZIP: uma pasta por nota com `nota.md`, `audio.m4a` e `imagens/`.
/// É o mesmo arranjo do arquivo navegável no VPS, então os dois lados se leem igual.
enum Exporter {
    struct Item: Sendable {
        let id: String
        let title: String
        let body: String
        let date: Date
        let modified: Date
        let folder: URL
    }

    static func item(_ note: Note, folder: URL) -> Item {
        Item(id: note.id, title: note.heading, body: note.body, date: note.date,
             modified: note.modified, folder: folder)
    }

    /// Nome de pasta legível e seguro em qualquer sistema: "2026-12-21 08h55 - Título".
    static func name(_ item: Item, calendar: Calendar = .autoupdatingCurrent) -> String {
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: item.date)
        let stamp = String(format: "%04d-%02d-%02d %02dh%02d", parts.year ?? 0, parts.month ?? 0,
                           parts.day ?? 0, parts.hour ?? 0, parts.minute ?? 0)
        let forbidden = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.newlines).union(.controlCharacters)
        let clean = item.title.unicodeScalars.map { forbidden.contains($0) ? " " : String($0) }.joined()
            .split(separator: " ").joined(separator: " ")
        let title = String(clean.prefix(60)).trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: ".")))
        return title.isEmpty ? stamp : stamp + " - " + title
    }

    /// Markdown exportado: cabeçalho YAML com título, datas e id, depois o texto da nota.
    static func markdown(_ item: Item) -> String {
        var (meta, rest) = NoteMeta.split(item.body)
        meta.created = meta.created ?? item.date.formatted(.iso8601)
        var lines = ["titulo: " + item.title.split(whereSeparator: { $0.isNewline }).joined(separator: " ")]
        if let category = meta.category { lines.append("categoria: " + category) }
        if let line = meta.line { lines.append("linha: " + line) }
        lines.append("criada: " + (meta.created ?? ""))
        lines.append("modificada: " + item.modified.formatted(.iso8601))
        lines.append("id: " + item.id)
        lines += meta.extra
        return "---\n" + lines.joined(separator: "\n") + "\n---\n\n# " + item.title + "\n\n" + rest
            .trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
    }

    static func archive(_ items: [Item]) throws -> URL {
        let manager = FileManager.default
        let stamp = Date().formatted(.iso8601.year().month().day().dateSeparator(.dash))
        let work = manager.temporaryDirectory.appendingPathComponent("exportacao-" + newID())
        let root = work.appendingPathComponent("Notas " + stamp, isDirectory: true)
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: work) }
        var used = Set<String>()
        for item in items {
            var folderName = name(item)
            if used.contains(folderName) { folderName += " (" + item.id.prefix(8) + ")" }
            used.insert(folderName)
            let target = root.appendingPathComponent(folderName, isDirectory: true)
            try manager.createDirectory(at: target, withIntermediateDirectories: true)
            try Data(markdown(item).utf8).write(to: target.appendingPathComponent("nota.md"))
            if let clips = try? Clips.readable(in: item.folder).files, !clips.isEmpty {
                do {
                    try Clips.compress(clips, to: target.appendingPathComponent("audio.m4a"))
                } catch {
                    // Sem conversão possível, os trechos originais vão como estão.
                    try? manager.removeItem(at: target.appendingPathComponent("audio.m4a"))
                    let raw = target.appendingPathComponent("audio", isDirectory: true)
                    try manager.createDirectory(at: raw, withIntermediateDirectories: true)
                    for clip in clips { try manager.copyItem(at: clip, to: raw.appendingPathComponent(clip.lastPathComponent)) }
                }
            }
            let images = item.folder.appendingPathComponent("imagens", isDirectory: true)
            if manager.fileExists(atPath: images.path) {
                try manager.copyItem(at: images, to: target.appendingPathComponent("imagens", isDirectory: true))
            }
        }
        // O próprio sistema compacta a pasta em ZIP ao coordená-la "para envio".
        let output = manager.temporaryDirectory.appendingPathComponent("Notas \(stamp).zip")
        try? manager.removeItem(at: output)
        var failure: Error?
        var coordination: NSError?
        NSFileCoordinator().coordinate(readingItemAt: root, options: .forUploading, error: &coordination) { zip in
            do { try manager.copyItem(at: zip, to: output) } catch { failure = error }
        }
        if let error = coordination ?? failure { throw error }
        return output
    }
}

struct SharedFile: Identifiable {
    let url: URL
    var id: String { url.path }
}

struct ShareSheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
