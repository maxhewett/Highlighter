# Verification — 2026-12-04

## Home and navigation — 2026-12-30

Checked the continuous header, raised action dock and Time Machine in Classic and Afterimage Light with a five-date sample library. Desktop checks covered selecting a background window, clicking a timeline label, keyboard jumps to both endpoints, opening a recording and returning to the same date. At 390 pixels, opening a reel immediately after a jump and closing it kept the archive in position and returned focus to the reel. Checked the empty library and the 320-pixel layout. These checks used browser viewport emulation. Physical touch gestures and reduced motion still need a device check.

The local sample library showed five dated rank snapshots and one Activity indicator. Scrubbing the chart selected the Dec 12 score of 31,508 RS. A single-score fixture showed the score and coaching counts without a trend. The reel gallery returned to the same 246-pixel scroll offset after Escape. Direct links opened over the gallery. Home playback advanced in the dialog and returned focus to Watch reel on close. A 390-pixel Afterimage viewport displayed the highlight sheet and the score chart. The preview used synthetic rank history and a sample video. Live publishing and rebuilds were outside this check.

The revised frame stayed attached to the viewport after scrolling 870 pixels through Coach on desktop and 455 pixels through Home at 390 pixels wide. The desktop tab expanded from 54 to 105 pixels on selection. On a 320-pixel phone layout, the More panel opened above the bottom bar, Tab reached the tools, Escape returned focus to More, and HUD calibration opened with its short label visible. The sample reel played in place on Home and in the gallery, with the cover visible during loading. These checks used browser viewport emulation and local sample responses.

The production WebUI built with TypeScript and Vite. Browser checks used a labeled sample library in Classic and Afterimage at widths from 320 to 1280 pixels. Checked reel browsing, switching between highlights and recordings, the new reel period selector, the linked coaching review, the empty library, the More menu and the Finals ID settings shortcut. The sample supplied the rank, coaching text, scan percentage and delivery history. These checks did not run a scan or post to Discord. Reduced motion has a CSS fallback and still needs a separate device check.

## Automatic highlight reel preview

The receiving Mac produced H.264 MP4s with one audio track from the 1080p and 720p action samples and both 15-minute matches. The two spectating samples produced HUD cue reports without exported clips. The recordings are opened in place. The browser played a finished MP4 and jumped from a cue at 12.083 s back to that time in the original recording.

| Recording | Source runtime | Latest test reel |
| --- | ---: | ---: |
| THE_FINALS_1390634531249192960 | 30.4 s | 2 clips, 20.0 s |
| 10 STREAK | 132.1 s | 4 clips, 58.2 s |
| Full match, 25 October | 15 min | 9 clips, 80.4 s |
| Full match, 24 November | 15 min | 14 clips, 147.6 s |
| spectatingmultikill | 19.1 s | Cue report |
| Stopped a steal | 49.9 s | Cue report |

The full-match HUD scans took 142.3 s and 272.9 s respectively in separate debug runs on the Apple M2 Mac. Manual review of the 25 October clip showed a revive interaction marker near 4:12. Detector v3 kept the prompt in the cue report and the corrected MP4 omitted that source range. The earlier run remains in the recording's run history.

- A fresh watched-folder test imported four real clips and queued reel jobs automatically. A separate test introduced an incomplete file after startup, replaced it with the finished recording, and confirmed that the watcher waited for stability before importing it.
- A graceful stop interrupted a running reel. After restart the same job UUID completed and exported a verified MP4. The source stayed ready for viewing during recovery. Cancelling an active MP4 render left no staging file or downloadable video. Retrying the job published a valid MP4.
- The HTTP checks passed for MP4 download headers, video byte ranges and missing artifacts. A partial scan from 10 to 22 seconds returned an MP4 using source ranges inside that interval. Duplicate active requests returned the same job.
- The updated project built the server, standalone analyzer, WebUI and menu bar app. Sixteen tests passed. The optional FFmpeg compatibility test was skipped. The sample corpus includes seven visually checked positive points and the reviewed spectator and revive-marker cases. Frame sampling may shift a cue timestamp or miss brief text. Player attribution stays unknown unless spectator evidence is present.

## Laughter detection, 29 December 2026

Seven 15-minute recordings with voice chat mixed into their single audio track were checked on an 8-core Apple silicon Mac with macOS 27.2.1. The owner listened to six matches from four of them and confirmed all six as laughs. The rule was then set on those same laughs, so this is not a measure of accuracy.

| Rule | Confirmed laughs found every time | Unconfirmed matches in all seven recordings |
| --- | ---: | ---: |
| 2 windows at 0.6 confidence covering 2.25 s | 4 of 6 | 1 |
| 2 windows at 0.5 confidence covering 1.69 s | 6 of 6 | 8 |
| Confidence of 0.35 or more, added up over time to 0.4 | 6 of 6 | 6 |

All three rows use 1.5-second windows starting every 0.1875 seconds. "Every time" means at eight start offsets within one window step and in scans of the whole recording. With the last rule, the weakest confirmed laugh scored 0.53 against the limit of 0.4. The unconfirmed matches may be real laughs or false matches. No recording has been annotated from start to end, so the number of missed laughs is unknown.

An earlier version asked AVAssetReader for 16 kHz audio. Buffer sizes varied between runs, each buffer was converted separately, and identical scans gave confidences that differed by up to 0.18. Reading at the recorded rate gave identical scores in three repeated scans of a two-minute section.

## Frustrated moments, 29 December 2026

The same seven recordings were transcribed on the same Mac with macOS 27.2.1. The owner first reviewed eight samples and chose complaints and regret over bare swearing. The wording rules were then written against these transcripts, and the analyzer listed 14 moments. The owner judged three more and rejected one, a “should have been” remark that was not about a person. The regret wording now needs a person or a dropped subject. Applied again to the saved transcripts, the rules list 13 moments, 8 complaints and 5 regrets, with none in one recording. This is not a measure of accuracy.

Apple's on-device language model was also tried on 106 moments that contained swearing, complaints or regret. It labelled 98 of them frustrated, including plain praise, so it is not used.

Reading one recording's audio from the video and from a separate copy found the same moment. Scans of all seven recordings, two of them read from the original videos, finished in 96 seconds, along with a laughter check. No recording has been annotated from start to end, so missed moments are unknown.

