# API v1

API data is JSON with ISO-8601 dates, string UUIDs and camelCase keys matching Sources/SharedModels/Models.swift. Errors use Vapor's `{error:true,reason:string}` format and appropriate HTTP status where possible. The primary listener accepts loopback clients. The private network listener validates the request Host and Origin against its active address. Trusted-network full-access sessions and authenticated HTTPS sessions use the same management settings as loopback. Operators may select limited settings for the trusted-network listener. ServerStatus includes `canManageSettings`. Media requests use recording or export IDs. Folder registration accepts explicit watch roots.

With access-code mode on, the phone listener serves a sign-in form at `GET /` for guests. `POST /phone/sign-in` takes an HTML form with a `password` field and issues a Secure, HttpOnly, SameSite=Strict `__Host-highlighter` cookie. `POST /phone/sign-out` invalidates that session. Both redirect to `/` on success. Loopback status includes `phoneURL` with the appropriate scheme when the phone listener is available.

A configured passkey hostname adds the same-origin `/phone/passkeys/{sign-in,enroll}/{options,finish}` JSON routes on HTTPS. Each options response contains a ceremony ID and WebAuthn options. Each finish consumes that ceremony and sets the session cookie on success. Account listing, creation, invitation issuance, role changes, and deletion are loopback-only. `PATCH /api/v1/access/accounts/{id}` accepts `{"role":"viewer"}` or `{"role":"administrator"}` and returns 204. Existing sessions use the saved role on their next request. Invitations use a URL fragment and are returned only on issuance. `NetworkAccessStatus.passkeyURL` is present when the corresponding hostname listener is active.

