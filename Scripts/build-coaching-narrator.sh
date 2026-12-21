#!/bin/bash
set -euo pipefail

# Kokoro's Core ML implementation supports Apple Silicon. Keep its package graph
# separate from the server's WebAuthn/CBOR dependencies.
if [[ "$(uname -m)" != arm64 ]]; then
  exit 0
fi

package="$SRCROOT/Tools/CoachingNarrator"
scratch="$SRCROOT/.build/coaching-narrator-build"
args=(--package-path "$package" --scratch-path "$scratch" --configuration release --jobs 2 --force-resolved-versions)
/usr/bin/xcrun swift build "${args[@]}" --product highlighter-narrator
products="$(/usr/bin/xcrun swift build "${args[@]}" --show-bin-path)"
destination="$TARGET_BUILD_DIR/$WRAPPER_NAME/Contents/Helpers/CoachingNarrator"
/bin/mkdir -p "$destination"
/bin/cp "$products/highlighter-narrator" "$destination/highlighter-narrator"
for bundle in KokoroCoreML_KokoroCoreML.bundle swift-bart-g2p_BARTG2P.bundle; do
  /usr/bin/ditto "$products/$bundle" "$destination/$bundle"
done
if [[ "${CODE_SIGNING_ALLOWED:-NO}" == YES && -n "${EXPANDED_CODE_SIGN_IDENTITY:-}" ]]; then
  signing=(--force --sign "$EXPANDED_CODE_SIGN_IDENTITY")
  if [[ "${CONFIGURATION:-Debug}" == Release && "$EXPANDED_CODE_SIGN_IDENTITY" != - ]]; then
    signing+=(--options runtime --timestamp)
  fi
  /usr/bin/codesign "${signing[@]}" "$destination/highlighter-narrator"
fi
