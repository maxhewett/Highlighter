# Highlighter (working name): architecture

## Scope and vertical slice

A native Highlighter.xcodeproj (no root Swift package) contains a headless macOS 14+ Swift 6 server that owns all persistence and media processing. The React/TypeScript WebUI uses the `/api/v1` contract for library, playback and administration. A macOS menu bar app bundles the server and WebUI and manages its child process. Phase 1 imports stable files from administrator-configured folders, fingerprints and persists them, probes metadata, generates JPEG thumbnails, and streams originals using HTTP byte ranges. The reel worker scans THE FINALS footage for visible HUD cues, plans source time ranges, and renders an H.264 MP4. The independent `media-analyzer` exposes OCR measurements and the experimental HUD cue timeline.

## Boundaries

- SharedModels: Codable, Sendable transport and server configuration values.
- StorageEngine: one actor owns SQLite, WAL, foreign keys, schema migrations, recordings, durable jobs, reel reports, daily montage plans and reports, and discovery observations. SQL parameters are bound. JSON documents preserve additive model evolution.
- MediaIngestion: recursive reconciliation, supported extensions, symlink containment, persisted size/mtime stability, SHA-256 duplicate detection, atomic recording/job insertion. Originals are referenced only in Phase 1.
- JobEngine: one worker, durable priority ordering, restart recovery, explicit retry/cancel. CPU/media operations run away from NIO event loops. The server remains a control plane.
- VideoEngine: AVFoundation metadata and image generation first; explicitly configured local ffprobe/ffmpeg fallback for formats such as MKV. Streaming does not transcode; the clients identify browser-incompatible originals.
- MediaEngine: import and reel job orchestration. Finishing a THE FINALS import can atomically enqueue a reel job. A reel job keeps the imported recording available for playback.
- GamePluginKit and VisionEngine: experimental English HUD preset, sequential AVAssetReader sampling, cropped luminance OCR, periodic inspections, text confirmation and temporal grouping. Detection evidence stays distinct from reviewer annotations.
- EventEngine and ClipEngine: scores eligible cues, groups nearby events and sets context windows. The reel pipeline trims overlaps before composing chronological cuts.
- Server: Vapor REST, WebSocket invalidations, validated file-ID routes, static production WebUI. The headless executable and menu bar app use the same configuration schema. The menu bar probes the loopback status API and opens the browser for library and playback.

## Reliability and safety decisions

The server acquires an exclusive storage-directory lock before opening SQLite or recovering jobs. SQLite indexes queued jobs and commits each state change, recovers interrupted running jobs as queued, and atomically creates imports. Discovery observations survive restarts; changed files reset the stability timer. A full content fingerprint avoids filename-based duplicates, costing one sequential read. Revalidate size/mtime before and after fingerprint and processing. A periodic scan is authoritative for SMB. Root directory notifications trigger early scans, with recursive periodic reconciliation authoritative for nested changes and SMB.

A single media worker runs imports, HUD scans and encoding at utility priority. On a successful export, the worker checks the codec and duration, records the intended path and content fingerprint in SQLite, and renames the staging file into place without replacing an existing file. The staging file is hidden and lives in the destination directory. The result and completed job state are committed together. A retry can recover a matching file published before completion was committed. The API only exposes completed results. Async metadata loads and detached blocking work avoid HTTP event loops. Thumbnail files are written atomically. A bounded change stream emits WebSocket invalidations only when library/job state changes; idle polling does not refresh clients. Failed jobs retain errors and can be retried; no source deletion, automatic moves, compression or retention deletion is implemented. Virtual references are protected by a retention guard. No external inference, telemetry or game interaction.

The default listener binds to loopback and accepts only local clients. Optional phone access binds a separate listener to one configured private IPv4 address. Both listeners share the SQLite store, worker, and HUD inspector. The phone listener checks the exact Host and requires same-origin writes. If **Require Access Code** is off, the listener serves HTTP to private LAN clients. That mode allows library access, playback, and ordinary review and reel workflows. Watch-folder changes, scan initiation, external match lookup, and Discord publishing require the Mac listener or an authenticated phone.

