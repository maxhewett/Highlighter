# Highlighter

Working name for a local, unofficial gameplay media platform, initially for THE FINALS. A native macOS server watches recordings and renders clips. The React WebUI lets you review and download highlight reels. A macOS menu bar app controls the local server. All processing is local.

**Open [Highlighter.xcodeproj](Highlighter.xcodeproj).** This is a native Xcode project. Vapor is resolved as an Xcode dependency. Choose **Highlighter** for the menu bar app, **Server** for headless operation, or **MediaAnalyzer** for standalone analysis.

## Build a highlight reel

1. Start Highlighter and open **Folders** in the WebUI. Add the absolute path to a local recordings folder or a share mounted on the Mac. Select **THE FINALS** and set the player name associated with the source.
2. Highlighter checks the folder and its subfolders for new recordings. Clear **Include subfolders** to scan only the top level. Stable new recordings queue for HUD analysis after import. The server groups repeated cues into clips and renders an MP4 when it finds eligible moments.
3. Open **Highlights** in the WebUI. Select a recording to play the reel, inspect its HUD cues or **Download MP4**. Select earlier builds in **Saved reel versions**. For an item already in the library, choose **Build highlight reel**. You can analyze the entire recording or enter a time range.

The preview uses Apple Vision on the Mac and targets the English 16:9 HUD observed in the supplied recordings. It processes AVFoundation-readable videos such as the supplied MP4s. Both the reel and its experimental HUD cues can be reviewed before upload. The Library and Dashboard can show a thumbnail selected near a detected highlight once a reel has been analyzed with the updated renderer. The original recording stays where it was. Set `automaticHighlights` to `false` to switch watched recordings to manual analysis.

The **Folders** page shows when each source was last checked, which files are still settling, and whether a folder is unavailable. **Pause** stops new imports from that folder while keeping recordings already in the Library available. Folder additions and monitoring settings persist across restarts.

New reels go into **Highlighter Clips** next to the original recording by default. Use **Settings → Clip destination** to save alongside recordings or in a custom folder. Daily reels that combine several recording folders use app storage unless you select a custom folder. Open **Saved file** in a reel to see its location on the Mac. Highlighter skips its own exports when scanning for recordings.

Reel thumbnails show badges for detected eliminations, team wipes, objective plays and assists. Hover over a badge to see what it counts. The totals come from the clips that made it into the export.

## Inspect the HUD

Open **Calibration** and choose a recording, or follow an **Inspect** link in a reel's cue list. Scrub to a frame, then choose **Draw region** or **Load sample regions**. Select a region and choose **Read crop** to review its text and confidence. Enable **Luminance** to compare a grayscale read. Save a draft on the Mac or import and export it as JSON. Drafts are used by the calibration bench.

## Open Highlighter on another device

