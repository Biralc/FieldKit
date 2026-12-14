# Field Kit Changelog

## 1.6.1 (2026-12-14)

No changes to how the addon works in game.

- Releases are now built and uploaded automatically from the GitHub repo: https://github.com/Biralc/FieldKit
- Added this changelog
- Files are now tagged for both the Forever client (1.60.1) and Retail (12.1.5)
- The in-game addon list shows the author as Biralx and the right version number

## 1.6.0 (2026-12-14)

First public release on CurseForge.

### XP Rate
- XP per hour, shown for recent play and as a session average
- Time to level, a progress bar and rested XP
- Keeps a history of the last 500 sessions for each character
- Full and compact views
- `/xpr` (or `/fk xp`)

### Gold Log
- Gold gained or lost per session, with gold per hour
- Breaks the session down by hour and keeps a session history
- Full and compact views
- `/gl` (or `/fk gold`)

### Not My Loot
- Records every group loot roll: Need, Greed or Pass
- Detailed and compact views
- Can open on its own when a roll starts (optional)
- Keeps the last 200 items for each character
- `/nml` (or `/fk loot`)

### Windows and options
- XP Rate and Gold Log share one tabbed window by default. Click Split, run `/fk split` or drag a tab out of the window to give each its own window. Click Join or run `/fk join` to put them back together.
- When both are in compact view, the shared window shows them stacked.
- Drag the bottom-right corner to resize a window, and lock windows in place from the options.
- Turn each module on or off. A module that is off ignores its slash commands.
- Options are in a small window (`/fk options` or left-click the minimap button) and in the game's AddOns settings (right-click the minimap button). The settings page also lists every command.
- The minimap button can be dragged around the minimap, and `/fk minimap` shows or hides it.
- `/fk help` lists every command.
