import AppKit
import SwiftUI

struct ExportView: View {
    @ObservedObject var model: ExportModel
    @AppStorage("destination") private var destination = ""
    @AppStorage("noteOutput") private var noteOutput: NoteOutput = .markdown
    @AppStorage("pdfAttachments") private var copyOriginalAttachments = true
    @AppStorage("selectedFolderIDs") private var folderIDs = ""

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    exportOptions
                }
                .frame(maxWidth: 550, alignment: .leading)
                .padding(.horizontal, 26)
                .padding(.vertical, 24)
                .frame(maxWidth: .infinity)
            }
            .disabled(model.running)

            Divider()
            footer
                .frame(maxWidth: 550)
                .padding(.horizontal, 26)
                .padding(.vertical, 14)
                .frame(maxWidth: .infinity)
                .background(.bar)
                .layoutPriority(1)
        }
        .font(.system(size: 14))
        .tint(Color(nsColor: .systemBlue))
        .controlSize(.regular)
        .sheet(isPresented: $model.showsFolderPicker) {
            NotesFolderPicker(model: model) { selection in
                folderIDs = selection.sorted().joined(separator: ",")
            }
        }
    }

    @ViewBuilder
    private var exportOptions: some View {
        Text("Export from Apple Notes")
            .font(.system(size: 23, weight: .semibold))
            .accessibilityAddTraits(.isHeader)

        VStack(spacing: 0) {
            settingRow("Save to", icon: "folder", detail: destinationDetail) {
                Button(destination.isEmpty ? "Choose…" : "Change…", action: chooseFolder)
                    .accessibilityLabel("Choose destination folder")
            }
            rowDivider
            settingRow("Notes", icon: "note.text", detail: folderDetail) {
                Button("Choose…") { model.chooseFolders(folderIDs) }
                    .accessibilityLabel("Choose Notes folders")
            }
            rowDivider
            settingRow("Modified after", icon: "calendar",
                       detail: model.filterByDate ? "Uses the note’s last edit date" : "Any date") {
                HStack(spacing: 10) {
                    if model.filterByDate {
                        DatePicker("Modification cutoff", selection: $model.modifiedAfter,
                                   displayedComponents: .date)
                            .labelsHidden()
                    }
                    Toggle("Filter by modification date", isOn: $model.filterByDate)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }
            }
            rowDivider
            settingRow("Format", icon: "doc.text", detail: noteOutput.detail) {
                Picker("Export format", selection: $noteOutput) {
                    ForEach(NoteOutput.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
            }
            if noteOutput == .markdown {
                rowDivider
                settingRow("Attachments", icon: "paperclip",
                           detail: "Also saves original files, including attached PDFs") {
                    Toggle("Attachments", isOn: $copyOriginalAttachments)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }
            }
        }
        .background(.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(.primary.opacity(0.07))
                .allowsHitTesting(false)
        }
    }

    private var destinationDetail: String {
        if model.destinationError != nil { return "Destination needs attention" }
        return destination.isEmpty ? "Choose a destination folder" : (destination as NSString).abbreviatingWithTildeInPath
    }

    private var folderDetail: String {
        let selected = folderIDs.split(separator: ",")
        if selected.isEmpty { return "All folders" }
        if selected.count == 1, let id = selected.first, let folder = model.notesFolders.first(where: { $0.id == id }) {
            return "\(folder.account) / \(folder.path)"
        }
        return selected.count == 1 ? "1 folder selected" : "\(selected.count) folders selected"
    }

    private func settingRow<Action: View>(_ title: String, icon: String, detail: String,
                                         @ViewBuilder action: () -> Action) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .foregroundStyle(.secondary)
                .frame(width: 20)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).fontWeight(.medium)
                Text(detail)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(detail)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 12)
            action()
                .fixedSize()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    private var rowDivider: some View {
        Divider().padding(.leading, 46)
    }

    private var footer: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                if model.running || model.finished {
                    Text(model.status).fontWeight(.medium)
                }
                if let error = model.destinationError ?? model.error {
                    Text(error).font(.system(size: 12)).foregroundStyle(.red)
                        .lineLimit(3)
                        .help(error)
                } else if model.running, !model.cancelling {
                    if let progress = model.progress {
                        ProgressView(value: progress)
                    } else {
                        ProgressView().progressViewStyle(.linear)
                    }
                } else if let warning = model.warning {
                    Text(warning).font(.system(size: 12)).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 10)
            if model.running {
                Button("Cancel Export", action: model.cancel)
                    .keyboardShortcut(.cancelAction)
                    .disabled(model.cancelling)
            } else {
                if let output = model.output {
                    Button("Show in Finder") { NSWorkspace.shared.open(output) }
                }
                Button("Export Notes", action: start)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(destination.isEmpty || model.destinationError != nil)
            }
        }
        .frame(minHeight: 25)
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.title = "Choose Destination Folder"
        panel.prompt = "Choose"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        if !destination.isEmpty {
            panel.directoryURL = URL(fileURLWithPath: destination, isDirectory: true)
        }
        panel.begin { response in
            if response == .OK, let folder = panel.url {
                model.clearResult()
                destination = folder.path
                model.checkDestination(folder)
            }
        }
    }

    private var exportSettings: ExportSettings {
        ExportSettings(
            destination: URL(fileURLWithPath: destination, isDirectory: true),
            noteOutput: noteOutput,
            copyOriginalAttachments: copyOriginalAttachments,
            folderIDs: folderIDs,
            modifiedAfter: model.filterByDate ? model.modifiedAfter : nil
        )
    }

    private func start() {
        model.start(exportSettings)
    }
}