Open an address listed in **Settings → Network access** from any device with a route to the Mac. Full-access trusted-network and authenticated HTTPS sessions can manage the same settings. [Network access setup](Documentation/Deployment.md#test-from-an-iphone)

## Review matches and deaths

Save your finals.id profile links or full Embark IDs in **Settings → THE FINALS integrations**. They appear in **Match stats** and **Ranked players** under a recording. HUD handles also work for reel filters.

Save a finals.id API key in **Settings → THE FINALS integrations** from any full-access Highlighter session. The personal key connects your account and can supply visible member RS from its club roster. A separate approved Team or Organization key gives Highlighter access to ranks and matches that players have shared with that team. Highlighter also accepts `HIGHLIGHTER_FINALS_ID_API_KEY` and `HIGHLIGHTER_FINALS_ID_TEAM_API_KEY`. If only an Arenyze key is configured, lookups use Arenyze. Compare the match time, mode, map and footage before linking a match. A recording date may be the original capture or a later export. [finals.id API reference](https://api.finals.id/) · [Arenyze key setup](https://docs.arenyze.com/authentication)

Under **Player keys**, select a recognized player's full Embark ID and connect the personal API key they provide. Highlighter verifies the account on save and uses the key for that player's match history, ranked scores and match RS changes, including footage from paired instances. The keys are stored privately on the server and may be removed from the same settings panel.

Open **Death review** under a completed analysis and choose **Review lead-in** to jump eight seconds before a repeated death card. Review cover, teammate spacing and objective pressure in the original video.

Use **Build another version** in **Highlights** to use the saved scan with the current highlight settings. Open the play list to see the source windows, which cues stayed together, and where the planner ended each play. Linked matches supply exact mode labels when available. Cashout cues can identify the Cashout family. **Rename in library** in the original player changes the display title while keeping the original file path.

**Settings → Highlight selection** defaults to two enabled events within eight seconds. Scans that find no qualifying play are saved and reused. To review a recording under new settings, choose **Build new version**. **Remove this version** hides one result and keeps both the scan and any exported MP4. New videos use animated symbol counters that build up as events happen.

## Name the voices in your group

Highlighter can recognize who is talking in a recording. It is experimental, off by default, and needs a Mac with Apple silicon. Voice chat has to be recorded in the first audio track.

1. In **Settings → Voices**, turn on **Recognize voices in recordings**. The first check downloads an 11 MB voice model.
2. Choose **Check earlier recordings**, or wait for the next import.
3. Open **Library → People** and tap a voice to hear it. The choices open underneath: someone you’ve already named, **Someone else** (type a name or search Discord), or **Game announcer**.

Later recordings use the same names. **Undo** takes back the last answer. To fix one later, tap the person and choose **Not** *name***?** or **Change name**. One person can have several voices, and you can take any of them away again. Game announcers are still recognized, so they do not come back as new voices.

Clips show the same people under **Talking**, below the player. A green ring marks whoever is talking, and tapping someone plays their next line. You can name voices there too. It shows who is talking, not who laughed, and it can be wrong. The recording viewer, clip reviews and daily reels also show local speakers. A connected Mac keeps its own voice profiles.

If two people ended up as one voice, check that recording again in **Settings → Voices** with the number of voices you expect.

To choose people from Discord, pair SwiftBot in **Publishing** and turn on reply sync and **Include Discord names and avatars** in SwiftBot’s Highlighter settings. SwiftBot pairs with the parent when you use several Macs, and the parent passes the names on to children that recognize voices. This needs a SwiftBot version that can send members. You can always type a name instead.

Audio and voiceprints stay on the Mac that scans the recording. A voiceprint can identify a person, so let your group know before you turn this on. You can delete one person’s voice or all of them at any time in **Settings → Voices**.

## Build a reel from multiple recordings

1. Open **Reels**. Pick a start date and an optional inclusive end date and choose **Recorded on** or **Imported on**. The dates follow your browser's time zone. Only recordings with completed, exportable highlights contribute clips.
2. Set the length budget and choose **Branded stinger**, **Crossfade**, **Slide**, or **Hard cut**. Enable **Full-screen opening and closing cards** for separate animated title frames. **Animated event counters** shows the detected events as they happen in each play.
3. Choose **Build reel**. Review the finished reel and its source clips, then select **Download MP4**.

The builder gives different recordings a chance to appear before adding more clips from any one recording. It renders the selected ranges in recording order and keeps the gameplay audio. Daily reels are built on demand.

New highlight and daily reels carry a small H in the corner. The individual reel opener and stinger transitions use the underlined Highlighter wordmark by default. To replace that wordmark, choose **Open Reel Branding Folder** in the macOS menu and drop in a transparent PNG named `logo.png`. A headless install reads the same file from the `branding` folder inside its storage directory.

## Publish to Discord

1. From a full-access WebUI session, open **Publishing**. Paste an incoming Discord channel webhook into the password field. **Check webhook** verifies the destination without sending a message. Save it when ready.
2. Use **Post to Discord** on an individual highlight or daily reel to share its MP4 with a short date line above it. The delivery history records the result and links to the message when Discord returns its channel ID.
3. Set the time, time zone and date basis, then save with **Automatically build and post** enabled. Highlighter builds the reel from analyzed recordings and posts it. **Use a session window** can gather an overnight session such as **21:00–02:00** for a **09:00** post. Use **Build and post latest session** to run the saved session on demand.
4. Choose **Only include saved players** to filter by HUD tags. Manage the roster in **Settings → THE FINALS integrations**. The finals.id club link opens the club page.

Publishing sends the original MP4 when it fits the selected **Discord upload limit**. A larger reel gets a separate compressed copy. If Discord refuses the size, Highlighter retries with a smaller copy from the same reel. See what happened on the reel or in **Delivery history** and download the full-quality MP4 from Highlighter.

See [Discord setup and SwiftBot options](Documentation/Discord.md).

## Update the Mac app

Choose **Check for Updates…** in the Highlighter menu for Sparkle updates. ShipHook builds and notarizes the app and publishes its signed updates. [ShipHook setup](Documentation/Deployment.md#shiphook-and-sparkle-updates)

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

Run the Highlighter scheme from Xcode to use the checkout's `Configuration/local.json`. Click the film icon in the menu bar and choose **Open WebUI** once the server is running. Manage recording folders from **Folders**. Use **Settings** for network access, automatic highlights, folder scan timing and clip destinations. Deployment configuration sets the primary loopback port and storage path.

For headless development, build the **Server** scheme, run `.build/xcode/Build/Products/Debug/highlighter-server` from the checkout, and open http://127.0.0.1:8797.

```sh
python3 Scripts/xcode.py Server test
python3 Scripts/xcode.py MediaAnalyzer build
.build/xcode/Build/Products/Debug/media-analyzer --capabilities
.build/xcode/Build/Products/Debug/media-analyzer '/absolute/video.mp4' --fps 3 --profile Resources/HUDProfiles/samples-1080p-ocr-study.json --output /tmp/timeline.json
python3 Scripts/generate-tokens.py --check
python3 Scripts/smoke-test.py --reels  # Against a running server with a finished MP4
```

The standalone analyzer can inspect the experimental reel detector with `media-analyzer '/absolute/video.mp4' --reel --fps 2.5`. It emits the cue timeline and timing measurements. Use `--laughter` to list the laughs heard in the first audio track along with the classifier confidence behind them. The server owns reel jobs and renders the download. See [sample notes](Documentation/Samples.md). Use `--frustration` on macOS 26 or later to list complaints and regret with the on-device transcript behind them. That output contains the conversation in the recording.

For bounded builds, use `python3 Scripts/xcode.py Server test`, `python3 Scripts/xcode.py Highlighter build`, or `python3 Scripts/xcode.py MediaAnalyzer build`. The wrapper limits Xcode to two jobs and rejects overlapping wrapper invocations. Run builds sequentially, without media analysis running.

Project maintenance: `python3 Scripts/generate-project.py` regenerates the deterministic native project and shared schemes when adding source targets/files. All project modules are native Xcode framework/tool/app/test targets. No root Package.swift is used. Token source: DesignSystem/tokens.json; generator produces Swift/CSS.

See [architecture](Documentation/Architecture.md), [roadmap](Documentation/Roadmap.md), [API](Documentation/API.md), [deployment and backups](Documentation/Deployment.md), and [verification](Documentation/Verification.md). The font and Sparkle licences ship with the bundled assets. No proprietary game assets are redistributed.

## Coach

Choose **Coach** in the WebUI to queue a local review of one or more recordings with a completed full HUD scan. Visual reviews require macOS 27 and an available Apple Intelligence model. Every chapter links to the original footage, lists observed cues and actual sampled frame times, and includes a coaching suggestion with uncertainty. Download the timestamped Markdown report or review practice priorities in the WebUI. Optional extended text reviews use an explicit, locally calculated Codex CLI estimate and confirmation. Narrated video production is a later step.
