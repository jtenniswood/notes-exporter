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
    var modifiedAfter: Date? = nil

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
        if let modifiedAfter {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.calendar = Calendar(identifier: .gregorian)
            formatter.timeZone = .current
            formatter.dateFormat = "yyyy-MM-dd"
            args += ["--modified-after", formatter.string(from: modifiedAfter)]
        }
        return args
    }

    var outputFolder: URL {
        mode == .markdownOnly ? destination.appendingPathComponent("md", isDirectory: true) : destination
    }
}
