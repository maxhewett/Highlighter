# Trackable roadmap

## Automatic reel preview
- [x] Stable watched-folder imports enqueue one THE FINALS reel job per new recording.
- [x] The English HUD detector groups repeated cue readings, excludes death cards as events, and allows named spectator plays and corroborated team payouts.
- [x] The reel builder groups source windows and renders a validated H.264 MP4 with the first available audio track.
- [x] The WebUI shows analysis, source cue seeks, preview and download, including existing recordings and selected ranges.
- [ ] Validate broader HUD variants and event coverage with recorded annotations.
- [ ] Add publishing integrations after validating and securing the export workflow.

## M1 — Foundation
- [x] F01 Swift 6 server/tool Xcode targets build; SQLite migration and restart tests pass.
- [x] F02 Stable recursive imports, SHA-256 deduplication, source containment.
- [x] F03 Durable queue, priority, recovery, retry and cancellation.
- [x] F04 Native metadata/thumbnail pipeline and compatibility fallback.
- [x] F05 Versioned API, bounded playback with range support and WebSocket changes.
- [x] F06 React library/activity/setup shell; production static bundle.
- [x] F07 macOS menu bar controller with server status, WebUI access and owned-process shutdown.
- [x] F08 Shared generated Swift/CSS tokens; deployment and backup instructions.
- [x] F09 Host capability report and real-recording end-to-end smoke test.
- [x] F10 Add and pause watch folders in the WebUI, with per-folder scan status and settings that survive a restart.
- [x] F11 Simplify the playback workspace and provide phone navigation without a fixed sidebar.
- [x] F12 Persist per-folder controls for including subfolders and skip Highlighter exports during discovery.
- [x] F13 Enable, disable, and discover local network access in the WebUI, with a shortcut and link in the Highlighter menu.
- [x] F14 Configure scan frequency, file stability and automatic highlights in the WebUI.
- [x] F15 Add Sparkle update checks to the menu bar app and prepare an archive and publishing workflow for ShipHook.
- [ ] F16 Publish the first Developer ID–notarized ShipHook release and verify an update using the production feed.
- [x] F17 Enable Sparkle automatic downloads, installation, and relaunch when the owned server's work is idle.

## M2 — Calibrated detection proof of concept
- [x] D01 Standalone sequential frame sampler with configurable OCR regions and JSON metrics.
- [x] D02 Local sample corpus, versioned annotation schema and initial manually reviewed HUD cues.
- [x] D03 Web frame scrubbing, region drawing, cropped previews, draft profile import/export and OCR inspection.
- [ ] D04 Validate experimental elimination, objective and death cue rules across recorded HUD variants.
- [ ] D05 Detailed candidate scan, precision/recall benchmark and regression corpus.
- [x] D06 Repeated first-person and spectator handle reads, and corroborating team cash changes for the sampled cyan Cashout HUD.
- [ ] D07 Validate completed steal and stopped-steal cues with annotated footage across HUD layouts.
- [x] D08 Detect the contested projected payout on the supplied cyan-team Cashout sample and corroborate its earlier team steal with subtitles.
- [x] D09 Compare the contested-payout rule against ordinary payouts and successful ownership transfers in other recordings.
- [ ] D10 Validate projected payouts from a zero balance and short contest flashes against additional reviewed matches.
- [ ] D11 Validate low-health reads and assist-target splitting on more annotated recordings, including other HUD scales and views.

