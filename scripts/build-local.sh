#!/bin/bash
# Build the fork on an arm64 Mac with Apple's Command Line Tools.
# Usage: scripts/build-local.sh [/path/to/CodeIsland.app]
# Fork tests on CLT: CODEISLAND_CLT_TESTS_ONLY=1 swift test -c release
set -euo pipefail
cd "$(dirname "$0")/.."
export CODEISLAND_ICON_SOURCE_APP="${1:-/Applications/CodeIsland.app}"
export SIGN_ID=-
bash build.sh
codesign --verify --deep --strict .build/release/CodeIsland.app
