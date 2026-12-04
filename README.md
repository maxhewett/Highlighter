# Highlighter

Working name for a local, unofficial gameplay media platform, initially for THE FINALS. A native macOS server watches recordings and renders clips. The React WebUI lets you review and download highlight reels. A macOS menu bar app controls the local server. All processing is local.

**Open [Highlighter.xcodeproj](Highlighter.xcodeproj).** This is a native Xcode project. Vapor is resolved as an Xcode dependency. Choose **Highlighter** for the menu bar app, **Server** for headless operation, or **MediaAnalyzer** for standalone analysis.

## Build a highlight reel

1. Start Highlighter and open **Folders** in the WebUI. Add the absolute path to a local recordings folder or a share mounted on the Mac. Select **THE FINALS** and set the player name associated with the source.
2. Highlighter checks the folder and its subfolders for new recordings. Clear **Include subfolders** to scan only the top level. Stable new recordings queue for HUD analysis after import. The server groups repeated cues into clips and renders an MP4 when it finds eligible moments.
3. Open **Highlights** in the WebUI. Select a recording to play the reel, inspect its HUD cues or **Download MP4**. For an item already in the library, choose **Build highlight reel**. You can analyze the entire recording or enter a time range.

The preview uses Apple Vision on the Mac and targets the English 16:9 HUD observed in the supplied recordings. It processes AVFoundation-readable videos such as the supplied MP4s. Both the reel and its experimental HUD cues can be reviewed before upload. The Library and Dashboard can show a thumbnail selected near a detected highlight once a reel has been analyzed with the updated renderer. The original recording stays where it was. Set `automaticHighlights` to `false` to switch watched recordings to manual analysis.

The **Folders** page shows when each source was last checked, which files are still settling, and whether a folder is unavailable. **Pause** stops new imports from that folder while keeping recordings already in the Library available. Folder additions and monitoring settings persist across restarts.

New reels go into **Highlighter Clips** next to the original recording by default. Use **Settings → Clip destination** to save alongside recordings or in a custom folder. Daily reels that combine several recording folders use app storage unless you select a custom folder. Open **Saved file** in a reel to see its location on the Mac. Highlighter skips its own exports when scanning for recordings.

Reel thumbnails show badges for detected eliminations, team wipes, objective plays and assists. Hover over a badge to see what it counts. The totals come from the clips that made it into the export.

## Inspect the HUD

Open **Calibration** and choose a recording, or follow an **Inspect** link in a reel's cue list. Scrub to a frame, then choose **Draw region** or **Load sample regions**. Select a region and choose **Read crop** to review its text and confidence. Enable **Luminance** to compare a grayscale read. Save a draft on the Mac or import and export it as JSON. Drafts are used by the calibration bench.

## Open Highlighter on an iPhone

