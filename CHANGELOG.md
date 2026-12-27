# Changelog

## [1.3.0] - 2026-12-27

- Answered multi-part forms, OpenChamber pages, chat cards, workflow and lead questions on the shelf. Wrapped choices on cards, grouped each question with its session, hid stale deferred requests, recovered questions from nested render calls, and added a reply arrow to Done cards.
- Collected pending permissions, questions and workflows across machines. Put failures and stalled sessions first and stopped counting waiting sessions as running.
- Moved long-lived permission choices behind the options button. Kept temporary approval visible until the server confirmed restoration and retried after disconnects.
- Added Recent, one pinned session, a hover preview and a consistent click to expand. Kept ↗ for opening Desktop.
- Added typed replies and new sessions alongside dictation. Kept failed drafts for retry and showed progress and confirmation for actions.
- Added a file-by-file patch preview and suggested follow-ups based on the result, including failed tests.
- Made Done cards grow with the reply, with room for two title lines and five lines of text. Kept background updates from breaking Changes and Undo.
- Added 30-minute Focus, kept decisions visible and hid questions, dictation, drafts and patches while presenting.
- Labeled usage by machine and made every account reachable by scrolling.
- Opened a machine's sessions in Desktop's main window, which lists them, instead of a window of their own.
- Found this Mac's server when Desktop's settings name an old port and Desktop 2.10 serves from a child process, so This Mac no longer disappears.
- Heard a machine of this Mac's hub through the hub: each of its sessions shows once with its machine, replies, approvals, questions, Stop, workflows and auto-approval reach that machine, and a machine without a window of its own still shows. Its own connection now brings only its pages, workflow runs and scheduled runs.
- Said again why OpenChamber's safety net held a request, which OpenChamber 2.10 sends with the request itself.
- Kept a card's buttons answering their request after the droplet read what waits again. Dropped files only on sessions known to run on this Mac, and turned auto-approval on only in a session's known folder.
- Turned auto-approval back off through the machine itself when This Mac's hub is down at the end of the quarter hour.
- Read what a server lists and waits on once its stream is open, one read at a time, so nothing said in between is lost and an older read no longer brings back a request already answered.
- Kept a lead's questions when the session list leaves the lead out, until the server says it is gone.
- Showed a lead's replies as updates instead of Done, and kept its autonomous wakes quiet unless it failed or asked a question.
- Showed each machine's state beside its name from the hub's list, and stopped flagging its sessions as stuck while the hub cannot hear it.
- Named the session of a machine's page even when the hub's list leaves it out.

## [1.2.0] - 2026-12-11

- Opened sessions in OpenChamber Desktop even when a development build of OpenChamber had taken over its openchamber:// links.
- Added workflow runs: a card to approve or decline one that waits on you, a line with its phase and agents while it runs, and a card when it finishes or fails.
- Added a card when a session moves to another account or model because one ran out.
- Said on a permission's card why OpenChamber's auto-approval held it.
- Marked sessions a scheduled task started, with a card when a scheduled run fails.
- Showed the pull requests linked to a session with where their checks stand, with a card when one merges or its checks fail.
- Counted a session's pull requests by where they stand when it has several, so they no longer push its title out of the row, and named the ones under the pointer.
- Added a + to the header that starts a session by voice in a recent project.
- Asked the notch for the progress band while agents work and the attention band while one waits on you or failed, with the time worked or waited, so the row is no longer outranked by any other droplet's status row and stays up while it waits.
- Bounded the port lookup for this Mac's server to five seconds.
- Replaced the menu bar extra with a Command Center tile in four sizes, with the sessions that need you or run as rows, and a count beside Droppy's menu bar icon.
- Counted a lead's open questions as waiting on you, with a card and a line over the sessions that run.
- Showed a session an agent started for its own work under that agent's session, without a card of its own when it finishes.
- Read the machines OpenChamber Desktop 2.9 connects to from where it now keeps them, and followed that list as it changes, so a remote session's link opens again after its host is added anew.
- Slowed the retries to a server that refuses its event stream, and closed the sockets each one left open.
- Told a machine's sessions from this Mac's own when this Mac is an OpenChamber hub, so each opens in its own window.
- Requires a Droppy with DroppyKit 1.35 or later.

## [1.1.0] - 2026-11-29

- Added cards for what you would miss: a session quiet for five minutes, a command running for ten or the same call failing again and again, each with Stop.
- Added one-click replies and an undo to a finished turn's card, Let it run 15m on a request, a shortcut to answer a session by voice, a recap when you come back to the Mac, copied errors sent to their session, presentation mode and droppy:// links.
- Showed more of what the agents do: their words as they write them, models by name, context left, a turn's diff on its Done card, pace on the usage rings, questions answered from their card and the agent's mascot beside the notch.
- Counted a page or a secret card an agent waits on as waiting on you.
- Kept running sessions right across a relaunch: a turn's clock, steps and words are read back from its history, and a feed that goes quiet reconnects.
- Showed background subagents with the session they work for, and named OpenCode worktrees after their project.
- Restyled the widget like Droppy's own and moved its header beside the camera on notched MacBooks and the camera island.
- Kept the model in a running session's last row when the row is narrow: the server and the agent give way first.
- Requires a Droppy with DroppyKit 1.23 or later.

## [1.0.0] - 2026-10-20

- Showed the sessions running in OpenChamber in a shelf widget with a Sessions and a Usage page, and the live activity beside the notch.
- Asked for permissions on the notch, to allow once or reject without leaving what you are doing, and told you when a turn ended or failed.
- Watched every server OpenChamber Desktop is set up for, directly or through its relay, with Desktop's own tokens.
