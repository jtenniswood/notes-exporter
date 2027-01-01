# Advanced Guide: Sync, AI Search & More

This guide covers bidirectional sync (edit locally, push back to Apple Notes), AI-powered semantic search with Qdrant, reconciliation, and machine-readable output.

For basic export and search, see the [Basic Guide](./GUIDE-BASIC.md).

## Bidirectional Sync

### Sync with a Markdown destination

In the Mac app, open **Sync**, choose a **Markdown Folder**, then click
**Preview** or **Sync Now**. You can choose Apple Notes folders and opt in to
importing new Markdown files.

Use a dedicated directory for notes you want to edit in both Apple Notes and a
Markdown editor. Install the Python requirements as usual, and install Pandoc
with `brew install pandoc` to send Markdown edits and new files to Apple Notes.
Allow the terminal app to control Notes in macOS **Privacy & Security → Automation**.

```bash
# Preview the first run
./exportnotes.zsh --sync-destination "$HOME/Documents/Notes Markdown" --sync-dry-run

# Run once now and again whenever either side changes
./exportnotes.zsh --sync-destination "$HOME/Documents/Notes Markdown"

# Also create Apple Notes from new Markdown files
./exportnotes.zsh --sync-destination "$HOME/Documents/Notes Markdown" --create-new
```

- Apple Notes folders map to `Account/Folder/Subfolder/`. Each exported
  filename includes a suffix derived from the Apple Notes ID. The first level-one
  heading sets the note title when pushing Markdown edits. Keep a tracked
  file at its original path when editing it.
- Use `--filter-accounts`, `--filter-folders`, or `--filter-folder-ids` to limit the scope. With
  `--create-new`, place new files in the mapped directory for an existing Notes
  folder. Files at the destination root can also be imported when exactly one
  Notes folder matches the filters.
- When both sides change, sync keeps the Markdown file and writes the Apple Notes
  version beside it as `*.notes-conflict-*.md`. Review both copies, then rerun
  with `--conflict local` to push your Markdown version or `--conflict remote` to
  accept the Apple Notes version. Conflict copies can be removed after review.
- Keep the destination's `.notes-sync.json` file. It records note IDs and the
  last synced versions. If creation is interrupted, check Apple Notes before
  clearing that file's corresponding `pending` entry or trying the import again.
- Destination sync runs once per command. Missing notes and files are reported
  and the surviving copy is kept. Locked notes and notes with attachments are skipped. Use **Export** in the
  app to copy notes with attachments.

### Sync back from exports

Edit exported markdown files locally and sync changes back to Apple Notes.

### Getting Started

Sync requires `fullNoteId` in your tracking data. If upgrading from an earlier version, run a full re-export first:

```bash
# Step 1: Full re-export to populate fullNoteId
./exportnotes.zsh --update-all --convert-markdown

# Step 2: Preview what would sync (dry run)
./exportnotes.zsh --sync-only --sync-dry-run

# Step 3: Edit a markdown file, then sync it back
./exportnotes.zsh --sync-only
```

On the first sync run, no notes will appear as "locally changed" — this is expected. The sync engine records a baseline hash at this point. After that, any local edits will be detected.

### How It Works

1. **Export** creates markdown files and tracks metadata (including full note IDs)
2. **Edit** the markdown files locally with any editor
3. **Sync back** converts markdown to HTML, embeds images as base64, and updates Apple Notes

Change detection:
- **Local changes**: SHA-256 hash comparison of the markdown file
- **Remote changes**: Modification date comparison from Apple Notes metadata

Four outcomes:
- **Neither changed** — skip
- **Only local changed** — sync local to Apple Notes
- **Only remote changed** — re-export handles this
- **Both changed** — conflict (creates `.conflict.md` sidecar)

### Sync Commands

```bash
# Sync after export
./exportnotes.zsh --sync

# Sync without exporting first
./exportnotes.zsh --sync-only

# Dry run — see what would sync
./exportnotes.zsh --sync-only --sync-dry-run

# Create new Apple Notes from unmatched local markdown files
./exportnotes.zsh --sync-only --create-new

# Sync specific folders only
./exportnotes.zsh --sync-only --filter-folders Notes

# Override conflict strategy
./exportnotes.zsh --sync-only --conflict local    # local wins
./exportnotes.zsh --sync-only --conflict remote   # remote wins
./exportnotes.zsh --sync-only --conflict abort    # default, creates .conflict.md
```

