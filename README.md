# Streak Sleep Screen

A standalone KOReader plugin that displays a seven-day reading meter over the current book cover on the sleep screen. The cover is scaled to fit the screen and keeps its original colors in night mode. Each day is shown in a rounded square, inside a rounded streak card.

The meter runs **oldest to newest**, with today at the right. A checkmark means reading activity was recorded for that local calendar day; a dash means none. The caption shows the current consecutive-day streak, allowing the streak to continue from yesterday if today has not been read yet. The streak is calculated from reading history beyond the seven days shown.

Example: `✓ ✓ ✓ ✓ ✓ – ✓` followed by `1 day streak`.

## Installation

1. Install the [Reading Insights plugin](https://github.com/peterboda236/readinginsights.koplugin) and this plugin in KOReader's `plugins/` directory.
2. Restart KOReader.
3. Select **Settings → Screen → Sleep screen → Wallpaper → Streak sleep screen**.

You can also toggle it from **Tools → More tools → Streak sleep screen**, or assign its dispatcher action to a gesture. Choosing another sleep-screen wallpaper in KOReader disables this plugin's sleep screen.

The seven-day reading meter comes from KOReader's `statistics.sqlite3` database. The current streak comes from Reading Insights' saved streak cache, so it uses the same streak calculation as that plugin instead of recalculating it here. Open Reading Insights to populate its cache. The plugin flushes the active session before reading the recent days and uses the open book's cover, or the last opened book's cover from the file manager.

While reading a book, open **Tools → More tools → Streak sleep screen** to configure the day streak style, day and card corner radii, and spacing between days. The streak card uses a white background in light mode and a black background in dark mode.

## Notes

- The plugin only reads the statistics database; it does not modify Reading Insights' files or settings.
- If there is no cover available, the meter appears on a plain background.
- Sleep-screen support depends on the device and KOReader build exposing the standard sleep-screen menu.

## Development

Lua source files target KOReader's Lua 5.1 runtime. The sleep-screen rendering and cover-loading behavior should be tested on a KOReader device or emulator.
