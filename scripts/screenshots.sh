#!/bin/bash
# Takes the help-doc screenshots from a demo catalogue (see scripts/make-demo.sh) into docs/images.
#   scripts/screenshots.sh <scratch folder used with make-demo.sh>
# Only ever captures Ase's own window.
set -euo pipefail
ROOT="${1:?usage: scripts/screenshots.sh <demo folder>}"
cd "$(dirname "$0")/.."
BIN="build/Ase.app/Contents/MacOS/Ase"
mkdir -p docs/images
# Start every shot from the default window size.
defaults delete com.wulfecompany.ase "NSWindow Frame main-AppWindow-1" 2>/dev/null || true
shoot() { # shoot <name> <screen> [extra env...]
  local name="$1" screen="$2"; shift 2
  env ASE_DATA_DIR="$ROOT/data" ASE_DEMO_SCREEN="$screen" ASE_DEMO_DRIVES="$ROOT/drives" "$@" \
    "$BIN" -NSQuitAlwaysKeepsWindows NO >/dev/null 2>&1 &
  local pid=$!
  sleep 5
  local wid
  wid=$(swift scripts/window-id.swift "$pid")
  screencapture -o -x -l "$wid" "docs/images/$name.png"
  kill "$pid"; wait "$pid" 2>/dev/null || true
  echo "docs/images/$name.png"
}
shoot search search ASE_DEMO_SEARCH="harbour"
shoot search-list search ASE_DEMO_SEARCH="kestrel" ASE_DEMO_LIST=1
shoot drive drive
shoot browse browse ASE_DEMO_FOLDER="Clients/Harbour Coffee/2025 Summer Campaign/Stills"
shoot card-check card ASE_DEMO_CARD="$ROOT/card"
