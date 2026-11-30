#!/bin/bash
# Writes the Homebrew cask bump for a release, so the tap update isn't hand-edited:
#   scripts/make_cask_bump.sh [version] [dmg | dmg.sha256]
#
# Defaults: VERSION file, dist/Omega-Journal-<version>.dmg.sha256 (or the .dmg itself).
# Output: dist/homebrew/omega-journal.rb (the whole cask, from
# packaging/homebrew/omega-journal.rb.template) and the version/sha stanza on stdout.
#
# Then, in a checkout of Eplisium/homebrew-tap:
#   cp dist/homebrew/omega-journal.rb Casks/omega-journal.rb
#   brew style --cask Casks/omega-journal.rb
#   brew audit --cask --online --strict eplisium/tap/omega-journal
#   brew fetch --cask eplisium/tap/omega-journal   # verifies the sha against the published DMG
#
# make_release.sh runs this at the end. It reads files only; nothing is pushed.
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OJ_PROJECT_DIR="$PROJECT_DIR"
# shellcheck source=lib/oj-packaging.sh
source "$PROJECT_DIR/scripts/lib/oj-packaging.sh"
# shellcheck source=lib/oj-release.sh
source "$PROJECT_DIR/scripts/lib/oj-release.sh"

VERSION="${1:-$(oj_version)}"
DIST="${OMEGA_JOURNAL_DIST_DIR:-$PROJECT_DIR/dist}"
SOURCE="${2:-$DIST/Omega-Journal-$VERSION.dmg.sha256}"
[ -f "$SOURCE" ] || SOURCE="$DIST/Omega-Journal-$VERSION.dmg"
[ -f "$SOURCE" ] || oj_die "no DMG or .sha256 for $VERSION in $DIST (run scripts/make_release.sh first)"

case "$SOURCE" in
    *.sha256) SHA="$(awk '{print $1; exit}' "$SOURCE")" ;;
    *) SHA="$(shasum -a 256 "$SOURCE" | awk '{print $1}')" ;;
esac

OUT="$DIST/homebrew/omega-journal.rb"
oj_write_cask "$VERSION" "$SHA" "$OUT"
oj_note "Cask written: $OUT"
printf '  version "%s"\n  sha256 "%s"\n' "$VERSION" "$SHA"
