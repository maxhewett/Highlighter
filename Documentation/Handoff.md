# Handoff — 2026-12-04

## Receiving Mac direction

The React WebUI is the primary interface. Highlighter.app bundles the local server and WebUI and provides a menu bar controller. Keep the Server scheme for unattended operation and MediaAnalyzer for calibration work. New THE FINALS imports queue HUD analysis and H.264 MP4 rendering. The WebUI reviews, previews and downloads results. **Daily reels** combines completed highlights from an import or recording day, with crossfades, a slide transition, hard cuts and an optional animated opener. The sample recordings share the Dec 4, 2026 import date in Pacific/Auckland. Continue with additional real-footage validation, event coverage and editing quality before publishing integrations. Documentation/ProjectBrief.md preserves the original scope.

## User priorities

Continue the original project brief in Documentation/ProjectBrief.md. The user requires **Highlighter.xcodeproj**, not a root Swift package. User-supplied footage is in Samples and will grow over time. Preserve original recordings. Never fabricate coordinates, detections, accuracy or benchmark results.

This Mac is an M2 with 16 GB RAM. Concurrent Xcode builds caused unacceptable memory pressure. **Run only one build/test command at a time, pass -jobs 2, use one shared DerivedData directory, and do not run analysis/import work while compiling.** Do not spawn agents or parallel builds. GUI verification has now completed; avoid unnecessary GUI launches during builds.

## Implemented state

At transfer, the native Xcode schemes included Server, MediaAnalyzer and SwiftUI clients for macOS and iOS. Vapor is an Xcode-managed package dependency. No root Package.swift. Deterministic project generator: Scripts/generate-project.py.

Implemented: Swift 6 models/API client; actor-owned SQLite with migrations; persisted file stability and SHA-256 deduplication; durable jobs with recovery/retry/cancel; root filesystem notifications plus recursive reconciliation; AVFoundation metadata/thumbnails with FFmpeg compatibility fallback; localhost REST, WebSocket invalidations and range streaming; React library/activity/settings shell; SwiftUI library/activity/settings/playback shell; generated CSS/Swift design tokens; standalone sequential frame sampling and region OCR; deterministic scoring/clipping primitives and safety tests. These are foundation components, not a completed highlight platform.

Local default port was changed to **8797**, because ShipHook occupied 8787. The ignored Configuration/local.json points to Samples using an absolute path on the previous Mac. Recreate from Configuration/example.json and update paths on the new Mac. Production server binds loopback only; no authentication or remote exposure yet.

## Verification and outstanding work

The user resumed development on this same Mac after freeing resources. Subsequent builds/tests were run sequentially with two Xcode jobs. The daily reel pass ran **17 core tests and 2 API tests** successfully, with one optional FFmpeg test skipped. The macOS app and production WebUI were rebuilt, and the existing live HTTP and WebSocket checks passed. All six Samples are imported and ready, with originals referenced in place. The WebUI played the crossfade reel and built a hard-cut reel from the selected recording day. See Documentation/Verification.md for the current evidence and limitations.

Corrections include an indexed SQLite job query, bounded change-driven updates instead of idle broadcasts, normalized HTTP ranges with 416 responses, and a sheet-owned native AVPlayer using direct AVKit views. The client Info.plist explicitly permits loopback HTTP. No broad arbitrary-load exception was added.

The originating Mac lacked the iOS SDK. Current F07 tracks the menu bar controller. Calibrated gameplay detection, calibration/annotation UI, an interactive clip editor, soundtrack mixing and beat-aligned cuts, remote authentication and managed deletion remain future milestones. Game plugin implementations currently live in GamePluginKit. No service is installed and the server binds to loopback.

The local server uses port 8797. Before building on either Mac, stop this project's running server/media work, then use Scripts/xcode.py sequentially. Shared caches live under .build/xcode and .build/xcode-packages. Do not resume the old pattern of separate parallel DerivedData builds.

## Actual sample observations

Six H.264 MP4 files, 720p/1080p, from 19 seconds to 15 minutes. See Documentation/Samples.md. At 8 seconds the spectating multikill clip shows both ELIMINATED and ELIMINATED BY banners. OCR text alone cannot assign events to the recording owner.

Resources/HUDProfiles/samples-1080p-ocr-study.json has coarse regions based on actual inspected frames. It is explicitly uncalibrated and contains no event rules. No recognition accuracy has been measured.

The independent analyzer processed the 19.0567s spectating clip at 3 samples/s: 1,144 decoded frames, 58 sampled frames, 174 analyzed regions, 105 OCR observations, no gameplay events. Decode/OCR loop 5.988s, OCR 5.284s, loop/source ratio 0.314; total command wall time 10.15s, max RSS 66,125,824 bytes. These are one debug-build run on an M2/16 GB Mac, not a performance guarantee. VideoToolbox H.264/HEVC decode availability and hardware-required encoder session creation succeeded outside the sandbox. Actual reader hardware use was not proven. Raw runtime artifacts are in ignored var/ on the previous machine and are excluded from the source transfer.

## Migration package

See Documentation/Migration.md for transfer and library-state instructions. Follow the project setup steps below. Source and optional state archives were refreshed after final verification. The temporary server was stopped for the checkpoint. The build wrapper now selects the host Mac's native architecture; no processing/client source changed during migration packaging.

## Start on the new Mac

1. Extract the source archive into ~/Developer/Highlighter; transfer Samples separately if wanted.
2. Read AGENTS.md, Architecture.md, Roadmap.md and this handoff.
3. Open Highlighter.xcodeproj and allow Xcode to resolve Vapor.
4. Build Server first, alone: `python3 Scripts/xcode.py Server build`.
5. Run `python3 Scripts/xcode.py Server test`; investigate any failures.
6. Build the WebUI with pnpm install --frozen-lockfile and pnpm build (Node 22.12+). Build Highlighter and MediaAnalyzer sequentially with Scripts/xcode.py.
7. Create Configuration/local.json from the example and set absolute watched-folder paths. Start server only after builds finish; import one short sample and run the smoke test before importing full games.

No service was installed, no remote was configured, no commits were made, and source footage was not modified.
