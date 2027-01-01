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
mkdir -p "$contents/MacOS" "$exporter"

version="$(tr -d '[:space:]' < "$repo/VERSION")"
cp "$repo"/Mac/Info.plist "$contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $version" "$contents/Info.plist"
cp "$repo"/exportnotes.zsh "$repo"/export_notes.scpt "$repo"/sync_notes.scpt \
   "$repo"/notes_destination_bridge.js "$repo"/requirements.txt "$repo"/VERSION "$repo"/*.py "$exporter/"
mkdir "$exporter/notes_service"
cp "$repo"/notes_service/{__init__,mcp_client,mcp_server}.py "$exporter/notes_service/"
swiftc -parse-as-library -O -target "$(uname -m)-apple-macosx14.0" \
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
