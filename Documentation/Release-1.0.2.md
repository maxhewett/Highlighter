## Highlights

- Reels now require two enabled events within eight seconds by default. Change the count, time window, and eligible event types in **Settings → Highlight selection**.
- New reels open with a short Highlighter title. Larger counters use the WebUI event colours and animate as the events happen.
- Empty scans are saved for reuse. Re-edit a saved scan to apply new rules, or remove a result from Highlights and build it again. Removing a result keeps the original recording and any exported MP4.
- The WebUI can pause existing watches, change whether they scan subfolders, and switch between standard clip destinations from a LAN session. **THE FINALS integrations** explains the finals.id workflow and supports optional Arenyze match and rank lookup with an API key.
- Reel processing shows progress, event markers, and preview frames. Save retries can reuse a rendered MP4. Playback on NAS shares can verify an export by fingerprint when the share changes its modification time.

## Upgrade

Use `Highlighter-1.0.2-macos-arm64.zip` on an Apple silicon Mac running macOS 14 or later. Quit Highlighter, back up its storage folder and configuration, then replace the app. This version upgrades the library database on first launch.

The ZIP contains an ad hoc signed app. macOS may ask for Network Volumes access again after replacement. Allow it on the server Mac if you use a mounted share. To apply the new graphics to an existing reel, open **Reel tools → Re-edit saved scan**.
