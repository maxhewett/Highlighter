# API v1

API data is JSON with ISO-8601 dates, string UUIDs and camelCase keys matching Sources/SharedModels/Models.swift. Errors use Vapor's `{error:true,reason:string}` format and appropriate HTTP status where possible. By default, only loopback clients can connect. An optional phone listener requires its configured Host. Phone writes require its exact Origin. With access-code mode on, it uses HTTPS and requires a session cookie for API, media, and WebSocket requests. With access-code mode off, private LAN clients can use most routes over HTTP. The HTTP LAN listener supports rescans, pause and recursion changes for existing watches, and switching between built-in clip destinations. Adding a new path, entering a custom destination, changing credentials, running provider lookups and managing Discord require owner access. ServerStatus includes `canManageSettings`. Media requests use recording or export IDs. Folder registration accepts explicit watch roots.

With access-code mode on, the phone listener serves a sign-in form at `GET /` for guests. `POST /phone/sign-in` takes an HTML form with a `password` field and issues a Secure, HttpOnly, SameSite=Strict `__Host-highlighter` cookie. `POST /phone/sign-out` invalidates that session. Both redirect to `/` on success. Loopback status includes `phoneURL` with the appropriate scheme when the phone listener is available.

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
| GET | /api/v1/recordings/:uuid/match | File timing evidence, optional linked match and lookup availability |
| PUT | /api/v1/recordings/:uuid/match | Validate and save one confirmed match snapshot |
| DELETE | /api/v1/recordings/:uuid/match | Unlink the snapshot and return the match review state |
| POST | /api/v1/recordings/:uuid/match/lookup | Recent provider matches ranked by possible capture overlap |
| PUT | /api/v1/recordings/:uuid/ranked-players | Save a ranked snapshot for one HUD name |
| POST | /api/v1/recordings/:uuid/ranked-players/lookup | Look up the current ranked score by full Embark ID |
| DELETE | /api/v1/recordings/:uuid/ranked-players?name=HudName | Remove that recording's snapshot for the named HUD player |
| GET | /api/v1/reels/:jobUUID | Completed ReelReport, including cues, source ranges, and optional MP4 metadata |
| DELETE | /api/v1/reels/:jobUUID | Hide a completed result and retain its scan and any exported file. Returns HTTP 204. |
| GET | /api/v1/reels/:jobUUID/video | Completed MP4, including byte ranges. Use `?download=true` for an attachment. |
| GET | /api/v1/reels/:jobUUID/poster | JPEG selected near a cue in the finished reel, or 404 when unavailable |
| GET | /api/v1/calibration/profiles | Sample profile and saved drafts |
| POST | /api/v1/calibration/profiles | Validate and save an uncalibrated HUD draft by ID |
| POST | /api/v1/calibration/profiles/validate | Validate and return a draft without saving |
| POST | /api/v1/calibration/recordings/:uuid/inspect | Original frame and optional HUD crop and OCR |
| POST | /api/v1/montages | Queued or matching active daily montage job |
| GET | /api/v1/montages/:jobUUID | Completed MontageReport with its request, source clip ranges and MP4 metadata |
| GET | /api/v1/montages/:jobUUID/video | Completed MP4 with byte ranges and optional `?download=true` |
| GET | /api/v1/publishing/discord | Schedule, latest and next session windows, pending builds, and recent deliveries |
| POST | /api/v1/publishing/discord/settings | Save schedule and optionally replace or clear the webhook |
| POST | /api/v1/publishing/discord/check | Verify a draft or saved Discord webhook without sending a post |
| POST | /api/v1/publishing/discord/run | Build and queue the latest completed session using saved settings, or return its existing delivery |
| POST | /api/v1/publishing/discord/reels/:jobUUID | Queue a finished individual or daily reel for the configured Discord destination |
| POST | /api/v1/publishing/discord/deliveries/:deliveryID/retry | Retry a failed scheduled build or a failed upload |
| GET | /api/v1/jobs | PersistentJob[] |
| GET | /api/v1/jobs/:uuid/preview | Latest JPEG for a running highlight scan, or 404 when unavailable |
| POST | /api/v1/jobs/:uuid/retry | Status; only failed/cancelled jobs |
| POST | /api/v1/jobs/:uuid/cancel | Status; queued or running jobs |
| GET | /api/v1/folders | WatchedFolder[] |
| GET | /api/v1/folders/monitor | Per-folder scan status and stability/reconciliation settings |
| POST | /api/v1/folders | Register a readable local or mounted directory with `path`, `game`, `player`, and optional `includeSubfolders` (defaults to true) |
| POST | /api/v1/folders/:folderID/pause | Save `{"paused":true}` or `{"paused":false}` and return the folder monitor |
| POST | /api/v1/folders/:folderID/subfolders | Save `{"includeSubfolders":false}` or `{"includeSubfolders":true}` and return the folder monitor |
| GET | /api/v1/settings/finals-roster | Saved handles, public links and extracted full Embark IDs, with owner access |
| PUT | /api/v1/settings/finals-roster | Save `players` and optional `clubURL` for lookups and reel filters, with owner access |
| GET | /api/v1/settings/finals-id | Key source and lookup availability. The key is write-only. |
| PUT | /api/v1/settings/finals-id | Save a finals.id `ftk_` key with owner access |
| DELETE | /api/v1/settings/finals-id | Remove the saved finals.id key with owner access |
| POST | /api/v1/settings/finals-id/check | Verify the saved key using the account endpoint and return the Embark ID if available, with owner access |
| GET | /api/v1/settings/arenyze | Key source and setup or lookup availability. The key is never returned. |
| PUT | /api/v1/settings/arenyze | Save `{"apiKey":"…"}` with owner access |
| DELETE | /api/v1/settings/arenyze | Remove the saved key with owner access |
| GET | /api/v1/settings/clip-exports | Current clip destination. Only owner sessions receive a custom path. |
| PUT | /api/v1/settings/clip-exports | Save `destination` as `subfolder`, `alongside`, or `custom`. The custom option requires an absolute `customPath` to an existing writable directory. |
| GET | /api/v1/settings/highlights | Current highlight selection rules |
| PUT | /api/v1/settings/highlights | Save `minimumEvents` (1–8), `windowSeconds` (1–30), and enabled `events` |
| POST | /api/v1/scan | Status after reconciliation |
| GET | /api/v1/capabilities | VideoToolbox availability report |
| WS | /api/v1/changes | `{type:"library.updated",timestamp:ISO8601}` invalidations |

