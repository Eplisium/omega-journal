#!/bin/bash
# Deployment-target guard: the app promises macOS 14 (Sonoma), and every place that
# says so must agree.
#
#   scripts/check_deployment_target.sh                  check the sources (any OS, no Swift needed)
#   scripts/check_deployment_target.sh <App.app>...     … and the minos of each bundle's binaries
#
# Why a check instead of a macOS 14 CI run: GitHub no longer offers a macos-14 runner,
# and the package needs Swift tools 6.2 (Xcode 26), which does not run on macOS 14.
# What keeps 14 honest:
#   1. the compiler: with `.macOS(.v14)` every newer API needs `if #available` (an error otherwise);
#   2. this script: Package.swift, both Info.plist templates, OJ_MIN_OS in scripts/lib/oj-packaging.sh
#      (the packaging scripts and verify_bundle.sh read it), the Homebrew
#      cask (`depends_on macos: :sonoma`) and the README all say 14;
#   3. with bundles: LC_BUILD_VERSION minos is 14.0 in the app and the widget;
#   4. CI's macos-15 job runs the test suite on the oldest OS GitHub still hosts.
# Moving the floor (e.g. to 15) means changing every one of these in the same commit.
set -uo pipefail

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WANT_MAJOR="14"
WANT="$WANT_MAJOR.0"
fail=0
check() { # $1 = label, $2 = actual, $3 = expected
    if [ "$2" = "$3" ]; then
        printf 'ok    %-44s %s\n' "$1" "$2"
    else
        printf 'FAIL  %-44s got "%s", want "%s"\n' "$1" "$2" "$3" >&2
        fail=1
    fi
}

pkg="$(grep -Eo '\.macOS\(\.v[0-9]+\)' "$PROJECT_DIR/Package.swift" | sort -u | tr '\n' ' ' | sed 's/ $//')"
check "Package.swift platforms" "$pkg" ".macOS(.v$WANT_MAJOR)"

plist_min() { sed -n 's:.*<key>LSMinimumSystemVersion</key><string>\([^<]*\)</string>.*:\1:p' "$1" | head -1; }
check "App Info.plist LSMinimumSystemVersion" "$(plist_min "$PROJECT_DIR/packaging/Info.plist.template")" "$WANT"
check "Widget Info.plist LSMinimumSystemVersion" "$(plist_min "$PROJECT_DIR/packaging/Widgets-Info.plist.template")" "$WANT"
check "oj-packaging.sh OJ_MIN_OS" "$(sed -n 's/^OJ_MIN_OS="\([^"]*\)"/\1/p' "$PROJECT_DIR/scripts/lib/oj-packaging.sh")" "$WANT"
if grep -Eq 'macos1[0-9]\.|deployment-target [0-9]' "$PROJECT_DIR/scripts/lib/oj-packaging.sh"; then
    check "oj-packaging.sh uses OJ_MIN_OS (no literal targets)" "literal found" "none"
else
    check "oj-packaging.sh uses OJ_MIN_OS (no literal targets)" "none" "none"
fi
check "Homebrew cask depends_on" "$(grep -Eo 'depends_on macos: :[a-z]+' "$PROJECT_DIR/packaging/homebrew/omega-journal.rb.template")" "depends_on macos: :sonoma"
if grep -q "macOS $WANT_MAJOR" "$PROJECT_DIR/README.md"; then
    check "README mentions macOS $WANT_MAJOR" "yes" "yes"
else
    check "README mentions macOS $WANT_MAJOR" "no" "yes"
fi

for app in "$@"; do
    for bin in "$app/Contents/MacOS/"* "$app/Contents/PlugIns/"*.appex/Contents/MacOS/*; do
        [ -f "$bin" ] || continue
        minos="$(vtool -show-build "$bin" 2>/dev/null | awk '$1=="minos"{print $2}' | sort -u | tr '\n' ' ' | sed 's/ $//')"
        check "minos $(basename "$bin")" "$minos" "$WANT"
    done
done

if [ "$fail" -ne 0 ]; then
    echo "Deployment target check failed: everything above must say macOS $WANT_MAJOR." >&2
    exit 1
fi
echo "Deployment target: macOS $WANT_MAJOR everywhere."
