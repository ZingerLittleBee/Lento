#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"

CHANGELOG="CHANGELOG.md"
INFO_PLIST="macos/Resources/Info.plist"
CARGO_TOML="Cargo.toml"
WORKFLOW=".github/workflows/release.yml"
ENVIRONMENT="release"
SECRETS=(ASC_API_KEY_P8 DEVELOPER_ID_P12_BASE64 DEVELOPER_ID_P12_PASSWORD SPARKLE_ED_PRIVATE_KEY)
VARIABLES=(ASC_API_KEY_ID ASC_API_ISSUER_ID DEVELOPER_ID_SHA1 SPARKLE_PUBLIC_ED_KEY)
STAGE="preflight"
RUN_ID=""

fail() {
    printf 'publish: %s\n' "$*" >&2
    exit 1
}

step() {
    printf '\n==> %s\n' "$*"
}

on_exit() {
    local status=$1
    [ "$status" -eq 0 ] && return
    case "$STAGE" in
        editing)
            printf '\npublish: stopped while editing the version files. Restore them with: git checkout -- %s %s %s Cargo.lock\n' "$CHANGELOG" "$INFO_PLIST" "$CARGO_TOML" >&2
            ;;
        committed)
            printf '\npublish: stopped before anything was pushed. The release commit %s is local only; undo it with: git reset --hard HEAD~1\n' "$(git rev-parse --short HEAD)" >&2
            ;;
        pushed)
            printf '\npublish: the release commit is on origin/%s but %s was not tagged. Tag it with: git tag -a %s -m "Lento %s" && git push origin %s\n' "$BRANCH" "$TAG_NAME" "$TAG_NAME" "$NEW" "$TAG_NAME" >&2
            ;;
        tagged)
            if [ -n "$RUN_ID" ]; then
                printf '\npublish: %s is pushed but its release workflow did not succeed: https://github.com/%s/actions/runs/%s\nAfter fixing the cause, rerun it with: gh run rerun %s --failed --repo %s\nIf the fix needs a code change, release it as the next patch version instead of moving the tag.\n' "$TAG_NAME" "$REPO" "$RUN_ID" "$RUN_ID" "$REPO" >&2
            else
                printf '\npublish: %s is pushed but no release workflow run was found for it. Check https://github.com/%s/actions\n' "$TAG_NAME" "$REPO" >&2
            fi
            ;;
        built)
            printf '\npublish: the release workflow for %s succeeded but the release did not verify. Inspect it with: gh release view %s --repo %s\n' "$TAG_NAME" "$TAG_NAME" "$REPO" >&2
            ;;
    esac
}
trap 'on_exit $?' EXIT

section_body() {
    awk -v head="## [$1]" '
        index($0, head) == 1 { on = 1; next }
        on && /^## \[/ { exit }
        on { lines[++n] = $0 }
        END {
            first = 1
            while (first <= n && lines[first] ~ /^[[:space:]]*$/) first++
            last = n
            while (last >= first && lines[last] ~ /^[[:space:]]*$/) last--
            for (i = first; i <= last; i++) print lines[i]
        }' "$CHANGELOG"
}

contains() {
    local needle="$1"
    shift
    printf '%s\n' "$@" | grep -qx -- "$needle"
}

for tool in git gh plutil perl cargo curl; do
    command -v "$tool" >/dev/null || fail "missing tool: $tool"
done
[ -f "$CHANGELOG" ] || fail "$CHANGELOG is missing"

REPO="$(gh repo view --json nameWithOwner -q .nameWithOwner)" || fail "gh cannot read the repository; run gh auth login"
BRANCH="$(gh repo view --json defaultBranchRef -q .defaultBranchRef.name)"
FEED_URL="$(plutil -extract SUFeedURL raw "$INFO_PLIST")"

LAST_HEADING="$(grep -E '^## \[[0-9]+\.[0-9]+\.[0-9]+\]' "$CHANGELOG" | head -1 | sed -E 's/^## \[([0-9.]+)\].*/\1/' || true)"
LAST_TAG="$(git tag -l 'v[0-9]*.[0-9]*.[0-9]*' --sort=-v:refname | head -1 | sed 's/^v//')"
[ "$LAST_HEADING" = "$LAST_TAG" ] || fail "the newest release in $CHANGELOG (${LAST_HEADING:-none}) disagrees with the newest tag (${LAST_TAG:+v}${LAST_TAG:-none})"

if [ -n "${VERSION:-}" ]; then
    NEW="${VERSION#v}"
elif [ -n "$LAST_HEADING" ]; then
    IFS=. read -r major minor patch <<<"$LAST_HEADING"
    NEW="$major.$minor.$((patch + 1))"
else
    fail "nothing has been released yet; pass VERSION=X.Y.Z for the first release"
