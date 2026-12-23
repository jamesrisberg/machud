# MacHUD control API

MacHUD listens on a Unix socket (`/tmp/machud-<uid>.sock`, override with
`MACHUD_SOCKET`). Without the override it also answers on the MacHUD path
`~/Library/Application Support/MacHUD/sockets/machud.sock` named by its
`Contents/Resources/machud.json`. One JSON object per line in, one out.

```
request:  {"command": "<name>", "args": {"key": "value", ...}}
response: {"ok": true, ...}   or   {"ok": false, "error": "...", "commands": [...]}
```

The `machud` CLI (`scripts/machud`, installed to `/usr/local/bin` by
`install.sh`) wraps it: `machud <command> [key=value ...]`. It prints the JSON
response and exits 0 on `ok: true`, 1 on `ok: false` or when the app is not
running, 2 on usage errors. `machud --launch` starts the app if needed.
Any command that takes no `key=value` can be given a bare flag (`clear` → `clear=1`).

Coordinates in responses are Cocoa screen points (origin bottom-left of the main
display). Region geometry in `layouts` is fractions of the screen's visible area,
`x`/`y` from the top-left.

## Discovery

| Command | Args | Returns |
| --- | --- | --- |
| `help` | | `commands`: every command the running app accepts |
| `ping` | | `pid` |
| `layouts` | | `active` layout name, `layouts[]` with `regions[] {id, name, x, y, w, h}`; each carries `hidden` (true: kept for one loadout, not offered to snap into) |
| `loadouts` | | `loadouts[]` (full `Loadout` objects: `name`, `layout`, `slots[] {regionID, occupant}`, `hotkey`, `screens?`, `hud?` — see HUD loadouts) and `startup` (the `startupLoadout`, or empty). While multi-desktop loadouts are off, loadouts that span several desktops or displays are left out and counted in `heldBack`, with `heldBackNote` saying why (see [Multi-desktop loadouts (experimental)](#multi-desktop-loadouts-experimental)). The editing actions are under [Layouts and loadouts](#layouts-and-loadouts) |
| `windows` | | `windows[] {window, pid, bundleID, app, title, x, y, w, h}` for every on-screen user window; windows MacHUD opened also carry `panel`, `web` or `browser` + `host` |
| `diagnose` | | saves a snapshot of where every MacHUD-family window really is and answers `path` (the file) and `anomalies[]` (what looks wrong, one sentence each); changes nothing on screen or in any setting. See [Diagnostics](#diagnostics) |
| `status` | `screen=<ref>` (optional) | `layout`, `activeLoadout`, `regions[] {region, name, x, y, w, h, screen, space, occupant?, window?, iou, fits}` — what sits in each region now, plus `redirected[]` when the last apply had to stand in for a missing display |
| `screens` | | `screens[] {index, name, persistentID, main, builtin, x, y, w, h, spaces, currentSpace}`; `persistentID` (`<vendor>-<model>-<serial>`, hex) is what loadouts pin displays to |
| `spaces` | `screen=<ref>` (optional) | desktop count, current desktop, which Mission Control shortcuts are enabled, `privateAPI` |
| `panels` | | `panels[] {id, title, visible}` — MacHUD's own windows (`web:<url>`), `menubar` and `tooldock`, then sibling apps' panels with `app`, `panel` (the app's own id), `health`, `cooperative`, `mode`, `badge`/`status` when the app reports them, `frames[] {x, y, w, h}` (its on-screen windows on any layer, largest first, parked ones included, its widgets left out), and for a visible panel MacHUD showed, `onScreen` plus `elsewhere` (`"another desktop"` or `"off screen"`) when it is not (see Show verification). External ids are `<app bundle id>/<panel id>` |
| `apps` | | MacHUD-aware apps found by manifest: `apps[] {id, name, bundle, socket, health, running, reachable, autoLaunch, launchAttempts, panels[], widgets[], manifest, lastError?, duplicates?, outdated?, outdatedReason?, newerCopy?, newerCopyVersion?, newerCopyBuilt?, contract?}` (`panels` are the full ids of its hover and windowed panels, `widgets` the ids of the widget types it serves, `manifest` the app's `machud.json` as MacHUD read it, each panel's `verbs` and `capabilities` included; `autoLaunch` is also true for an app with widgets placed, see Desktop widgets), plus `known[]` (announced bundles), `failures[]` for unreadable manifests and `duplicates {id: [bundle]}` for ids declared by several bundles. `health` is `running` (subscribed), `socketUnreachable`, `launching`, `notRunning` or `notInstalled`. A running app also has `outdated`: the bundle it runs from is newer than the process (rebuilt after the process started, or a different `CFBundleShortVersionString` than its `hello` reported), so a relaunch picks something up; `outdatedReason` says which. `newerCopy` (with `newerCopyVersion` and `newerCopyBuilt`) names another bundle declaring the same id whose build is newer than the one running, for information only: a relaunch restarts the bundle the app runs from and never switches copies. Once it answered `hello` it also has `contract {app, machud, older}` (the HUDKit contracts as `major.minor`; `older` when the app's is behind MacHUD's; MacHUD still talks to it) |
| `menu` | | the loadout wheel as a tree: `tree[]` of top petals, each node `{id, path, name, kind, hint, angle, radius, x, y, row?, digit?, icons?, hotkey?}` with `children[]` (a petal that unfolds more) or, for a leaf, `action`. `path` is the node's ids joined by `/` (`loadouts/Messaging/apply`; a loadout's id is its name, which may itself hold a `/`); `kind` is `loadouts` (Apply Loadout), `loadout`, `capture`, `park`, `widgets` or `action`; `action` is `preview`, `apply`, `clearAndApply`, `captureScreen`, `captureAllScreens`, `drawLayout`, `park`, `restore`, `revealWidgets`, `lowerWidgets`, `editWidgets` or `finishEditingWidgets`; `hint` is what the line under the wheel says while the node is highlighted (what letting go does, or where to go on from a petal with children); `angle` (radians clockwise from straight up) and `radius` (points) are one point from the centre: for a top petal or a loadout, its direction and where its word is anchored on it, the same each time the wheel opens with the same petals; for an action, which sits beside its branch rather than on a direction, the middle of its word; `x` and `y` (points from the centre, y up) are the middle of the node's word, where pointing picks it; a loadout's `row` (1 the innermost) is the row it sits on: loadouts fan out in the top sector between Widgets and Capture, at most 60° either side of straight up, five on the first row (straight up, then 30° and 60° right and left), four on the next (15° and 45°), alternating outward; every place is the same size (the widest name it takes, on one line, with its icon row) whatever the name in it, so each new loadout takes the next place and the others never move, not in `angle`, `row` or `radius`; `digit` (1 to 9) picks it among its siblings; `icons` counts the icons drawn by it. Also `deadZone` (points), `visible`, and while it is shown `center` and the current `selection` (`{kind: action|branch, path, name, hint}`, or `{kind: cancel, hint}`). The top petals are Apply Loadout (up), Capture (right), Park (down) and, while any app serves widgets, Widgets (left). Apply Loadout holds the loadouts offered, each with Preview / Apply / Clear + Apply (an action sits as a leaf just beyond its branch's word: above a loadout, or above it flush with its outer side at a row's edge; beside Capture and Widgets; below Park); Capture holds This screen / Draw layout, with All screens between them while multi-desktop loadouts are on; Park holds Park / Restore, whose hints name the focused window and the parked ones; Widgets holds Reveal (Lower while the widgets are revealed) / Edit (Done while they are being edited). The top petals' and actions' radii depend on their words, the loadouts' on their places alone; a loadout's name is fitted to one line of its place. On a screen too small for a wheel of four full rows every radius is smaller, by the same amount however many loadouts there are (while the wheel is hidden they are its full size) |

## Layouts and loadouts

A loadout is one screen: `capture` saves the display under the pointer, on the desktop showing,
and `apply` arranges the display under the pointer (or `screen=`), on the desktop showing.
Loadouts that span several desktops or displays are experimental and off by default; the
setting and everything it turns on are under [Multi-desktop loadouts
(experimental)](#multi-desktop-loadouts-experimental). The rows below are the one-screen forms.

| Command | Args | Effect |
| --- | --- | --- |
| `select-layout` | `name` | make a layout the active one (used for Shift-drag snapping and `status`) |
| `edit` | `loadout=<name>` or `new=1` (optional) | open the visual layout editor (a drag never opens it; with no layout, Shift-drag offers it in a toast); `loadout` opens it on that loadout's layout with the loadout selected, `new=1` on a blank layout to draw |
| `loadouts rename` | `name`, `to` | rename a loadout. The layouts a capture made for it alone (hidden ones no other loadout uses, named `<name>`, `<name> · <display>`, …) are renamed with it, and `startupLoadout` follows. Returns `loadout`, `renamedLayouts {old: new}` |
| `loadouts duplicate` | `name`, `to` (optional, default `<name> copy`) | copy a loadout. The layouts it owns are copied too (new names, new region ids) so the two can be edited apart; shared layouts stay shared. The copy has no hotkey. Returns `loadout`, `addedLayouts[]` |
| `loadouts delete` | `name` | delete a loadout and the hidden layouts it owns; clears `startupLoadout` if it was this one. Returns `removedLayouts[]` |
| `loadouts startup` | `name` (omit, or `name=none`, to clear) | set `startupLoadout`, the loadout applied at launch |
| `reload` | | re-read `~/.config/machud/layouts.json` |
| `apply` | `loadout`, `clear=1`, `screen=<ref>` (optional) | launch/find each occupant and place it in its region; with `clear`, first minimise the other windows showing on that screen and close the web windows MacHUD opened that the loadout does not want; then the loadout's `hud` part, if any (see HUD loadouts). `screen` picks the display (default: under the mouse; one that matches no display is an error). One loadout is applied at a time: while one is being applied, another `apply` (from any surface, the startup loadout or a display change) is refused at once with `error` "<name> is still being applied", never queued. The loadout's HUD part gets 30 s; a sibling that has not answered by then is reported as `no answer in time`. Returns `placed[]`, `failed{}`, `cleared`, `hud {dock?, apps {id: "applied" or why not}}`, and `slots[]`: the plan step per slot plus `result` (`placed`/`failed`), `error`, and `actual` {x, y, w, h} when the app kept a different frame. See [Placement plan](#placement-plan) |
| `apply` | `loadout`, `plan=1` (+ optional `screen`) | **dry run**: `plan[]` of `{slot, region, occupant, action, from?, to, reason, window?}` without moving anything, plus `policy` (`oneScreen`) and `failed{}` for missing layouts and regions. Refused like `apply` |
| `preview` | `loadout` (default: the active one), `action=show\|apply\|cancel` | draw the plan on screen (regions coloured by action, Apply / Cancel); `apply` / `cancel` answer it. Returns `visible`, `loadout`. Refused like `apply` |
| `capture` | `name`, optional `screen=<ref>` | **derive a layout from the windows on that screen** (the display under the pointer unless `screen` says otherwise, on the desktop showing; one region per window at the window's exact frame, stacked windows included) and a loadout of the same name that fills it; both are saved and the layout becomes active. Regions of an existing layout with that name are reused where they still match, so editor tweaks survive a recapture. Returns `layout`, `regions`, `slots`, `screen`, `screens[] {screen, layout, regions, slots}`, `loadout` |
| `capture` | `name`, `layout=<name>` (+ optional `screen`) | fill only: snapshot which window sits in each region of an existing layout, without touching its regions |
| `capture` | `name`, `screens=…` or `desktops=…` | the multi-desktop forms, refused unless multi-desktop loadouts are on (see [Multi-desktop loadouts (experimental)](#multi-desktop-loadouts-experimental)) |
| `capture` | `name`, `hud=only` | **the HUD only**: the tool dock's position and every running sibling's panels into the loadout `name` (created with no layout or slots if it does not exist; an existing one keeps its windows). Returns `loadout` |
| `capture` | `name`, a form above plus `hud=1` | the windows as above, then the HUD added to the same loadout; the reply also carries `hud`. Re-capturing windows without `hud=` keeps a loadout's existing `hud` |
| `spaces` | `action=switch`, `n=<desktop>`, `screen=<ref>` (optional) | multi-desktop loadouts only (see [Multi-desktop loadouts (experimental)](#multi-desktop-loadouts-experimental)) |
| `clear` | `screen=<ref>` (optional) | minimise the windows showing on one screen, the display under the pointer (or `screen`; one that matches no display is an error), except MacHUD's own, running sibling apps' (external panels) and hidden apps'; windows on its other desktops and on other displays stay. It is the set `apply … clear=1` clears for that screen, and it also closes the web windows MacHUD opened. Returns `cleared` and `screen`. With multi-desktop loadouts on and no `screen`, it reaches every window on every desktop (see [Multi-desktop loadouts (experimental)](#multi-desktop-loadouts-experimental)) |
| `restore` | | un-minimise everything the last `clear` (or `apply … clear=1`) minimised, whichever mode; returns `restored` |
| `place` | `window` (CGWindow number from `windows`), `region` (region id, name, or index) | move one window into one region |
| `radial` | `action=show\|hide\|cancel\|select\|commit\|dismiss`, `x`, `y`, `summon=1` (with `show`), `path` (with `select`) | drive the loadout wheel without the hotkey. `show` opens the wheel in the middle of the screen the pointer is on (with `x` and `y`, the screen holding that point), lower only as far as its rows of loadouts need the room, at the screen's size for the wheel (chosen for the screen, never for how many loadouts there are). Without `x` and `y` it moves the pointer to the wheel's centre, as the hotkey does; with them it leaves the pointer alone. Either way it opens on the top petals with nothing lit until the pointer moves a few points or a `select` (or a digit) picks one. `select path=loadouts/Messaging/apply` highlights that node as if the pointer had reached it, unfolding the petals along the way; it holds until the pointer leaves the dead zone, and is refused when the wheel is not showing or the tree has no such path. `commit` does what letting go of the hotkey does: the highlighted action, or cancel on a petal with children or on nothing. `show summon=1` opens it as holding the hotkey does, with the HUD summon (below); without it the wheel summons nothing. `hide` closes it as a cancel does for the summon (it stays up); `dismiss` ends a summon. The reply is `menu`'s object for the wheel as it is after the action, with `center` and the last `selection` even once it is hidden or committed (a `menu` reply for a hidden wheel has neither), and `summon {active, phase: idle\|wheel\|held, raisedWidgets?}` |

Screen references (`<ref>` above): a display name (`"DELL S2722QC"`), `main`, `builtin`, or an
index into the display list.

When the set of attached displays changes (debounced 1 s; resolution and arrangement changes
do not count), the dock and widgets adapt, and windows are left alone by default. Enable
`machud settings set askToReapplyOnDisplayChange=true` (Settings → MacHUD → Layout →
**Ask to reapply loadout when displays change**) to receive a popup for the active loadout.
**Leave Windows As They Are** is the default; **Reapply Loadout** applies without `clear`.
The screen under the pointer when the prompt appears is kept as the target for single-screen
loadouts, even if the pointer moves before answering. A display or loadout change, editing
the saved configuration, starting another apply, or disabling the setting invalidates the prompt.
An isolated instance never offers this prompt unless `MACHUD_APPLY_STARTUP=1`.

| Command | Args | Effect |
| --- | --- | --- |
| `display-reapply` | `status` (default) | `{ok, pending}`: null without a prompt, else `{id, loadout, screen, screenID}` |
| `display-reapply` | `accept id=<prompt id>` / `dismiss id=<prompt id>` | the same decision as the popup; requires the current prompt's id, and acceptance checks the loadout and attached displays again. `{ok, reapplying}` when handled; stale or missing ids return `{ok: false, error}` |

### HUD summon

Holding the wheel's hotkey (or `radial show summon=1`) summons the HUD (`HUDSummon`): as the wheel
opens, the tool dock shows on the wheel's display even while `toolDock.enabled` is off or it is
auto-hidden (`tooldock state` says `summoned: true`; a dock with no buttons shows nothing), and the
desktop widgets are revealed as `widgets reveal` does, unless they already were. No setting
changes, and the dock registry keeps the dock the settings place. While the wheel is open the
dock's hover buttons open nothing.

- Let go on an action: the dock goes back to what its settings say (hidden, or tucked away again)
  and the widgets are lowered if the summon raised them and nothing else changed them since. For
  Capture, Draw layout, Preview and Park that happens first, so the action sees the desktop as it
  is; Apply and the Widgets actions run first and the putting back follows on the main queue's
  next turn. Widgets › Reveal and Lower set the widgets themselves, so the summon leaves them;
  Widgets › Edit is on before the summon's raising is lowered, so they stay up while editing.
- Let go on nothing (the centre, Esc, a petal with children, `radial hide`): the wheel goes and,
  when something is up (the dock showing for the summon, or widgets it raised), the dock and
  widgets stay (`phase: held`); with nothing up the summon ends. Esc (a hotkey of its own while
  held, so it needs no Accessibility and the app in front does not get it; never taken by an
  instance with `MACHUD_NO_HOTKEYS`), a click away, a tap of the wheel's hotkey (which then opens
  the search bar), a loadout being applied (by any means) or `radial dismiss` put them back. A
  click does not count as away on the dock or the panels open from it, on a widget above the
  windows (revealed, being edited, or on the floating layer), in any window of those panels' apps
  or of an app with a widget above the windows (their menus and popovers, but also their other
  windows), while one of the dock's own menus is open, or in a MacHUD menu. The window under the
  click is read from the window list only when the click is not on the dock, a panel or a widget.
  The summon also ends when nothing of it is left up: the dock losing its last button, or the
  widgets it raised changed by someone else, with the dock not showing for it.
  Any wheel opening over a held summon, by the hotkey or `radial show`, carries it on.
- `tooldock show|hide|toggle`, ⌃⌥D and the menus' Show Tool Dock end the dock's part of a summon,
  and the summon ends with it when it had not raised the widgets (or someone changed them since).
  `toggle` and ⌃⌥D flip what is on screen: a summoned dock is hidden and `toolDock.enabled` set
  off, which turns off a dock that was on and only summoned out of auto-hide.
- Layers: the wheel's scrim dims the screen's visible frame at `.floating` − 1, under the dock
  (`.floating` + 1), the raised widgets and the siblings' panels (`.floating`), and the menu bar and
  system Dock at the wheel's level just under it; the wheel (`.screenSaver`) is above everything.

## Placement plan

Every apply first decides each slot (the same decisions `apply … plan=1` returns
and the preview draws). `action` is one of:

| action | meaning |
| --- | --- |
| `stay` | the window is already in its region |
| `resize` | same display and desktop: moved/resized in place (or restored from the Dock) |
| `move` | on another display's showing desktop: moved across |
| `switchSpace` | a desktop is switched first: to fetch a window that is only on another desktop (below); with multi-desktop loadouts on, also the slot's own `space` or (`bring`) the desktop the window is on |
| `launch` | no usable window: launch the app, ask it for a window, or open a second one |
| `leave` | left on its desktop (`spaces.policy: "leave"`, multi-desktop loadouts on) |
| `cannot` | not placeable; `reason` says why (not installed, single-window app on another desktop, …) |

`from` / `to` are `{screen, space, frame {x, y, w, h}}`; `space` is the 1-based
desktop on that display. The window used is the one on the target display's
showing desktop, else on another display, else a minimised one, else one on a hidden
desktop (with multi-desktop loadouts on, one on the slot's own desktop comes before the one on
another display).

The plan's `policy` is `oneScreen`: a slot's `space` is not read, and neither is
`spaces.policy` (both belong to [multi-desktop loadouts](#multi-desktop-loadouts-experimental)).
A window showing on another display is moved over, and a minimised one restored. A hidden (⌘H)
app's windows are not on another desktop: they are unhidden where they are (which does not
bring the app forward) and placed, with `unhide it` in the step's reason.

An app whose only window is on a desktop that is not showing gets a new window here when it can
open one, and the window on the other desktop stays where it is. A single-window app's window is
fetched instead (`switchSpace`, with the reason saying which desktop is shown and how the window
comes over); this is the one time an apply switches desktops with multi-desktop loadouts off.
When it cannot be fetched (one display, the Mission Control shortcuts that would reach its
desktop are off, the switch fails), its slot reports `cannot`, naming the app, saying it is on
another desktop and why; the plan says so before anything moves. A web page whose window MacHUD
opened is on another desktop gets a new window here, not that one.

Whether an app can open another window: browsers can, except Arc, which opens a new window on its
own desktop rather than the one showing (an Arc window, or a page in Arc, is fetched); any other app can when its menus hold an
enabled item titled "New Window" or "New <something> Window" ("New Finder Window", Mail's "New
Viewer Window"; a private or incognito one only when there is no other), in a menu or one submenu
down (Xcode's File › New › Window counts as "New Window"; the Window menu's list of open windows
is not read), and MacHUD presses that item whatever its shortcut. ⌘N is never pressed (in Notes or Mail it makes a note or a message); an app with no
window at all is asked to reopen, which shows a document app's window. Titles are matched in
English: under another system language no item matches, so the app counts as single-window and
its window is fetched. Apps without one (Messages, Signal, Notes, …) and Arc are single-window.
A new window MacHUD asked for that opens on another desktop all the same is left there (MacHUD
leaves it open), and the slot says so.

An app whose windows are all on other desktops and that would not open a window without being
brought forward is not brought forward (that would show its desktop): its New Window item is
asked again each poll, and at the placement deadline its step becomes `cannot`, saying why.

A fetch shows the window's desktop on its display, moves the window to the target display (it
joins that display's showing desktop) and switches back. When the window is on the target
display itself it is parked on another display while that one switches back, then moved home;
with a single display macOS 26 offers no way across. Which desktop every display shows is noted
before the first keystroke (nothing starts when the window's display cannot say), and every
display is switched back to it whatever happens, a step failing or a switch stopping part-way
included (a second pass follows when any display still differs, and every display is read again
before the answer). When a display cannot be switched back the slot fails saying where it was
left ("left on desktop 2 of DELL"), and the slots still to be placed on that screen are not
placed. The fetches of one screen get 30 s together; one that has not started by then is not
fetched (a new window when the app can open one, else `cannot`).

Desktop switching drives the Mission Control shortcuts ("Switch to Desktop N",
else "Move left/right a space"); if both are disabled the slot fails with
`spacesShortcutDisabled`. When the system ignores the typed keystroke, System Events types
it, only if MacHUD may already control System Events (see `permissions`): MacHUD never asks
in the middle of an apply, and fails with `automationNotAsked` (or `automationDenied`)
instead. A switch waits for System Events to finish typing before anything else switches.

The apply toast lists every move, desktop switch and launch with its reason, every
failure, and windows that kept their own size. `docs/PLACEMENT.md` has the full
decision table.

Occupant JSON (inside `slots[].occupant`):

```json
{"kind": "app",   "bundleID": "com.apple.Safari", "titleMatch": "GitHub"}   // titleMatch optional regex
{"kind": "web",   "url": "https://example.com", "host": "chromeApp"}       // or "arc", "safari", "builtin"
{"kind": "panel", "id": "tooldock"}                                         // the tool dock: moves to the position nearest the region
{"kind": "panel", "id": "xyz.viawormhole.wormhole/portal"}                  // a sibling app's panel; "portal" alone works when unambiguous
```

A sibling app's panel is launched if needed, then placed with `panel frame` over
its socket when the app is reachable and its manifest allows `frame`; otherwise
its window is moved by Accessibility (found by the panel's title, else the app's
main window).

## Multi-desktop loadouts (experimental)

A loadout is one screen. Loadouts that span several displays or desktops (per-display
`screens[]`, or a slot that names a desktop), and what exists only for them, are experimental:
they work only while `experimental.multiDesktopLoadouts` is on (MacHUD's settings, Experimental,
**Multi-desktop loadouts**, or `settings set experimental.multiDesktopLoadouts=true`). It is off
by default and takes effect at once. It turns on:

- loadouts with per-display assignments (`screens[]`) and slots bound to a desktop (`space`);
- `capture` of every display (`screens=all`), a walk of desktops (`desktops=`) and a layout per
  display (`screens=<layout>@<ref>`), and the capture sheet's and the wheel's matching controls;
- `spaces action=switch`;
- `spaces.policy` in layouts.json, for a window that is only on a desktop that is not showing;
- `experimental.spacesPrivateAPI` in layouts.json;
- the desktop strip in the settings window's Loadouts tab and the preview's "Other desktops" map.

While it is off:

- `loadouts` lists only the one-screen loadouts and counts the others in `heldBack`, with
  `heldBackNote` saying why. Nothing is converted or deleted: turning the setting on brings them
  back. `loadouts startup` refuses one; `rename`, `duplicate` and `delete` still act on it by
  name.
- `apply` (and `plan=1`, and the preview) refuses a spanning loadout by name before anything
  moves, saying how to turn the setting on (`ok: false` and `error`). The startup loadout and
  a display change do not run one either; the startup refusal is shown in a toast and no
  display-change prompt is offered for a held-back loadout.
- `spaces.policy` is not read, and `apply` switches desktops only to fetch the window of an app
  that has a single window and cannot open another (see [Placement plan](#placement-plan)).
- `capture` takes one display, on the desktop showing: the default form, `screen=`, `layout=`
  and `hud=only` work as described; `screens=all`, `desktops=` and `screens=<layout>@<ref>`
  answer `ok: false` with an `error` naming the setting. So does any capture, `hud=only`
  included, into the name of a hidden loadout, which it would replace unseen. `spaces
  action=switch` is refused too; `spaces`, `screens` and `status` still report the desktops.
- `edit loadout=` and `preview loadout=` refuse a spanning loadout as `apply` does.
- `clear` takes one screen, as `apply … clear=1` does, instead of every desktop.

### While it is on

Multi-screen loadouts carry `screens[]` instead of (or as well as) the single
`layout` + `slots` pair, and any slot may name a desktop:

```json
{"name": "Studio", "layout": "Thirds", "slots": [], "whenScreenMissing": "desktop",
 "screens": [
   {"screen": {"main": true},    "layout": "Thirds", "slots": [{"regionID": "…", "space": 2, "occupant": {…}}]},
   {"screen": {"name": "DELL S2722QC"}, "layout": "Thirds · DELL S2722QC", "space": 3,
    "fallback": {"screen": {"builtin": true}, "space": 1}, "slots": [{"regionID": "…", "occupant": {…}}]},
   {"screen": {"builtin": true}, "layout": "Full",   "slots": [{"regionID": "…", "occupant": {…}}]}
 ]}
```

An assignment's `space` is the desktop the whole assignment belongs to (what a
capture that walked the desktops writes); a slot's own `space` wins over it.

In loadouts a display can also be pinned: `{"display": "10ac-a0b4-4c4a3134", "name":
"DELL S2722QC"}` matches the physical display by `persistentID` (see `screens`),
then by exact name, but never a different panel of the same model. Captures write
this form for external displays, and existing `{"name": …}` references are pinned
automatically (on load and whenever displays change) for displays that are
attached and unambiguous; `main`, `builtin` and `index` stay roles.

`apply` with `clear` minimises the other windows showing on each screen the loadout covers, on
each desktop it visits, and answers `redirected[]` when a display was missing (below). `clear`
without `screen` minimises every user window on every desktop. `edit
loadout=` on a per-display loadout opens the layout of the display under the mouse.

Capture forms:

| Command | Args | Effect |
| --- | --- | --- |
| `capture` | `name`, `screens=all`, optional `desktops=…` | **derive a layout per display** (and per desktop) from the windows on it: one `ScreenAssignment` per attached display, each with its own layout named `<name> · <display>` (`· Desktop N` when desktops are walked), on that display's current desktop. `desktops=1,3` walks those desktops on every display, `desktops=main:1,2;builtin:1` per display; the desktop that was showing is restored afterwards. A window seen on several desktops (an "all desktops" app) is captured once, on the first desktop it was seen on. Returns `layout`, `regions`, `slots`, `screens[] {screen, layout, regions, slots, space?}`, `loadout` |
| `capture` | `name`, `desktops=…` (+ optional `screen`) | the same walk on one display |
| `capture` | `name`, `screens=<layout>@<ref>,<layout>@<ref>` | fill only, one existing layout per display |
| `spaces` | `action=switch`, `n=<desktop>`, `screen=<ref>` (optional) | switch that display to desktop `n` via the Mission Control shortcuts |

### Missing displays

An assignment whose display is not attached is not lost. `whenScreenMissing`
(on the loadout, default `desktop`) decides:

- `desktop` — it is redirected to its own `fallback` if it has one, otherwise to
  the main display, on the lowest desktop no attached assignment is using
  (allocated in assignment order). Fraction rects scale to the new display on
  their own. If that display has too few desktops the assignment fails with
  `needsDesktops: <n>` ("add N desktops in Mission Control, or set a fallback").
- `skip` — the assignment is left out and reported as `screenMissing`.

`apply` (and `status` after it) reports what happened in `redirected[]`:

```json
{"redirected": [{"screen": "DELL S2722QC", "toScreen": "Built-in Retina Display",
                 "toSpace": 2, "reason": "redirected"}]}
```

`reason` is `redirected`, `screenMissing` or `needsDesktops` (which also carries
`needsDesktops`). The two failing kinds also appear in `failed` under
`screen:<ref>`. The apply toast shows the same lines.

### spaces.policy

While multi-desktop loadouts are on, `spaces.policy` in layouts.json decides what happens to a
window that is only on a desktop that is not showing (the plan's `policy` is then its value,
`bring` by default). Desktop switching is the one in [Placement plan](#placement-plan); a fetch
works as described there, for any app rather than only a single-window one.

- `bring` (default): fetch the window. With a single display macOS 26 offers no way across, so
  it falls back to `launchNew`. A fetch that has not started within the screen's 30 s is
  not made (`launchNew` when the app can, else `cannot`).
- `launchNew`: leave it, and open a new window here without activating the app:
  browsers by Apple event, other apps through their New Window item (see Placement plan).
  Apps without one (Messages, Signal, Notes, Arc, …) report `cannot`.
- `leave`: report `leave`.

## Panels

| Command | Args | Effect |
| --- | --- | --- |
| `panel` | `id`, `action=show\|hide\|toggle\|frame\|mode` (or the bare verb: `panel show id=tooldock`); `frame` takes `x y w h`, `mode` takes `mode=compact\|full\|parked` plus optional `edge=left\|right\|top\|bottom` and `peek=` | show/hide/place a panel, MacHUD's own or a sibling app's (forwarded to its socket, launching the app first if needed). Returns `visible`, `mode`; for a sibling these are the last reported state, and the change arrives as a `state` event. No action toggles. `mode parked` hands MacHUD's own panels to the parking controller (orb and hover reveal, id `panel:<id>`; nearest edge unless `edge=`); `full`/`compact` bring them back (they have no compact form). A sibling's panel is tracked the same way when its window can be found through Accessibility, otherwise the app parks itself |

ffmpeg and ImageMagick presets and the dev servers list are the sibling apps ffmpegHUD,
magickHUD and serversHUD, not MacHUD panels.

## Search bar

A keyboard-first bar for launching apps, running family app commands, finding files, opening
results from running apps, and applying loadouts. A quick tap of the wheel's hotkey
(`hotkeys.loadoutMenu`, within `hotkeys.tapMilliseconds`) opens it, as do its own hotkey
(`hotkeys.search`, off unless set; it also closes the open bar) and `search show`. It opens
centred on the screen with the pointer, with its field focused, without making MacHUD the active
app (the app you were in stays frontmost), and closes on Esc, when it loses the keyboard, and
before a row runs.

| Command | Args | Effect |
| --- | --- | --- |
| `search` (or `search state`) | | `visible`, `query` |
| `search show` | `query=`, `mode=` (optional) | opens the bar with that text typed (empty without it); answers like `state` |
| `search hide` | | closes it |
| `search query` | `text=`, optional `mode=`, `files=0`, `excerpts=1` | the bar untouched: `query` and `results[] {rank, kind, id, title, subtitle, score, kindLabel?, shortcut?, image?}`, ranked as the bar would list them. `kind` is `app` (`id` the bundle path), `command` (`id` `<app id>/<command id>`), `loadout` (`id` the name), `appResult` (`id` `<app id>/<result id>`) or `file` (`id` the path). Waits up to 2 s for running apps and Spotlight; one that has not answered by then is left out. `files=0` skips Spotlight |
| `search preview` / `search copy` | `id=` (optional expected path) | toggle Quick Look or copy the selected file URL in the visible bar. A stale selection fails. State includes `selectedFile` when selected and `preview` |
| `search expand` | `id=` (optional) | hand off the visible query to Sift, launching it on demand when supported |
| `search index` | optional `op=`, `path=`, `confirm=1` | [Experimental semantic search](#experimental-semantic-search) status and controls |
| `search sources` / `search roots` | | Returns `enabled`, canonical folder paths in `roots` and currently ineligible folders in `unavailable` |
| `search roots` | One of `add=/absolute/path`, `remove=/canonical/path`, `enabled=0` or `enabled=1` | Adding a readable local folder enables document search. Disabling retains the list. Removing the last folder stops document search |
| `search snapshot` | `path=<png>`, optional `query=` (defaults to the bar), `mode=`, `excerpts=1` | renders the bar with that query's results to a PNG, offscreen (a dark stand-in for the glass); answers `path`, `query`, `results` |

### Searching inside documents

Document search starts off. Choose folders in Settings → Search or use `search roots`.
MacHUD uses Spotlight's existing index. The following examples assume an enabled folder.

```sh
machud search sources
machud search query mode=content text='INV-4815' excerpts=1
machud search show query='in: rental agreement'
machud search query mode=name text='in: progress'
```

| Prefix | Explicit mode | Sources |
| --- | --- | --- |
| None or `mixed:` | `mixed` | The usual launcher, including running apps, plus document text once the filename lookup finishes and typing pauses for 300 ms (at least three characters) |
| `name:` | `name` | Home-folder filenames only, at least two characters |
| `in:` | `content` | Spotlight text in enabled folders only, at least one character |
| `meaning:` | `meaning` | [Experimental semantic search](#experimental-semantic-search) in separately chosen folders |

An explicit mode treats the supplied text literally, including leading prefixes. The file-only
modes skip app providers and reject `files=0`. Ordinary mixed queries still go to running
search providers. In mixed results, names take priority and content fills unused file slots.
One path can match both. Moving to a file pins its selection while results arrive.

Spotlight file rows have `matchedBy` containing `name`, `content` or both. By default the socket and
offscreen PNG omit passages and page numbers. With `excerpts=1` a verified match can add
`excerpt` and a one-based PDF `location.page`. The bar shows local excerpts automatically.
MacHUD looks for a literal occurrence in the first MiB of UTF-8 text, Markdown, CSV or log
files and the first 24 pages of unlocked PDFs up to 16 MiB. Spotlight may match terms
separately or return paths for other formats. An indexed hit alone does not verify a phrase.
Scanned pages require existing indexed text. Spotlight mode performs no OCR or background indexing.

The `content` field of `search query` is `skipped`, `complete`, `timeout`, `unavailable` or
`changed` (scope changed). A timeout can include partial
results: files where a word starts with the text are found first, matches inside words can be missing. A completed query with no
hits cannot distinguish an unindexed folder from a folder with no matches. Folder availability
checks local readability, not index coverage. Document search excludes hidden paths,
`~/Library`, app contents, `node_modules`, links out of scope and undownloaded placeholders.
A failed configuration load or save suspends document access until a valid configuration loads.

### Experimental semantic search

Semantic Search starts off and requires Apple silicon. In **Settings → Search → Experimental**,
turn on **Semantic Search**, choose **Download · 874 MB**, then **Add Folder…** and
**Build Index**. The download and indexing are separate actions. The first query can take
several seconds. **Try Semantic Search** opens the bar with `meaning:` ready for a description.

Try `meaning: payment failed` for a screenshot of a declined transaction. Press ⌘Y to check
a possible match. Related results can be wrong even when they look convincing. A single
token containing digits, such as `INV-4824`, uses exact keyword matching against the name
or returned text. Use `name:` for filenames and `in:` for Spotlight document text.

MacHUD runs [DigUp](https://github.com/ARahim3/DigUp/releases/tag/v0.6.2) locally on
selected folders. Supported inputs include documents, screenshots, images, audio and video.
The private index contains file paths, extracted text and vectors. Select only folders you
want processed. **Refresh Index** picks up changes. Pausing stops work until you resume.
Turning the feature off keeps the model and index. Removing a folder clears the shared
index, so build it again for remaining folders. Deleting the index or removing the model
leaves source files alone.

```sh
machud search index
machud search index op=enable
machud search index op=download
# Wait for installed=true before starting a build.
machud search index op=add path="$HOME/Documents/Receipts"
machud search index op=refresh
# Wait for status=ready before querying.
machud search query mode=meaning text='payment failed'
```

| `search index op=` | Effect |
| --- | --- |
| `status` (default) | Read state without starting a helper |
| `enable`, `disable` | Set consent. Disabling cancels a download and stops active work |
| `download`, `cancel` | Fetch and verify the helper and model, or cancel the active transfer |
| `add`, `remove` | Set `path=` to an absolute local folder. Use its canonical path for removal. Roots must be disjoint. Removing a root deletes the shared index |
| `refresh`, `pause`, `resume` | Build or update the index, stop a build, or continue it |
| `rebuild`, `purge`, `uninstall` | Require `confirm=1`. Rebuild replaces the index, purge deletes it, uninstall also removes the helper and model and disables search |

Poll `search index` while `work` is present. Acceptance of a long operation does not
guarantee completion. Check `error` and `removalPending`. Responses include `supported`,
`enabled`, `installed`, `roots`, `paused`, `running`, `warm`, `downloadBytes`, `indexBytes`,
`files`, `indexed`, optional fractional `progress` and last successful `updated` (Unix seconds).
The `status` field is `unsupported`, `disabled`, `busy`, `download`, `folders`, `unindexed`,
`paused` or `ready`.

A `meaning:` query skips all ordinary providers. The `semantic` field reports a setup state,
`complete`, `empty`, `warming`, `timeout`, `changed` or `unavailable`. Retry `warming` after
the two-second socket budget expires. Rows identify `meaning` or `identifier` in `matchedBy`.
No excerpt is exposed even with `excerpts=1`.

### Search rows

Rows have an icon or thumbnail, a title, a subtitle and a kind.

- **Apps**: the `.app` bundles in /Applications, /System/Applications and ~/Applications and
  their subfolders, plus the apps Spotlight finds in your home folder (not in ~/Library, hidden
  folders or `node_modules`) and Xcode's Developer/Applications. Several copies of an app
  outside the app folders (build folders) show as one row: the one you launch most. The index
  is rebuilt in the background when the bar opens and it is over a minute old; a Spotlight
  listing that takes over 10 s is stopped, and the apps found before stay.
- **Commands**: every usable command with `palette: true` from every discovered sibling app's
  manifest (`machud.json`), mixed directly into results with no prefix mode, matching on title,
  app name and `keywords`. Each row shows the app's icon and effective shortcut. Running an
  `input` command switches the bar into an inline argument field (title chip and placeholder);
  running a `confirm` command asks inline before executing. Running a command yields activation
  (`NSApp.yieldActivation(to:)`) before writing the request (`origin: .palette`), launching the
  app first if needed.
- **Loadouts** by name: the ones the wheel offers.
- **App results**: queried over the `search` verb (`q=`, `limit=8`) from every **running**
  discovered app whose manifest declares `search`, never launching an app, with a short per-app
  timeout (0.4 s) and at most one in-flight request per app. Rows merge progressively as each app
  answers; rows with `score` (0–1) rank across apps, while rows without `score` preserve the app's
  order. Rows with `image` display a downsampled thumbnail; opening a row yields activation and
  sends `HUDSearchResult.request()`. An isolated instance queries no live apps unless
  `apps.standardDirectories` is `false` or `MACHUD_APP_SEARCH` is set.
- **Files**: Spotlight by every filename term in any order in your home folder (not ~/Library, hidden folders or
  `node_modules`, and not apps), asked once typing pauses for 0.15 s and at least two
  characters are typed. Files you have opened before come first.

Apps, commands, loadouts and app results are ranked together, files below them (at most 8 and 5 rows). A
name matches the query whole, at its start, at a word's start (camel case counts: "hud" in
MacHUD), by its words' initials ("vsc"), with every word of a several-word query at a word's
start, anywhere, or letter by letter in order, best first: tiers 100 points apart, a match
losing at most 50 within its tier (a longer name, a later word, letters further apart). Each
app's launches from the bar lift it by more with every doubling of the count but always by less
than 100 (31 for one launch, 73 for 120), so frequency orders apps within a tier and can pass a weaker match in the next tier
up, never one two tiers up: an exact name beats a part of a name however often that was
launched. Launches are counted in `state/launches.json` beside the config, keyed by the app's
real path. The first time it runs, MacHUD adds the per-app launch counts in Alfred's history
(`~/Library/Application Support/Alfred/Databases/knowledge.alfdb`). Alfred's file is opened
read-only and never written: SQLite copies it into memory as one consistent snapshot, and only a
copy read to the end counts; otherwise, or without Alfred, it tries again next launch. An
isolated instance reads no Alfred history unless `MACHUD_ALFRED_DB` names a database. Apps,
commands and loadouts are listed at once, app results as each app answers and files as Spotlight does; until then
the previous ones that still match stay. The top row is selected unless you moved the
selection. While an input method is composing text, Return, Esc and the arrows are the field's.

| Key | Does |
| --- | --- |
| ↑ ↓ | move the selection |
| Return | app: open it (a running app comes forward); command: run it (or enter inline argument input / inline confirmation); appResult: open it via `HUDSearchResult.request()`; file: open it; loadout: apply |
| ⌘Return | app or file: reveal in Finder |
| Space after navigation / ⌘Y | toggle Quick Look for a file. Arrows follow the selection and Esc closes the preview first |
| ⌘C | copy the selected file for pasting, unless text is selected |
| ⌘O | continue in Sift with a live name query or a snapshot of up to 100 paths when searching contents. Back returns to the prior folder |
| ⌥Return | loadout: preview |
| ⇧Return | loadout: clear this screen and apply |
| ⌘1 to ⌘9 | run that row as Return would |
| Esc | back out of inline input/confirm, or close the bar |

Loadouts apply and preview as from the wheel and the menu (multi-desktop ones only while
[Multi-desktop loadouts](#multi-desktop-loadouts-experimental) is on).

## Shortcuts

MacHUD owns a unified shortcut registry covering its own hotkeys (`machud/loadoutMenu`,
`machud/dock`, `machud/search`, `machud/widgets`, `machud/menuBar`, `machud/loadout:<name>`) and
every usable command declared in every discovered sibling app's manifest (`<app id>/<command id>`).
Per-command overrides live in `layouts.json` under `"shortcuts": {"<app id>/<command id>": {"key", "modifiers"}}`;
`{"key": ""}` disables a shortcut.

| Command | Args | Effect |
| --- | --- | --- |
| `shortcuts` / `shortcuts list` | | returns `hosting` (bool), `hostFile`, and `shortcuts[] {id, owner, appID, appName, commandID, title, help?, trigger, confirm, hasInput, palette, default?, override?, effective?, display, disabled, overridden, status, clash?}`. `status` is `registered`, `preRegistered`, `awaitingAck`, `appManaged`, `clash`, `failed`, `unassigned`, or `hostingOff` |
| `shortcuts set` | `id=<shortcut id>`, plus `hotkey=<chord>` (e.g. `control+option+s`, or empty/`none` to disable), or `key=<key>` + optional `modifiers=<comma-separated>`, or `disable=1` | validates the chord, refuses clashes against any family shortcut or known enabled macOS symbolic hotkey (such as enabled Spotlight ⌘Space), persists the override to `layouts.json`, reconciles registrations, and returns `shortcut`. Carbon succeeds even when an outside app holds a chord, so outside-app clashes are not detected |
| `shortcuts clear` (or `reset`) | `id=<shortcut id>` | removes the override so the manifest or built-in default applies again; returns `shortcut` |

Shortcut handoff (HUDKit contract 0.6):

- MacHUD writes `host.json` (`MACHUD_HOST_FILE` when set) with `"hostsHotkeys": true` before
  registering any app shortcut, and releases active holds, unregisters app shortcuts, and clears
  `hostsHotkeys` before quitting.
- Non-running apps (checked via `NSRunningApplication`) have their shortcuts pre-registered at
  once. Running apps are subscribed with `events=state,widget,hotkeys` before reading `state`
  and `hello`, and their shortcuts are registered only after `hotkeys.hasReleased` is true. If a
  pre-registered app starts and reports no `hotkeys`, MacHUD immediately unregisters its chords
  and lists them as `appManaged`.
- Pressing a shortcut yields activation (`NSApp.yieldActivation(to:)`) right before writing the
  request (after launch if the app was not running).
- Hold commands (`trigger: "hold"`) are delivered only to already-running apps: key down sends
  `phase=press`, key up sends `phase=release` once the press replies or 1 s passes (whichever is
  first), and stopping hosting releases any active hold. If the app is not running at key down,
  MacHUD launches it and sends neither phase.
- A user-bound shortcut on a `confirm` or `input` command opens the search bar directly at that
  command instead of running it silently.

## Menu bar

Hidden Bar-style menu bar management, off until `menuBar.enabled`. MacHUD adds a
separator (│) and an expander (chevron) status item; the user ⌘-drags the items to
hide to the left of the separator. Collapsing stretches the separator to 10 000 pt
so everything left of it is pushed off the menu bar; expanding shrinks it back.

| Command | Args | Effect |
| --- | --- | --- |
| `menubar` | `state` (default) \| `collapse` \| `expand` \| `toggle` \| `peek` \| `enable` \| `disable` (bare verb or `action=`); `peek` takes `seconds=` (default 3) | returns `enabled`, `mode` (`expanded`, `collapsed`, `peeking`), `itemsVisible`, `autoCollapseSeconds`, `autoCollapseIn` (while a countdown runs), `menuOpen`, `hotkey`, `installed`, and when enabled `separatorLeftOfExpander` and `items {separator, expander: {length, visible, frame}}`. Commands other than `state`/`enable` fail with `menu bar management is off` while disabled. `collapse` fails when the separator sits right of the expander (it would hide the expander too) |

Behaviour: hovering the expander for 150 ms peeks; while peeking, the items stay
until the mouse has been outside the menu bar for 600 ms (and at least `seconds`
for a socket `peek`). A click on the expander or the hotkey turns a peek into an
expand, and toggles otherwise; right-click opens the options menu. When expanded
with `autoCollapseSeconds > 0` it collapses after that many seconds with the mouse
outside the menu bar. Nothing collapses on its own while a menu is open (any
pop-up-menu-level window hanging from the top of a screen, found with
`CGWindowListCopyWindowInfo`, which needs no Screen Recording permission).

### Menu bar consolidation

While MacHUD runs, the sibling apps hide their own status items and MacHUD's menu hosts
theirs (on by default; `menuBar.consumeSiblings: false` turns it off, independent of
`menuBar.enabled`). MacHUD's status menu ends with an **Apps** section: a submenu per
discovered app (● running, ○ not) with "Show <App>" (the tool dock's summon), the app's own
status menu fetched live over its socket (`menu`, cached 3 s, prefetched when MacHUD's menu
opens and filled in place if the reply lands while it is open; the app's own Quit item is
dropped), Hide/Park/Reveal, "<App> Settings…", and "Quit <App>" or "Launch <App>". Choosing
one of the app's items sends `menu-invoke id= title=` to it.

How the siblings know: MacHUD writes `~/Library/Application Support/MacHUD/host.json`
(`{pid, bundleID, hostsMenus, hostsHotkeys, updatedAt}`, HUDKit's `HUDMenuHost`) at launch and every 60 s,
rewrites it when `menuBar.consumeSiblings` or shortcut hosting changes, and removes it on quit. Each sibling's `HUDStatusItemPolicy` watches that file and
the pid, so a crashed MacHUD gives the icons back within 5 s. An app can opt out with its
own `menuBar.consumed` setting (see HUDKit's CONVENTIONS "Menu bar consolidation"); its
`hello` reports `statusItem {visible, consumed, host}`.

| Command | Args | Effect |
| --- | --- | --- |
| `menu-host` | | `consumeSiblings`, `file` (the host.json path), `hostsMenus`, `hostsHotkeys`, `published` |
| `apps menu` | `id=<bundle id or name>` | the app's status menu, fetched now: `items[] {id, title, kind, enabled, state, keyEquivalent?, modifiers?, items?}` |
| `apps menu-invoke` | `id=`, `item=<menu item id>`, `title=` (optional guard) | performs the item in the app; returns `item`, `title` |

As a panel: `menubar` appears in `panels`/`state`; `panel mode compact id=menubar`
collapses, `full` expands (`parked` and `frame` are unsupported); `panel show/hide`
enables/disables management. In a loadout, a `{"kind": "panel", "id": "menubar"}`
slot expands the menu bar, or collapses it when the slot is `"mode": "parked"`.

## MacHUD contract

MacHUD also serves the HUDKit contract every MacHUD-aware app implements (see HUDKit's README):

| Command | Args | Returns |
| --- | --- | --- |
| `hello` | | `hudkit` version, `app`, `name`, `panels[] {id, title, symbol, ...}`, `verbs` |
| `state` | | `panels[] {id, visible, mode, badge?, status?}`, sibling panels included |
| `subscribe` | `events=state` (optional) | keeps the connection open and pushes `{"event": "state", "panels": [...]}` lines whenever a panel changes: through the socket, a hotkey, the menu, its close button, or a sibling app's own push |
| `settings` | `get [key=]` / `set k=v ...` / `schema` | MacHUD's own settings: `enabled` (bool), `trigger` (shift/option/control/command/always), `gap` (int), `browser` (bundle id, empty = default), `agentOrbPosition` (floating/notch), `orbsHidden` (bool), `toolDock.enabled`, `toolDock.position`, `toolDock.autoHide`, `toolDock.iconSize` (int, 24 to 96), `toolDock.magnify`, `hotkeys.loadoutMenu`, `hotkeys.dock` and `hotkeys.search` (`control+option+space` form, empty = off; `hotkeys.search` is empty by default and opens or closes the search bar), `hotkeys.tapMilliseconds` (int, 50 to 1000, default 200: the wheel's hotkey let go within this time is a tap: the wheel does not show and the search bar opens), `menuBar.enabled` (bool), `menuBar.autoCollapseSeconds` (int, 0 = never), `menuBar.consumeSiblings` (bool, default true), `experimental.multiDesktopLoadouts` (bool, default false; see [Multi-desktop loadouts (experimental)](#multi-desktop-loadouts-experimental)). `set` validates every value first; `schema` returns the `HUDSettingsSchema` the settings window renders |
| `action` | `name=` | no app-specific actions yet |


| Command | Args | Effect |
| --- | --- | --- |
| `permissions` | `request=1` (optional) | Accessibility and per-app Automation status (`granted`, `denied`, `notAsked`, `notRunning`). `accessibility` is true for any window control grant. `accessibilityScope` is `none`, `selectedApps` or `systemWide`. With `request=1`, MacHUD requests missing permissions, launching System Events if needed and asking for Arc and Safari only when running. Isolated instances only report status. |

On macOS 27.3, a request without window access opens Privacy & Security › System & App
Protection Override. Enable MacHUD there, using + if missing. A grant for selected apps
allows snapping only in those apps. The report reflects access at the time of the call.
Run `machud permissions` again after changing access.

Automation entries appear in System Settings › Privacy & Security › Automation
only after macOS has prompted for that target, so run `machud permissions
request=1` (or the menu bar's Permissions › Request Missing Permissions…) once.

## Sibling apps

MacHUD finds MacHUD-aware apps by their `Contents/Resources/machud.json` in
`/Applications`, `~/Applications` (and one level of subfolders) and
`apps.searchPaths`, plus every bundle in `apps.known` (announced ones), subscribes to
each running one's `state`, `widget` and `hotkeys` events, and registers its hover and windowed panels. Widget
panels are widget types (see Desktop widgets), never panels, and a panel `kind` MacHUD does not
know is skipped (never shown as windowed). An app that serves only widgets is listed, launched,
quit, relaunched and configured like any other, without a tool dock button. It skips its own
manifest.

**New builds appear by themselves.** A bundle is announced with `apps announce` by
HUDKit's `hud-build.sh` right after a build and by the app itself when it launches (HUDKit's
`HUDSocketServer`, off with `HUD_NO_ANNOUNCE=1`), so its tool dock button appears at once,
before it is ever launched. MacHUD also watches `/Applications`, `~/Applications`, every
`apps.searchPaths` directory (for a glob, the directory above its first wildcard) and the
folders holding known bundles, and rescans 1 s after an `.app` appears, goes or is replaced.

**Duplicate ids** (an installed copy and a dev build declaring the same id): the bundle of
the running instance wins, else the most recently modified one (newest of the bundle,
its `Info.plist` and `machud.json`), else the first found. `apps` reports every bundle in
`duplicates {id: [bundle, ...]}` (the one in use first) and on the app as `duplicates[]`.

| Command | Args | Effect |
| --- | --- | --- |
| `apps` | | list (see Discovery) |
| `apps rescan` | | scan again (new builds, changed `apps` config); returns `apps[]` (and `duplicates`). Known bundles that are gone are dropped from `apps.known` (logged, not an error) |
| `apps announce` | `path=<.app>` | register the bundle now, even outside the search paths, and remember it in `apps.known` (deduplicated). It must have `Contents/Resources/machud.json`, else `ok: false`. Returns `id`, `changed` (false when already known and in use: an app's launch announcement is usually a no-op), `bundle` (the bundle in use for that id), `active` (whether it is this one) and `duplicates` when several bundles declare the id. A change pushes a `state` event and rebuilds the tool dock. Announcing MacHUD itself returns `ignored` |
| `apps forget` | `path=<.app>` | drop the bundle from `apps.known` and rescan (it stays only if a search directory finds it); returns `forgotten` and `apps[]` |
| `apps launch` | `id=<bundle id or name>` | launch without activating; resets the relaunch attempt count. `placement`: `pending` (it was started and gets its `apps.<id>.placement` once listening), `none` (no placement configured) or `running` (already up, left where it is) |
| `apps launch-all` | | launch every discovered app that is not running (as `apps launch`); returns `launched {id: placement or error}`, only for the apps it started |
| `apps place` | `id=<bundle id or name>` | apply the app's configured placement now |
| `apps quit` | `id=<bundle id or name>` | `quit` over the app's socket, else a terminate event; returns `wasRunning`. An app quit this way is not relaunched |
| `apps quit-all` | | quit every running (or launching, or unanswering) app as `apps quit` does; answers once all have replied with `quit {id: "quit" or error}` |
| `apps relaunch` | `id=<bundle id or name>` | refuses, leaving the app running, when the bundle it runs from is gone (a build in progress); else quits the app, waits up to 10 s for its process to exit and its termination to be announced (an app that ignores the quit is then force-quit, with 3 s more), launches the bundle it was running from again (as `apps launch`; never another copy declaring the id) and waits up to 10 s for it to listen. Returns `id`, `pid` (the new process), `previousPID`, `health` and `app` (its `apps` row), or `ok: false` with `error`: already relaunching, the bundle is gone, did not quit even when forced, could not launch, or "did not come back" with why (the launch failed, the new process quit, or it was not listening in time). An app that is not running is just launched. The app stays supervised (an `autoLaunch` app is respawned as usual) whatever the outcome |
| `apps relaunch-all` | `outdated=1` (optional) | relaunch every app that is up (running, launching or not answering), or with `outdated=1` only the `outdated` ones, as `apps relaunch` does; answers once each has finished with `relaunched {id: {id, pid, previousPID, health} or {id, previousPID, error}}` |
| `apps menu` / `apps menu-invoke` | `id=`, `item=` | the app's own status menu and performing one of its items (see Menu bar consolidation) |
| `apps perform` | `app=<bundle id or name>`, `verb=<action verb>`, any other `key=value` | sends the app `action name=<verb>` with the other keys (launching it first if it is not running; commands wait for its socket as for `panel show`); returns the app's reply plus `app` (its bundle id), or the app's own `ok: false`. The target is `app=`, not `id=`, so an action's own `id=` passes through; `name`, `app`, `verb` and `action` cannot be passed to the app this way |

Supervision: launches are on demand (`panel show`, a loadout slot, `widgets add`) or at
startup for `apps.autoLaunch` and apps with widgets placed. An `autoLaunch` app that exits unexpectedly is relaunched
after 2 s, then 4 s, and given up on after 3 launches (`lastError: "gave up …"`);
60 s of uptime resets the count. An app that pushed `quitting` before it exited (HUDKit 0.3+:
its own Quit, ⌘Q, the `quit` verb) was quit by the user and is not relaunched, by a crash
relaunch, a rescan or widget keep-running; opening it again supervises it as before. A lost subscription while the process lives is
retried with backoff (0.5 s doubling to 8 s). Commands for an app whose socket is
not up yet are queued for 20 s.

Show verification: an app's `visible: true` is not taken as proof that its panel is on
screen. Half a second after an app accepts a `panel show` (a dock hover or click, a summon,
the menu's Show, `panel show`, a loadout slot), MacHUD looks for one of the app's windows
(normal layer or above) on screen over a display. Not found, the panel is recorded as
`elsewhere: "another desktop"` (a window on a desktop that is not showing) or `"off screen"`
(ordered out, or past every display) in `panels`, and the app's submenu says so. Windows at the
frames of the app's widgets MacHUD placed are not counted (they float while revealed or edited). A tool dock
click or a summon (the menu's Show <App>, `summon`) that missed also shows a toast naming the
fix (Relaunch <App>); a passing hover, `panel show` and a loadout slot only record it. A
parked panel is not checked, and a HUD loadout's panel shows go to the apps directly and are
not verified. An app's own `onActiveSpace` in its show reply is used only when the window
list cannot tell.

Default placement: `apps.<bundle id>.placement` in layouts.json says where MacHUD puts an
app's panel when *it* launches the app (`apps launch`, `autoLaunch`, the menu's Launch):

```json
"apps": {"xyz.machud.sift": {"placement": {"region": "left", "layout": "Halves"}},
         "JER.wormhole": {"placement": {"mode": "parked", "edge": "right", "peek": 12}}}
```

`region` (id or name in `layout`, default the active layout) places it there; without a
region it is parked at `edge` (default left) from the panel's `defaultSize` against that
edge. `"mode": "parked"` with a region parks it from the region. `panel` picks one of the
app's panels (default its first). Loadouts ignore it. `apps` reports `placement` and
`placementResult` (`pending`, `applied` or the error).

Parking: a parked loadout slot (and `park id=<region>`) whose occupant is a sibling panel
that is listening parks over the app's socket: MacHUD sends `panel frame` with the rest
frame, then `panel mode parked edge= peek=`; the orb (and `park reveal`) sends
`panel mode full`. A stopped sibling is launched and placed first, then parked. Parkings of
an app that quits are dropped with their orb.

## Agent sessions

A discovered app may declare HUDKit's `agent-sessions` capability on a panel
(`HUDAgentSessions`): it shows agent sessions and answers `action open-session id=` and a
`sessions` command on its own socket (`../hudkit/docs/CONTRACT.md` § Agent sessions). MacHUD
brokers the capability so a client can ask "who shows agent sessions" instead of naming an app.

| Command | Args | Effect |
| --- | --- | --- |
| `sessions` / `sessions providers` | | every discovered app with a panel declaring `agent-sessions`: `providers[] {app, socket, running}` |
| `sessions open` | `id=<sessionKey>` | forwards `action open-session id=` to the first provider already running, else one whose process is starting, else the first discovered (launching it, as `apps launch` does); returns `{app}` (the bundle id it reached), or the provider's own `ok: false` reply, or `{"error": "No app shows agent sessions"}` when none is discovered |

`sessionKey` is opaque to MacHUD; the provider defines it (for example `claude:<sessionId>`).

## Text feed

A discovered app may declare HUDKit's `text-feed` capability on a panel (Stash's history panel
does): it keeps a history of finished text and answers a `feed action=add text= source= [title=]
[date=]` command on its own socket, without treating the item as a clipboard write
(`../hudkit/docs/CONTRACT.md` § Text feed). MacHUD brokers the capability so a client (the voice
host) can send fed text without naming an app.

| Command | Args | Effect |
| --- | --- | --- |
| `feed` / `feed add` | `text=` `source=` `title=` (optional) `date=` (optional) | forwards `feed action=add ...` to every discovered app with a panel declaring `text-feed` whose process is already up, never launching one just to feed it; `{delivered[]}` lists the bundle ids that accepted it (in discovery order), `[]` when none run or none accepted it |

`source` is a short label the item is tagged with (e.g. `"Dictation"`, `"Agent"`); it is opaque to
MacHUD.

## App catalog and installs

MacHUD reads the app catalog (`catalog.json`, published at
<https://jamesrisberg.github.io/machud/catalog.json>; format in `site/README.md`), caches it at
`~/.config/machud/state/catalog.json` (so it is there offline and at launch) and fetches it
again when it is older than `catalog.refreshHours` (6) — checked hourly and whenever the
settings window opens — or on `catalog refresh`. Each entry is compared with what is
installed: the discovered app with that bundle id (else name), or `<Name>.app` in an install
directory, and its `CFBundleShortVersionString`.

| Command | Args | Effect |
| --- | --- | --- |
| `catalog` / `catalog list` | | `catalog {url, cache, fetchedAt, updatedAt, count, refreshing, error?}`, `apps[]` (each catalog entry plus `state`: `notInstalled`, `installed`, `updateAvailable` or `newerInstalled`, `running`, and `installed {path, version, bundleID}`), and `machud {version, available, updateAvailable, page}` for MacHUD's own entry |
| `catalog refresh` | | fetch now; answers when done, as `list` (`ok: false` with `error` when the fetch failed; the cached catalog stays) |
| `apps install` | `id=<catalog id, name or repo name>` (or a bare word: `machud apps install sift`), `launch=1` | download, verify and install (below); answers when done with `path`, `version` and the app's catalog row. Installed already: `result: "already installed"` (or an update when the catalog is newer) |
| `apps update` | `id=` | install the catalog's newer version over the installed copy; a running copy is quit first and started again after. `result: "up to date"` when there is nothing newer |
| `apps uninstall` | `id=` | quit the installed copy, move it to the Trash, rescan; returns `trashed`. Only bundles in `/Applications`, `~/Applications` or `catalog.installDir` are removed, never a dev build |

Installing: the zip is downloaded to a temp directory; its size and SHA-256 must match the
catalog; `ditto -x -k` unpacks it; the one `.app` inside must carry the catalog's bundle id;
`spctl -a -vv -t install` must accept it (Developer ID, notarized); then it is copied into
`catalog.installDir`, else `/Applications` when writable, else `~/Applications`. An existing
copy there (or the installed copy being updated) is quit over its socket (waiting up to 10 s)
and moved to the Trash before the new one takes its place. Then `apps rescan`, and the app is
launched when asked (or when it was running before an update). Each failure answers
`ok: false` with the reason, e.g. `Gatekeeper rejected Scratch.app (not notarized?): rejected;
origin=Apple Development: …` or `sha256 mismatch: …`, and installs nothing. Use `machud apps update machud` or **Check for Updates…** in the menu to open
Sparkle. The Apps tab also offers **Update MacHUD…** when the catalog lists a newer version.

The settings window's **Apps** tab (`settings-window show tab=apps`; the menu's **Get Apps…**)
lists the catalog with icon, summary, kind, installed vs available version and
Install / Update / Remove / Open with progress, "Install bundled tools" (every `bundled`
entry not installed yet) and "Install selected". The onboarding's Apps step shows the same
catalog with the bundled tools selected (see Onboarding).

## Tool dock

MacHUD's dock: a Dock-like strip (the family's blurred, tinted backdrop: the window
server's blur under a tint, dark in a dark appearance and light in a light one; 18 pt
corners, hairline border) with one button per discovered sibling app,
showing its real icon and a running dot. **One list**: hover apps first, then windowed
apps (`HUDManifest.dockSorted`: by the manifest's `order` within each group, apps
without one after, then by name), with a thin divider between the groups; a Parked
Windows button ends the hover group while orbs are hidden and something is parked. An
app with several panels gets one button (grouped by its first panel in that order)
whose click opens a menu of them. Widget types are not panels: an app that serves only
widgets has no button.

**Positions** (`toolDock.position`, one of `HUDDockPosition`'s eight): `bottom`, `top`,
`left`, `right` are a single row or column centred on that edge; `topLeft`, `topRight`,
`bottomLeft`, `bottomRight` are an L (`HUDDockLayout.lShape`) with the **hover group on
the vertical arm** (its first button in the corner) and the **windowed group on the
horizontal arm**, the divider next to the corner. With one group empty the L is just
that group's arm. Dragging the dock by its background snaps to
`HUDDockPosition.nearest` the pointer. The dock stays clear of the menu bar and the
system Dock, and shrinks its icons if an arm would not fit.

- **`kind: hover`** buttons: resting on the button **60 ms** sends `panel frame` (placed
  with `HUDDockLayout.panelFrame` against the button's arm, the panel's last size or its
  manifest `defaultSize`) then `panel show from=<edge> anchor=<button> reason=hover`, so
  the app can slide it out of the dock; the app is launched if needed. While it shows,
  the pointer may be anywhere in the dock bar, the panel (the frame the app reports in
  `state`, else the one MacHUD gave it) or the rectangle between them; outside that for
  **120 ms** sends `panel hide to=<edge> reason=hover` (the app fades it quickly).
  Reaching another hover button switches at once: the new app's `panel show` goes out
  first and the old app's `panel hide` as soon as the new one has taken it (at most
  150 ms later), so they cross-fade. A click pins a panel open; clicking again hides it.
- **`kind: windowed`** buttons: a click summons the panel (`reason=click`, `from=`/
  `anchor=` of its button) at the frame it had when last dismissed, or dismisses it
  (remembering that frame in `state/tooldock.json`). A parked panel is unparked instead.
- **File drops**: buttons of apps whose panel declares `acceptsFileDrop` take file
  drags: the button highlights, resting 400 ms opens the panel (spring-loading), and
  the drop sends `action drop paths=<HUDDrop.encode>` (plus `id=<panel>` for a
  several-panel app), launching the app first if needed. Other buttons show the "not
  allowed" cursor.
- Right-click: Show, Hide, Park at Edge ▸, Place in Region ▸ (active layout, on the
  dock's display), Quit/Launch, Settings…, then Position on Screen ▸ (eight positions),
  Auto-hide, Magnification. The status menu has the same options under **Tool Dock**;
  ⌃⌥D (`hotkeys.dock`) shows and hides the dock. Holding the wheel's hotkey brings it up with
  the wheel without changing these settings ([HUD summon](#hud-summon)).
- **Dock registry**: on every move the dock publishes its arms to `HUDDockRegistry`
  (`~/Library/Application Support/MacHUD/docks.json`, key: MacHUD's bundle id) so
  sibling strips such as Sift's dock mode can sit next to it, and removes itself when
  turned off. `MACHUD_DOCKS_FILE` overrides the file; an isolated instance
  (`MACHUD_CONFIG` set) uses `docks.json` beside its config. The dock watches the file
  but does not move for others; `tooldock state` reports them as `neighbors`.

| Command | Args | Effect |
| --- | --- | --- |
| `tooldock` | `state` (default) \| `show` \| `hide` \| `toggle` (bare verb or `action=`) | show/hide set `toolDock.enabled` (and end a summon); `toggle` flips what is on screen, so a summoned dock is hidden. Returns `enabled`, `position`, `autoHide`, `iconSize`, `magnify`, `visible` (on and on screen), `tucked` (auto-hidden right now), `summoned` (brought up by the HUD summon, see [HUD summon](#hud-summon); `frame`, `segments` and `screenName` are then where it shows), `frame`, `segments[]` (the arms), `dividers[]`, `screenName`, `buttons[] {id, title, group (hover/windowed), kind (hover/windowed/menu), acceptsDrop, panels[], indicator (none/running/visible), frame, edge, label? (windowed and menu buttons: the name shown beside the dock while the pointer rests on it), revealed?, pinned?, panelFrame?}`, `neighbors {app id: {position, frames[]}}`, `remembered {panel id: frame}`, `dragging` (the dock is being dragged), `labelShown` (the button whose label is on screen) and `pointer` while overridden |
| `tooldock position` | `position=<one of the eight>` (`top-left` and `topleft` work too) or `edge=bottom\|left\|right\|top`, `screen=<display name>` (empty: the main display), `iconSize=24…96` | move/resize the dock and persist it. `offset=` is gone (the dock is centred) and is refused |
| `tooldock autohide` / `magnify` | `value=on\|off` (default: flip) | |
| `tooldock click` | `id=<button id, app name or title>` | what clicking the button does |
| `tooldock drop` | `id=`, `paths=<HUDDrop.encode>` (or comma-separated plain paths) | what dropping those files on the button does; fails for a button that takes no files |
| `tooldock pointer` | `x= y=` (Cocoa screen points) or `clear=1` | the hover logic takes the pointer to be there instead of the mouse, for scripted checks |
| `tooldock mouse` | `phase=move\|down\|drag\|up x= y=` (Cocoa screen points) | as `pointer`, and sends the strip a synthesized event there: `move` enters/leaves tiles, `down`/`drag`/`up` press, drag and release through the dock window (a press that moves more than 4 pt drags the dock and is not a click), for scripted checks |
| `tooldock snapshot` | `path=<png>` | writes the strip as a PNG at the screen's scale (`HUDDockStripView.snapshot`: the glass as a dark stand-in, no Screen Recording needed); returns `path` |
| `summon` | `id=<panel id, short id, app bundle id or name>` | show the panel where it was last dismissed, sending `panel frame` then `panel show from= anchor= reason=summon` (a hover panel instead opens next to its button, pinned, exactly like a hover: `reason=hover`); returns `frame` sent, `remembered` |
| `dismiss` | `id=` as above | hide it, remembering its frame (`panel hide to= anchor= reason=summon`; a hover panel closes as on leaving it, `reason=hover`); an app that is not running is left alone (never launched to be hidden) |

As a panel: `tooldock` appears in `panels`; `panel show/hide id=tooldock` turns it on
and off; `panel frame id=tooldock` and a loadout slot `{"kind": "panel", "id":
"tooldock"}` move it to the position nearest the rect's centre. `panel mode parked` is
refused (use auto-hide).

While the tool dock is on, parking orbs are hidden unless `orb show` (or the
setting) says otherwise.

## Desktop widgets

Any MacHUD app may serve **widgets**: small glass tiles on the desktop, declared as `kind:
widget` panels in its manifest (the contract is `../hudkit/docs/CONTRACT.md` § Widgets). MacHUD
owns the placed widgets: it keeps them in layouts.json, sends each app its own, and turns
what the user does to a widget into placement.

- **Grid**: widgets sit on the layout grid, the one regions snap to (`grid` in layouts.json,
  default 96 × 54 lines over each display's visible frame). A widget keeps a fixed size in points:
  `small` 170 × 170, `medium` 356 × 170, `large` 356 × 356, `extraLarge` 728 × 356. Its position
  is its top-left as fractions of the visible frame from the top-left corner (`x`, `y`, like a
  region's), so it follows resolution changes. On each axis whichever edge (left or right, top or
  bottom) is nearer a grid line snaps to it, so a widget can sit flush against a region's edge or
  the visible frame's (under the menu bar, against the Dock), and it is kept inside the visible
  frame. Widgets never overlap each other (touching is fine): adding or moving one takes the
  nearest free snapped spot (and says so). They may overlap regions; they sit on the desktop layer.
  A widget whose display is missing stands in on the main display (`screenMissing`), and one that
  would land outside or on another moves to the nearest free spot (`placedAt`), without changing
  what is saved. The window frames sent to the apps are on whole points; saved positions stay
  exactly on their lines.
- **Layers**: `desktop` (under every window) or `float` (above windows). **Reveal** (⌃⌥W,
  `hotkeys.widgets`; the status menu; the wheel; `widgets reveal`) raises the desktop widgets
  above windows until pressed again or Esc.
- **Edit mode** (`widgets edit on`, the status menu's Edit Widgets…, the wheel): every widget is
  unlocked with remove, settings and next-size controls, each display dims and shows the layout
  grid drawn as the layout editor draws it, with the active layout's regions faintly under it, and
  a gallery lists every widget type by app with an Add button per size. Done or Esc leaves it.
  Widgets never take focus or activate their app.
- **Layout editor**: the editor shows the widgets on its display as fixed-size blocks (symbol and
  title) over the regions. Dragging one snaps it the same way, on the saved grid (a density
  picked in the editor applies to widgets once it is saved, which moves them onto it); the
  panel's Add Widget menu places a widget of any type on that display. Both take effect at once,
  through the same path as this verb, so the editor's Save, Cancel and ⌘Z leave widgets alone.
  ⌘-drag and hit-zone painting reach the regions under a widget.
- **Sync**: when an app serving widgets connects (launch, relaunch, reconnect) MacHUD sends it
  `widget sync` with all its widgets and the current edit and reveal modes; after that every
  change (this verb, a widget event, a loadout, a hand edit of layouts.json, a display change)
  goes out as the app's `widget create`, `update` or `remove`. A widget the app refuses (sync's
  `rejected`, a failed create) is marked with `problem` and not offered again until it changes;
  settings it dropped are listed as `droppedSettings`; one toast per app says so. A widget of a
  type its app no longer serves is kept, marked `missingType` and not sent.
- **Events**: a widget dragged in edit mode snaps to the nearest free spot of the display under
  its centre; the resize control takes the next size in place or at the nearest spot with room
  (else a toast); remove removes it; the settings control (or the widget's own button) opens the
  widget's settings in a MacHUD window built from its type's schema; settings the widget changed
  itself are saved; a widget asking to open its app summons the app's first panel.
- **Running**: an app with widgets placed is kept running like an `autoLaunch` app: launched at
  startup and relaunched when it stops, unless it was quit through MacHUD (`apps quit`, the menu's
  Quit). For apps on HUDKit 0.3+, ⌘Q or the app's own Quit counts as the same user quit: the app
  announces `quitting` before it exits and is not relaunched. A kill, a crash, or an app on older
  HUDKit (which sends no `quitting`) counts as a crash and it comes back. An app quit by the user
  is kept running again once it is opened, from MacHUD or by hand. An isolated instance
  launches nothing at startup (`MACHUD_APPLY_STARTUP`).
- **Reveal hotkey**: ⌃⌥W is registered only while some app serves widgets; otherwise the chord
  is left to other apps. Esc is taken only while widgets are revealed or being edited.
- **Drag snapping** (⇧-drag) never takes a widget into a region; widgets move on the layout grid
  (edit mode, the layout editor, this verb).

| Command | Args | Effect |
| --- | --- | --- |
| `widgets` / `widgets list` | | `editing`, `revealed`, `grid {cols, rows}` (the layout grid), `instances[] {instance, app, appName?, type, title?, size, layer, x, y, col, row, screen? (the saved display), settings, health, frame?, display?, screenMissing?, placedAt? {x, y, col, row}, overlapping?, missingType?, problem?, droppedSettings? {key: why}}`. `x`, `y` are the saved top-left as fractions of the visible frame; `col`, `row` are the same in grid lines (`x × cols`, `y × rows`, to two places): whole numbers when the left and top edges are on lines, fractional when the widget is snapped by its right or bottom edge; a widget still in the older cell form (see below) has none of the four until it is converted, and is shown by its cell. `frame` is the window's, in global Cocoa coordinates |
| `widgets types` | | `types[] {app, appName, type, title, symbol, sizes[], defaultSize, multiple, refresh?, settingsSchema?, placed}`: every widget type of every discovered app, read from the manifests (the app need not run) |
| `widgets add` | `type=`, `app=` (bundle id or name; needed only when two apps serve the type), `size=` (default the type's `defaultSize`), `screen=` (main, builtin, index or name; default the main display), a position: `x= y=` (fractions 0 to 1 of the visible frame, from its top-left) or `col= row=` (layout-grid line indices, 0 to `cols` and 0 to `rows`; decimals allowed), not both (default the first free spot with its left and top edges on lines, down the left edge first, then the next line across), `layer=desktop\|float`, `settings=<JSON object>` | places a widget and returns it as `instance`, with `note` when it went elsewhere than asked or its app is being launched. Refused: a size the type does not declare, a second widget of a `multiple: false` type, a setting its schema rejects, no room, or the app refusing it (then nothing is saved) |
| `widgets remove` | `instance=` | |
| `widgets move` | `instance=` and `x= y=` or `col= row=` (as for add), `screen=` | snapped, then to the nearest free spot; `note` when not the one asked (positions in `col,row`) |
| `widgets resize` | `instance= size=` | in place when it fits, else at the nearest spot with room |
| `widgets layer` | `instance=` plus `desktop` or `float` (or `layer=`) | |
| `widgets settings` | `instance=` plus `key=value ...` or `settings=<JSON object>` (`null` removes a key) | merged into the widget's settings, each checked and typed by its type's schema (keys the schema does not list are kept as given) |
| `widgets edit` / `widgets reveal` | `on`, `off` or `toggle` (default; or `state=`) | returns `editing`, `revealed` |

A bare `widgets` lists; arguments without a sub-verb (`action=` or the CLI's bare word) are an
error, so a change that lost its sub-verb never passes for a list.

The status menu's **Widgets** submenu (next to Tool Dock) has Reveal Widgets, Edit Widgets…,
Add Widget ▸ (types by app, sizes) and every placed widget with Settings…, Float Above Windows
and Remove.

```json
"widgets": {"instances": [{"instance": "8F0C1E2A", "app": "xyz.machud.widgethud", "type": "clock",
                           "size": "small", "screen": {"builtin": true}, "x": 0.125, "y": 0,
                           "layer": "desktop", "settings": {"zone": "Europe/Oslo"}}]}
```

Widgets saved in the older cell form (`col`/`row` with `widgets.cell`, `gap` and `margin`), in
layouts.json or in a HUD loadout, are converted to `x`/`y` when layouts.json is loaded: each
goes where its cell put it, snapped to the layout grid and moved off any widget it would land on,
so what is saved is what is shown. A record whose display is not attached keeps its cell (and
`widgets` keeps the old `cell`, `gap` and `margin`) until a load finds that display.

## HUD loadouts

A loadout can also hold the MacHUD side of the desktop in `hud`; a loadout may hold
only that (`"layout": ""`, `"slots": []`):

```json
{"name": "Desk", "layout": "", "slots": [],
 "hud": {"dock": {"position": "bottomLeft"},
         "apps": {"xyz.machud.sift": {"panels": {"browser": {"visible": true, "mode": "full",
                                                          "frame": {"x": 0, "y": 80, "w": 900, "h": 975},
                                                          "settings": {"dock.edge": "left"}}}},
                  "xyz.machud.servershud": {"panels": {"servers": {"visible": false, "mode": "full"}}}},
         "widgets": [{"instance": "8F0C1E2A", "app": "xyz.machud.widgethud", "type": "clock",
                      "size": "small", "x": 0.125, "y": 0, "layer": "desktop"}]}}
```

- **Capture** (`capture name= hud=only|1`, or the status menu's **Save Dock and Panels as
  HUD Loadout…**) records the tool dock's position and, for every running (reachable)
  sibling, each panel's `visible` and `mode` from its state, its `frame` (the one the
  app reports in a fresh `state`, else its window's while showing) and, for apps that
  have a `dock.position` or `dock.edge` setting, that setting (on the app's first panel), and
  the placed widgets (`widgets`, as layouts.json keeps them) when any are placed; with none placed
  the key is left out, so applying that loadout leaves the widgets as they are.
- **Apply** (after the loadout's windows, if any) moves the tool dock, replaces the placed
  widgets with the loadout's `widgets` when it has that key (a widget of the same app and type at
  the same position keeps its id and window; without the key the widgets are left alone; the report
  says how many as `widgets`), then per app:
  launches it if it is not running, then sends `settings set`, `panel mode`, `panel frame`
  (not for a parked panel) and `panel show`/`hide` (`reason=summon`), in that order;
  commands wait for the app to listen. An app that is not installed is reported, not fatal.
- **At startup**: `startupLoadout` (layouts.json) names a loadout applied about 2 s after
  launch, as soon as every sibling it names that is already running is listening (at most
  8 s more; apps that are not running are launched by the apply). The Save dialog's "Put
  it back when MacHUD starts" and each loadout's **Apply at Startup** menu item set it. A
  startup loadout that spans several desktops or displays is applied only while multi-desktop
  loadouts are on (see [Multi-desktop loadouts (experimental)](#multi-desktop-loadouts-experimental)).

## Settings window

| Command | Args | Effect |
| --- | --- | --- |
| `settings-window` | `show\|hide\|toggle\|state`, `tab=<bundle id, name, general, shortcuts, search, loadouts, voice, brain or apps>`, `activate=0` | the shared settings window: a sidebar listing **General** (`general` / `machud`), **Shortcuts** (`shortcuts`, live view over `ShortcutRegistry`), **Search** (`search`), **Loadouts** (`loadouts`, the loadouts on offer, each previewed on one screen, or per display and desktop while multi-desktop loadouts are on; `state` reports it as `loadouts {selected, desktop, multiDesktop, heldBack?, loadouts[] {name, summary, startup, active, screens, desktops, regions, ownedLayouts[], problems[]}}`, where `multiDesktop` is the setting and `heldBack` how many loadouts it hides while off), **Voice** and **Brain** (`voice` / `brain`, see Voice; `state` reports them as `voice {status, settings?}`), **Apps** (`apps`, see App catalog; `state` reports it as `apps {rows[], selected[], selfUpdate?}`), and each discovered app, with a cross-app settings search field at the top of the sidebar indexing static manifests and MacHUD settings without launching apps. Each app page shows its manifest `commands` and effective shortcuts above its schema-driven settings (`settings schema` over its socket, else the file its manifest names), reading/writing through `settings get/set` on its socket (keys without a schema show as text rows). `state` also reports `shortcuts` and `search`. `show` answers once every page has loaded with `tabs[] {id, title, status, schema, commands?, sections[{group?, rows[{key, title, control, value}]}]}`; `activate=0` shows it without taking focus |

The status menu's MacHUD section lists the discovered apps (● running, ○ not) with Show/Hide,
Park/Reveal, Relaunch, Launch/Quit and a Settings… item per app, plus Settings… for the
window. An app's submenu notes "Update ready, relaunch to apply" when it is `outdated` and
"Built for an older MacHUD" when its contract is older; Relaunch Outdated Apps appears next to
Launch All Apps and Quit All Apps while any app is outdated.

## Onboarding

On launch, until it has been finished or skipped, MacHUD shows its setup guide: an overlay on
the screen with the pointer that blurs the desktop behind it with a light tint (the desktop
stays visible), with the step content on glass cards. The **welcome** page is a checklist of
every section, each **to do**, **done** or **skipped**; clicking one goes there, and the same
checklist stays beside the card in every section, updating in place. The sections, in order:

- **permissions**: Accessibility and Microphone, live status, buttons that ask macOS or open
  System Settings. Done once both are granted.
- **voice**: on/off, fn key hold or tap mode with the gestures explained, the agent gesture,
  the Parakeet speech model (installed, or Download with progress, `models id=parakeet`), the
  wake word (off by default; the phrase, from those there is a model for, its model installed or
  Download, its terms, and `wakeProblem` while it is on and cannot listen), the
  dictation history choice (Off, Text only, Text and audio; Share history with SpeakFree while
  it is installed; `history status`), and a "try it" area that follows the voice host's
  `subscribe` stream and has a text box dictation pastes into.
- **brain**: a card per runtime `brain status` lists (BrainKit's built-ins, then each runtime
  plugin with its title, summary and note), marked Found (Ready for Hermes reached by its URL),
  Unavailable (with the reason: a refused plugin, a missing tool it requires, Hermes' API server
  off) or Not found; the workspace folder, the home folder unless one is
  chosen (Change…, Use Home); spoken replies on/off, the reply voice, **Test voice** (`action
  name=say`) and, for Kokoro, its download (`models action=status|download`); and why the brain
  is not up yet until it is. Done once the brain is ready.
- **apps**: the catalog with one-click installs, bundled tools preselected.
- **tooldock**: what the tool dock is, on/off and its position (a miniature display with the
  eight places), applied live through the dock and saved in layouts.json.
- **loadout**: Arrange windows… shrinks the overlay to a small floating card at the top of the
  screen; Capture saves the windows on that display as a loadout of the typed name (a hidden
  layout of the same name, one region per window, as the menu's capture does) and the card
  comes back showing its regions. Done once captured.
- **radial**: how the wheel works (hotkey `loadoutMenu`, ⌃⌥Space by default: hold, onto Apply
  Loadout, on to a loadout, on to Preview / Apply / Clear + Apply, let go; holding it also brings up
  the tool dock and widgets),
  then practice: Try it on the desktop shrinks the overlay again, and applying the loadout just
  made (else the first loadout there is), by the wheel or any other way, while practising or on
  this step completes it and brings the overlay back.
- **done**: what is still open, with links back.

Moving on from a section marks it: apps and the tool dock count as done, voice as done when it
is on; the others are left skipped, and still turn done by themselves when their condition comes
true. **Skip for now** marks a section skipped. Return (or ⌘→) goes on, ⌘← back, Esc closes it
to finish later: it opens again at that step on the next launch, with the checklist as it was.
**Skip setup** on the welcome page and **Finish** on the last stop it from showing by itself.
The menu's **Setup Guide…** opens it at any time. The overlay is a normal-level window, so
System Settings and macOS's prompts come up over it. While it will show at launch, MacHUD does
not raise the Accessibility prompt at launch; the permissions step asks. Voice and brain
settings go through the voice host's socket (`settings get/set`, `brain action=status`), as the
Voice and Brain tabs do.

| Command | Args | Effect |
| --- | --- | --- |
| `onboarding` / `onboarding status` | | `visible`, `record` (`{status: inProgress\|completed\|skipped, step, updatedAt, sections {<section>: done\|skipped}, loadout}` or null), `steps[]`, `step`, `compact` (`arrange`, `practice` or null), `sections {<section>: todo\|done\|skipped}`, `permissions {accessibility, accessibilityScope, microphone}`, `voice {status, on, keyMode, phase, connected, speechModel, history?}`, `brain {ready, enabled, runtime, workspace, workspaceIsDefault, replies {speak, voice, kokoro?}, problem?, runtimes[]?, statusError?}`, `apps[] {id, state}`, `toolDock {enabled, position, screen}`, `loadout {name, screen, regions[]}` or null, `radial {hotkey, target, applied?}` |
| `onboarding show` | `step=welcome\|permissions\|voice\|brain\|apps\|tooldock\|loadout\|radial\|done` | shows it at `step`, else where it was left (the start once finished or skipped) |
| `onboarding hide` | | closes it to finish later |
| `onboarding next` / `back` | | moves while it is showing; `next` marks the section as the button does (on the welcome page it goes to the first section not done, on the last step it finishes) |
| `onboarding skip` | | closes it and stops it showing at launch |
| `onboarding reset` | | closes it and forgets it: it shows again at the next launch |
| `onboarding snapshot` | `dir=<folder>` | writes every step as `onboarding-<n>-<step>.png` in `dir`, plus `onboarding-compact-arrange.png`, `onboarding-compact-practice.png` and `onboarding-tint-only.png` (the welcome page over the unblurred desktop), rendered offscreen (nothing appears on screen; the desktop blur is simulated); returns `files[]` |

## Voice

Settings → MacHUD → Layout → **Desktop agent orb** sets the resting position. Use
`machud settings set agentOrbPosition=notch` to tuck it inside the camera housing, or
`agentOrbPosition=floating` for the default top-center position. Point at the notch to
reveal the orb. It also comes out for recording, transcription and agent replies, and stays
accessible while a reply card is open. Displays without a camera notch use the floating orb.
The dictation waveform hangs from the notch or menu bar in both modes.

MacHUD runs its voice host, `Contents/Helpers/MacHUDVoice` (beside the `MacHUD` binary in a
`swift build`), as a child process: it is started at launch unless `enabled` is off in
`voice.json` (beside `layouts.json`, owned by the voice host), restarted after it exits (1, 2,
4, 8 and 16 s after quick exits in a row; a run of 20 s or more starts the count again; on the
6th quick exit it stays down, `failed`, until the menu's Restart Voice Host, the tabs' Retry or
Turn On Voice) and stopped when MacHUD quits. Its stdin is a pipe MacHUD holds
(`MACHUD_VOICE_PARENT_PIPE=1`), so it exits when MacHUD dies; to stop it MacHUD closes the pipe
and sends SIGTERM only if it is still running 2 s later. Its socket is `$MACHUD_VOICE_SOCKET`, else
`~/Library/Application Support/MacHUD/sockets/machud-voice.sock` (an isolated MacHUD uses its own,
see Running several instances).

`voice` forwards to that socket and returns the voice host's reply:

| Command | Args | Effect |
| --- | --- | --- |
| `voice state` | | `state {phase, inputLevel, partialTranscript, card?, hiddenForFullScreen, brainAvailable, brainProblem?, sessionKey?, sessionProvider?, activeRuntime?, wakeListening, wakeProblem?, muted, gesturePending, cardMode, lastTakeEnd?}` and `orb {intended, hiddenBy?, window?}` (below) |
| `voice hello` | | the voice host's `name` (`MacHUDVoice`), `version`, `pid` |
| `voice status` | | MacHUD's view of the process: `status` (`running`, `restarting`, `disabled`, `stopped`, `failed`, `notInstalled`), `pid` while running, `socket`, `connected`, `muted` and `lastTakeEnd` (see below) once connected, `error` (why it gave up) when `failed` |
| `voice action` | `name=` `click`, `ask`, `dictate`, `stop`, `cancel`, `approve`, `deny`, `dismiss`, `mute`, `unmute`, `open-session`, `say`; `id=` for `approve`/`deny`; `text=` for `say` | performs it (`machud voice action mute` works too) |
| `voice brain status` | | the voice host's `brain status` (below): whether the brain can take a turn, why not, the workspace, the runtime chosen and the one running, the runtimes found and MacHUD's tools |
| `voice models` | `status` (default) / `download id=kokoro\|parakeet\|wake-features\|hey-jarvis` | the voice host's `models` (below): whether the Parakeet speech model, the Kokoro reply voice, the shared wake feature models, and the wake models are installed or downloading, or start a download |
| `voice wake` | `status` (default), `list`, `advice phrase=<text>`, `train phrase=<text> [id=] [preset=true\|false]`, `cancel`, `add-enrollment phrase=<text> path=<abs .wav> [id=]`, `delete-recordings id=<id>`, `delete id=<id>` | the voice host's `wake` (below): lists preset and custom wake models, assesses a candidate phrase, imports or deletes local enrolment recordings, trains or cancels background on-Mac wake training, and deletes custom wake models |
| `voice history` | `status` (default) | the voice host's `history status` (below): where finished dictations are kept |
| `voice settings get` | | `settings`: the voice host's settings object |
| `voice settings set` | `settings=<JSON object>`, or dotted `key=value` pairs | `settings=` replaces the whole object. `key=value` pairs (`enabled=false`, `voice.speakReplies=true`, `brain.runtime=claude`) are applied to the current settings, each converted to the type already stored, and the whole object is sent back; an unknown key is an error, except a runtime plugin's path override, `brain.plugins.<id>.executablePath=<path>`, which is created the first time it is set. A `history.` key while no `history` is saved starts from what `history status` resolves to. Turning `enabled` off stops the voice host; on starts it |
| `voice conversation` | | the voice host's `conversation` (below): the conversation with the agent as rows |
| `voice takes` | `limit=` (default 20) | the voice host's `takes` (below): the newest takes, what started each and what became of it |
| `voice send` | `text=` | the voice host's `send` (below): sends `text` to the agent as a typed message, to the same session as voice (the agent may use its tools); `voice action say` speaks text aloud instead |
| `voice card` | `peek`, `pin`, `expand` or `close` | the voice host's `card` (below): shows the reply card as a peek, pins it, expands it, or closes it |
| `voice secret` | `set name=grok [value=…]` / `clear name=grok` | stores or removes the Grok API key in the Keychain; the key is never returned. Without `value=`, `machud voice secret set name=grok` reads the key from stdin (without echo at a terminal): prefer that, so the key stays out of the shell history and the process list |

When the voice host is not answering, `voice` replies `ok: false` with why (`status` as above).
The settings window's Voice tab (on/off, fn key mode, the agent gesture, the Parakeet speech
model's Download button and progress, dictation history (Off, Text only, Text and audio; Share
history with SpeakFree while SpeakFree is installed; where it is kept), the text feed toggles,
Hands-free (End of turn: Automatically / When I tap; Pause before sending, 1–4 s; Microphone
sensitivity, low/medium/high; the last two disabled while ending on a tap),
wake word on/off with why it is not listening or could not confirm a wake (`wakeProblem`), the
phrase (only phrases there is a model for, each marked when its model is not installed), that
model's Download button, progress and terms, sensitivity, and Confirm the wake phrase before
listening (`voice.wakeConfirm`), reply voice, spoken replies, spoken replies to typed messages, Test Voice (`action say`), the Kokoro voice's
Download button and progress (`models`), Grok key) and Brain tab (why the brain cannot take a
turn, or Ready; on/off; runtime, listing what `brain status` lists, BrainKit's built-ins and
each runtime plugin by its title, marked when not installed or unavailable, with the chosen
runtime's summary and note, its install command while it is not installed or its sign-in
command once its tool is here (neither for a refused plugin or Hermes reached by its URL), each with Copy, and its documentation link; the workspace folder, chosen with a folder picker, the home folder while none is chosen;
assistant name, port, per-runtime paths (one per runtime plugin listed, `brain.plugins.<id>.executablePath`); while the companion still runs another runtime than the
one chosen, a note saying so; MacHUD tools on/off and whether each MacHUD action asks first) edit the same settings through the same socket, and
say why while the voice host is down (Retry restarts a stopped or failed host; Turn On Voice
while voice is off). The status menu's Voice submenu has Mute/Unmute and Voice Settings…, with
Turn On Voice while voice is off and Restart Voice Host while it is stopped or failed.

### The voice host's socket (`machud-voice`)

HUDKit's JSON-lines socket, one request per connection, served by `MacHUDVoice` itself:

| Command | Args | Returns |
| --- | --- | --- |
| `hello` | | `name`, `version` (the enclosing MacHUD's), `pid` |
| `orbLayout` | `insideNotch=true\|false` | Updates the running presenter. MacHUD sends its saved Layout preference when it changes and when the host connects. |
| `state` | | `state`: the host's state, and `orb`: what the host intends for the orb, the window that hid it and the orb's window (both below) |
| `subscribe` | `events=state,models` (optional) | keeps the connection open and pushes `{"event": "state", "state": {…}}` on every change (many times a second while listening) and `{"event": "models", "kokoro": {…}, "parakeet": {…}, "wake-features": {…}, "wake": […], "wakeTraining": {…}}` as a model's download or custom wake training status changes |
| `settings` | `action=get` | `settings`: the whole settings object |
| `settings` | `action=set settings=<JSON object>` | replaces the whole object (decoded leniently: missing or invalid keys take their defaults, except that a choice setting (`keyMode`, `handsFree.endOfTurn`, `handsFree.sensitivity`, `history.mode`, `voice.replyVoice`) with a value not among its choices, or a `brain.runtime` that is not a runtime id (a lowercase letter, then up to 31 lowercase letters, digits or `-`), is refused with `{ok: false, error}` and nothing is saved; any runtime id is kept, so a runtime plugin that is not installed stays chosen and `brain status` says why it cannot run), saves `voice.json`, applies it and returns the stored `settings`. With `voice.wakeWordEnabled` true, a `voice.wakePhrase` no model detects (such as an unrecognised custom phrase) is saved as the first phrase there is a model for; while the wake word is off the phrase is kept as given |
| `action` | `name=<click\|ask\|dictate\|stop\|cancel\|approve\|deny\|dismiss\|mute\|unmute>`, `id=` for `approve`/`deny` | performs it; returns `state` |
| `action` | `name=say text=<text>` | speaks `text` with the configured reply voice, whether or not `voice.speakReplies` is on (previews in settings and onboarding), replacing anything being said; `{ok, state}`, or `{ok: false, error}` without `text`, while a take is recording, or without a voice. Silent under `MACHUD_VOICE_NO_SPEECH=1` |
| `action` | `name=open-session` | asks MacHUD to show the brain's current session (`sessions open id=<sessionKey>` on MacHUD's control socket, `$MACHUD_SOCKET` else `/tmp/machud-<uid>.sock`); replies once MacHUD has, `{ok, app, state}`, or `{ok: false, error}` (also shown briefly under the orb) |
| `brain` | `action=status` (or `brain status`) | `{ok, available, problem?, workspace, workspaceDefault, runtime, activeRuntime?, runtimes[], machudTools}`: `workspace` is the folder the agent works in, the home folder while `brain.workspacePath` is empty (`workspaceDefault` true; the setting itself stays empty until the user chooses one); `runtime` is the one chosen and `activeRuntime` the one the connected companion reports running (absent while none is connected; it differs from `runtime` until a switch lands, see Brain below); `machudTools` is `{enabled, requireApproval, available, path?, active?, note?}`: the two settings, whether `machud-mcp` was found beside the voice host (and its path), and, once the companion reports it, whether its runtime gives the agent MacHUD's tools and why not (Hermes cannot); `runtimes` lists what BrainKit finds, in its order: the built-ins `codex`, `hermes`, `claude`, then each runtime plugin installed (`~/Library/Application Support/BrainKit/Runtimes`, or `BRAINKIT_RUNTIMES_DIR`), then the chosen runtime if it is none of those (a plugin that is not installed, listed so it shows as unavailable); each is `{id, name, installed, plugin, refused, available, reason?, path?, apiServer?, installCommand?, loginCommand?, loginTitle?, note?, summary?, docsURL?}`: `name` is the built-in's name or the plugin's title, `installed` whether its executable was found, `refused` whether it is a plugin whose folder is there but that BrainKit will not use (its trust rule, an invalid `runtime.json`; such a plugin is unavailable, not missing), `available` whether it can take a turn with the current settings and `reason` BrainKit's sentence why not (not installed, a tool it requires is missing, a plugin refused or not found; for hermes, its API server off in `~/.hermes/.env` unless `brain.hermes.url` is set), `path` the executable found, `apiServer` (hermes only) whether `~/.hermes/.env` turns Hermes' API server on, and the rest what the runtime says about itself (a plugin's `note` is one line to show beside it). Tools are looked up again on each call |
| `models` | `action=status` (or `models status`) | `{ok, kokoro: {…}, parakeet: {…}, wake-features: {…}, wake: […], wakeTraining?: {…}}`, each model `{installed, downloading, progress, bytes, id?, error?}`: `progress` is 0…1 (1 once installed), `bytes` the whole download's size, `error` why the last download failed. `parakeet.id` is the speech model dictation uses (`parakeet-tdt-0.6b-v2`, English, or `-v3`, multilingual), else the one a download fetches. Parakeet is installed when either model is complete in FluidAudio's cache (`~/Library/Application Support/FluidAudio/Models`), the folder SpeakFree uses, so either app's download serves both; it is read from disk on each call. `wake-features` tracks the shared openWakeWord feature-extraction ONNX files (`melspectrogram.onnx`, `embedding_model.onnx`, reused automatically if `hey-jarvis` is already installed). `wake` lists every available wake phrase (`"Hey Computer"` local trainable preset, user-trained custom phrases, and `"Hey Jarvis"` optional download), each `{id, phrase, manifestId, licence, note, redistributable, installed, downloading, progress, bytes, kind, canTrain, canDelete, enrollmentCount, recommendedThreshold?, error?}` |
| `models` | `action=download id=kokoro` | starts downloading the Kokoro reply voice into `~/Library/Application Support/MacHUD/Voice/Models` (unless it is installed or already downloading) and returns the status; each file is checked against its pinned size and SHA-256 before it is installed. Progress arrives through `models status` and `models` events; the next reply uses Kokoro once it is installed |
| `models` | `action=download id=parakeet` | downloads SpeakFree's default Parakeet model (English) through SpeakFreeLib's `ParakeetModelManager`, as SpeakFree does: the large files with byte progress, then FluidAudio fetches the rest and compiles it for this Mac. Returns the status; progress as above. Dictation uses it from the next take, without a restart. Without a speech model a dictation fails with "Speech model not installed" |
| `models` | `action=download id=wake-features` | downloads only the shared openWakeWord feature-extraction files (`melspectrogram.onnx`, `embedding_model.onnx`) into `openwakeword-features-v0.5.1` for local custom wake training (no-op if already satisfied by `hey-jarvis`) |
| `models` | `action=download id=hey-jarvis` (or its `manifestId`) | downloads that built-in wake phrase's model through VoiceKit's `ModelStore` into the models folder (`MACHUD_VOICE_MODELS_DIR`, else `~/Library/Application Support/MacHUD/Voice/Models`), each file checked against its pinned size and SHA-256. Returns the status; progress as above. Once it is installed the wake word listens, without a restart, if it is on and that is its phrase. Trainable phrases (`hey-computer` and custom phrases) refuse `download` and direct callers to `wake train` |
| `wake` | `action=status\|list` | `{ok, models[], training: {state, id?, phrase?, phase?, progress, message?, error?}, prerequisites: {kokoroInstalled, featuresInstalled}}`: lists all wake phrases (presets and custom models), background training status, and whether Kokoro and `wake-features` are installed |
| `wake` | `action=advice phrase=<text>` | `{ok, phrase, normalized, id, wordCount, estimatedSyllables, severity, isValid, warnings[], enrollmentCount, enrollments[]}`: validates a candidate wake phrase and warns on short (<3 syllables), single-word, or common everyday phrases |
| `wake` | `action=train phrase=<text> [id=] [preset=true\|false]` | spawns a separate low-priority `MacHUDVoice --train-wake` worker process (`.utility` QoS + `nice`) to synthesize Kokoro positives/negatives and train a compact native Accelerate MLP head on MLX without downloading external feature banks. Progress arrives on `models` events (`wakeTraining`) and `wake status`. Refused if Kokoro or `wake-features` is missing, the phrase is invalid, or training is already running |
| `wake` | `action=cancel` | sends `SIGTERM` to the active `MacHUDVoice --train-wake` worker and returns the cancelled `training` status without disturbing live dictation or the orb |
| `wake` | `action=add-enrollment phrase=<text> path=<abs .wav> [id=]` | copies an optional voice sample into `<modelsRoot>/custom-wake/<id>/enrollments/` (`0600` permissions) for training/retraining that phrase only; refuses private dictation recording directories |
| `wake` | `action=delete-recordings id=<id>` | deletes all local enrolment WAV recordings for `id` while preserving trained model weights |
| `wake` | `action=delete id=<id>` | deletes a custom wake model (or resets a trained preset's local weights and recordings); built-in downloadable models (`hey-jarvis`) cannot be deleted |
| `history` | `action=status` (or `history status`) | `{ok, mode, shareWithSpeakFree, speakFreeInstalled, folder, default}`: the `history` setting as it resolves on this Mac now. `mode` is `off`, `text` or `textAndAudio`; `shareWithSpeakFree` is true only while SpeakFree is installed; `folder` is where takes are kept (or would be); `default` is true while no setting is saved |
| `transcribe` | `path=/absolute/path/to/audio.m4a` | transcribes one local audio file with the installed speech model and copies the text to the clipboard, as dropping it onto the orb does. Returns `{ok, state}` when started; completion or failure arrives in `state` events and under the orb. Works while muted or with the brain off. Refused while recording, another transcription or wake confirmation is running, or the agent is working. `action name=cancel` cancels delivery; the model stays reserved until inference returns. Empty or failed transcriptions leave the clipboard alone. Long files use SpeakFree's chunked file transcription; the source file is left in place and no history copy is made |
| `conversation` | | `{ok, threadId, rows[]}`: the conversation with the agent (below), oldest first; `threadId` is the brain's conversation it belongs to, null until the brain has named one |
| `send` | `text=<text>` | sends `text` to the agent as a typed turn, to the same session as voice: `{ok, state}` once it is on its way, else `{ok: false, error}` without `text`, while the brain is off or cannot take a turn, while an agent take is recording, or while the agent is still working (`The agent is still working`). A refusal by the brain itself then shows under the orb, as for a spoken turn. Its reply is spoken only with `speakTypedReplies` |
| `card` | `action=peek\|pin\|expand\|close` | sets `cardMode` (`peek`, `pinned`, `expanded`); `close` closes the card as its close button does (`dismiss`). Returns `{ok, state}` |
| `takes` | `limit=` (optional, a whole number of at least 1; default 20) | `{ok, takes[]}`: the take journal's newest `limit` records (below), oldest first |
| `secret` | `action=set name=grok value=…` / `action=clear name=grok` | writes the Keychain; never returns a value |
| `quit` | | exits after replying |

The settings object's `history` is `{mode: "off"|"text"|"textAndAudio", shareWithSpeakFree}`.
While it is absent the history follows SpeakFree when SpeakFree is installed (its bundle id
`com.definitelyreal.speakfree` is known to LaunchServices, or its `config.json` exists): its own
`saveRecordings` choice (on: text and audio; off: nothing), shared into its folder; otherwise it is
off. A kept take is filed in SpeakFree's `RecordingStore` layout
(`recording-<yyyy-MM-dd-HHmmss>-<id>.wav` beside `.txt`, the text as typed; `.raw.txt`, the
engine's words; `.meta.json`), so SpeakFree's tools read either folder: MacHUD's own
`~/Library/Application Support/MacHUD/Voice/History`, or SpeakFree's `recordings` when shared.
`text` keeps the sidecars and deletes the recording. Nothing is pruned. A take is recorded in
the host's scratch folder (`~/Library/Application Support/MacHUD/Voice/Dictation/recordings`),
which is emptied at start and whenever no take is in flight.

The brain runs on the runtime in `brain.runtime`: one of BrainKit's built-ins (`codex`, `hermes`,
`claude`) or the id of a runtime plugin, an agent runtime another app installs for BrainKit
(see `../hudkit/Kits/BrainKit/README.md`); `brain.plugins.<id>.executablePath` overrides where a
plugin's executable is found. A chosen plugin that is not installed, or cannot be used, stays
chosen and the brain says why. A change of runtime alone reaches the running
companion without restarting it: BrainKit switches it once no turn is running, and checks each
time the companion comes up that it runs the chosen runtime. Any other brain setting restarts the
companion, which then starts on the chosen runtime.

`brain.machudTools` (default true) gives the brain MacHUD's tool server, `machud-mcp` beside
`MacHUDVoice` in `Contents/Helpers` (MCP over stdio, `MACHUD_SOCKET` set to MacHUD's control
socket), under the name `machud`, and a host context: markdown appended to the runtime's
instructions that says the agent is MacHUD's brain, to act on MacHUD only through those tools
(not computer use, AppleScript or the `machud` CLI), and lists the installed HUD apps with their
panels and the loadouts (read from MacHUD's `apps` and `loadouts`; at most 40 of each). The
context is read before the brain first starts, again every 1.5 s until two reads agree (at most
8 reads), so the apps that announce themselves while MacHUD starts are in the first launch; it is
read again the same way when a companion that was running restarts, and a changed context
restarts it once more. `brain.machudToolsRequireApproval` (default false) makes each
MacHUD tool call ask first, shown on the reply card like any other approval; off, MacHUD's tools
run without asking and the agent's other actions keep the runtime's own approval policy. With
`machud-mcp` missing, or the setting off, the brain runs with neither.

`speakTypedReplies` (default false) speaks the replies to typed messages too; replies to spoken
turns follow `voice.speakReplies`.

The reply card under the orb has three states, `cardMode` in `state`. `peek` is the latest
exchange: it opens while a turn runs, stays 8 s after, and while the orb or the card is hovered.
With the pointer over the card it is `pinned`: it grows into the whole conversation, scrollable,
newest at the bottom (following new rows unless scrolled up), and stays until the pointer has
been off it for half a second. A click expands it: a panel about 640 points wide and 70% of the
screen's height, centered under the notch, over a scrim that dims the rest of the screen, with
a field for typing to the agent. Return sends, Shift-Return starts a new line, ↑ in an empty
field recalls the last typed message, ⌘K clears the field, ⌘Y and ⌘N allow or deny the newest
approval (Tab also reaches its buttons), and Esc, the close button or a click on the scrim
collapses it back to the peek; so does switching to another app, and a full-screen app folds a
pinned or expanded card back to the peek. The field takes the standard editing keys (⌘X, ⌘C, ⌘V,
⌘A, ⌘Z, ⇧⌘Z). The expanded panel is a non-activating panel made key, so typing goes to it
without the voice host becoming the active app; when it collapses it gives up key status, and
should the voice host have become active, the app that was in front is activated again. A send
the brain refuses comes back to the field, and failures show above it. Voice keeps working meanwhile:
the orb stays above the panel and a spoken turn appears in the same conversation. The orb's
right-click menu has Show Conversation, and `card` sets the state from a script.

The conversation is BrainKit's transcript of the brain's turns: what the user said (`kind`
`user`, `source` `voice` or `typed`), the reply (`reply`, `streaming` while the turn runs), tool
progress (`progress`, `step` `running`, `done`, `failed` or `denied`), approvals (`approval`,
with `approvalId`, `detail` and `decision` `pending`, `delivering`, `allowed`, `denied`,
`resolved` or `failed`) and interruptions or failures (`notice`, `isError`). Each row has an
`id` and the `turnId` it belongs to; a message the brain has not taken yet is `pending: true`
(it goes if the brain refuses it). A user row has `date`, when it was said (the take's start) or
typed, in ISO 8601 local time with its offset (`2026-10-03T12:04:07-04:00`), and a spoken one has
`trigger`, what started its take (below); rows saved without them have neither. The newest 200
rows are kept, readable by the user only, in
`$MACHUD_VOICE_CONVERSATION_FILE`, else `~/Library/Application Support/MacHUD/Voice/conversation.json`
(not while the brain cannot run, `MACHUD_VOICE_NO_BRAIN`), saved a second after a change and at once when a turn ends, so the
conversation and the last exchange's peek come back after a restart; a row's text is kept up to
20,000 characters. When the brain starts another conversation (a new session, another workspace
or runtime), the conversation starts again.

`feedTranscripts` (default true) sends each finished dictation's words (cursor or agent take,
punctuation and glossary applied) to MacHUD's `feed add text=… source=Dictation` on MacHUD's
control socket, which hands them to the apps that provide `text-feed` (Stash); `feedAgentReplies`
(default false) sends each finished agent reply as `source=Agent` with the prompt as `title`.
Sending never waits on MacHUD or fails a take.

`handsFree` (`{endOfTurn, pause, sensitivity}`) sets when a hands-free take (the orb, the wake
word, `action ask`) ends; a take held on the fn key ends when the key says so. With `endOfTurn`
`auto` (the default) the take is sent after `pause` seconds of quiet once speech was heard
(default 2; 1 to 4 in steps of 0.5, other values are brought to the nearest), plus 1.5 s while the
sentence may not be over: the latest partial transcript ends mid-thought (a trailing and, but, so,
because, or, um, uh, like, the, a, to, with, …, a comma or a dash), speech was heard after it
arrived, or none has arrived yet in the first 3 s of the take (streaming sends the first one
about 2.3 s in; without streaming there is no grace after that). The endpointer works on the
levels SpeakFree reports every 50 ms (per-buffer RMS / 0.15, unsmoothed). The room's floor is the
lowest level of the trailing 3 s times 1.2, updated on every level, so a quiet moment between
words pulls it down at once and a room that gets louder lifts it within 3 s (until then the new
noise can read as speech). Speech starts once the level has stayed at or above the threshold
(the floor times 2, 2.5 or 3 for `sensitivity` `high`, `medium` (default) or `low`, never below
0.018, 0.025 or 0.035) for 150 ms without falling below the quiet mark (halfway from the floor to
the threshold); a shorter rise is not speech. Speech ends once the level has stayed below the
quiet mark for 150 ms, and the quiet is counted from the start of that dip; a take never ends
while a rise may be the start of a word. Silence before any speech never ends a take by a pause.
With no speech detected 10 s into an automatic take it is thrown away (nothing is transcribed or
sent) and the orb says "Didn't hear anything", unless there was evidence of speech the threshold
missed (a loud start leaves no quiet to measure the floor by): a partial transcript with letters,
or levels at or above the sensitivity's minimum for 0.3 s in all. Then the take counts as heard
and ends by a pause from there. With `manual` silence never ends the take: a tap on the orb
or the fn key, or `action stop`, sends it. Either way a take stops after 120 s.

The wake word (`voice.wakeWordEnabled`) listens for `voice.wakePhrase` with that phrase's model.
It wakes once `voice.wakeFrames` consecutive 80 ms frames (1 to 4, default 2) score at or above
`voice.wakeThreshold` (0.05 to 0.95, default 0.5; higher wakes less often), so a sound that
reaches the threshold for a single frame does not wake it. With `voice.wakeConfirm` (default
true) a wake starts nothing until the dictation's speech model, on this Mac, has transcribed what
the listener heard (up to the last 2.5 s) and the phrase's words are in it, in order, as whole
words (case and punctuation ignored: "Hey, Jarvis." is the phrase, "Hey Javier", "Jarvis" or
"Hey Javis" is not). Meanwhile nothing shows, a reply being spoken goes on and the listener is
quiet; this takes about 130 ms. The speech model transcribes one thing at a time, so a wake that
comes while a take is still being transcribed, or while an earlier wake's check is still running
(one the time limit gave up on), waits for that first, within the same time limit. Confirmed, the take starts as any wake's does, stopping a reply
being spoken. Not confirmed, nothing shows or stops and nothing is said: the wake writes its
journal line and its log line (`The wake phrase was not confirmed`, never the words) and the
listener listens again with its quiet period. A wake that cannot be confirmed counts as not
confirmed and says why in its journal line and in `wakeProblem`: no speech model (`Download the
speech model to confirm the wake phrase.`), one still loading after launch (it is loaded for the
next wake), a transcription that failed, a take still being transcribed at the end of the 1.5 s
(`The speech model was still transcribing the last take, so the wake phrase could not be
confirmed.`), or no answer within 1.5 s. The audio is held in memory
until the answer and let go: it is never written, logged or sent, and neither are the words. With
`voice.wakeConfirm` false the detection alone starts the take. `voice.wakeConfirm` is the voice
host's own key, kept inside `voice` beside VoiceKit's.

`lastTakeEnd` says how the latest hands-free take ended and what started it: `{reason, seconds,
quietMs?, floor?, threshold?, pause?, grace, trigger}`. `reason` is `pause`, `maximum`,
`nothingHeard`, `stop` (a tap or `action stop`), `cancelled`, `failed` (the dictation failed) or
`dictation` (it ended by itself); `seconds` is the take's length; `quietMs` the quiet since the
last speech; `floor` and `threshold` the levels at the end; `pause` the quiet the take needed
(absent with `manual`) and `grace` whether it included the 1.5 s.

`trigger` is what started a take: `{"source": "wake", "score": 0.973, "phrase": "Hey Jarvis",
"frames": 2, "peak": 0.991, "confirmed": true, "confirmMs": 142}` (the wake word: the score of the
frame that completed the detection, 0 to 1, the phrase, and the run it completed, `frames` in a
row with `peak` the highest score among them, absent from a line journaled before the run was
recorded; `confirmed`, whether the speech model heard the phrase, false also when it could not
tell, and `confirmMs`, how long it took to answer, both absent when no answer was had:
`voice.wakeConfirm` off, or the wake refused before one), `{"source": "orb"}` (a click
on the orb, or the orb pressed through accessibility), `{"source": "socket", "action": "ask"}`
(`action name=ask`, `click` or `dictate`) or `{"source": "key", "gesture": "primary"|"alternate",
"retargeted": false}` (the fn key: the gesture that began the take, and whether a later gesture
moved it to the other target).

Every take is journaled once it is known what became of it, one JSON object per line, in
`takes.jsonl` beside the conversation file (`~/Library/Application Support/MacHUD/Voice/takes.jsonl`,
or `<name>-takes.jsonl` beside a `$MACHUD_VOICE_CONVERSATION_FILE` named `<name>-conversation.json`,
or `<file name without its extension>-takes.jsonl` beside one with any other name),
whether or not the brain can run. The newest 1,000 lines are kept, readable by the user only; a
file there that is not a journal (not text, or no line in it is a take) is never written over:
the next take moves it aside as `takes.jsonl.unreadable-<yyyyMMddTHHmmss>` and starts a new one.
A line is `{date, trigger, mode, seconds?, end?, outcome, reason?, characters?}`: `date` when the
take started (ISO 8601, as above), `mode` where its words were meant to go (`agent` or
`dictation`), `seconds` and `end` how long it recorded and why it stopped (`reason` above), and
`outcome` what became of it: `sent` (the brain took it as a turn), `typed` (typed at the cursor: a
dictation, or an agent take started by the fn key, the orb or the socket that the brain could not
take then, with the notice as `reason`, such as `The agent is still working — pasted instead`),
`dropped` (an agent take the wake word started that the brain could not take then: the brain off,
a problem it has, or the agent still working; it is typed nowhere, the orb shows the notice for
3 s and the line has it as `reason`: `Heard you, but the brain is off`, `Heard you, but the agent
cannot take it: <the brain's problem>`, `Heard you, but the agent is still working`; agent words
from a take the host has no record of are dropped the same way and only logged, since it may have
been the wake word's),
`nothingHeard` (no speech, or the words came out empty), `refused` (it never recorded, or the
brain refused the turn: `The brain did not take the turn (409)`, the companion's status code,
never its own words), `cancelled` (thrown away, or still in flight when the voice host quit: `The
voice host quit`; a turn the brain had not taken by then counts as in flight) or `failed` (the
dictation failed; `reason`). `characters` counts what was sent, typed or dropped; the words
themselves are never kept. A dropped take's words still reach the text feed with
`feedTranscripts`, as every finished take's do.

A take the host refuses before it records is a line too, with no `seconds` or `end`: voice off,
muted (the socket's `ask` and `dictate`), the brain off or unable to take a turn, the agent still
working, a take already recording, or the dictation refusing to start. So is each wake detection
that starts no take, with its score. A detection that arrives when no listener is wanted (voice
off, muted, the wake word off, a take recording), that was on its way from a listener stopped or
replaced since (`From a wake listener stopped or replaced since`) or that is not of the phrase
listened for (`Not the wake phrase listened for`) is refused before anything else: it writes its
line and its log line and changes nothing, not the reply being spoken, the orb or the listener.
One that comes while another is being confirmed (`Another wake is being confirmed`) is refused
the same way, and the listener is re-armed. So is a wake whose phrase is not confirmed (above). A wake whose listener stops or is replaced while it is
being confirmed (a take started meanwhile, a mute, new settings) is refused at that moment, with
that reason and no answer, so the listener started again hears the next one. A confirmed wake from the
listener running now is refused as any other take start is: the brain off or unable to take a
turn, or the agent still working (`The agent is still working`), which stops a reply being
spoken and shows on the orb.

The voice host logs each take's start, end and outcome (counts, never words), and the wake
listener's start, stop and failures, to the unified log at notice level with every value public:
subsystem `com.jrisberg.machud.voice`, category `take`
(`log show --predicate 'subsystem == "com.jrisberg.machud.voice" AND category == "take"'`). A run
of listener failures with the same reason is logged once, when it begins (again if the reason
changes), and its end once the listener listens again, with how many restarts it took.

`state` is `{phase, inputLevel, partialTranscript, card?, hiddenForFullScreen, brainAvailable,
brainProblem?, sessionKey?, sessionProvider?, activeRuntime?, wakeListening, wakeProblem?, muted,
gesturePending, cardMode, lastTakeEnd?}`; `cardMode` is the reply card's state (see above). `activeRuntime` is the runtime the brain companion reports running (`codex`,
`hermes`, `claude` or a runtime plugin's id), absent while none is connected.
`wakeListening` is true while the wake word is armed; it pauses while a take records and listens
again after. There is one listener for the phrase's model, `voice.wakeThreshold` and
`voice.wakeFrames`: it keeps its model loaded while paused (the microphone closes) and other
settings replace it. After a wake that is refused (its phrase not confirmed or not checked, the
brain off or unable to take a turn, the agent still working) the same listener is re-armed at
once, with the microphone kept open, and drops the next second of what it hears, so the rest of
the sound that woke it cannot wake it again; the re-arm is not logged on its own. When the
dictation refuses to start a wake's take instead (no speech model), the listener, paused for the
take, is started again, with no quiet period. While the wake word is on (and voice is on and not
muted) but not listening,
`wakeProblem` says why: its phrase's model is not downloaded (`Download the Hey Jarvis model to
use the wake word.`), is downloading or failed to, the microphone is not allowed, or listening
stopped (an audio device change it could not recover from); turning the wake word on shows it
briefly under the orb too. A listener that could not start or stopped by itself because of its
audio (the input device changed, the microphone was refused or stopped, detection fell behind) is
started again 2 s later, then 10 s after that, then every 60 s, while the wake word is still
wanted and no take is recording; the step starts over at 2 s after the listener has listened
for 60 s before failing again, or when the voice settings change. A phrase without a model or a model that will not load is not
retried on a timer: it waits until the model changes (is downloaded or installed) or the voice
settings change. `wakeProblem` gives the reason it stopped until it listens again, also through a
take (during it and after, while the listener starts again) and after a mute (absent while muted,
back from the unmute); new voice settings start the listener afresh and clear it. While the
listener listens, `wakeProblem` is why the latest wake could not be confirmed (above), until a
wake's words are had again, `voice.wakeConfirm` is turned off or the voice settings change; it
is not shown under the orb, since the wake may have been anyone talking.
`brainAvailable` is true
when the brain can take a turn; otherwise `brainProblem` says why, in words for the user: voice
or the brain is off, the brain companion's own reason (`Choose a workspace folder for the
agent.`, a missing Node.js), the chosen runtime's tool is not installed (`Codex is not
installed.`), or it is starting, connecting or restarting. A problem the user has to fix refuses
an agent take with that reason; starting, connecting and restarting do not. `sessionKey` is the
brain's current session when its runtime drives one other apps show too (BrainKit's
`sessionKey`, in the runtime's own form), and `sessionProvider` the app MacHUD opens it in, once MacHUD has named
one (`sessions providers`); the reply card then offers "Open in <app>". `phase` is `{"name": …}`, one of `idle`, `listening`, `transcribing`,
`working`, `awaitingApproval`, `speaking`, `failed`, `notice`, plus `"mode": "dictation"|"agent"` for
`listening` and `transcribing` and `"message"` for `failed` or `notice` (a brief informational confirmation).
While recording, `microphoneProblem` appears in the state and under the orb if usable audio
stops arriving. While the take stays open with no working input, the recorder keeps retrying
after its initial attempts. The warning clears when input recovers or capture ends.
`card` is `{prompt, reply,
progress[], approval?: {id, summary, detail}, spokenUpTo?}`: while the reply is spoken the card shows
it only up to `spokenUpTo` (`Character`s of `reply`, the end of the part being said), so the text
appears in step with the voice; `reply` is always the whole reply so far, and the pinned and
expanded conversation always show all of it. When a turn that will be spoken is submitted, the
reply voice is warmed up (Kokoro loads its model) while the brain thinks. `gesturePending` is true from the fn press that
begins a take until the gesture is decided: the press outlasts a tap (dictation), the double-tap
window after a tap lapses (dictation, or a discarded tap in hold mode), a second press moves the
take to the agent, or the take ends. The orb shows its armed look meanwhile and commits to the
waveform or the agent's pulse once it is false. It is never true with the agent gesture off, or
for a take started by the orb, the wake word or the socket.

The `state` reply also has `orb`, read when asked (it is not part of the `state` events):
`intended` is `shown`, `tuckedInsideNotch` or `hiddenForFullScreen`. For full screen, `hiddenBy` is the window
that made its screen full screen as HUDKit's full-screen check saw it (a drawn layer-0 window of
the frontmost app whose bounds fill the screen): `{id, pid, app, frame, layer}`, the window
server's window number, the owning process and its app name, the window's bounds and its level;
it is absent if the check named no window. `window` is the orb's window as AppKit has it:
`{number, isVisible, isOnActiveSpace, alpha, frame, level, screen {id, frame, hasNotch}}`, where
`number` is the window number HUDKit's presence log uses (`#<number>`) and `screen` is the display
the orb is anchored to; a headless voice host (`MACHUD_VOICE_HEADLESS=1`) has none. Frames are
`{x, y, w, h}` in points, AppKit screen coordinates (origin at the bottom left of the primary
screen).

The orb's window is kept in step with what the host intends. Once a desktop switch, a wake or a
display change has settled (HUDKit's `HUDEnvironmentMonitor`: 0.35 s after the last notification
of a burst), the voice host reads the orb's screen again after a wake or display change, then
orders in at full opacity an orb meant to be shown whose window is ordered out, or is not opaque
while no fade runs, and orders out one meant to be hidden whose window is still in once its fade
is over. Keeping the window on the desktop being shown is HUDKit's (its presence keeper). The
voice host logs each show and hide of the orb with its reason (for a full-screen app, the window
above), each repair, and the screen and geometry the orb is anchored to at start and whenever they
change, to the unified log at notice level with every value public: subsystem
`com.jrisberg.machud.voice`, category `orb`
(`log show --predicate 'subsystem == "com.jrisberg.machud.voice" AND category == "orb"'`). A check
that finds the window as intended logs nothing.

The host reads its environment: `MACHUD_VOICE_SOCKET` (its socket), `MACHUD_CONFIG` (the folder
of that path holds `voice.json`), `MACHUD_VOICE_PARENT_PIPE=1` (exit when stdin reaches end of
file), `MACHUD_NO_HOTKEYS` (no fn key tap), `MACHUD_VOICE_NO_MIC=1` (simulated capture, the
microphone is never opened), `MACHUD_VOICE_NO_BRAIN=1` (the brain never starts),
`MACHUD_VOICE_HEADLESS=1` (no orb on screen), `MACHUD_VOICE_NO_SPEECH=1` (replies and `say` make
no sound), `MACHUD_VOICE_MODELS_DIR` (where downloaded models are kept),
`MACHUD_VOICE_HISTORY_DIR` (MacHUD's own history folder), `MACHUD_VOICE_CONVERSATION_FILE` (where
the conversation with the agent is kept, and the take journal beside it), `SPEAKFREE_CONFIG_DIR` (SpeakFree's
config folder, for its `saveRecordings` and a shared history),
`MACHUD_VOICE_KEYCHAIN_SERVICE` (the Keychain service for secrets) and `MACHUD_SOCKET` (MacHUD's
control socket, for `open-session` and `feed add`).

## Diagnostics

`diagnose` (also the status menu's **Advanced › Save Diagnostics**, and the MCP tool `machud_diagnose`) writes one
JSON file that holds what the window server and AppKit know about the family's windows, for the day
something on the HUD (the voice orb, the tool dock, a widget) vanishes or sits on the wrong desktop.
Run it before relaunching anything: a relaunch clears the state it records. It reads only: no window
moves and no setting changes. The reply is `{"ok": true, "path": ..., "anomalies": [...]}`.

The file is `~/Library/Logs/MacHUD/diagnose-<yyyyMMdd-HHmmss>.json` (local time; a second snapshot in the
same second gets a `-2` suffix), readable by the user only. The newest 20 `diagnose-*.json` files stay;
older ones are removed and nothing else in the folder is touched. An isolated instance (see Running several
instances) writes to a `diagnostics` folder beside `MACHUD_CONFIG`, or, with only `MACHUD_SOCKET`, to
`<socket path without extension>-diagnostics`, never to the real folder.

Top-level keys:

| Key | Holds |
| --- | --- |
| `createdAt` | UTC timestamp |
| `machud` | `version`, `build`, `pid`, `launchedAt`, `isolated` |
| `displays[]` | `name`, `id`, `persistentID`, `primary`, `frame`, `visibleFrame`, `spaces {identifier, all[], current, currentIndex, currentIsFullScreen}`: the display's desktops by `ManagedSpaceID` in Mission Control order (the list is `com.apple.spaces` as the Dock last wrote it, the current one is read live) |
| `frontmostApp` | `name`, `pid` |
| `processes[]` | MacHUD, then the voice host (`MacHUDVoice`), then every running sibling app (the apps MacHUD discovered and any other running application whose bundle identifier starts with `xyz.machud.`): `role`, `name`, `pid`, `bundleID`, and `windows[]` for each window the window server lists for that pid (`CGWindowListCopyWindowInfo` with every window, ordered-out ones and every desktop included): `id`, `level`, `alpha`, `onScreen`, `frame`, `spaces[]` (null when the window server cannot say), `display`. MacHUD's own windows also carry `appKit {identifier or title, class, isVisible, isOnActiveSpace, alpha, level, collectionBehavior, collectionBehaviorNames[], frame}`, and `appKitWindowsNotListedByTheServer[]` holds AppKit windows the server does not list |
| `fullFrameWindows[]` | on-screen layer-0 windows of any app whose frame equals a display's full frame (the test the voice orb's full-screen check applies): `app`, `pid`, `id`, `alpha`, `frame`, `display`, `ownedByFrontmost` |
| `replies` | the replies of `tooldock`, `widgets list`, `voice status` and `voice state` as `tooldock`, `widgets`, `voiceStatus` and `voiceState` (null for one that could not be gathered). `voice state` has its `card` and `partialTranscript` removed (they hold dictated and spoken text), named in `redacted` |
| `anomalies[]` | the same sentences the reply carries |

Frames are Cocoa screen points like the other verbs'. Window titles of other apps are never read, and MacHUD's
own are named only when a window has no identifier.

`anomalies[]` names:
- a MacHUD window AppKit calls visible that the window server does not list as on screen (or at all) while
  AppKit places it on the active desktop or it joins all desktops. The window server's list lags AppKit until
  the run loop turns, so a mismatch is read again about 0.3 s later and reported only if it still holds (the
  reply takes that long only then);
- a family window on some desktops of its display but not the one showing: when it is on two or more of them
  (an all-desktops window missing the showing one), or, not at layer 0 and on a single desktop, when it is
  meant to be seen: a MacHUD window AppKit calls visible, a hover panel its app reports shown and not parked
  (the app's panel state MacHUD holds), or a desktop-level window of an app with a widget placed. A dormant
  panel, ordered out and merely remembering the desktop it was last shown on, is not an anomaly. Not
  evaluated while the display shows a full-screen app's desktop;
- a voice host that reports the orb hidden for a full-screen app, naming the window that fills the screen or
  saying none does;
- a voice host that is not connected (not when voice is off or not part of the build);
- a connected voice host with windows, none of them on screen (not while the orb is hidden for a full-screen
  app, which the item above reports; a muted voice host still shows its orb).

The status menu's **Advanced › Save Diagnostics** item (below Reload Config) runs the same code, then shows a toast
(`Diagnostics saved. Nothing looks wrong.` or `Diagnostics saved. 2 things look wrong.`; `Could not save
diagnostics` with the reason on a failure) and selects the file in Finder. The verb never reveals the file.

## MCP tool server

`Contents/Helpers/machud-mcp` serves MacHUD to agents as an MCP tool server over stdio, using the
commands above on this socket (`MACHUD_SOCKET`, else the contract socket). Its tools and protocol
are in [MCP.md](MCP.md).

## Lifecycle

| Command | Effect |
| --- | --- |
| `quit` | terminate the app |

## Files

- `~/.config/machud/layouts.json` — layouts, loadouts, hotkeys, trigger, grid, browser, apps, menuBar, toolDock, spaces, widgets. Hot-reloaded
  on save (atomic or in place). An isolated copy keeps its own (see Running several instances).
  `spaces`: `{"policy": "bring"}` (or `launchNew`, `leave`): what apply does with a window on a desktop that is not
  showing while multi-desktop loadouts are on (see Multi-desktop loadouts (experimental)).
  `menuBar`: `{"enabled": false, "autoCollapseSeconds": 10, "hotkey": {"key": "b", "modifiers": ["control", "option"]}, "consumeSiblings": true}`,
  every key optional (these are the defaults). The hotkey can also be given as `hotkeys.menuBar`; `menuBar.hotkey`
  wins, and `{"key": ""}` turns it off. It is only registered while `enabled`.
  `apps`: `{"searchPaths": ["~/dev/*/build"], "autoLaunch": ["<bundle id>"], "standardDirectories": true, "known": ["<.app path>"]}` —
  extra directories to scan for MacHUD apps (`~` and globs expand), apps to keep running, whether to scan
  /Applications and ~/Applications at all, and the bundles announced with `apps announce` (MacHUD maintains it). Run `apps rescan` after changing it. Any other key is a
  bundle id with per-app settings: `{"placement": {...}}` (see Sibling apps).
  `browser` is a bundle id: a Chromium gets a `--app=` window, Arc and Safari get an ordinary
  browser window. Unset means the system default browser decides the host of new web occupants.
  `toolDock`: `{"enabled": true, "position": "bottom", "autoHide": false, "iconSize": 44,
  "magnify": true, "screen": "<display name>"}`, every key optional (these are the defaults; `screen`
  absent means the main display). An `edge` key is read as that edge's position (and `offset`
  ignored); neither is written.
  `startupLoadout`: the name of a loadout applied at launch (see HUD loadouts).
  `askToReapplyOnDisplayChange`: `false` by default; `true` offers a confirmation before
  reapplying the active loadout after a monitor connects or disconnects.
  `experimental`: `{"multiDesktopLoadouts": false, "spacesPrivateAPI": false}`, every key optional (these are
  the defaults). `multiDesktopLoadouts` turns on loadouts that span several desktops or displays (see
  [Multi-desktop loadouts (experimental)](#multi-desktop-loadouts-experimental)); `spacesPrivateAPI` lets such an apply try SkyLight's private
  move-to-desktop call for a window on another desktop.
  `catalog`: `{"url": "https://jamesrisberg.github.io/machud/catalog.json", "installDir": null, "refreshHours": 6}`,
  every key optional (these are the defaults). `url` may be `file://` or a path; `installDir` replaces the
  /Applications-else-~/Applications choice and is also searched for apps (see App catalog).
  `hotkeys.loadoutMenu` (default ⌃⌥Space) held shows the loadout wheel; `hotkeys.tapMilliseconds` (default
  200, kept within 50...1000) is how soon a release counts as a tap, which does not show it.
  `hotkeys.dock` (default ⌃⌥D) shows and hides the tool dock; `hotkeys.widgets` (default ⌃⌥W,
  `{"key": ""}` turns it off) reveals the desktop widgets.
  `widgets`: every placed widget, on the layout grid (see Desktop widgets).
- `~/.config/machud/voice.json` — the voice host's settings (see Voice). The voice host writes
  it; MacHUD reads only `enabled`, to decide whether to start it.
- `~/.config/machud/state/catalog.json` — the last catalog fetched; `state/onboarding.json` records the onboarding (`status`, `step`).
- `~/.config/machud/state/tooldock.json` — frames of panels dismissed from the tool dock (restored by summon).
- `~/.config/machud/state/launches.json` — how often each app was launched from the search bar, and whether
  Alfred's history has been added (see Search bar).
- `~/Library/Logs/MacHUD/diagnose-<yyyyMMdd-HHmmss>.json` — `diagnose` snapshots, the newest 20 (see Diagnostics).
- `~/Library/Application Support/MacHUD/docks.json` — where each dock strip sits (`HUDDockRegistry`);
  `MACHUD_DOCKS_FILE` overrides it.
- `~/Library/Application Support/MacHUD/host.json` — this MacHUD hosts the siblings' menus
  (`HUDMenuHost`, see Menu bar consolidation); removed on quit. `MACHUD_HOST_FILE` overrides it.

## Running several instances

Set `MACHUD_SOCKET`, `MACHUD_CONFIG` and `MACHUD_NO_HOTKEYS=1` to run an
isolated copy (used for tests) alongside the real one. An isolated copy does not
watch window drags (the real one already snaps them); `MACHUD_DRAG=1` turns its
drag snapping back on. Its config is the file `MACHUD_CONFIG` names; with only `MACHUD_SOCKET` it is
`<MACHUD_SOCKET without its extension>-config/layouts.json`, so an isolated copy never reads or saves
`~/.config/machud`. Its `state/` folder is beside the config. Its tool dock publishes to
`docks.json` beside the config (or `MACHUD_DOCKS_FILE`), not the shared file, and its
`host.json` there too (or `MACHUD_HOST_FILE`), so it never hides
the real siblings' icons. Its `diagnose` snapshots go to a `diagnostics` folder beside `MACHUD_CONFIG` (else
beside the socket), not to `~/Library/Logs/MacHUD`.
Its voice host listens on `$MACHUD_VOICE_SOCKET`, else `<MACHUD_SOCKET>-voice.sock` (else
`machud-voice.sock` beside `MACHUD_CONFIG`), never the real one's, and inherits the isolation
variables; with only `MACHUD_SOCKET` it is given `MACHUD_CONFIG` set to the derived config, so its
`voice.json` is beside that. MacHUD also starts it with `MACHUD_VOICE_NO_MIC=1`, `MACHUD_VOICE_NO_BRAIN=1`,
`MACHUD_VOICE_HEADLESS=1` and `MACHUD_VOICE_NO_SPEECH=1` (no microphone, no brain, no orb, no
sound), `MACHUD_VOICE_MODELS_DIR=<voice socket without its extension>-models` (never the real
models folder) and `MACHUD_VOICE_HISTORY_DIR=<voice socket without its extension>-history`
unless `MACHUD_VOICE_LIVE=1`, with
`MACHUD_VOICE_CONVERSATION_FILE=<voice socket without its extension>-conversation.json` (live or
not, unless set; its take journal is `<voice socket without its extension>-takes.jsonl`), and
with `MACHUD_VOICE_KEYCHAIN_SERVICE=com.jrisberg.machud.voice.isolated` unless that variable is
already set, so a test instance never touches the real Grok key.

An isolated copy does not show the onboarding at launch unless `MACHUD_FIRST_RUN=1`, and its
onboarding never asks macOS for permissions or opens System Settings. To try installs,
give it a `catalog` with a `file://` `url` and a temporary `installDir`.
`MACHUD_INSTALL_SKIP_GATEKEEPER=1` skips the `spctl` check so a dev-signed zip installs:
**test-only**, never set it for normal use.
