import AppKit
import SwiftUI

enum SettingsPane: String, CaseIterable {
    case export, selection
    var title: String { self == .export ? "Export" : "Selection" }
    var icon: String { self == .export ? "square.and.arrow.up" : "line.3.horizontal.decrease" }
    var identifier: NSToolbarItem.Identifier { .init(rawValue) }
}

private struct ExportEvent: Decodable {
    var type: String
    var stage: String?
    var done: Int?
    var total: Int?
    var state: String?
    var status: String?
}

@MainActor
final class ExportModel: ObservableObject {
    @Published var pane: SettingsPane = .export
    @Published private(set) var running = false
    @Published private(set) var status = "Ready to export"
    @Published private(set) var error: String?
    @Published private(set) var progress: Double?
    private var awaitingAutomationConsent = false
    @Published private(set) var output: URL?
    private let script: URL?

    init(script: URL? = Bundle.main.url(forResource: "exportnotes", withExtension: "zsh",
                                       subdirectory: "Exporter")) {
        self.script = script
    }

    func start(_ settings: ExportSettings) {
        guard !running else { return }
        error = nil
        awaitingAutomationConsent = false
        output = nil
        progress = nil
        running = true
        status = "Preparing exporter…"
        Task { await run(settings) }
    }

    private func run(_ settings: ExportSettings) async {
        defer { running = false; progress = nil }
        do {
            guard let script else {
                throw CocoaError(.fileNoSuchFile)
            }
            let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                      appropriateFor: nil, create: true)
            let venv = support.appendingPathComponent("Notes Exporter/Python", isDirectory: true)
            let logFolder = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                                        appropriateFor: FileManager.default.temporaryDirectory, create: true)
            defer { try? FileManager.default.removeItem(at: logFolder) }
            let log = logFolder.appendingPathComponent("export.log")
            FileManager.default.createFile(atPath: log.path, contents: nil)
            let logHandle = try FileHandle(forWritingTo: log)
            defer { try? logHandle.close() }

            let pipe = Pipe()
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/zsh")
            process.arguments = [script.path, "--venv-dir", venv.path] + settings.arguments
            var environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("NOTES_EXPORT_") }
            environment["PATH"] = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
                .joined(separator: ":")
            process.environment = environment
            process.standardOutput = pipe
            process.standardError = logHandle

            try process.run()
            let events = pipe.fileHandleForReading
            for try await line in events.bytes.lines {
                if let event = try? JSONDecoder().decode(ExportEvent.self, from: Data(line.utf8)) {
                    update(event)
                }
            }
            await Task.detached { process.waitUntilExit() }.value
            if process.terminationStatus == 0 {
                status = "Export complete"
                output = settings.outputFolder
            } else {
                status = "Export needs attention"
                let details = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
                error = failureMessage(code: process.terminationStatus, log: details)
            }
        } catch {
            status = "Couldn’t start export"
            self.error = error.localizedDescription
        }
    }

    private func update(_ event: ExportEvent) {
        if event.type == "permission", event.state == "prompt" || event.state == "timeout" {
            awaitingAutomationConsent = true
            status = "Waiting for Apple Notes permission…"
        }
        if event.type == "stage", let stage = event.stage {
            if stage == "export", event.status == "started", awaitingAutomationConsent { return }
            let labels = ["export": "Reading Apple Notes…", "images": "Extracting pictures…",
                          "markdown": "Creating Markdown…", "attachments": "Copying original attachments…",
                          "pdf-attachments": "Copying PDF attachments…", "epub": "Creating EPUB books…",
                          "pdf": "Creating PDF documents…", "word": "Creating Word documents…"]
            if let label = labels[stage] {
                status = label
                progress = nil
            }
        }
        if event.type == "progress", let done = event.done, let total = event.total, total > 0 {
            if awaitingAutomationConsent, event.stage == "export" {
                awaitingAutomationConsent = false
                status = "Reading Apple Notes…"
            }
            progress = min(1, Double(done) / Double(total))
        }
    }

    private func failureMessage(code: Int32, log: String) -> String {
        if code == 3 {
            return "Allow Notes Exporter to control Apple Notes in System Settings under Privacy & Security → Automation."
        }
        if log.contains("Cannot read Apple Notes data") {
            return "Allow Notes Exporter to read the Apple Notes folder in System Settings under Privacy & Security → Full Disk Access."
        }
        if log.contains("md already exists") {
            return "Choose a destination that does not already contain an md folder."
        }
        let reason = log.split(separator: "\n").last { $0.hasPrefix("Error:") || $0.hasPrefix("Warning: step") }
        return reason.map(String.init) ?? "The exporter stopped with exit code \(code)."
    }
}
