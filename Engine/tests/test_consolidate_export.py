import base64
import json
import os
import sys
from pathlib import Path

import pytest

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
from consolidate_export import consolidate_export


@pytest.mark.unit
@pytest.mark.export
def test_consolidates_note_files_and_metadata(tmp_path, monkeypatch):
    export_dir = tmp_path / "export"
    notebook = "iCloud-Personal/Folder"
    filename = "Test-Note-123"

    data_dir = export_dir / "data" / "iCloud-Personal"
    data_dir.mkdir(parents=True)
    (data_dir / "Folder.json").write_text(
        json.dumps(
            {
                "123": {
                    "filename": filename,
                    "created": "created date",
                    "modified": "modified date",
                    "firstExported": "first export",
                    "lastExported": "last export",
                    "exportCount": 2,
                    "fullNoteId": "x-coredata://note/123",
                }
            }
        ),
        encoding="utf-8",
    )

    embedded_png = base64.b64encode(b"embedded png").decode("ascii")
    for folder, suffix, content in [
        ("html", ".html", "processed html"),
        ("raw", ".html", f'<p>raw</p><img src="data:image/png;base64,{embedded_png}"/>'),
        ("text", ".txt", "plain text"),
    ]:
        path = export_dir / folder / notebook / f"{filename}{suffix}"
        path.parent.mkdir(parents=True)
        path.write_text(content, encoding="utf-8")

    note_dir = export_dir / "md" / notebook / filename
    note_dir.mkdir(parents=True)
    (note_dir / f"{filename}.md").write_text("# Markdown", encoding="utf-8")
    (note_dir / f"{filename}-attachment-002.png").write_bytes(b"png")
    (note_dir / f"{filename}-pdf-001-Document.pdf").write_bytes(b"pdf")

    monkeypatch.setenv("NOTES_EXPORT_ROOT_DIR", str(export_dir))
    monkeypatch.setenv("NOTES_EXPORT_USE_SUBDIRS", "true")
    monkeypatch.setenv("NOTES_EXPORT_NOTE_FOLDERS", "true")

    consolidate_export()

    target_dir = export_dir / "notes" / notebook / filename
    assert (target_dir / f"{filename}.md").read_text(encoding="utf-8") == "# Markdown"
    assert (target_dir / f"{filename}.html").read_text(encoding="utf-8") == "processed html"
    raw_html = (target_dir / f"{filename}.raw.html").read_text(encoding="utf-8")
    assert "data:image" not in raw_html
    assert f'./{filename}-attachment-001.png' in raw_html
    assert (target_dir / f"{filename}.txt").read_text(encoding="utf-8") == "plain text"
    assert (target_dir / f"{filename}-attachment-001.png").read_bytes() == b"embedded png"
    assert (target_dir / f"{filename}-attachment-002.png").read_bytes() == b"png"
    assert (target_dir / f"{filename}-pdf-001-Document.pdf").read_bytes() == b"pdf"

    metadata = json.loads((target_dir / "metadata.json").read_text(encoding="utf-8"))
    assert metadata["noteId"] == "123"
    assert metadata["fullNoteId"] == "x-coredata://note/123"
    assert metadata["notebook"] == notebook
    assert metadata["files"]["markdown"] == f"{filename}.md"
    assert sorted(metadata["files"]["attachments"]) == [
        f"{filename}-attachment-001.png",
        f"{filename}-attachment-002.png",
        f"{filename}-pdf-001-Document.pdf",
    ]

    index = json.loads((export_dir / "notes" / "index.json").read_text(encoding="utf-8"))
    assert len(index["notes"]) == 1
    assert index["notes"][0]["path"] == f"{notebook}/{filename}"


@pytest.fixture
def flat_export(tmp_path, monkeypatch):
    root = tmp_path / "export"
    (root / "data").mkdir(parents=True)
    (root / "data" / "Notes.json").write_text(
        json.dumps({"1": {"filename": "Note-1"}, "2": {"filename": "Metadata-only"}}),
        encoding="utf-8",
    )
    for folder in ("md/Notes/attachments", "html/Notes/attachments", "raw/Notes"):
        (root / folder).mkdir(parents=True)
    monkeypatch.setenv("NOTES_EXPORT_ROOT_DIR", str(root))
    monkeypatch.setenv("NOTES_EXPORT_NOTE_FOLDERS", "false")
    monkeypatch.setenv("NOTES_EXPORT_USE_SUBDIRS", "true")
    monkeypatch.delenv("NOTES_EXPORT_CONSOLIDATED_DIR", raising=False)
    return root