fi
[[ "$NEW" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "VERSION must look like X.Y.Z, got $NEW"
if [ -n "$LAST_HEADING" ]; then
    [ "$NEW" != "$LAST_HEADING" ] && [ "$(printf '%s\n%s\n' "$LAST_HEADING" "$NEW" | sort -V | tail -1)" = "$NEW" ] \
        || fail "$NEW is not newer than $LAST_HEADING"
fi
TAG_NAME="v$NEW"

PLIST_VERSION="$(plutil -extract CFBundleShortVersionString raw "$INFO_PLIST")"
CARGO_VERSION="$(awk '/^\[workspace\.package\]/ { on = 1; next } /^\[/ { on = 0 } on && /^version = / { gsub(/"/, "", $3); print $3; exit }' "$CARGO_TOML")"
NOTES="$(section_body Unreleased)"

problems=()
[ -z "$(git status --porcelain)" ] || problems+=("the working tree is not clean")
[ "$(git rev-parse --abbrev-ref HEAD)" = "$BRANCH" ] || problems+=("not on the default branch $BRANCH")
[ -n "$NOTES" ] || problems+=("[Unreleased] in $CHANGELOG is empty, so there is nothing to release")
[[ "$NOTES" != *"]]>"* ]] || problems+=("the release notes contain ]]>, which cannot be embedded in the appcast")
[ -f "$WORKFLOW" ] || problems+=("$WORKFLOW is missing")
if git rev-parse -q --verify "refs/tags/$TAG_NAME" >/dev/null; then
    problems+=("tag $TAG_NAME already exists locally")
fi
if git ls-remote --exit-code --tags origin "refs/tags/$TAG_NAME" >/dev/null 2>&1; then
    problems+=("tag $TAG_NAME already exists on origin")
fi
git fetch -q origin "$BRANCH"
BEHIND="$(git rev-list --count "HEAD..origin/$BRANCH")"
AHEAD="$(git rev-list --count "origin/$BRANCH..HEAD")"
[ "$BEHIND" -eq 0 ] || problems+=("$BRANCH is $BEHIND commits behind origin/$BRANCH")

if ! gh auth status >/dev/null 2>&1; then
    problems+=("gh is not authenticated")
elif ! gh api "repos/$REPO/environments/$ENVIRONMENT" >/dev/null 2>&1; then
    problems+=("the GitHub environment $ENVIRONMENT does not exist on $REPO")
else
    SECRET_NAMES=()
    while IFS= read -r name; do SECRET_NAMES+=("$name"); done < <(gh secret list --repo "$REPO" --env "$ENVIRONMENT" --json name -q '.[].name')
    for name in "${SECRETS[@]}"; do
        contains "$name" "${SECRET_NAMES[@]+"${SECRET_NAMES[@]}"}" || problems+=("secret $name is not set in the $ENVIRONMENT environment")
    done
    VARIABLE_NAMES=()
    while IFS= read -r name; do VARIABLE_NAMES+=("$name"); done < <(gh variable list --repo "$REPO" --env "$ENVIRONMENT" --json name -q '.[].name')
    for name in "${VARIABLES[@]}"; do
        contains "$name" "${VARIABLE_NAMES[@]+"${VARIABLE_NAMES[@]}"}" || problems+=("variable $name is not set in the $ENVIRONMENT environment")
    done
    if contains SPARKLE_PUBLIC_ED_KEY "${VARIABLE_NAMES[@]+"${VARIABLE_NAMES[@]}"}" \
        && [ "$(gh variable get SPARKLE_PUBLIC_ED_KEY --repo "$REPO" --env "$ENVIRONMENT")" != "$(plutil -extract SUPublicEDKey raw "$INFO_PLIST")" ]; then
        problems+=("SPARKLE_PUBLIC_ED_KEY in the $ENVIRONMENT environment differs from SUPublicEDKey in $INFO_PLIST")
    fi
fi

if [ -n "$LAST_HEADING" ]; then
    BUMP="patch bump from $LAST_HEADING"
    [ -z "${VERSION:-}" ] || BUMP="from $LAST_HEADING"
else
    BUMP="first release"
fi
TODAY="$(date +%Y-%m-%d)"
PUSHING="the release commit"
[ "$AHEAD" -eq 0 ] || PUSHING="the release commit and $AHEAD unpushed commits before it"