### Settings File

Create `.notes-exporter-settings.json` for persistent sync configuration:

```json
{
  "editFormat": "markdown",
  "autoRegenerate": {
    "html": true,
    "pdf": false,
    "word": false
  },
  "conflictStrategy": "abort",
  "syncSource": "markdown",
  "createNewNotes": false
}
```

Settings precedence: CLI flags > environment variables > settings file > defaults.

After sync, formats listed in `autoRegenerate` are automatically re-exported.

## AI Search with Qdrant

Semantic search finds notes by meaning, not just keywords. Searching for "cooking ideas" will find notes about recipes, meal planning, and food preparation even if they don't contain those exact words.

### Prerequisites

You need:
1. **Qdrant** — vector database (local Docker or Qdrant Cloud)
2. **Ollama** — for generating embeddings locally (or sentence-transformers)
3. **Exported notes** — at least one export run

```bash
# Check if everything is set up
python3 qdrant_integration.py check
```

### Setup: Local with Docker + Ollama (Recommended)

Everything stays on your machine — no data sent externally.

```bash
# Start Qdrant
docker run -d -p 6333:6333 -v qdrant_storage:/qdrant/storage qdrant/qdrant

# Install and start Ollama
brew install ollama
ollama serve

# Pull the embedding model
ollama pull mxbai-embed-large

# Verify
python3 qdrant_integration.py check
```

### Setup: Qdrant Cloud

For cloud-hosted Qdrant (no Docker needed):

```bash
export NOTES_EXPORT_QDRANT_URL="https://your-cluster.cloud.qdrant.io:6333"
export NOTES_EXPORT_QDRANT_API_KEY="your-api-key"
```

You still need Ollama locally for embeddings.

### Setup: sentence-transformers (No Ollama)

```bash
pip install sentence-transformers
export NOTES_EXPORT_EMBEDDING_PROVIDER="sentence-transformers"
```

### Choosing an Embedding Provider

| | **Ollama + mxbai-embed-large** | **sentence-transformers + all-MiniLM-L6-v2** |
|---|---|---|
| **Dimensions** | 1024 | 384 |
| **Search quality** | Excellent | Good |
| **Setup** | Needs Ollama server | Just `pip install` |
| **Speed** | Fast (native binary) | Slower (Python) |
| **Best for** | Best results, already using Ollama | Simplest setup |

Higher dimensions = better search. `mxbai-embed-large` captures more semantic nuance. If you care about search quality, use Ollama.

**Ollama models** (install with `ollama pull <model>`):
| Model | Dimensions | Notes |
|-------|-----------|-------|
| `mxbai-embed-large` | 1024 | Best quality, recommended |
| `nomic-embed-text` | 768 | Good balance |
| `all-minilm` | 384 | Fastest, smallest |

**sentence-transformers models** (auto-downloaded):
| Model | Dimensions | Notes |
|-------|-----------|-------|
| `all-MiniLM-L6-v2` | 384 | Default, fast |
| `all-mpnet-base-v2` | 768 | Higher quality |

If you change models after indexing, reset and re-index:
```bash
python3 qdrant_integration.py reset
python3 qdrant_integration.py sync --force
```

### Indexing Notes

```bash
# Index all exported notes (incremental — only changed notes)
python3 qdrant_integration.py sync

# Or as part of the export pipeline
./exportnotes.zsh --convert-markdown --update-qdrant

# Preview what would be indexed
python3 qdrant_integration.py dry-run

# Force re-embed everything
python3 qdrant_integration.py sync --force

# Custom chunk size (default: 800 chars, 200 overlap)
python3 qdrant_integration.py sync --chunk-size 600 --chunk-overlap 150
```

### How Indexing Works

Long notes are split into overlapping chunks (default: 800 chars, 200 overlap) so the full content is searchable. Each chunk gets its own vector. The sync is **incremental** — tracked via `lastIndexedToQdrant` in the JSON:

- **New/changed notes**: Re-embedded and upserted
- **Deleted notes**: Automatically removed from Qdrant
- **Unchanged notes**: Skipped (no embedding cost)

### AI Search

