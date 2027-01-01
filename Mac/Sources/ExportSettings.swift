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
    var nestedFolders: Bool
    var noteFolders: Bool
    var noteOutput: NoteOutput
    var copyOriginalAttachments: Bool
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
        if noteOutput == .markdown {
            if noteFolders { args.append("--note-folders") }
            args.append("--allow-missing-originals")
        }
        args += ["--markdown-only", "--note-output", noteOutput.rawValue,
                 "--original-attachments", String(noteOutput == .markdown && copyOriginalAttachments)]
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
        destination.appendingPathComponent(noteOutput.rawValue, isDirectory: true)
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
