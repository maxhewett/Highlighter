# THE FINALS — Automated Gameplay Media Platform

## Project overview

Build a self-hosted, automated gameplay clipping, editing and media management platform, initially designed specifically for THE FINALS by Embark Studios.

The application should combine aspects of Plex, Medal, Sonarr and a lightweight automated video editor.

The primary objective is to allow users to provide a folder containing gameplay recordings and have the server automatically:

- Discover and import recordings.
- Detect significant gameplay events.
- Identify noteworthy moments.
- Automatically trim and categorise clips.
- Generate thumbnails and previews.
- Organise recordings into a searchable media library.
- Generate highlight compilations and montages.
- Export clips in various formats.
- Manage media storage efficiently.

The application must not depend on generative AI, paid APIs, cloud processing or external inference services.

All core functionality should operate locally.

## 1. Target environment

The primary server will be an Apple Silicon M2 Mac mini running macOS.

The gaming PC is a separate Windows computer. It already has gameplay recording capabilities through AMD Adrenalin, OBS or Steam.

Do not build a Windows recording agent at this stage.

The gaming PC should simply place recordings into a configured folder, potentially through an SMB network share. All subsequent processing must occur on the Mac mini.

The server should be capable of running unattended, without a logged-in graphical user session.

Prioritise:

- Low CPU utilisation.
- Low memory utilisation.
- Hardware-accelerated video processing.
- Minimal unnecessary disk usage.
- Efficient background processing.
- Reliability and recoverability.
- Coexistence with other services running on the Mac mini.

## 2. Technology stack

Use the following architecture unless there is a compelling technical reason to change it.

### Server

- Swift 6 or newer.
- Swift Package Manager.
- Modern Swift concurrency and actors.
- Vapor for the HTTP server, REST API and WebSockets.
- SQLite for persistent storage.
- AVFoundation for video analysis and composition.
- VideoToolbox for hardware-accelerated encoding and decoding.
- Apple Vision for OCR and image recognition.
- Accelerate for efficient image and numerical processing.
- Core ML only if lightweight machine learning models become necessary.
- FFmpeg and FFprobe for additional media compatibility and operations that are impractical using native frameworks.

Prefer native Apple frameworks when practical.

The processing engine must run directly on macOS, rather than inside a Linux Docker container, to take advantage of Apple Silicon media acceleration and native frameworks.

### Web application

- React.
- TypeScript.
- Vite.
- Responsive, component-based architecture.
- CSS custom properties for shared design tokens.
- Native browser video playback where possible.
- WebSockets for real-time processing updates.

The production WebUI should be built into static assets that can be served directly by the Swift backend.

Avoid requiring a separate Node.js process in production.

### Native application

- SwiftUI.
- macOS and iOS support.
- Modern Apple platform design conventions, including Liquid Glass where appropriate.
- Shared Swift networking and data model packages.
- Native video playback using AVKit.
- Native navigation, toolbars, context menus, keyboard shortcuts and system integrations.

The SwiftUI application must communicate with the same server API as the WebUI.

Neither client should implement its own independent processing engine or database.

## 3. Architecture

Design the system around a headless media server with multiple independent clients.

Use a modular monorepo structure similar to:

```
Project/
├── Package.swift
├── Sources/
│   ├── Server/
│   ├── SharedModels/
│   ├── APIClient/
│   ├── MediaEngine/
│   ├── MediaIngestion/
│   ├── VideoEngine/
│   ├── VisionEngine/
│   ├── AudioEngine/
│   ├── EventEngine/
│   ├── ClipEngine/
│   ├── MontageEngine/
│   ├── GamePluginKit/
│   ├── GamePlugins/
│   │   ├── TheFinals/
│   │   └── Generic/
│   ├── StorageEngine/
│   └── JobEngine/
├── Apps/
│   └── AppleClient/
├── WebUI/
├── DesignSystem/
├── Resources/
├── Configuration/
├── Tests/
├── Scripts/
└── Documentation/
```

Adapt this structure as necessary, but maintain clear separation between processing, persistence, API services, game-specific logic and user interfaces.

Use dependency injection and protocol-based abstractions where useful.

Avoid excessive abstractions that do not provide a practical benefit.

