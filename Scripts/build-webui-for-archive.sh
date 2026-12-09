#!/bin/bash
set -euo pipefail

export PATH="${PATH:-/usr/bin:/bin}:/opt/homebrew/bin:/usr/local/bin"
root="$(cd "$(dirname "$0")/.." && pwd -P)"

if ! command -v node >/dev/null 2>&1 || ! command -v pnpm >/dev/null 2>&1; then
    release_tools="${HIGHLIGHTER_RELEASE_TOOLS_DIR:-$HOME/Library/Application Support/ShipHook/Toolchains/Highlighter}"
    web_bin="$release_tools/node24-pnpm11/bin"
    if [[ ! -x "$web_bin/node" || ! -x "$web_bin/pnpm" ]]; then
        printf '%s\n' 'error: Highlighter needs Node.js and pnpm to build the WebUI. Install both on the build Mac or add their bin directory to PATH.' >&2
        exit 127
    fi
    export PATH="$web_bin:$PATH"
    printf 'Using Node.js and pnpm from %s\n' "$web_bin"
fi

cd "$root/WebUI"
pnpm --store-dir "$root/.build/pnpm-store" --config.update-check=false install --frozen-lockfile
pnpm build