## Voice profiles, 29 December 2026

The seven recordings above were checked through the bundled server on an M1 Mac with macOS 27.2.1. Their original audio was copied without re-encoding into small stand-in videos with a black picture. The owner had listened to samples of seven voices from an earlier test and confirmed them. The matching limit was set on these same recordings, so this is not a measure of accuracy on new ones. The reference below is the earlier test's timing for those voices. Only samples of it were checked by ear.

| Check | Voices found | Matched speech given to the right voice |
| --- | --- | --- |
| Automatic | The 7 confirmed voices | 91.5% |
| One recording checked again with 5 voices | The 7 confirmed voices | 95.0% |

The automatic check joined two people in the 23 November recording. Checking it again with the right number of voices separated them. Checking the 24 October recording again with 7 voices also added an eighth voice that the owner has not identified.

All seven 15-minute recordings took 56 seconds, including the first model download. The helper used up to 663 MB while running, and that memory was returned each time it exited. It gave the same result with network access blocked. Turning the feature off during a scan stopped the helper, removed its temporary audio and saved nothing. After deleting every voice, a saved name could no longer be found in the database files.

Settings → Voices was used in a browser at desktop and phone widths to play a sample, save a name, refuse a duplicate name, combine two voices and delete one. Merging by giving two voices the same person, ignoring and restoring a voice, and tagging from a list of 1,000 Discord members were checked the same way with synthetic voices and members. Naming later moved to Library → People, and names were added to clips. Playing a voice, choosing a known person, someone from Discord or a game announcer, renaming, taking a voice away from a person and undo were checked again with synthetic voices. On a rendered 23-second laugh clip with synthetic voice times, tapping a person played their line and stopped, the ring followed the synthetic times, and the original recording used its own times. Both pages were checked at desktop and 375-pixel widths in the default theme, and at desktop width in Afterimage light and dark. The names on clips have not been compared with who is really talking. The member list has not been tried with a real Discord server or between two real Macs. Recordings from other groups, other languages and separate microphones have not been tried. The local builds are unsigned, so a signed release containing the voice helper has not been checked.

## Receiving Mac baseline and menu bar app

MacBook Pro with Apple M2, 24 GB RAM, macOS 27.2.1, Xcode 27.2 and Swift 6.4.2. Xcode was selected for the build commands with `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`. The source and original library-state archives both matched their transferred checksums.

| Check | Result |
| --- | --- |
| Native build and tests | Server suite passed, with 10 core and 2 API tests executed. The optional MKV fallback test was skipped because FFmpeg/FFprobe were unavailable. Highlighter and MediaAnalyzer built sequentially with the shared Xcode wrapper. |
| WebUI and packaging | Frozen pnpm install and production build passed with standalone Node 24.22.3. The app launched from a copied bundle outside the checkout, started the embedded server as its child, and served its bundled WebUI. |
| Library | Fresh import found all six recordings, with matching transfer SHA-256 fingerprints, metadata and thumbnails. No scan errors. |
| Delivery and playback | All six recordings passed streaming range and JPEG checks. WebSocket invalidations, idle quiet, favorite persistence and production assets passed. The browser decoded and played the short 1080p spectating recording. |
| Process ownership | Duplicate server startup against the library directory was rejected. A macOS quit request closed an active WebSocket with code 1001 and stopped the app-owned listener. The app attached to an independently started server and left it running after quit. Direct menu-item clicks remain unverified. |
| Other checks | Shared tokens and project plists passed validation. VideoToolbox reported H.264 and HEVC decode and encoder session availability. Actual use by AVFoundation remains unmeasured. |

The repeat 3 fps OCR study on the same 19.0567 s recording decoded 1,144 frames, sampled 58, analyzed 174 regions and retained 86 OCR observations. The decode/OCR loop took 51.96 s, including 51.34 s in OCR. This is one debug run. The profile generated zero gameplay events because its rules are disabled. Three manually inspected frames confirmed coexisting elimination and death-card cues under spectator controls. The initial annotations and their source binding were validated against the versioned schema, imported recording and HUD profile. See [sample notes](Samples.md).

## Originating Mac foundation

| Component | Evidence | Result |
| --- | --- | --- |
| Native Xcode project | Server scheme tests; Highlighter and MediaAnalyzer schemes built independently | Pass, Swift 6.2.4 / Xcode 26.3, macOS 26.0.1 arm64 |
| Persistence and queue | 11 core tests, including migration/reopen, atomic duplicate imports, stability, recovery/retry, priority, queued cancellation and active shutdown cancellation | Pass |
| Media compatibility | Synthetic 1-second, 320×180 H.264 MKV generated in a temporary test directory; metadata and decodable JPEG obtained via configured fallback; source fingerprint unchanged | Pass; optional Homebrew FFmpeg tools present on this host |
| API and ranges | 2 API tests covering local Host/Origin enforcement, missing IDs, inclusive ranges, suffix/end clamping and 416 beyond EOF | Pass |
| Actual recordings | All 6 user-supplied Samples imported, metadata populated, jobs completed, no scan errors | Pass; originals referenced in place |
| Live streaming | Scripts/smoke-test.py checks all 6 recordings: JPEG, 1024-byte 206 response, Content-Range, 416 beyond EOF | Pass |
| Live updates | Scripts/check-live-api.mjs checks WebSocket handshake, no idle invalidations, favorite persistence/change notification and production HTML/JS; original favorite restored | Pass |
| WebUI build | pnpm install --frozen-lockfile --offline; pnpm build (TypeScript and Vite) | Pass; esbuild alone permitted to run its install script |
| WebUI runtime | Safari displays the actual six-recording library and thumbnails; spectatingmultikill playback displayed with progressing elapsed time and native browser controls | Pass |
| macOS runtime | SwiftUI library displays all six thumbnails; AVKit sheet displays advancing frames from spectatingmultikill | Pass |
| Shared tokens | Scripts/generate-tokens.py --check | Pass |
| Project/service syntax | plutil validates project.pbxproj and launchd template | Pass; service not installed |
| iOS target | Build attempted using Highlighter-iOS | Not verified: required iOS platform/SDK is not installed in this Xcode environment |

