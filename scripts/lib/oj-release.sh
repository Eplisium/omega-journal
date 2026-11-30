#!/bin/bash
# Release preflight and release helpers for scripts/make_release.sh (and make_mas.sh).
# Source after oj-packaging.sh. Bash 3.2 compatible (macOS /bin/bash).
#
#   oj_release_preflight <version>   refuses to build a release from the wrong state:
#     1. the working tree is clean (no staged, unstaged or untracked files)
#     2. HEAD is on main
#     3. HEAD is origin/main (after a fetch), so the tag points at a pushed commit
#     4. tag v<version> exists neither locally nor on origin
#     5. VERSION says <version>
#     6. the CI workflow passed for HEAD (`gh run list --commit`)
#   Every failed check is listed, then the script stops.
#   OMEGA_JOURNAL_SKIP_PREFLIGHT=1 skips it (local smoke builds only; prints a warning).
#   OMEGA_JOURNAL_RELEASE_BRANCH (default main), OMEGA_JOURNAL_RELEASE_REMOTE (default origin),
#   OMEGA_JOURNAL_CI_WORKFLOW (default ci.yml) adjust what is checked.
#
#   oj_archive_dsyms <zip> <binary>...   dSYMs for crash symbolication → one zip
#   oj_write_cask <version> <sha256> <out>   Homebrew cask for the tap (Eplisium/homebrew-tap)

oj_preflight_fail() { OJ_PREFLIGHT_PROBLEMS+=("$*"); }

oj_release_preflight() {
    local version="$1"
    local branch_wanted="${OMEGA_JOURNAL_RELEASE_BRANCH:-main}"
    local remote="${OMEGA_JOURNAL_RELEASE_REMOTE:-origin}"
    local workflow="${OMEGA_JOURNAL_CI_WORKFLOW:-ci.yml}"
    local tag="v$version"
    OJ_PREFLIGHT_PROBLEMS=()

    if [ "${OMEGA_JOURNAL_SKIP_PREFLIGHT:-0}" = "1" ]; then
        oj_warn "release preflight skipped (OMEGA_JOURNAL_SKIP_PREFLIGHT=1): do not publish this build"
        return 0
    fi
    oj_note "Release preflight for $tag"
    git -C "$OJ_PROJECT_DIR" rev-parse --git-dir >/dev/null 2>&1 \
        || oj_die "preflight: $OJ_PROJECT_DIR is not a git checkout"

    local dirty
    dirty="$(git -C "$OJ_PROJECT_DIR" status --porcelain --untracked-files=normal)"
    [ -z "$dirty" ] || oj_preflight_fail "working tree is not clean (commit or stash first):
$(printf '%s\n' "$dirty" | head -10 | sed 's/^/      /')"

    local branch
    branch="$(git -C "$OJ_PROJECT_DIR" symbolic-ref --quiet --short HEAD 2>/dev/null || echo "(detached)")"
    [ "$branch" = "$branch_wanted" ] || oj_preflight_fail "on branch $branch, releases are cut from $branch_wanted"

    local head remote_head
    head="$(git -C "$OJ_PROJECT_DIR" rev-parse HEAD)"
    if git -C "$OJ_PROJECT_DIR" fetch --quiet "$remote" "$branch_wanted" --tags 2>/dev/null; then
        remote_head="$(git -C "$OJ_PROJECT_DIR" rev-parse --verify --quiet "refs/remotes/$remote/$branch_wanted" || true)"
        if [ -z "$remote_head" ]; then
            remote_head="$(git -C "$OJ_PROJECT_DIR" rev-parse --verify --quiet FETCH_HEAD || true)"
        fi
        [ "$head" = "$remote_head" ] \
            || oj_preflight_fail "HEAD ${head:0:12} is not $remote/$branch_wanted (${remote_head:0:12}): push or pull first"
        if git -C "$OJ_PROJECT_DIR" ls-remote --exit-code --tags "$remote" "refs/tags/$tag" >/dev/null 2>&1; then
            oj_preflight_fail "tag $tag already exists on $remote (bump VERSION for a new release)"
        fi
    else
        oj_preflight_fail "could not fetch $remote/$branch_wanted (offline?): can't prove HEAD is pushed"
    fi
    if git -C "$OJ_PROJECT_DIR" rev-parse --verify --quiet "refs/tags/$tag" >/dev/null; then
        oj_preflight_fail "tag $tag already exists locally"
    fi

    local file_version
    file_version="$(tr -d '[:space:]' < "$OJ_PROJECT_DIR/VERSION" 2>/dev/null || true)"
    [ "$file_version" = "$version" ] || oj_preflight_fail "VERSION says '$file_version', expected '$version'"

    if command -v gh >/dev/null 2>&1; then
        local runs
        if runs="$(cd "$OJ_PROJECT_DIR" && gh run list --commit "$head" --workflow "$workflow" --limit 20 \
                --json status,conclusion --jq '.[] | "\(.status) \(.conclusion)"' 2>/dev/null)"; then
            if [ -z "$runs" ]; then
                oj_preflight_fail "no $workflow run for ${head:0:12} yet (push and wait for CI)"
            elif printf '%s\n' "$runs" | grep -q '^completed success$'; then
                : # at least one green run for this exact commit
            elif printf '%s\n' "$runs" | grep -qv '^completed '; then
                oj_preflight_fail "$workflow is still running for ${head:0:12}; wait for it to pass"
            else
                oj_preflight_fail "$workflow did not pass for ${head:0:12} ($(printf '%s' "$runs" | tr '\n' ',' | sed 's/,$//'))"
            fi
        else
            oj_preflight_fail "gh run list failed (run \`gh auth status\`): can't confirm CI is green"
        fi
    else
        oj_preflight_fail "gh (GitHub CLI) not installed: can't confirm CI is green for ${head:0:12}"
    fi

    if [ "${#OJ_PREFLIGHT_PROBLEMS[@]}" -gt 0 ]; then
        printf '\n\033[31mRelease preflight failed for %s:\033[0m\n' "$tag" >&2
        local p
        for p in "${OJ_PREFLIGHT_PROBLEMS[@]}"; do printf '  - %s\n' "$p" >&2; done
        printf '\nFix the above, or set OMEGA_JOURNAL_SKIP_PREFLIGHT=1 for a local test build.\n' >&2
        exit 1
    fi
    oj_note "Preflight OK: clean $branch_wanted at ${head:0:12} = $remote/$branch_wanted, $tag is new, CI green"
}

