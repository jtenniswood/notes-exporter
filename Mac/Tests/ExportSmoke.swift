import Darwin
import Foundation

@main
@MainActor
struct ExportSmoke {
    static func main() async throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: root, withIntermediateDirectories: false,
                                    attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: root) }

        let destination = root.appendingPathComponent("Notes Preview", isDirectory: true)
        try manager.createDirectory(at: destination, withIntermediateDirectories: false)
        let script = root.appendingPathComponent("exportnotes.zsh")
        try #"""
        expected=(--root-dir :path --json-log --sync false --sync-only false --folder-hierarchy
                  --note-folders --allow-missing-originals --markdown-only --note-output md --original-attachments false --filter-folder-ids x-coredata://TEST/ICFolder/p4
                  --note-limit 3 --modified-after 2026-01-15)
        [[ "$1" == --venv-dir && -n "$2" ]] || exit 1
        shift 2
        [[ $# -eq ${#expected} && "$2" == */'Notes Preview' ]] || exit 1
        destination="$2"
        expected[2]="$destination"
        for value in "${expected[@]}"; do
            [[ "$1" == "$value" ]] || exit 1
            shift
        done
        print -r -- '{"type":"permission","state":"prompt"}'
        print -r -- '{"type":"stage","stage":"export","status":"started"}'
        print -r -- '{"type":"progress","stage":"export","done":1,"total":1}'
        mkdir -p "$destination/md"
        print -r -- '# Preview note' > "$destination/md/Preview.md"
        print -r -- '{"type":"result","status":"ok","exit_code":0}'
        """#.write(to: script, atomically: true, encoding: .utf8)

        let model = ExportModel(script: script)
        let readOnly = root.appendingPathComponent("Read Only", isDirectory: true)
        try manager.createDirectory(at: readOnly, withIntermediateDirectories: false,
                                    attributes: [.posixPermissions: 0o500])
        defer { try? manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: readOnly.path) }
        guard !model.checkDestination(script), model.destinationError != nil,
              !model.checkDestination(readOnly), model.destinationError != nil,
              model.checkDestination(destination), model.destinationError == nil,
              try manager.contentsOfDirectory(atPath: destination.path).isEmpty else {
            throw CocoaError(.fileWriteUnknown)
        }
        print("Destination check rejected a file and a read-only folder, and left no probe behind.")
        var settings = ExportSettings(destination: destination,
                                   nestedFolders: true, noteFolders: true, noteOutput: .markdown,
                                   copyOriginalAttachments: false,
                                   folderIDs: "x-coredata://TEST/ICFolder/p4", noteLimit: 3)
        precondition(!settings.arguments.contains("--modified-after"))
        settings.modifiedAfter = Calendar(identifier: .gregorian).date(
            from: DateComponents(year: 2026, month: 1, day: 15)
        )
        precondition(settings.arguments.suffix(2) == ["--modified-after", "2026-01-15"])
        var withOriginals = settings
        withOriginals.copyOriginalAttachments = true
        precondition(withOriginals.options.split(separator: "--original-attachments").last?.first == "true")
        var pdfSettings = withOriginals
        pdfSettings.noteOutput = .pdf
        precondition(pdfSettings.options.split(separator: "--note-output").last?.first == "pdf")
        precondition(pdfSettings.options.split(separator: "--original-attachments").last?.first == "false")
        precondition(!pdfSettings.options.contains("--note-folders"))
        precondition(pdfSettings.outputFolder.lastPathComponent == "pdf")
        model.start(settings)
        let deadline = ContinuousClock.now + .seconds(10)
        while model.running && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let expectedOutput = destination.appendingPathComponent("md", isDirectory: true)
        guard !model.running, model.error == nil, model.status == "Export complete",
              model.output == expectedOutput,
              manager.fileExists(atPath: expectedOutput.appendingPathComponent("Preview.md").path) else {
            throw CocoaError(.fileWriteUnknown,
                             userInfo: [NSLocalizedDescriptionKey: model.error ?? model.status])
        }
        print("Native export runner passed settings, processed events, and reported the output folder.")


        let syncScript = root.appendingPathComponent("sync.zsh")
        try #"""
        [[ "$1" == --venv-dir && -n "$2" ]] || exit 1
        shift 2
        [[ "$1" == --sync-destination && "$2" == */'Notes Preview' ]] || exit 1
        shift 2
        [[ "$*" == '--json-log --filter-folder-ids x-coredata://TEST/ICFolder/p4 --create-new --sync-dry-run' ]] || exit 1
        print -r -- '{"type":"stage","stage":"sync","status":"started"}'
        print -r -- '{"type":"conflicts","path":"Meeting.md","message":"Both sides changed."}'
        print -r -- '{"type":"summary","pulled":1,"pushed":2,"created":1,"conflicts":1}'
        exit 2
        """#.write(to: syncScript, atomically: true, encoding: .utf8)
        let sync = ExportModel(script: syncScript)
        let syncSettings = DestinationSyncSettings(
            destination: destination, folderIDs: settings.folderIDs,
            createNew: true, conflict: .abort, dryRun: true
        )
        sync.startSync(syncSettings)
        let syncDeadline = ContinuousClock.now + .seconds(10)
        while sync.running && ContinuousClock.now < syncDeadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        guard sync.finished, sync.status == "Sync preview needs attention", sync.error == nil,
              sync.output == nil, sync.syncSummary?.contains("2 to Notes") == true,
              sync.syncIssues == ["Meeting.md · Both sides changed."] else {
            throw CocoaError(.fileReadCorruptFile,
                             userInfo: [NSLocalizedDescriptionKey: sync.error ?? sync.status])
        }
        print("Native sync runner passed folder selection and preview flags, and displayed a conflict.")

        let cancellableScript = root.appendingPathComponent("cancellable.zsh")
        let childPIDFile = root.appendingPathComponent("child.pid")
        try #"""
        trap 'wait; exit 130' TERM
        /bin/sleep 30 &
        print -r -- $! > "${0:h}/child.pid"
        print -r -- '{"type":"stage","stage":"export","status":"started"}'
        wait
        """#.write(to: cancellableScript, atomically: true, encoding: .utf8)

        let cancellable = ExportModel(script: cancellableScript)
        cancellable.start(settings)
        let startDeadline = ContinuousClock.now + .seconds(10)
        while !manager.fileExists(atPath: childPIDFile.path) && ContinuousClock.now < startDeadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        guard let childPID = Int32(try String(contentsOf: childPIDFile, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        cancellable.cancel()
        let cancelDeadline = ContinuousClock.now + .seconds(5)
        while cancellable.running && ContinuousClock.now < cancelDeadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        guard !cancellable.running, cancellable.status == "Export cancelled",
              cancellable.error == nil, cancellable.output == nil,
              kill(childPID, 0) == -1, errno == ESRCH else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: cancellable.status])
        }
        print("Cancelling an export stopped its child process and returned the app to idle.")
    }
}