Native playback uses AVPlayerView on macOS and AVPlayerViewController on iOS within SwiftUI representables. The sheet owns its AVPlayer through a StateObject, so player lifetime follows the presented recording. The app property list permits HTTP only for loopback hosts; it does not enable arbitrary insecure remote loads. A crash observed in the system SwiftUI VideoPlayer overlay motivated the direct AVKit view. Actual iOS runtime behavior remains unverified.

Tests involving synthetic media or transport bytes explicitly label their fixtures. No synthetic gameplay, thumbnails or event labels are inserted into the user's library. The MKV fixture is temporary and removed after its test.

## Initial analysis measurement

Host: Apple M2, 8 CPU cores, 16 GiB RAM, macOS 26.0.1. Debug analyzer build. Source: Samples/Spectating/Multikill/spectatingmultikill.mp4, 19.0567 seconds, 1920×1080 H.264. Profile: samples-1080p-ocr-study, uncalibrated with three regions and no event rules.

| Measurement | Observed value |
| --- | ---: |
| Requested sampling | 3 frames/s |
| Decoded frames | 1,144 |
| Sampled frames | 58 |
| Regions analyzed | 174 |
| OCR observations retained | 105 |
| Gameplay events | 0 (rules disabled) |
| Decode/OCR loop | 5.988 seconds |
| OCR work | 5.284 seconds |
| Loop/source duration ratio | 0.314 |
| Full command wall time | 10.15 seconds |
| Process user/system CPU time | 1.71 / 0.76 seconds |
| Maximum process resident set | 66,125,824 bytes (~63.1 MiB) |

The internal loop timer excludes initial asynchronous asset loading and process startup. OS media/Vision service work is not completely represented by process CPU time. This is one initial run, with no statistical confidence interval, cold/warm comparison, full-game analysis benchmark or validated precision/recall. Do not generalize it into a performance guarantee.

VideoToolbox reported H.264/HEVC hardware decode availability and successfully created hardware-required H.264/HEVC encoder sessions when queried outside the tool sandbox. That establishes host availability, not actual acceleration of every AVFoundation operation. The earlier sandbox-only query could not create encoder sessions and is not the host capability result.

## Daily reel verification (2026-12-04)

The Server test suite covers the 23-hour Auckland calendar day at the spring daylight-saving change, selection across recordings, and durability of the queued edit. A synthetic video regression test exports all three transitions between 720p and 1080p clips and samples decoded pixels before and after the change in resolution.

The six-recording sample library was migrated from schema v4 to v5. Existing reel jobs and their reports were preserved. With **Imported on** set to 2026-12-04 in Pacific/Auckland, the slide export rendered three clips from three recordings in 44 seconds of video. The crossfade export rendered six clips from four recordings in 87.5 seconds of video. Both were 1920×1080 H.264 MP4s with a gameplay audio track. Frame inspection confirmed usable gameplay on both sides of the resolution change, the red-and-white slide accent, the crossfade, and a legible opening title. The download returned the requested byte range and an attachment filename. Empty and invalid dates returned HTTP 400, and repeated submissions with matching settings shared the same active job.

In the bundled WebUI, the crossfade preview played at 1080p and switching run history loaded the slide preview and its separate download. Submitting **Recorded on** 2026-11-24 with **Hard cut** and the opener disabled produced a 45-second reel with three clips and a download without refreshing the browser.

## Branded effects and gameplay context (2026-12-04)

The bundled app rendered an 83-second, 1920×1080 H.264 daily reel with audio, eight clips, and material from all six supplied recordings. Frame inspection at 15.33s, 15.70s, and 16.33s confirmed the generated image entering diagonally, a fully visible logo at the center of the transition, and the next clip after the sweep. A separate export in an isolated library used a transparent synthetic `branding/logo.png`. The replacement was visible over the same artwork.

Detector v4 reported a +$18,500 cyan-team balance change around the cashout in `Stopped a steal`, and produced an eight-second cut from that result. At 47.33s in the daily reel, the rendered caption reads **CASHOUT COMPLETE** and **+$18,500 TEAM SCORE**. At 73.70s the overlay reads **ELIMINATION** and **SPECTATING STELLARBID**. The daily review panel also showed the first-person handle **maximillian** on a cashout cue. These checks cover local sample footage. Steal and stopped-steal attribution still needs annotated examples across game modes.

## Discord publishing verification (2026-12-04)

The Server test suite exercised previous-day scheduling, refusal to backdate activation, named cue filtering, webhook host validation, mode-0600 settings storage, and delivery deduplication after a restart.

An isolated library used the production publisher with a simulated Discord receiver. The 83-second branded reel arrived as an 8,635,344-byte H.264 MP4 with its original duration and one audio track. A simulated 09:30 Auckland run created the previous day's reel, filtered the edit to six clips tagged with the selected HUD handle, and posted one 37.27-second attachment after the publisher restarted. The upload receiver saw two valid multipart posts total, one manual and one scheduled. A live Discord channel requires a user-supplied webhook.

## WebUI folder monitoring and reel posters (2026-12-04)

The Server tests verified local folder registration, cross-origin rejection, duplicate roots, pause persistence and byte-range playback from a paused root. The live smoke test used supplied footage copied into a temporary nested folder registered while the server was running. It checked file stability before import and automatic reel generation. The generated JPEG was an actual gameplay frame at 0.80s, close to the sample's displayed cashout cue. The posted reel report and completed job both included the source frame time.

The same run restarted the server with the folder paused, confirmed playback of an already-imported recording, and verified that discovery resumed on request. Renaming the watched directory simulated a disappearing root. Restoring the directory returned the monitor to Watching. A second copy of an existing recording did not create a duplicate import.

## HUD calibration and highlight counts (2026-12-04)

At 2.100 s in the annotated `THE_FINALS_1390634531249192960.mp4` sample, the reference center region returned “CASHOUT COMPLETE BONUS” and “$10,000” in both colour and luminance. The browser test drew and named a region, saved a draft, exported and re-imported it, and followed a reel cue to the corresponding original frame. A restart of the test library preserved the saved profiles.

The six-recording test library backfilled counts for ten older exports. Counts were checked against each reel's retained source segments. The sample recording's library thumbnail showed two detected eliminations, one objective play and one assist. Synthetic test data checked duplicate cue IDs, cues clipped at a segment boundary, profiles that declare themselves calibrated and requests for footage outside configured roots.