| Method | Route | Result |
| --- | --- | --- |
| GET | /api/v1/status | ServerStatus |
| GET | /api/v1/library | LibrarySnapshot (recordings, jobs, folders, scanErrors) |
| GET | /api/v1/recordings | Recording[] |
| GET | /api/v1/recordings/:uuid | Recording |
| GET | /api/v1/recordings/:uuid/stream | Original bytes; inclusive single byte ranges, clamped suffix/end, 416 beyond EOF |
| GET | /api/v1/recordings/:uuid/thumbnail | JPEG or 404 before generation |
| PUT | /api/v1/recordings/:uuid/title | Set the recording's library display title |
| POST | /api/v1/recordings/:uuid/favorite?value=true | Updated Recording |
| POST | /api/v1/recordings/:uuid/reels | Queued, matching active, or cached empty highlight job |
| PUT | /api/v1/recordings/:uuid/highlight-processing | Set `{"skipped":true}` or `{"skipped":false}` and return the recording |
| GET | /api/v1/recordings/:uuid/match | File timing evidence, optional linked match and lookup availability |
| PUT | /api/v1/recordings/:uuid/match | Validate and save one confirmed match snapshot |
| DELETE | /api/v1/recordings/:uuid/match | Unlink the snapshot and return the match review state |
| POST | /api/v1/recordings/:uuid/match/lookup | Provider matches ranked by possible capture overlap |
| POST | /api/v1/recordings/:uuid/match/timeline | Align visible finals.id intervals with the recording clock and saved HUD cues |
| POST | /api/v1/recordings/:uuid/match/playscope/lookup | Suggest overlapping PlayScope rounds with full access |
| PUT | /api/v1/recordings/:uuid/match/playscope | Confirm a PlayScope round with full access |
| DELETE | /api/v1/recordings/:uuid/match/playscope | Unlink the PlayScope round with full access |
| POST | /api/v1/recordings/:uuid/match/playscope/finals-id | Link or refresh the round’s exact visible finals.id match with full access |
| PUT | /api/v1/recordings/:uuid/ranked-players | Save a ranked snapshot for one HUD name |
| POST | /api/v1/recordings/:uuid/ranked-players/lookup | Look up the current ranked score by full Embark ID |
| DELETE | /api/v1/recordings/:uuid/ranked-players?name=HudName | Remove that recording's snapshot for the named HUD player |
| GET | /api/v1/reels/:jobUUID | Completed ReelReport, including cues, source ranges, and optional MP4 metadata |
| DELETE | /api/v1/reels/:jobUUID | Delete a completed result from Highlighter. Optional `?after=skip` skips the recording. `?after=reprocess` queues a replacement from its saved scan. Returns HTTP 204. |
| GET | /api/v1/reels/:jobUUID/video | Completed MP4, including byte ranges. Use `?download=true` for an attachment. |
| GET | /api/v1/reels/:jobUUID/poster | JPEG selected near a cue in the finished reel, or 404 when unavailable |
| GET | /api/v1/calibration/profiles | Sample profile and saved drafts |
| POST | /api/v1/calibration/profiles | Validate and save an uncalibrated HUD draft by ID |
| POST | /api/v1/calibration/profiles/validate | Validate and return a draft without saving |
| POST | /api/v1/calibration/recordings/:uuid/inspect | Original frame and optional HUD crop and OCR |
| POST | /api/v1/montages | Queued or matching active montage job |
| GET | /api/v1/montages/:jobUUID | Completed MontageReport with its request, source clip ranges and MP4 metadata |
| POST | /api/v1/montages/:jobUUID/rebuild | Queue a private edit for the saved period. An approved commentary edit retains its saved cuts and requires full access. |
| POST | /api/v1/montages/:jobUUID/comments | With full access, queue a copy with an approved `{clipIndex, comment}` overlay. The clip index starts at zero and `comment.time` is in seconds in the original recording. |
| GET | /api/v1/montages/:jobUUID/video | Completed MP4 with byte ranges and optional `?download=true` |
| GET | /api/v1/montages/:jobUUID/poster | Authorized JPEG cover for a completed montage when available |
| GET | /api/v1/publishing/discord | Schedules, status by cadence, pending builds, recent deliveries and the latest confirmed post. Optional `?reelID=` scopes deliveries to that reel and its current destination. |
| POST | /api/v1/publishing/discord/settings | Save schedule and optionally replace or clear the webhook |
| POST | /api/v1/publishing/discord/check | Verify a draft or saved Discord webhook without sending a post |
| POST | /api/v1/publishing/discord/run | Build and queue the latest completed session using saved settings, or return its existing delivery |
| POST | /api/v1/publishing/discord/run/:cadence | Build and post the latest completed `daily`, `weekly`, `monthly`, or `rankedSeason` period, or return its existing delivery |
| POST | /api/v1/publishing/discord/reels/:jobUUID | Queue a finished individual or daily reel for the configured Discord destination |
| POST | /api/v1/publishing/discord/deliveries/:deliveryID/retry | Retry a failed scheduled build or a failed upload |
| POST | /api/v1/publishing/discord/deliveries/:deliveryID/reactions | With full access, refresh a confirmed post through its saved webhook. The returned delivery can include aggregate `feedback`. |
| GET | /api/v1/publishing/discord/swiftbot | With full access, read the paired channel and reply inbox. Pass `?reelID=` to review messages for the reel's period and receive optional play suggestions. |
| POST, DELETE | /api/v1/publishing/discord/swiftbot/pair | With full access, rotate or revoke the channel-bound SwiftBot key. The POST response shows the new key once. |
| GET, PUT | /api/v1/swiftbot/replies | SwiftBot bearer-key route over loopback or HTTPS. GET takes `guildID` and `channelID` and returns bounded `postIDs`, plus `membersWanted: true` when voice recognition needs a current member list. PUT saves a scan for that same channel. |
| PUT | /api/v1/swiftbot/members | Same key and address rules. Send `guildID`, `channelID` and up to 1,000 `members` with `id`, `displayName` and optional `username`. Refused while nobody uses voice recognition. |
| GET | /api/v1/jobs | PersistentJob[] |
| GET | /api/v1/jobs/:uuid/preview | Latest JPEG for a running highlight scan, or 404 when unavailable |
| POST | /api/v1/jobs/:uuid/retry | Status; only failed/cancelled jobs |
| POST | /api/v1/jobs/:uuid/cancel | Status; queued or running jobs |
| GET | /api/v1/folders | WatchedFolder[] |
| GET | /api/v1/folders/monitor | Per-folder scan status and stability/reconciliation settings |
| POST | /api/v1/folders | Register a readable local or mounted directory with `path`, `game`, `player`, and optional `includeSubfolders` (defaults to true) |
| POST | /api/v1/folders/:folderID/pause | Save `{"paused":true}` or `{"paused":false}` and return the folder monitor |
| POST | /api/v1/folders/:folderID/subfolders | Save `{"includeSubfolders":false}` or `{"includeSubfolders":true}` and return the folder monitor |
| GET | /api/v1/settings/network | Saved listener settings, active URLs, HTTPS availability and the last bind error |
| GET, PUT | /api/v1/settings/instances | Read instance status or set its role to standalone, parent or child with full access |
| POST | /api/v1/settings/instances/key | Generate and return a replacement child share key with full access |
| POST | /api/v1/settings/instances/children | Save or replace a child connection with full access |
| DELETE | /api/v1/settings/instances/children/:uuid | Remove a saved child connection with full access |
| POST | /api/v1/settings/instances/children/:uuid/check | Verify the saved child address and key with full access |
| GET, POST | /api/v1/instance-share/library/people | Child share key only. GET says whether the child recognizes voices and which member list it has. POST replaces that list. |
| GET | /api/v1/instance-share/session | Child share key only. Accepts UTC epoch-second `start` and `end` plus `dateBasis`. |
| GET | /api/v1/instance-share/reels/:uuid | Registered, completed individual highlight bytes with a child share key |
| GET | /api/v1/logs | Up to 150 recent diagnostic events with full access. Optional `area` and `reference` filters. |
| PUT | /api/v1/settings/network | Apply `enabled`, `port`, optional `address`, `requireAuthentication`, and optional `trustedAdministration`. With no address, trusted-network mode detects private IPv4 interfaces. |
| GET | /api/v1/settings/folder-processing | Current stability, scan interval and automatic highlights |
| PUT | /api/v1/settings/folder-processing | Save `stabilitySeconds`, `scanIntervalSeconds` (both 1–3,600), and `automaticHighlights` |
| GET | /api/v1/settings/finals-roster | Saved handles, public links and extracted full Embark IDs, with owner access |
| PUT | /api/v1/settings/finals-roster | Save `players` and optional `clubURL` for lookups and reel filters, with owner access |
| GET | /api/v1/coach | Engine availability, full-scan recording IDs, saved coaching reviews, match notes and rendered videos. Full access. |
| POST | /api/v1/coach/reviews | Queue up to 20 analyzed recordings with `recordingIDs`, optional `regenerate` and `renderVideo`. Full access. |
| POST | /api/v1/coach/recording-estimate | Quote direct Codex review of a full saved HUD scan for `recordingID`, optional `model` and `renderVideo`, including applicable notes. No images or audio. |
| PUT | /api/v1/coach/notes/:uuid | Save or clear recording-specific coaching notes with `text`. |
| POST | /api/v1/coach/videos | Queue a narrated video for `reviewID` with `confirm: true` and optional `regenerate`. |
| GET | /api/v1/coach/videos/:uuid/video | Stream a completed narrated coaching MP4. Full access. |
| POST | /api/v1/coach/videos/:uuid/post | Queue Discord delivery for a completed local video with `confirm: true`. |
| POST | /api/v1/coach/samples | Queue a 2–20 second clip review with `recordingID`, `range` and exactly three `frameTimes` inside the range. Renders an Apple preview. Full access. |
| POST | /api/v1/coach/estimate | Prepare an offline token estimate for completed local `reviewIDs` and optional Codex `model`. `visual:true` requires one completed clip review and discloses the three saved stills. |
| GET | /api/v1/coach/previews/:uuid/video | Stream a completed model comparison preview. Full access. |
| POST | /api/v1/coach/estimate/:uuid/approve | Queue the immutable external review after `{"confirm":true}`. Requires installed CLI. |
| DELETE | /api/v1/coach/estimate/:uuid | Decline an unapproved estimate. |
| GET | /api/v1/settings/finals-id | Personal key source and player lookup availability through the configured personal, player or Team keys. All keys are write-only. |
| PUT | /api/v1/settings/finals-id | Save a finals.id `ftk_` key with owner access |
| DELETE | /api/v1/settings/finals-id | Remove the saved finals.id key with owner access |
| GET, PUT, DELETE | /api/v1/settings/finals-id/team-key | Read Team key status, save an approved Team or Organization `ftk_` key, or remove the saved Team key. Requires full access. |
| GET, PUT, DELETE | /api/v1/settings/finals-id/player-keys | List recognized players and key status, verify and save a personal key for a full Embark ID, or remove its saved key. Requires full access. |
| GET, PUT | /api/v1/settings/playscope | Read, save or clear the PlayScope dashboard origin with full access |
| POST | /api/v1/settings/playscope/check | Check the saved dashboard and its finals.id connection with full access |
| POST | /api/v1/settings/finals-id/check | Verify the saved key using the account endpoint and return the Embark ID if available, with owner access |
| GET, PUT | /api/v1/settings/finals-id/automatic-context | Read or save `{"automatic":true}` with owner access. Defaults to false. |
| GET | /api/v1/settings/arenyze | Key source and setup or lookup availability. The key is never returned. |
| PUT | /api/v1/settings/arenyze | Save `{"apiKey":"…"}` with owner access |
| DELETE | /api/v1/settings/arenyze | Remove the saved key with owner access |
| GET | /api/v1/settings/clip-exports | Current clip destination and optional `presentation`. Only owner sessions receive a custom path. |
| PUT | /api/v1/settings/clip-exports | Save `destination` as `subfolder`, `alongside`, or `custom`. The custom option requires an absolute `customPath` to an existing writable directory. Optional `presentation` is `framed` (default for new builds) or `fullFrame`. Omit it to keep the saved layout. |
| GET | /api/v1/clip-reviews | Latest exported plays and saved reviews, with source and edited playback ranges. Full access. |
| PUT | /api/v1/clip-reviews/:id/:index | Save or replace a play rating using `rating` (1–5) and optional `comment` (up to 4,000 UTF-8 bytes). The ID identifies an exported reel and the index is zero-based. Full access. |
| GET | /api/v1/voices | Voice setting, availability, profiles and checked recordings. Never includes voiceprints. All voice routes need full access. |
| PUT | /api/v1/settings/voices | Turn voice recognition on or off with `enabled`. Off cancels waiting and running voice checks. |
| POST | /api/v1/voices/scan | Queue up to 50 of the newest unchecked recordings, or one `recordingID` with optional `expectedVoices` (1–12) |
| PATCH | /api/v1/voices | Say who one or more voices are. Send `voiceIDs` and exactly one of `name` (up to 40 characters), `discordUserID` from the people list, `sameAs` with the ID of a named voice, `gameAnnouncer: true`, or `unknown: true` to clear the answer. Voices with the same name or Discord member are one person. |
| GET | /api/v1/voices/recordings/:uuid | When each voice talks in one recording, in seconds of the original. Empty if it has not been checked. |
| GET | /api/v1/voices/people | Discord members for tagging voices. `source` is `swiftBot`, `parent`, or missing when nothing supplies them. |
| POST | /api/v1/voices/undo | Take back the last answer. `canUndo` in the voice list says whether there is one. |
| GET | /api/v1/voices/:uuid/samples/:index | A WAV of up to six seconds, cut from the recording on request |
| DELETE | /api/v1/voices/:uuid | Delete one voice and its voiceprint |
| DELETE | /api/v1/voices | Delete every voice and forget which recordings were checked |
| GET | /api/v1/settings/highlights | Current highlight selection rules |
| PUT | /api/v1/settings/highlights | Save `minimumEvents` (1–8), `windowSeconds` (1–30), enabled `events`, optional `includeRoutineCashouts` (default false), `voiceReactions` and `dialogueLeadIn` (both default true). An empty event list requires voice reactions. |
| POST | /api/v1/scan | Status after reconciliation |
| GET | /api/v1/capabilities | VideoToolbox availability report |
| WS | /api/v1/changes | `{type:"library.updated",timestamp:ISO8601}` invalidations |

