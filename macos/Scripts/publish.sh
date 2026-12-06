#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"

CHANGELOG="CHANGELOG.md"
INFO_PLIST="macos/Resources/Info.plist"
CARGO_TOML="Cargo.toml"
SPARKLE_BIN="macos/.build/artifacts/sparkle/Sparkle/bin"
SPARKLE_ACCOUNT="${SPARKLE_KEY_ACCOUNT:-ed25519}"
APP="dist/Lento.app"
STAGE="preflight"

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
            printf '\npublish: the release commit is on origin/%s but %s was not tagged. Tag it with: git tag -a %s -m "Lento %s" && git push origin %s, then create the release.\n' "$BRANCH" "$TAG_NAME" "$TAG_NAME" "$NEW" "$TAG_NAME" >&2
            ;;
        tagged)
            printf '\npublish: %s is pushed but the release is incomplete. Finish with: gh release create %s %s dist/appcast.xml --repo %s --title "Lento %s" --notes-file %s --verify-tag\n' "$TAG_NAME" "$TAG_NAME" "$DMG" "$REPO" "$NEW" "$NOTES_FILE" >&2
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

for tool in git gh xcrun hdiutil plutil perl cargo swift codesign curl; do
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
DMG="dist/Lento-$NEW.dmg"
NOTES_FILE="dist/release-notes-$NEW.md"

PLIST_VERSION="$(plutil -extract CFBundleShortVersionString raw "$INFO_PLIST")"
CARGO_VERSION="$(awk '/^\[workspace\.package\]/ { on = 1; next } /^\[/ { on = 0 } on && /^version = / { gsub(/"/, "", $3); print $3; exit }' "$CARGO_TOML")"
NOTES="$(section_body Unreleased)"

problems=()
[ -z "$(git status --porcelain)" ] || problems+=("the working tree is not clean")
[ "$(git rev-parse --abbrev-ref HEAD)" = "$BRANCH" ] || problems+=("not on the default branch $BRANCH")
[ -n "$NOTES" ] || problems+=("[Unreleased] in $CHANGELOG is empty, so there is nothing to release")
[[ "$NOTES" != *"]]>"* ]] || problems+=("the release notes contain ]]>, which cannot be embedded in the appcast")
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
gh auth status >/dev/null 2>&1 || problems+=("gh is not authenticated")

IDENTITY="${RELEASE_IDENTITY:-$(security find-identity -v -p codesigning | awk '/"Developer ID Application/ { print $2; exit }')}"
IDENTITY_NAME="$(security find-identity -v -p codesigning | awk -v id="$IDENTITY" '$2 == id { sub(/^[^"]*"/, ""); sub(/"$/, ""); print; exit }')"
[ -n "$IDENTITY_NAME" ] || problems+=("no Developer ID Application identity in the keychain (set RELEASE_IDENTITY to choose one)")

if [ -z "${NOTARY_PROFILE:-}" ]; then
    problems+=("NOTARY_PROFILE is not set; create a profile with xcrun notarytool store-credentials")
elif ! xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" >/dev/null 2>&1; then
    problems+=("the notarytool profile $NOTARY_PROFILE does not work")
fi

[ -x "$SPARKLE_BIN/sign_update" ] || (cd macos && swift package resolve >/dev/null)
PUBLIC_KEY="$(plutil -extract SUPublicEDKey raw "$INFO_PLIST" 2>/dev/null || true)"
if [ ! -x "$SPARKLE_BIN/sign_update" ]; then
    problems+=("Sparkle's tools are missing from $SPARKLE_BIN")
elif [ -z "$PUBLIC_KEY" ]; then
    problems+=("SUPublicEDKey is missing from $INFO_PLIST")
