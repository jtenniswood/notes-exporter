import base64
import fcntl
import json
import os
import re
import shutil
import sys
import tempfile
from pathlib import Path
from typing import Any, Dict, List, Optional
from urllib.parse import quote, unquote, urlsplit

from bs4 import BeautifulSoup

from export_layout import original_attachment_prefixes
from notes_export_utils import get_tracker


NOTE_FILE_EXTENSIONS = {".md", ".html", ".txt"}


def _copy_if_exists(source: Path, target: Path) -> Optional[str]:
    if not source.exists() or not source.is_file():
        return None

    target.parent.mkdir(parents=True, exist_ok=True)
    shutil.copy2(source, target)
    return target.name


def _bundle_image(folder: Path, name: str, content: bytes, document: Path) -> str:
    """Reuse identical images and keep conflicting images linked to their own HTML."""
    target = folder / name
    if target.exists() and target.read_bytes() != content:
        target = folder / f"{document.stem}-{name}"
        index = 2
        while target.exists() and target.read_bytes() != content:
            target = folder / f"{document.stem}-{index}-{name}"
            index += 1
    if not target.exists():
        target.write_bytes(content)
    return target.name


def _copy_html(source: Path, target: Path, filename: str, source_root: Path) -> List[str]:
    source_bytes = source.read_bytes()
    try:
        html_content = source_bytes.decode("utf-8")
    except UnicodeDecodeError:
        html_content = source_bytes.decode("macroman")
    target.parent.mkdir(parents=True, exist_ok=True)
    soup = BeautifulSoup(html_content, "html.parser")
    attachments = []
    embedded_index = 0

    for index, tag in enumerate(soup.find_all("img"), start=1):
        src = tag.get("src", "")
        if src.startswith("data:image/"):
            embedded_index += 1
            header, _, encoded = src.partition(",")
            match = re.fullmatch(r"data:image/([a-z0-9.+-]+)(?:;[^,]*)?;base64", header, re.I)
            if not match or not encoded:
                continue
            extension = match[1].lower().replace("svg+xml", "svg")
            try:
                content = base64.b64decode("".join(encoded.split()), validate=True)
            except ValueError:
                print(f"Warning: Could not decode embedded image in {source}")
                continue
            name = f"{filename}-attachment-{embedded_index:03d}.{extension}"
        else:
            if not src or src.startswith(("/", "#")):
                continue
            try:
                url = urlsplit(src)
            except ValueError:
                continue
            if url.scheme or url.netloc or not url.path:
                continue
            image = (source.parent / unquote(url.path)).resolve()
            if not image.is_relative_to(source_root) or not image.is_file():
                continue
            name = image.name
            if not name.startswith(f"{filename}-attachment-"):
                name = f"{filename}-attachment-linked-{index:03d}{image.suffix}"
            content = image.read_bytes()

        attachment = _bundle_image(target.parent, name, content, target)
        tag["src"] = f"./{quote(attachment)}"
        attachments.append(attachment)

    target.write_text(str(soup) if attachments else html_content, encoding="utf-8")
    return attachments


def _markdown_path(tracker, notebook: str, filename: str) -> Path:
    flat = tracker._get_file_path("md", notebook, filename, ".md")
    bundled = flat.parent / filename / flat.name
    primary, fallback = (bundled, flat) if tracker._uses_note_folders() else (flat, bundled)
    return fallback if not primary.is_file() and fallback.is_file() else primary


def _copy_markdown_attachments(md_file: Path, target_dir: Path, filename: str) -> List[str]:
    attachments = []
    for subdir in (Path("."), Path("attachments")):
        source_dir = md_file.parent / subdir
        if not source_dir.is_dir():
            continue
        for source in sorted(source_dir.iterdir()):
            if source.suffix.lower() in NOTE_FILE_EXTENSIONS:
                continue
            if source.name.startswith((f"{filename}-attachment-", *original_attachment_prefixes(filename))):
                relative_path = subdir / source.name
                if _copy_if_exists(source, target_dir / relative_path):
                    attachments.append(relative_path.as_posix())
    return attachments


