import Foundation

enum ExportMode: String, CaseIterable, Identifiable {
    case markdownOnly, standard

    var id: Self { self }
    var title: String { self == .markdownOnly ? "Markdown & Attachments" : "Custom Formats" }
}

struct ExportSettings {
    var destination: URL
    var mode: ExportMode
    var nestedFolders: Bool
    var noteFolders: Bool
    var markdown: Bool
    var text: Bool
    var pdf: Bool
    var word: Bool
    var epub: Bool
    var customOriginalAttachments: Bool
    var originalAttachments: Bool
    var folderIDs: String
    var noteLimit: Int?

    var arguments: [String] {
        var args = ["--root-dir", destination.path, "--json-log",
                    "--sync", "false", "--sync-only", "false"]
        if nestedFolders { args.append("--folder-hierarchy") }
        if noteFolders { args.append("--note-folders") }
        if mode == .markdownOnly {
            args += ["--markdown-only", "--original-attachments", String(originalAttachments)]
        } else {
            args += ["--convert-markdown", String(markdown), "--export-text", String(text),
                     "--convert-pdf", String(pdf), "--convert-word", String(word),
                     "--convert-epub", String(epub),
                     "--extract-original-attachments", String(markdown && customOriginalAttachments)]
        }
        if !folderIDs.isEmpty { args += ["--filter-folder-ids", folderIDs] }
        if let noteLimit { args += ["--note-limit", String(noteLimit)] }
        return args
    }

    var outputFolder: URL {
        mode == .markdownOnly ? destination.appendingPathComponent("md", isDirectory: true) : destination
    }
}
