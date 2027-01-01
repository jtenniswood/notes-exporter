import AppKit
import SwiftUI

struct ExportView: View {
    @ObservedObject var model: ExportModel
    @AppStorage("destination") private var destination = ""
    @AppStorage("mode") private var mode: ExportMode = .markdownOnly
    @AppStorage("nestedFolders") private var nestedFolders = true
    @AppStorage("noteFolders") private var noteFolders = true
    @AppStorage("markdown") private var markdown = true
    @AppStorage("text") private var text = false
    @AppStorage("pdf") private var pdf = false
    @AppStorage("word") private var word = false
    @AppStorage("epub") private var epub = false
    @AppStorage("pdfAttachments") private var pdfAttachments = true
    @AppStorage("originalAttachments") private var originalAttachments = true
    @AppStorage("selectedFolderIDs") private var folderIDs = ""
    @AppStorage("sampleEnabled") private var sampleEnabled = false
    @AppStorage("sampleCount") private var sampleCount = "10"

    var body: some View {
        VStack(spacing: 0) {
            Form {
                exportOptions
                folderOptions
                advancedOptions
            }
            .formStyle(.grouped)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .disabled(model.running)

            Divider()
            footer
                .padding(.horizontal, 20)
                .padding(.vertical, 14)
                .layoutPriority(1)
        }
        .font(.system(size: 14))
        .tint(Color(nsColor: .systemBlue))
        .controlSize(.regular)
        .sheet(isPresented: $model.showsFolderPicker) {
            NotesFolderPicker(model: model) { folderIDs = $0.sorted().joined(separator: ",") }
        }
    }

    private var exportOptions: some View {
        Group {
            Section {
                LabeledContent {
                    Button(destination.isEmpty ? "Choose Folder…" : "Change…", action: chooseFolder)
                        .accessibilityLabel("Choose destination folder")
                } label: {
                    Text("Destination Folder")
                    if !destination.isEmpty {
                        Text((destination as NSString).abbreviatingWithTildeInPath)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(destination)
                    }
                }
            } header: { heading("Destination") }

            Section {
                Picker("Export Format", selection: $mode) {
                    ForEach(ExportMode.allCases) { Text($0.title).tag($0) }
                }
                if mode == .standard {
                    Toggle("Markdown", isOn: $markdown)
                    Toggle("Plain Text", isOn: $text)
                    Toggle("PDF Documents", isOn: $pdf)
                    Toggle("Word Documents", isOn: $word)
                    Toggle("EPUB Books", isOn: $epub)
                    Toggle("Copy Original PDF Attachments", isOn: $pdfAttachments)
                        .disabled(!markdown)
                }
            } header: {
                heading("Export Format")
            } footer: {
                if mode == .markdownOnly {
                    Text(originalAttachments ? "Exports Markdown, inline pictures, and original files stored on this Mac." : "Exports Markdown and inline pictures.")
                        .font(.system(size: 12))
                }
            }
        }
    }

    private var folderOptions: some View {
        Section {
            LabeledContent {
                Button("Choose Folders…") { model.chooseFolders(folderIDs) }
            } label: {
                Text("Folders to Export")
                Text(folderIDs.isEmpty ? "All Apple Notes folders" : "\(folderIDs.split(separator: ",").count) folders selected")
                    .foregroundStyle(.secondary)
            }
        } header: {
            heading("Notes")
        }
    }

    private var advancedOptions: some View {
        Section {
            DisclosureGroup {
                Toggle("Mirror Apple Notes Folders", isOn: $nestedFolders)
                Toggle("Keep Each Note in Its Own Folder", isOn: $noteFolders)
                    .disabled(mode == .standard && !markdown)
                if mode == .markdownOnly {
                    Toggle("Include Original Attachments", isOn: $originalAttachments)
                    Text("Copies PDFs and other original files from Apple Notes’ protected storage.")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                Toggle("Limit Export to a Sample", isOn: $sampleEnabled)
                if sampleEnabled {
                    TextField("Number of Notes", text: $sampleCount)
                }
            } label: {
                Text("Advanced Options")
            }
        }
    }

    private var footer: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                Text(model.status).fontWeight(.medium)
                if let error = model.error {
                    Text(error).font(.system(size: 12)).foregroundStyle(.red)
                        .lineLimit(3)
                        .help(error)
                } else if model.running {
                    if mode == .markdownOnly {
                        Text("Files appear in the destination after the export finishes.")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    if let progress = model.progress {
                        ProgressView(value: progress)
                    } else {
                        ProgressView().progressViewStyle(.linear)
                    }
                } else if !validLimit {
                    Text("Enter a positive number of notes for the sample.").font(.system(size: 12)).foregroundStyle(.red)
                }
            }
            Spacer()
            if let output = model.output {
                Button("Show in Finder") { NSWorkspace.shared.open(output) }
            }
            Button("Export Notes", action: start)
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(destination.isEmpty || !validLimit || model.running)
        }
    }

    private var validLimit: Bool { !sampleEnabled || (Int(sampleCount) ?? 0) > 0 }

    private func heading(_ title: String) -> some View {
        Text(title).font(.system(size: 16, weight: .semibold))
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.title = "Choose Destination Folder"
        panel.prompt = "Choose"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        if !destination.isEmpty { panel.directoryURL = URL(fileURLWithPath: destination, isDirectory: true) }
        panel.begin { response in
            if response == .OK, let folder = panel.url { destination = folder.path }
        }
    }

    private func start() {
        model.start(ExportSettings(
            destination: URL(fileURLWithPath: destination, isDirectory: true), mode: mode,
            nestedFolders: nestedFolders, noteFolders: noteFolders, markdown: markdown,
            text: text, pdf: pdf, word: word, epub: epub, pdfAttachments: markdown && pdfAttachments,
            originalAttachments: originalAttachments, folderIDs: folderIDs,
            noteLimit: sampleEnabled ? Int(sampleCount) : nil
        ))
    }
}