The Server scheme passed 28 Swift tests. The production WebUI, macOS app, and standalone MediaAnalyzer built. The live reel smoke test checked byte ranges, thumbnails and MP4 downloads.

## Authenticated phone access (2026-12-04)

The running menu bar build listened on the Mac's private IPv4 address for HTTPS and kept the original HTTP listener on loopback. The phone-access check verified the certificate against its generated CA, cookie flags and sign-out invalidation, wrong-code and cross-origin rejection, authenticated WebSocket upgrade, and authenticated byte-range playback. It also checked that guests could open the sign-in page and that API, WebSocket, and media requests required a session. The existing smoke test passed against the loopback listener with six recordings and ten exported reels.

The Server scheme passed 28 Swift tests. The production WebUI, macOS menu bar app, and standalone MediaAnalyzer built. The generated iPhone setup profile passed plist validation. Installing the trust profile and opening Safari remain to be tested on the physical iPhone.

## Highlighter branding (2026-12-04)

Browser checks showed the underlined desktop wordmark and the standalone H at a 390-point viewport. The macOS bundle contains the matching ICNS icon and the menu's monochrome glyph. Using the supplied gameplay, a two-clip daily reel exported to a 29.27-second H.264 MP4 with audio. Frame inspection confirmed the upper-right glyph during gameplay and the underlined wordmark at the midpoint of the stinger. A synthetic hard-cut fixture also verified that the glyph was present in encoded pixels while the centre retained the original picture.

The Server scheme passed 29 Swift tests. The production WebUI, menu bar app, and standalone MediaAnalyzer built. The Mac playback and phone HTTPS smoke tests passed.

## Match and death review (2026-12-04)

The Server tests used a synthetic Arenyze response with two nearby matches to verify URL encoding, full Embark IDs, overlap ranking, explicit confirmation, stat validation, persistence across database reopen, and unlinking. Live Arenyze lookup needs an owner-supplied API key. The finals.id workflow was verified using manual entry.

In a temporary library, the browser saved and reloaded synthetic match stats, including a zero result and a source link. In the supplied November 24 recording, the selected scan produced 15 grouped review moments from repeated death cards. The first observed card began at about 44.87 seconds, and selecting its lead-in loaded the original recording at about 36.87 seconds. These timestamps describe detection evidence. Drawing conclusions about each death remains a manual review step.

The Server scheme passed 30 Swift tests. The WebUI, menu bar app, and standalone analyzer built. Loopback playback and phone HTTPS smoke checks passed.

## Optional phone access code (2026-12-04)

The live Mac checked the no-code HTTP mode using its private LAN address. The WebUI, library, match review endpoint, WebSocket, and byte-range video playback opened without signing in. The same checks verified Host and Origin restrictions and rejection of folder administration and Discord access. A separate temporary listener verified that access-code mode still uses HTTPS and enforces sign-in, sign-out, and authenticated streaming.

## Connected plays and mode-aware names (2026-12-04)

Re-editing the supplied 30-second Cashout recording reused the saved analysis and turned the old 0–4.0 and 7.1–23.2 second cuts into one 0–29.2 second MP4 with audio. The source payout, two eliminations, and one assist were included. The recorded end reason was an audio lull. The browser showed those grouped cues and the mode evidence. The downloaded filename included the date, Cashout label, main cue, and play count.

A short re-edit in the isolated library used a window of the saved November 24 full-match cues. The saved death card began at 362.98 seconds and the rendered play ended at 364.08 seconds. A fresh scan of that narrow window produced a single assist reading, illustrating the effect of scan timing on marginal cues. A library title update in the isolated library kept the source filename and path.

The Server scheme passed 35 tests, including synthetic forward and reverse combat/objective chains, death and POV boundaries, audio lulls, daily length budgets, safe naming, and re-edit job persistence. The production WebUI, menu bar app, and standalone analyzer built. The phone and loopback playback checks passed.

## Animated individual reels and ranked snapshots (2026-12-04)

Re-edited the saved full-length analysis of the supplied November 24 recording (15:00 source). The new export is **2 Team Wipes · THE FINALS · 24 Nov 2026**, with 14 plays and a 3:45.57 1080p H.264 MP4 with one audio track. No specific playlist was linked or detected. Local frame inspection confirmed the opening card at 0.65 s, the diagonal transition around 14.22 s, and the named spectator caption at 21.52 s. The phone endpoint returned a valid partial MP4 and the descriptive attachment name.

The Server test run reported 36 tests and skipped the optional FFmpeg fallback. Coverage includes legacy reel title backfill and synthetic ranked snapshot persistence, exact HUD name matching, and exclusion from unknown perspectives. The WebUI, menu bar app, and standalone analyzer built. The smoke test and phone-access checks passed. The sample reel uses observed HUD names and did not have a confirmed rank snapshot. The public finals.id API access link redirects to Steam sign-in.

## Themed WebUI player (2026-12-04)

Checked the deployed LAN WebUI against the 3:45 highlight reel, an 83-second saved daily reel, and the 15-minute original. The browser exercised play and pause, ten-second skip, keyboard scrubbing, volume and mute, and 1.5× speed. The highlight timeline showed thirteen boundaries for fourteen plays. The first play's review link switched to the original and landed at 0:28.

At a 390-pixel viewport, the transport fit without horizontal clipping and the reel played inline. The embedded browser declined native fullscreen, so the player filled the viewport with its themed controls and exited via both Escape and the on-screen button. Native fullscreen on physical iPhone hardware was not exercised. The Server tests, WebUI and native builds, MP4 range smoke test, and LAN phone-access check passed.

## WebUI redesign and play navigation (2026-12-04)

Inspected the deployed LAN site at desktop and at a 390-pixel viewport. Verified the bottom navigation and More menu, library search and favorites filtering, list layout, the original recording dialog, and direct links from originals to Highlights. Selecting the November 19 reel and reloading retained that recording via its URL. Daily reels showed an existing export on entry, and the Activity page kept its job history behind a disclosure.