```bash
# Semantic search
python3 query_notes.py --ai-search "ideas about cooking"

# Top 5 results
python3 query_notes.py --ai-search -n 5 "project deadlines"

# Only results above 70% similarity
python3 query_notes.py --ai-search --threshold 0.7 "travel plans"

# List file paths only
python3 query_notes.py --ai-search -l "meeting notes"

# Direct search via qdrant_integration
python3 qdrant_integration.py search "your query"
```

### Managing the Index

```bash
python3 qdrant_integration.py check      # Verify prerequisites
python3 qdrant_integration.py status     # Collection info and point count
python3 qdrant_integration.py sync       # Sync changes
python3 qdrant_integration.py dry-run    # Preview sync
python3 qdrant_integration.py reset      # Delete and start fresh
```

## Reconciliation

Compare note counts across Apple Notes, tracking JSON, disk files, and Qdrant.

```bash
# Quick check (instant — JSON + disk only)
python3 reconcile.py --skip-apple --skip-qdrant

# Include Apple Notes count
python3 reconcile.py --skip-qdrant

# Full check including Qdrant
python3 reconcile.py

# Per-notebook breakdown
python3 reconcile.py --notebooks

# List specific exceptions (orphans, missing files, etc.)
python3 reconcile.py --details

# Fast details without live queries
python3 reconcile.py --skip-apple --skip-qdrant --details

# Show fix suggestions
python3 reconcile.py --details --fix
```

What it checks:
- Apple Notes vs tracking JSON (missing exports, undetected deletions)
- Tracking JSON vs disk files (orphan files, missing exports)
- Format coverage (has HTML but missing markdown?)
- Deleted notes still on disk
- Sync readiness (fullNoteId present?)
- Qdrant coverage (all notes indexed?)

## JSON Lines Output

All commands support `--json-log` for machine-readable output.

```bash
# JSON to stdout (human output goes to stderr)
python3 query_notes.py --json-log - "search term"

# JSON to file (human output still prints normally)
python3 query_notes.py --json-log results.jsonl "search term"
python3 reconcile.py --json-log reconcile.jsonl --skip-apple
python3 qdrant_integration.py --json-log status.jsonl status
```

Each JSON line has a `type` field. Use `jq` to process:

```bash
# Count matches
python3 query_notes.py --json-log - "term" | jq 'select(.type=="summary") | .total_matches'

# Get filenames from AI search
python3 query_notes.py --json-log - --ai-search "cooking" | jq -r 'select(.type=="result") | .filename'

# Check Qdrant point count
python3 qdrant_integration.py --json-log - status | jq '.count'
```

## Export Enhancements

### No-Overwrite Mode

