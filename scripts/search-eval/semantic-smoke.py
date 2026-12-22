#!/usr/bin/env python3
"""Explicit network opt-in. Test the built MacHUD with its own disposable model and index."""
import argparse
import json
import os
from pathlib import Path
import subprocess
import tempfile
import time
import uuid

project = Path(__file__).resolve().parents[2]
binary = project / "build/MacHUD.app/Contents/MacOS/MacHUD"


def exercise(root):
    config = root / "layouts.json"
    config.write_text(json.dumps({"apps": {"standardDirectories": False, "searchPaths": []},
                                  "toolDock": {"enabled": False}}))
    env = {k: v for k, v in os.environ.items() if not k.startswith(("MACHUD_", "SIFT_", "HUD_"))}
    env.update(MACHUD_SOCKET=f"/tmp/semantic-{uuid.uuid4().hex[:12]}.sock", MACHUD_CONFIG=str(config),
               MACHUD_NO_HOTKEYS="1", HUD_NO_ANNOUNCE="1")
    corpus = root / "sample/corpus"
    storage = root / "SemanticSearch"
    subprocess.run(["swiftc", str(Path(__file__).resolve().with_name("evaluate.swift")), "-o", root / "evaluate"],
                   check=True, timeout=90)
    subprocess.run([root / "evaluate", "--export", root / "sample"], check=True,
                   stdout=subprocess.DEVNULL, timeout=90)
    original = {f.name: f.read_bytes() for f in corpus.iterdir()}

    def call(*args):
        result = subprocess.run([binary, "ctl", *args], env=env, capture_output=True, text=True, timeout=9)
        data = json.loads(result.stdout)
        if not data.get("ok"):
            raise RuntimeError(data.get("error", "Command failed"))
        return data

    def manage(op="status", *args):
        return call("search", "index", "op=" + op, *args)

    def wait(seconds):
        deadline = time.monotonic() + seconds
        last = None
        while time.monotonic() < deadline:
            state = manage()
            if state.get("error"):
                raise RuntimeError(state["error"])
            stage = (state["status"], state.get("work"), int(10 * state.get("progress", 0)))
            if stage != last:
                print(stage, flush=True)
                last = stage
            if not state.get("work"):
                return state
            time.sleep(.5)
        raise TimeoutError(f"Timed out waiting for {last}")

    def query(text):
        return call("search", "query", "mode=meaning", "text=" + text, "excerpts=1")

    proc = subprocess.Popen([binary], env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    try:
        for _ in range(60):
            if proc.poll() is not None:
                raise RuntimeError("Test app exited")
            if Path(env["MACHUD_SOCKET"]).exists():
                break
            time.sleep(.25)
        else:
            raise TimeoutError("Missing private socket")
        assert query("payment failed")["semantic"] == "disabled"
        assert not storage.exists()
        manage("enable")
        assert not manage()["installed"]
        manage("download")
        assert wait(600)["installed"]
        assert not (storage / "download").exists() and not (storage / "volume").is_mount()
        manage("add", "path=" + str(corpus))
        manage("refresh")
        manage("pause")
        assert wait(10)["paused"]
        manage("resume")
        assert wait(240)["indexed"] == len(original)
        for _ in range(16):
            answer = query("payment failed")
            if answer["semantic"] != "warming":
                break
            time.sleep(.2)
        assert "item-021.png" in [row["title"] for row in answer["results"]]
        assert all("excerpt" not in row for row in answer["results"])
        assert [row["title"] for row in query("INV-4824")["results"]] == ["item-024.txt"]
        manage("disable")
        assert not wait(10)["running"]
        assert query("payment failed")["semantic"] == "disabled"
        manage("enable")
        assert query("INV-4824")["results"]
        manage("remove", "path=" + str(corpus))
        state = wait(10)
        assert not state["roots"] and not state["removalPending"] and state["installed"]
        assert not (storage / "index").exists()
        manage("uninstall", "confirm=1")
        state = wait(10)
        assert not state["installed"] and not state["enabled"] and not state["removalPending"]
        assert not list(storage.rglob("*.gguf")) and not list(storage.rglob("digup-*/digup"))
        assert {f.name: f.read_bytes() for f in corpus.iterdir()} == original
        print("PASS: download, indexing, description, exact ID, revocation, cleanup and source integrity")
    finally:
        if proc.poll() is None:
            proc.terminate()
            proc.wait(timeout=10)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--download", action="store_true", required=True, help="Fetch the 874 MB model and helper")
    parser.parse_args()
    parent = project / "dev/tasks"
    parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="meaning-", dir=parent) as directory:
        exercise(Path(directory))
