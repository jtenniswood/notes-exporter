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
        let script = root.appendingPathComponent("exportnotes.zsh")
        try #"""
        expected=(--root-dir :path --json-log --sync false --sync-only false --folder-hierarchy
                  --note-folders --markdown-only --original-attachments false --filter-folder-ids x-coredata://TEST/ICFolder/p4 --note-limit 3)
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
        model.start(ExportSettings(destination: destination, mode: .markdownOnly,
                                   nestedFolders: true, noteFolders: true, markdown: true, text: false,
                                   pdf: false, word: false, epub: false, pdfAttachments: true,
                                   originalAttachments: false, folderIDs: "x-coredata://TEST/ICFolder/p4", noteLimit: 3))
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
    }
}