## 4. Visual identity and design system

The application should feel like a premium, unofficial companion to THE FINALS.

Use the game's visual identity as the primary source of inspiration.

Reference:

https://www.reachthefinals.com/

Research the actual game's typography, colour palette, graphical language, menus and publicly available branding resources.

Use official fonts and assets only where their licensing permits redistribution and use in an unofficial application.

Do not extract proprietary fonts or assets from installed game files.

If the official typefaces are unavailable or cannot be legally distributed, identify visually similar open-source alternatives.

Consider Barlow Condensed, Rajdhani, Teko, Inter and other appropriate typefaces.

### Design direction

- Bold, condensed typography.
- Heavy italic display headings.
- Strong uppercase labels.
- THE FINALS-inspired red accents.
- Off-white foreground colours.
- Deep charcoal backgrounds.
- Angular graphic elements.
- Subtle diagonal patterns.
- Broadcast sports and competitive gaming influences.
- High-contrast navigation.
- Large, cinematic gameplay thumbnails.
- Restrained, purposeful animations.
- Clear visual hierarchy.
- Minimal unnecessary decoration.

Avoid generic SaaS dashboard aesthetics, excessive gradients, unnecessary rounded cards and overuse of glowing effects.

Create an original application identity rather than implying that the software is officially affiliated with Embark Studios.

### Initial colour palette

Use these as provisional design tokens until official colours have been verified:

- Primary red: `#D21F3C`
- Bright accent red: `#FF304F`
- Background: `#111114`
- Secondary background: `#19191D`
- Surface: `#232328`
- Elevated surface: `#2C2C32`
- Border: `#35353D`
- Primary text: `#F5F4F0`
- Secondary text: `#A5A5AF`
- Muted text: `#73737D`
- Highlight yellow: `#FFD84D`
- Success: `#35C98A`

Maintain accessible colour contrast.

Support dark mode as the primary appearance, with light mode support where practical.

### Cross-platform design system

Create a shared, platform-independent design token specification containing:

- Colours.
- Typography.
- Font weights.
- Spacing.
- Corner radii.
- Animation durations.
- Event category colours.
- Status colours.
- Layout measurements.

Generate or synchronise Swift and CSS definitions from this specification.

The WebUI and native SwiftUI applications should feel like the same product without forcing the native application to imitate a website.

On Apple platforms, combine the game's visual identity with native system materials, navigation and controls.

## 5. Media ingestion

Implement a configurable watched-folder system.

Support:

- Multiple input folders.
- Local disks.
- Network shares.
- Recursive folder monitoring.
- Manual imports.
- Browser uploads in a later phase.
- Per-folder game configuration.
- Per-folder player ownership.
- Automatic file discovery.
- Duplicate detection.

Support common recording formats, including MP4, MOV and MKV, subject to available decoding support.

Do not process files that are still being written or copied.

Use filesystem notifications where reliable, combined with periodic reconciliation scans to handle network shares and missed events.

Implement:

- File stability checks.
- Media metadata extraction.
- Codec detection.
- Duration extraction.
- Resolution and frame rate detection.
- Audio track discovery.
- Recording timestamps.
- File fingerprinting.
- Persistent import state.
- Error handling and retries.

Do not automatically move or delete original files by default.

Allow the administrator to configure whether originals are referenced, copied or moved into managed storage.

## 6. Efficient media processing pipeline

The processing engine is the most important part of this project.

Avoid analysing every frame of every recording.

Implement a multi-pass processing pipeline.

### Pass 1 — Ingestion and metadata

Read media metadata without decoding the complete video.

Identify:

- Resolution.
- Duration.
- Frame rate.
- Codec.
- Bitrate.
- Audio tracks.
- Creation date.
- File size.
- Compatibility.

### Pass 2 — Fast gameplay scan

Use hardware-accelerated decoding wherever available.

Sample frames at a configurable rate, initially approximately 2–4 frames per second.

Use sequential decoding where appropriate instead of repeatedly seeking through the recording.

Only analyse relevant HUD regions whenever possible.

Use reduced-resolution analysis where it does not compromise detection accuracy.

Preserve sufficient resolution in regions containing small HUD text.

