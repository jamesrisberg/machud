# Project configuration

The execution configuration agents rely on. Every command here has been run on the
development Mac; an item marked n/a does not apply to this project.

## Intent and map

- Product: MacHUD, a macOS menu bar app that places windows by loadouts and hosts the
  MacHUD family of HUD apps (tool dock, parking, menu consolidation, app catalog). The
  user is a single power user who scripts it through the `machud` CLI and agents.
- Non-negotiables: every feature is scriptable over the control socket; capture and
  apply are loud (toasts, errors), never silent; sibling apps stay separate, forkable
  apps on the HUDKit contract.
- Source: `Sources/MacHUDCore` (the app's logic, testable), `Sources/MacHUD` (thin app entry
  and resources), `Sources/VoiceHostCore` (the voice host's logic) + `Sources/MacHUDVoice` (its
  executable), `Sources/MacHUDMCPCore` + `Sources/MacHUDMCP` (the `machud-mcp` MCP tool
  server helper), `Tests/MacHUDTests`, `Tests/VoiceHostCoreTests`, `Tests/MacHUDMCPTests`,
  `scripts/` (`machud` CLI, `hud-workspace.sh`, `integration-smoke.sh`), `site/` (catalog and
  GitHub Pages).
- Family repos: `workspace.json` lists the public ones; a gitignored `workspace.local.json`
  beside it (same format) adds checkouts that are not public. `scripts/hud-workspace.sh` runs
  over both, the local ones last.
- Current-system docs: `docs/API.md` (socket verbs), `docs/MCP.md` (the MCP tool server),
  `docs/INTEGRATION.md` (sibling apps),
  `docs/PLACEMENT.md` (placement plans), `README.md`. The family contract lives in
  `../hudkit/docs/` (`CONVENTIONS.md`, `CONTRACT.md`, `AGENT-GUIDE.md`, `CLI.md`).
- Shared UI primitives: HUDKit (`HUDPanelWindow`, `HUDGlassView`, `HUDPanelHost`,
  `HUDSocketServer`, `HUDDockStripView`).
- Canonical schema, generated output, database, authorization: n/a.
- Release note: `CHANGELOG.md`, written for users of the app.

## Execution configuration

