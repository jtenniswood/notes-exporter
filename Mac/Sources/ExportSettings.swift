import Foundation

enum NoteOutput: String, CaseIterable, Identifiable {
    case markdown = "md"
    case pdf

    var id: Self { self }
    var title: String {
        switch self {
        case .markdown: "Markdown"
        case .pdf: "PDF"
        }
    }

    var detail: String {
        switch self {
        case .markdown: "Saves images as separate files"
        case .pdf: "Embeds images in each PDF"
        }
    }
}

struct ExportSettings {
    var destination: URL
    var noteOutput: NoteOutput
    var copyOriginalAttachments: Bool
    var folderIDs: String
    var modifiedAfter: Date? = nil

    var arguments: [String] {
        ["--root-dir", destination.path] + options
    }

    var options: [String] {
        var args = ["--json-log",
                    "--sync", "false", "--sync-only", "false", "--folder-hierarchy"]
        if noteOutput == .markdown {
            args += ["--note-folders", "--allow-missing-originals"]
        }
        args += ["--markdown-only", "--note-output", noteOutput.rawValue,
                 "--original-attachments", String(noteOutput == .markdown && copyOriginalAttachments)]
        if !folderIDs.isEmpty { args += ["--filter-folder-ids", folderIDs] }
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
        destination.appendingPathComponent(noteOutput.rawValue, isDirectory: true)
    }
}
