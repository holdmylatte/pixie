#!/bin/sh
# Runs the node tests (README.md). The first run makes the venv and fetches
# Chromium, all inside this directory, unless VENV / PLAYWRIGHT_BROWSERS_PATH
# point at existing ones (e.g. freenet-coin's nodetests). Arguments go to pytest:
#   ./run.sh                     every task (PX-03, PX-01, PX-02, PX-04, PX-06, PX-07)
#   ./run.sh test_px02_albums.py one of them
#   HEADED=1 ./run.sh            watch the browser
set -e
# VENV and PLAYWRIGHT_BROWSERS_PATH may be relative to where this is run from
abs() { case "$1" in /*) printf %s "$1" ;; *) printf %s "$PWD/$1" ;; esac; }
[ -n "${VENV:-}" ] && VENV="$(abs "$VENV")"
[ -n "${PLAYWRIGHT_BROWSERS_PATH:-}" ] && PLAYWRIGHT_BROWSERS_PATH="$(abs "$PLAYWRIGHT_BROWSERS_PATH")"
cd "$(dirname "$0")"
PYTHON="${PYTHON:-python3}"
VENV="${VENV:-$PWD/.venv}"
export PLAYWRIGHT_BROWSERS_PATH="${PLAYWRIGHT_BROWSERS_PATH:-$PWD/.browsers}"
if [ ! -x "$VENV/bin/python" ]; then
  "$PYTHON" -m venv "$VENV"
  "$VENV/bin/pip" install -q --upgrade pip
  "$VENV/bin/pip" install -q -r requirements.txt
fi
[ -d "$PLAYWRIGHT_BROWSERS_PATH" ] || "$VENV/bin/playwright" install chromium
# keep the Mac awake for the run (idle sleep resets every page's connection to the node)
command -v caffeinate >/dev/null && { caffeinate -i -w $$ & }
"$VENV/bin/python" -m pytest "$@"
