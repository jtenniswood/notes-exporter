import AppKit
import Darwin
import SwiftUI

private struct ExportEvent: Decodable {
    var type: String
    var stage: String?
    var done: Int?
    var total: Int?
    var state: String?
    var status: String?
    var reason: String?
    var path: String?
    var message: String?
    var pulled: Int?
    var pushed: Int?
    var created: Int?
    var unchanged: Int?
    var conflicts: Int?
    var skipped: Int?
    var errors: Int?
}

private enum ExportRun {
    case export(ExportSettings)
    case sync(DestinationSyncSettings)

    var arguments: [String] {
        switch self {
        case .export(let settings): settings.arguments
        case .sync(let settings): settings.arguments
        }
    }

    var outputFolder: URL? {
        switch self {
        case .export(let settings): settings.outputFolder
        case .sync(let settings): settings.dryRun ? nil : settings.destination
        }
    }

    var name: String {
        switch self {
        case .export: "Export"
        case .sync(let settings): settings.dryRun ? "Sync preview" : "Sync"
        }
    }

    var isPreview: Bool {
        if case .sync(let settings) = self { return settings.dryRun }
        return false
    }
}

@MainActor
final class ExportModel: ObservableObject {
    @Published var workflow: NotesWorkflow = .export
    @Published var syncConflict: SyncConflict = .abort
    @Published private(set) var running = false
    @Published private(set) var cancelling = false
    private var exportProcess: Process?
    @Published private(set) var status = "Ready to export"
    @Published private(set) var error: String?
    @Published private(set) var warning: String?
    @Published private(set) var progress: Double?
    @Published private(set) var syncSummary: String?
    @Published private(set) var syncIssues: [String] = []
    @Published private(set) var finished = false
    private var currentRun: ExportRun?
    private var awaitingAutomationConsent = false
    @Published private(set) var output: URL?
    private let script: URL?
    @Published var showsFolderPicker = false
    @Published var showsAIExport = false
    @Published var folderSearch = ""
    @Published var folderSelection: Set<String> = []
    @Published var expandedFolders: Set<String> = []
    @Published var filterByDate = false
    @Published var modifiedAfter = Calendar.current.date(byAdding: .day, value: -7, to: .now) ?? .now
    @Published private(set) var destinationError: String?
    @Published private(set) var notesFolders: [NotesFolder] = []
    @Published private(set) var loadingFolders = false
    @Published private(set) var folderError: String?

    func chooseFolders(_ storedIDs: String) {
        folderSelection = Set(storedIDs.split(separator: ",").map(String.init))
        folderSearch = ""
        expandedFolders = []
        showsFolderPicker = true
        loadFolders()
    }

    func loadFolders() {
        guard !loadingFolders else { return }
        guard let catalog = script?.deletingLastPathComponent().appendingPathComponent("export_notes.scpt") else {
            folderError = "The Apple Notes folder reader is missing."
            return
        }
        loadingFolders = true
        folderError = nil
        Task {
            defer { loadingFolders = false }
            do {
                notesFolders = try await Task.detached { try NotesFolder.load(from: catalog) }.value
                let parents = Dictionary(notesFolders.compactMap { folder in
                    folder.parentID.map { (folder.id, $0) }
                }, uniquingKeysWith: { first, _ in first })
                for id in folderSelection {
                    var child = id
                    while let parent = parents[child], expandedFolders.insert(parent).inserted {
                        child = parent
                    }
                }
            } catch {
                folderError = error.localizedDescription
            }
        }
    }

    init(script: URL? = Bundle.main.url(forResource: "exportnotes", withExtension: "zsh",
                                       subdirectory: "Exporter")) {
        self.script = script
    }

    @discardableResult
    func checkDestination(_ folder: URL, writing: Bool = true) -> Bool {
        destinationError = nil
        var isDirectory: ObjCBool = false
        let manager = FileManager.default
        guard manager.fileExists(atPath: folder.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            destinationError = "Choose a destination folder that is available on this Mac."
            return false
        }
        guard writing else { return true }
        let probe = folder.appendingPathComponent(".notes-exporter-check-\(UUID().uuidString)", isDirectory: true)
        do {
            try manager.createDirectory(at: probe, withIntermediateDirectories: false,
                                        attributes: [.posixPermissions: 0o700])
            try manager.removeItem(at: probe)
            return true
        } catch {
            destinationError = "Notes Exporter can’t write to this folder. Choose another folder or check its macOS permissions."
            return false
        }
    }

    func clearResult() {
        guard !running else { return }
        destinationError = nil
        error = nil
        warning = nil
        output = nil
        syncSummary = nil
        syncIssues = []
        finished = false
    }

    func start(_ settings: ExportSettings) {
        start(.export(settings), destination: settings.destination)
    }

    func startSync(_ settings: DestinationSyncSettings) {
        start(.sync(settings), destination: settings.destination)
    }

