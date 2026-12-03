#!/usr/bin/python3
"""Prepare the notarized MacHUD archive and its signed Sparkle feed from a release commit."""
import hashlib
import json
import os
from pathlib import Path
import plistlib
import subprocess
import tempfile
from xml.etree import ElementTree

ROOT = Path(__file__).resolve().parents[1]
RELEASES = "https://github.com/jamesrisberg/machud/releases"
ACCOUNT = "com.jrisberg.machud"


def output(*args, cwd=ROOT):
    return subprocess.check_output(args, cwd=cwd, text=True).strip()


def verify_app(app):
    subprocess.run(["codesign", "--verify", "--deep", "--strict", app], check=True)
    subprocess.run(["xcrun", "stapler", "validate", "-q", app], check=True)
    subprocess.run(["spctl", "-a", "-t", "execute", app], check=True)


def archive(app, dest):
    subprocess.run(["ditto", "-c", "-k", "--keepParent", "--norsrc", "--noextattr",
                    "--noqtn", "--noacl", app, dest], check=True)


def main():
    os.chdir(ROOT)
    version = (ROOT / "VERSION").read_text().strip()
    if output("git", "status", "--porcelain"):
        raise SystemExit("Prepare the release from a clean MacHUD checkout.")
    for name, revision in json.loads((ROOT / "scripts/release-dependencies.json").read_text()).items():
        repo = ROOT.parent / name
        if output("git", "rev-parse", "HEAD", cwd=repo) != revision or output("git", "status", "--porcelain", cwd=repo):
            raise SystemExit(f"Release requires a clean ../{name} at {revision}")
    creds = {}
    config = Path(os.environ.get("HUD_ENV_FILE", Path.home() / ".config/machud/release.env"))
    if config.is_file():
        for line in config.read_text().splitlines():
            k, _, val = line.removeprefix("export ").partition("=")
            creds[k] = val.strip().strip("'\"")
    creds.update(os.environ)
    team = creds["APPLE_TEAM_ID"]
    candidates = [line.split('"')[1] for line in output("security", "find-identity", "-v", "-p", "codesigning").splitlines()
                  if '"Developer ID Application:' in line and f"({team})" in line]
    if len(candidates) != 1:
        raise SystemExit("Expected one Developer ID Application identity for the configured team.")
    subprocess.run(["./build.sh", "release"], check=True,
                   env=dict(os.environ, HUD_NO_ANNOUNCE="1", HUD_SIGN_IDENTITY=candidates[0]))
    app = ROOT / "build/MacHUD.app"
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    build = output("git", "rev-list", "--count", "HEAD")
    if (info["CFBundleShortVersionString"], info["CFBundleVersion"]) != (version, build):
        raise SystemExit("Packaged version or build differs from the release commit.")
    # A valid code signature alone cannot detect a missing runtime dependency.
    for executable in ("MacOS/MacHUD", "Helpers/MacHUDVoice", "Helpers/machud-mcp",
                       "Frameworks/Sparkle.framework/Sparkle"):
        if not os.access(app / "Contents" / executable, os.X_OK):
            raise SystemExit(f"Release bundle is missing {executable}")
    subprocess.run(["codesign", "--verify", "--deep", "--strict", app], check=True)
    tools = ROOT / ".build/artifacts/sparkle/Sparkle/bin"
    if output(tools / "generate_keys", "--account", ACCOUNT, "-p") != info["SUPublicEDKey"]:
        raise SystemExit("Sparkle signing key differs from the packaged public key.")
    section = (ROOT / "CHANGELOG.md").read_text().split(f"## [{version}] - ", 1)[1]
    notes = section.split("\n", 1)[1].split("\n## [", 1)[0].strip()
    dest = ROOT / "build/release" / version
    dest.parent.mkdir(parents=True, exist_ok=True)
    if dest.exists():
        raise SystemExit(f"Release already prepared at {dest}")
    # Build both deliverables together so a failed retry cannot pair a new zip with an old signature.
    with tempfile.TemporaryDirectory(dir=dest.parent) as tmp:
        stage = Path(tmp)
        zipfile = stage / f"MacHUD-{version}.zip"
        archive(app, zipfile)
        submitted = subprocess.run(["xcrun", "notarytool", "submit", zipfile, "--wait",
                                    "--output-format", "json", "--apple-id", creds["APPLE_ID"],
                                    "--team-id", team, "--password", creds["APPLE_APP_SPECIFIC_PASSWORD"]],
                                   capture_output=True, text=True)
        # Do not print the command or credentials on errors.
        if submitted.returncode:
            raise SystemExit(f"Notarization failed: {submitted.stderr.strip()}")
        result = json.loads(submitted.stdout)
        print(f"Notarization {result['status']} ({result['id']})", flush=True)
        if result["status"] != "Accepted":
            raise SystemExit("Notarization requires review.")
        subprocess.run(["xcrun", "stapler", "staple", "-q", app], check=True)
        zipfile.unlink()
        archive(app, zipfile)
        unpack = stage / "verify"
        subprocess.run(["unzip", "-q", zipfile, "-d", unpack], check=True)
        verify_app(unpack / app.name)
        zipfile.with_suffix(".md").write_text(notes + "\n")
        feed = stage / "appcast.xml"
        subprocess.run([tools / "generate_appcast", "--account", ACCOUNT, "--maximum-deltas", "0",
                        "--download-url-prefix", f"{RELEASES}/download/v{version}/", "--embed-release-notes",
                        "--full-release-notes-url", f"{RELEASES}/tag/v{version}", "-o", feed, stage], check=True)
        item = ElementTree.parse(feed).find("./channel/item")
        ns = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"
        enclosure = item.find("enclosure")
        if (item.findtext(ns + "version"), item.findtext(ns + "shortVersionString"), enclosure.get("url"),
            int(enclosure.get("length"))) != (build, version, f"{RELEASES}/download/v{version}/{zipfile.name}", zipfile.stat().st_size):
            raise SystemExit("Generated appcast does not match the packaged release.")
        subprocess.run([tools / "sign_update", "--account", ACCOUNT, "--verify", zipfile,
                        enclosure.attrib[ns + "edSignature"]], check=True)
        subprocess.run([tools / "sign_update", "--account", ACCOUNT, "--verify", feed], check=True)
        print(f"{zipfile.name}  sha256 {hashlib.sha256(zipfile.read_bytes()).hexdigest()}")
        ready = stage / "ready"
        ready.mkdir()
        zipfile.rename(ready / zipfile.name)
        feed.rename(ready / feed.name)
        ready.rename(dest)
    print(f"Prepared {dest}")


if __name__ == "__main__":
    main()