Skip files that already exist (useful when you've edited exported files):

```bash
./exportnotes.zsh --no-overwrite --convert-markdown
```

### Date Range Filter

Only export notes modified after a given date:

```bash
./exportnotes.zsh --modified-after 2026-01-15
```

### Images Beside Documents

Place images next to HTML files instead of in `attachments/`:

```bash
./exportnotes.zsh --images-beside-docs
```

### PDF Attachments

Copy original Apple Notes PDF attachments into each Markdown note's `attachments/`
folder and add a managed Markdown links block:

```bash
./exportnotes.zsh --convert-markdown --extract-pdf-attachments
```

If macOS blocks access to `~/Library/Group Containers/group.com.apple.notes`,
grant Full Disk Access to your terminal app, or set `NOTES_EXPORT_NOTES_DATA_DIR`
to a readable copy of that folder.

### Original Attachments

Use `--extract-original-attachments` to export Markdown with inline pictures and
copy original files available on the Mac, including pictures and PDFs. In the
Mac app, choose **Custom Formats → Markdown → Copy Original Attachments**.
**PDF Copies of Notes** creates a PDF from each note.

```bash
./exportnotes.zsh --extract-original-attachments --note-folders
```

### Note Folders

Place each Markdown note in its own folder. Images copied from Apple Notes HTML
and PDFs copied by `--extract-pdf-attachments` are stored beside the `.md` file:

```bash
./exportnotes.zsh --convert-markdown --note-folders --extract-pdf-attachments
```

### Consolidated Note Bundles

Build one rerunnable `notes/` tree that combines the useful files for each note
into a single folder. Each note folder contains available Markdown, processed
HTML, raw HTML, text, copied attachments, and a `metadata.json` with Apple Notes
IDs, folder path, filename, created/modified dates, export timestamps, and file
manifest. Embedded `data:image` HTML images are extracted into the same note
folder and rewritten to local links. A root `index.json` lists every consolidated
note. The destination can be a new directory, an empty directory, or a previous
bundle from the same source export. If a rebuild fails, the previous bundle is
preserved. Consolidation includes PDF and Word files created in the same run
when you enable those conversions.

```bash
./exportnotes.zsh --convert-markdown --note-folders --extract-pdf-attachments --consolidate
```

Use a custom destination:

```bash
./exportnotes.zsh --extract-data false --extract-images false --consolidate --consolidated-dir ~/Downloads/MyNotes
```

Skip plain-text `.txt` exports during Apple Notes extraction:

```bash
./exportnotes.zsh --export-text false --convert-markdown
```

### HTML Wrapping

Wrap exported HTML with proper `<!DOCTYPE>`, `<head>`, `<title>`, `<body>`:

```bash
./exportnotes.zsh --html-wrap
```

### Image Deduplication

Identical images saved once and referenced from multiple notes:

```bash
./exportnotes.zsh --dedup-images
```

### Image Conversion

```bash
# HEIC and TIFF to JPEG at quality 85
./exportnotes.zsh --image-format jpeg --image-format-from heic,tiff --image-quality 85
```

GIFs (animation) and SVGs are never converted. An image that can't be
converted is kept as it was, with a warning.

## Running From Other Programs

Every run writes `manifest.json` into the export root, and with `--json-log`
streams progress as JSON Lines. A scheduler or another app should run:

```bash
./exportnotes.zsh --root-dir ~/NotesForMyApp --folder-hierarchy --convert-markdown \
    --exclude-folders "Recently Deleted" --json-log --non-interactive
echo "exit code $?"   # 0 ok, 2 partial, 3 no permission, 4 already running, 5 failed
```

The manifest gives each note's stable id, folder path, dates, tags, files with
SHA-256 hashes, and what changed, moved or was deleted in this run.
[INTEGRATION.md](./INTEGRATION.md) is the full, versioned description.

`--non-interactive` matters for anything started without a person at the Mac
(launchd, a server): instead of waiting forever at macOS's "wants to control
Notes" prompt, the run exits with code 3. Run one export by hand first and
click Allow.

## Virtual Environment

Use a Python venv instead of system Python:

```bash
# Create and activate venv
./exportnotes.zsh --venv-dir .venv --convert-markdown

# Clean up after
./exportnotes.zsh --venv-dir .venv --remove-venv
```

The `--conda-env` flag still works but maps to `--venv-dir` with a deprecation warning.

## Next Steps

- **[Basic Guide](./GUIDE-BASIC.md)** — Simple backup and search
- **[Technical Reference](./REFERENCE.md)** — All CLI options, environment variables, JSON schemas

### Markdown and Original Attachments Snapshot

```bash
./exportnotes.zsh --root-dir ~/Downloads/NotesSnapshot --markdown-only --folder-hierarchy
```

The destination receives an `md/` folder with Markdown and relative attachment
links. Use `--note-output html` or `--note-output text` to choose one note-body
format and publish it in `html/` or `text/`. Add `--note-folders` to keep each
note and its attachments together. The Mac app calls this mode **All Formats**.
It copies the files attached to your notes and uses the **Note Format** picker
for the note body.
The exporter builds HTML and tracking data in a temporary working folder and
publishes the Markdown tree after a successful run. Each snapshot needs a
destination without an existing `md/` folder.

The snapshot copies original PDFs and other media files that Apple Notes has
downloaded to this Mac, including original pictures when present. It also
extracts pictures embedded by Notes in the rendered HTML, so a note can have
both an inline picture and a link to its original file. Access to the Notes
database is required for original attachments. Pass `--original-attachments false`
to export notes and inline pictures using Apple Notes Automation access.
With `--allow-missing-originals`, the exporter asks Apple Notes to save
original files through Automation if macOS blocks the Notes database. The
export still publishes notes and available files if some attachments cannot
be saved, and reports a warning. The app uses this behavior by default.
