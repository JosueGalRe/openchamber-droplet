# OpenChamber for Droppy

## 1. Visual direction
Design for Dynamic Island first, including the camera island. Check the notch too,
each alone and sharing a row. A glance should tell you who needs you, what they
want and which machine will act. Keep Sessions and Usage in one widget.

## 2. Color
Use `AdaptiveColors.notchSurfacePrimaryText` for titles, secondary for activity
and tertiary for context. Orange asks for a decision, yellow marks a stall or
temporary approval, green confirms success and red signals failure. Pair color
with a symbol or words. Droppy owns the black surface.

## 3. Typography
Use the system face: 14–15 pt semibold for the lead, 13 for list titles, 12 for
activity and 11–12 for metadata. Monospaced digits for changing counts and time;
monospaced text for literal commands.

## 4. Layout
The 176 pt shelf uses `context.contentInsets`, `DroppySpacing` and a wrapped
header when offered. At 440 pt put metadata beside the title; at 240 pt put it
below. Give up secondary text before the decision or the session title. Keep
actions reachable without resizing the shelf.
Use a [reel](https://github.com/changeroa/StyleGallery/blob/main/patterns/in-line-grouping/reel.md)
for quotas: keep the machine under its ring and scroll the whole row sideways
once shrinking would make the labels unreadable. In the expanded session use a
[scroll body](https://github.com/changeroa/StyleGallery/blob/main/patterns/viewport-shell/scroll-body-shell.md):
keep the title and actions fixed while files and patch lines scroll independently.
On Done cards, give the session two lines at 15 pt and the status the full
width below it. Show up to five lines of 13 pt text. Size the card to the reply
and keep the [actions at the bottom](https://github.com/changeroa/StyleGallery/blob/main/patterns/stacking/line-up.md)
even when Droppy limits the height.

## 5. Components and states
Use wash controls in the widget, glass on HUDs and the expanded surface.
One accented answer per request. Keep the title and controls in place while
sending, disable duplicate answers and show failures beside the affected action.
Use Liquid menus for secondary choices and a black hover card for full text.
Keep icon buttons named for VoiceOver. In presentation mode keep titles and
states; hide commands, messages, questions, answers and dictated words.
Hover previews a session, click expands it, and ↗ opens Desktop. A pin keeps
one session in reach below decisions, failures and stalls. Quick prompt takes
the widget's keyboard focus only while editing, shows the destination, and keeps
the draft if delivery fails. Focus silences unsolicited updates, never decisions.

## 6. Motion
Droppy owns the shelf and HUD entrance. Swap internal content with
`DroppyTransition.element` or `.compactContent` in a wing. Never animate
changing text into a new click target.
Swap feedback in the same slot, with a symbol and a label. Keep the meaning
legible without motion; use the host's controls and reduced-motion behavior.