Clients refetch snapshots on WebSocket invalidations, with polling as fallback. Updates are change-driven. The macOS menu bar app polls the status endpoint. Multiple ranges and unknown units fall back to the full representation. Strong ETag If-Range is supported. Invalidations omit source bytes. Reel jobs can include `reelProgress` with a `phase` of `scanning`, `planning`, `rendering` or `saving`. The optional `fraction` measures the current scan or render phase. A scan update can include the source `range`, time-stamped `markers` and the source `previewTime` of the latest JPEG. When `renderReady` is true, retry can use a retained MP4 to save the result without reanalysis or encoding. A new reel request scans the entire recording by default. To scan a range, send `{"range":{"start":10,"end":45}}` with source-relative times in seconds. A matching queued or running request returns the same job UUID. A completed report can contain HUD cues without an MP4 when none meet the reel criteria. A failed, pending or empty result has no downloadable video. New export artifacts can include `savedPath` for display. All media requests continue to use recording or job UUIDs. Writing a custom clip destination requires owner access.

`WebUI/src/api.ts` mirrors the Swift transport models. Keep both definitions synchronized when evolving a field. Prefer additive fields and use a new API version for breaking changes.

To re-edit a saved analysis, send `{"analysisSourceID":"<completed reel job UUID>"}` to the recording's reel route. The report has to belong to the same recording and fingerprint. This request uses the saved scan range, and the job returns `analysisSourceID` for provenance. Reel segments can include an `endReason` such as `deathCard` or `quietAudio`. A recording can include `linkedGameMode` and `detectedGameMode`. The linked match takes priority in the UI and download filename. A title update takes `{"title":"New title"}` and saves the library display title.

The default selection requires two enabled events within eight seconds and includes `elimination`, `assist`, `teamWipe`, `cashoutComplete`, `cashoutSteal` and `stealStopped`. A settings update can also enable `revive`. Jobs snapshot those settings in `highlightSelection`. A matching empty result is reused until the selection changes, the scan is refreshed with `{"rescan":true}`, or the result is removed. Removed jobs have `reelRemovedAt` and their report, poster, and video routes return HTTP 404. Their saved cues remain eligible for re-editing.

