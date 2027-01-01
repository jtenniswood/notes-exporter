import os
import re
import shutil
import subprocess
import sqlite3
import sys
import tempfile
from dataclasses import dataclass
from pathlib import Path
from typing import Dict, Iterable, List, Optional
from urllib.parse import quote

import events
from notes_export_utils import file_sha256, get_tracker
from tracker_io import unescape


NOTES_DATA_DIR = Path.home() / "Library" / "Group Containers" / "group.com.apple.notes"
NOTE_DB_NAME = "NoteStore.sqlite"
START_MARKER = "<!-- notes-exporter-pdf-attachments:start -->"
END_MARKER = "<!-- notes-exporter-pdf-attachments:end -->"


@dataclass
class PdfAttachment:
    note_id: str
    source_path: Path
    original_name: str
    creation_time: Optional[float] = None
    modification_time: Optional[float] = None
    is_pdf: bool = True


def _notes_data_dir() -> Path:
    return Path(os.getenv("NOTES_EXPORT_NOTES_DATA_DIR", NOTES_DATA_DIR)).expanduser()


def _copy_database(notes_dir: Path) -> Path:
    source_db = notes_dir / NOTE_DB_NAME
    tmp_dir = Path(tempfile.mkdtemp(prefix="notes-exporter-db-"))
    tmp_db = tmp_dir / NOTE_DB_NAME

    try:
        shutil.copy2(source_db, tmp_db)
        for suffix in ("-wal", "-shm"):
            try:
                shutil.copy2(Path(f"{source_db}{suffix}"), Path(f"{tmp_db}{suffix}"))
            except FileNotFoundError:
                continue
    except OSError:
        shutil.rmtree(tmp_dir, ignore_errors=True)
        raise

    return tmp_db


def _get_keys(conn: sqlite3.Connection) -> Dict[str, int]:
    rows = conn.execute("SELECT Z_NAME, Z_ENT FROM Z_PRIMARYKEY").fetchall()
    return {name: ent for name, ent in rows}


def _get_account_paths(conn: sqlite3.Connection, keys: Dict[str, int], notes_dir: Path) -> List[Path]:
    account_key = keys.get("ICAccount")
    if not account_key:
        return []

    rows = conn.execute(
        """
        SELECT ZIDENTIFIER
        FROM ZICCLOUDSYNCINGOBJECT
        WHERE Z_ENT = ? AND ZIDENTIFIER IS NOT NULL
        """,
        (account_key,),
    ).fetchall()

    return [notes_dir / "Accounts" / row["ZIDENTIFIER"] for row in rows if row["ZIDENTIFIER"]]


def _column_exists(conn: sqlite3.Connection, table: str, column: str) -> bool:
    rows = conn.execute(f"PRAGMA table_info({table})").fetchall()
    return any(row["name"].lower() == column.lower() for row in rows)


def _resolve_source(notes_dir: Path, account_paths: Iterable[Path], relative_path: Path) -> Optional[Path]:
    candidates = [account_path / relative_path for account_path in account_paths]
    candidates.append(notes_dir / relative_path)

    for candidate in candidates:
        if candidate.exists():
            return candidate

    return None


def _core_time_to_epoch(value) -> Optional[float]:
    if value in (None, "", 0):
        return None
    try:
        return float(value) + 978307200
    except (TypeError, ValueError):
        return None


