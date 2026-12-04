# Native macOS deployment

## Build and run

Open `Highlighter.xcodeproj` in Xcode 26+ (Swift 6). Choose Highlighter for the macOS menu bar app, Server for the headless service, or MediaAnalyzer for the independent tool. Xcode manages the Vapor dependency.

From the repository root:

```
python3 Scripts/xcode.py Server build --release
cd WebUI
pnpm install --frozen-lockfile
pnpm build
cd ..
cp Configuration/example.json Configuration/local.json
.build/xcode/Build/Products/Release/highlighter-server
```

Edit the full configuration before starting. Use absolute storage, WebUI and watched-folder paths for deployment. `HIGHLIGHTER_CONFIG` selects another configuration file. No Node runtime is needed after the WebUI build. Copy the executable, WebUI/dist, configuration and font licence to the installation directory. First-run builds may need network access to resolve dependencies; runtime media processing is local.

The server defaults to http://127.0.0.1:8797. A storage lock gives each library directory a single running server.

## Access from another device

In the Mac menu bar, choose **Highlighter → Network Access → Enable Network Access**. Highlighter selects a private IPv4 address and restarts its managed server. Use **Copy Network Link** to share the URL. If the Mac changes networks, choose **Use Current Network Address** for an HTTP listener. The toggle preserves saved certificate settings when access is turned off.

For a checkout or to set up HTTPS access codes, use the Mac's private IPv4 address with the setup script.

```sh
python3 Scripts/setup-phone-access.py --address 192.168.1.50
```

Replace the example address with the Mac's Wi-Fi IP. Restart Highlighter and open the HTTP address from **Highlighter → Network Access** on another machine or phone. The Mac WebUI also shows this address under **Settings → Network access**. The access code is off by default for a newly configured phone listener. Anyone who can reach that address on the private LAN can view the library and use ordinary editing controls.

The setup script prepares a private key, an access code and a certificate profile. Turn on **Highlighter → Network Access → Require Access Code** to switch to HTTPS and require the code. Highlighter restarts its managed server to apply the change. For headless operation, set `phoneAccess.requireAuthentication` in the configuration and restart the server. Then set up your iPhone for HTTPS:

1. Use **Highlighter → Network Access → Show iPhone Setup Profile** on the Mac and AirDrop the revealed profile to your iPhone.
2. Install it in iPhone Settings, then open **General → About → Certificate Trust Settings** and enable trust for the Highlighter certificate you installed. [Apple’s certificate trust instructions](https://support.apple.com/en-us/102390)
3. Open the displayed HTTPS URL in Safari and use **Copy Access Code** in the Mac menu to retrieve the code. A session ends after 12 hours, on sign-out, or on server restart.

Keep the listener on your trusted LAN. If the Mac's IP changes, run setup with `--renew`. In access-code mode, also install the replacement profile after an IP change or after the 90-day certificate expires. Remove the previous profile in iPhone Settings. Run `python3 Scripts/setup-phone-access.py --disable` and restart Highlighter to turn off the listener. Phone access also accepts a locally configured, phone-trusted server certificate and private key. Run `python3 Scripts/check-phone-access.py` to check the running setup from the Mac.

For an installed app on a trusted private LAN, open the actual configuration using the Highlighter menu and add a top-level entry such as `"phoneAccess": {"address": "192.168.1.50", "port": 8798, "requireAuthentication": false}`. Keep `host` set to `127.0.0.1` and use a different port for the LAN listener. Restart the server and open the exact address shown in the menu. If it works on the server but not from another device, check that their networks can reach one another and that the Mac firewall permits the server. Use the configured IP in the URL, since the listener checks the request host.

Originals are referenced in place. Configure the final reel folder in **Settings → Clip destination**. Saving retries use the retained MP4 in the app storage directory. Ensure the configured paths are readable/writable by the service account and SMB shares are mounted before ingestion. Missing roots appear as scan errors and are retried by reconciliation. MP4/MOV with native-compatible codecs play directly; unsupported containers can be indexed and thumbnailed by FFmpeg but may require a local player until proxy generation is implemented.

## Watching a gameplay share

Mount the SMB share and add its absolute recording-directory path to `watchedFolders`, using game `the-finals`. Keep the mount available to the server account. Reconciliation discovers new files and checks stability before importing them. With `automaticHighlights` enabled, a successful THE FINALS import queues analysis and export. The **Highlights** page shows results, and **Activity** shows queued, running and failed jobs.

## Menu bar app

Build the WebUI first, then run `python3 Scripts/xcode.py Highlighter build --release`. The app embeds the server executable and production WebUI. Launch the resulting `.build/xcode/Build/Products/Release/Highlighter.app` from Finder. The H icon shows the server state and opens the WebUI, configuration and managed server log.

A standalone launch creates `~/Library/Application Support/Highlighter/Configuration.json` and stores the database, thumbnails and `server.log` under its `Library` directory. Use **Open Configuration** to add watched folders and restart with the menu's **Stop Server** and **Start Server** actions. Relative storage paths resolve from that Application Support directory.

The Xcode scheme runs from the project directory and uses `Configuration/local.json` when present. An explicit `HIGHLIGHTER_CONFIG` takes precedence and retains the launch working directory for relative paths. App-managed processes serve the bundled WebUI using the `HIGHLIGHTER_WEB_ROOT` override.

The app starts the server on launch. It recognizes a Highlighter server already running at the configured address. Stop and Quit signal only the process launched by the app. Quit waits for that server's graceful shutdown. Use launchd for unattended operation.

## launchd and headless operation

`Configuration/local.highlighter.server.plist` is a template, not an installed service. Replace all __INSTALL__, __CONFIG__, __USER__ and __LOGS__ values with absolute paths. No service is installed or enabled automatically.

For development or a per-user background domain, omit UserName from the template and bootstrap it with `launchctl bootstrap user/$(id -u) /absolute/path/to/plist`. This does not require a graphical app to be open, but availability of the user domain and mounts depends on macOS login/boot configuration.

For unattended boot without any user login, an administrator can install a properly owned LaunchDaemon in /Library/LaunchDaemons using the template's UserName to run the server as an ordinary account. The server itself never needs root. A LaunchAgent installed only under ~/Library/LaunchAgents normally starts at login and does not by itself meet unattended boot requirements. Encrypted-volume unlock and SMB credentials/mounts must be provided by the host's deployment configuration.

Send SIGTERM for graceful Vapor shutdown; scanning tasks stop and active work is cancelled at the next stage boundary. AVFoundation/FFmpeg operations are allowed to reach that boundary rather than destroying partial sources. Running jobs left by an unexpected stop requeue on restart. Logs go to launchd stdout/stderr paths; rotate them with the host's normal log management.

## Backup and restore

Stop the server, then copy the complete configured storage directory and configuration. Keep watched source footage backed up separately: the database only contains references. For a live SQLite backup use the sqlite3 `.backup` command; do not copy a live database without its WAL state. Restore while stopped and preserve absolute source paths. Recording paths are also stored in SQLite JSON; changing configuration roots alone does not relocate existing records. If paths differ, re-import into a fresh library or perform an explicitly validated offline relocation. See Migration.md. Unsupported future schema versions fail closed. Database migrations are transactional. Thumbnail files can be regenerated by retrying jobs after restoring a consistent database.

Automatic retention deletion, compression, managed moves/copies and proxy/export cleanup are intentionally absent in Phase 1. No source deletion API exists. Never manually remove a source that virtual highlights will depend on.