Turning on **Require Access Code** switches the phone listener to HTTPS and authenticates the WebUI, API, media, and WebSocket upgrade before routing. It rate limits failed sign-ins and keeps bounded 12-hour sessions in memory. The session cookie is Secure, HttpOnly, host-only, and SameSite=Strict. Restarting signs out all phones. Each authenticated phone has the owner’s access to the library and controls.

Folder management accepts a directory to register as a watch root. Playback routes accept recording or export IDs and recheck source containment, including symlinks. The phone feature targets a trusted local network. Per-user accounts and public hosting remain future work.

## Folder monitoring

The Folders page manages watch roots on the Mac. Startup configuration remains supported. SQLite stores WebUI-added folders and pause and recursion overrides against stable folder IDs. Folders include subfolders by default. With recursion off, the scanner only admits files directly in the watch root. Pausing and disabling recursion leave previously imported sources authorized for playback and processing. A resumed or remounted folder rejoins the regular scan. The monitor reports the last scan and files waiting for size and modification time stability, with offline or partial status when a scan cannot complete. WebUI additions reject overlapping roots and directories that overlap app storage or the public WebUI.

The scanner skips subtrees named `Highlighter Clips` and filenames marked with Highlighter's reserved export format. Before import, it checks stable candidates against saved export fingerprints, which also catches unchanged copies saved under new names. Export options apply when the worker starts rendering and persist in SQLite. The default saves to `Highlighter Clips` next to the source, alongside saves directly beside it, and a custom location can be an existing writable Mac directory or mounted share outside app storage and the public WebUI. Daily reels combining recordings from different directories use app storage unless a custom folder is selected. An unavailable or read-only destination produces a job error. Completed exports retain their recorded locations, and reports from older releases still resolve to app storage.

## Highlight thumbnails

After rendering, the worker samples a small number of source frames near the highest-scoring eligible HUD cue inside a retained segment. It scores the frames for tonal contrast and visible detail, with a preference for frames close to the cue. The selected original frame is stored as a reel JPEG with its source timestamp. The WebUI prefers a completed full-recording poster and falls back to the import thumbnail for older reports or when a poster is unavailable. Visual scoring is used for thumbnail selection.

## Web playback

The WebUI gives Home, Library, Highlights, and Daily reels direct navigation. Activity, watch folders, publishing, and calibration open from More. Highlight links carry the recording ID in the hash. The Library keeps search and favorites visible and groups secondary filters. Saved reels appear before their editing controls, and a play can be opened at its edited or original timestamp.

The WebUI shares a themed HTML video player across originals, highlight reels, and daily reels. The browser handles decoding and HTTP range requests. The React controls track the media element's playback state, expose an accessible seek slider, and indicate the starts of plays in an individual reel. Evidence links switch to the original and seek to the source timestamp. Element fullscreen keeps the themed controls visible. iPhone Safari can use native video fullscreen, and when fullscreen is unavailable the player expands within the page and can be dismissed with Escape.

## Play boundaries and names

The reel planner links nearby combat and objective HUD cues, with longer spacing allowed around a cashout cue. Edits keep a lead-in and preserve the action through its last cue. A repeated death card or confirmed change of camera perspective can end a play. When the cut has room to move after the action, the worker looks for a sustained relative lull in the original audio. The audio heuristic is independent of gunfight detection. The WebUI lists each play, its source range, detected cues, and the chosen ending when available.

A re-edit can reuse a completed cue report for the same recording and source fingerprint. It plans and renders a new export from the saved scan's source range. The job keeps its own ID and the source analysis ID. A new HUD scan remains available through **Build highlight reel**.

