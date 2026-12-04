# Highlighter 1.0.0

Highlighter is a macOS menu bar app that watches local folders and mounted shares for THE FINALS recordings. It processes footage on your Mac and keeps the original files in place.

## What's included

- Automatic gameplay cue detection, grouped plays, and upload-ready H.264 MP4 highlights.
- Animated play intros with detected eliminations, team wipes, cash gains, and round-clock context when supported by the footage.
- A web library with a themed player, links to individual recordings, and jumps between a reel and its original footage.
- Daily reels assembled by recording or import date, with transitions and optional titles.
- Discord webhook verification, manual posting for highlights and daily reels, and scheduled daily delivery.

## Install

Download `Highlighter-1.0.0-macos-arm64.zip`, unzip it, and move **Highlighter.app** into Applications. Open the H menu bar item, select **Open WebUI**, and add a watch folder. This build targets Apple Silicon and macOS 14 or later. The release is ad hoc signed and has not been notarized by Apple.

The web interface runs on the Mac. Phone access is optional. Use the access code when enabling management features from a phone. Automatic Discord posting is off until you configure a webhook and enable the schedule.

HUD recognition is experimental and works best with the sampled English layouts. Cashout-specific countdown recognition is still in development.
