# Native macOS deployment

## Build and run

Open `Highlighter.xcodeproj` with Xcode 26.4.1 or later. The pinned WebAuthn and CBOR packages require Swift 6.3 or later. Choose Highlighter for the macOS menu bar app, Server for the headless service, or MediaAnalyzer for the independent tool. [Xcode and macOS compatibility](https://developer.apple.com/xcode/system-requirements/)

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

## ShipHook and Sparkle updates

Starting with 1.0.12, automatic downloads and installation default to on. Highlighter waits for its server's processing jobs and Discord uploads to clear before installing and relaunching. Version 1.0.13 checks hourly by default. Older releases use Sparkle’s daily check interval. Use **Check for Updates…** for an immediate check from the menu bar. For a headless launchd installation, continue replacing the server executable and WebUI together. [Sparkle update settings](https://sparkle-project.org/documentation/customization/)

Set up an Xcode Archive project in ShipHook with the following values. The Highlighter archive phase uses Node and pnpm to install the locked WebUI dependencies and build the assets. It looks on PATH and in `~/Library/Application Support/ShipHook/Toolchains/Highlighter/node24-pnpm11/bin`. Set `HIGHLIGHTER_RELEASE_TOOLS_DIR` to override the parent `Highlighter` tools directory.

On the build Mac, check `xcrun swift --version` with the Xcode installation ShipHook uses. Xcode 26.3 ships Swift 6.2 and cannot resolve the passkey packages. Xcode 26.4.1 requires macOS Tahoe 26.2 or later. If several Xcode versions are installed, set the Highlighter project's `DEVELOPER_DIR` to the compatible Xcode's `Contents/Developer` directory. [Xcode and macOS compatibility](https://developer.apple.com/xcode/system-requirements/)

After updating Xcode, finish its first-launch setup on the build Mac. A pending Xcode licence can cause ShipHook to report `main` as an invalid Git branch. Run `sudo xcodebuild -license` to review the agreement. Once setup is complete, `/usr/bin/git check-ref-format refs/heads/main` should exit successfully without output.

| ShipHook field | Value |
|---|---|
| Repository branch and feed branch | `maxhewett/Highlighter`, with both branches set to `main` |
| Release mode | Automated, with release version checks enabled |
| Build | `Highlighter.xcodeproj`, scheme `Highlighter`, configuration `Release` |
| Archive path | `<checkout>/.shiphook/Highlighter.xcarchive` |
| Artifact path | `<checkout>/.shiphook/Highlighter.xcarchive/Products/Applications/Highlighter.app` |
| Appcast | `https://maxhewett.github.io/Highlighter/appcast.xml` |
| Publish command | ShipHook’s default bundled Sparkle publisher |
| Signing and notarization | Manual signing with a Developer ID Application identity for `com.maxhewett.highlighter` and a notarization profile in the build user's Keychain |

Leave the optional bundle ID override empty. Use ShipHook's Sparkle publishing mode with an authenticated GitHub CLI on the build Mac.

The production Highlighter app embeds the same Sparkle public key as ShipHook and AirPrint Relay. ShipHook’s bundled publisher uses the build user’s existing `ed25519` Keychain account to sign the update ZIP. If you move the runner to another Mac, provision the same key using Sparkle’s key transfer workflow. [Sparkle signing and key management](https://sparkle-project.org/documentation/#3-securing-updates)

ShipHook publishes the ZIP to GitHub Releases and commits `docs/appcast.xml` and the release notes to the repository. Enable GitHub Pages from `main` and `/docs` to serve the feed. Advance `MARKETING_VERSION` and the numeric `CURRENT_PROJECT_VERSION` before each stable release. Use the same marketing version for `HighlighterVersion.current` in `Sources/SharedModels/Models.swift`.

To inspect an archive locally, run `python3 Scripts/xcode.py Highlighter archive --sign`. The app is in `.build/xcode/Highlighter.xcarchive/Products/Applications/Highlighter.app`. ShipHook's release sequence supplies the Developer ID signature, notarization and publication.

## Access from another device

Open **Settings → Network access** and copy an address shown there. The menu bar app enables private network access unless you turn it off. Headless deployments can enable access from the local WebUI. Networks only need a route to the selected address; devices can be on different subnets. If the link works on the server but fails on another device, check routing and the Mac firewall.

**Trusted network · full access** provides the same settings from any device that can reach the listener from a private network. Choose **Trusted network · limited settings** to restrict administration. Automatic address selection exposes the Mac's private IPv4 interfaces. Leave the main listener's `host` set to `127.0.0.1` and use a separate port for network access. Network changes apply from the WebUI.

For a hostname served through Cloudflare Tunnel or a reverse proxy on the host Mac, keep the local IPv4 field on **Automatic** and enter the domain under **HTTPS hostname**. Configure the proxy to use `http://127.0.0.1:8798` (or the configured network port), preserve the public Host header, and set `X-Forwarded-Proto: https` when it terminates HTTPS. Use the proxy's trusted HTTPS certificate on that domain. The hostname requires a Highlighter session independently of the LAN access mode. Open **Network Access → Manage Passkey Accounts** on the Mac to create invitations for that hostname.

For HTTPS with an access code, first prepare the certificate, private key and access code for the server's private IPv4 address:

```sh
python3 Scripts/setup-phone-access.py --address 192.168.1.50
```

Restart after provisioning the certificate files. Then choose **HTTPS with access code** in **Settings → Network access**. Use the address in the certificate. For iPhone, choose **Highlighter → Network Access → Show iPhone Setup Profile**, install the profile on the phone and enable trust in **Settings → General → About → Certificate Trust Settings**. [Apple’s certificate trust instructions](https://support.apple.com/en-us/102390)

For an IP change or certificate renewal, run the setup script with `--renew` and install the replacement profile. A phone-trusted server certificate and private key can also be configured. Run `python3 Scripts/check-phone-access.py` to check the running setup from the Mac.

For passkeys, provision the certificate with `--hostname` and a DNS name the clients can resolve, such as `your-mac.local` on the same LAN. Keep using that hostname for passkeys. In the Mac menu under **Network Access**, use **Show iPhone Setup Profile** to locate the profile and transfer it to the devices you want to trust your private HTTPS certificate. Switch to **HTTPS with sign-in** in **Settings → Network access**. Use **Manage Passkey Accounts** in the menu bar to choose a role and copy a one-time invitation. Passkey enrollment happens in the browser on the recipient’s device. [WebAuthn relying-party identifiers](https://www.w3.org/TR/webauthn-3/)

Originals are referenced in place. Configure the final reel folder in **Settings → Clip destination**. Saving retries use the retained MP4 in the app storage directory. Ensure the configured paths are readable/writable by the service account and SMB shares are mounted before ingestion. Missing roots appear as scan errors and are retried by reconciliation. MP4/MOV with native-compatible codecs play directly; unsupported containers can be indexed and thumbnailed by FFmpeg but may require a local player until proxy generation is implemented.

## Watching a gameplay share

Mount the SMB share and add its absolute recording-directory path to `watchedFolders`, using game `the-finals`. Keep the mount available to the server account. Reconciliation discovers new files and checks stability before importing them. With `automaticHighlights` enabled, a successful THE FINALS import queues analysis and export. The **Highlights** page shows results, and **Activity** shows queued, running and failed jobs.

## Menu bar app

Build the WebUI first, then run `python3 Scripts/xcode.py Highlighter build --release --sign`. The app target uses Xcode automatic signing with bundle ID `com.maxhewett.highlighter` and the Max Hewett development team. The build requires a usable Apple Development signing identity. Omit `--sign` for local builds without team signing. The app embeds the server executable and production WebUI. Launch the resulting `.build/xcode/Build/Products/Release/Highlighter.app` from Finder. The H icon shows the server state and opens the WebUI, configuration and managed server log.

A standalone launch creates `~/Library/Application Support/Highlighter/Configuration.json` and stores the database, thumbnails and `server.log` under its `Library` directory. Use **Open Configuration** to add watched folders and restart with the menu's **Stop Server** and **Start Server** actions. Relative storage paths resolve from that Application Support directory.

The Xcode scheme runs from the project directory and uses `Configuration/local.json` when present. An explicit `HIGHLIGHTER_CONFIG` takes precedence and retains the launch working directory for relative paths. App-managed processes serve the bundled WebUI using the `HIGHLIGHTER_WEB_ROOT` override.

The app starts the server on launch. It recognizes a Highlighter server already running at the configured address. Stop and Quit signal only the process launched by the app. Quit waits for that server's graceful shutdown. Use launchd for unattended operation.

When upgrading from 1.0.4 to the `com.maxhewett.highlighter` bundle, macOS may ask for Network Volumes access the first time the new app opens a recording on a mounted share. Approve that prompt in the server's desktop session. The WebUI can start while macOS is waiting for a response, so verify playback from the share after the upgrade.

## launchd and headless operation

`Configuration/local.highlighter.server.plist` is a template, not an installed service. Replace all __INSTALL__, __CONFIG__, __USER__ and __LOGS__ values with absolute paths. No service is installed or enabled automatically.

For development or a per-user background domain, omit UserName from the template and bootstrap it with `launchctl bootstrap user/$(id -u) /absolute/path/to/plist`. This does not require a graphical app to be open, but availability of the user domain and mounts depends on macOS login/boot configuration.

For unattended boot without any user login, an administrator can install a properly owned LaunchDaemon in /Library/LaunchDaemons using the template's UserName to run the server as an ordinary account. The server itself never needs root. A LaunchAgent installed only under ~/Library/LaunchAgents normally starts at login and does not by itself meet unattended boot requirements. Encrypted-volume unlock and SMB credentials/mounts must be provided by the host's deployment configuration.

Send SIGTERM for graceful Vapor shutdown; scanning tasks stop and active work is cancelled at the next stage boundary. AVFoundation/FFmpeg operations are allowed to reach that boundary rather than destroying partial sources. Running jobs left by an unexpected stop requeue on restart. Logs go to launchd stdout/stderr paths; rotate them with the host's normal log management.

## Troubleshooting the parent and children

Open **Activity → Troubleshoot** on the parent to see the worker, queue, folder status, and recent logs for each paired Mac. Use **Download support report** to share the redacted JSON with an agent. Open a child's recording in **Library** to watch it, follow the current job, view its logs, or cancel and retry on the child.

An agent with access to the parent Mac can read the same report from its loopback listener. SSH uses the agent’s existing Mac login and the parent’s existing pairings.

```sh
python3 Scripts/troubleshoot.py
python3 Scripts/troubleshoot.py --ssh operator@parent-mac
python3 Scripts/troubleshoot.py --ssh operator@parent-mac --child CHILD_UUID --recording RECORDING_UUID
```

The full-access JSON endpoints are `GET /api/v1/troubleshooting` for the overview and `GET /api/v1/instances/{childID}/recordings/{recordingID}` for a recording. The report identifies the actual worker job and the time its progress last changed. Compare two snapshots to see how progress is moving. Child connection failures appear beside that child’s name. Both Macs need the release with paired playback and troubleshooting endpoints.

## Backup and restore

Stop the server, then copy the complete configured storage directory and configuration. Keep watched source footage backed up separately: the database only contains references. For a live SQLite backup use the sqlite3 `.backup` command; do not copy a live database without its WAL state. Restore while stopped and preserve absolute source paths. Recording paths are also stored in SQLite JSON; changing configuration roots alone does not relocate existing records. If paths differ, re-import into a fresh library or perform an explicitly validated offline relocation. See Migration.md. Unsupported future schema versions fail closed. Database migrations are transactional. Thumbnail files can be regenerated by retrying jobs after restoring a consistent database.

Automatic retention deletion, compression, managed moves/copies and proxy/export cleanup are intentionally absent in Phase 1. No source deletion API exists. Never manually remove a source that virtual highlights will depend on.
