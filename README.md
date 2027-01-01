# Notes Exporter for Mac <!-- omit from toc -->

**Version 1.7.1** (released 27 November 2026). See [Releases](#releases).

Notes Exporter is a native Mac app for saving Apple Notes as Markdown or PDF.
Choose which folders to export, filter by edit date, and save a snapshot
with images and optional original attachments.

## Native Mac App

Build **Notes Exporter.app** on macOS 14 or later using the Xcode Command Line
Tools and Python 3.9 or later. Clone the fork and build the app.

```bash
git clone https://github.com/jtenniswood/notes-exporter.git
cd notes-exporter
./Mac/build-app.sh
open "build/Notes Exporter.app"
```

Choose a destination under **Save to** and select which folders to export under
**Notes**. Turn on **Modified after** to include only notes edited after
midnight at the start of the selected date.
Choose **Markdown** to save notes as `.md` files with links to separate image
files, or **PDF** to embed the images in each document. PDF export uses Google
Chrome. When exporting Markdown, turn on **Attachments** to
also save original files such as attached PDFs. Exports mirror the Apple Notes
folder structure and put each Markdown note in its own folder. Click **Export
Notes** to start and **Show in Finder** to view the result. The app installs
its Python dependencies into its own virtual environment on the first export.
macOS may ask for permission to read Apple Notes. If macOS blocks the Notes
database, the app asks Notes to save original attachments through Automation.

Markdown is the default. Both formats create a snapshot in an `md/` or
`pdf/` folder in the destination.

## Credits

Notes Exporter builds on the original export engine from
[storizzi/notes-exporter](https://github.com/storizzi/notes-exporter).
Thanks to [@sulkaharo](https://github.com/sulkaharo) for performance optimizations
and feature improvements. The project is released under the [MIT license](./LICENSE.txt).

## Repo layout

- `Mac/` contains the native app, its build script, and the Swift smoke test.
- `Engine/` contains the export engine, Python dependencies, and engine tests.
- `docs/engine/` contains the [engine documentation](./docs/engine/README.md).

## Tests

Run the engine tests from the repo root.

```bash
python3 -m venv .venv
.venv/bin/python -m pip install -r Engine/requirements.txt -r Engine/tests/requirements.txt
.venv/bin/python -m pytest
```

## Releases

See [1.7.1](./docs/engine/RELEASES.md#27-november-2026---release-171---what-became-of-a-held-change) and earlier versions in the [release history](./docs/engine/RELEASES.md).