In the November 24 reel, the second play landed at 0:14 in the edit and at 0:55 in the original. Preview, stored reports, and download range checks passed against the same library. The production WebUI and menu bar app built. The Server tests, standalone MediaAnalyzer build, phone-access check, and media smoke test passed.

## Play introductions and objective context (2026-12-04)

Rendered three graphics-v3 exports from retained cue reports. The 16.83-second spectator sample shows STELLARBID and three detected eliminations at the start. Its opening graphic is visible at 0.60 seconds and gone at 2.35, before the first recognized elimination at 7.00 in the edit. The 15.58-second cashout sample shows the corroborated +$18,500 team balance change and a 0:00 round clock at the cashout cue. The source showed 0:00 on the corresponding nearby frames. The supplied example had a cashout-complete cue. Cashout-specific countdown and late-steal recognition need annotated samples.

The 225.07-second November 24 export contains 14 plays. Sampled frames showed a compact first card and a full-frame named multikill at the start of the second play. All three MP4s returned valid byte ranges over the phone address. The Server tests reported 38 tests with the optional FFmpeg test skipped. The WebUI and both native builds, phone-access check, and playback smoke test passed.

## Processing progress and export retry (2026-12-04)

An isolated run used the supplied spectator recording and observed live scan percentages, three detected event markers, two JPEG previews, and measured AVFoundation render progress. An unavailable destination caused publication to fail after the MP4 had been retained. After a server restart and a destination change, retry published the same MP4 bytes and served a valid video byte range. A native test forced the exclusive-create path and verified it preserved an existing file at the requested output path.

A separate temporary probe on the remote Captures SMB share reproduced errno 45 (Operation not supported) for exclusive rename. Exclusive creation, writing, synchronization, and readback worked on the same share. The previously failing 15-minute recording then produced a 170.82-second, 14-play H.264 reel in the share's Highlighter Clips folder. The LAN API returned a valid byte range from that MP4. These results describe that share's capability, which can differ across NAS configurations.

An isolated configuration cycled network access off, on, and off across restarts. The loopback API responded in every state and the LAN listener responded only while enabled. The deployed WebUI also loaded from another machine, displayed the active scan and JPEG preview, and showed the correct LAN address in Settings.

## Play grouping and NAS playback (2026-12-04)

The affected reel's three separate elimination clips began from cues at source times 346.2, 360.0 and 369.4 seconds. Re-editing the saved scan put them in one three-elimination play starting at 0:24 in the new nine-play reel. A rendered frame from the local spectator sample confirmed a full-frame multikill intro with the three-elimination badge before the first action. Synthetic cases covered passive wipes, a nearby participating elimination, and intervening death or camera changes.

The failing NAS export's final modification time differed from its registered value by 6.33 seconds. An independent SHA-256 check matched the registered fingerprint. After deployment, the existing export returned successful HEAD and byte-range responses, and both it and the re-edit displayed advancing video in the browser. The re-edit also sought to the three-elimination chapter. The Server suite passed 41 tests, and the WebUI, MediaAnalyzer and Highlighter builds passed.

## WebUI settings and THE FINALS lookups (2026-12-05)

Browser checks showed scan, pause, recursion and standard clip destination controls in an access-code-free LAN session. The Mac session showed the new-folder and custom-destination controls and the Arenyze key form. A separate browser fixture made library requests fail and confirmed Settings still loaded from its own endpoints. API tests rejected LAN requests for a new watch path, a custom destination and a key update. Synthetic provider responses verified the match time overlap ranking, the current ranked score lookup and the separation between a lookup and a saved recording snapshot. The saved key stayed out of responses, had permissions `0600`, and was available after reopening the provider. The Server suite passed 41 tests, and the WebUI, MediaAnalyzer and Highlighter builds and local media smoke test passed.

## Highlight selection and animated counters (2026-12-05)

An isolated server imported the supplied spectator recording and exported all three detected eliminations under the default two-events-in-eight-seconds rule. Frames from the MP4 showed the counter absent before the first retained cue and then incrementing to one, two and three. The final placement sits above the spectator card in this sample.

Raising the minimum to four completed the same saved scan with no MP4. Rebuilding with those settings returned the same job UUID after a server restart. Removing the results hid the report, video and poster routes while preserving the original and the exported file. Restoring defaults rebuilt from the retained cues. A daily reel used the rebuilt version and returned a valid H.264 byte range.

Native tests covered duplicate cues, rolling windows, disabled events, recorded-view changes, team-wipe participation and persistent empty results. The Server suite and WebUI, MediaAnalyzer and Highlighter builds passed. The optional FFmpeg test was skipped. The media smoke test validated original and reel playback, empty reports and removed reel routes.

The browser on the LAN listener loaded and saved the highlight selection settings, exposed the rebuild and removal controls, and played the new 16.83-second reel.

## Branded opener and event pills (2026-12-05)

Rebuilt two supplied gameplay recordings from saved analyses. The 16.83-second spectator export showed the opener at 0.60 seconds, cleared it before the first elimination, and reached three eliminations. The 29.22-second Cashout export showed the gold objective and green assist pills alongside the neutral elimination pill. Both new H.264 exports served valid byte ranges. The Server suite, WebUI, MediaAnalyzer and Highlighter builds passed.

## Highlighter 1.0.2 release archive (2026-12-05)

Verified the ZIP, the ad hoc signatures after extraction, and the arm64 app and server binaries. The packaged server upgraded a copy of a schema 11 library to schema 12 and retained its six recordings and 20 reel reports. The extracted menu bar app reported version 1.0.2, served its bundled WebUI, passed the playback and phone access smoke tests, and served the updated Cashout reel over LAN.

## Date ranges, overnight sessions and finals.id (2026-12-05)

A reel for 19–28 November included three source recordings, including highlights from both endpoint dates. The WebUI loaded the saved range and played the completed 90-second MP4 over LAN. Tests covered an inclusive range over the Auckland spring daylight-saving change and the evening-to-morning window for a 09:00 Discord schedule.

The WebUI exposed separate finals.id and Arenyze key fields and the 21:00–02:00 scheduling controls. HTTP tests with synthetic provider responses verified private key storage, the authenticated account check, roster reuse, and filtering of redacted matches and hidden ranked scores. They did not use live credentials or send a Discord message. The WebUI and native builds, Server tests and playback smoke tests passed.

