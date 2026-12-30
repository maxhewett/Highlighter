#!/bin/bash
set -euo pipefail

# The voice models are tested on Apple Silicon only. A separate package keeps
# SpeakerKit out of the server's dependency graph.
if [[ "$(uname -m)" != arm64 ]]; then
  exit 0
fi

package="$SRCROOT/Tools/VoiceFinder"
scratch="$SRCROOT/.build/voice-finder-build"
args=(--package-path "$package" --scratch-path "$scratch" --configuration release --jobs 2 --force-resolved-versions)
/usr/bin/xcrun swift build "${args[@]}" --product highlighter-voices
products="$(/usr/bin/xcrun swift build "${args[@]}" --show-bin-path)"
destination="$TARGET_BUILD_DIR/$WRAPPER_NAME/Contents/Helpers/VoiceFinder"
/bin/mkdir -p "$destination"
/bin/cp "$products/highlighter-voices" "$destination/highlighter-voices"
if [[ "${CODE_SIGNING_ALLOWED:-NO}" == YES && -n "${EXPANDED_CODE_SIGN_IDENTITY:-}" ]]; then
  signing=(--force --sign "$EXPANDED_CODE_SIGN_IDENTITY")
  if [[ "${CONFIGURATION:-Debug}" == Release && "$EXPANDED_CODE_SIGN_IDENTITY" != - ]]; then
    signing+=(--options runtime)
    if [[ "${EXPANDED_CODE_SIGN_IDENTITY_NAME:-}" == "Developer ID Application:"* ]]; then
      signing+=(--timestamp)
    fi
  fi
  /usr/bin/codesign "${signing[@]}" "$destination/highlighter-voices"
fi
