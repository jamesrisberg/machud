#!/usr/bin/env python3
"""Measure Spotlight importer coverage separately from index availability on synthetic files."""
from pathlib import Path
import subprocess
import tempfile
import time

here = Path(__file__).resolve().parent


def command(*args):
    return subprocess.run(args, check=True, timeout=30, capture_output=True, text=True).stdout


def probe(base):
    folder = base / "docs"
    command("swift", here / "documents.swift", folder)
    expected = {"April.pdf": "INV-4815", "May.pdf": "INV-4816", "Scan.pdf": "",
                "Letter.txt": "café", "Letter.md": "café", "Notice.rtf": "café", "Notice.docx": "café"}
    for name, token in expected.items():
        output = base / (name + ".plist")
        command("mdimport", "-t", "-o", output, folder / name)
        text = command("plutil", "-extract", "kMDItemTextContent", "raw", output).strip()
        print(name, "imported" if text else "empty", flush=True)
        if token and token not in text:
            raise RuntimeError(f"{name} importer did not extract the control")
    (base / "outside.txt").write_text("Copperpine receipt INV-4815 paid")

    def find(predicate):
        results = command("mdfind", "-onlyin", folder, predicate).splitlines()
        assert all(Path(path).parent == folder for path in results)
        return sorted(Path(path).name for path in results)

    start = time.monotonic()
    command("mdimport", "-i", folder)
    while not find('kMDItemFSName == "April.pdf"cd'):
        if time.monotonic() - start >= 20:
            print("INCONCLUSIVE: no indexed filename control within 20 s. Importer results only.")
            return
        time.sleep(.5)
    print("Name control available after", round(time.monotonic() - start, 2), "s")
    for term in ["Copperpine", "cafe", "ZXQ-7293", "INV-4815", "receipt INV", "copperp", "INV-4817"]:
        print(term, find(f'kMDItemTextContent == "*{term}*"cd'))


if __name__ == "__main__":
    tasks = here.parents[1] / "dev/tasks"
    tasks.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="import-", dir=tasks) as name:
        probe(Path(name))