Clients refetch snapshots on WebSocket invalidations, with polling as fallback. Updates are change-driven. The macOS menu bar app polls the status endpoint. Multiple ranges and unknown units fall back to the full representation. Strong ETag If-Range is supported. Invalidations omit source bytes. Reel jobs can include `reelProgress` with a `phase` of `scanning`, `planning`, `rendering` or `saving`. The optional `fraction` measures the current scan or render phase. A scan update can include the source `range`, time-stamped `markers` and the source `previewTime` of the latest JPEG. When `renderReady` is true, retry can use a retained MP4 to save the result without reanalysis or encoding. A new reel request scans the entire recording by default. To scan a range, send `{"range":{"start":10,"end":45}}` with source-relative times in seconds. A matching queued or running request returns the same job UUID. A completed report can contain HUD cues without an MP4 when none meet the reel criteria. A failed, pending or empty result has no downloadable video. New export artifacts can include `savedPath` for display. All media requests continue to use recording or job UUIDs. Writing a custom clip destination requires owner access.

`WebUI/src/api.ts` mirrors the Swift transport models. Keep both definitions synchronized when evolving a field. Prefer additive fields and use a new API version for breaking changes.

To re-edit a saved analysis, send `{"analysisSourceID":"<completed reel job UUID>"}` to the recording's reel route. The report has to belong to the same recording and fingerprint. This request uses the saved scan range, and the job returns `analysisSourceID` for provenance. Reel segments can include an `endReason` such as `deathCard` or `quietAudio`. A recording can include `linkedGameMode` and `detectedGameMode`. The linked match takes priority in the UI and download filename. A title update takes `{"title":"New title"}` and saves the library display title.