A linked match supplies the mode label when it includes one. Confirmed Cashout HUD cues supply a Cashout-family label when a match mode is unavailable. Reel identities use the dominant included event, the recording's local date, and the mode or THE FINALS fallback. Older completed reports receive identities at startup. New saved MP4 filenames include the reel identity and full export ID. Download names use the display title and a short export ID. Library display titles, watched originals, and saved export paths remain independent.

Individual reels use brief introductions at the start of retained plays. Major plays can use a full-frame animated treatment when enough setup precedes the first cue. Immediate action uses a compact treatment. A fast diagonal wipe crosses each existing hard cut while preserving the source ranges. Daily montage introductions appear after any overlapping transition, and can be disabled with cue overlays. New exports record their graphics version.

The editor counts distinct retained elimination and team-wipe cues. It shows a player when the retained elimination cues have a consistent, known perspective and player. The soundtrack continues through the graphics. Cash badges report confirmed team balance changes, and can combine changes if their observation times are distinct. Legacy reports without those times contribute only their largest confirmed change. A bounded OCR pass around retained objective cues checks the top-center round clock against neighboring frames. This region was measured on the supplied 720p and 1080p samples. The round clock and the cashout's own progress indicator are different signals. The latter still needs calibrated recognition and annotated objective footage.

An operator can save the ranked score and optional league for a full Embark ID mapped to an exact, case-insensitive HUD name within one recording. The overlay marks when the snapshot was entered. Cue binding requires a known first-person or spectator view. Daily reels use the saved snapshot when cue overlays are enabled. The finals.id API access page requires a Steam login. Direct server lookup awaits documented, authorized access.

## Daily reel assembly

The server uses the client's calendar day and time zone to look up completed reels from ready recordings. It prefers a completed full-recording analysis when one exists. The planner ranks eligible plays, tries to include a play from each recording within the length budget, and assembles selected ranges in recording order. It keeps complete plays when they fit and can shorten spare context when the cues and a death-card ending still fit. The job persists those ranges and their source fingerprints so retries use the same edit.

The media worker reads the selected ranges directly from the original recordings, fits them onto a shared canvas, and renders a single H.264 MP4 using AVFoundation. Crossfades and slides overlap neighboring clips and ramp their gameplay audio. The slide accent and animated title are drawn locally. Source validation and staged publication follow the same workflow as individual highlight reels.

The branded stinger animates a diagonal artwork layer over the cut and fades the separately composited logo in and out. It uses the bundled Highlighter wordmark by default and picks up `branding/logo.png` from its storage directory at render time. New per-recording and daily reel exports carry a small H in the upper-right corner. The watermark is composed separately under the transitions and captions. Event captions use the strongest supported cue inside the retained source range. Older reports can produce captions for team wipes and objectives. Reanalyze a recording to populate the newer HUD fields.

The bundled backplate in `WebUI/public/reel-theme/stinger.jpg` provides the stinger artwork. AVFoundation composites its motion, the caption text, and the replaceable logo on the Mac.

## Media analysis limitations

The Calibration page opens ready originals by recording ID and can jump to a cue from a reel's evidence list. Native AVFoundation and Vision inspect a single frame at a time on a utility task. The server caps decoded and preview dimensions and returns the actual decoded timestamp. The bench can compare colour and luminance crops with OCR text boxes and confidence, and saves validated HUD drafts in SQLite. Drafts support browser JSON import and export. Applying drafts to the automatic detector, saving frame annotations and comparing templates remain future work.

AVAssetReader decodes sequentially and selects about 2.5 frames/s for the reel scout. Cropped regions use fast recognition to decide when to run accurate recognition. Scheduled accurate samples and follow-up samples around detected banners cover temporary text misses. Only accurate readings generate cues. VideoToolbox capability queries report availability, not that a particular decode session used hardware. Real-time ratio, frame counts and OCR duration are measured per run. No benchmark or detection precision is claimed without annotated gameplay. Coordinates use a top-left normalized origin and convert to Vision's bottom-left origin. Profiles are validated, empty by default, explicitly uncalibrated, and never silently matched to a game version.

