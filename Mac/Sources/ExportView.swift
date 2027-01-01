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
    @AppStorage("accounts") private var accounts = ""
    @AppStorage("folders") private var folders = ""
    @AppStorage("limit") private var limit = ""

    var body: some View {
        VStack(spacing: 0) {
            Form {
                if model.pane == .export { exportOptions } else { selectionOptions }
            }
            .formStyle(.grouped)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .disabled(model.running)

            Divider()
            footer
                .padding(.horizontal, 20)
                .padding(.vertical, 14)
        }
        .font(.system(size: 14))
        .tint(Color(nsColor: .systemBlue))
        .controlSize(.regular)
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
                Toggle("Mirror Apple Notes Folders", isOn: $nestedFolders)
                Toggle("Keep Each Note in Its Own Folder", isOn: $noteFolders)
                    .disabled(mode == .standard && !markdown)
            } header: {
                heading("Formats and Layout")
            } footer: {
                if mode == .markdownOnly {
                    Text("Creates an md folder with Markdown, original attachments stored on this Mac, and inline pictures.")
                        .font(.system(size: 12))
                }
            }
        }
    }

    private var selectionOptions: some View {
        Section {
            TextField("Accounts", text: $accounts, prompt: Text("All accounts"))
            TextField("Folders", text: $folders, prompt: Text("All folders"))
            TextField("Maximum Notes", text: $limit, prompt: Text("No limit"))
        } header: {
            heading("Notes to Export")
        } footer: {
            Text("Separate account or folder names with commas. Use a path such as Work/Projects for a nested folder.")
                .font(.system(size: 12))
        }
    }

    private var footer: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                Text(model.status).fontWeight(.medium)
                if let error = model.error {
                    Text(error).font(.system(size: 12)).foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                } else if model.running {
                    if let progress = model.progress {
                        ProgressView(value: progress)
                    } else {
                        ProgressView().progressViewStyle(.linear)
                    }
                } else if !validLimit {
                    Text("Enter a positive number for Maximum Notes.").font(.system(size: 12)).foregroundStyle(.red)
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

    private var validLimit: Bool { limit.isEmpty || (Int(limit) ?? 0) > 0 }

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
            accounts: accounts.trimmingCharacters(in: .whitespacesAndNewlines),
            folders: folders.trimmingCharacters(in: .whitespacesAndNewlines), noteLimit: Int(limit)
        ))
    }
}