## Highlighter 1.0.3 release archive (2026-12-05)

Verified the ZIP, signatures after extraction, and arm64 app and server binaries. The extracted app reported version 1.0.3, served the date-range reel and its download over LAN, and bundled the new calendar, session window and finals.id controls. The owner-only player and key-management checks and the original and reel playback smoke tests passed.

## Automatic Discord reels and attachment quality (2026-12-05)

The Server test started an overnight schedule while a recording was still being analyzed. It verified the waiting state and the saved-player filter, then built and sent one reel to a test webhook using the real render worker. A following scheduler tick and an on-demand request reused the existing delivery. The local browser showed the automation, overnight session and upload limit controls. The WebUI and native builds, Server tests, and local and LAN playback smoke tests passed.

A stored 90-second 1080p daily reel used for the upload check was 121,094,703 bytes. The previous attachment path produced a 568×320 MP4 of 9,367,865 bytes. The updated 20 MB setting produced 1280×720 at 18,434,078 bytes, and the 50 MB setting produced 1920×1080 at 42,932,946 bytes. Both copies retained the full duration and audio. The attachment path reused the original MP4 when it fit the budget. Live Discord playback was outside this check.

## Highlighter 1.0.4 release archive (2026-12-05)

All 45 tests in the Server scheme passed in its Debug test configuration. The WebUI, Release MediaAnalyzer and Release Highlighter app built successfully. The packaged and extracted Apple silicon app and server passed signature verification. The extracted app reported version 1.0.4 and served the Discord status endpoint and updated Publishing assets from an isolated library.

## Routed settings, Discord retries and motion preview (2026-12-05)

The local preview exposed full management from a test listener on `10.0.0.206` to a host on `192.168.2.8`. An isolated test changed recording settings from the network listener and verified that loopback saw the same values. The test then changed the listener port and disabled network access from the network listener itself. Loopback remained available and cross-origin writes failed. The browser showed network settings, recording processing, delivery controls, and saved highlight and daily reel versions.

The installed 1.0.4 server's delivery history showed confirmed size rejections for one manual and one scheduled reel, both approximately 88 MB. The new test sent a synthetic MP4 to a simulated webhook, observed a size rejection, then sent a smaller copy from the same saved reel and remembered the successful limit. No live post was sent during verification.

A 24.47-second MP4 rendered three excerpts from a saved montage at 1920×1080 with one audio track. Checked frames showed the full-screen title card, red halftone stinger, gameplay with its corner mark, and full-screen closing card. The WebUI, Server tests and both native builds passed. The preview app and four original raster textures were packaged separately.

The corrected 42.17-second preview used the same three source plays and retained the complete elimination sequence in the final play. Frame checks showed the repeated RETERN banner holding at one elimination. The final play had a multikill card and its counter advanced from one to two. The Server suite passed 49 tests, including duplicate-banner handling in a saved scan and overlay counts after trims and transitions.

## Contextual cashout edit and title (2026-12-05)

An isolated copy of the sample library rebuilt the `Stopped a steal` recording from its saved analysis with the default two-event threshold. Color frames corroborated the weak named elimination before the cashout. Both the individual and daily builds kept source time 19.38–40.67 and titled the play “JONWATSO gets an elimination before the cashout.” The daily render was 23.27 seconds at 1920×1080 with one audio track. Rendered frames showed the approach, gunfight, payout, and qualification screen. The WebUI and both native builds passed, along with all 51 tests.

Rebuilding the same sample with the contested-cashout tracker detected the cyan projected payout at source time 5.00 seconds, the earlier steal announcement at 7.48 seconds, and the contest interval at 23.50–29.75 seconds. The known payout began at 33.85 seconds. The individual and daily exports both used source time 0.00–40.67 and the title “JONWATSO defends the cashout against a late steal.” The 42.63-second daily export retained the early firefight, announcer subtitle, later contest, payout, and qualification. Its title card occupied separate opening frames. The WebUI and native builds passed, along with all 53 tests.

### Cross-recording cashout audit

Ran the current cashout review on retained cues from two local recordings and three additional recordings on the server. Compared the results with original scoreboard and gameplay frames, and ran fresh local scans of three short windows where the saved server report lacked a cash gain. The server was used for read-only access.

| Source window | Manually reviewed HUD evidence | Current review |
| --- | --- | --- |
| Local defense, 0:23–0:34 | Cyan projection changes to orange, returns to yellow, and pays out | Defense detected again |
| Server match A, 0:24, 3:18, and 5:59 | Three ordinary cyan payouts of $8,000, $12,000, and $18,000. The first two include an active opponent cashout and scoreboard reordering | All three qualified for color review. Zero defense tags |
| Server match A, 10:19–11:16 | Projection switches from cyan to pink and then back to cyan at 10:38. The team subsequently banks $25,000 | The saved successful-steal cue at 10:38 retained “Cashout changes hands” in the planner. The payout lacked a verified balance increase in both automated scans |
| Server match B, 14:44–14:55 | Cyan has $0 when its short projected bar briefly flashes orange/red around 14:45.5. It returns to yellow and the team banks $10,000 around 14:50 | The fresh scan confirms the $10,000 gain. No defense tag. The short bar begins at the badge without the cyan balance bar required by the experimental rule |
| Server match C, 4:42–4:56 | The contested pink projection moves to cyan, which subsequently banks $10,000 | The payout lacked a verified balance increase in both automated scans |
| Local short clip, 0:00–0:04 | The payout appears at the opening cut with limited visible lead-in | Insufficient context for defense review |

The thresholds were kept at their existing values. This spot check found zero false defense claims among the three eligible ordinary payouts. It also exposed coverage gaps for payouts from a $0 balance and very brief contest flashes. The sample is too small for a precision or recall estimate.

## Publishing recovery and WebUI polish (2026-12-05)

The installed 1.0.4 library contained one successful post and two completed daily reels that Discord rejected for attachment size. The scheduled attempt sent 88,342,891 bytes and the manual attempt sent 88,777,268 bytes. The saved limit was 100 MB. Discord’s webhook metadata check confirmed the saved destination. No live post was sent during this check.