The English sample preset reads the lower-right spectator name while the respawn footer is visible, and reads the first-person name under the health bar. Repeated readings must agree before a cue carries a player handle. The scoreboard reader uses the cyan team badge and the balance column on supported Cashout layouts. It confirms changed balances against repeated reads and links a nearby positive change to a visible objective banner. Team score changes and spectator names describe the on-screen team and camera perspective. They do not by themselves assign credit for an objective.

## Design research (2026-12-04)

The official https://www.reachthefinals.com/ emphasizes uppercase sports/broadcast hierarchy and currently announces a HUD/UI rework. Keep game versions explicit. Red/off-white/charcoal values in tokens remain provisional; no official hex palette or font redistribution licence was established. Use original geometric marks and the open-source Barlow Condensed family (SIL OFL, https://github.com/google/fonts/tree/main/ofl/barlowcondensed), plus system body fonts. Do not ship Embark logos, extracted game assets or invented gameplay thumbnails. Empty libraries show an honest setup state. Unofficial, unaffiliated identity.

The display wordmark uses Barlow Condensed ExtraBold Italic with a red underline. The matching H follows the same lettering in the WebUI, browser and macOS icons, monochrome menu bar, and reel overlays. The checked-in WebUI brand images can be regenerated with `Scripts/generate-brand-assets.py` using Pillow. The macOS application icon lives in `Highlighter.icon` and is compiled by Xcode.

## Evolution

The working reel pipeline is experimental. Expand the reviewed corpus and validate detection before adding more cue types. Later work includes clip editing, soundtrack mixing, beat-aligned cuts, export presets, accounts, and remote access. The Publishing workspace accepts public finals.id player and club links as local roster references. Automatic club membership sync requires authenticated API access and documentation.

## Match stats and gameplay review

SQLite keeps one owner-confirmed match snapshot per recording. A snapshot can contain the player's full Embark ID, map, mode, match interval, placement, and player stats. The owner can enter stats from finals.id and preserve the source link. A documented finals.id match-data interface remains pending.

The optional Arenyze lookup uses the free-plan-capable player-matches endpoint. It sends only the explicitly entered Embark ID and configured API key, then caches recent responses briefly in memory. The server compares each returned match interval against two possible file intervals using the embedded media date or the filesystem modification date as either endpoint. Overlap orders the suggestions. A file timestamp may reflect capture, editing, or copying, and short clips can overlap more than one plausible match. Linking a result always requires an owner action.

Death review uses existing reel reports, including scans with no export. It groups nearby repeated death-card readings into navigable moments. The eight-second lead-in can show nearby observed HUD cues for context. Match totals describe the provider's match, while the review moments describe on-screen evidence within the selected source scan. Inferring positioning, squad coordination, or reasons for a death requires reviewing the footage and collecting annotated examples.

## Discord publishing

The server checks the schedule on the same utility worker loop as reel processing. A run becomes eligible at the configured local time and looks at the previous calendar day, including daylight-saving changes. It waits for that day's pending analysis and checks again if eligible clips are missing. The schedule can catch up within the posting day after a restart. Enabling or rescheduling starts with the next scheduled run.

SQLite associates the scheduled day and destination with its montage job before rendering. Manual posts support completed individual highlights and daily reels and use the reel and destination as a duplicate check. Uploads use Discord's HTTPS webhook with confirmation enabled and mentions suppressed. Individual posts include detected event totals. The connection check reads Discord's webhook metadata without posting or saving the draft URL. A timed-out or interrupted upload is recorded as uncertain for manual channel verification. HTTP 429 is retried after Discord's delay. The publisher creates a separate smaller MP4 when needed, using a 19 MiB attachment budget while keeping the full-quality download.

Webhook settings are stored in a private, owner-only file in configured storage, outside the public WebUI. The status API only indicates whether a webhook is configured. Roster filtering matches named HUD cues, with an optional Embark suffix removed from saved names. It filters reel selection while the watched-folder and analysis rules still govern ingestion.
