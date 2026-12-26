# Field Kit Changelog

## 1.7.0 (2026-12-26)

Two new modules, better leveling info and AFK tracking.

### New: Naughty or Nice
- Right-click a player to mark them naughty or nice and say why
- Their tooltip shows the tag, your reason, the date and the zone
- A face shows on the target frame when you target them, and naughty players play a sound. Choose how often: 30 sec, 1, 2, 5 or 10 min, or off
- One chat line when a tagged player joins your group
- Right-click an item in Not My Loot to tag someone who rolled on it
- The list covers all your characters and is never shared
- `/non` or `/naughty` (or `/fk non`)

### New: While I'm Here
- Fill in a sentence: "When I'm in Major Cities, every time, remind me to ..."
- Choose any zone from a menu, and every time or just once
- Checkboxes for repair, food and water, reagents, training and emptying your bags in major cities
- Each character has its own list
- A checklist pops up when you arrive, once per visit. It never opens in combat or on a flight path
- `/wih` (or `/fk wih`)

### XP Rate
- Choose which rows to show with the ... button. The window now starts with five: XP/hour (recent), time to level, quests to turn in, kills to level and this session. The compact view is unchanged
- XP/hour (session), XP to level and Rested are now hidden until you turn them on
- New optional rows: AFK, and This level, which shows your time on the level and the best time from your other characters
- The XP bar shows how far your finished quests will take you
- Kills to level replaces Gains to level and uses your average kill
- Level splits: time and gold for each level, compared with your other characters (`/xpr levels`)

### XP Rate and Gold Log
- AFK time is tracked and left out of XP/hour and gold/hour. Turn this off in the options
- Session logs are grouped by day. Click a day to see each session
- New AFK column in both logs, and levels gained in the XP log. Sessions from before this update show "--"

### Other
- A What's new window shows once after an update. `/fk new` opens it again
- The options window, AddOns settings page and minimap button show which version you have
- Updated for Retail patch 12.1.7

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