def _find_media_pdfs(conn: sqlite3.Connection, keys: Dict[str, int], notes_dir: Path, account_paths: List[Path],
                     include_originals: bool = False) -> List[PdfAttachment]:
    media_key = keys.get("ICMedia")
    if not media_key:
        return []

    has_generation = _column_exists(conn, "ZICCLOUDSYNCINGOBJECT", "ZGENERATION1")
    generation_expr = "a.ZGENERATION1" if has_generation else "NULL"

    rows = conn.execute(
        f"""
        SELECT
            a.ZIDENTIFIER AS media_identifier,
            a.ZFILENAME AS filename,
            {generation_expr} AS generation,
            b.ZNOTE AS note_pk,
            b.ZCREATIONDATE AS created,
            b.ZMODIFICATIONDATE AS modified,
            a.ZTYPEUTI AS media_uti,
            b.ZTYPEUTI AS attachment_uti,
            (lower(coalesce(a.ZFILENAME, '')) LIKE '%.pdf'
             OR lower(coalesce(a.ZTYPEUTI, '')) IN ('public.pdf', 'com.adobe.pdf', 'application/pdf')
             OR lower(coalesce(b.ZTYPEUTI, '')) IN ('public.pdf', 'com.adobe.pdf', 'application/pdf')) AS is_pdf
        FROM ZICCLOUDSYNCINGOBJECT AS a
        JOIN ZICCLOUDSYNCINGOBJECT AS b ON b.ZMEDIA = a.Z_PK
        WHERE
            a.Z_ENT = ?
            AND b.ZNOTE IS NOT NULL
            AND (? OR is_pdf)
        ORDER BY b.Z_PK
        """,
        (media_key, include_originals),
    ).fetchall()

    attachments: List[PdfAttachment] = []
    for row in rows:
        filename = row["filename"] or ("Attachment.pdf" if row["is_pdf"] else "")
        identifier = row["media_identifier"]
        if not identifier or not filename:
            continue
        parts = ["Media", identifier]
        if row["generation"]:
            parts.append(row["generation"])
        parts.append(filename)
        if any(part in ("", ".", "..") or Path(part).name != part for part in parts):
            continue

        source = _resolve_source(notes_dir, account_paths, Path(*parts))
        if not source:
            print(f"Warning: Attachment source not found for note {row['note_pk']}: {Path(*parts)}")
            continue

        attachments.append(
            PdfAttachment(
                note_id=str(row["note_pk"]),
                source_path=source,
                original_name=filename,
                is_pdf=bool(row["is_pdf"]),
                creation_time=_core_time_to_epoch(row["created"]),
                modification_time=_core_time_to_epoch(row["modified"]),
            )
        )

    return attachments


def _find_scan_pdfs(conn: sqlite3.Connection, keys: Dict[str, int], notes_dir: Path, account_paths: List[Path]) -> List[PdfAttachment]:
    attachment_key = keys.get("ICAttachment")
    if not attachment_key:
        return []

    has_generation = _column_exists(conn, "ZICCLOUDSYNCINGOBJECT", "ZFALLBACKPDFGENERATION")
    generation_expr = "ZFALLBACKPDFGENERATION" if has_generation else "NULL"

    rows = conn.execute(
        f"""
        SELECT
            ZIDENTIFIER AS identifier,
            {generation_expr} AS generation,
            ZNOTE AS note_pk,
            ZCREATIONDATE AS created,
            ZMODIFICATIONDATE AS modified
        FROM ZICCLOUDSYNCINGOBJECT
        WHERE
            Z_ENT = ?
            AND ZNOTE IS NOT NULL
            AND ZTYPEUTI IN ('com.apple.paper.doc.scan', 'com.apple.paper.doc.pdf')
        """,
        (attachment_key,),
    ).fetchall()

    attachments: List[PdfAttachment] = []
    for row in rows:
        parts = ["FallbackPDFs", row["identifier"]]
        if row["generation"]:
            parts.append(row["generation"])
        parts.append("FallbackPDF.pdf")

        source = _resolve_source(notes_dir, account_paths, Path(*parts))
        if not source:
            continue

        attachments.append(
            PdfAttachment(
                note_id=str(row["note_pk"]),
                source_path=source,
                original_name="Scan.pdf",
                creation_time=_core_time_to_epoch(row["created"]),
                modification_time=_core_time_to_epoch(row["modified"]),
            )
        )

    return attachments


def _find_pdf_attachments(notes_dir: Path, include_originals: bool = False) -> List[PdfAttachment]:
    tmp_db = _copy_database(notes_dir)
    try:
        conn = sqlite3.connect(f"file:{tmp_db}?mode=ro", uri=True)
        conn.row_factory = sqlite3.Row
        try:
            keys = _get_keys(conn)
            account_paths = _get_account_paths(conn, keys, notes_dir)
            return _find_media_pdfs(conn, keys, notes_dir, account_paths, include_originals) + _find_scan_pdfs(
                conn, keys, notes_dir, account_paths
            )
        finally:
            conn.close()
    finally:
        shutil.rmtree(tmp_db.parent, ignore_errors=True)


