#!/bin/bash
# Builds ClaudeDive, puts it in Applications and opens it.
set -euo pipefail
cd "$(dirname "$0")/.."
scripts/build.sh
osascript -e 'if application id "local.claudedive.app" is running then tell application id "local.claudedive.app" to quit' 2>/dev/null || true
sleep 1
ditto build/ClaudeDive.app /Applications/ClaudeDive.app
open /Applications/ClaudeDive.app
echo "Installed /Applications/ClaudeDive.app"
