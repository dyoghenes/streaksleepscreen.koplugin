# Streak Sleep Screen

A standalone KOReader plugin that displays a seven-day reading meter over the current book cover on the sleep screen. The cover is scaled to fit the screen and keeps its original colors in night mode. Each day is shown in an outlined rounded square, inside a rounded streak card.

The meter runs **oldest to newest**, with today at the right. Each box is labeled with its weekday. A checkmark means reading activity was recorded for that local calendar day; a dash means none. The caption shows the current consecutive-day streak, allowing the streak to continue from yesterday if today has not been read yet. The streak is calculated from reading history beyond the seven days shown.

Example: outlined day boxes containing `✓ ✓ ✓ ✓ ✓ – ✓` followed by `1 day streak`.

## Installation

1. Install this plugin in KOReader's `plugins/` directory.
2. Restart KOReader.
3. Select **Settings → Screen → Sleep screen → Wallpaper → Streak sleep screen**.

You can also toggle it from **Tools → More tools → Streak sleep screen**, or assign its dispatcher action to a gesture. Choosing another sleep-screen wallpaper in KOReader disables this plugin's sleep screen.

The seven-day reading meter and current streak come from KOReader's `statistics.sqlite3` database. The streak counts consecutive local calendar days with reading activity; it remains active through today or yesterday, matching Reading Insights' current-streak rules. The plugin flushes the active session before reading the history and uses the open book's cover, or the last opened book's cover from the file manager.

Configure day and streak font sizes, day and card corner radii, card border width, inside-card left/right and top/bottom margins, spacing between days, card position and type, and the background behind the cover under **Settings → Screen → Sleep screen → Streak sleep screen settings** or **Tools → More tools → Streak sleep screen settings**. The background defaults to black and can be set to white. Weekend and current-day gray percentages default to 25% and 75% and control the fill inside those day boxes. At 50% or above, the box outline and day symbol are white for contrast. Choose a fire or checkmark streak icon; it appears before the caption only when there was reading activity today. The card defaults to a 2 px border, bottom position, and overlay type. Inline mode makes the card full-width, borderless, and square-cornered, matches its background to the selected background behind the cover, and scales the full cover into the remaining area without cropping. In overlay mode, the streak card is white in light mode and black in dark mode.

While the sleep screen remains open, the plugin schedules a local-time refresh for 00:01. It updates only the weekday labels, day boxes, and streak caption, leaving the cover and card untouched; it also catches up after a device resumes from sleep.

## Notes

- The plugin reads the statistics database and stores its display preferences in KOReader settings.
- If there is no cover available, the meter appears on a plain background.
- Sleep-screen support depends on the device and KOReader build exposing the standard sleep-screen menu.

## Development

Lua source files target KOReader's Lua 5.1 runtime. The sleep-screen rendering and cover-loading behavior should be tested on a KOReader device or emulator.