## M3 — Highlights
- [x] H01 Deterministic tested scoring/grouping/boundary primitives.
- [ ] H02 Add confirmed events, manual corrections and collections to persisted reel reports and source ranges.
- [ ] H03 Clip editor, event timeline, editable boundaries and event thumbnails.
- [x] H04 Representative reel covers selected around detected cues and displayed in the library.
- [x] H05 Thumbnail and reel badges count detected eliminations, team wipes, objective plays and assists in the exported clips.
- [x] H06 Review the lead-in to recurring death-card readings in a finished scan.
- [ ] H07 Collect annotated match footage and validate repeatable gameplay recommendations.
- [x] H08 Group combat and objective cues into plays and choose endings using HUD gaps, death cards, perspective changes, and relative audio lulls.
- [x] H09 Re-edit saved analyses, show play boundaries, and give downloaded highlights descriptive names.
- [x] H10 Display linked match modes and Cashout-family HUD evidence. Support library titles independent of source paths.
- [ ] H11 Identify additional modes and exact playlists from annotated footage.
- [x] H12 Title reels from included events, the recording date, and available mode evidence.
- [x] H13 Share a themed playback interface between original recordings, highlights, and daily reels.
- [x] H14 Open recordings by link and jump from a detected play to its point in the reel or original.
- [x] H15 Show live analysis progress, event markers and periodic frames in the WebUI.
- [x] H16 Group consecutive eliminations from the same view and require elimination evidence for team-wipe highlights.
- [x] H17 Configure the event types, minimum count and time window for a qualifying play in the WebUI.
- [x] H18 Reuse saved scans that yielded no qualifying play and allow completed results to be removed from Highlights and rebuilt.
- [x] H19 Show saved versions alongside the highlighted video. Rebuild using the selected scan and show which version was retained.
- [x] H20 Use relative audio around play boundaries and protect more lead-in and aftermath in daily objective clips.
- [x] H21 Build play titles from corroborated HUD actions, camera identity and round-clock evidence.
- [x] H22 Preserve the lead-up through payout for a contested Cashout sequence and title the defense when the camera and elimination evidence agree.
- [x] H23 Delete a highlight directly, reprocess its saved scan, and manage persistent recording skips from Settings.
- [x] H24 Recognize the experimental Point Break team-role HUD and preserve qualifying same-player streaks with labeled fast-forward gaps in highlights and daily reels.
- [ ] H25 Validate the Point Break defender HUD and objective milestones on annotated recordings.
- [x] H26 Carry same-life streak ordinals across cuts and distinguish corroborated rapid changes of elimination target.
- [x] H27 Add clickable gameplay markers to playback and descriptive default recording titles.
- [x] H28 Show event symbols by default and give recordings, highlights, and reels consistent playback details and chapter navigation.
- [x] H29 Keep the area below playback to timestamped plays and a single disclosure for technical details and management.
- [x] H30 Prioritize close combat, support bursts, corroborated low-health eliminations and same-life streaks, with routine payouts excluded by default in highlights and daily reels.
- [x] H31 Write action-led play titles with a named actor when the retained cues support it.
- [x] H32 Recover a highlight build from native decode failures with the configured FFmpeg and record the last readable scan position.
- [x] H33 Keep longer same-life streaks together with protected 2× gaps and base play titles on the eliminations shown.
- [ ] H34 Calibrate hit marker detection for protecting active combat between confirmed cues.

## M4 — Exports and montages
- [ ] E01 Confirm hardware encoding for the validated AVFoundation MP4 export.
- [ ] E02 Lossless/keyframe-aware export, audio selection, size presets.
- [ ] E03 Reusable montage templates, ordering and supplied music.
- [x] E04 On-demand daily reels that combine analyzed highlights across recordings by recorded or imported date.
- [x] E05 Adjustable video and audio crossfades, a slide with a moving graphic accent, hard cuts, and an optional animated title.
- [ ] E06 Local soundtrack upload, gameplay audio balance, beat detection and beat-aligned cuts.
- [ ] E07 Evaluate Apple Music options for sourcing soundtracks that can be exported with a reel.
- [x] E08 Branded stinger with generated artwork and a field-replaceable PNG logo.
- [x] E09 Animated cue captions for team wipes, objectives and named first-person or spectator plays.
- [x] E10 Manual and scheduled Discord webhook delivery with a smaller MP4 attachment when needed, persisted delivery history, and local player filtering.
- [x] E11 Shared Highlighter identity across the WebUI, menu bar, transitions, and new reel exports.
- [x] E12 Choose a dedicated subfolder, the original recording's folder, or a custom clip destination. Keep existing exports playable from their recorded locations.
- [x] E12 Animated openers and between-play wipes on individual reels.
- [x] E13 Add dated ranked score and league snapshots to named player and spectator overlays.
- [ ] E14 Verify automatic ranked context on a real recording with a live finals.id account and a settled ranked bracket.
- [x] E15 Animate play introductions at the beginning of the cut, with grouped eliminations, team wipes, team cash gain, and confirmed round clocks.
- [ ] E16 Validate cashout progress-to-time and steal detection on annotated objective footage.
- [x] E17 Show AVFoundation render progress and retry a failed save from a retained MP4.
- [x] E18 Revalidate published MP4s against their saved fingerprints when a share changes their timestamps.
- [x] E17 Verify webhook destinations and manually publish individual highlights with their detected events.
- [ ] E18 Coordinate a SwiftBot Highlighter event integration for gameplay notifications.
- [x] E19 Accumulate animated event symbols as cues happen in newly built highlight and daily reels.
- [x] E20 Restore the branded opener on individual reels and use the WebUI palette for larger event pills.
- [x] E21 Build a reel from an inclusive date range of analyzed recordings.
- [x] E22 Schedule a Discord reel for a custom session that can run past midnight.
- [x] E23 Show the next and latest completed sessions, build progress, and delivery history in Publishing. Allow a one-off build and post from the saved schedule.
- [x] E24 Preserve the original MP4 when it fits the Discord upload limit. Choose the upload limit in Publishing and verify the size and duration of any compressed copy.
- [x] E25 Retry confirmed Discord size rejections without rerendering the reel. Show upload errors and retry on the reel itself.
- [x] E26 Show the latest Discord session’s status and recovery action together. Recover confirmed size failures saved by version 1.0.4 using the existing reel.
- [x] E26 Add separate full-screen daily title and closing cards, locally drawn motion textures, and a shared list of scheduled and manual reel versions.
- [x] E27 Recount overlay events after trims and transition overlaps. Merge repeated sightings of the same named elimination banner when rebuilding from a saved scan.
- [x] E28 Give saved reels and new builds separate views. Keep a reel’s preview independent of date filters and show its queue, progress, and recovery actions in context.
- [x] E29 Frame gameplay so play titles, activity counters and ranked context can sit outside the HUD, with a full-screen layout option.
- [x] E30 Style the frame with textured angled panels and animate its edges at play starts.
- [x] E31 Post the MP4 to Discord with a short recording date or session date range.
- [x] E32 Build framed daily reels with contributed gameplay, player cards and labeled alternate-angle replays.
- [x] E33 Show child contributions and the Discord action or delivery state beside saved daily reels.
- [x] E34 Browse the combined library and request folder scans or highlight rechecks using the existing child pairing.
- [x] E35 Play paired recordings from the parent and inspect, cancel, or retry the selected processing job.
- [x] E36 Share structured parent and child troubleshooting reports through Activity and the read-only command-line client.
- [x] E37 Cut between corroborated player views on one fight timeline and preserve separate plays from the same match.
- [x] E38 Style framed exports with arena artwork, match labels, official rank badges, and an animated player-card handoff.