| Item | Verified value |
|---|---|
| Local integration branch | `main` in each repo; the SpeakFree fork uses `integration/machud`, checked out in `../speakfree` (its `main` tracks upstream) |
| Worktree parent directory and branch prefix | `../worktrees/<repo>-<lane>`, branch `wave/<wave>/<lane>`. A `../worktrees/hudkit` symlink makes `../hudkit` path dependencies resolve from a worktree |
| Dependency/worktree preparation command | None beyond `git worktree add`; SwiftPM resolves on first build |
| Local services start and health check | n/a for most lanes. MacHUD test instance: `MACHUD_SOCKET=<tmp>.sock MACHUD_CONFIG=<tmp dir>/layouts.json MACHUD_NO_HOTKEYS=1 build/MacHUD.app/Contents/MacOS/MacHUD`, health `MACHUD_SOCKET=<tmp>.sock scripts/machud hello`. Its voice host runs with no microphone, brain, orb or real Keychain item (`MACHUD_VOICE_LIVE=1` opts back in; see README's isolation table) on `<tmp>-voice.sock`, checked with `MACHUD_SOCKET=<tmp>.sock scripts/machud voice status`. It applies no startup loadout, re-applies nothing on display changes and launches no `autoLaunch` app unless `MACHUD_APPLY_STARTUP=1`. Its search bar queries no live running apps' `search` verb (unless `MACHUD_APP_SEARCH=1` or `apps.standardDirectories` is `false`) and reads no Alfred history unless `MACHUD_ALFRED_DB` names one. Add `HUD_NO_ANNOUNCE=1` to `./build.sh` so the build does not announce itself to the live MacHUD |
| Backend identity check | n/a (no backend). The live instance is `/Applications/MacHUD.app` on `/tmp/machud-<uid>.sock` (check with `ps`), and the family apps run from `/Applications` too; tests never target them |
| Local test fixture setup and reset authority | Temp dirs per test instance; no shared fixtures |
| Shared resource coordinator | Orchestrator (live MacHUD, microphone, fn event tap, privacy grants) |
| Generation and freshness commands | n/a |
| Verification before publishing | Run the relevant test suites and release checks locally before pushing; GitHub Actions deploys the site only |
| Fast integration check after each merge | `swift build` then `swift test` in the merged repo |
| Focused test command and filter syntax | `swift test --filter <TestClass>[/<testMethod>]` |
| Full integration checks | `swift test` and `./build.sh` in every touched repo; `scripts/hud-workspace.sh build` and `test` across the family; `scripts/integration-smoke.sh` for sibling-app behavior |
| Visual checks | Apps take `--snapshot <png>`; `screencapture` has no permission from the terminal |
| Browser/device helper and local test identity | n/a |
| Migration procedure | n/a |
| Schema dump/derived documentation command | n/a |
| Git hooks and files they modify | `scripts/install-hooks.sh` (per repo, via HUDKit) |
| Signing | `./build.sh` signs with the Apple Development identity unless `HUD_SIGN_IDENTITY` names another. The live MacHUD is updated from its notarized release (Developer ID), and its Accessibility and Microphone grants belong to `/Applications/MacHUD.app`; a dev build is for isolated test instances, never run beside it. A catalog app is updated through `machud apps install`, a private app with its `./install.sh`. MacHUD releases use Developer ID and Sparkle through `scripts/prepare-release.py` |
| Available agents and maximum active | Claude Code Agent tool; up to 6 implementers plus reviewers |
| Model selection | Opus for interactive, cross-cutting or stateful lanes; Sonnet for contained ports and mechanical lanes |
| Practical lane concurrency | 4 to 6 lanes, one repo area each |
| Session recovery/report location | Wave doc in `dev/tasks/wave-<name>.md`; briefs are saved there before dispatch |
| Push and release authority | Explicit user authorization for each push or release |
| Commit attribution | Family repos (hudkit, machud, sift, stash, scratch, ffmpeghud, magickhud, servershud, widgethud, calhud, usagehud): commits authored by the user only, no co-author trailer |

## Local environment procedure

Nothing talks to a remote backend. What is shared across worktrees on this Mac:

- The live MacHUD (`/Applications/MacHUD.app`) and its socket, config (`~/.config/machud`)
  and UserDefaults domain (`com.jrisberg.machud`). A test instance must set
  `MACHUD_SOCKET` and `MACHUD_CONFIG`, and must not run `settings set`, since it shares
  the UserDefaults domain. With only `MACHUD_SOCKET` its config lives beside the socket, in
  `<socket path without extension>-config/layouts.json`, never in `~/.config/machud`; its voice host
  follows the same config (`voice.json` beside it).
- The user's real windows and apps. An isolated instance still drives them through
  Accessibility: `apply`, `capture`, `clear`, `park`, `place`, previews and the editor act on
  the live desktop. Tests and lanes must not capture or apply against them; use unit tests
  with fakes and offscreen snapshots instead.
- Sibling sockets in `~/Library/Application Support/MacHUD/sockets/`. A dev build
  announces itself to the live MacHUD unless `HUD_NO_ANNOUNCE=1`.
- The microphone, the fn/Globe key event tap and the privacy database (TCC). Only one
  process may hold the fn tap. Grants need the user at the Mac; the orchestrator
  schedules any lane that needs them.
- MacHUD embeds SpeakFreeLib from the fork. Preserve the shared recordings and config in
  `~/.config/speakfree` and the downloaded speech models when removing a standalone app.
  If the standalone app is in use, quit it only with the user's permission and avoid its
  `scripts/dev.sh`, which removes the installed copy.

## SpeakFree release checks

`scripts/speakfree-updates.py` reads SpeakFree's stable macOS update feed and prints the latest
version, its release notes link, and whether it needs review. Run it with `install` to enable a
per-user check at login and daily at 10:00 local time. A newer release triggers one macOS
notification per version. Check results and errors are in `checks.log` and `errors.log` under
`~/Library/Application Support/MacHUD/SpeakFreeUpdates/`. Use `uninstall` to stop the schedule.

Review upstream changes against the fork's `integration/machud` branch. After reviewing a
release, update `REVIEWED` in the script and run `install` to refresh the scheduled copy.
The reviewed version can be newer than the bundled engine when a release only changes the
standalone app. Engine changes reach users through a tested MacHUD build.


## Publishing MacHUD

Set `VERSION` and the matching dated changelog section, and commit the release. The exact sibling
revisions are in `scripts/release-dependencies.json`. Run `swift test` and
`scripts/prepare-release.py` from that clean checkout. The script uses the family notarization
credentials and the MacHUD Sparkle signing key in the login Keychain under `com.jrisberg.machud`.

Publish the zip from `build/release/<version>/` on the GitHub release tagged `v<version>` at
that commit. After verifying the uploaded zip, copy the prepared `appcast.xml` to `site/`.
Use HUDKit's `hud-catalog.sh set` with `HUD_CATALOG_FILE` pointing to `site/catalog.json` to
record the same URL, SHA-256 and byte count. Publish the catalog and feed together on Pages.