def _safe_filename(name: str, is_pdf: bool = True) -> str:
    stem = Path(name).stem or "Attachment"
    suffix = Path(name).suffix
    if not re.fullmatch(r"\.[A-Za-z0-9]{1,16}", suffix):
        suffix = ""
    stem = re.sub(r"[/\\:|<>\"'?*_,.\t ]+", "-", stem)
    stem = re.sub(r"-+", "-", stem).strip("-") or "Attachment"
    if is_pdf:
        suffix = ".pdf"
    return f"{stem}{suffix}"


def _attachment_dir(md_file: Path) -> Path:
    if os.getenv("NOTES_EXPORT_NOTE_FOLDERS", "false").lower() == "true":
        return md_file.parent
    return md_file.parent / "attachments"


def _write_attachment(attachment: PdfAttachment, md_file: Path, note_filename: str, index: int) -> str:
    attachments_dir = _attachment_dir(md_file)
    attachments_dir.mkdir(parents=True, exist_ok=True)

    safe_original = _safe_filename(attachment.original_name, attachment.is_pdf)
    kind = "pdf" if attachment.is_pdf else "original"
    target_name = f"{note_filename}-{kind}-{index:03d}-{safe_original}"
    target = attachments_dir / target_name

    shutil.copy2(attachment.source_path, target)

    if attachment.creation_time or attachment.modification_time:
        os.utime(
            target,
            (
                attachment.modification_time or attachment.creation_time,
                attachment.modification_time or attachment.creation_time,
            ),
        )

    return target_name


def _replace_managed_block(content: str, links: List[str]) -> str:
    block = "\n".join([START_MARKER, "## Attachments", *links, END_MARKER])
    pattern = re.compile(
        rf"\n*{re.escape(START_MARKER)}.*?{re.escape(END_MARKER)}\n*",
        flags=re.DOTALL,
    )

    stripped = pattern.sub("\n", content).rstrip()
    if not links:
        return stripped + ("\n" if stripped else "")

    return f"{stripped}\n\n{block}\n"


def _append_links(md_file: Path, written_files: List[str]):
    content = md_file.read_text(encoding="utf-8")
    if os.getenv("NOTES_EXPORT_NOTE_FOLDERS", "false").lower() == "true":
        links = [f"- [{name}](./{quote(name)})" for name in written_files]
    else:
        links = [f"- [{name}](./attachments/{quote(name)})" for name in written_files]
    updated = _replace_managed_block(content, links)
    if updated != content:
        md_file.write_text(updated, encoding="utf-8")


def read_automation_attachments(tracker, temporary: Path, include_originals: bool):
    """Ask Notes to save files for notes present in this export, without using its database."""
    note_ids = {}
    incomplete = False
    for json_file in tracker.get_all_data_files():
        for note_id, info in tracker.load_notebook_data(json_file).items():
            filename = info.get("filename")
            if not filename or "deletedDate" in info:
                continue
            folder = tracker.subdir_for(json_file, info)
            if not tracker.get_output_path("md", folder, filename, ".md").is_file():
                continue
            full_id = info.get("fullNoteId")
            if full_id:
                note_ids[full_id] = note_id
            else:
                incomplete = True

    attachments = []
    full_ids = list(note_ids)
    script = Path(__file__).with_name("export_notes.scpt")
    for offset in range(0, len(full_ids), 75):
        batch = full_ids[offset:offset + 75]
        target = temporary / str(offset)
        target.mkdir()
        try:
            result = subprocess.run(
                ["osascript", str(script), "--save-attachments", str(target),
                 "false" if include_originals else "true", *batch],
                capture_output=True, text=True, timeout=240,
            )
        except (OSError, subprocess.TimeoutExpired):
            incomplete = True
            continue
        if result.returncode:
            incomplete = True
            continue
        for row in result.stdout.splitlines():
            fields = row.split("\t")
            if len(fields) != 3 or not fields[0].isdigit() or not re.fullmatch(r"[0-9]+-[0-9]+", fields[1]):
                incomplete = True
                continue
            index, saved_name, escaped_name = fields
            position = int(index) - 1
            source = target / saved_name
            if not 0 <= position < len(batch) or not source.is_file():
                incomplete = True
                continue
            name = unescape(escaped_name)
            with source.open("rb") as file:
                is_pdf = file.read(5) == b"%PDF-"
            if include_originals or is_pdf:
                attachments.append(PdfAttachment(note_ids[batch[position]], source, name, is_pdf=is_pdf))
            else:
                incomplete = True
    return attachments, incomplete