The native recovery test exercised both a new size rejection and a saved 1.0.4 failure against a simulated webhook. The legacy test modeled an 88 MB attachment sent with a 100 MB limit. The retry used a 50 MB budget and uploaded a smaller copy from the existing reel in one attempt. The overnight test still built and posted automatically to its simulated destination. An isolated browser fixture displayed the original error and attempted size, then moved the latest session to “Smaller upload queued” when the retry button was clicked. Publishing and Library fit a 390-pixel viewport, and Escape closed the Library filter with focus returned to its control.

The WebUI build and all 53 Server scheme tests passed. The ad hoc signature verified after extraction, and the packaged arm64 server served the bundled WebUI and the Publishing API with an empty test library.

## Signed 1.0.5 server upgrade (2026-12-05)

Xcode signed the `com.maxhewett.highlighter` app and its embedded server with the Max Hewett Apple Development identity. Both signatures verified. On the server, 1.0.5 started and migrated a copy of the seven-recording library to schema 13. The live trial served the new WebUI and Publishing API. A NAS range request then stalled while macOS prompted for Network Volumes access for the new bundle identity. Restoring 1.0.4 with its original SQLite snapshot preserved the three Discord delivery records and restored NAS playback. The signed upgrade is staged for the permission check.

## Highlight management and Reels workflow (2026-12-05)

The Server suite verified deleting and reprocessing a version, rejecting a skip during an active render, cancelling a queued build when skipping, and resuming after reopening SQLite. The deleted video route returned HTTP 404. The original still returned its requested byte range and both export files stayed on disk. An isolated browser run exercised **Delete and skip** and **Unskip** through the refreshed Settings.

On the copied library, the new browser builder used one recording in the Auckland window from 27 November at 21:00 through 28 November at 02:00. The Activity pie showed 85% while the reel rendered and returned to idle after completion. The resulting 1080p reel stayed selected, and copying its settings restored both dates and times. The version appeared in Settings and under the corner H in rendered frames from both an individual highlight and the overnight reel. The Reels and Settings layouts fit a 390-pixel viewport. All 54 Server scheme tests and the WebUI, MediaAnalyzer, and menu bar builds passed.

## Point Break and streak editing (2026-12-07)

The NAS Point Break recording's saved scan contained 17 elimination cues. Its selection required two enabled events within eight seconds and excluded assists. The previous export retained the two eliminations near source 3:36 and 3:42. Reusing the scan in an isolated library retained that play and the three visible eliminations near 6:11, 6:20 and 6:28. The Point Break role probe accepted the recorded `ATTACKERS` HUD and returned no match on two supplied Cashout samples. The `DEFENDERS` label is covered by a synthetic text test. A defender recording is still needed to validate that HUD placement.

The new individual MP4 measured 49.93 seconds at 1920×1080 with gameplay audio. Rendered frames confirmed the Point Break opener, two labeled 2× stretches, normal-speed elimination counters, and the streak badge from the third kill. The daily crossfade export retained both plays and the saved pacing at 49.54 seconds with gameplay audio. A synthetic export exercises fractional frame boundaries with an adjacent clip. A short rescan of the ambiguous HUD around source 12:02 kept a single elimination cue. Overall elimination recall and Point Break objectives still need annotated recordings.

## Same-life streaks and playback markers (2026-12-07)

Synthetic planner cases carried ordinals across gaps of 38 to 48 seconds and reset the counter after an observed death, a HUD life change, or a switch to spectator. The v5 detector confirmed two distinct victims in the Point Break sequence around source 10:24–10:28 and kept the repeated banner near 12:02 as one elimination. The spectator control retained its three elimination cues, and the short first-person control retained its two. These spot checks do not establish match-wide recall.

An isolated server used a real local MP4 with explicitly synthetic event timings. The Library showed the mode, date and two detected kills, with the filename as secondary text. In the browser, the Library showed markers by default. Choosing the assist at 10.6 seconds from a two-event group moved playback to 8.6 seconds. Highlights opened with markers hidden. After enabling them, the elimination at 16 seconds jumped to 14 seconds. The API preferred the saved full scan over a newer partial scan. The HTTP playback smoke test, Server tests, WebUI build, menu bar app build and standalone MediaAnalyzer build passed.

## Passkey accounts and scrubber symbols

The Server suite generates a software P-256 test credential and exercises the production registration and sign-in routes. It checks the invitation becomes unusable after enrollment, the sign-in challenge cannot be replayed, the HTTPS host and origin are enforced, playback accounts cannot mutate the library, and removing an account revokes its session. The existing access-code-free LAN settings test remains in the suite. A physical device still needs to trust the chosen certificate and enroll its own passkey.

## Editorial selection and framed exports (2026-12-09)

Replanned the saved 15-minute Cashout analysis from the server with default settings. Its six previous cuts included an ordinary payout, an anonymous steal announcement and a second payout around two combat events. The individual and daily planners each selected one play with the elimination at 260.28 seconds and the assist at 266.68 seconds. Both titled it “Elimination + 1 assist.” This check used the saved HUD evidence and did not re-scan the server recording.

An isolated server freshly imported the local spectator multikill and late-steal Cashout samples. Detector v6 produced “3 eliminations in 8s” and “JONWATSO defends the cashout against a late steal.” The samples generated two 1080p highlights and a two-play 59.07-second daily reel with gameplay audio. The inspected frames preserved the game HUD, with titles and event counters in the footer. The original and exported video byte-range smoke checks passed. The standalone analyzer also retained the two distinct first-person eliminations at 624.41 and 627.61 seconds in the previously reviewed Point Break range.

The installed server's configured finals.id key passed the account connection check. Native tests used explicitly synthetic replies to check visible brackets, exact signed settled RS changes, rejection of ambiguous identities and private scores, and routed-private-network access to the opt-in settings. A labeled synthetic rank fixture rendered the starting score, a negative RS change, opponent score and Finals.ID credit outside the game image. Automatic enrichment on a live ranked recording still needs verification. Health and assist parsing tests used synthetic OCR readings, so further recordings are needed to measure coverage.

## Animated frame and play callouts (2026-12-09)

Re-edited the same two saved analyses on a local preview server. The 16.83-second spectator clip retained its three original elimination cues and rendered “STELLARBID takes down three.” The 58.83-second daily reel included that play and “JONWATSO defends the cashout against a late steal.” Both exports kept gameplay audio. Still frames confirmed that the textured panels, the entry light sweep and the lower captions stayed outside the source HUD.

