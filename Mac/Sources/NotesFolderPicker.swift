import AppKit
import SwiftUI

struct NotesFolder: Identifiable, Sendable {
    let id: String
    let account: String
    let path: String
    let name: String
    let parentID: String?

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
                guard fields.count == 5 else { return nil }
                return Self(id: String(fields[0]), account: decode(fields[1]), path: decode(fields[2]),
                            name: decode(fields[3]), parentID: fields[4].isEmpty ? nil : String(fields[4]))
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

private struct FolderRow: Identifiable {
    let folder: NotesFolder
    let depth: Int
    let hasChildren: Bool
    var id: String { folder.id }
}

struct NotesFolderPicker: View {
    @ObservedObject var model: ExportModel
    let save: (Set<String>) -> Void

    private var query: String { model.folderSearch.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func rows(in account: String) -> [FolderRow] {
        let folders = model.notesFolders.filter { $0.account == account }
        if !query.isEmpty {
            return folders.filter {
                $0.path.localizedCaseInsensitiveContains(query) || $0.account.localizedCaseInsensitiveContains(query)
            }.map { FolderRow(folder: $0, depth: 0, hasChildren: false) }
        }

        let ids = Set(folders.map(\.id))
        let children = Dictionary(grouping: folders) { folder in
            folder.parentID.flatMap { ids.contains($0) ? $0 : nil }
        }
        var visible: [FolderRow] = []
        func appendChildren(of parent: String?, depth: Int) {
            for folder in children[parent, default: []] {
                let hasChildren = children[folder.id] != nil
                visible.append(FolderRow(folder: folder, depth: depth, hasChildren: hasChildren))
                if hasChildren && model.expandedFolders.contains(folder.id) {
                    appendChildren(of: folder.id, depth: depth + 1)
                }
            }
        }
        appendChildren(of: nil, depth: 0)
        return visible
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Choose Folders")
                    .font(.system(size: 18, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    TextField("Search folders", text: $model.folderSearch)
                        .textFieldStyle(.plain)
                    if !model.folderSearch.isEmpty {
                        Button {
                            model.folderSearch = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear search")
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 7))
            }
            .padding(18)

            Divider()
            contents
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()

            HStack(spacing: 10) {
                if !model.folderSelection.isEmpty {
                    Text("\(model.folderSelection.count) selected")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    Button("Clear") { model.folderSelection.removeAll() }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Clear folder selection")
                }
                Spacer()
                Button("Cancel") { model.showsFolderPicker = false }
                    .keyboardShortcut(.cancelAction)
                Button(model.folderSelection.isEmpty ? "Use All Folders" : "Use Selected Folders") {
                    save(model.folderSelection)
                    model.showsFolderPicker = false
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 13)
        }
        .frame(width: 530, height: 442)
    }

    @ViewBuilder
    private var contents: some View {
        if model.loadingFolders {
            ProgressView("Reading folders from Apple Notes…")
        } else if let error = model.folderError {
            VStack(spacing: 10) {
                Text(error).foregroundStyle(.secondary).multilineTextAlignment(.center)
                Button("Try Again", action: model.loadFolders)
            }
            .padding(20)
        } else {
            let groups = Set(model.notesFolders.map(\.account)).sorted().compactMap { account in
                let visible = rows(in: account)
                return visible.isEmpty ? nil : (account: account, rows: visible)
            }
            if groups.isEmpty {
                Text(query.isEmpty ? "No folders available" : "No matching folders")
                    .foregroundStyle(.secondary)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        ForEach(groups, id: \.account) { group in
                            Text(group.account)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .accessibilityAddTraits(.isHeader)
                                .padding(.leading, 8)
                                .padding(.vertical, 6)
                            ForEach(group.rows) { row in
                                folderRow(row)
                            }
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                }
            }
        }
    }

    private func folderRow(_ row: FolderRow) -> some View {
        let folder = row.folder
        let expanded = model.expandedFolders.contains(folder.id)
        let selected = model.folderSelection.contains(folder.id)
        let parentPath = folder.parentID.flatMap { id in
            model.notesFolders.first { $0.id == id }?.path
        }
        return HStack(spacing: 6) {
            if row.hasChildren {
                Button {
                    if expanded { model.expandedFolders.remove(folder.id) }
                    else { model.expandedFolders.insert(folder.id) }
                } label: {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 20, height: 27)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(expanded ? "Collapse \(folder.name)" : "Expand \(folder.name)")
            } else {
                Color.clear.frame(width: 20, height: 1)
            }

            Button {
                if selected { model.folderSelection.remove(folder.id) }
                else { model.folderSelection.insert(folder.id) }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: expanded ? "folder.fill" : "folder")
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(folder.name).lineLimit(1)
                        if !query.isEmpty, let parentPath {
                            Text(parentPath)
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                    Spacer(minLength: 6)
                    Image(systemName: selected ? "checkmark.square.fill" : "square")
                        .foregroundStyle(selected ? Color.accentColor : Color.secondary.opacity(0.55))
                        .accessibilityHidden(true)
                }
                .padding(.trailing, 8)
                .padding(.vertical, 4)
                .frame(minHeight: 29)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(folder.path)
            .accessibilityAddTraits(selected ? .isSelected : [])
        }
        .padding(.leading, 5 + CGFloat(min(row.depth, 10)) * 16)
        .background(selected ? Color.accentColor.opacity(0.09) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 6))
    }
}
