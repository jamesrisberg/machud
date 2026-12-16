# MacHUD MCP tool server

`machud-mcp` serves MacHUD to an agent as a [Model Context Protocol](https://modelcontextprotocol.io)
tool server over stdio. It ships inside MacHUD as `Contents/Helpers/machud-mcp` (built by
`./build.sh`, `HUD_HELPERS`); in a `swift build` it is `.build/<config>/machud-mcp`. The voice host
hands it to its brain; any MCP client can run it:

```sh
claude mcp add machud -- /Applications/MacHUD.app/Contents/Helpers/machud-mcp
```

It talks to MacHUD only through the control socket ([API.md](API.md)): `MACHUD_SOCKET` when set,
else MacHUD's contract socket (`~/Library/Application Support/MacHUD/sockets/machud.sock`). stdout
carries protocol messages only; one diagnostic line goes to stderr. It exits when stdin closes.

Source: `Sources/MacHUDMCPCore` (`MCPServer` the protocol, `MacHUDTools` the tools, `AppWatcher`
the tool list's updates, `SocketTransport` the socket), `Sources/MacHUDMCP/main.swift` (the stdio
loop). Tests: `Tests/MacHUDMCPTests`, against a fake MacHUD socket, including the built binary over
real stdin/stdout.

## Protocol

Newline-delimited JSON-RPC 2.0, one message per line. Both protocol eras are served:

- **Legacy** (`2025-11-25`, `2025-06-18`, `2025-03-26`, `2024-11-05`): `initialize` answers with the
  version the client asked for when it is one of those, else `2025-11-25`, plus `capabilities
  {tools: {listChanged: true}}`, `serverInfo {name: "machud", title: "MacHUD", version}` (the
  enclosing MacHUD's version, `dev` outside a bundle) and `instructions` (a paragraph on what
  MacHUD is and to call `machud_status` first). After `initialize`, the server sends
  `notifications/tools/list_changed` whenever the tool list differs from the one last listed.
- **Modern** (`2026-07-28`): no handshake. A request naming a version in
  `_meta["io.modelcontextprotocol/protocolVersion"]` gets `resultType: "complete"` in its result;
  an unsupported version gets error `-32022` with `data {supported, requested}`.
  `server/discover` returns `supportedVersions`, `capabilities`, the server info under
  `_meta["io.modelcontextprotocol/serverInfo"]` and `instructions`. `subscriptions/listen` with
  `notifications.toolsListChanged: true` stays open and carries `list_changed` notifications
  tagged `_meta["io.modelcontextprotocol/subscriptionId"]` (the listen request's id);
  `notifications/cancelled` for it ends the stream with a `complete` result. A listen without
  `toolsListChanged` completes at once (tools are all this server notifies about).

Also `ping`. Unknown methods get `-32601`, an unknown tool `-32602`, a line that is not JSON
`-32700`. Requests are handled concurrently (a loadout apply can take seconds), so replies can
come back in a different order than the requests.

A tool call's result is `{content: [{type: "text", text}], structuredContent?, isError}`: on
success `text` is MacHUD's reply as JSON (without `ok`) and `structuredContent` the same object; a
missing or wrong argument, MacHUD's `ok: false` (its `error` as the text) or MacHUD not running
(`MacHUD is not running (no socket at …)`) is `isError: true`, so the agent can correct itself.

Each tool carries `annotations` (`readOnlyHint`, `destructiveHint`, `idempotentHint`,
`openWorldHint: false`).

## Tools

| Tool | Arguments | MacHUD commands |
|---|---|---|
| `machud_status` | | `apps`, `panels`, `screens`, `loadouts`, `status`, `widgets`, `tooldock`, `park list`, `voice status` and `voice state`: `apps[] {app, name, health, running, outdated, outdatedReason?, olderContract, actions[], commands?[], panels[] {id, title, kind, visible, capabilities, actions}, widgets?[]}` (`panels` hover and windowed only, `commands` as `list_app_actions` gives them for apps declaring manifest commands, `widgets` the widget types it serves), `screens[] {index, name, main, builtin, w, h, spaces, currentSpace}`, `loadouts` (as `list_loadouts`'s `loadouts`; `loadoutsHeldBack` and `loadoutsHeldBackNote` as its `heldBack` and `heldBackNote`), `widgets {editing, revealed, placed[] {instance, app, type, size, display, layer, missingType?, problem?}}`, `toolDock {enabled, position, visible, autoHide, screenName}`, `parked[]`, `voice {status, connected, muted, phase, brainAvailable, brainProblem, sessionKey, sessionProvider, wakeListening}`. A part MacHUD cannot give is named in `unavailable {part: why}`; MacHUD not running fails the call |
| `machud_diagnose` | | `diagnose`: `{path, anomalies[]}`. Saves a snapshot of where every MacHUD-family window really is (the window server's and AppKit's view, displays and desktops, full-screen windows, and the tool dock's, widgets' and voice host's state without dictated or reply text) to `~/Library/Logs/MacHUD/diagnose-<timestamp>.json` and lists what looks wrong. Call it before restarting anything. Changes nothing on screen or in any setting (not `readOnlyHint`: it writes the file and keeps the newest 20). See API.md, Diagnostics |
| `list_loadouts` | | `loadouts`, `status`: `loadouts[] {name, layout?, windows, screens?, hud, hotkey?, startup, lastApplied}` (`lastApplied` is `status`'s `activeLoadout`), and `heldBack` / `heldBackNote` when MacHUD leaves out loadouts that span several desktops or displays (multi-desktop loadouts off) |
| `apply_loadout` | `name`, `clear?`, `screen?`, `dry_run?` | `apply loadout= [clear=1] [screen=] [plan=1]`: arranges one screen, the display the pointer is on (or `screen`), on the desktop showing, then the loadout's HUD part |
| `capture_loadout` | `name`, `all_screens?` (experimental), `screen?`, `hud?` (`none` the default, `include`, `only`) | `capture name= [screens=all \| screen=] [hud=1 \| hud=only]`: saves the screen the user is looking at, the display the pointer is on (or `screen`), as it is on the desktop showing, replacing a loadout of that name |
| `show_panel` / `hide_panel` | `app`, `panel?` | `summon id=<app>/<panel> reason=hover` / `dismiss id=<app>/<panel>` (the tool dock's show and hide: remembered frames, hover panels by their button; `reason=hover` keeps showing a panel from taking keyboard focus) |
| `toggle_panel` | `app`, `panel?` | `panels`, then `summon id=<app>/<panel> reason=hover` or `dismiss id=<app>/<panel>` by the panel's `visible` |
| `list_app_actions` | `app` | none (the apps last read): `{app, name, health, running, outdated, outdatedReason?, olderContract, actions[], commands?[] {id, title, help?, input? {arg, placeholder?}, confirm, trigger, palette, runnable, notRunnableReason?}, panels[] {id, title, kind, capabilities, actions}, widgets?[]}`. For apps declaring manifest `commands`, `commands` lists `usableCommands` with `agents: true` (marking `trigger: "hold"` commands `runnable: false`); `actions` omits verbs backed by `agents: false` or hold-only commands. Apps without `commands` omit `commands` and list their legacy action verbs |
| `app_action` | `app`, `verb` (command id or action verb), `args?` (an object; values sent as strings), `confirmed?` (boolean, default `false`) | Command ids route through `HUDCommand.request(origin: .palette, …)`: action commands send `apps perform app= verb= <args>` (fixed command `args` plus optional `input.arg`), panel commands send `summon id=<app>/<panel> reason=hover` (no focus steal). Bare verbs send `apps perform app= verb= <args>`. Commands with `agents: false` and `trigger: "hold"` (and bare verbs backing them) are refused; `confirm: true` commands (and bare verbs backing them) require `confirmed: true`. Command ids accept only their declared `input.arg` (or no args); bare verb `args` may not use `action`, `_`, `perform`, `app`, `verb` or `name` |
| `tool_dock` | `action?` (`state`, `show`, `hide`, `position`), `position?` (the eight `HUDDockPosition`s), `screen?` | `tooldock action=…` |
| `park_window` | exactly one of `region`, `window`, `app` (+ `title?`); `edge?`, `peek?` | `park id=<region> \| window= \| app= [title=] [edge=] [peek=]` |
| `unpark` | `id?` | `unpark [id=]` |
| `open_session` | `id` | `sessions open id=` |
| `feed_add` | `text`, `source?` (default `Agent`), `title?` | `feed add text= source= [title=]` |
| `say` | `text` | `voice action name=say text=` |
| `list_widgets` | | `widgets list` and `widgets types`: `{editing, revealed, grid, instances[], types[]}` as those commands give them |
| `add_widget` | `type`, `app?`, `size?`, `screen?`, a position: `x?` and `y?` (fractions 0-1 of the visible frame from its top-left) or `col?` and `row?` (layout-grid line indices); each pair both or neither, not both pairs; `layer?` (`desktop`, `float`), `settings?` (an object) | `widgets add type= [app=] [size=] [screen=] [x= y= \| col= row=] [layer=] [settings=<JSON>]` |
| `change_widget` | `instance`, `action` (`remove`, `move`, `resize`, `layer`, `settings`); for move `x` and `y` or `col` and `row` (as for `add_widget`), `screen?`; for resize `size`; for layer `layer`; for settings `settings` (an object, `null` removes a key) | `widgets <action> instance= …` |
| `widget_mode` | `mode` (`edit`, `reveal`), `state?` (`on`, `off`, `toggle`; default toggle) | `widgets edit\|reveal state=` |

`app` is an app's bundle id (the schema's `enum` lists the discovered apps) or its name. `panel`
defaults to the app's first panel and may be the panel id or title; only hover and windowed
panels count (an app that serves only widgets has none, and the panel tools say so). An app's
**commands** are the usable commands its manifest declares with `agents: true`; `trigger: "hold"`
commands are listed with `runnable: false` and refused by `app_action`. An app's **action verbs**
are its manifest panels' `verbs` minus the panel verbs every app handles through `panel` (`show`,
`hide`, `toggle`, `frame`, `mode`) and minus verbs backed by `agents: false` or hold-only commands.
Any command with `confirm: true`, and any bare verb that backs a `confirm: true` command, requires
`confirmed: true` in `app_action`. Showing a panel from MCP (`show_panel`, `toggle_panel`, or a
panel command through `app_action`) sends `summon` with `reason=hover` so it does not take keyboard
focus. An app not in the list last read from MacHUD is looked up once more before the call fails.

## Loadouts

A loadout is one screen. `capture_loadout` saves the windows on the display the pointer is on (or
`screen`), on the desktop showing, and optionally the HUD (the tool dock's position and the
running apps' panels: `hud` `include` or `only`; the default `none` leaves them out).
`apply_loadout` arranges that display on the desktop showing; it switches desktops only to fetch
the window of an app that has a single window and cannot open another, and `dry_run` returns the
placement plan without moving anything (see [API.md](API.md#placement-plan)). An apply moves the
user's windows, and its reply lists each slot's result.

### Multi-desktop loadouts (experimental)

Loadouts that span several displays or desktops are experimental and off by default. The setting
is `experimental.multiDesktopLoadouts`, titled **Multi-desktop loadouts**, in the Experimental
section of MacHUD's settings window (or `settings set experimental.multiDesktopLoadouts=true` over
the socket); it takes effect at once. It turns on, for these tools: loadouts that span several
displays or desktops (listed, applied and previewed), and `capture_loadout` with `all_screens`
(every display into one loadout). With it off:

- `list_loadouts` leaves such loadouts out and says how many in `heldBack` and `heldBackNote`;
  `machud_status` carries the same as `loadoutsHeldBack` and `loadoutsHeldBackNote`.
- `apply_loadout` (and its `dry_run`) of one by name, `capture_loadout` with `all_screens`, and
  a capture into the name of a hidden loadout are tool errors that name the setting
  (`isError: true`).

## The tool list follows the apps

The descriptions of `show_panel`, `hide_panel`, `toggle_panel`, `list_app_actions` and
`app_action` name the discovered apps (and `app_action` their runnable command ids and unblocked
action verbs, omitting `agents: false` and hold-only entries), and `app` is an
`enum` of their ids. At start the server reads `apps` once, then follows MacHUD's `subscribe`
stream of `state` events (pushed on every panel change and whenever an app is discovered,
announced or forgotten). 0.3 s after events settle it reads `apps` again; when the apps differ and
the tool list differs from the one the client last listed, it sends `list_changed`. While MacHUD is
not running, or after the stream ends, it tries again every 5 s; tools called meanwhile answer
`MacHUD is not running`.
