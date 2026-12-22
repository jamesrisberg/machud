# MacHUD

_Changes: [CHANGELOG.md](CHANGELOG.md)._

## What it is

MacHUD is the umbrella app of a small family of macOS HUD apps. It is a menu bar app that
turns the screen into a grid you design, then puts things in it, and manages the sibling
apps that make up the rest of the HUD:

- **Snap**: hold **Shift** while dragging any window and it snaps into the region
  under the cursor. **Tab** mid-drag bounces between layouts, **Esc** cancels.
- **Loadouts**: which window goes where, on one screen. Capture saves the display under the
  pointer as it looks on the desktop showing; apply makes the display under the pointer, on
  the desktop showing, look like a saved loadout, on any desktop or display. A loadout owns a
  layout (its regions, drawn in a full-screen visual editor or captured from your windows)
  and what lives in each region (an app, a web page in an Arc, Safari, Chrome app-mode or
  built-in window, or a sibling app's panel). Apply finds each window, launches the app if
  needed and places it. **Preview** first to see what apply would do. A loadout can also hold
  the HUD itself: the tool dock and every sibling's panels. Loadouts that span several
  desktops or displays are [experimental](#multi-desktop-loadouts-experimental) and off by
  default.
- **Radial wheel**: hold **⌃⌥Space** and a small wheel opens in the middle of the screen, the
  pointer at its centre; move onto Apply Loadout, on to
  a loadout, on to Preview, Apply or Clear + Apply, and let go. Only the path you take unfolds.
  Holding it also brings up your HUD: the tool dock and the desktop widgets come up with the wheel.
- **Tool dock**: a Dock-like strip of the sibling apps (**⌃⌥D**, or hold **⌃⌥Space**).
- **Search bar**: an Alfred-style bar that launches apps (of similar matches, the one you launch
  most first), runs commands from any discovered MacHUD app (with inline argument input and
  confirmation), opens files Spotlight finds, applies or previews loadouts by name, and mixes in
  live search results (with image thumbnails) from running apps such as Stash and Scratch, all
  from the keyboard. A quick tap of **⌃⌥Space** opens it, as does its own hotkey when you set one
  (`hotkeys.search`, e.g. ⌘Space) or `machud search show`
  ([search commands and shortcuts](docs/API.md#search-bar)). Type parts of a filename in any order.
  Choose local folders in **Settings → Search** to fill spare file rows with matches inside documents.
  Use `in: invoice` for contents only or `name: invoice` for filenames. **⌘Y** previews a file,
  **⌘C** copies it and **⌘O** expands the search in Sift.
- **[Experimental semantic search](docs/API.md#experimental-semantic-search)** is off by default.
  On Apple silicon, go to **Settings → Search → Experimental**, turn on **Semantic Search**
  and choose **Download · 874 MB**. Use **Add Folder…** and **Build Index**, then try
  `meaning: payment failed` to find a screenshot of a declined transaction. Use **Refresh Index**
  after files change. Only `meaning:` uses this local index. Matches can be approximate.
- **Widgets**: glass tiles on the desktop that any sibling can serve (widgetHUD's clock and weather,
  calHUD's calendar, serversHUD's running dev servers, Stash's latest clips), placed on a grid, under your windows until **⌃⌥W** raises them.
- **Parking**: tuck windows off an edge behind a hover orb.
- **Menu bar**: hide menu bar items behind a separator, Hidden Bar style.
- **Voice**: MacHUD runs its voice host (dictation and the agent brain) as a helper process,
  restarts it if it stops, and has Voice and Brain tabs in its settings. The agent's reply card
  under the notch orb shows the whole conversation while you hover it, and a click opens it
  larger with a field for typing to the agent. Drop one audio file onto the orb to transcribe
  it locally and copy the transcript to the clipboard ([docs/API.md#voice](docs/API.md#voice)).
- **CLI and API**: everything is scriptable through `machud <command>` (JSON over a
  Unix socket). See [docs/API.md](docs/API.md); a Claude Code skill lives in
  `.claude/skills/machud`.

## Install

**Download** MacHUD from <https://jamesrisberg.github.io/machud/>: the zip is signed and
notarized, so unzip it, drag MacHUD to Applications and open it. It lives in the menu bar.
Choose **Check for Updates…** there for signed MacHUD updates. **Advanced → Automatically
Check for MacHUD Updates** controls periodic checks.
The first launch opens a setup guide over the desktop, a checklist that ticks off as you go:
permissions, voice, the agent brain, the HUD apps (bundled tools preselected), the tool dock,
a first loadout and practice with the radial menu; **Setup Guide…** in the menu opens it again.
Later, **Get Apps…** in the menu (or `machud apps install <name>`) installs,
updates and removes the others from the same catalog. Downloads are checked against the
catalog's size and SHA-256 and must pass Gatekeeper; see
[docs/API.md](docs/API.md#app-catalog-and-installs).

**From source:**

```sh
git clone <machud repo> ~/dev/machud
git clone <hudkit repo> ~/dev/hudkit     # Package.swift depends on ../hudkit
cd ~/dev/machud && ./install.sh
```

`install.sh` builds the app, copies it to `/Applications/MacHUD.app`, links the `machud`
CLI into the first writable directory on your `PATH`
(`/opt/homebrew/bin`, `/usr/local/bin`, `~/bin` or `~/.local/bin`) and opens it. It quits a
running MacHUD first. `build.sh` and `install.sh` are shims into
HUDKit's shared `hud-build.sh`/`hud-install.sh`; MacHUD's extras live in
[scripts/install-hooks.sh](scripts/install-hooks.sh). To check out every sibling at once, see
[Build from source](#build-from-source).

For snapping, loadouts and parking, open **Permissions** in MacHUD’s menu and choose
the window control settings at the top. On macOS 27.3, this opens **Privacy & Security →
System & App Protection Override**. Enable MacHUD, using **+** to select it if missing.
**Choose Apps** limits control to the apps you select. System-wide access allows much
more than moving windows. Review [Apple’s explanation](https://support.apple.com/en-us/149699)
before choosing **Bypass System Protections**.

MacHUD starts watching drags when access is granted. `machud permissions` reports the
scope. Automation covers separate actions such as switching desktops. The setup guide
also asks for the microphone for voice.

## Use

### Hotkeys

| Keys | Result |
| --- | --- |
| Shift while dragging a window | Snap it into the region under the cursor |
| Tab / Esc mid-drag | Next layout / cancel the snap |
| ⌃⌥Space (hold) | Radial wheel, in the middle of the screen with the pointer moved to its centre: four petals, Apply Loadout (up), Capture (right: this screen, or draw a new layout), Park (down: park the front window / restore parked) and, when an app serves widgets, Widgets (left: reveal / edit). Moving onto a petal unfolds what lies beyond it: Apply Loadout your loadouts, a loadout its Preview / Apply / Clear + Apply, just beside it on stems. Your loadouts fan out above Apply Loadout, between Widgets and Capture, five to a row (more go on rows further out), so Capture, Park and Widgets stay in reach. Let go on an action to do it; anywhere else, or Esc, cancels; back in the centre starts over. Digits pick among the petals showing, **P** previews the highlighted loadout. Holding it is also the **HUD summon**: the tool dock (even when it is off or auto-hidden, on the wheel's display) and the desktop widgets come up with the wheel, over its dimmed backdrop. Let go on an action and they go back as they were once it is done; let go on nothing and they stay up for you to use, until Esc, a click away from them, or the hotkey again. Your tool dock and widget settings never change. A quick tap (under 200 ms, a setting) opens the search bar instead. The hotkey is a setting |
| `hotkeys.search` (off unless set, e.g. ⌘Space) | Open / close the search bar. For ⌘Space, first turn off Spotlight's shortcut in System Settings → Keyboard → Keyboard Shortcuts → Spotlight |
| ⌃⌥D | Show / hide the tool dock (a dock on screen is turned off, even one the wheel brought up) |
| ⌃⌥W | Raise the desktop widgets above your windows; again or Esc lowers them |
| ⌃⌥B | Collapse / expand the menu bar (when menu bar management is on) |

Each loadout can also have its own hotkey. MacHUD hosts all sibling app shortcuts from their
manifests (`machud.json`) and stores any overrides in `layouts.json` under `shortcuts`, refusing
clashes across the family and with enabled macOS shortcuts such as Spotlight's ⌘Space
(`machud shortcuts list|set|clear`; see [docs/API.md#shortcuts](docs/API.md#shortcuts)). When
MacHUD is not running, each app falls back to its manifest defaults.

### Snapping

- Drag a window by its title bar and hold **Shift**. An overlay shows the active
  layout; the region under the cursor lights up. Release to snap. Let go of
  Shift before releasing (or never hold it) and the window drops normally.
- **Tab** while dragging cycles layouts. **Esc** cancels the snap.
  Dropping outside every hit zone also leaves the window alone.
- Snapping only ever snaps: with no layout yet, Shift-drag shows a toast
  offering the editor instead of opening it.
- Menu bar icon, top to bottom: snapping and the trigger key (Shift / Option / Control /
  Command / Always), Launch at Login, Permissions, Settings…; the Menu Bar manager;
  **Loadouts** (each with Preview…, Apply, Clear This Screen + Apply, Edit Layout…, Apply
  at Startup and Delete…; then Capture This Screen as Loadout…, Save Dock and Panels as HUD
  Loadout…, Draw a New Layout…, Snap Layout (the layout ⇧-drag uses, with Edit Snap
  Layout…) and Restore Cleared Windows; a dimmed line says how many multi-desktop loadouts
  are hidden, when some are);
  the Tool Dock, **Widgets** (Reveal, Edit Widgets…, Add Widget, and each widget's Settings…,
  Float Above Windows and Remove), then **Apps** (Launch All Apps and Quit All Apps, plus Relaunch Outdated Apps
  while an app runs an older build than its bundle on disk, then each app with Show, its own menu,
  Hide/Park, Show on Tool Dock, Settings, Relaunch and Launch or Quit) and Get Apps…; **Advanced** for the JSON file and **Save Diagnostics**
  (a snapshot of where MacHUD's windows really are, for when one vanishes; also `machud diagnose`).
- Capturing asks for the loadout's name, whether to also keep its layout on its own (for
  ⇧-drag and other loadouts, under its own name) or only for this loadout, and whether to
  save the tool dock and the apps' panels with it (unticked until you tick it). Windows
  MacHUD has parked are captured as parked slots and park again on apply.

### Tool dock

A Dock-look strip of MacHUD apps, on by default at the bottom of the main display:
one button per sibling app (its real icon, a dot while it runs), **hover apps first,
then windowed apps**, with a thin divider between them.

- **Where**: eight positions. At an edge it is a single row or column; in a corner
  it is an L with the hover apps up the side and the windowed apps along the top or
  bottom. Drag it by its background and it snaps to the nearest one, or pick one from
  Position on Screen in its menus or the settings window (`toolDock.position`).
- **Hover apps** (Stash, Scratch, ffmpegHUD, …) slide their panel out of the dock 60 ms
  after the pointer reaches their button. Move down into the panel and it stays; move
  away and it fades within about an eighth of a second. Sliding along the dock to
  another hover app cross-fades between them. Click to pin one open.
- **Windowed apps** (Sift, Wormhole, …) summon and dismiss on click and come back
  where they were.
- **Summon**: hold **⌃⌥Space** and the dock comes up with the wheel, on the wheel's display,
  even while it is off or tucked away by auto-hide. Let go on nothing and it stays, so you can
  use it; Esc, a click away from the dock, its panels and the widgets, the hotkey again or
  applying a loadout put it back as it was.
- **Files**: apps that take files (their manifest says `acceptsFileDrop`) take drops
  on their button; rest on it with the drag to open the panel first.
- **Siblings' docks**: the dock publishes where it is to `docks.json`, so Sift's dock
  mode can sit alongside it.
- Right-click a button to park or place its panel, quit the app or open its settings.
  Script it with `machud tooldock …`, `machud summon id=…` and `machud dismiss id=…`.

**Save your setup**: status menu › Loadouts › **Save Dock and Panels as HUD Loadout…** records
the dock's position and every running sibling's panels (shown or hidden, mode, frame,
and where Sift's own dock sits). With "Put it back when MacHUD starts" checked, it is
the `startupLoadout` and comes back about two seconds after launch
(`machud capture name=Desk hud=only`, then `machud apply loadout=Desk`, from a
script). See docs/API.md.

### Desktop widgets

Any sibling app can serve widgets: small glass tiles on the desktop, such as a clock or the
dev servers that are up. MacHUD places them and remembers where. widgetHUD serves clocks and
weather, calHUD serves calendars; serversHUD and Stash each add a widget beside their panel
(Running Servers, Latest Clips).

- **Add**: status menu › Widgets › Add Widget, or **Edit Widgets…**, which opens a gallery of
  every widget by app with an Add button per size (small, medium, large, extra large; each a
  fixed size). A widget can be placed several times, each with its own settings.
- **Arrange**: widgets live on the same grid as your layouts, like small windows of a fixed
  size. In edit mode they unlock and every display shows the layout editor's grid with your
  layout's regions faintly under it: drag a widget and it snaps to the grid, its edges flush
  with region edges and the screen edges, never on top of another widget. Its corner controls
  remove it, open its settings and step through its sizes. Done or Esc locks them again.
- **In the layout editor**: your widgets show as blocks you can drag on the grid, and the
  panel's **Add Widget** menu places new ones. Widget changes apply right away and Save keeps
  them (Save and Cancel are for the layout). Widgets snap to the saved grid; a new density
  moves them onto it once you save.
- **Layers**: widgets sit on the desktop under your windows. **⌃⌥W** raises them all above
  windows until you press it again or Esc; Float Above Windows keeps one on top for good.
- They are on every desktop, come back where they were after a restart, a display change or the
  app relaunching, and never take focus. An app with widgets is kept running, unless you quit it
  yourself (its own Quit, ⌘Q or MacHUD's Quit); open it again and it is kept up again. A HUD
  loadout saves the widgets with it and puts them back when applied.
- Script them with `machud widgets …` (`list`, `types`, `add type=clock`, `move`, `resize`,
  `layer`, `settings`, `remove`, `edit on`, `reveal on`); see docs/API.md.

### Loadouts

A loadout is one screen. Capture saves the display under the pointer, on the desktop showing;
apply arranges the display under the pointer, on the desktop showing. Set a screen up the way
you want it, capture it, then go to any other desktop or display and apply it there. A
loadout names a layout and assigns an occupant per region:

```json
{ "name": "Work", "layout": "Thirds", "slots": [
  { "regionID": "<region id>", "occupant": { "kind": "app", "bundleID": "com.apple.Safari", "titleMatch": "GitHub" } },
  { "regionID": "<region id>", "occupant": { "kind": "web", "url": "https://x.com", "host": "arc" } },
  { "regionID": "<region id>", "occupant": { "kind": "panel", "id": "xyz.machud.sift/browser" } }
]}
```

**Capture**: arrange the windows on the screen you are looking at, then **Capture This Screen
as Loadout…** from the menu bar, **Capture** on the wheel, or `machud capture name=Work`
(`screen=<display>` picks another display). Capture derives the layout from the windows
themselves (one region per window at its exact frame, overlapping windows kept
overlapping and in stacking order)
and the loadout that fills it, under one name. The tool dock and the apps' panels are saved
only when asked (the sheet's HUD box, or `hud=1`). Move windows and recapture to
update it, or refine regions and occupants in the editor. Sibling apps' panels
are windows too: ⇧-drag them into regions or capture them like anything else.

**Apply** from the wheel, the menu bar, a per-loadout hotkey, or `machud apply loadout=Work`
(`screen=<display>` picks another display). A loadout names no desktop and no display, so it
applies to whichever you are on. What apply does with each slot's window:

- **On this screen's desktop**: moved and resized into its region (or left, when it is there).
- **Visible on another display**: moved over. **Minimized**: restored. **In a hidden app**
  (⌘H): the app is unhidden where it is and the window placed.
- **Only on another desktop**: an app with a New Window menu item gets a new window here and
  the other one stays where it is. An app without one (Messages and Signal, for instance), and
  Arc, whose new windows open on their own desktop, is fetched instead: MacHUD shows the
  window's desktop, brings the window over and switches back, the one time an apply switches
  desktops. If that cannot be done (one display, the Mission Control shortcuts that reach its
  desktop are off, the switch fails) the window is left where it is, its slot reports why and
  the toast names the app.
- **No window**: the app is launched, or asked for a window.

Without `clear=1`, apply never closes a window. One loadout is applied at a time: a second apply while one runs is
refused ("<name> is still being applied"). `clear=1` (a loadout's Clear + Apply on the wheel, the menu's
**Clear This Screen + Apply**) first minimises the other windows showing on that screen and
closes the web windows MacHUD opened that the loadout does not want; `machud restore` or
Loadouts › Restore Cleared Windows brings the minimised ones back. `machud clear` on its own
does the same without applying: it clears the screen under the pointer, on the desktop
showing (`screen=<display>` picks another), and leaves windows on other displays and desktops.

**Preview** (a loadout's Preview…, its Preview on the wheel, or `machud
apply loadout=Work plan=1` for the JSON) shows every region coloured by what
apply will do: green placed/moved, blue launched, orange a desktop switch (a window fetched
from another desktop), red cannot (with the reason). Regions can be dragged and
resized right there (snapping to the layout grid); Apply saves the changes into the
loadout's layout and applies, Edit Layout… opens the full editor.
`docs/PLACEMENT.md` spells out the rules.

### Multi-desktop loadouts (experimental)

Loadouts that arrange several displays at once, or several desktops, are experimental and
off by default. The setting is **Multi-desktop loadouts**, `experimental.multiDesktopLoadouts`:
in MacHUD's settings window (status menu › Settings…, the MacHUD tab, the Experimental
section), or `machud settings set experimental.multiDesktopLoadouts=true`. It takes effect at
once and needs no relaunch. It turns on:

- Loadouts that span displays or desktops: per-display assignments (`screens[]`) and slots
  bound to a desktop (`"space": N`), with `whenScreenMissing` for a display that is not
  attached (see docs/API.md).
- Capturing every screen: the menu item reads **Capture Windows as Loadout…** and takes every
  display when more than one has windows, Capture on the wheel gains an **All screens**
  action, and `machud capture name=Studio screens=all` does the same. Walking
  desktops while capturing: the capture sheet's "Also walk desktops 1…N" box and
  `desktops=1,2`. Filling one layout per display: `screens=<layout>@<display>,…`.
- Slots bound to a desktop: apply switches to that desktop, places the slot's window there and
  switches back. The Loadouts settings tab draws such a loadout one desktop at a time, with
  its desktop strip and "Showing desktop", and the preview shows a small "Other desktops"
  map.
- `spaces.policy` in layouts.json, `"bring"` (the default), `"launchNew"` or `"leave"`: what
  apply does with a window that is only on a desktop that is not showing. With the setting
  off it is not read, and apply decides by the app instead (see Apply above).
- `machud spaces action=switch n=2`: switch a display to a desktop.
- `experimental.spacesPrivateAPI` in layouts.json: for such an apply, try SkyLight's private
  move-to-desktop call for a window on another desktop.

With the setting off, a loadout that spans displays or desktops is held back: it is not listed
in the menu, the wheel, the Loadouts tab or `machud loadouts` (which counts the hidden ones as
`heldBack`), its hotkey is not registered, and applying, previewing, editing or setting it as the startup
loadout by name is refused with a message that names the setting. The startup loadout and the
display-change prompt skip a held-back loadout; the startup refusal is shown in a toast. A capture or HUD save will not
reuse a hidden loadout's name. Nothing is converted or deleted: turn the setting on and they
are back. Capturing every screen, walking desktops and `spaces action=switch` answer with an
error that names the setting. With the setting on, `machud clear` without `screen=` minimises
the windows on every desktop of every display.

### Layouts and the visual editor

Menu bar → Loadouts → a loadout → **Edit Layout…** (its regions, with its occupants),
**Draw a New Layout…** for an empty canvas (also Capture › Draw layout on the wheel),
or Snap Layout → **Edit Snap Layout…**. With no layout yet, a Shift-drag offers
the editor in a toast. The screen dims and shows a fine snap grid
(96 × 54 by default; pick 24 × 12 up to 192 × 108 from the panel).

Shapes always land exactly on grid lines and spring from line to line as you
drag. Desktop widgets on that screen show as blocks you can drag too; they snap to
the same grid and move right away (see Desktop widgets). Each region card shows glass buttons in its top-right corner when hovered
or selected: **✕** delete, **✎** rename, **⊕** paint a hit zone (click it, then
drag anywhere; click again on a region that has one to clear it).

The floating glass panel holds the layout picker (+ new, ✎ rename, 🗑 delete),
the grid density, **Add Widget** (when an app serves widgets), help, Cancel and Save. It slides out of the way of regions on
its own. Drag it by its ⋮⋮ grip to move it somewhere else; that spot becomes
its new home and it keeps dodging regions from there.

| Keys | Result |
| --- | --- |
| Drag on empty space / region / edge | Create / move / resize |
| ⌘-drag anywhere | Create a region, even on top of another (stacked windows) |
| ⌘↑ / ⌘↓ | Raise / lower the selected stacked region |
| ⌥-drag, or H | Paint hit zone for the selected region |
| ⌫ / ⌥⌫ | Delete region / clear its hit zone |
| ⏎ | Rename selected region |
| Arrow keys | Nudge one grid cell |
| Tab | Next layout |
| ⌘Z / ⌘S / ⌘. | Undo / Save / Cancel |
| ? | Toggle the shortcut sheet |

Nothing touches `layouts.json` until you hit Save.

Config lives at `~/.config/machud/layouts.json`, created empty on first run,
and hot-reloads when saved. Everything below can be drawn in the visual editor;
the JSON is there if you prefer to type it.

```jsonc
{
  "gap": 8,                       // optional points of space between regions / screen edges
  "trigger": "shift",             // shift | option | control | command | always
  "grid": { "cols": 96, "rows": 54 },   // snap grid for regions and widgets
  "layouts": [
    {
      "name": "Sidebar + Main",
      "regions": [
        // x, y from the TOP-LEFT of the screen's visible area; all values are 0–1 fractions.
        { "name": "Sidebar",  "x": 0,    "y": 0,    "w": 0.22, "h": 1 },
        { "name": "Main",     "x": 0.22, "y": 0,    "w": 0.78, "h": 1 },
        // "hit" is where the cursor must be to pick this region (defaults to the region itself).
        // The *smallest* hit zone containing the cursor wins, so a small central hit zone
        // can live inside "Main".
        { "name": "Centered", "x": 0.15, "y": 0.08, "w": 0.7, "h": 0.84,
          "hit": { "x": 0.36, "y": 0.32, "w": 0.28, "h": 0.36 } }
      ]
    }
  ]
}
```

Regions may overlap freely; use `hit` to disambiguate. Hit zones that differ
from their region are drawn as dashed outlines in the overlay.

### Menu bar

MacHUD can tidy the menu bar the way Hidden Bar and Dozer do, with public API
only. Turn it on from the status menu (Menu Bar › Hide Menu Bar Items), the
settings window, or `machud settings set menuBar.enabled=1`. Two items appear:
a thin │ separator and a chevron expander to its right. ⌘-drag the items you
want hidden to the left of the separator.

- Click the chevron (or press ⌃⌥B) to collapse or expand; right-click it for
  options. Collapsing stretches the separator so everything left of it is
  pushed off the menu bar.
- Rest on the chevron for 150 ms to peek; leaving the menu bar for 600 ms hides
  them again (the parking orb's timings). A click while peeking keeps them.
- Auto-collapse (default 10 s, `menuBar.autoCollapseSeconds`, 0 = never) waits
  while the mouse is in the menu bar or any menu is open.
- `machud menubar state|collapse|expand|toggle|peek`, and the `menubar` panel
  (`panel mode compact|full id=menubar`) for siblings and loadouts.

Limits: macOS keeps some items where they are (Control Center, the clock, and
anything the system pins right of your items), so those cannot be hidden. On a
Mac with a notch, items that do not fit are already clipped behind the notch;
collapsing still helps by moving the ones you chose out of the way, but it
cannot bring back items the notch hides while expanded. If the separator ends up
right of the chevron, collapsing is refused until you ⌘-drag it back.

### How snapping works

- Global `NSEvent` monitors watch left mouse down/drag/up. On mouse-down the
  window under the cursor is resolved via the Accessibility API; during the
  drag its frame is polled, and a moved-but-not-resized window is treated as a
  window drag.
- A click-through overlay `NSWindow` draws the layout on the screen under the
  cursor. On mouse-up the target region's frame is written back with
  `AXUIElementSetAttributeValue`.
- A `CGEventTap` swallows Tab/Esc only while a drag is in progress.

## Sibling apps

MacHUD finds MacHUD-aware apps by their `machud.json` manifest (in `/Applications`,
`~/Applications` and any `apps.searchPaths`), supervises them, puts their panels in
loadouts and on the tool dock, parks them, and places the desktop widgets they serve. Every sibling also works on its own.
Released ones are listed in the app catalog and install from Settings → Apps.
The repos sit next to this one (`~/dev/<name>`); `workspace.json` lists them.

| Repo | Kind | What it does |
| --- | --- | --- |
| [hudkit](../hudkit) | Swift package | The shared contract (manifest, socket, verbs) and visual language (glass panels, animation, hotkeys) every sibling builds on |
| [sift](../sift) | windowed app | On-screen file manager: browse, preview, triage, batch rename |
| [stash](../stash) | hover app | Clipboard history with search |
| [scratch](../scratch) | hover app | Floating scratchpad: type, transform, copy, clear |
| [ffmpeghud](../ffmpeghud) | hover app | ffmpeg presets (GIF, compress, trim, extract audio) for dropped files |
| [magickhud](../magickhud) | hover app | ImageMagick presets for dropped images |
| [servershud](../servershud) | hover app | Every dev server listening on your Mac, with stop and open, and a Running Servers widget |
| [widgethud](../widgethud) | widget app | Clock and weather desktop widgets (bundle `xyz.machud.widgethud`) |
| [calhud](../calhud) | hover + widgets | Calendar month grid, day agenda and calendar widgets (bundle `xyz.machud.calhud`) |
| [usagehud](../usagehud) | hover app | Your Claude and Codex subscription usage: each window's percent used and when it resets, and Codex credits (bundle `xyz.machud.usagehud`) |
| [wormhole](../wormhole) | menu bar app (Xcode) | Glowing drop target that sends files with Magic Wormhole |
| [archibald](../archibald) | menu bar app (Xcode) | Wake-phrase voice agent with an orb and transcript panel |

Hover apps slide their panel out of the tool dock on hover; windowed apps are summoned
and dismissed on click.

## Contract

MacHUD implements the same contract as its siblings (defined in HUDKit):

- **Manifest**: `MacHUD.app/Contents/Resources/machud.json` (from
  [Sources/MacHUD/Resources/machud.json](Sources/MacHUD/Resources/machud.json)) names the app id
  `com.jrisberg.machud`, its socket `machud` and its panels (`menubar`), readable
  without launching the app.
- **Contract socket**: `~/Library/Application Support/MacHUD/sockets/machud.sock`
  answers `hello`, `state`, `subscribe`, `settings`, `panel` and the rest of the HUDKit
  verbs.
- **Control socket**: `/tmp/machud-<uid>.sock`, what the `machud` CLI talks to. It
  answers every MacHUD command (layouts, loadouts, apply/plan/preview, capture, dock,
  park, apps, menubar, settings-window, quit) plus the contract verbs.

One JSON object per line in, one out: `{"command": "ping", "args": {}}` →
`{"ok": true, "pid": 123}`. The full reference is [docs/API.md](docs/API.md);
[docs/INTEGRATION.md](docs/INTEGRATION.md) covers the end-to-end smoke test with siblings.

## Settings

- The **settings window** (status menu › Settings…, or `machud settings-window show`)
  has a tab for MacHUD, a Loadouts tab, Voice and Brain tabs for the voice host, and one
  per discovered sibling, rendered from each app's settings schema.
- The **Loadouts** tab lists the loadouts on offer; selecting one draws it on one screen (its
  apps, parked windows and HUD part), with Apply, Preview, Edit Layout, Rename, Duplicate,
  Apply at Startup, Delete and New (**Capture This Screen as Loadout…** or **Draw a New
  Layout…**). A dimmed note says how many multi-desktop loadouts are hidden, when some are.
  The same edits from the shell: `machud loadouts rename name=Work to=Studio`, `duplicate`,
  `delete`, `startup`. With multi-desktop loadouts on, the tab lists every loadout and draws
  one per display and desktop.
- Voice settings live with the voice host: the Voice and Brain tabs, or `machud voice
  settings get` and `machud voice settings set voice.speakReplies=true`. The Voice tab's
  Hands-free section sets when a take started by the orb or the wake word is sent: after a
  pause (Pause before sending, Microphone sensitivity) or only when you tap. See
  [docs/API.md#voice](docs/API.md#voice).
- MacHUD's own settings over the socket: `machud settings get`, `machud settings set
  gap=12 trigger=option`, `machud settings schema`. Keys: `enabled`, `trigger`
  (shift/option/control/command/always), `gap`, `browser`, `agentOrbPosition` (floating/notch), `orbsHidden`,
  `menuBar.enabled`, `menuBar.autoCollapseSeconds`, `toolDock.*`,
  `experimental.multiDesktopLoadouts` (see
  [Multi-desktop loadouts](#multi-desktop-loadouts-experimental)).
- Files: `~/.config/machud/layouts.json` (layouts, loadouts, hotkeys, `shortcuts`, `apps`,
  `toolDock`, `menuBar`, `spaces`, `experimental`, `startupLoadout`; hot-reloaded) and
  `~/.config/machud/state/`. See [docs/API.md#files](docs/API.md#files).

## Build from source

```sh
./build.sh           # → build/MacHUD.app (signed with your Apple Development cert if present, else ad-hoc)
./build.sh debug     # debug configuration
swift test           # MacHUDTests
```

Requirements: macOS 14+, Swift 5.9+, and a [HUDKit](../hudkit) checkout at `../hudkit`.
The version is in [VERSION](VERSION) only: `hud-build.sh` writes it (and the commit count as
the build number) into the bundle's copy of `Sources/MacHUD/Resources/Info.plist`, and signs
with hardened runtime and [MacHUD.entitlements](MacHUD.entitlements) (Apple Events).

The whole family can be driven from here with `scripts/hud-workspace.sh`, which reads
[workspace.json](workspace.json) and runs against the sibling directories next to this
repo (missing ones are skipped with a note). Repos of your own that are not in the public
list go in a `workspace.local.json` beside it, in the same format; it is gitignored, its
repos run after the public ones (one named like a public repo is skipped), and a broken one
stops the script before anything runs:

```sh
scripts/hud-workspace.sh clone     # clone missing siblings (fill in the git urls first)
scripts/hud-workspace.sh status    # git status -sb for each
scripts/hud-workspace.sh build     # ./build.sh (SwiftPM) or print the xcodebuild command (Xcode)
scripts/hud-workspace.sh test      # swift test for each SwiftPM repo
scripts/hud-workspace.sh install   # each repo's install.sh
scripts/hud-workspace.sh clean     # delete each repo's .build
```

## Isolation env vars

Run an isolated copy (tests, trying a build) next to the real one without fighting over
its socket, config or hotkeys:

```sh
MACHUD_SOCKET=/tmp/machud-try.sock MACHUD_CONFIG=/tmp/machud-try/layouts.json \
  MACHUD_NO_HOTKEYS=1 build/MacHUD.app/Contents/MacOS/MacHUD &
MACHUD_SOCKET=/tmp/machud-try.sock scripts/machud ping
MACHUD_SOCKET=/tmp/machud-try.sock scripts/machud quit
```

| Variable | Effect |
| --- | --- |
| `MACHUD_SOCKET` | Control socket path. Without `MACHUD_CONFIG` the config lives beside it, in `<socket path without extension>-config/layouts.json`: an instance started with only a socket never reads or saves `~/.config/machud` |
| `MACHUD_CONFIG` | `layouts.json` path; the `state/` folder, `docks.json` (where the dock publishes) and `host.json` sit beside it |
| `MACHUD_NO_HOTKEYS` | Register no global hotkeys and do not watch window drags |
| `MACHUD_DRAG` | With `MACHUD_NO_HOTKEYS`, watch drags anyway. Do not use while another instance runs: both react to the same drag |
| `MACHUD_DOCKS_FILE` | Where the tool dock publishes its frames |
| `MACHUD_APP` | The binary the `machud` CLI runs |
| `MACHUD_FIRST_RUN` | `1`: an isolated copy shows the onboarding at launch too |
| `MACHUD_APPLY_STARTUP` | `1`: an isolated copy applies `startupLoadout` at launch, allows the opted-in display-change confirmation, and launches the `apps.autoLaunch` siblings (with their placement), as the real one does |
| `MACHUD_INSTALL_SKIP_GATEKEEPER` | `1`: installs skip the `spctl` check so a dev-signed zip installs. Test-only |
| `MACHUD_VOICE_SOCKET` | The voice host's socket. An isolated copy without it uses `<MACHUD_SOCKET>-voice.sock` (else `machud-voice.sock` beside `MACHUD_CONFIG`) |
| `MACHUD_VOICE_NO_MIC` | `1`: the voice host simulates capture and never opens the microphone |
| `MACHUD_VOICE_NO_BRAIN` | `1`: the voice host never starts the brain |
| `MACHUD_VOICE_HEADLESS` | `1`: the voice host puts no orb on screen |
| `MACHUD_VOICE_NO_SPEECH` | `1`: the voice host's replies and `say` make no sound |
| `MACHUD_VOICE_MODELS_DIR` | Where the voice host keeps downloaded models (default `~/Library/Application Support/MacHUD/Voice/Models`) |
| `MACHUD_VOICE_HISTORY_DIR` | MacHUD's own dictation history folder (default `~/Library/Application Support/MacHUD/Voice/History`) |
| `MACHUD_VOICE_CONVERSATION_FILE` | Where the voice host keeps the conversation with the agent (default `~/Library/Application Support/MacHUD/Voice/conversation.json`), with the take journal beside it (`takes.jsonl`, or `<name>-takes.jsonl` beside `<name>-conversation.json`, or `<file name without its extension>-takes.jsonl` beside a conversation file with any other name) |
| `SPEAKFREE_CONFIG_DIR` | SpeakFree's config folder the voice host reads (`saveRecordings`) and shares history into (default `~/.config/speakfree`) |
| `MACHUD_VOICE_KEYCHAIN_SERVICE` | The Keychain service the voice host keeps the Grok key under |
| `MACHUD_APP_SEARCH` | `1`: allow an isolated instance with standard app directories to query running apps' `search` verb. An isolated copy with `apps.standardDirectories: false` queries its own discovered apps automatically |
| `MACHUD_ALFRED_DB` | The Alfred `knowledge.alfdb` the search bar seeds its launch counts from, read-only. An isolated copy without it reads none |
| `MACHUD_VOICE_LIVE` | `1`: an isolated copy runs its voice host with the microphone, brain, orb, sound and the real models folder |
| `MACHUD_VOICE_PARENT_PIPE` | Set by MacHUD for the voice host: it exits when MacHUD's end of its stdin closes |

The voice host inherits MacHUD's environment, so `MACHUD_CONFIG`, `MACHUD_NO_HOTKEYS` and the
`MACHUD_VOICE_*` switches reach it. With only `MACHUD_SOCKET` an isolated copy gives its host
`MACHUD_CONFIG` set to the config it uses itself (`<socket path without extension>-config/layouts.json`), so
the host's `voice.json` sits beside it and never in `~/.config/machud`. An isolated copy sets `MACHUD_VOICE_NO_MIC`, `NO_BRAIN`,
`HEADLESS` and `NO_SPEECH` to `1` for it and models and history folders beside its voice socket (unless
`MACHUD_VOICE_LIVE=1`), a conversation file beside its voice socket (always), and a Keychain service of its own
(`com.jrisberg.machud.voice.isolated`, unless `MACHUD_VOICE_KEYCHAIN_SERVICE` is set).

Setting `MACHUD_SOCKET` or `MACHUD_CONFIG` marks the instance isolated: it does not serve
the contract socket or show permission prompts, and it acts on windows and apps only when
asked (no startup loadout, no re-apply on display changes, no `autoLaunch`). Its
`machud diagnose` snapshots go to a `diagnostics` folder beside the `MACHUD_CONFIG` file or,
with only `MACHUD_SOCKET`, to `<socket path without extension>-diagnostics`, never to
`~/Library/Logs/MacHUD`. What it is asked to do still happens for real: `apply`, `capture`,
`clear`, `park` and the rest move the user's own windows through Accessibility. Never
`pkill MacHUD`: that kills the real one; quit an isolated copy through its own socket.

## Architecture

MacHUD is the umbrella: it places windows, hosts the tool dock and drives each sibling app
over that app's HUDKit control socket. The contract every app implements, the family's
conventions and the shared build tooling are HUDKit's:
[CONTRACT.md](https://github.com/jamesrisberg/hudkit/blob/main/docs/CONTRACT.md) and
[CONVENTIONS.md](https://github.com/jamesrisberg/hudkit/blob/main/docs/CONVENTIONS.md).
[docs/README.md](docs/README.md) indexes every doc in this repo.

## License

MIT, see [LICENSE](LICENSE).