The default selection requires two enabled events within eight seconds and includes `elimination`, `assist`, `teamWipe`, `cashoutComplete`, `cashoutSteal` and `stealStopped`. A settings update can also enable `revive`. Jobs snapshot those settings in `highlightSelection`. A matching empty result is reused until the selection changes, the scan is refreshed with `{"rescan":true}`, or the result is removed. Removed jobs have `reelRemovedAt` and their report, poster, and video routes return HTTP 404. Their saved cues remain eligible for re-editing.

Skipped recordings carry `highlightProcessingSkipped: true`. Skipping cancels a queued highlight build and returns HTTP 409 if a highlight build is already running. New builds and job retries are rejected until processing resumes. Unskipping makes the recording eligible again. Delete-and-reprocess uses the deleted version’s scan range and the current selection settings. It returns HTTP 409 if a highlight build for the recording is already queued or running. The original and any exported MP4 stay on disk.

Match review is available for ready THE FINALS recordings. Manual snapshots have `source: "manual"`, a full `embarkID`, and a `stats` object with optional nonnegative numbers. Optional fields include `map`, `mode`, `placement`, a finals.id HTTPS `url`, and paired `startedAt` and `endedAt` ISO-8601 dates. Both lookups accept `{"embarkID":"Name#1234"}` with owner access and a configured provider key. The server uses finals.id when configured, or Arenyze when only Arenyze is configured. finals.id matches include `source: "finalsID"` and the opaque `providerMatchID`. The server excludes redacted matches and suppresses hidden ranked scores. Match lookup returns rows with `match` and optional `timing`. Ranked lookup returns `embarkID` with optional current `score`, `league`, and `clubTag` and leaves the recording unchanged until a snapshot is saved. Positive `overlapSeconds` depends on the stated `assumedCaptureEdge`. To attach a candidate, send its `match` snapshot in a PUT to the recording. A lookup alone leaves the library unchanged.

