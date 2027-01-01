"""Local, export-only MCP endpoint bundled with Notes Exporter.app."""

import fcntl
import json
import os
import subprocess
import tempfile
from pathlib import Path

from notes_service.mcp_server import NotesMcp, ToolError, serve

SCRIPT_DIR = Path(__file__).resolve().parent
SUPPORT = Path.home() / "Library/Application Support/Notes Exporter/MCP"
FORMAT_OPTIONS = {
    "markdown": "--convert-markdown",
    "pdf": "--convert-pdf",
    "word": "--convert-word",
}
DISABLED = "Enable AI Export in Notes Exporter.app and save its export settings."


def filter_value(values):
    if not isinstance(values, list) or any(
        not isinstance(value, str) or not value.strip() or "," in value or "\0" in value
        for value in values
    ):
        raise ToolError("Filters must be lists of names without commas.")
    return ",".join(values)


def export_notes(server, note_limit=None, folders=None, accounts=None, formats=None, update_all=False):
    if note_limit is not None and (type(note_limit) is not int or note_limit < 1):
        raise ToolError("note_limit must be a positive integer.")
    if type(update_all) is not bool:
        raise ToolError("update_all must be a boolean.")
    if formats is not None and (
        not isinstance(formats, list)
        or any(not isinstance(fmt, str) or fmt not in FORMAT_OPTIONS for fmt in formats)
    ):
        raise ToolError("Formats must be a list containing markdown, pdf, or word.")

    env = {key: value for key, value in os.environ.items() if not key.startswith("NOTES_EXPORT_")}
    env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
    env["PYTHONDONTWRITEBYTECODE"] = "1"
    for names, variable in ((folders, "NOTES_EXPORT_FILTER_FOLDERS"), (accounts, "NOTES_EXPORT_FILTER_ACCOUNTS")):
        if names is not None:
            env[variable] = filter_value(names)
    try:
        with (server.support / "export.lock").open("a") as lock:
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                raise ToolError("An AI export is already running.") from None
            settings = json.loads(server.profile.read_text(encoding="utf-8"))
            return run_export(server, settings, env, formats or [], note_limit, update_all, lock.fileno())
    except (FileNotFoundError, ValueError, KeyError):
        raise ToolError("Save the AI Export settings again in Notes Exporter.app.") from None
    except OSError:
        raise ToolError("Could not write to the export destination or start the exporter.") from None


def run_export(server, settings, env, formats, note_limit, update_all, lock_fd):
    destination = Path(settings["destination"])
    if not destination.is_absolute() or not destination.is_dir():
        raise ToolError("The saved destination is unavailable. Choose a folder in Notes Exporter.app.")
    snapshot_format = settings.get("snapshotFormat")
    if snapshot_format and formats:
        raise ToolError("Select Custom Formats in the app and save the AI Export settings to add formats per request.")

    args = list(settings["options"])
    if note_limit is not None:
        saved_limit = settings.get("noteLimit")
        args += ["--note-limit", str(min(note_limit, saved_limit) if saved_limit else note_limit)]
    if update_all:
        args += ["--update-all"]
    for fmt in formats:
        args += [FORMAT_OPTIONS[fmt], "true"]

    export_root = destination / "AI Exports"
    if export_root.is_symlink():
        raise ToolError("Choose a destination with a regular AI Exports folder.")
    export_root.mkdir(exist_ok=True, mode=0o700)
    output = export_root
    if snapshot_format:
        export_root = Path(tempfile.mkdtemp(prefix="Export-", dir=export_root))
        output = export_root / snapshot_format

    result = subprocess.run(
        ["/bin/zsh", str(server.script), "--venv-dir", str(server.support / "Python"),
         "--root-dir", str(export_root), *args],
        env=env,
        stdin=subprocess.DEVNULL,
        stdout=subprocess.PIPE,
        stderr=subprocess.DEVNULL,
        text=True,
        errors="replace",
        pass_fds=(lock_fd,),
    )
    if result.returncode == 3:
        raise ToolError("Allow your MCP client to control Notes in macOS Privacy & Security → Automation.")
    if result.returncode:
        raise ToolError(f"Export stopped with exit code {result.returncode}. Check the settings in Notes Exporter.app.")
    for line in result.stdout.splitlines():
        event = json.loads(line)
        if event.get("type") == "stage" and event.get("stage") == "export" and event.get("status") == "finished":
            summary = {"output_directory": str(output), "notes_exported": event["processed"]}
            return {"content": [{"type": "text", "text": json.dumps(summary)}], "structuredContent": summary}
    raise ToolError("The exporter did not report how many notes it processed.")


class AppMcp(NotesMcp):
    tool_entries = [{
        "name": "export_notes",
        "handler": export_notes,
        "spec": {
            "name": "export_notes",
            "description": "Export Apple Notes using the saved Mac app settings and return the output folder and count. "
                           "Folder and account filters narrow the app's selection. Additional formats require Custom Formats.",
            "inputSchema": {
                "type": "object",
                "properties": {
                    "note_limit": {"type": "integer", "minimum": 1},
                    "folders": {"type": "array", "items": {"type": "string"}},
                    "accounts": {"type": "array", "items": {"type": "string"}},
                    "formats": {"type": "array", "items": {"enum": list(FORMAT_OPTIONS)}},
                    "update_all": {"type": "boolean", "default": False},
                },
                "additionalProperties": False,
                "required": [],
            },
            "annotations": {"readOnlyHint": False, "destructiveHint": True,
                            "idempotentHint": False, "openWorldHint": False},
        },
    }]

    def __init__(self, support=SUPPORT, script=SCRIPT_DIR / "exportnotes.zsh"):
        self.support = support
        self.script = script
        self.profile = support / "settings.json"

    def initialize(self, params):
        result = super().initialize(params)
        result["serverInfo"].update(name="notes-exporter-app", title="Notes Exporter for Mac")
        result["instructions"] = "Call export_notes to export Apple Notes after the user asks for an export."
        return result

    def tools(self):
        return self.tool_entries if self.profile.is_file() else []

    def unavailable_tool(self, entry):
        return DISABLED


if __name__ == "__main__":
    raise SystemExit(serve(AppMcp()))