def _within(path: Path, directory: Path) -> bool:
    """Check containment, including case aliases on case-insensitive volumes."""
    if path.is_relative_to(directory):
        return True
    if not directory.exists():
        return False
    return any(parent.exists() and parent.samefile(directory) for parent in (path, *path.parents))


def _validate_destination(destination: Path, source_root: Path):
    if destination.is_symlink():
        raise ValueError(f"Consolidation destination is a symbolic link: {destination}")

    resolved = destination.resolve()
    input_dirs = [
        (source_root / name).resolve()
        for name in ("data", "raw", "html", "text", "md", "pdf", "docx")
    ]
    if _within(source_root, resolved) or any(
        _within(path, resolved) or _within(resolved, path) for path in input_dirs
    ):
        raise ValueError(f"Consolidation destination overlaps the source export: {destination}")

    if not destination.exists():
        return
    if not destination.is_dir():
        raise ValueError(f"Consolidation destination is not a directory: {destination}")
    if not any(destination.iterdir()):
        return

    # Recognize existing bundles through their index and per-note file manifests.
    try:
        index = json.loads((destination / "index.json").read_text(encoding="utf-8"))
        if Path(index["sourceRoot"]).resolve() != source_root:
            raise ValueError("source export changed")
        managed = {Path("index.json")}
        for note in index["notes"]:
            directory = Path(note["path"])
            metadata_path = directory / "metadata.json"
            if directory.is_absolute() or ".." in directory.parts:
                raise ValueError("invalid note path")
            if not (destination / metadata_path).resolve().is_relative_to(resolved):
                raise ValueError("metadata outside destination")
            metadata = json.loads((destination / metadata_path).read_text(encoding="utf-8"))
            managed.add(metadata_path)
            for value in metadata.get("files", {}).values():
                names = value if isinstance(value, list) else [value]
                for name in names:
                    managed.add(directory / name)
    except (OSError, ValueError, KeyError, TypeError, AttributeError) as exc:
        raise ValueError(f"Consolidation destination is not a recognized bundle: {destination}") from exc

    for entry in destination.rglob("*"):
        if entry.is_symlink() or (not entry.is_dir() and entry.relative_to(destination) not in managed):
            raise ValueError(f"Consolidation destination contains an unmanaged file: {entry}")


def _note_metadata(note_id: str, notebook: str, note_info: Dict[str, Any], files: Dict[str, Any]) -> Dict[str, Any]:
    filename = note_info.get("filename", f"note-{note_id}")
    metadata = {
        "noteId": note_id,
        "fullNoteId": note_info.get("fullNoteId"),
        "notebook": notebook,
        "filename": filename,
        "created": note_info.get("created"),
        "modified": note_info.get("modified"),
        "firstExported": note_info.get("firstExported"),
        "lastExported": note_info.get("lastExported"),
        "exportCount": note_info.get("exportCount"),
        "deletedDate": note_info.get("deletedDate"),
        "files": files,
    }
    return {key: value for key, value in metadata.items() if value not in (None, {}, [])}


