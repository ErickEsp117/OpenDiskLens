#!/bin/bash
# Regenerate the README screenshots in docs/screenshots/.
#
# These are real composited pixels of the app's own window, not a re-render: the
# app captures itself through the window server (see Diagnostics.captureWindow).
# An app capturing its OWN window needs no Screen Recording grant, which is why
# this works unattended.
#
# One run per pane, because the pane is chosen at startup from the environment
# and the capture fires once, right after the scan completes.
#
# PRIVACY: the "Biggest Files" pane prints real filenames and their paths. Run
# against $HOME and it will happily photograph chat databases, personal photos
# and documents into a picture that then lives forever in a public git history.
# It is pointed at /Applications here for that reason.
#
# The Explorer pane still scans $HOME, because a real home-folder breakdown is
# the whole point of that screenshot. Its breadcrumb shows the account name —
# check the committed image and redact it if yours is identifying.
#
# Review every regenerated image before committing it.
#
# Usage:  make screenshots        (or)  ./scripts/capture-screenshots.sh [pane ...]
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP="$ROOT_DIR/build/OpenDiskLens.app/Contents/MacOS/OpenDiskLens"
OUT="$ROOT_DIR/docs/screenshots"

PANES=("$@")
[[ ${#PANES[@]} -eq 0 ]] && PANES=(explorer biggest kind apps)

if [[ ! -x "$APP" ]]; then
  echo "error: $APP not found — run 'make bundle' first" >&2
  exit 1
fi

# Per-pane configuration. A case statement rather than an associative array,
# because macOS still ships bash 3.2 and `declare -A` does not exist there.
pane_root() {
  case "$1" in
    # /Applications rather than a home folder: this pane prints real filenames,
    # and app bundles are the one large-file population that is identical on
    # every Mac and personal to nobody. ~/Downloads was tried first and still
    # leaked coursework and personal documents into the committed image.
    biggest) echo "/Applications" ;;
    *)       echo "$HOME" ;;
  esac
}

pane_delay() {
  case "$1" in
    # The Applications pane builds its inventory AFTER the scan finishes, so a
    # 2 s capture catches the "Reading applications…" spinner.
    apps) echo 15 ;;
    *)    echo 3 ;;
  esac
}

mkdir -p "$OUT"

# Where the app writes its diagnostics — must track Diagnostics.outputDirectory.
# It is the temp directory on purpose: a disk-cleaning tool that drops stray
# files into the folder it asks you to tidy shows up in its own scan results.
DIAG_DIR="${TMPDIR:-/tmp}"
DIAG_DIR="${DIAG_DIR%/}"
SHOT="$DIAG_DIR/opendisklens-window.png"

for pane in "${PANES[@]}"; do
  root="${OPENDISKLENS_DIAG_ROOT:-$(pane_root "$pane")}"
  delay="${OPENDISKLENS_DIAG_DELAY:-$(pane_delay "$pane")}"
  echo "=== $pane  (root: $root, delay: ${delay}s) ==="
  rm -f "$DIAG_DIR"/opendisklens-window*.png

  OPENDISKLENS_DIAG=1 \
  OPENDISKLENS_DIAG_PANE="$pane" \
  OPENDISKLENS_DIAG_ROOT="$root" \
  OPENDISKLENS_DIAG_DELAY="$delay" \
    "$APP" >/dev/null 2>&1 &
  pid=$!

  # A full $HOME walk is ~17 s here; the capture fires `delay` seconds after it
  # completes. Poll rather than sleeping a fixed amount, so a fast machine is
  # not punished and a slow one is not truncated.
  captured=""
  for _ in $(seq 1 180); do
    if [[ -f "$SHOT" ]]; then captured=1; break; fi
    kill -0 "$pid" 2>/dev/null || break      # app died — stop waiting
    sleep 1
  done

  if [[ -n "$captured" ]]; then
    sleep 1                                   # let the PNG write settle
    cp "$SHOT" "$OUT/$pane.png"
    # A sheet is its own window and lands in -1, -2, ... — keep them too.
    for extra in "$DIAG_DIR"/opendisklens-window-*.png; do
      [[ -e "$extra" ]] || continue
      cp "$extra" "$OUT/$pane-$(basename "$extra" .png | sed 's/.*-//').png"
    done
    echo "  wrote $OUT/$pane.png"
  else
    echo "  FAILED — no capture produced (looked in $SHOT)" >&2
  fi

  kill "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true
done

rm -f "$DIAG_DIR"/opendisklens-window*.png "$DIAG_DIR"/opendisklens-diag.txt \
      "$DIAG_DIR"/opendisklens-geo.txt
echo
echo "screenshots in $OUT:"
ls -la "$OUT"
echo
echo "Review each image for private filenames before committing."