Avoid unnecessary copying between CPU and GPU memory.

Use CVPixelBuffer and other efficient native representations where practical.

### Pass 3 — Detailed event analysis

When a potential event is detected:

- Inspect the surrounding footage.
- Temporarily increase the sampling rate if necessary.
- Confirm the event.
- Determine its start and end timestamps.
- Assign a confidence score.
- Extract relevant metadata.

Avoid running expensive analysis across unrelated footage.

### Pass 4 — Clip generation

Group related events into meaningful highlights.

Initially represent highlights as virtual clips containing references to original media and start/end timestamps.

Do not generate duplicate video files unless required for playback compatibility, export, sharing or source retention.

### Pass 5 — Export

Use video stream copying when compatible with the requested edit.

Account for keyframe alignment limitations when performing lossless cuts.

Use hardware-accelerated encoding when frame-accurate trimming, transitions, cropping, scaling or other transformations require re-encoding.

Avoid unnecessary quality loss.

## 7. THE FINALS event detection

Create a game plugin architecture so the core processing system is not permanently tied to one game.

The THE FINALS plugin should define:

- Supported HUD layouts.
- HUD regions.
- Event types.
- Recognition templates.
- OCR rules.
- Colour recognition rules.
- Confidence thresholds.
- Event grouping rules.
- Highlight scoring rules.
- Default clipping preferences.

Support configurable and versioned HUD profiles so game updates do not require rewriting the entire engine.

Account for different resolutions, aspect ratios, HUD scaling, accessibility settings, languages and game versions.

Do not assume that the latest HUD matches older screenshots or recordings.

### Initial events

Prioritise detection of:

- Eliminations.
- Assists.
- Player deaths.
- Multi-kills.
- Team wipes.
- Match victories.
- Match defeats.
- Cashout completions.
- Cashout steals.
- Revives.

Later investigate:

- Low-health clutches.
- Elimination streaks.
- Squad wipes.
- Last-second objective plays.
- Significant environmental destruction.
- Exciting audio events.
- Unusual or potentially funny moments.

Use a combination of:

- Apple Vision OCR.
- Template matching.
- Image similarity.
- Colour analysis.
- Temporal state tracking.
- Audio signal analysis.
- Rule-based event interpretation.

Do not use an LLM for routine event recognition.

Do not fabricate HUD coordinates, detection templates or recognition accuracy. Build a calibration and testing workflow using actual user-provided recordings.

## 8. HUD calibration and developer tools

Build a developer-facing calibration interface.

Allow developers to:

- Open a sample recording.
- Scrub through footage.
- View individual frames.
- Draw and resize HUD regions.
- Save regions using normalised coordinates.
- Preview cropped HUD regions.
- View OCR results.
- Inspect template matching results.
- Adjust confidence thresholds.
- Manually annotate gameplay events.
- Compare detected events against manually annotated events.
- Export and import HUD profiles.
- Reprocess recordings with updated detection rules.

This should be accessible from the WebUI during development, with native support added where appropriate.

The calibration interface is essential because the event recognition system needs to be tested against real gameplay recordings.

## 9. Highlight scoring and intelligent clipping

Build a deterministic scoring system.

Each event should contribute to the potential importance of a highlight.

For example:

- Elimination: low base score.
- Multiple eliminations within a short period: increased score.
- Team wipe: high score.
- Cashout steal: high score.
- Low-health multi-kill: additional bonus.
- Last-second objective completion: additional bonus.

All scoring values must be configurable.

Account for detection confidence.

Group nearby or overlapping events into a single highlight.

Make the following configurable:

- Seconds retained before an event.
- Seconds retained after an event.
- Minimum clip duration.
- Maximum clip duration.
- Event grouping interval.
- Minimum confidence.
- Minimum highlight score.
- Maximum highlights per recording.

Prevent duplicate clips from being generated for the same event.

Allow users to manually correct classifications and highlight boundaries.

Use those corrections for evaluating detection performance, not for silently claiming that the system has learned from them.

## 10. Media library

Create a polished, media-centric library experience.

Each media item or highlight should support:

