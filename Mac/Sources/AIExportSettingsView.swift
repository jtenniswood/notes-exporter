import AppKit
import SwiftUI

struct AIExportSettingsView: View {
    let settings: ExportSettings?
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = AIExportSettingsModel()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("AI Export").font(.title2.weight(.semibold))
            Text("Let a local MCP client export notes using the settings saved here. Files go into AI Exports inside your chosen destination.")
            if model.enabled {
                Text("Enabled. Paste the setup command into Terminal, then open a new Codex session.")
                    .foregroundStyle(.secondary)
                Button(model.copied ? "Copied Codex Command" : "Copy Codex Setup Command", action: model.copyCommand)
            }
            if settings == nil {
                Text("Choose a destination and check the sample size in the main window.")
                    .foregroundStyle(.secondary)
            }
            if let error = model.error {
                Text(error).foregroundStyle(.red)
            }
            HStack {
                if model.enabled {
                    Button("Disable AI Export", action: model.disable)
                }
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(model.enabled ? "Update Saved Settings" : "Enable AI Export") {
                    if let settings { model.save(settings) }
                }
                    .buttonStyle(.borderedProminent)
                    .disabled(settings == nil)
            }
        }
        .padding(22)
        .frame(width: 465)
        .onAppear { model.load() }
    }
}

@MainActor
private final class AIExportSettingsModel: ObservableObject {
    @Published private(set) var enabled = false
    @Published private(set) var copied = false
    @Published private(set) var error: String?

    private var directory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Notes Exporter/MCP", isDirectory: true)
    }

    private var profile: URL { directory.appendingPathComponent("settings.json") }

    func load() {
        enabled = FileManager.default.fileExists(atPath: profile.path)
    }

    func save(_ settings: ExportSettings) {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            let profile = ExportProfile(destination: settings.destination.path, options: settings.options,
                                        snapshotFormat: settings.mode == .standard ? nil : settings.noteOutput.rawValue,
                                        noteLimit: settings.noteLimit)
            try JSONEncoder().encode(profile).write(to: self.profile, options: .atomic)
            enabled = true
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    func disable() {
        do {
            try FileManager.default.removeItem(at: profile)
            enabled = false
            copied = false
            error = nil
        } catch let failure as CocoaError where failure.code == .fileNoSuchFile {
            enabled = false
            copied = false
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    func copyCommand() {
        guard let script = Bundle.main.url(forResource: "app_mcp", withExtension: "py", subdirectory: "Exporter") else {
            error = "The bundled MCP server is missing."
            return
        }
        let path = "'" + script.path.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
        let command = "codex mcp add notes-exporter-app -- /usr/bin/python3 -B " + path
        NSPasteboard.general.clearContents()
        copied = NSPasteboard.general.setString(command, forType: .string)
    }
}

private struct ExportProfile: Encodable {
    let destination: String
    let options: [String]
    let snapshotFormat: String?
    let noteLimit: Int?
}