def test_flat_bundle_preserves_markdown_attachments_and_both_html_images(flat_export):
    image = "Note-1-attachment-001.png"
    pdf = "Note-1-pdf-001-Document.pdf"
    markdown = f"![Image](./attachments/{image})\n[Document](./attachments/{pdf})"
    (flat_export / "md/Notes/Note-1.md").write_text(markdown, encoding="utf-8")
    (flat_export / "md/Notes/attachments" / image).write_bytes(b"processed")
    (flat_export / "md/Notes/attachments" / pdf).write_bytes(b"pdf")
    (flat_export / "md/Notes/attachments/Other-pdf-001-Document.pdf").write_bytes(b"other")
    (flat_export / "html/Notes/attachments" / image).write_bytes(b"processed")
    (flat_export / "html/Notes/Note-1.html").write_text(
        f'<img src="./attachments/{image}">', encoding="utf-8"
    )
    encoded = base64.b64encode(b"original").decode("ascii")
    (flat_export / "raw/Notes/Note-1.html").write_text(
        f'<img src="data:image/png;base64,{encoded}">', encoding="utf-8"
    )

    consolidate_export()

    target = flat_export / "notes/Notes/Note-1"
    assert (target / "Note-1.md").read_text() == markdown
    assert (target / "attachments" / image).read_bytes() == b"processed"
    assert (target / "attachments" / pdf).read_bytes() == b"pdf"
    assert f'./{image}' in (target / "Note-1.html").read_text()
    assert (target / image).read_bytes() == b"processed"
    original_image = f"Note-1.raw-{image}"
    assert f'./{original_image}' in (target / "Note-1.raw.html").read_text()
    assert (target / original_image).read_bytes() == b"original"
    assert not list(target.rglob("Other*"))
    assert (target.parent / "Metadata-only/metadata.json").is_file()


@pytest.mark.parametrize("destination", ["unrelated", "export", "export/raw", "export/md/subdir", "link"])
def test_rejects_unsafe_destination(flat_export, monkeypatch, destination):
    unrelated = flat_export.parent / "unrelated"
    unrelated.mkdir()
    personal = unrelated / "personal.txt"
    personal.write_text("keep")
    (flat_export.parent / "link").symlink_to(unrelated, target_is_directory=True)
    monkeypatch.setenv("NOTES_EXPORT_CONSOLIDATED_DIR", str(flat_export.parent / destination))

    with pytest.raises(ValueError, match="Consolidation destination"):
        consolidate_export()

    assert personal.read_text() == "keep"
    assert (flat_export / "data/Notes.json").is_file()


def test_rebuild_keeps_previous_bundle_on_error(flat_export):
    consolidate_export()
    index = flat_export / "notes/index.json"
    prior = index.read_bytes()
    (flat_export / "data/Notes.json").write_text("{", encoding="utf-8")

    with pytest.raises(json.JSONDecodeError):
        consolidate_export()

    assert index.read_bytes() == prior
    assert not list(flat_export.glob(".notes-consolidate-*"))


def test_rebuild_replaces_generated_bundle_and_protects_extra_files(flat_export):
    consolidate_export()
    (flat_export / "data/Notes.json").write_text("{}", encoding="utf-8")
    consolidate_export()
    bundle = flat_export / "notes"
    assert json.loads((bundle / "index.json").read_text())["notes"] == []
    assert not (bundle / "Notes").exists()

    extra = bundle / "personal.txt"
    extra.write_text("keep")
    with pytest.raises(ValueError, match="unmanaged file"):
        consolidate_export()
    assert extra.read_text() == "keep"


def test_failed_swap_restores_previous_bundle(flat_export, monkeypatch):
    consolidate_export()
    index = flat_export / "notes/index.json"
    prior = index.read_bytes()
    rename = Path.rename

    def fail_publish(source, target):
        if source.name == "new":
            raise OSError("simulated rename failure")
        return rename(source, target)

    monkeypatch.setattr(Path, "rename", fail_publish)
    with pytest.raises(OSError, match="simulated rename failure"):
        consolidate_export()

    assert index.read_bytes() == prior
    assert not list(flat_export.glob(".notes-consolidate-*"))