    private func start(_ operation: ExportRun, destination: URL) {
        guard !running else { return }
        clearResult()
        guard checkDestination(destination, writing: !operation.isPreview) else { return }
        cancelling = false
        awaitingAutomationConsent = false
        progress = nil
        currentRun = operation
        running = true
        status = "Preparing \(operation.name.lowercased())…"
        Task { await run(operation) }
    }

    func cancel() {
        guard running, !cancelling else { return }
        cancelling = true
        status = "Cancelling \(currentRun?.name.lowercased() ?? "export")…"
        progress = nil
        guard let process = exportProcess, process.isRunning else { return }
        let pid = process.processIdentifier
        if getpgid(pid) == pid {
            // Process gives the exporter its own group. Stop its converters and
            // AppleScript process as well so the temporary snapshot can be cleaned up.
            kill(-pid, SIGTERM)
        } else {
            process.terminate()
        }

        Task {
            try? await Task.sleep(for: .seconds(3))
            guard exportProcess === process, process.isRunning else { return }
            if getpgid(pid) == pid { kill(-pid, SIGKILL) }
            else { kill(pid, SIGKILL) }
        }
    }

    private func run(_ operation: ExportRun) async {
        defer {
            exportProcess = nil
            currentRun = nil
            finished = true
            running = false
            cancelling = false
            progress = nil
        }
        guard !cancelling else {
            status = "\(operation.name) cancelled"
            return
        }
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
            process.arguments = [script.path, "--venv-dir", venv.path] + operation.arguments
            var environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("NOTES_EXPORT_") }
            environment["PATH"] = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
                .joined(separator: ":")
            process.environment = environment
            process.standardOutput = pipe
            process.standardError = logHandle

            try process.run()
            exportProcess = process
            let events = pipe.fileHandleForReading
            for try await line in events.bytes.lines {
                if let event = try? JSONDecoder().decode(ExportEvent.self, from: Data(line.utf8)) {
                    if !cancelling { update(event) }
                }
            }
            await Task.detached { process.waitUntilExit() }.value
            if cancelling {
                status = "\(operation.name) cancelled"
            } else if process.terminationStatus == 0 {
                status = "\(operation.name) complete"
                output = operation.outputFolder
            } else {
                status = "\(operation.name) needs attention"
                if case .sync = operation, syncSummary != nil {
                    output = operation.outputFolder
                } else {
                    let details = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
                    error = failureMessage(code: process.terminationStatus, log: details)
                }
            }
        } catch {
            if cancelling {
                status = "\(operation.name) cancelled"
            } else {
                status = "Couldn’t start \(operation.name.lowercased())"
                self.error = error.localizedDescription
            }
        }
    }

    private func update(_ event: ExportEvent) {
        if case .sync(let settings) = currentRun {
            switch event.type {
            case "summary":
                let activity = [
                    "\(event.pulled ?? 0) from Notes",
                    "\(event.pushed ?? 0) to Notes",
                    "\(event.created ?? 0) new",
                    "\(event.unchanged ?? 0) unchanged",
                    "\(event.conflicts ?? 0) conflicts",
                    "\(event.skipped ?? 0) skipped",
                    "\(event.errors ?? 0) errors"
                ]
                syncSummary = activity.joined(separator: " · ")
            case "pulled", "pushed", "created", "conflicts", "skipped", "errors":
                awaitingAutomationConsent = false
                status = settings.dryRun ? "Checking for changes…" : "Syncing notes…"
                guard ["conflicts", "skipped", "errors"].contains(event.type) else { break }
                if let message = event.message {
                    syncIssues.append([event.path, message].compactMap { $0 }.joined(separator: " · "))
                }
            case "error":
                error = event.message
            default:
                break
            }
            if event.type == "stage", event.stage == "sync", !awaitingAutomationConsent {
                status = settings.dryRun ? "Checking for changes…" : "Syncing notes…"
            }
        }
        if event.type == "warning", event.reason == "notes_storage_denied" {
            warning = "Some original attachments couldn’t be copied. The notes and available files were exported."
        }
        if event.type == "permission", event.state == "prompt" || event.state == "timeout" {
            awaitingAutomationConsent = true
            status = "Waiting for Apple Notes permission…"
        }
        if event.type == "stage", let stage = event.stage {
            if stage == "export", event.status == "started", awaitingAutomationConsent { return }
            let labels = ["export": "Reading Apple Notes…", "images": "Extracting pictures…",
                          "markdown": "Preparing notes…", "note-output": "Formatting notes…", "attachments": "Copying original attachments…",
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
        if code == 3 || error?.contains("-1743") == true {
            return "Allow Notes Exporter to control Apple Notes in System Settings under Privacy & Security → Automation."
        }
        if let error { return error }
        if log.contains("Cannot read Apple Notes data") {
            return "macOS blocked access to the original attachments stored by Apple Notes."
        }
        if log.contains("The snapshot folder already exists") || log.contains("md already exists") {
            return "Choose a fresh destination for this snapshot, or move the existing export to another folder."
        }
        let reason = log.split(separator: "\n").last { $0.hasPrefix("Error:") || $0.hasPrefix("Warning: step") }
        return reason.map(String.init) ?? "The exporter stopped with exit code \(code)."
    }
}