Match review is available for ready THE FINALS recordings. Manual snapshots have `source: "manual"`, a full `embarkID`, and a `stats` object with optional nonnegative numbers. Optional fields include `map`, `mode`, `placement`, a finals.id HTTPS `url`, and paired `startedAt` and `endedAt` ISO-8601 dates. Both lookups accept `{"embarkID":"Name#1234"}` with owner access and a configured provider key. The server uses finals.id when configured, or Arenyze when only Arenyze is configured. finals.id matches include `source: "finalsID"` and the opaque `providerMatchID`. The server excludes redacted matches and suppresses hidden ranked scores. Match lookup returns rows with `match` and optional `timing`. Ranked lookup returns `embarkID` with optional current `score`, `league`, and `clubTag` and leaves the recording unchanged until a snapshot is saved. Positive `overlapSeconds` depends on the stated `assumedCaptureEdge`. To attach a candidate, send its `match` snapshot in a PUT to the recording. A lookup alone leaves the library unchanged.

Ranked snapshots accept `hudName`, a full `embarkID`, a nonnegative integer `score`, and optional `league`. The recording contains `rankedPlayers` when any snapshots are saved. The server sets `capturedAt` at entry. A new report can include the matching snapshot in its caption metadata. Completed reel reports can contain `identity` (headline, mode, date) and `graphicsVersion`. The job mirrors the assembled reel name as `reelTitle`.

Montage requests use `day` (YYYY-MM-DD), optional inclusive `throughDay`, `timeZone` (IANA identifier), `dateBasis` (`recorded` or `imported`), `maxSeconds` (15–180), `transition` (`cut`, `crossfade`, `slide` or `stinger`), `transitionSeconds` (0.15–1 second for a timed transition), optional `title` (up to 72 characters), and optional `cueOverlays` (set to false to suppress animated event counters). The optional `fromTime` and `throughTime` use local HH:mm on the first and last selected dates. The start is inclusive and the end is exclusive. Ranges with no eligible clips return HTTP 400. Jobs are identified by `type: "dailyMontage"` and include their settings as `montageRequest`. The `recordingID` field is omitted for these jobs because their plans can use multiple recordings.

HUD cues can include `player`, `cashGain`, and `perspective: "firstPerson"`. `cashGain` is a nearby team balance change read from the scoreboard. A reel segment or daily clip can carry a `caption` with its main cue and source-relative timestamp. Existing reports remain readable and omit the new fields.

New cue reports can include `cashGainObservedAt` in source seconds and `roundSecondsRemaining` for a corroborated round-clock reading on an objective cue. The optional `caption.play` object contains the first retained cue time, distinct elimination and team wipe counts, any corroborated team cash gain, and the round clock for the featured objective. Graphics versions 5 and 6 use optional segment `activity` entries with a cue `kind` and its source-relative `time` in seconds. Version 6 adds the reel opener and larger, colour-coded counters.

Reel reports with a generated JPEG include its source-relative `posterTime` in seconds. The completed job mirrors this as `reelPosterTime`. A paused folder remains in the folder list so recordings it previously imported can still reference that root.

Completed exported reel jobs carry `highlightCounts` with `eliminations`, `teamWipes`, `objectives` and `assists`. Each eligible cue ID is counted once when its onset is inside a retained segment linked to that cue. Objectives include cashout completions, steals and stopped steals. Stored exports receive counts from their existing reports at startup.

Calibration inspection accepts `time` in source seconds and an optional `region` with `id`, `x`, `y`, `width` and `height` in normalized top-left coordinates. Crop requests optionally accept `languages` (defaults to `["en-US"]`) and `luminance` (defaults to false). The response includes the decoded frame's `time`, a `frame` and optional `crop` each with `width`, `height` and base64 `jpeg`, and OCR `lines` with text, confidence and crop-relative top-left bounds. Inspection is limited to ready recordings under configured watch roots and responds with HTTP 429 when another calibration request is active. Drafts use the shared HUD profile JSON schema and must have `calibrated: false` and empty `rules`.

Daily montage requests can also send `players`, a list of handles or public finals.id player URLs. This selects clips anchored by matching named cues. The settings request takes a `schedule` object with `enabled`, `time` (HH:mm), `timeZone`, `dateBasis`, `maxSeconds`, `players`, and optional `clubURL`, `sessionStart`, `sessionEnd`, `savedPlayersOnly`, and `uploadLimitMB`. Both session times must be supplied together. The session starts the prior day, and an end earlier than the start rolls over to the posting day. Set `savedPlayersOnly: false` to include all eligible clips. The attachment limit is 20 MB by default and accepts 10, 20, 50, or 100 MB. Delivery records can include `attachmentBytes` and `attachmentCompressed`. Set `keepRoster: true` to retain the saved players and club while changing the schedule. Include `webhook` to replace the saved Discord URL or `clearWebhook: true` to disconnect and disable scheduling. The saved URL is write-only. An uncertain delivery requires checking the target channel.
