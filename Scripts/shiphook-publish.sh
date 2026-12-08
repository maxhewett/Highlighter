#!/bin/bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd -P)"
artifact="${SHIPHOOK_ARTIFACT_PATH:?Run this from Highlighter's ShipHook publish step.}"
publisher="${SHIPHOOK_BUNDLED_PUBLISH_SCRIPT:?ShipHook's bundled publisher is required.}"
version="${SHIPHOOK_VERSION:?ShipHook did not resolve a release version.}"
feed="${SHIPHOOK_STABLE_APPCAST_URL:?Configure the stable appcast URL in ShipHook.}"
notes="${SHIPHOOK_RELEASE_NOTES_PATH:?ShipHook did not resolve the release notes.}"
plist="$artifact/Contents/Info.plist"

fail() {
    printf '%s\n' "$1" >&2
    exit 1
}

plist_value() {
    /usr/bin/plutil -extract "$1" raw -o - "$plist"
}

[[ -f "$plist" ]] || fail "The ShipHook artifact must be the archived Highlighter.app."
[[ "${SHIPHOOK_GITHUB_ONLY_RELEASE:-0}" != 1 ]] || fail "Enable Sparkle publishing for this ShipHook project."
[[ "$(plist_value CFBundleIdentifier)" == com.maxhewett.highlighter ]] || fail "Expected the Highlighter bundle ID."
[[ "$(plist_value CFBundleShortVersionString)" == "$version" ]] || fail "The archive version does not match the ShipHook release."
[[ "$feed" == https://* && "$(plist_value SUFeedURL)" == "$feed" ]] || fail "The app's HTTPS feed must match the stable ShipHook appcast URL."
[[ -d "$artifact/Contents/Frameworks/Sparkle.framework" ]] || fail "The archive is missing Sparkle.framework."

/usr/bin/codesign --verify --deep --strict "$artifact"
signing="$(/usr/bin/codesign -dv --verbose=2 "$artifact" 2>&1)"
[[ "$signing" == *'Authority=Developer ID Application:'* ]] || fail "Use a Developer ID Application signature for the ShipHook build."
/usr/bin/xcrun stapler validate "$artifact"

generate_appcast="${SPARKLE_GENERATE_APPCAST:-$root/.shiphook/derived-data/${SHIPHOOK_REPO_ID:?ShipHook did not supply its project ID.}/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_appcast}"
[[ -x "$generate_appcast" ]] || fail "Set SPARKLE_GENERATE_APPCAST to the build Mac's Sparkle appcast generator."
account="${SPARKLE_KEYCHAIN_ACCOUNT:-ed25519}"
export SPARKLE_GENERATE_APPCAST="$generate_appcast" SPARKLE_KEYCHAIN_ACCOUNT="$account"
unset SPARKLE_PRIVATE_KEY_PATH
export SHIPHOOK_PINNED_RELEASE=1

channel="${SHIPHOOK_RELEASE_CHANNEL:-stable}"
case "$channel" in
    stable) filename="Highlighter-$version.zip" ;;
    beta) filename="Highlighter-$version-beta.zip" ;;
    *) fail "Unsupported ShipHook release channel: $channel" ;;
esac

stage="$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/highlighter-release.XXXXXX")"
trap '/bin/rm -rf "$stage"' EXIT
archive="$stage/$filename"
/usr/bin/ditto -c -k --sequesterRsrc --keepParent "$artifact" "$archive"
"$generate_appcast" --account "$account" "$stage"
python3 - "$stage/appcast.xml" "$archive" <<'PY'
import base64
from pathlib import Path
import sys
from urllib.parse import unquote, urlsplit
from xml.etree import ElementTree

feed, archive = map(Path, sys.argv[1:])
signature_key = '{http://www.andymatuschak.org/xml-namespaces/sparkle}edSignature'
for enclosure in ElementTree.parse(feed).iter('enclosure'):
    name = Path(unquote(urlsplit(enclosure.get('url', '')).path)).name
    if name != archive.name or enclosure.get('length') != str(archive.stat().st_size):
        continue
    try:
        if len(base64.b64decode(enclosure.get(signature_key, ''), validate=True)) == 64:
            break
    except ValueError:
        pass
else:
    sys.exit('Sparkle did not sign the update ZIP. Check the signing key and the app’s SUPublicEDKey.')
PY

# ShipHook copies the notes into Pages, which may also be where their source lives.
/bin/cp "$notes" "$stage/release-notes.html"

/bin/bash "$publisher" \
    --version "$version" \
    --artifact "$archive" \
    --app-name Highlighter \
    --repo-owner "${SHIPHOOK_GITHUB_OWNER:?}" \
    --repo-name "${SHIPHOOK_GITHUB_REPO:?}" \
    --channel "$channel" \
    --release-notes "$stage/release-notes.html" \
    --docs-dir "$root/docs" \
    --releases-dir "$root/release-artifacts" \
    --working-dir "$root"