The finals.id match lookup also accepts `{}` to use the key’s account. It searches up to 75 matches from lifetime history, stopping after it reaches the recording’s date, and returns up to 20 ranked candidates. The rank lookup still requires a full Embark ID.

Player key settings return `canSaveKey` and `players` entries containing `embarkID`, `configured` and `savedPlayer`. Recognized players come from saved players and full Embark IDs assigned to recordings. PUT accepts `{"embarkID":"Player#1234","apiKey":"ftk_…"}` and verifies the personal account's full Embark ID before saving. DELETE accepts `{"embarkID":"Player#1234"}`. Previously saved player keys remain available for removal if the player is removed from the recognized list. Key values are never returned. A verified player key takes priority for that ID's match and rank lookups.

The match timeline accepts that same player selection and returns matched recording-relative ranges with any visible finals.id rounds. It requires corroborating HUD events from a saved scan.

Set the instance role with `{"role":"parent"}`. The parent saves child connections as `{"name":"Gaming Mac","address":"https://highlighter.example.com","key":"…"}`. The returned status lists IDs, names and addresses. A child uses the generated key as a Bearer credential on the two instance share routes. Its session provides `pending` and registered highlights with edit-relative plays, dates, byte counts and fingerprints. Manual montage requests can set `includeChildren: false` to use local recordings. Montage clips can include a child reference, player card and alternate angle flag.

