# Moving Highlighter to another Mac

## What to transfer

The `Transfer` folder on the originating Mac contains:

- `Highlighter-source.zip`: the native Xcode project, Swift/React sources, dependency locks, design tokens, licensed fonts, original project brief, roadmap, verification and handoff notes. Excludes Samples, configuration, database, node_modules and build caches.
- `Highlighter-library-state.zip`: an optional, consistent SQLite checkpoint, the six generated thumbnails, the old local configuration, media manifest and recorded analysis/verification results. It does **not** contain original videos.
- `START-HERE.txt`: handoff instructions.
- `SHA256SUMS.txt`: archive checksums; verify with `shasum -a 256 -c SHA256SUMS.txt` from that folder if desired.

Transfer `Samples` separately (six files, 7,056,290,696 bytes, approximately 7.1 GB). Preserve its subfolder names. No source videos were modified. Do not transfer `.build`, WebUI/node_modules or WebUI/dist; regenerate them on the receiving Mac. For current source, use the GitHub repository or a source archive from its Releases page.

## Recommended: source plus fresh library

The current database contains only six sample imports, jobs and favorites; there are no persisted gameplay annotations, highlights or editing decisions yet. Starting with a new library is the simplest migration and avoids path relocation problems. Keep the state archive as a recovery checkpoint.

1. Extract Highlighter-source.zip into `~/Developer`, producing `~/Developer/Highlighter`.
2. Copy Samples into that project folder, or another local location of your choice.
3. Open the project folder and read its README and project documentation.
4. Check the installed build tools. Use Xcode 26.4.1 or later with Swift 6.3 or later, Node.js 22.12+ and pnpm (tested 11.25.0). FFmpeg and FFprobe are optional compatibility fallbacks. Use a standalone Node runtime if an app-bundled runtime rejects the native Rollup dependency. [Build requirements](Deployment.md#build-and-run)
5. Run builds **sequentially**, with the server stopped:

   ```sh
   python3 Scripts/xcode.py Server test
   python3 Scripts/xcode.py MediaAnalyzer build
   cd WebUI
   pnpm install --frozen-lockfile
   pnpm build
   cd ..
   python3 Scripts/xcode.py Highlighter build
   ```

   The wrapper limits Xcode to two jobs, rejects overlapping wrapper invocations and shares `.build/xcode`. It selects the host Mac's native architecture; performance measurements so far apply only to the original M2.

6. Copy Configuration/example.json to Configuration/local.json. Set watchedFolders to the **new absolute Samples path**, retaining `id: "samples"`, `game: "the-finals"` and a suitable player label. Check ffprobePath/ffmpegPath with `command -v`; Homebrew locations can differ between Macs. Keep port 8797 unless it conflicts, and keep host on loopback.
7. Start `.build/xcode/Build/Products/Debug/highlighter-server` from the project root. Allow files to pass the 30-second stability check. New THE FINALS imports queue reel jobs when automatic highlights are enabled. Run `python3 Scripts/smoke-test.py`. Open http://127.0.0.1:8797. To use the macOS menu bar app, run the Highlighter scheme and choose **Open WebUI**. Optional live checks: `node Scripts/check-live-api.mjs`.

Do not start the server or analyze recordings while compiling. Do not reuse old machine-specific runtime executable paths; discover the receiving machine's installed or bundled tools.

## Optional: preserving the existing library

The state archive is a snapshot, not a portable path-migration tool. **Recording source paths are absolute inside SQLite JSON. Changing watchedFolders in configuration alone does not relocate existing recording records.** File size and modification time are also validated before playback.

To restore the state directly, extract it separately and copy its var directory and Configuration/local.json into the project **while both servers are stopped**, preserving the original absolute source paths and file modification times. Keep watched-folder IDs unchanged and adjust executable/storage/WebUI paths as needed. Confirm stream/thumbnail smoke tests before discarding the snapshot.

If usernames, directory paths or timestamps differ, use the recommended fresh-library import. If preserving recording IDs or favorites with changed paths is important, ask the receiving agent to perform an explicit offline relocation using source-media-manifest.json and verified source fingerprints. No relocation utility currently exists; do not blindly edit SQLite paths or weaken source validation.

The original temporary development server was stopped when making this checkpoint. No launchd service was installed, and neither archive contains a working production deployment.