elif [ "$("$SPARKLE_BIN/generate_keys" --account "$SPARKLE_ACCOUNT" -p 2>/dev/null || true)" != "$PUBLIC_KEY" ]; then
    problems+=("the Sparkle key in the keychain (account $SPARKLE_ACCOUNT) does not match SUPublicEDKey")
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
  build       make app, signed with ${IDENTITY_NAME:-?}
  package     $DMG, notarized with profile ${NOTARY_PROFILE:-?} and stapled
  sign        Sparkle EdDSA signature (keychain account $SPARKLE_ACCOUNT)
  push        origin $BRANCH  ($PUSHING)
  tag         $TAG_NAME (annotated) -> origin
  release     GitHub release $TAG_NAME on $REPO with Lento-$NEW.dmg and appcast.xml
  feed        $FEED_URL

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

step "Building Lento $NEW"
make app SIGN_IDENTITY="$IDENTITY" CODESIGN_TIMESTAMP=--timestamp
codesign --verify --deep --strict "$APP"
[ "$(plutil -extract CFBundleVersion raw "$APP/Contents/Info.plist")" = "$NEW" ] || fail "the built app is not version $NEW"

step "Packaging $DMG"
STAGING="$(mktemp -d)"
ditto "$APP" "$STAGING/Lento.app"
ln -s /Applications "$STAGING/Applications"
rm -f "$DMG"
hdiutil create -quiet -volname "Lento" -srcfolder "$STAGING" -fs APFS -format ULMO "$DMG"
rm -rf "$STAGING"
codesign --force --timestamp --sign "$IDENTITY" "$DMG"

step "Notarizing (this takes a few minutes)"
RESULT="$(mktemp)"
xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait --output-format json >"$RESULT"
NOTARY_STATUS="$(plutil -extract status raw "$RESULT" 2>/dev/null || echo unknown)"
if [ "$NOTARY_STATUS" != Accepted ]; then
    fail "notarization ended with status $NOTARY_STATUS; inspect it with: xcrun notarytool log $(plutil -extract id raw "$RESULT" 2>/dev/null || echo '<id>') --keychain-profile $NOTARY_PROFILE"
fi
xcrun stapler staple -q "$DMG"

step "Signing the update and writing the appcast"
SIGNATURE="$("$SPARKLE_BIN/sign_update" --account "$SPARKLE_ACCOUNT" "$DMG")"
[[ "$SIGNATURE" =~ ^sparkle:edSignature=\"[^\"]+\"\ length=\"[0-9]+\"$ ]] || fail "unexpected sign_update output: $SIGNATURE"
printf '%s\n' "$NOTES" >"$NOTES_FILE"
cat >dist/appcast.xml <<XML
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Lento</title>
    <link>https://github.com/$REPO</link>
    <item>
      <title>Lento $NEW</title>
      <pubDate>$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S +0000')</pubDate>
      <sparkle:version>$NEW</sparkle:version>
      <sparkle:shortVersionString>$NEW</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>$(plutil -extract LSMinimumSystemVersion raw "$INFO_PLIST")</sparkle:minimumSystemVersion>
      <sparkle:hardwareRequirements>arm64</sparkle:hardwareRequirements>
      <description sparkle:format="markdown"><![CDATA[
$NOTES
]]></description>
      <enclosure url="https://github.com/$REPO/releases/download/$TAG_NAME/Lento-$NEW.dmg" type="application/octet-stream" $SIGNATURE />
    </item>
  </channel>
</rss>
XML
xmllint --noout dist/appcast.xml 2>/dev/null || fail "dist/appcast.xml is not well-formed"

step "Pushing $BRANCH and $TAG_NAME"
git push -q origin "HEAD:$BRANCH"
STAGE="pushed"
git tag -a "$TAG_NAME" -m "Lento $NEW"
git push -q origin "$TAG_NAME"
STAGE="tagged"

step "Creating the GitHub release"
gh release create "$TAG_NAME" "$DMG" dist/appcast.xml --repo "$REPO" --title "Lento $NEW" --notes-file "$NOTES_FILE" --verify-tag >/dev/null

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
