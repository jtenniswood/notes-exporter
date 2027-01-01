"""Synchronize Apple Notes with a Markdown directory using a per-directory baseline."""

import argparse
import fcntl
import hashlib
import html
import json
import os
import re
import subprocess
import tempfile
import unicodedata
from contextlib import contextmanager
from pathlib import Path

from bs4 import BeautifulSoup
from markdownify import markdownify

import output_format as fmt

STATE_FILE = ".notes-sync.json"
CONFLICT_FILE = re.compile(r"\.notes-conflict-[0-9a-f]{12}\.md$")
ATTACHMENT_ELEMENTS = ("object", "attachment", "img", "audio", "video", "iframe")


class StateWriteError(Exception):
    """Stop the run when further operations cannot be recorded reliably."""


class UnsupportedNoteError(Exception):
    """The note contains content that cannot round-trip safely."""


def notes_command(operation, **fields):
    script = Path(__file__).with_name("notes_destination_bridge.js")
    with tempfile.NamedTemporaryFile(mode="w", encoding="utf-8") as request:
        json.dump({"operation": operation, **fields}, request)
        request.flush()
        response = subprocess.run(
            ["osascript", "-l", "JavaScript", str(script), request.name],
            capture_output=True, text=True, timeout=180,
        )
    if response.returncode:
        raise RuntimeError(response.stderr.strip() or "osascript failed")
    result = json.loads(response.stdout)
    if "error" in result:
        raise RuntimeError(result["error"])
    return result


def digest(data):
    return hashlib.sha256(data).hexdigest()


def safe_name(value):
    value = re.sub(r'[/\\:\x00-\x1f]', "-", value).strip(" .") or "Untitled"
    return value.encode("utf-8")[:160].decode("utf-8", errors="ignore")


def path_key(path):
    return unicodedata.normalize("NFC", str(path)).casefold()


def atomic_write(path, data, expected=None):
    """Publish a complete file, refusing an unexpected destination."""
    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as temporary:
        staged = Path(temporary.name)
        try:
            temporary.write(data)
            temporary.flush()
            os.fsync(temporary.fileno())
            if expected is None:
                os.link(staged, path)
            else:
                if path.read_bytes() != expected:
                    raise RuntimeError("File changed during sync. Run sync again.")
                os.replace(staged, path)
        finally:
            staged.unlink(missing_ok=True)


@contextmanager
def destination_lock(root, dry_run):
    if not root.exists():
        if dry_run:
            yield
            return
        root.mkdir(parents=True, exist_ok=True)
    # Lock the directory itself to avoid creating or replacing a lock file.
    fd = os.open(root, os.O_RDONLY | os.O_DIRECTORY)
    try:
        try:
            fcntl.flock(fd, (fcntl.LOCK_SH if dry_run else fcntl.LOCK_EX) | fcntl.LOCK_NB)
        except BlockingIOError as error:
            raise RuntimeError("This destination is already syncing.") from error
        yield
    finally:
        os.close(fd)


def to_markdown(title, body, attachments):
    soup = BeautifulSoup(body, "html.parser")
    if attachments or soup.find(ATTACHMENT_ELEMENTS):
        raise UnsupportedNoteError("This note has attachments. Use Export to copy it.")

    container = soup.body or soup
    first = next((node for node in container.children if str(node).strip()), None)
    if first is not None and hasattr(first, "get_text") and first.get_text(strip=True) == title.strip():
        first.extract()
    content = markdownify(str(container), heading_style="ATX").strip()
    heading = markdownify(f"<h1>{html.escape(title or 'Untitled')}</h1>", heading_style="ATX").strip()
    return (heading + ("\n\n" + content if content else "") + "\n").encode("utf-8")


def from_markdown(path, data, default_title):
    source = data.decode("utf-8-sig")
    result = subprocess.run(
        ["pandoc", "-f", "markdown", "-t", "html", "--wrap=none"],
        input=source, capture_output=True, text=True, timeout=60,
    )
    if result.returncode:
        raise RuntimeError(f"pandoc: {result.stderr.strip()}")
    soup = BeautifulSoup(result.stdout, "html.parser")
    if soup.find(ATTACHMENT_ELEMENTS):
        raise RuntimeError("Sync of Markdown images and attachments is unsupported.")
    first = soup.find()
    if first is not None and first.name == "h1":
        title = first.get_text(" ", strip=True) or default_title
    else:
        title = default_title
        soup.insert(0, BeautifulSoup(f"<h1>{html.escape(title)}</h1>", "html.parser"))
    if path.read_bytes() != data:
        raise RuntimeError("Markdown changed during sync. Run sync again.")
    return title, str(soup)


