<p align="center">
  <img src="docs/images/icon.png" width="112" alt="OpenChamber icon">
</p>

<h1 align="center">OpenChamber for Droppy</h1>

<p align="center">
  Your <a href="https://github.com/openchamber/openchamber">OpenChamber</a> coding sessions, approvals and plan usage, right in the notch.
</p>

<p align="center">
  <img alt="macOS 14+" src="https://img.shields.io/badge/macOS-14%2B-000000?logo=apple&logoColor=white">
  <img alt="Droppy 16.0.1+" src="https://img.shields.io/badge/Droppy-16.0.1%2B-5E5CE6">
  <img alt="DroppyKit 1.35" src="https://img.shields.io/badge/DroppyKit-1.35-5E5CE6">
  <img alt="Swift 6.2" src="https://img.shields.io/badge/Swift-6.2-F05138?logo=swift&logoColor=white">
  <img alt="MIT license" src="https://img.shields.io/badge/license-MIT-lightgrey">
</p>

<p align="center">
  <img src="docs/images/demo.gif" width="680" alt="Recorded on a MacBook's notch: hovering the notch shows three running sessions; a card drops asking to run pnpm test, Allow once answers it, and a Done card follows with what the session found">
</p>

A [Droplet](https://getdroppy.app/docs/droppykit) for [Droppy](https://getdroppy.app), the
Dynamic Island and shelf for Mac. It watches every OpenChamber server your Mac knows about
and puts what your agents are doing beside the notch, so you can stop alt-tabbing to check
whether a session is done, stuck or waiting on you.

## What it does

### Sessions, narrated

<p align="center">
  <img src="docs/images/sessions.png" width="680" alt="Three running sessions and a pinned result on the camera island, with a stalled session first and Focus on">
</p>

Every running session gets a row: its title, what it is doing in plain words (*Running
swift test*, *Editing Views.swift*, *Writing…*), the server and project it runs in, and how
long the turn has taken. Sessions from this Mac and your remote hosts sit side by side.
Sessions that need a decision count as waiting, not running. Failures and stalled
sessions come before healthy ones. Scroll through longer lists.
A session on its own shows its words as the agent writes them, its model by name
(*Opus 5.5 xhigh*, not `claude-opus-5-5`) and how full its context window is. Hover what a
session is doing to read the whole command and its last message. Click a session to
expand it over the shelf for every step, its full last message and Stop. **↗** opens
it in OpenChamber Desktop on the right machine. **Pin** keeps one session on the
shelf, even after it finishes. Decisions, failures and stalls still come first.

With nothing running or pinned, the widget shows what your agents did today: turns, agent time,
requests answered and lines changed. The clock in the Sessions header opens **Recent**:
the last result of up to ten sessions, newest first. Select one to read the reply or
error and see the change totals. Recent results stay in memory, not in preferences.

<p align="center">
  <img src="docs/images/recent.png" width="680" alt="Recent results from this Mac and devbox, newest first, with time, line changes and a build error">
</p>

### Approvals without switching apps

<p align="center">
  <img src="docs/images/real-card.png" width="466" alt="A card on the notch: Fix the flaky date test wants to run pnpm test, with Allow once and Reject">
</p>

When an agent asks for permission, a card drops from the notch with the exact command.
Allow it once or reject it and keep working. The card stays until you answer, and the
widget keeps every pending request. **All** lets you choose a permission, question
or workflow across machines in any order, or inspect another session. While you
check Usage, an orange dot marks the queue. Hover a command to read it in full. **…**
offers temporary approval and, in the widget only, **Always allow**.

<p align="center">
  <img src="docs/images/permission.png" width="680" alt="One session waits for permission, two are running. Allow once, more options and Reject sit above a stalled session and the All menu.">
</p>

Cards also tell you when a turn ends, with the lines and files it changed, when it fails,
and when it or a lead asks you a question; a question with a short list of answers is
answered from its card. A session an agent started for its own work reports to that agent
and gets no card when it ends. Cards stay quiet while OpenChamber is the app in front, and each kind has its own
switch.

<p align="center">
  <img src="docs/images/real-done.png" width="466" alt="A Done card on the notch: Fix the flaky date test, done in 0:20, with the start of the session's last message">
</p>

### Talking back without a window

Pick a short answer on the card, or use **More…** or **Answer…** to select several
options, type your own answer or reply to several questions on the shelf. This
works for OpenCode forms, lead and workflow questions, and OpenChamber pages
and chat cards with choices, buttons or text fields. For HTML and more complex
pages, send a note or open the full page. Secrets stay in OpenChamber.

Use the reply arrow on a Done card or **Reply** in an expanded session to type
in the shelf. **Queue** sends the
message after the current turn. **+** starts a session in a recent project: pick
the project to type, or choose **Dictate instead**. A failed send keeps the draft
for **Retry**. If creating the session succeeded, the retry uses that same session.

<p align="center">
  <img src="docs/images/reply.png" width="680" alt="A typed reply to API migration on devbox, ready to queue behind the current turn">
</p>

Open **Changes** on a result and select a file to read its patch. The preview
marks partial patches. **Back to result** returns to the agent's reply.

<p align="center">
  <img src="docs/images/changes.png" width="600" alt="An expanded session showing three changed files, a patch and the Review changes reply">
</p>

A turn's card and its expanded view offer replies that fit the result: *Retry* or
*Diagnose this* after a failure, *Commit it* or *Run the tests* after file changes,
and *Summarize* or *Next steps?* otherwise. A failed test run offers *Fix failing tests*
and the patch view offers *Review changes*. Custom replies in settings keep their
positions, and a blank hides that button. Undo asks before rolling back file changes.
You can bring them back until the session's next message.

**Let it run for 15 minutes** approves the session's requests for a quarter of an hour.
A yellow ring counts it down beside the notch. If the server goes offline, **Restore
pending** stays visible until the server confirms the previous mode. The droplet
retries automatically.

Bind **Talk to the OpenChamber session that needs you**, press it, speak, press it
again: the words go to the session. Drop files on a session to hand them over.

### Noticing what you'd miss

The moon in the header turns on **Focus** for 30 minutes. Only permissions,
questions and workflow approvals interrupt you. Click it again to end Focus early.
Results still appear in Recent.

A session quiet for five minutes, one command running for ten, or the same call failing
three times gets a yellow card with Stop. Come back from a locked or sleeping screen, or ten
minutes away, to one card of what finished and what waits on you, a headline a turn. If you
turn it on, copying a stack trace or a compiler error offers to send it to the session it
belongs to; nothing leaves until you press Send. **Hide commands and messages** keeps them
off the notch while you share your screen, including questions, answer options and
dictated words, drafts and file previews. Turn it on in settings or with a shortcut.

### Plan usage at a glance

<p align="center">
  <img src="docs/images/usage.png" width="680" alt="Seven accounts on Usage, with Claude, OpenCode Go and Copilot on This Mac and Codex on devbox">
</p>

Usage shows a ring per provider and machine with what is left of its tightest
window. Scroll sideways for more accounts. A mark shows where an even pace would
be by now. Hover a ring for the plan, windows, expected run-out times and resets.
You get a notice on the notch as a window passes 80% and again at 95%.

### Everywhere else Droppy lives

<table>
  <tr>
    <td align="center" width="42%" rowspan="2">
      <img src="docs/images/menu-bar.png" width="282" alt="The Command Center detail: Needs you, three session titles and Claude's weekly usage"><br>
      <sub><b>Command Center</b>: where things stand, running sessions to jump into, your quota</sub>
    </td>
    <td align="center" width="58%">
      <img src="docs/images/live-activity.png" width="400" alt="The live activity beside the notch: the OpenChamber glyph and a raised hand with a count of 1"><br>
      <sub><b>Live activity</b>: the agent's mascot at work, and a dot per session, orange for one that needs you</sub>
    </td>
  </tr>
  <tr>
    <td align="center">
      <img src="docs/images/lock-screen.png" width="342" alt="The lock screen row: Needs you, in horizontal and rounded styles"><br>
      <sub><b>Lock screen</b>: a status row in both of Droppy's styles</sub>
    </td>
  </tr>
</table>

### Settings and shortcuts

<p align="center">
  <img src="docs/images/settings.png" width="600" alt="The settings pane: servers with their connection state, a Reload button, and a switch per kind of notch card">
</p>

Droppy's settings page for the droplet lists every server with its connection state and has
a switch per kind of notch card, the quick replies, voice, the recap, privacy and links.
Five global shortcuts, which you bind in Droppy: **Allow the oldest OpenChamber request
once**, **Open the OpenChamber session that needs you**, **Talk to the OpenChamber session
that needs you**, **Toggle OpenChamber focus for 30 minutes** and **Hide OpenChamber's commands and messages**.

### Links for Raycast, Shortcuts and scripts

`droppy://droplet/openchamber/<action>` drives the droplet from anything that opens a URL:
`new?project=api&prompt=…` starts a session, `reply?text=…`, `approve`, `stop` and `voice`
act on the session that needs you (or `session=<id>`), `open` and `focus` show it. Every
web page can open that scheme, so all but `open` and `focus` need `token=`, the secret in
settings, where **Copy example** puts a ready command on the clipboard.

> [!NOTE]
> The animation and the permission and Done cards were recorded on a MacBook's notch,
> with demo sessions. The rest come from the DroppyKit harness with sample data.

## How it connects

There is nothing to pair. The droplet reads the servers
[OpenChamber Desktop](https://github.com/openchamber/openchamber) is already set up for in
`~/.config/openchamber`: this Mac's own server and every remote host, with the
client tokens Desktop already holds. It talks to each one directly, or through OpenChamber's
end-to-end encrypted relay when no direct address answers.

A machine of this Mac's hub (Desktop 2.9's Machines) is heard through this Mac's server,
which lists, streams and forwards its sessions under `/nodes/<machine>/<path>`, so each
session shows once and every action names that folder. The machine's own connection, when
it has a window, brings only what the hub does not: its pages, workflow runs, auto-approval's
reasons, failovers and scheduled runs.

- **REST** under `/api` for sessions, permission and question replies, quotas, the model
  catalog, a turn's diff and a project's branch.
- **Events** over `/api/global/event/ws`, resumed from the last event after a reconnect.
- **Opening a session** goes through `openchamber://session/<id>?host=<id>`, which Desktop
  opens on the instance that owns the session
  ([openchamber#5366](https://github.com/openchamber/openchamber/pull/5366), in releases
  after 2.5.0). A session of one of this Mac's machines (Desktop 2.9's Machines) names this
  Mac's own server, whose list includes it, so it opens in the main window. With 2.5.0 and
  older, the droplet switches Desktop to the session's host first.

> [!IMPORTANT]
> This is a personal droplet. Reading Desktop's settings file and opening `openchamber://`
> links directly are shortcuts the Droplet Store would not accept, so it is not on the
> Store: you build it and load it yourself.

## Install

You need macOS 14 or later, a [Droppy](https://getdroppy.app) with DroppyKit 1.35 or later,
and OpenChamber Desktop set up with at least one server.

1. Download `Openchamber.droplet.zip` from the
   [latest release](https://github.com/JosueGalRe/openchamber-droplet/releases/latest)
   and unzip it.
2. In Droppy, open **Settings → Store → Local droplets** and drop `Openchamber.droplet`
   there. Droppy didn't sign this droplet, so it asks before running it, once per launch.
   **Don't ask again for local droplets** turns that off for every local droplet.

Droppy checks this repository's releases for updates when the droplet's Settings page
opens, or with **Check for updates** in its options menu.

To build it yourself you also need Xcode with Swift 6.2:

1. Get the DroppyKit CLI:

   ```bash
   git clone https://gitlab.com/droppyformac1/droppykit.git
   export PATH="$PWD/droppykit/Scripts:$PATH"
   ```

2. Build the droplet:

   ```bash
   git clone https://github.com/JosueGalRe/openchamber-droplet.git
   cd openchamber-droplet
   droppykit build    # writes .build/Openchamber.droplet
   ```

3. Load it. In Droppy, open **Settings → Store → Local droplets** and drop in
   `.build/Openchamber.droplet`. Droppy asks you to approve an unsigned build each time it
   launches. The Playground doesn't ask; copy the bundle in and relaunch it:

   ```bash
   dest="$HOME/Library/Application Support/Droppy Playground/Droplets/openchamber"
   mkdir -p "$dest" && rm -rf "$dest/Openchamber.droplet"
   cp -R .build/Openchamber.droplet "$dest/"
   ```

## Develop

```bash
swift test                              # unit tests
droppykit build && droppykit validate   # the bundle and the Store's checks
droppykit run                           # the harness, a page per surface

# every surface as a PNG, and a JSON verdict
droppykit run -- --shots ./shots --report ./shots/report.json
```

`OPENCHAMBER_LIVE_RELAY=1 swift test --filter liveRelay` runs one test against a real
remote host through the relay, with Desktop's settings on your Mac.

`scripts/demo-take.sh` records the animation at the top: it starts throwaway sessions on
this Mac's OpenChamber, asks for a permission mid-take, and records the display with
[OpenScreen](https://github.com/getopenscreen/openscreen) and ffmpeg. Its header says what it
needs.

| File | What's in it |
| --- | --- |
| `Sources/Openchamber/OpenchamberDroplet.swift` | The droplet: surfaces, notch cards, shortcuts, the harness sample |
| `Sources/Openchamber/OpenChamberClient.swift` | Desktop's servers, REST and the event socket |
| `Sources/Openchamber/RelayTunnel.swift` | The encrypted tunnel through OpenChamber's relay |
| `Sources/Openchamber/ActivityState.swift` | Wire events reduced to sessions, requests and narration |
| `Sources/Openchamber/Views.swift` | The widget, cards, usage rings, the full-shelf session and the settings pane |
| `Sources/Openchamber/AgentMascot.swift` | The agents' mascots for the notch, drawn after Droppy's own |
| `Sources/Openchamber/VoiceReply.swift` | Dictation for a voice reply: the microphone into the speech recognizer |
| `Sources/Openchamber/Watchers.swift` | Stepping away and coming back, and errors you copy |
| `droplet.json` | The manifest; `Info.plist` is generated from it |

`AGENTS.md` is the brief for coding agents, and `.mcp.json` connects the DroppyKit MCP
server (build, validate, shots, install) for Claude Code and Cursor.

## Releasing

1. Bump `version` in `droplet.json` and add the entry to `CHANGELOG.md`.
2. Build from a clean checkout, so nothing uncommitted ends up in the bundle, and publish a
   release whose tag matches the version, with the changelog entry as its notes. Droppy
   installs updates only from a zip named `Openchamber.droplet.zip` with its SHA-256 beside it:

```bash
droppykit build && cd .build
ditto -c -k --keepParent Openchamber.droplet Openchamber.droplet.zip
shasum -a 256 Openchamber.droplet.zip > Openchamber.droplet.zip.sha256
awk '/^## \[/ { n++; next } n == 1' ../CHANGELOG.md > notes.md   # the newest entry
gh release create v1.1.0 Openchamber.droplet.zip Openchamber.droplet.zip.sha256 --title 1.1.0 --notes-file notes.md
```

## License

[MIT](LICENSE). OpenChamber and Droppy are their authors' projects; this droplet isn't
affiliated with either.
