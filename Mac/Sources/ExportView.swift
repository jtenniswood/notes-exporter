import AppKit
import SwiftUI

struct ExportView: View {
    @ObservedObject var model: ExportModel
    @AppStorage("destination") private var destination = ""
    @AppStorage("mode") private var mode: ExportMode = .allFormats
    @AppStorage("nestedFolders") private var nestedFolders = true
    @AppStorage("noteFolders") private var noteFolders = true
    @AppStorage("noteOutput") private var noteOutput: NoteOutput = .markdown
    @AppStorage("pdf") private var pdf = false
    @AppStorage("word") private var word = false
    @AppStorage("epub") private var epub = false
    @AppStorage("pdfAttachments") private var customOriginalAttachments = true
    @AppStorage("selectedFolderIDs") private var folderIDs = ""
    @AppStorage("sampleEnabled") private var sampleEnabled = false
    @AppStorage("sampleCount") private var sampleCount = "10"

    @AppStorage("syncDestination") private var syncDestination = ""
    @AppStorage("syncFolderIDs") private var syncFolderIDs = ""
    @AppStorage("syncCreateNew") private var syncCreateNew = false
    private var workflow: NotesWorkflow { model.workflow }

    var body: some View {
        VStack(spacing: 0) {
            Picker("Workflow", selection: $model.workflow) {
                ForEach(NotesWorkflow.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 220)
            .padding(.vertical, 12)
            .disabled(model.running)
            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if workflow == .export {
                        exportOptions
                        Button("AI Export…") { model.showsAIExport = true }
                    } else {
                        syncOptions
                    }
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
                let ids = selection.sorted().joined(separator: ",")
                if workflow == .sync { syncFolderIDs = ids }
                else { folderIDs = ids }
            }
        }
        .onChange(of: workflow) {
            model.clearResult()
            model.syncConflict = .abort
        }
        .sheet(isPresented: $model.showsAIExport) {
            AIExportSettingsView(settings: destination.isEmpty || !validLimit ? nil : exportSettings)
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
            settingRow("Format", icon: "doc.text", detail: formatDetail) {
                Picker("Export format", selection: $mode) {
                    ForEach(ExportMode.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
            }
            rowDivider
            settingRow("Note Format", icon: "text.alignleft", detail: "How each note is saved") {
                Picker("Note format", selection: $noteOutput) {
                    ForEach(NoteOutput.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
            }
            if mode == .standard {
                rowDivider
                customFormats
            }
        }
        .background(.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(.primary.opacity(0.07))
                .allowsHitTesting(false)
        }

        advancedOptions
    }

    @ViewBuilder
    private var syncOptions: some View {
        Text("Sync Apple Notes with Markdown")
            .font(.system(size: 23, weight: .semibold))
            .accessibilityAddTraits(.isHeader)

        VStack(spacing: 0) {
            settingRow("Markdown Folder", icon: "folder", detail: destinationDetail) {
                Button(syncDestination.isEmpty ? "Choose…" : "Change…", action: chooseFolder)
                    .accessibilityLabel("Choose Markdown folder")
            }
            rowDivider
            settingRow("Apple Notes", icon: "note.text", detail: folderDetail) {
                Button("Choose…") { model.chooseFolders(syncFolderIDs) }
                    .accessibilityLabel("Choose Notes folders for sync")
            }
            rowDivider
            settingRow("Import New Markdown", icon: "plus.square",
                       detail: "Create Apple Notes from new files in the Markdown folder") {
                Toggle("Import new Markdown", isOn: $syncCreateNew)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }
            rowDivider
            settingRow("Conflicts", icon: "arrow.triangle.branch",
                       detail: "When a note changed in both places") {
                Picker("Conflict handling", selection: $model.syncConflict) {
                    ForEach(SyncConflict.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden()
            }
        }
        .background(.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(.primary.opacity(0.07))
                .allowsHitTesting(false)
        }

        Text("Sync runs on demand. Locked notes and notes with attachments are skipped. Missing items are kept on the other side.")
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)

        if !model.syncIssues.isEmpty {
            DisclosureGroup("Sync details (\(model.syncIssues.count))") {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(model.syncIssues.indices, id: \.self) { index in
                        Text(model.syncIssues[index])
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }
                .padding(.vertical, 8)
            }
        }
    }

    private var destinationDetail: String {
        if model.destinationError != nil { return "Destination needs attention" }
        let path = workflow == .sync ? syncDestination : destination
        return path.isEmpty ? "Choose a destination folder" : (path as NSString).abbreviatingWithTildeInPath
    }

    private var folderDetail: String {
        let selected = (workflow == .sync ? syncFolderIDs : folderIDs).split(separator: ",")
        if selected.isEmpty { return "All folders" }
        if selected.count == 1, let id = selected.first, let folder = model.notesFolders.first(where: { $0.id == id }) {
            return "\(folder.account) / \(folder.path)"
        }
        return selected.count == 1 ? "1 folder selected" : "\(selected.count) folders selected"
    }

    private var formatDetail: String {
        switch mode {
        case .allFormats: "Notes and the files attached to them"
        case .notesAndPictures: "Notes with inline pictures"
        case .standard: "Choose additional files to create"
        }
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

    private var customFormats: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 20) {
                VStack(alignment: .leading, spacing: 8) {
                    Toggle("PDF Copies of Notes", isOn: $pdf)
                }
                VStack(alignment: .leading, spacing: 8) {
                    Toggle("Word Documents", isOn: $word)
                    Toggle("EPUB Books", isOn: $epub)
                }
            }
            Toggle(isOn: $customOriginalAttachments) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Copy Original Attachments")
                    Text("Includes original images and PDFs")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
            }
            .disabled(noteOutput != .markdown)
        }
        .toggleStyle(.checkbox)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .padding(.leading, 32)
    }

    private var advancedOptions: some View {
        DisclosureGroup {
            VStack(spacing: 0) {
                advancedRow("Mirror folder structure", isOn: $nestedFolders)
                Divider().padding(.horizontal, 12)
                advancedRow("One folder per note", isOn: $noteFolders)
                    .disabled(mode == .standard && noteOutput != .markdown)
                Divider().padding(.horizontal, 12)
                advancedRow("Limit to a sample", isOn: $sampleEnabled)
                if sampleEnabled {
                    HStack {
                        Text("Number of notes")
                        Spacer()
                        TextField("Number of notes", text: $sampleCount)
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 68)
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 10)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 9))
            .padding(.top, 9)
        } label: {
            Text("Advanced Options")
                .font(.system(size: 13, weight: .medium))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func advancedRow(_ title: String, isOn: Binding<Bool>) -> some View {
        HStack {
            Text(title)
                .accessibilityHidden(true)
            Spacer()
            Toggle(title, isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .accessibilityLabel(title)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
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
                } else if let summary = model.syncSummary {
                    Text(summary).font(.system(size: 12)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else if workflow == .export, !validLimit {
                    Text("Enter a positive number of notes for the sample.")
                        .font(.system(size: 12))
                        .foregroundStyle(.red)
                }
            }
            Spacer(minLength: 10)
            if model.running {
                Button(workflow == .sync ? "Cancel Sync" : "Cancel Export", action: model.cancel)
                    .keyboardShortcut(.cancelAction)
                    .disabled(model.cancelling)
            } else {
                if let output = model.output {
                    Button("Show in Finder") { NSWorkspace.shared.open(output) }
                }
                if workflow == .sync {
                    Button("Preview") { startSync(dryRun: true) }
                        .disabled(syncDestination.isEmpty)
                    Button("Sync Now") { startSync(dryRun: false) }
                        .buttonStyle(.borderedProminent)
                        .disabled(syncDestination.isEmpty)
                } else {
                    Button("Export Notes", action: start)
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                        .disabled(destination.isEmpty || model.destinationError != nil || !validLimit)
                }
            }
        }
        .frame(minHeight: 25)
    }

    private var validLimit: Bool { !sampleEnabled || (Int(sampleCount) ?? 0) > 0 }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        let syncing = workflow == .sync
        let path = syncing ? syncDestination : destination
        panel.title = syncing ? "Choose Markdown Folder" : "Choose Destination Folder"
        panel.prompt = "Choose"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        if !path.isEmpty { panel.directoryURL = URL(fileURLWithPath: path, isDirectory: true) }
        panel.begin { response in
            if response == .OK, let folder = panel.url {
                model.clearResult()
                if syncing { syncDestination = folder.path }
                else { destination = folder.path }
                model.checkDestination(folder, writing: !syncing)
            }
        }
    }

    private func startSync(dryRun: Bool) {
        model.startSync(DestinationSyncSettings(
            destination: URL(fileURLWithPath: syncDestination, isDirectory: true),
            folderIDs: syncFolderIDs, createNew: syncCreateNew, conflict: model.syncConflict, dryRun: dryRun
        ))
        if !dryRun { model.syncConflict = .abort }
    }

    private var exportSettings: ExportSettings {
        ExportSettings(
            destination: URL(fileURLWithPath: destination, isDirectory: true), mode: mode,
            nestedFolders: nestedFolders, noteFolders: noteFolders, noteOutput: noteOutput,
            pdf: pdf, word: word, epub: epub, customOriginalAttachments: customOriginalAttachments,
            folderIDs: folderIDs,
            noteLimit: sampleEnabled ? Int(sampleCount) : nil,
            modifiedAfter: model.filterByDate ? model.modifiedAfter : nil
        )
    }

    private func start() {
        model.start(exportSettings)
    }
}