class DestinationSync:
    def __init__(self, root, args):
        self.root = root
        self.args = args
        self.state_path = root / STATE_FILE
        self.state_bytes = None
        self.stats = dict(pulled=0, pushed=0, created=0, unchanged=0, conflicts=0, skipped=0, errors=0)

    def report(self, kind, path, message):
        self.stats[kind] += 1
        fmt.emit(kind, path=str(path), message=message, dry_run=self.args.dry_run)
        prefix = "[DRY RUN] " if self.args.dry_run else ""
        print(f"{prefix}{path} · {message}")

    def path(self, relative):
        path = self.root / relative
        if Path(relative).is_absolute() or ".." in Path(relative).parts or path.resolve() != path:
            raise RuntimeError(f"Invalid or symlinked sync path: {relative}")
        return path

    def load(self):
        self.path(STATE_FILE)
        if self.state_path.exists():
            self.state_bytes = self.state_path.read_bytes()
            state = json.loads(self.state_bytes)
            if not isinstance(state, dict) or state.get("version") != 1:
                raise RuntimeError(f"Unsupported sync state version in {self.state_path}")
            if not all(isinstance(state.get(key), dict) for key in ("notes", "pending")):
                raise RuntimeError(f"Invalid sync state in {self.state_path}")
            return state
        return {"version": 1, "notes": {}, "pending": {}}

    def save(self):
        if not self.args.dry_run:
            data = (json.dumps(self.state, ensure_ascii=False, indent=2) + "\n").encode("utf-8")
            try:
                atomic_write(self.state_path, data, self.state_bytes)
            except (OSError, RuntimeError) as error:
                raise StateWriteError(f"Could not save {self.state_path}: {error}") from error
            self.state_bytes = data

    def record(self, note_id, folder_id, relative, data, revision):
        self.state["notes"][note_id] = {
            "path": str(relative), "folder": folder_id, "hash": digest(data), "revision": revision
        }
        self.state["pending"].pop(str(relative), None)
        self.save()

    def selected(self, folder):
        return (
            (not self.args.filter_folder_ids or folder["id"] in self.args.filter_folder_ids)
            and (not self.args.filter_accounts or folder["account"] in self.args.filter_accounts)
            and (not self.args.filter_folders or
                 bool({folder["path"][-1], "/".join(folder["path"])} & self.args.filter_folders))
        )

    def remote_markdown(self, note):
        result = notes_command("read", id=note["id"], revision=note["revision"])
        return to_markdown(note["revision"][0], result["body"], result["attachments"])

    def sync_note(self, folder, note, relative, previous):
        path = self.path(relative)
        if note["locked"]:
            self.report("skipped", relative, "Password-protected note")
            return
        local = path.read_bytes() if path.exists() else None
        if previous and local is None:
            self.report("skipped", relative, "Tracked Markdown file is missing. Restore it to resume sync.")
            return

        revision = note["revision"]
        local_changed = previous is not None and digest(local) != previous["hash"]
        remote_changed = previous is None or revision != previous["revision"]
        if not (local_changed or remote_changed):
            self.stats["unchanged"] += 1
            return

        if local_changed and (not remote_changed or self.args.conflict == "local"):
            if not self.args.dry_run:
                title, body = from_markdown(path, local, revision[0])
                result = notes_command("update", id=note["id"], revision=revision, title=title, body=body)
                self.record(note["id"], folder["id"], relative, local, result["revision"])
            self.report("pushed", relative, "Markdown → Apple Notes")
            return

        remote = self.remote_markdown(note)
        if local_changed and remote != local and self.args.conflict == "abort":
            conflict_key = digest(str(relative).encode() + b"\0" + remote)[:12]
            sidecar = relative.with_name(f"{safe_name(relative.stem)}.notes-conflict-{conflict_key}.md")
            if not self.args.dry_run and not self.path(sidecar).exists():
                atomic_write(self.path(sidecar), remote)
            self.report("conflicts", relative, f"Both sides changed. Apple Notes version at {sidecar}.")
            return
        if previous is None and local is not None and local != remote:
            raise RuntimeError("A file occupies the new note path. Move it before syncing.")
        if not self.args.dry_run and local != remote:
            atomic_write(path, remote, local)
        self.record(note["id"], folder["id"], relative, remote, revision)
        self.report("pulled", relative, "Apple Notes → Markdown")

    def import_file(self, relative, folder):
        path = self.path(relative)
        if self.args.dry_run:
            self.report("created", relative, "Would create an Apple Note")
            return
        data = path.read_bytes()
        title, body = from_markdown(path, data, relative.stem)
        # Let a user verify an interrupted creation before retrying it.
        self.state["pending"][str(relative)] = folder["id"]
        self.save()
        result = notes_command("create", folder=folder["id"], title=title, body=body)
        self.record(result["id"], folder["id"], relative, data, result["revision"])
        self.report("created", relative, "Created in Apple Notes")

    def process(self):
        fmt.emit("stage", stage="sync", status="started")
        self.state = self.load()
        folders = notes_command("inventory")["folders"]
        selected = [folder for folder in folders if self.selected(folder)]
        filtered = bool(self.args.filter_accounts or self.args.filter_folders or self.args.filter_folder_ids)
        if filtered and not selected:
            raise RuntimeError("No Apple Notes folders matched the supplied filters.")
        folder_ids = {folder["id"] for folder in selected}
        live_ids = {note["id"] for folder in folders for note in folder["notes"]}
        reserved = {path_key(entry["path"]) for entry in self.state["notes"].values()}
        destinations = {}

        for folder in selected:
            directory = Path(safe_name(folder["account"]), *(safe_name(name) for name in folder["path"]))
            # Add stable suffixes when sanitizing folds two names into the same path.
            destinations.setdefault(path_key(directory), []).append((folder, directory))

        import_dirs = {}
        for group in destinations.values():
            for folder, directory in group:
                if len(group) > 1:
                    directory = directory.with_name(f"{directory.name}--{digest(folder['id'].encode())[:12]}")
                import_dirs[directory] = folder
                for note in folder["notes"]:
                    previous = self.state["notes"].get(note["id"])
                    note_key = digest(note["id"].encode())[:12]
                    title = safe_name(note["revision"][0])
                    relative = Path(previous["path"]) if previous else directory / f"{title}--{note_key}.md"
                    reserved.add(path_key(relative))
                    try:
                        self.sync_note(folder, note, relative, previous)
                    except UnsupportedNoteError as error:
                        self.report("skipped", relative, str(error))
                    except (OSError, ValueError, RuntimeError, subprocess.SubprocessError) as error:
                        self.report("errors", relative, str(error))

        for note_id, entry in self.state["notes"].items():
            if (not filtered or entry["folder"] in folder_ids) and note_id not in live_ids:
                self.report("skipped", entry["path"], "Apple Note is missing. Markdown copy retained.")
        for relative, folder_id in self.state["pending"].items():
            if not filtered or folder_id in folder_ids:
                self.report("errors", relative, f"Creation was interrupted. Check Apple Notes before clearing the pending entry in {STATE_FILE}.")

        if self.args.create_new:
            if len(selected) == 1:
                import_dirs[Path(".")] = selected[0]
            for directory, folder in import_dirs.items():
                for path in self.path(directory).glob("*"):
                    relative = path.relative_to(self.root)
                    if (path.suffix.lower() != ".md" or not path.is_file() or path.is_symlink()
                            or path.name.startswith(".") or CONFLICT_FILE.search(path.name)
                            or path.name.endswith(".conflict.md") or path_key(relative) in reserved
                            or str(relative) in self.state["pending"]):
                        continue
                    try:
                        self.import_file(relative, folder)
                    except (OSError, ValueError, RuntimeError, subprocess.SubprocessError) as error:
                        self.report("errors", relative, str(error))

    def run(self):
        with destination_lock(self.root, self.args.dry_run):
            self.process()
        fmt.emit("summary", command="sync_destination", **self.stats)
        print("Sync totals · " + ", ".join(f"{value} {name}" for name, value in self.stats.items()))
        return 2 if self.stats["errors"] or self.stats["conflicts"] else 0


def names(value):
    return {part.strip() for part in value.split(",") if part.strip()}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("destination", type=Path)
    parser.add_argument("--dry-run", action="store_true")
    parser.add_argument("--create-new", action="store_true")
    parser.add_argument("--conflict", choices=("abort", "local", "remote"), default="abort")
    parser.add_argument("--filter-accounts", type=names)
    parser.add_argument("--filter-folders", type=names)
    parser.add_argument("--filter-folder-ids", type=names)
    fmt.add_json_arg(parser)
    args = parser.parse_args()
    fmt.setup_from_args(args)
    try:
        return DestinationSync(args.destination.expanduser().resolve(), args).run()
    except (OSError, ValueError, RuntimeError, StateWriteError, subprocess.SubprocessError) as error:
        fmt.emit("error", message=str(error))
        print(f"Sync error · {error}")
        return 5


if __name__ == "__main__":
    raise SystemExit(main())
