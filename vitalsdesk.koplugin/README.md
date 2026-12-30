# Vitals Desk

A desk clock, study timer, plan and calendar for KOReader that follow the Vitals app live.

## Install
1. Copy the folder `vitalsdesk.koplugin` into `koreader/plugins/` on the Kindle.
2. Optional: put a text file `vitalsdesk.txt` into `koreader/settings/`, with the relay's address on the first line and the sync key on the second. It is read once when the clock opens, then deleted.
3. Restart KOReader and choose Tools, then Vitals Desk.

## Use
- Tap: menu. Swipe left or right: next window. In the calendar, swipe up or down: another day.
- A timer started in Vitals opens by itself, and the clock goes back when it stops.
- Settings, Check for updates fetches a new version over Wi-Fi; the version before is kept to go back to.
- Settings are kept in `koreader/settings/vitalsdesk.lua`, the last plan in `vitalsdesk-cache.json`.

## Licences
Code: AGPL-3.0, like KOReader. Fonts (Barlow, Barlow Condensed, Bodoni Moda, Caveat, Space Mono): SIL Open Font License, see `fonts/OFL.txt`. `cacert.pem`: Mozilla's certificate list (MPL-2.0).
