#!/bin/bash
set -euo pipefail

repo="$(cd "$(dirname "$0")/.." && pwd)"
output="${1:-$repo/build}"
mkdir -p "$output"
output="$(cd "$output" && pwd)"
app="$output/Notes Exporter.app"
staging="$(mktemp -d "$output/.notes-app.XXXXXXXX")"
trap 'rm -rf "$staging"' EXIT
bundle="$staging/Notes Exporter.app"
contents="$bundle/Contents"
exporter="$contents/Resources/Exporter"
engine="$repo/Engine"
mkdir -p "$contents/MacOS" "$exporter"

version="$(tr -d '[:space:]' < "$engine/VERSION")"
cp "$repo"/Mac/Info.plist "$contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $version" "$contents/Info.plist"
cp "$engine"/exportnotes.zsh "$engine"/export_notes.scpt "$engine"/requirements.txt "$engine"/VERSION \
   "$engine"/{build_manifest,convert_to_markdown,convert_to_pdf,events,export_layout,export_note_output,extract_images,extract_pdf_attachments,notes_db,notes_export_utils,notes_permission,prune_deleted,tracker_io}.py \
   "$exporter/"
swiftc -parse-as-library -O -target "$(uname -m)-apple-macosx14.0" \
    -module-cache-path "$output/module-cache" \
    "$repo"/Mac/Sources/*.swift -o "$contents/MacOS/NotesExporter"
codesign --force --sign - "$bundle"
codesign --verify "$bundle"
if [[ -e "$app" ]]; then
    if [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist")" != "com.jtenniswood.notes-exporter" ]]; then
        echo "A different app exists at $app" >&2
        exit 1
    fi
    mv "$app" "$staging/Previous.app"
fi
mv "$bundle" "$app"
printf '%s\n' "$app"