PlayScope settings take `{"dashboardURL":"http://playscope.local:3060"}` for a root dashboard address or `{"dashboardURL":null}` to disable lookups. Check returns `finalsConnected`, optional `embarkID`, `syncing` and `syncFailed`. The recording lookup returns up to eight rows with `round` and `timing`. Pass `{"id":"<round id>"}` to confirm a returned round or to fetch its exact finals.id match after confirmation. The round and match are saved separately, so unlinking the PlayScope round preserves confirmed match stats. Full-access match reviews include `playScopeAvailable` and the optional `playScopeRound`.

Ranked snapshots accept `hudName`, a full `embarkID`, a nonnegative integer `score`, and optional `league`. The recording contains `rankedPlayers` when any snapshots are saved. The server sets `capturedAt` at entry. A new report can include the matching snapshot in its caption metadata. Completed reel reports can contain `identity` (headline, mode, date) and `graphicsVersion`. The job mirrors the assembled reel name as `reelTitle`.

Montage requests use `day` (YYYY-MM-DD), optional inclusive `throughDay`, `timeZone` (IANA identifier), `dateBasis` (`recorded` or `imported`), `maxSeconds` (15–180), `transition` (`cut`, `crossfade`, `slide` or `stinger`), `transitionSeconds` (0.15–1 second for a timed transition), optional `title` (up to 72 characters), and optional `cueOverlays` (set to false to suppress animated event counters). The optional `fromTime` and `throughTime` use local HH:mm on the first and last selected dates. The start is inclusive and the end is exclusive. Ranges with no eligible clips return HTTP 400. Jobs are identified by `type: "dailyMontage"` and include their settings as `montageRequest`. The `recordingID` field is omitted for these jobs because their plans can use multiple recordings.

HUD cues can include `player`, `cashGain`, and `perspective: "firstPerson"`. `cashGain` is a nearby team balance change read from the scoreboard. A reel segment or daily clip can carry a `caption` with its main cue and source-relative timestamp. Existing reports remain readable and omit the new fields.

