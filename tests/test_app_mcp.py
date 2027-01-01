import fcntl
import io
import json

from app_mcp import AppMcp
from notes_service.mcp_server import serve


def rpc(server, method, params=None):
    request = {"jsonrpc": "2.0", "id": 1, "method": method, "params": params}
    output = io.BytesIO()
    serve(server, io.BytesIO(json.dumps(request).encode()), output)
    return json.loads(output.getvalue())["result"]


def export(server, **arguments):
    return rpc(server, "tools/call", {"name": "export_notes", "arguments": arguments})


def test_mac_app_mcp_uses_saved_settings(tmp_path, monkeypatch):
    script = tmp_path / "exportnotes.zsh"
    script.write_text(
        """[[ -z "$NOTES_EXPORT_SYNC" && -z "$NOTES_EXPORT_CLEAN" ]] || exit 5
[[ "$NOTES_EXPORT_FILTER_FOLDERS" == 'Work Notes' ]] || exit 5
[[ "$4" == */'AI Exports' && "$*" == *'--note-limit 3 --update-all --convert-markdown true' ]] || exit 5
echo 'Private title' >&2
echo '{"type":"stage","stage":"export","status":"finished","processed":1}'
"""
    )
    server = AppMcp(support=tmp_path, script=script)
    assert rpc(server, "tools/list")["tools"] == []
    assert export(server)["isError"]
    profile = {
        "destination": str(tmp_path),
        "options": ["--json-log", "--note-limit", "3"],
        "noteLimit": 3,
    }
    server.profile.write_text(json.dumps(profile))
    assert [tool["name"] for tool in rpc(server, "tools/list")["tools"]] == ["export_notes"]
    assert export(server, note_limit=0)["isError"]
    assert export(server, folders=["One,Two"])["isError"]
    monkeypatch.setenv("NOTES_EXPORT_SYNC", "true")
    monkeypatch.setenv("NOTES_EXPORT_CLEAN", "true")
    with (tmp_path / "export.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        assert "already running" in export(server)["content"][0]["text"]
    result = export(server, note_limit=10, folders=["Work Notes"], formats=["markdown"], update_all=True)
    assert result["structuredContent"] == {
        "notes_exported": 1,
        "output_directory": str(tmp_path / "AI Exports"),
    }
    assert "Private title" not in result["content"][0]["text"]
    server.profile.unlink()
    assert export(server)["isError"]


def test_mac_app_mcp_returns_snapshot_folder_and_reports_permission_errors(tmp_path):
    script = tmp_path / "exportnotes.zsh"
    script.write_text(
        """mkdir "$4/md"
echo '{"type":"stage","stage":"export","status":"finished","processed":2}'
"""
    )
    server = AppMcp(support=tmp_path, script=script)
    server.profile.write_text(json.dumps({
        "destination": str(tmp_path),
        "options": ["--json-log", "--markdown-only", "--note-output", "md"],
        "snapshotFormat": "md",
    }))
    assert export(server, formats=["pdf"])["isError"]
    first = export(server)["structuredContent"]
    second = export(server)["structuredContent"]
    assert first["notes_exported"] == second["notes_exported"] == 2
    assert first["output_directory"] != second["output_directory"]
    assert len(list((tmp_path / "AI Exports").glob("Export-*/md"))) == 2
    script.write_text("exit 3\n")
    denied = export(server)
    assert denied["isError"]
    assert "Automation" in denied["content"][0]["text"]