- Title.
- Original filename.
- Game.
- Player.
- Recording date.
- Import date.
- Duration.
- Resolution.
- Codec.
- File size.
- Thumbnail.
- Preview.
- Detected events.
- Event timeline.
- Highlight score.
- Detection confidence.
- Tags.
- Favourites.
- Collections.
- Processing state.
- Source media reference.
- Clip start and end timestamps.
- Export history.

Provide:

- Grid and list layouts.
- Search.
- Filtering.
- Sorting.
- Favourites.
- Recently added.
- Recent highlights.
- Collections.
- Player filtering.
- Event-type filtering.
- Date filtering.
- Duplicate management.

Generate useful thumbnails automatically.

Prefer frames close to significant gameplay events rather than arbitrary frames from the beginning of recordings.

Generate preview proxies only when necessary.

## 11. Clip viewer and editor

Implement a lightweight, non-destructive video editor.

This is not intended to replace professional video editing software.

Support:

- Video playback.
- Frame and timestamp navigation.
- Timeline scrubbing.
- Start and end trim handles.
- Event markers.
- Multiple highlight ranges.
- Manual event creation.
- Tag editing.
- Title editing.
- Favourites.
- Export presets.
- Thumbnail selection.

Display detected gameplay events directly on the video timeline.

Allow users to click an event marker to jump to the corresponding moment.

Automatically suggested clip boundaries must remain editable.

Store editing decisions independently from the original video.

## 12. Automated montage generation

Implement this after reliable ingestion, event detection and clipping have been established.

Support automatically generated:

- Daily highlights.
- Weekly highlights.
- Monthly highlights.
- Best eliminations.
- Multi-kill compilations.
- Cashout steal compilations.
- Individual player compilations.
- Squad compilations.
- Custom collections.

Allow users to create reusable montage templates.

Templates should support:

- Maximum montage duration.
- Clip count.
- Minimum highlight score.
- Included event categories.
- Date ranges.
- Player selection.
- Ordering rules.
- Transition preferences.
- Title cards.
- Background music supplied by the user.
- Audio normalisation.
- Intro and outro clips.
- Watermarks.
- Output resolution.
- Output frame rate.
- Output aspect ratio.

Prefer clean, fast-paced editing rather than excessive transitions.

Support later expansion into automatic vertical exports for social media.

Avoid assuming that automated cropping can always keep relevant gameplay visible. Provide manual crop adjustment.

## 13. Export engine

Implement configurable export presets.

Initial presets should include:

- Original quality.
- Lossless trim where possible.
- Discord-friendly.
- High-quality H.264.
- Efficient HEVC.
- YouTube landscape.
- Vertical social video.
- Custom.

Allow configuration of:

- Resolution.
- Frame rate.
- Codec.
- Bitrate or quality target.
- Maximum file size.
- Audio codec.
- Audio bitrate.
- Aspect ratio.

Preserve original audio tracks when appropriate.

Support selecting, mixing or excluding separate microphone, game and voice communication tracks when available.

Expose real-time export progress and cancellation.

Verify successful exports before marking jobs as complete.

## 14. Background job management

Implement a persistent job queue.

Job types should include:

- Media import.
- Metadata extraction.
- Event detection.
- Thumbnail generation.
- Proxy generation.
- Highlight generation.
- Media export.
- Montage generation.
- Storage maintenance.
- Library reconciliation.

Each job should contain:

- Unique identifier.
- Job type.
- State.
- Progress.
- Priority.
- Creation timestamp.
- Start timestamp.
- Completion timestamp.
- Error information.
- Retry count.

Support:

- Cancellation.
- Retry.
- Pause and resume where practical.
- Configurable concurrency.
- Priority scheduling.
- Recovery after unexpected shutdown.
- Real-time progress updates.

Default to one resource-intensive media processing job at a time.

Allow configurable processing schedules and resource limits.

The server must remain responsive during media processing.

Do not execute long-running video operations on HTTP server event loops.

## 15. Storage management

Use a Sonarr/Radarr-inspired approach to managed storage.

Support configurable paths for:

- Input folders.
- Original recordings.
- Managed media.
- Thumbnails.
- Preview proxies.
- Exports.
- Montages.
- Temporary processing files.
- Database files.
- Configuration.

Track the actual storage usage of each category.

Implement:

