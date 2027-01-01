import Foundation

enum ExportMode: String, CaseIterable, Identifiable {
    case allFormats = "markdownOnly"
    case notesAndPictures, standard

    var id: Self { self }
    var title: String {
        switch self {
        case .allFormats: "All Formats"
        case .notesAndPictures: "Notes & Pictures"
        case .standard: "Custom Formats"
        }
    }
}

enum NoteOutput: String, CaseIterable, Identifiable {
    case markdown = "md"
    case html
    case text

    var id: Self { self }
    var title: String {
        switch self {
        case .markdown: "Markdown"
        case .html: "HTML"
        case .text: "Plain Text"
        }
    }
}

struct ExportSettings {
    var destination: URL
    var mode: ExportMode
    var nestedFolders: Bool
    var noteFolders: Bool
    var noteOutput: NoteOutput
    var pdf: Bool
    var word: Bool
    var epub: Bool
    var customOriginalAttachments: Bool
    var folderIDs: String
    var noteLimit: Int?
    var modifiedAfter: Date? = nil

    var arguments: [String] {
        ["--root-dir", destination.path] + options
    }

    var options: [String] {
        var args = ["--json-log",
                    "--sync", "false", "--sync-only", "false"]
        if nestedFolders { args.append("--folder-hierarchy") }
        if noteFolders { args.append("--note-folders") }
        args.append("--allow-missing-originals")
        if mode == .standard {
            args += ["--convert-markdown", String(noteOutput == .markdown),
                     "--export-text", String(noteOutput == .text), "--convert-pdf", String(pdf),
                     "--convert-word", String(word), "--convert-epub", String(epub),
                     "--extract-original-attachments", String(noteOutput == .markdown && customOriginalAttachments)]
        } else {
            args += ["--markdown-only", "--note-output", noteOutput.rawValue,
                     "--original-attachments", String(mode == .allFormats)]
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
        mode == .standard ? destination : destination.appendingPathComponent(noteOutput.rawValue, isDirectory: true)
    }
}

enum NotesWorkflow: String, CaseIterable, Identifiable {
    case export = "Export"
    case sync = "Sync"

    var id: Self { self }
}

enum SyncConflict: String, CaseIterable, Identifiable {
    case abort, local, remote

    var id: Self { self }
    var title: String {
        switch self {
        case .abort: "Keep Both for Review"
        case .local: "Use Markdown"
        case .remote: "Use Apple Notes"
        }
    }
}

struct DestinationSyncSettings {
    var destination: URL
    var folderIDs: String
    var createNew: Bool
    var conflict: SyncConflict
    var dryRun: Bool

    var arguments: [String] {
        var args = ["--sync-destination", destination.path, "--json-log"]
        if !folderIDs.isEmpty { args += ["--filter-folder-ids", folderIDs] }
        if createNew { args.append("--create-new") }
        if conflict != .abort { args += ["--conflict", conflict.rawValue] }
        if dryRun { args.append("--sync-dry-run") }
        return args
    }
}