cat <<PLAN
Publish $TAG_NAME  ($BUMP)

  $CHANGELOG                   [Unreleased] -> [$NEW] - $TODAY, new empty [Unreleased]
  $INFO_PLIST     $PLIST_VERSION -> $NEW  (CFBundleShortVersionString, CFBundleVersion)
  $CARGO_TOML                     $CARGO_VERSION -> $NEW  ([workspace.package])
  Cargo.lock                     regenerate via \`cargo update --workspace\`

  commit      chore: release $TAG_NAME
  push        origin $BRANCH  ($PUSHING)
  tag         $TAG_NAME (annotated) -> origin
  release     GitHub Actions ($WORKFLOW): build, sign, notarize, publish Lento-$NEW.dmg and appcast.xml
  verify      wait for the workflow, then check the release and $FEED_URL

Release notes (from $CHANGELOG [Unreleased]):
$(printf '%s\n' "$NOTES" | sed 's/^/  /')

PLAN

if [ ${#problems[@]} -gt 0 ]; then
    printf 'Cannot publish:\n' >&2
    for problem in "${problems[@]}"; do
        printf '  - %s\n' "$problem" >&2
    done
    exit 1
fi

[ "${DRY_RUN:-}" != 1 ] || exit 0

if [ "${YES:-}" != 1 ]; then
    read -r -p "Proceed? [y/N] " answer
    [[ "$answer" =~ ^[Yy]$ ]] || fail "cancelled"
fi

STAGE="editing"
step "Cutting $CHANGELOG"
awk -v ver="$NEW" -v day="$TODAY" '
    !done && /^## \[Unreleased\]/ { print; print ""; print "## [" ver "] - " day; done = 1; next }
    { print }' "$CHANGELOG" >"$CHANGELOG.tmp"
mv "$CHANGELOG.tmp" "$CHANGELOG"
[ "$(section_body "$NEW")" = "$NOTES" ] || fail "cutting $CHANGELOG changed the release notes"

step "Setting the version to $NEW"
perl -0pi -e "s#(<key>CFBundleShortVersionString</key>\\s*<string>)[^<]*#\${1}$NEW#; s#(<key>CFBundleVersion</key>\\s*<string>)[^<]*#\${1}$NEW#" "$INFO_PLIST"
perl -0pi -e "s#(\\[workspace\\.package\\][^\\[]*?\\nversion = \")[^\"]*#\${1}$NEW#" "$CARGO_TOML"
[ "$(plutil -extract CFBundleShortVersionString raw "$INFO_PLIST")" = "$NEW" ] || fail "could not set CFBundleShortVersionString"
[ "$(plutil -extract CFBundleVersion raw "$INFO_PLIST")" = "$NEW" ] || fail "could not set CFBundleVersion"
grep -q "^version = \"$NEW\"" "$CARGO_TOML" || fail "could not set the version in $CARGO_TOML"
cargo update --workspace --quiet

step "Committing"
git add "$CHANGELOG" "$INFO_PLIST" "$CARGO_TOML" Cargo.lock
git commit -q -m "chore: release $TAG_NAME"
STAGE="committed"

step "Pushing $BRANCH and $TAG_NAME"
git push -q origin "HEAD:$BRANCH"
STAGE="pushed"
git tag -a "$TAG_NAME" -m "Lento $NEW"
git push -q origin "$TAG_NAME"
STAGE="tagged"

step "Waiting for the release workflow"
TAG_SHA="$(git rev-parse "$TAG_NAME^{commit}")"
for _ in $(seq 1 36); do
    RUN_ID="$(gh run list --repo "$REPO" --workflow "$(basename "$WORKFLOW")" --event push --commit "$TAG_SHA" \
        --json databaseId,headBranch -q ".[] | select(.headBranch == \"$TAG_NAME\") | .databaseId" | head -1)"
    [ -z "$RUN_ID" ] || break
    sleep 5
done
[ -n "$RUN_ID" ] || fail "no run of $WORKFLOW started for $TAG_NAME"
printf 'https://github.com/%s/actions/runs/%s\n' "$REPO" "$RUN_ID"
gh run watch "$RUN_ID" --repo "$REPO" --exit-status --compact --interval 30
STAGE="built"

step "Verifying"
[ "$(gh release view "$TAG_NAME" --repo "$REPO" --json isDraft -q .isDraft)" = false ] || fail "$TAG_NAME is still a draft"
ASSETS="$(gh release view "$TAG_NAME" --repo "$REPO" --json assets -q '.assets[].name')"
grep -qx "Lento-$NEW.dmg" <<<"$ASSETS" || fail "Lento-$NEW.dmg is missing from the release"
grep -qx "appcast.xml" <<<"$ASSETS" || fail "appcast.xml is missing from the release"
[ "$(gh release view "$TAG_NAME" --repo "$REPO" --json body -q .body)" = "$NOTES" ] || fail "the release body differs from $CHANGELOG"
FEED_VERSION="$(curl -fsSL "$FEED_URL" | sed -n 's|.*<sparkle:version>\(.*\)</sparkle:version>.*|\1|p' | head -1)"
[ "$FEED_VERSION" = "$NEW" ] || fail "$FEED_URL serves ${FEED_VERSION:-nothing}, expected $NEW"
STAGE="done"

printf '\nPublished %s: https://github.com/%s/releases/tag/%s\n' "$TAG_NAME" "$REPO" "$TAG_NAME"
