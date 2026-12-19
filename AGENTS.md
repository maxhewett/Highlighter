# Project conventions

Read Documentation/Architecture.md and Documentation/Roadmap.md before substantial changes.

- Swift 6, actors, Sendable values; macOS-native processing. Vapor HTTP handlers must not run blocking media work on event loops.
- Keep SQLite and processing on the server. React is the primary UI, and the macOS menu bar app manages the local service. Use versioned API models.
- Expose operational settings in the WebUI. Full-access sessions on the Mac, routed private networks and authenticated HTTPS use the same settings and validation. Add a remote-access test when introducing a settings restriction.
- Keep originals safe. Reference-only ingestion by default; no deletion while any retained virtual clip depends on a source. Automatic deletion remains off.
- Keep gameplay processing local. Coaching can use on-device Apple Foundation Models, with an optional Codex CLI review of selected text evidence, or an explicitly disclosed three-still comparison, after a user approves an individual usage estimate. No automatic cloud inference, paid API integration, Windows agent or game-process interaction.
- Never invent HUD regions, templates, benchmark results, gameplay events or recognition accuracy. Explicitly label fixtures and uncalibrated profiles.
- One intensive worker by default. File stability and duplicate checks must survive restart. Errors must be observable and recoverable.
- Restrict media to configured roots; never expose a raw arbitrary-path HTTP endpoint. Remain loopback-only until secure authentication exists.
- DesignSystem/tokens.json is the token source. Run python3 Scripts/generate-tokens.py after changing it. Use original identity, licensed fonts, actual imported thumbnails.
- Run one build/test command at a time with `-jobs 2` and a shared `.build/xcode` DerivedData directory. Do not run media analysis or imports during builds. Use `python3 Scripts/xcode.py` for a bounded, serialized build.
- Build/test Highlighter.xcodeproj with the Server scheme. Build the WebUI with pnpm install --frozen-lockfile and pnpm build before building the Highlighter menu bar app. Build MediaAnalyzer independently. Check token generation with --check. Run Scripts/smoke-test.py against a local server when changing import/streaming.
- Tests should cover real contracts and failures, not merely mirror implementation. Use generated synthetic media only as clearly labeled integration fixtures.
- Update roadmap checkboxes and document gaps. Do not present placeholder modules as implemented features.
