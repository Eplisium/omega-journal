#!/bin/bash
# Builds the direct-download DMG (GitHub Releases): scripts/make_release.sh [--preflight-only] [version]
#
# Preflight first (scripts/lib/oj-release.sh): clean tree, on main, HEAD == origin/main,
# tag v<version> not taken, VERSION matches, CI green for HEAD. --preflight-only stops
# after the checks; OMEGA_JOURNAL_SKIP_PREFLIGHT=1 skips them (local test builds only).
#
# The version comes from the VERSION file at the repo root; passing one is only a
# sanity check (the script stops if it differs, so the DMG name, the app and the tag agree).
#
# Output: dist/Omega-Journal-<version>.dmg (+ .sha256), dist/Omega-Journal-<version>.dSYM.zip
# (debug symbols for crash reports: keep it, it is not uploaded) and
# dist/homebrew/omega-journal.rb (the cask bump, see scripts/make_cask_bump.sh). The app is assembled in
# .build/packaging/direct/, so the local dev "Omega Journal.app" (and its Keychain
# "Always Allow") is left alone.
#
# What it builds:
#   - universal binary (arm64 + x86_64)
#   - channel "direct", bundle id com.eplisium.omega-journal, NOT sandboxed
#   - hardened runtime + packaging/OmegaJournal-Direct.entitlements (microphone for
#     voice memos; the 1.0.2 DMG lacked it, so recording silently failed) + the App Group
#   - Contents/PlugIns/OmegaJournalWidgets.appex: WidgetKit extension, sandboxed,
#     packaging/OmegaJournalWidgets.entitlements, signed before the app (no --deep)
#   - Contents/Resources/Metadata.appintents: App Intents / App Shortcuts metadata
#
# The App Group (WWC5HJN6AL.com.eplisium.omega-journal) is team-prefixed, which
# Developer ID apps may use without a provisioning profile. Ad-hoc DMGs carry the same
# entitlements but have no team, so the widget may not see the app's snapshot there.
#
# Ad-hoc signed by default (users need "Open Anyway" on first launch).
#
# Notarized build (no Gatekeeper warning):
#   1. One time: create a "Developer ID Application" certificate (Xcode → Settings →
#      Accounts → Manage Certificates → + ), then store notary credentials:
#        xcrun notarytool store-credentials omega-notary --apple-id <you> --team-id <TEAMID>
#      (prompts for an app-specific password from account.apple.com)
#   2. OMEGA_JOURNAL_SIGN_IDENTITY="Developer ID Application: …" \
#      OMEGA_JOURNAL_NOTARY_PROFILE=omega-notary scripts/make_release.sh
#
# Other knobs:
#   OMEGA_JOURNAL_BUILD_NUMBER   CFBundleVersion (default: git commit count)
#   OMEGA_JOURNAL_DIST_DIR       output folder (default: dist/)
#   OMEGA_JOURNAL_ARCHS=host     skip the universal build (local smoke tests only)
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OJ_PROJECT_DIR="$PROJECT_DIR"
# shellcheck source=lib/oj-packaging.sh
source "$PROJECT_DIR/scripts/lib/oj-packaging.sh"
# shellcheck source=lib/oj-release.sh
source "$PROJECT_DIR/scripts/lib/oj-release.sh"
cd "$PROJECT_DIR"

PREFLIGHT_ONLY=0
if [ "${1:-}" = "--preflight-only" ]; then PREFLIGHT_ONLY=1; shift; fi

VERSION="$(oj_version)"
if [ -n "${1:-}" ] && [ "$1" != "$VERSION" ]; then
    oj_die "asked for version $1 but VERSION says $VERSION. Update the VERSION file (single source of truth) and rerun."
fi
oj_release_preflight "$VERSION"
[ "$PREFLIGHT_ONLY" = "0" ] || exit 0
BUILD_NUMBER="$(oj_build_number)"
IDENTITY="${OMEGA_JOURNAL_SIGN_IDENTITY:--}"
ARCHS="${OMEGA_JOURNAL_ARCHS:-universal}"
DIST="${OMEGA_JOURNAL_DIST_DIR:-$PROJECT_DIR/dist}"
ENTITLEMENTS="$OJ_PACKAGING_DIR/OmegaJournal-Direct.entitlements"
WIDGET_ENTITLEMENTS="$OJ_PACKAGING_DIR/OmegaJournalWidgets.entitlements"

