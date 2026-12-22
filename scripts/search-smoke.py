#!/usr/bin/env python3
"""Exercise the built apps on private sockets. No hotkeys, clipboard writes or installed apps."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import time
import uuid

project = Path(__file__).resolve().parents[1]
machud = project / "build/MacHUD.app/Contents/MacOS/MacHUD"
sift = project.parent / "sift/build/Sift.app"


def run(folder):
    token = uuid.uuid4().hex[:10]
    apps = folder / "apps"
    copy = apps / "Sift.app"
    shutil.copytree(sift, copy, symlinks=True)
    manifest = copy / "Contents/Resources/machud.json"
    spec = json.loads(manifest.read_text())
    spec["socket"] = "sift-" + token
    manifest.write_text(json.dumps(spec))
    subprocess.run(["codesign", "--force", "--sign", "-", str(copy)], check=True, timeout=15)
    config = folder / "layouts.json"
    config.write_text(json.dumps({"apps": {"standardDirectories": False, "searchPaths": [str(apps)]},
                                  "toolDock": {"enabled": False}}))
    env = {k: v for k, v in os.environ.items() if not k.startswith(("MACHUD_", "SIFT_", "HUD_"))}
    env.update(MACHUD_SOCKET=f"/tmp/search-{token}.sock", MACHUD_CONFIG=str(config), MACHUD_NO_HOTKEYS="1",
               HUD_NO_ANNOUNCE="1", SIFT_HOME=str(folder / "home"), SIFT_SOCKET=spec["socket"], SIFT_NO_HOTKEYS="1")
    clients = [[copy / "Contents/Helpers/sift"], [machud, "ctl"]]
    processes = []

    def call(index, *args):
        result = subprocess.run([*clients[index], *args], env=env, timeout=8, capture_output=True, text=True)
        if result.returncode:
            raise RuntimeError(f"{args[0]} failed, status {result.returncode}: {result.stderr[:120]}")
        return json.loads(result.stdout)

    def search(*args):
        reply = call(1, "search", *args)
        assert reply.get("ok"), reply.get("error")
        return reply

    try:
        for index, command in enumerate([[copy / "Contents/MacOS/Sift", "--open", folder], [machud]]):
            proc = subprocess.Popen(command, env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            processes.append(proc)
            deadline = time.monotonic() + 12
            while proc.poll() is None and time.monotonic() < deadline:
                try:
                    hello = call(index, "hello")
                    if hello.get("ok"):
                        break
                except (ValueError, RuntimeError):
                    pass
                time.sleep(.2)
            else:
                raise RuntimeError(f"{command[0].name} failed to start on the private socket")
            print(command[0].name, "ready on private socket", flush=True)
        assert not search("sources")["enabled"]
        root = "/Library/Developer/CommandLineTools"
        assert search("roots", "add=" + root)["roots"] == [root]
        reply = search("query", "mode=content", "text=Foundation")
        assert reply["results"], f'No SDK matches, status {reply["content"]}. Check Spotlight indexing.'
        assert all(r["id"].startswith(root + "/") and "excerpt" not in r for r in reply["results"])
        print("Scoped SDK results", len(reply["results"]), reply["content"], flush=True)
        snapshot = folder / "search.png"
        rendered = search("snapshot", "mode=content", "query=Foundation", "path=" + str(snapshot))
        assert snapshot.read_bytes().startswith(b"\x89PNG")
        assert rendered["results"] and all(r["matchedBy"] == ["content"] and "excerpt" not in r
                                            and "location" not in r for r in rendered["results"])
        print("Offscreen snapshot rendered without excerpt metadata", flush=True)
        search("show", "query=in: Foundation")
        deadline = time.monotonic() + 4
        while time.monotonic() < deadline:
            selected = search("state").get("selectedFile")
            if selected:
                break
            time.sleep(.2)
        else:
            raise RuntimeError("Content query produced no visible file")
        assert search("preview", "id=" + selected)["preview"]
        assert not search("preview", "id=" + selected)["preview"]
        print("Preview opened and closed on selected file", flush=True)
        assert processes[0].poll() is None
        search("expand", "id=" + selected)
        assert "MacHUD snapshot" in json.dumps(call(0, "state"))
        print("Sift received scoped snapshot", flush=True)
        disabled = search("roots", "enabled=0")
        assert not disabled["enabled"] and disabled["roots"] == [root]
        assert search("query", "mode=content", "text=Foundation")["content"] == "skipped"
        assert search("roots", "enabled=1")["enabled"]
        assert not search("roots", "remove=" + root)["enabled"]
        assert not search("query", "text=in: Foundation")["results"]
        search("show", "query=rounded bold")
        assert processes[0].poll() is None
        search("expand")
        assert "rounded bold" in json.dumps(call(0, "state"))
        print("Sift received live name query. Scope removal passed.", flush=True)
        assert search("roots", "add=" + root)["enabled"]
        config.write_text("{")
        deadline = time.monotonic() + 4
        while time.monotonic() < deadline and search("sources")["enabled"]:
            time.sleep(.2)
        assert not search("sources")["enabled"], "Failed config reload retained access"
        assert not search("query", "text=in: Foundation")["results"]
        assert config.read_text() == "{", "Invalid external edit overwritten"
        print("Broken settings revoked access and remained untouched", flush=True)
    finally:
        for index in reversed(range(len(processes))):
            proc = processes[index]
            if proc.poll() is None:
                try:
                    call(index, "quit")
                    proc.wait(timeout=5)
                except (RuntimeError, ValueError, subprocess.TimeoutExpired):
                    if proc.poll() is None:
                        proc.terminate()
                        proc.wait(timeout=5)
        print("Isolated apps stopped", flush=True)


if __name__ == "__main__":
    (project / "dev/tasks").mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="search-", dir=project / "dev/tasks") as directory:
        run(Path(directory))