# Writes dSYM bundles for the given binaries (universal binaries give universal
# dSYMs) into one zip, and checks each dSYM's UUIDs match its binary's.
#   $1 = output .zip, $2... = binaries (build products, before they are copied/signed)
oj_archive_dsyms() {
    local zip="$1"; shift
    command -v dsymutil >/dev/null 2>&1 || oj_die "dsymutil not found (install the Xcode command line tools)"
    mkdir -p "$(dirname "$zip")"
    zip="$(cd "$(dirname "$zip")" && pwd)/$(basename "$zip")"
    local work folder bin name dsym want got
    work="$(mktemp -d "${TMPDIR:-/tmp}/oj-dsym.XXXXXX")"
    folder="$(basename "$zip" .zip)"
    folder="$work/${folder%.dSYM}-dSYMs"
    mkdir -p "$folder"
    for bin in "$@"; do
        [ -f "$bin" ] || oj_die "dSYM: binary not found at $bin"
        name="$(basename "$bin").dSYM"
        dsym="$folder/$name"
        dsymutil "$bin" -o "$dsym" 2>"$work/dsymutil.log" || { cat "$work/dsymutil.log" >&2; oj_die "dsymutil failed for $bin"; }
        want="$(dwarfdump --uuid "$bin" | awk '{print $2}' | sort | tr '\n' ' ')"
        got="$(dwarfdump --uuid "$dsym" | awk '{print $2}' | sort | tr '\n' ' ')"
        { [ -n "$want" ] && [ "$want" = "$got" ]; } || oj_die "dSYM UUIDs ($got) do not match $(basename "$bin") ($want)"
        oj_note "dSYM: $name ($want)"
    done
    rm -f "$zip"
    ditto -c -k --norsrc --noextattr --keepParent "$folder" "$zip" || oj_die "could not write $zip"
    rm -rf "$work"
    oj_note "dSYMs archived: $zip"
}

# Writes the Homebrew cask for a release from packaging/homebrew/omega-journal.rb.template.
#   $1 = version, $2 = sha256 of Omega-Journal-<version>.dmg, $3 = output .rb
oj_write_cask() {
    local version="$1" sha="$2" out="$3" template="$OJ_PACKAGING_DIR/homebrew/omega-journal.rb.template"
    [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || oj_die "cask: '$version' is not a release version (x.y.z)"
    [[ "$sha" =~ ^[0-9a-f]{64}$ ]] || oj_die "cask: '$sha' is not a sha256"
    [ -f "$template" ] || oj_die "cask template missing: $template"
    mkdir -p "$(dirname "$out")"
    sed -e "s/@VERSION@/$version/g" -e "s/@SHA256@/$sha/g" "$template" > "$out"
    if grep -q '@[A-Z0-9]*@' "$out"; then oj_die "cask: unreplaced placeholder in $out"; fi
}