New cue reports can include `cashGainObservedAt` in source seconds and `roundSecondsRemaining` for a corroborated round-clock reading on an objective cue. The optional `caption.play` object contains the first retained cue time, distinct elimination and team wipe counts, any corroborated team cash gain, and the round clock for the featured objective. Graphics versions 5 and later use optional segment `activity` entries with a cue `kind` and its source-relative `time` in seconds. Version 6 adds the reel opener and larger, colour-coded counters. Version 7 adds the newer motion cards and locally drawn textures. Version 8 recounts the overlay using the cues visible after trims and transitions. Version 9 adds optional `caption.story` with the title and the timed cues that support it.

Graphics version 10 can include `cashoutSequence` on a payout cue and its play caption. It has the observed projected payout start, the `contest` interval, and an optional `teamStealCall` timestamp. Values are in source seconds. A corresponding story can also require the full contest interval.

Detector v6 cues can include `assistTarget` and `lowHealth: {current, maximum}`. Graphics version 13 can include `caption.play.assists`, `caption.lowHealth`, `caption.matchRank` with the verified `embarkID`, optional `scoreAtStart` and signed `delta`, and `caption.rankedElimination` with the bracket `opponent`, `playerScore` and `opponentScore`. `finalsContext` reports `needsPlayer`, `needsKey`, `profileOnly`, `ambiguousMatch`, `matched`, or `unavailable` after an automatic lookup. The saved ranked context is distinct from an owner-confirmed match link. The settled provider match can include `rankedScoreDelta`, and current profile lookups can include `capturedAt`.

Graphics version 14 adds the textured gameplay frame and action-led play titles. The stored cue times and counts continue to supply chapters and event badges.

Reel reports with a generated JPEG include its source-relative `posterTime` in seconds. The completed job mirrors this as `reelPosterTime`. A paused folder remains in the folder list so recordings it previously imported can still reference that root.

Completed exported reel jobs carry `highlightCounts` with `eliminations`, `teamWipes`, `objectives` and `assists`. Each eligible cue ID is counted once when its onset is inside a retained segment linked to that cue. Objectives include cashout completions, steals and stopped steals. Stored exports receive counts from their existing reports at startup.

New exports can include `highlightCounts.killStreaks`, the number of qualifying lives represented at or beyond the third detected kill. A highlight segment or daily montage clip can carry `streak.eliminations` and `streak.fastForwards` in original recording time, plus `streak.killNumbers` and `streak.lifeStart` to carry ordinals across cuts. Each `fastForwards` interval occupies half its source duration in the export. An optional `pointBreakHUD` field records the result of the experimental team-role probe for the scanned range. The editor version invalidates an older empty result when re-editing, while the stored HUD cues can still be reused.

`GET /api/v1/recordings/:uuid/events` returns `{range, markers}` for the latest completed full analysis or, when only a partial analysis is available, the latest scanned range. It returns 404 when there is no saved analysis. `detectedEliminations` on a recording is populated from its full scan and counts observed first-person kills. The filename and stored library name remain available independently.

Calibration inspection accepts `time` in source seconds and an optional `region` with `id`, `x`, `y`, `width` and `height` in normalized top-left coordinates. Crop requests optionally accept `languages` (defaults to `["en-US"]`) and `luminance` (defaults to false). The response includes the decoded frame's `time`, a `frame` and optional `crop` each with `width`, `height` and base64 `jpeg`, and OCR `lines` with text, confidence and crop-relative top-left bounds. Inspection is limited to ready recordings under configured watch roots and responds with HTTP 429 when another calibration request is active. Drafts use the shared HUD profile JSON schema and must have `calibrated: false` and empty `rules`.

