import AppKit
import SwiftUI

struct NotesFolder: Identifiable, Sendable {
    let id: String
    let account: String
    let path: String

    static func load(from script: URL) throws -> [Self] {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = [script.path, "--list-folders"]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw CocoaError(.fileReadNoPermission, userInfo: [
                NSLocalizedDescriptionKey: "Notes folders couldn’t be loaded. Open Apple Notes and allow Notes Exporter to control it when macOS asks."
            ])
        }
        return String(decoding: data, as: UTF8.self).split(omittingEmptySubsequences: true, whereSeparator: \.isNewline)
            .compactMap { line in
                let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
                guard fields.count == 3 else { return nil }
                return Self(id: String(fields[0]), account: decode(fields[1]), path: decode(fields[2]))
            }
            .sorted { a, b in
                if a.account != b.account { return a.account.localizedStandardCompare(b.account) == .orderedAscending }
                return a.path.localizedStandardCompare(b.path) == .orderedAscending
            }
    }

    private static func decode(_ value: Substring) -> String {
        var output = ""
        var characters = value.makeIterator()
        while let character = characters.next() {
            if character == "\\", let escaped = characters.next() {
                switch escaped {
                case "t": output.append("\t")
                case "n": output.append("\n")
                case "r": output.append("\r")
                default: output.append(escaped)
                }
            } else {
                output.append(character)
            }
        }
        return output
    }
}

struct NotesFolderPicker: View {
    @ObservedObject var model: ExportModel
    let save: (Set<String>) -> Void

    private var visibleFolders: [NotesFolder] {
        let query = model.folderSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty ? model.notesFolders : model.notesFolders.filter {
            $0.path.localizedCaseInsensitiveContains(query) || $0.account.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Choose Notes Folders").font(.headline)
            if model.loadingFolders {
                ProgressView("Reading folders from Apple Notes…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error = model.folderError {
                VStack(alignment: .leading, spacing: 12) {
                    Text(error).foregroundStyle(.secondary)
                    Button("Try Again", action: model.loadFolders)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            } else {
                TextField("Search folders", text: $model.folderSearch)
                    .textFieldStyle(.roundedBorder)
                List {
                    ForEach(Array(Set(visibleFolders.map(\.account))).sorted(), id: \.self) { account in
                        Section(account) {
                            ForEach(visibleFolders.filter { $0.account == account }) { folder in
                                Toggle(folder.path, isOn: selection(for: folder))
                                    .toggleStyle(.checkbox)
                            }
                        }
                    }
                    if visibleFolders.isEmpty {
                        Text("No folders found").foregroundStyle(.secondary)
                    }
                }
            }
            HStack {
                Button("All Folders") { model.folderSelection.removeAll() }
                Text(model.folderSelection.isEmpty ? "All folders will be exported" : "\(model.folderSelection.count) selected")
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { model.showsFolderPicker = false }
                    .keyboardShortcut(.cancelAction)
                Button("Done") {
                    save(model.folderSelection)
                    model.showsFolderPicker = false
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 520, height: 420)
    }

    private func selection(for folder: NotesFolder) -> Binding<Bool> {
        Binding(get: { model.folderSelection.contains(folder.id) }, set: { selected in
            if selected { model.folderSelection.insert(folder.id) }
            else { model.folderSelection.remove(folder.id) }
        })
    }
}