oj_build_binary "$ARCHS"
oj_check_binary_sdk "$OJ_BINARY" warn
# Debug symbols for symbolicating crash reports and MetricKit payloads of this exact build.
oj_archive_dsyms "$DIST/Omega-Journal-$VERSION.dSYM.zip" "$OJ_BINARY" "$OJ_WIDGET_BINARY"

STAGE_APP_DIR="$PROJECT_DIR/.build/packaging/direct"
APP="$STAGE_APP_DIR/$OJ_APP_NAME.app"
mkdir -p "$STAGE_APP_DIR"
oj_assemble_bundle "$APP" "$OJ_BINARY" direct "$OJ_PRODUCTION_BUNDLE_ID" "$VERSION" "$BUILD_NUMBER"

if [ "$IDENTITY" = "-" ]; then
    # No secure timestamp for ad-hoc signatures.
    oj_sign_app "$APP" - "$ENTITLEMENTS" --runtime --widget-entitlements "$WIDGET_ENTITLEMENTS"
else
    # Notarization requires the hardened runtime and a secure timestamp (app and appex).
    oj_sign_app "$APP" "$IDENTITY" "$ENTITLEMENTS" --runtime --timestamp --widget-entitlements "$WIDGET_ENTITLEMENTS"
fi

# Guard the shipped bug: the hardened runtime must come with the microphone entitlement.
[ "$(oj_entitlement "$APP" ':com.apple.security.device.audio-input')" = "true" ] \
    || oj_die "signed app is missing com.apple.security.device.audio-input (voice memos would fail)"
[ -z "$(oj_entitlement "$APP" ':com.apple.security.app-sandbox')" ] \
    || oj_die "direct build must not be sandboxed"
[[ "$(codesign -d --verbose=2 "$APP" 2>&1)" == *"flags="*"runtime"* ]] \
    || oj_die "hardened runtime flag missing from signature"
# Widget extension: present, WidgetKit, sandboxed, same App Group as the app, hardened
# runtime; App Intents metadata present and complete.
oj_verify_widget "$APP" "$OJ_PRODUCTION_BUNDLE_ID" runtime
[ -z "$(oj_entitlement "$APP/Contents/PlugIns/$OJ_WIDGET_APPEX" ':com.apple.security.device.audio-input')" ] \
    || oj_die "widget extension must not carry the app's entitlements (was it signed with --deep?)"

STAGE="$(mktemp -d "${TMPDIR:-/tmp}/oj-dmg.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT
mkdir -p "$DIST"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"

DMG="$DIST/Omega-Journal-$VERSION.dmg"
rm -f "$DMG"
hdiutil create -volname "Omega Journal $VERSION" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null

if [ -n "${OMEGA_JOURNAL_NOTARY_PROFILE:-}" ]; then
  codesign --force --timestamp --sign "$IDENTITY" "$DMG"
  xcrun notarytool submit "$DMG" --keychain-profile "$OMEGA_JOURNAL_NOTARY_PROFILE" --wait
  xcrun stapler staple "$DMG"
  spctl --assess --type open --context context:primary-signature -v "$DMG"
fi
(cd "$DIST" && shasum -a 256 "$(basename "$DMG")" > "$(basename "$DMG").sha256")

echo "Built $DMG ($VERSION build $BUILD_NUMBER, $(lipo -archs "$APP/Contents/MacOS/$OJ_EXECUTABLE"))"
cat "$DMG.sha256"

# Homebrew cask bump (dist/homebrew/omega-journal.rb), from the checksum just written.
bash "$PROJECT_DIR/scripts/make_cask_bump.sh" "$VERSION" "$DMG.sha256"
cat <<NEXT

Next:
  gh release create v$VERSION "$DMG" "$DMG.sha256" --latest --notes-file <(sed -n '/^## \[$VERSION\]/,/^## \[/p' CHANGELOG.md | sed '\$d')
  then copy dist/homebrew/omega-journal.rb into Eplisium/homebrew-tap (Casks/) and run brew style/audit/fetch.
  Keep $DIST/Omega-Journal-$VERSION.dSYM.zip with the release notes for crash symbolication.
NEXT