- Configurable retention policies.
- Storage quotas.
- Minimum free disk space thresholds.
- Temporary file cleanup.
- Orphan detection.
- Duplicate detection.
- Optional compression of older recordings.
- Favourite protection.

Automatic deletion must be disabled by default.

Never delete source footage while retained virtual clips still depend on it.

Before deleting an original, ensure that any highlights requiring preservation have been exported, validated and safely associated with their replacement media.

Use a recoverable trash mechanism where practical.

## 16. User interface

Both clients should eventually support the following sections.

### Dashboard

- Recent highlights.
- Best moments this week.
- Recently imported recordings.
- Processing activity.
- Storage overview.
- Quick actions.
- Featured montages.

### Library

- All recordings.
- Highlights.
- Favourites.
- Collections.
- Players.
- Search and filters.

### Studio

- Clip editor.
- Gameplay event timeline.
- Montage builder.
- Editing templates.
- Export presets.

### Activity

- Active jobs.
- Queued jobs.
- Completed jobs.
- Failed jobs.
- Retry and cancellation controls.
- Processing logs.

### Settings

- Server configuration.
- Watched folders.
- Game plugins.
- HUD profiles.
- Detection settings.
- Clipping settings.
- Storage management.
- Export presets.
- User management.
- Appearance.
- Diagnostics.

### Developer tools

- HUD calibration.
- OCR inspection.
- Event annotations.
- Detection benchmarks.
- Processing performance.
- Log inspection.

The application should prioritise the media itself. Avoid making every screen look like an administrative dashboard.

Use representative thumbnails from imported recordings. Do not use unrelated stock imagery to populate the production interface.

## 17. API and networking

Implement a versioned REST API.

Use consistent, documented request and response models.

Provide endpoints for:

- Server status.
- Authentication.
- Media library.
- Recordings.
- Highlights.
- Events.
- Collections.
- Players.
- Watched folders.
- Processing jobs.
- Exports.
- Montages.
- Configuration.
- Storage.
- Game plugins.
- Diagnostics.

Provide WebSocket events for:

- Processing progress.
- New recordings.
- New highlights.
- Job state changes.
- Export completion.
- Library updates.

Support HTTP range requests for efficient media playback.

Ensure clients can play media without downloading the entire original file first.

Provide a shared Swift API client for the native applications and typed API definitions for the WebUI.

Maintain API compatibility between clients.

## 18. Multi-user and squad functionality

Design the data model with future multi-user support in mind.

Users should eventually be able to:

- Have individual input folders.
- Upload recordings.
- Maintain personal favourites.
- Share clips with teammates.
- Create shared collections.
- Generate squad compilations.

Investigate synchronising multiple players' footage using recording timestamps, audio fingerprints and matching game events.

This could eventually enable automatic multi-perspective edits of the same gameplay moment.

Do not implement this complex synchronisation system in the initial release.

## 19. Optional finals.id integration

Design an optional integration interface for finals.id.

Potential future capabilities include:

- Associating recordings with matches.
- Matching players using Embark IDs.
- Retrieving match metadata.
- Associating highlights with maps or game modes.
- Providing additional filtering and categorisation.

Do not assume specific API endpoints or data availability.

I may provide API documentation and authorised access separately.

The core application must function completely independently of finals.id.

## 20. Deployment and security

Provide a straightforward macOS installation process.

The server should support:

- Native executable deployment.
- Configuration file or environment-based configuration.
- A launchd service.
- Automatic startup.
- Graceful shutdown.
- Persistent logs.
- Database migrations.
- Backup and restore documentation.
- Configurable listening address and port.
- Reverse proxy compatibility.
- Optional TLS termination through an external reverse proxy.

Default to localhost-only network access until authentication and remote access are configured.

Implement secure authentication before exposing the server to other devices.

Validate upload filenames, media paths and file access permissions.

Prevent arbitrary filesystem access through API requests.

Do not store credentials or secrets in source control.

Avoid requiring root privileges.

The server must not interact with the running game, inspect its memory, inject code, intercept game traffic or automate gameplay.

Only process recordings supplied by users.

## 21. Testing and performance

Create meaningful automated tests covering:

