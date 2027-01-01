from argparse import Namespace
import json
from subprocess import CompletedProcess

import pytest

import sync_destination as sync


@pytest.fixture
def store(tmp_path, monkeypatch):
    note = {"id": "one", "revision": ["Original", "date1"], "locked": False}
    folder = {
        "id": "folder1", "account": "On My Mac", "path": ["Work Notes", "Projects"],
        "notes": [note],
    }
    bodies = {"one": "<div><b>Original</b></div><div>First draft</div>"}
    writes = []

    def command(operation, **fields):
        if operation == "inventory":
            return {"folders": [folder]}
        if operation == "read":
            assert fields["revision"] == note["revision"]
            return {"body": bodies[fields["id"]], "attachments": 0}
        writes.append((operation, fields))
        revision = [fields["title"], f"write-{len(writes)}"]
        if operation == "create":
            folder["notes"].append({"id": "new", "revision": revision, "locked": False})
            return {"revision": revision, "id": "new"}
        assert fields["revision"] == note["revision"]
        note["revision"] = revision
        bodies["one"] = fields["body"]
        return {"revision": revision}

    def fake_pandoc(args, *, input, **kwargs):
        assert args[0] == "pandoc"
        header, body = input.strip().split("\n\n", 1)
        return CompletedProcess(args, 0, f"<h1>{header[2:]}</h1><p>{body}</p>", "")

    monkeypatch.setattr(sync, "notes_command", command)
    monkeypatch.setattr(sync.subprocess, "run", fake_pandoc)
    root = tmp_path / "Markdown Store"

    def run(**options):
        settings = dict(dry_run=False, conflict="abort", create_new=False,
                        filter_accounts=None, filter_folders=None, filter_folder_ids=None)
        engine = sync.DestinationSync(root, Namespace(**(settings | options)))
        failed = engine.run()
        return failed, engine.stats

    return root, run, note, folder, bodies, writes


@pytest.mark.sync
def test_sync_both_directions_without_echo(store):
    root, run, note, _, bodies, writes = store

    assert run(dry_run=True)[1]["pulled"] == 1
    assert not root.exists()
    assert run()[1]["pulled"] == 1
    file = next(root.rglob("*.md"))
    assert file.read_text() == "# Original\n\nFirst draft\n"

    file.write_text("# Local title\n\nLocal edit\n")
    assert run()[1]["pushed"] == 1
    assert writes[0][1]["title"] == "Local title"
    assert run()[1]["unchanged"] == 1
    assert file.read_text() == "# Local title\n\nLocal edit\n"

    note["revision"] = ["Remote title", "date2"]
    bodies["one"] = "<h1>Remote title</h1><p>New from Notes</p>"
    assert run()[1]["pulled"] == 1
    assert file.read_text() == "# Remote title\n\nNew from Notes\n"
    assert run()[1]["unchanged"] == 1
    assert len(writes) == 1


@pytest.mark.sync
@pytest.mark.parametrize("winner", ["local", "remote"])
def test_conflict_preserves_both_versions_and_uses_explicit_winner(store, winner):
    root, run, note, _, bodies, writes = store
    run()
    file = next(root.rglob("*.md"))
    file.write_text("# Local\n\nMy edit\n")
    note["revision"] = ["Remote", "date2"]
    bodies["one"] = "<h1>Remote</h1><p>Their edit</p>"

    assert run(dry_run=True)[1]["conflicts"] == 1
    assert list(root.rglob("*.md")) == [file]
    assert run()[0]
    assert file.read_text() == "# Local\n\nMy edit\n"
    assert next(root.rglob("*.notes-conflict-*.md")).read_text() == "# Remote\n\nTheir edit\n"
    assert run(create_new=True)[1]["created"] == 0
    assert not writes
    assert not run(conflict=winner)[0]
    assert len(writes) == (1 if winner == "local" else 0)
    assert file.read_text().startswith("# " + ("Local" if winner == "local" else "Remote"))
    assert run()[1]["unchanged"] == 1


@pytest.mark.sync
def test_create_new_once_and_respect_filters(store):
    root, run, _, folder, _, writes = store
    run()
    file = root / "New.md"
    file.write_text("# New\n\nCreated locally\n")
    with pytest.raises(RuntimeError, match="No Apple Notes folders"):
        run(create_new=True, filter_accounts={"iCloud"})
    assert run(create_new=True, filter_folder_ids={"folder1"})[1]["created"] == 1
    assert writes[0][1]["folder"] == folder["id"]
    assert run(create_new=True)[1]["unchanged"] == 2
    state = json.loads((root / sync.STATE_FILE).read_text())
    assert state["notes"]["new"]["path"] == file.name
    assert state["pending"] == {}


@pytest.mark.sync
def test_missing_sides_do_not_delete_or_recreate(store):
    root, run, _, folder, _, writes = store
    run()
    file = next(root.rglob("*.md"))
    file.unlink()
    assert run(create_new=True)[1]["skipped"] == 1
    assert not file.exists()
    file.write_text("Keep this copy")
    folder["notes"].clear()
    assert run(create_new=True)[1]["skipped"] == 1
    assert not writes
    assert file.read_text() == "Keep this copy"


@pytest.mark.sync
def test_interrupted_create_is_not_retried(store, monkeypatch):
    root, run, _, _, _, writes = store
    run()
    file = root / "Incoming.md"
    file.write_text("# Incoming\n\nContent\n")
    original_command = sync.notes_command

    def fail_create(operation, **fields):
        if operation == "create":
            writes.append(operation)
            raise RuntimeError("Lost the response")
        return original_command(operation, **fields)

    monkeypatch.setattr(sync, "notes_command", fail_create)
    assert run(create_new=True)[1]["errors"] == 1
    assert run(create_new=True)[1]["errors"] == 1
    assert writes == ["create"]


@pytest.mark.sync
def test_rejects_destinations_that_traverse_symlinks(store, tmp_path):
    root, run, _, _, _, _ = store
    root.mkdir()
    outside = tmp_path / "outside"
    outside.mkdir()
    (root / "On My Mac").symlink_to(outside, target_is_directory=True)
    assert run()[1]["errors"] == 1
    assert not list(outside.iterdir())


@pytest.mark.sync
def test_cli_preview_streams_events_without_creating_destination(tmp_path):
    import os
    import subprocess
    import sys
    from pathlib import Path

    if sys.platform != "darwin":
        pytest.skip("Apple Notes sync runs on macOS")
    root = Path(sync.__file__).parent
    bin_dir = tmp_path / "bin"
    bin_dir.mkdir()
    bridge = bin_dir / "osascript"
    bridge.write_text(
        '#!/bin/sh\n'
        'printf \'%s\\n\' \'{"folders":[{"id":"folder1","account":"On My Mac","path":["Notes"],"notes":[]}]}\'\n'
    )
    bridge.chmod(0o755)
    destination = tmp_path / "Unused markdown store"
    result = subprocess.run(
        ["/bin/zsh", str(root / "exportnotes.zsh"), "--python", sys.executable,
         "--sync-destination", str(destination), "--filter-folder-ids", "folder1",
         "--sync-dry-run", "--json-log"],
        env={**os.environ, "PATH": f"{bin_dir}:{os.environ['PATH']}",
             "NOTES_EXPORT_SKIP_PERMISSION_CHECK": "true"},
        capture_output=True, text=True,
    )
    assert result.returncode == 0, result.stderr
    events = [json.loads(line) for line in result.stdout.splitlines()]
    assert events[0]["stage"] == "sync"
    assert events[-1]["command"] == "sync_destination"
    assert not destination.exists()
