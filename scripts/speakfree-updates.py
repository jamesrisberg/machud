#!/usr/bin/python3
"""Check upstream SpeakFree releases for changes to review for MacHUD."""

import argparse
import fcntl
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys
from datetime import datetime
from tempfile import NamedTemporaryFile
from xml.etree import ElementTree


FEED = "https://definitelyreal.com/speakfree/appcast.xml"
SPARKLE = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"
# Reviewed for the fork. This release only moved the standalone app's update feed.
REVIEWED = "1.7.3"
LABEL = "com.jrisberg.machud.speakfree-updates"
SUPPORT = Path.home() / "Library/Application Support/MacHUD/SpeakFreeUpdates"
PLIST = Path.home() / "Library/LaunchAgents" / (LABEL + ".plist")


def version_key(version):
    if not re.fullmatch(r"[0-9]+(?:\.[0-9]+)*", version):
        raise ValueError(f"unexpected stable release version {version!r}")
    parts = [int(number) for number in version.split(".")]
    while parts and parts[-1] == 0:
        parts.pop()
    return tuple(parts)


def latest_release(xml):
    releases = []
    for item in ElementTree.fromstring(xml).findall("./channel/item"):
        if item.findtext(SPARKLE + "channel"):
            continue
        version = item.findtext(SPARKLE + "shortVersionString")
        if not version:
            raise ValueError("SpeakFree's stable feed entry has no release version")
        releases.append((version.strip(), item.findtext(SPARKLE + "releaseNotesLink")))
    if not releases:
        raise ValueError("SpeakFree's feed contains no stable release")
    version, notes = max(releases, key=lambda release: version_key(release[0]))
    return version, notes or f"https://github.com/definitelyreal/speakfree/releases/tag/v{version}"


def atomic_write(path, data):
    with NamedTemporaryFile(dir=path.parent, delete=False) as temp:
        try:
            temp.write(data)
            temp.flush()
            os.replace(temp.name, path)
        finally:
            Path(temp.name).unlink(missing_ok=True)


def notify_once(version):
    # Manual invocations can overlap the scheduled run.
    SUPPORT.mkdir(parents=True, exist_ok=True)
    with (SUPPORT / "notify.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        marker = SUPPORT / "last-notified"
        if marker.exists() and version_key(marker.read_text().strip()) >= version_key(version):
            return
        subprocess.run([
            "/usr/bin/osascript", "-e", "on run argv",
            "-e", 'display notification (item 1 of argv) with title "MacHUD dictation"',
            "-e", "end run", f"SpeakFree {version} is available to review for MacHUD."
        ], check=True)
        atomic_write(marker, version.encode())


def check(scheduled):
    feed = subprocess.check_output([
        "/usr/bin/curl", "--fail", "--silent", "--show-error", "--location",
        "--proto", "=https", "--retry", "2", "--max-time", "20", FEED
    ])
    version, notes = latest_release(feed)
    pending = version_key(version) > version_key(REVIEWED)
    status = "Available for review" if pending else "Already reviewed"
    print(f"{datetime.now().astimezone().isoformat(timespec='seconds')}  "
          f"{status}. Latest SpeakFree {version}. Reviewed through {REVIEWED}. {notes}", flush=True)
    if scheduled and pending:
        notify_once(version)


def configure_agent(install):
    domain = f"gui/{os.getuid()}"
    target = f"{domain}/{LABEL}"
    launchctl = "/bin/launchctl"
    loaded = subprocess.run([launchctl, "print", target], stdout=subprocess.DEVNULL,
                            stderr=subprocess.DEVNULL).returncode == 0
    if loaded:
        subprocess.run([launchctl, "bootout", target], check=True)
    if not install:
        PLIST.unlink(missing_ok=True)
        print("Automatic SpeakFree checks disabled.")
        return

    SUPPORT.mkdir(parents=True, exist_ok=True)
    PLIST.parent.mkdir(parents=True, exist_ok=True)
    checker = SUPPORT / "speakfree-updates.py"
    atomic_write(checker, Path(__file__).read_bytes())
    atomic_write(PLIST, plistlib.dumps({
        "Label": LABEL,
        "ProgramArguments": ["/usr/bin/python3", str(checker), "scheduled"],
        "RunAtLoad": True,
        "StartCalendarInterval": {"Hour": 10, "Minute": 0},
        "StandardOutPath": str(SUPPORT / "checks.log"),
        "StandardErrorPath": str(SUPPORT / "errors.log"),
    }))
    subprocess.run([launchctl, "bootstrap", domain, str(PLIST)], check=True)
    print("Automatic SpeakFree checks enabled at login and daily at 10:00 local time.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", nargs="?", default="check",
                        choices=["check", "install", "uninstall", "scheduled"])
    action = parser.parse_args().action
    if action in ("install", "uninstall"):
        configure_agent(action == "install")
    else:
        check(scheduled=action == "scheduled")


if __name__ == "__main__":
    try:
        main()
    except (ValueError, OSError, ElementTree.ParseError, subprocess.CalledProcessError) as error:
        sys.exit(f"SpeakFree release check failed: {error}")
