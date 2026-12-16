#!/bin/bash
# Takes the help-doc screenshots from a demo catalogue (see scripts/make-demo.sh) into docs/images.
#   scripts/screenshots.sh <scratch folder used with make-demo.sh>
# Only ever captures Ase's own window.
set -euo pipefail
ROOT="${1:?usage: scripts/screenshots.sh <demo folder>}"
cd "$(dirname "$0")/.."
mkdir -p docs/images
# Start every shot from the default window size.
defaults delete com.wulfecompany.ase "NSWindow Frame main-AppWindow-1" 2>/dev/null || true
shoot() { # shoot <name> <screen> [extra env...]
  local name="$1" screen="$2"; shift 2
  local envs=(--env ASE_DATA_DIR="$ROOT/data" --env ASE_DEMO_SCREEN="$screen" --env ASE_DEMO_DRIVES="$ROOT/drives")
  for e in "$@"; do envs+=(--env "$e"); done
  # -g: open in the background so Ase never takes the keyboard from whatever you're typing in.
  open -g -n "${envs[@]}" build/Ase.app --args -NSQuitAlwaysKeepsWindows NO
  sleep 5
  local pid wid
  pid=$(pgrep -n -f "$PWD/build/Ase.app/Contents/MacOS/Ase")
  wid=$(swift scripts/window-id.swift "$pid")
  screencapture -o -x -l "$wid" "docs/images/$name.png"
  kill "$pid"; sleep 1
  echo "docs/images/$name.png"
}
shoot overview overview
shoot search search ASE_DEMO_SEARCH="harbour"
shoot search-list search ASE_DEMO_SEARCH="kestrel" ASE_DEMO_LIST=1
shoot drive drive
shoot browse browse ASE_DEMO_FOLDER="Clients/Harbour Coffee/2025 Summer Campaign/Stills"
shoot card-check card ASE_DEMO_CARD="$ROOT/card"