Optional phone access lets you use the WebUI in Safari on the same Wi-Fi. The Mac menu shows the URL and a **Require Access Code** setting. Enable the setting to switch the phone listener to HTTPS and sign-in. [See setup instructions](Documentation/Deployment.md#test-from-an-iphone)

## Review matches and deaths

Open **Highlights**, select a THE FINALS recording, and open **Match stats** or **Ranked players**. Use a public finals.id profile or match link as a reference when entering stats. The provider's API access page currently requires Steam sign-in. [finals.id API access](https://finals.id/account/api)

For match and ranked lookups, save an Arenyze key in **Settings → THE FINALS integrations** on the server Mac or in a signed-in HTTPS session. The server can also use `HIGHLIGHTER_ARENYZE_API_KEY` as a fallback. Use the full Embark ID and review suggestions before linking a match or saving a ranked snapshot. Compare the match time, mode, map and footage. A recording date may be the original capture or a later export. [Arenyze key setup](https://docs.arenyze.com/authentication)

Open **Death review** under a completed analysis and choose **Review lead-in** to jump eight seconds before a repeated death card. Review cover, teammate spacing and objective pressure in the original video.

Use **Re-edit saved scan** in **Highlights** to group the same detected cues into a new reel. Open the play list to see the source windows, which cues stayed together, and where the planner ended each play. Linked matches supply exact mode labels when available. Cashout cues can identify the Cashout family. **Rename in library** in the original player changes the display title while keeping the original file path.

**Settings → Highlight selection** defaults to two enabled events within eight seconds. Scans that find no qualifying play are saved and reused. To review a recording under new settings, select **Build highlight reel** or **Re-edit saved scan**. **Remove from Highlights** under **Reel tools** hides a result and keeps both the scan and any exported MP4. New videos use animated symbol counters that build up as events happen.

## Build a daily reel

1. In the WebUI, open **Daily reels**. Pick a date and choose **Recorded on** or **Imported on**. The dates follow your browser's time zone. Only recordings with completed, exportable highlights contribute clips.
2. Set the length budget and choose **Branded stinger**, **Crossfade**, **Slide**, or **Hard cut**. Enable **Animated opener** for a title over the first clip. **Animated event counters** shows the detected events as they happen in each play.
3. Choose **Build daily reel**. Review the finished reel and its source clips, then select **Download MP4**.

The builder gives different recordings a chance to appear before adding more clips from any one recording. It renders the selected ranges in recording order and keeps the gameplay audio. Daily reels are built on demand.

New highlight and daily reels carry a small H in the corner. The individual reel opener and stinger transitions use the underlined Highlighter wordmark by default. To replace that wordmark, choose **Open Reel Branding Folder** in the macOS menu and drop in a transparent PNG named `logo.png`. A headless install reads the same file from the `branding` folder inside its storage directory.

## Publish to Discord

1. In the WebUI on the Mac or an authenticated phone, open **Publishing**. Paste an incoming Discord channel webhook into the password field. **Check webhook** verifies the destination without sending a message. Save it when ready.
2. Use **Post to Discord** on an individual highlight or daily reel to share its MP4. The delivery history records the result and links to the message when Discord returns its channel ID.
3. To send the previous day's highlights automatically, set the time, time zone, and date basis. Enable **Post automatically**, then save. The Mac needs to be running Highlighter. A scheduled run can catch up later on the same local day if the app was asleep or stopped at the chosen time.
4. Optionally add HUD handles, Embark names, or public finals.id player links to the watch roster. The scheduled reel includes clips anchored by matching observed player tags. A public finals.id club link keeps the roster's club handy. Add the players you want from that club to the roster. Daily reels can use the saved roster or a separate player filter.

Publishing uploads the finished MP4 and prepares a smaller attachment when needed. The full-quality download remains in Highlighter. Track the result in **Delivery history**.

See [Discord setup and SwiftBot options](Documentation/Discord.md).

## Development

Requirements: macOS 14+, Xcode with Swift 6, Node 22+ and pnpm for WebUI development only. Local FFmpeg/FFprobe are optional compatibility fallbacks.

```sh
cp Configuration/example.json Configuration/local.json
# Set watchedFolders to absolute paths in the configuration.
cd WebUI
pnpm install --frozen-lockfile
pnpm build
cd ..
python3 Scripts/xcode.py Highlighter build
```

Run the Highlighter scheme from Xcode to use the checkout's `Configuration/local.json`. Click the film icon in the menu bar and choose **Open WebUI** once the server is running. Manage recording folders from **Folders**. Use **Open Configuration** for server settings such as port and storage, then restart the server to apply those changes. The default file stability period is 30 seconds.

For headless development, build the **Server** scheme, run `.build/xcode/Build/Products/Debug/highlighter-server` from the checkout, and open http://127.0.0.1:8797.

```sh
python3 Scripts/xcode.py Server test
python3 Scripts/xcode.py MediaAnalyzer build
.build/xcode/Build/Products/Debug/media-analyzer --capabilities
.build/xcode/Build/Products/Debug/media-analyzer '/absolute/video.mp4' --fps 3 --profile Resources/HUDProfiles/samples-1080p-ocr-study.json --output /tmp/timeline.json
python3 Scripts/generate-tokens.py --check
python3 Scripts/smoke-test.py --reels  # Against a running server with a finished MP4
```

The standalone analyzer can inspect the experimental reel detector with `media-analyzer '/absolute/video.mp4' --reel --fps 2.5`. It emits the cue timeline and timing measurements. The server owns reel jobs and renders the download. See [sample notes](Documentation/Samples.md).

For bounded builds, use `python3 Scripts/xcode.py Server test`, `python3 Scripts/xcode.py Highlighter build`, or `python3 Scripts/xcode.py MediaAnalyzer build`. The wrapper limits Xcode to two jobs and rejects overlapping wrapper invocations. Run builds sequentially, without media analysis running.

Project maintenance: `python3 Scripts/generate-project.py` regenerates the deterministic native project and shared schemes when adding source targets/files. All project modules are native Xcode framework/tool/app/test targets. No root Package.swift is used. Token source: DesignSystem/tokens.json; generator produces Swift/CSS.

See [architecture](Documentation/Architecture.md), [roadmap](Documentation/Roadmap.md), [API](Documentation/API.md), [deployment and backups](Documentation/Deployment.md), and [verification](Documentation/Verification.md). Font licences ship with WebUI/public/fonts. No proprietary game assets are redistributed.