def _build_bundle(tracker, root: Path, destination: Path, staged: Path):
    index = {"root": str(destination), "sourceRoot": str(root), "notes": []}
    data_files = sorted(tracker.get_all_data_files())
    if not data_files:
        raise ValueError(f"No tracking files found in {tracker.data_directory}")

    include_deleted = os.getenv("NOTES_EXPORT_INCLUDE_DELETED", "false").lower() == "true"
    attachment_count = 0
    for json_file in data_files:
        # Fail the rebuild if a tracking file is unreadable instead of dropping its notes.
        notebook_data = json.loads(json_file.read_text(encoding="utf-8"))
        if not isinstance(notebook_data, dict) or any(
            not isinstance(info, dict) for info in notebook_data.values()
        ):
            raise ValueError(f"Invalid note tracking data in {json_file}")

        for note_id, note_info in sorted(notebook_data.items(), key=lambda item: str(item[1].get("filename", ""))):
            if "deletedDate" in note_info and not include_deleted:
                continue

            filename = note_info.get("filename", f"note-{note_id}")
            if not isinstance(filename, str) or filename in ("", ".", "..") or Path(filename).name != filename:
                raise ValueError(f"Invalid note filename in {json_file}: {filename!r}")
            notebook = tracker.subdir_for(json_file, note_info)
            notebook_path = Path(notebook)
            if notebook_path.is_absolute() or ".." in notebook_path.parts:
                raise ValueError(f"Invalid notebook path in {json_file}: {notebook!r}")
            target_dir = staged / notebook_path / filename
            target_dir.mkdir(parents=True, exist_ok=True)
            if (target_dir / "metadata.json").exists():
                raise ValueError(f"Multiple notes use the same bundle path: {notebook}/{filename}")

            files: Dict[str, Any] = {}
            md_file = _markdown_path(tracker, notebook, filename)
            if _copy_if_exists(md_file, target_dir / md_file.name):
                files["markdown"] = md_file.name
            attachments = _copy_markdown_attachments(md_file, target_dir, filename)

            for folder, key, suffix in (
                ("html", "html", ".html"),
                ("raw", "rawHtml", ".raw.html"),
            ):
                source = tracker._get_file_path(folder, notebook, filename, ".html")
                if source.is_file():
                    target = target_dir / f"{filename}{suffix}"
                    attachments.extend(_copy_html(source, target, filename, (root / folder).resolve()))
                    files[key] = target.name

            for folder, key, extension, target_suffix in (
                ("text", "text", ".txt", ".txt"),
                ("pdf", "exportPdf", ".pdf", ".export.pdf"),
                ("docx", "word", ".docx", ".docx"),
                ("epub", "epub", ".epub", ".epub"),
            ):
                source = tracker._get_file_path(folder, notebook, filename, extension)
                copied = _copy_if_exists(source, target_dir / f"{filename}{target_suffix}")
                if copied:
                    files[key] = copied

            attachments = sorted(set(attachments))
            if attachments:
                files["attachments"] = attachments
                attachment_count += len(attachments)

            metadata = _note_metadata(note_id, notebook, note_info, files)
            (target_dir / "metadata.json").write_text(
                json.dumps(metadata, indent=2, sort_keys=True), encoding="utf-8"
            )
            index["notes"].append({
                "noteId": note_id,
                "notebook": notebook,
                "filename": filename,
                "path": str(target_dir.relative_to(staged)),
                "fileCount": sum(len(value) if isinstance(value, list) else 1 for value in files.values()),
                "attachmentCount": len(attachments),
            })

    (staged / "index.json").write_text(
        json.dumps(index, indent=2, sort_keys=True), encoding="utf-8"
    )
    return len(index["notes"]), attachment_count


def consolidate_export():
    tracker = get_tracker()
    root = Path(tracker.root_directory).resolve()
    custom_dir = os.getenv("NOTES_EXPORT_CONSOLIDATED_DIR")
    destination = Path(custom_dir).expanduser().absolute() if custom_dir else root / "notes"
    _validate_destination(destination, root)
    destination = destination.resolve()
    destination.parent.mkdir(parents=True, exist_ok=True)

    workspace = Path(tempfile.mkdtemp(prefix=".notes-consolidate-", dir=destination.parent))
    staged = workspace / "new"
    backup = workspace / "previous"
    try:
        staged.mkdir()
        note_count, attachment_count = _build_bundle(tracker, root, destination, staged)

        # Serialize swaps by exporters targeting the same parent directory.
        parent_fd = os.open(destination.parent, os.O_RDONLY)
        try:
            fcntl.flock(parent_fd, fcntl.LOCK_EX)
            _validate_destination(destination, root)
            try:
                if destination.exists():
                    destination.rename(backup)
                staged.rename(destination)
            except BaseException:
                if backup.exists() and not destination.exists():
                    backup.rename(destination)
                raise
        finally:
            os.close(parent_fd)

        if backup.exists():
            shutil.rmtree(backup)
    finally:
        if not backup.exists():
            shutil.rmtree(workspace)

    print(f"Consolidated {note_count} note(s) into {destination}")
    print(f"Copied {attachment_count} attachment(s)")


if __name__ == "__main__":
    try:
        consolidate_export()
    except (OSError, ValueError) as exc:
        print(f"Error consolidating notes: {exc}", file=sys.stderr)
        sys.exit(1)