def extract_pdf_attachments() -> int:
    tracker = get_tracker()
    notes_dir = _notes_data_dir()
    include_originals = os.getenv("NOTES_EXPORT_EXTRACT_ORIGINAL_ATTACHMENTS") == "true"
    label = "original" if include_originals else "PDF"

    try:
        attachments = _find_pdf_attachments(notes_dir, include_originals)
    except PermissionError as exc:
        if os.getenv("NOTES_EXPORT_ALLOW_MISSING_ORIGINALS") == "true":
            print("macOS blocked the Notes database. Asking Apple Notes to save original attachments instead.")
            with tempfile.TemporaryDirectory(prefix="notes-automation-attachments-") as temporary:
                attachments, incomplete = read_automation_attachments(tracker, Path(temporary), include_originals)
                if incomplete:
                    print("Warning: Apple Notes couldn’t save every original attachment. The notes will still be exported.")
                    events.emit("warning", stage="attachments", reason="notes_storage_denied")
                return write_attachments(tracker, attachments, label)
        print(f"Error: Cannot read Apple Notes data: {exc}")
        print("Grant Full Disk Access to Terminal/Codex, or set NOTES_EXPORT_NOTES_DATA_DIR to a readable copy of group.com.apple.notes.")
        return 1
    except FileNotFoundError as exc:
        print(f"Error: {exc}")
        return 1
    except sqlite3.Error as exc:
        print(f"Error reading Apple Notes database: {exc}")
        return 1

    return write_attachments(tracker, attachments, label)


def write_attachments(tracker, attachments: List[PdfAttachment], label: str) -> int:
    by_note: Dict[str, List[PdfAttachment]] = {}
    for attachment in attachments:
        by_note.setdefault(attachment.note_id, []).append(attachment)

    if not by_note:
        print(f"No {label} attachments found.")
        return 0

    exported_count = 0
    linked_count = 0

    for json_file in tracker.get_all_data_files():
        notebook_data = tracker.load_notebook_data(json_file)

        hashes_changed = False
        for note_id, note_info in notebook_data.items():
            if "deletedDate" in note_info or note_id not in by_note:
                continue

            filename = note_info.get("filename", f"note-{note_id}")
            folder_name = tracker.subdir_for(json_file, note_info)
            md_file = tracker.get_output_path("md", folder_name, filename, ".md")
            if not md_file.exists():
                print(f"Skipping {label} attachment links for {filename}: Markdown file not found")
                continue

            written_files = []
            for index, attachment in enumerate(by_note[note_id], start=1):
                written_files.append(_write_attachment(attachment, md_file, filename, index))
                exported_count += 1

            before = file_sha256(md_file)
            _append_links(md_file, written_files)
            after = file_sha256(md_file)
            for key in ("markdownHash", "localFileHashAtLastSync"):
                if before != after and note_info.get(key) == before:
                    note_info[key] = after
                    hashes_changed = True
            linked_count += 1
            print(f"Linked {len(written_files)} {label} attachment(s): {md_file}")

        if hashes_changed:
            tracker.save_notebook_data(json_file, notebook_data)

    print(f"Exported {exported_count} {label} attachment(s) into {linked_count} Markdown note(s).")
    return 0


if __name__ == "__main__":
    sys.exit(extract_pdf_attachments())
