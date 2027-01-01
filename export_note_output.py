"""Publish a snapshot's note bodies as HTML or text while keeping its assets."""

import argparse
from pathlib import Path
from urllib.parse import quote

from bs4 import BeautifulSoup

from export_layout import original_attachment_prefixes
from notes_export_utils import decode_note_bytes, get_tracker, run_for_notes


def attachment_links(md_file: Path, note_folders: bool) -> list[tuple[str, str]]:
    directory = md_file.parent if note_folders else md_file.parent / "attachments"
    if not directory.is_dir():
        return []
    stem = md_file.stem
    prefixes = (f"{stem}-attachment-", *original_attachment_prefixes(stem))
    return [(file.name, "./" + quote(file.relative_to(md_file.parent).as_posix()))
            for file in sorted(directory.iterdir())
            if file.is_file() and file.name.startswith(prefixes)]


def render_html(source: Path, links: list[tuple[str, str]], note_folders: bool, filename: str) -> str:
    soup = BeautifulSoup(decode_note_bytes(source.read_bytes()), "html.parser")
    if note_folders:
        for tag in soup.find_all(["img", "a"]):
            attribute = "src" if tag.name == "img" else "href"
            value = tag.get(attribute)
            if value and value.startswith(("./attachments/", "attachments/")):
                tag[attribute] = "./" + value.split("attachments/", 1)[1]

    original_prefixes = original_attachment_prefixes(filename)
    originals = [(name, link) for name, link in links if name.startswith(original_prefixes)]
    if originals:
        body = soup.body if soup.body is not None else soup
        heading = soup.new_tag("h2")
        heading.string = "Attachments"
        body.append(heading)
        items = soup.new_tag("ul")
        for name, href in originals:
            item = soup.new_tag("li")
            link = soup.new_tag("a", href=href)
            link.string = name
            item.append(link)
            items.append(item)
        body.append(items)
    return str(soup)


def convert_snapshot(format_name: str) -> int:
    tracker = get_tracker()
    note_folders = tracker._uses_note_folders()
    notes = []
    for json_file in tracker.get_all_data_files():
        for note_id, record in tracker.load_notebook_data(json_file).items():
            filename = record.get("filename")
            if not filename or "deletedDate" in record:
                continue
            folder = tracker.subdir_for(json_file, record)
            md_file = tracker.get_output_path("md", folder, filename, ".md")
            if md_file.is_file():
                notes.append({"filename": filename, "note_id": note_id, "folder": folder, "md": md_file})

    def convert(note):
        filename = note["filename"]
        md_file = note["md"]
        links = attachment_links(md_file, note_folders)
        if format_name == "html":
            source = tracker._get_file_path("html", note["folder"], filename, ".html")
            if not source.is_file():
                source = tracker._get_file_path("raw", note["folder"], filename, ".html")
            output = md_file.with_suffix(".html")
            content = render_html(source, links, note_folders, filename)
        else:
            source = tracker._get_file_path("text", note["folder"], filename, ".txt")
            output = md_file.with_suffix(".txt")
            content = decode_note_bytes(source.read_bytes())
            if links:
                files = "\n".join(f"- {name}: {link}" for name, link in links)
                content = f"{content.rstrip()}\n\nAttachments\n{files}\n"
        output.write_text(content, encoding="utf-8")
        md_file.unlink()
        return True

    return run_for_notes("note-output", notes, convert)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("format", choices=("html", "text"))
    raise SystemExit(convert_snapshot(parser.parse_args().format))