The 68 native tests and local playback smoke checks passed. Synthetic cases verified that an unnamed group has no player attribution and that trimming an elimination removes its unsupported story title. The synthetic transition exports kept source pixels visible at the four inside corners of the gameplay frame. The WebUI, analyzer and menu bar app builds passed.

## Discord captions and signed updates (2026-12-09)

The 68 native tests passed. The simulated webhook verified one date caption and one MP4 attachment for individual highlights, daily reels and a scheduled overnight reel, with no separate embed fields. The WebUI, MediaAnalyzer and the Highlighter app built successfully.

An Xcode archive rebuilt the WebUI from its locked dependencies with `WebUI/dist` absent. The development-signed app passed signature checks and contained the server, WebUI and Sparkle 2.10.1. Sparkle generated a local appcast using a test key. The archive signature verified against the bundled public key, and verification rejected altered ZIP bytes.

The build Mac’s bundled ShipHook publisher selected its existing Sparkle signer. It generated a valid appcast signature for a temporary archive of ShipHook, verified with the production public key shared by Highlighter and ShipHook. A dry-run push authenticated the Highlighter checkout against GitHub.

The first live update requires a Developer ID Application certificate and notarization on the build Mac, a configured ShipHook project, and GitHub Pages serving the appcast. A live Discord message and a live Sparkle installation were outside this check.

## Connected instances and diagnostics (2026-12-14)

- The two-instance native test starts a child HTTP listener, exercises its scoped share key, and builds a parent reel from synthetic footage and confirmed match fixtures. It covers waiting for child analysis, a verified download reused after key rotation, a framed alternate angle, and one simulated Discord upload shared by the scheduler and run-now action.
- Tests cover routed instance settings, scoped share access through the authenticated HTTPS proxy, persistence and credential redaction in diagnostics, and ambiguous recording-clock evidence. The video compositor test checks that a previously framed child export fills the next reel’s gameplay area through each transition.
- The bundled server imported a playback fixture and passed the smoke checks for metadata, thumbnails and byte ranges. The local instance settings and logs routes responded. The WebUI, Mac app and standalone MediaAnalyzer builds passed.
- Real squad footage and live finals.id accounts are still needed to measure alignment coverage. Alternate angles use corroborated event timing and are presented as replays.

## Remaining scope and limits

- The iOS platform must be installed to compile and run the legacy native iOS client. The supported phone path is the Safari WebUI over opt-in LAN access. Access-code mode uses HTTPS and offers the owner's access with one code. Individual accounts and per-user authorization are future work.
- Calibrated detection, template matching, annotation/evaluation UI, second-pass event confirmation, persisted highlights and the editor remain later milestones. OCR confidence is not detection accuracy.
- Browser playback depends on the source container/codec. MKV compatibility fallback indexes and thumbnails media; it does not produce playback proxies. AVKit can support more codecs than browsers.
- Multiple HTTP byte ranges are ignored and return the full representation; the server does not implement multipart range responses. Strong ETag If-Range is supported; other validators fall back to a full response.
- Root filesystem notifications supplement recursive periodic scans. SMB mounts must be established by host configuration. Stability is based on observed unchanged size/mtime, with validation again before/after processing.
- Copy/move ingestion, automatic retry policy, pause/schedules/resource quotas, retention deletion, background music, and user accounts remain future work. No source deletion endpoint exists.
- launchd configuration and backup/restore are documented but not installed or tested through a reboot. No claim of unattended boot validation is made.

## Resource-conscious development

Run only one build/test command at a time using `python3 Scripts/xcode.py`. The wrapper locks concurrent wrapper invocations, uses one shared DerivedData directory and limits Xcode to two jobs. Project schemes disable parallel independent target builds. Stop media work before compiling. Initial concurrent builds caused excessive memory pressure; an earlier build also failed when the startup volume ran out of disk space. The subsequent sequential builds and tests reported above completed successfully.

Runtime JSON reports in ignored var/ contain local measurements and library state. Source transfer archives intentionally omit those reports, media, configuration, node_modules and build caches.

## Automatic reels and voice context — 2026-12-31

The Server scheme passed 97 Core tests and 42 Server tests. The paired scheduler test exercised automatic selection, rendering and delivery to a test transport. The reaction fixture kept a fight, shout and laugh together and split them at a death. The daily planner joined a saved version 9 fight and reaction, preserved the voice marker and respected the voice opt-out. A replay of the Dec 30 selected clip metadata retained the three perspective changes in the SYS$HORIZON fight. The child’s remaining reaction-only exports lack source timestamps, so the replay could not establish that they were continuous. These checks did not include a new render of the real recordings or a live Discord post.

## Camera alignment — 2026-12-31

The Server scheme passed 96 Core tests and 42 Server tests. The regression uses the Dec 30 SYS$HORIZON timing with fixture identities. It covers a missing local match, inconsistent countdowns, conflicting rounds and an alternate recording without a qualifying highlight. An offline replay of the seven selected shots from the real reel produced one continuous edit of the fight with three camera changes. The planned footage fell from 140.90 to 112.03 seconds before the opener and transitions. This check used saved timestamps and the paired session manifest. The revised video still needs a playback review.

## Contributor balance and original recording angles

The Server suite uses synthetic cues to verify that a child’s stronger plays survive a tight reel budget alongside local clips. It also checks that a contributor with a long streak and two shorter plays can contribute both shorter plays within their share. A paired server test renders a daily reel with a child’s exported highlight and an alternate angle from a different child recording that produced no export. Both angles use evidence from the same match. The test exercises the actual HTTP video route and rejects a stale recording fingerprint. Confirmation against live gameplay still depends on usable match timing and recognized opponent names from each camera.

## Games library and round timing

Paired server tests return two players and two recordings under one fixture match without exposing source paths or pairing keys. They also render an alternate angle from an unexported child recording whose match history exists only on the parent. The reel planner joins two separately qualifying plays that share a round and corroborating clock readings, and keeps another fight with a different clock reading separate. A session range test covers a recording that started before the requested window. A browser fixture verified the Games view, map search, player rank display, and links carrying a different source seek time for each camera.