- Media ingestion.
- Duplicate detection.
- File stability detection.
- Job persistence.
- Event grouping.
- Highlight scoring.
- Clip boundary calculations.
- Database migrations.
- API endpoints.
- Storage retention safety.
- Export validation.
- Game plugin behaviour.

Create a benchmarking utility for real-world media processing.

Record:

- Processing duration.
- Recording duration.
- Real-time processing ratio.
- Frames sampled.
- Frames analysed.
- OCR execution time.
- CPU utilisation where measurable.
- Peak memory utilisation.
- Hardware acceleration availability.
- Export speed.
- Detection precision and recall against annotated footage.

Do not make unsupported performance claims.

Benchmark on representative gameplay recordings and document the results.

## 22. Development phases

Build this project incrementally.

### Phase 1 — Foundation

Implement:

- Monorepo structure.
- Swift server.
- SQLite persistence.
- Configuration management.
- Watched folders.
- File ingestion.
- Media metadata extraction.
- Persistent job queue.
- Thumbnail generation.
- Media streaming.
- Initial REST API.
- WebUI application shell.
- SwiftUI application shell.
- Shared visual design system.
- Basic library and activity views.

### Phase 2 — Detection proof of concept

Implement:

- Hardware-accelerated frame decoding.
- Frame sampling.
- THE FINALS game plugin.
- Configurable HUD regions.
- OCR pipeline.
- Template matching.
- Calibration tools.
- Initial elimination and death detection.
- Event timelines.
- Benchmarking tools.

Validate against actual gameplay recordings before expanding detection.

### Phase 3 — Automated highlights

Implement:

- Event grouping.
- Highlight scoring.
- Virtual clips.
- Automatic trimming suggestions.
- Highlight thumbnails.
- Library categorisation.
- Clip editor.
- Manual corrections.

### Phase 4 — Exports and editing

Implement:

- Hardware-accelerated exports.
- Lossless trimming where possible.
- Export presets.
- Montage templates.
- Automatic compilation generation.
- Audio processing.

### Phase 5 — Multi-user and advanced features

Implement:

- User accounts.
- Squad libraries.
- Browser uploads.
- Shared collections.
- Multi-perspective recording synchronisation.
- Optional finals.id integration.
- Additional game plugins.

## 23. Engineering principles

- Prefer simple, maintainable solutions.
- Do not introduce generative AI dependencies.
- Do not require paid external services.
- Do not add unnecessary infrastructure.
- Use native hardware acceleration where available.
- Avoid unnecessary video transcoding.
- Avoid unnecessary copies of media.
- Keep original footage safe.
- Make automatic decisions reversible.
- Make event detection configurable and testable.
- Keep all interfaces responsive.
- Use real error handling instead of silently ignoring failures.
- Clearly distinguish implemented functionality from placeholders.
- Keep documentation updated as the architecture evolves.

## 24. Initial instructions

Start by inspecting the existing repository, if there is one.

Then:

1. Create an architecture document explaining the proposed implementation.
2. Establish the monorepo structure.
3. Create an AGENTS.md containing project conventions and architectural requirements.
4. Create a development roadmap with specific, trackable milestones.
5. Verify the available macOS video processing and hardware acceleration capabilities.
6. Implement a minimal standalone media analysis proof of concept.
7. Implement the Phase 1 foundation.
8. Establish the shared design system.
9. Create the initial WebUI and SwiftUI application shells.
10. Build and test the implemented components.

The standalone analysis tool should accept a video path and configurable sampling rate, extract frames efficiently, analyse configurable HUD regions and produce a structured JSON event timeline.

It must be possible to run this tool independently of the server and user interfaces.

Use sample or fixture data only where necessary during development, and explicitly identify it as such.

Do not attempt to implement every phase simultaneously.

Prioritise a working, testable vertical slice that imports a real recording, processes it, generates a thumbnail, exposes it through the API and displays it in both client applications.

Use a temporary, easily replaceable application name until a final name has been selected.

Make sensible engineering decisions independently, documenting significant trade-offs. Ask for clarification only when a decision cannot be made reasonably without user input.

The ultimate goal is to build a polished, efficient, self-hosted media platform that feels purpose-built for THE FINALS while remaining extensible to other games.