## M5 — Multi-user
- [x] U01a Optional private-LAN HTTPS access for the owner, with a locally generated access code and expiring sessions.
- [x] U01b Individual passkey accounts, playback and administrator roles, and account management from the host Mac.
- [x] U01g Change an existing passkey account’s access from the menu bar without reenrollment.
- [x] U01f Authenticate a custom HTTPS hostname behind a local reverse proxy and preserve direct LAN access.
- [ ] Manage certificate trust and renewals across client devices.
- [x] U01c A phone access mode without an access code for testing on a private LAN, with a Mac menu setting for switching to HTTPS and sign-in.
- [ ] U02 Uploads, shared collections and per-player libraries.
- [x] U03a Local watch roster accepts public finals.id player and club links.
- [ ] U03b Authenticated finals.id provider and automatic club roster sync.
- [x] U03c Attach match stats to a recording by hand or confirm an optional Arenyze timestamp suggestion.
- [x] U03d Configure an owner-only, write-only Arenyze key in the WebUI and look up current ranked scores for an overlay draft.
- [x] U03e Reuse the saved player roster for match and rank lookups and reel filters.
- [x] U03f Save and check an owner-managed finals.id API key and use the documented match and rank endpoints.
- [x] U03g Optionally enrich highlights with a confirmed finals.id match delta, profile or bracket rank score, and evidence of a higher-RS opponent.
- [x] U03h Suggest PlayScope rounds by capture-time overlap and link one round’s PC performance and exact finals.id match to a recording.
- [x] U03i Find finals.id matches near older recording dates and allow lookup using the configured key’s account.
- [x] U01d Manage existing watch folders and standard clip locations from access-code-free LAN sessions.
- [x] U01e Offer full WebUI settings on trusted routed private networks and apply network listener changes from the WebUI.
- [ ] U04 Investigate synchronized multi-perspective edits.
- [x] U04a Combine finished highlights from child instances for one parent’s scheduled or manual session delivery.
- [x] U04b Align visible finals.id matches and round windows with the recording clock and first-person HUD activity.
- [x] U04c Balance the session reel by contributor and include verified alternate angles from recordings that produced no export.
- [x] U04d Browse recent games with connected camera coverage and group corroborated plays using round clock and payout evidence.
- [ ] U04e Calibrate round-start and scoreboard alignment across game modes with reviewed, synchronized recordings.
- [x] U05 Persist recent operational diagnostics and copy contextual logs from errors in the WebUI.

Checkboxes mean implementation and relevant verification completed; partial work remains unchecked. See Verification.md for evidence and limits.