Daily montage requests can also send `players`, a list of handles or public finals.id player URLs. This selects clips anchored by matching named cues. The settings request takes a `schedule` object with `enabled`, `time` (HH:mm), `timeZone`, `dateBasis`, `maxSeconds`, `players`, and optional `clubURL`, `sessionStart`, `sessionEnd`, `savedPlayersOnly`, and `uploadLimitMB`. Both session times must be supplied together. The session starts the prior day, and an end earlier than the start rolls over to the posting day. Set `savedPlayersOnly: false` to include all eligible clips. The attachment limit is 20 MB by default and accepts 5 through 1,000 MB. A confirmed size rejection retries at a smaller limit when possible. Status can include the last scheduler check and a learned webhook limit. Delivery records can include `attachmentBytes`, `attachmentCompressed`, and `fallbackLimitMB`. Set `keepRoster: true` to retain the saved players and club while changing the schedule. Include `webhook` to replace the saved Discord URL or `clearWebhook: true` to disconnect and disable scheduling. The saved URL is write-only. An uncertain delivery requires checking the target channel.

`GET /api/v1/settings/player-links` returns pairing status, saved full Embark IDs, profiles shared in the paired channel, and saved links. The optional `automatic` link is verified by the connected finals.id account. `PUT` accepts `{"embarkID":"Player#1234","discordUserID":"…"}`. A request that omits `discordUserID` removes the manual link. Both routes use full management access. Montage `playerCard.discord` may include `displayName`, `username`, and a bounded base64 `avatarPNG` for the profile captured at render time.

`POST /api/v1/swiftbot/control` requires the scoped SwiftBot bearer key on loopback or HTTPS. Send `guildID`, `channelID`, and `action` (status, scan, or reel). It returns a short private `message` or a standard API error. `PUT /api/v1/publishing/discord/swiftbot/controls` accepts `{"enabled":true}` from a management session to allow scan and reel commands. Those commands check folders or queue an export for the latest completed session. The reply review response includes `controlsEnabled` when paired.


### Paired task commands

The existing `POST /api/v1/swiftbot/control` retains `action`, `guildID` and `channelID` with its channel-pairing bearer token. Optional `selection` accepts `targetID` (unset for the parent), `recordingIDs`, `day`, `throughDay`, `timeZone`, `cadence`, `jobID`, `deliveryID`, `reviewIDs`, `quoteID`, `model`, `range` (`start` and `end` seconds), `visual`, `engine` (`apple` or `codex`), `renderVideo` and `confirm`. Actions include `targets`, `recordings`, `coach`, `coachingVideo`, `sample`, `job`, `reel`, `post`, `delivery`, `estimate`, `approve`, `decline`, `status` and `scan`. Apple `coach` and text-only `estimate` accept recording IDs or an inclusive date range. Direct Codex `coach` accepts one recording and returns a usage quote; `coachingVideo` queues a local video from a completed review ID (`jobID`) with `confirm: true`. `sample` accepts one recording ID and a 2–20 second range, with three frames sampled automatically. A visual estimate requires an explicit completed sample review ID and discloses its frame count. `reel` without dates uses the configured completed schedule. `post` and `approve` require `confirm: true`. The response contains `message` and optional `targets`, `recordings`, `jobs`, `reviewSummary`, `estimate`, `deliveryID`, and `deliveryState`. The parent can relay processing commands via `POST /api/v1/instance-share/library/task` using its existing child key. Discord publishing takes place on the parent.

`recordings` and `catalog` accept zero-based `selection.page` and return up to 20 items with `nextPage` when more are available. Set `selection.catalog` to `activity`, `posts`, `reels` or `localReviews` to select the list. Jobs include display titles, player names where available, dates, and whether the saved item is eligible to share. `posts` on a child includes completed coaching reports. Narrated video and reel delivery uses the parent’s locally available exports. `shareReview` requires a completed coaching job and `confirm: true` with the same write authorization as `post`. It returns bounded saved review text as `reviewPost`, which SwiftBot can send to the paired Discord channel. No new model request is made.


For a Best of montage, include `bestOf` with optional `days` (1–3650 calendar days ending on `day`, or omit for all time), `build` (Light, Medium, Heavy) and `weapon` (exact name, case insensitive). Use recorded dates and omit cadence, end date and session hours. Existing `players` and `includeChildren` settings also apply. Filters must match the same play. Missing weapon evidence cannot satisfy a weapon filter. A rebuild uses the saved period.
