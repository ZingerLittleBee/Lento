#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"

INFO_PLIST="macos/Resources/Info.plist"
SPARKLE_BIN="macos/.build/artifacts/sparkle/Sparkle/bin"
APP="dist/Lento.app"

fail() {
    printf 'package-release: %s\n' "$*" >&2
    exit 1
}

step() {
    printf '\n==> %s\n' "$*"
}

for name in NOTES_FILE OUT_DIR DEVELOPER_ID_SHA1 ASC_API_KEY_P8 ASC_API_KEY_ID ASC_API_ISSUER_ID \
    SPARKLE_ED_PRIVATE_KEY SPARKLE_PUBLIC_ED_KEY GITHUB_REPOSITORY; do
    [ -n "${!name:-}" ] || fail "$name is required"
done
[ -s "$NOTES_FILE" ] || fail "$NOTES_FILE is missing or empty"
NOTES="$(cat "$NOTES_FILE")"
[[ "$NOTES" != *"]]>"* ]] || fail "the release notes contain ]]>, which cannot be embedded in the appcast"
[ -x "$SPARKLE_BIN/sign_update" ] || fail "Sparkle's tools are missing from $SPARKLE_BIN; build the app first"
[ -d "$APP" ] || fail "$APP is missing; build it with make app"

VERSION="$(plutil -extract CFBundleShortVersionString raw "$INFO_PLIST")"
TAG="${RELEASE_TAG:-v$VERSION}"
[ "$TAG" = "v$VERSION" ] || fail "$TAG does not match version $VERSION in $INFO_PLIST"
[ "$(plutil -extract CFBundleVersion raw "$APP/Contents/Info.plist")" = "$VERSION" ] || fail "$APP is not version $VERSION"
[ "$(plutil -extract SUPublicEDKey raw "$APP/Contents/Info.plist")" = "$SPARKLE_PUBLIC_ED_KEY" ] \
    || fail "SUPublicEDKey in $APP differs from SPARKLE_PUBLIC_ED_KEY"

DMG="$OUT_DIR/Lento-$VERSION.dmg"
APPCAST="$OUT_DIR/appcast.xml"
WORK="$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/lento-package.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
P8="$WORK/AuthKey.p8"
(umask 077 && printf '%s\n' "$ASC_API_KEY_P8" >"$P8")
mkdir -p "$OUT_DIR"

notarize() {
    local file="$1" result="$WORK/notary.json" status id
    xcrun notarytool submit "$file" --key "$P8" --key-id "$ASC_API_KEY_ID" --issuer "$ASC_API_ISSUER_ID" \
        --wait --timeout 1h --output-format json >"$result" || true
    status="$(plutil -extract status raw "$result" 2>/dev/null || echo unknown)"
    if [ "$status" != Accepted ]; then
        cat "$result" >&2
        id="$(plutil -extract id raw "$result" 2>/dev/null || true)"
        [ -z "$id" ] || xcrun notarytool log "$id" --key "$P8" --key-id "$ASC_API_KEY_ID" --issuer "$ASC_API_ISSUER_ID" >&2 || true
        fail "notarizing $(basename "$file") ended with status $status"
    fi
    printf 'Accepted: %s (%s)\n' "$(basename "$file")" "$(plutil -extract id raw "$result")"
}

step "Checking the signature of $APP"
codesign --verify --deep --strict --verbose=2 "$APP"
SIGNING="$(codesign -dvv "$APP" 2>&1)"
grep -q '^Authority=Developer ID Application:' <<<"$SIGNING" || fail "$APP is not signed with a Developer ID Application certificate"
grep -q '^Timestamp=' <<<"$SIGNING" || fail "$APP has no secure timestamp"
grep -Eq '^CodeDirectory .*flags=.*runtime' <<<"$SIGNING" || fail "$APP does not use the hardened runtime"

step "Notarizing Lento.app"
ditto -c -k --keepParent "$APP" "$WORK/Lento.zip"
notarize "$WORK/Lento.zip"
xcrun stapler staple -q "$APP"

step "Packaging Lento-$VERSION.dmg"
mkdir "$WORK/dmg"
ditto "$APP" "$WORK/dmg/Lento.app"
ln -s /Applications "$WORK/dmg/Applications"
rm -f "$DMG"
for attempt in 1 2 3; do
    hdiutil create -quiet -volname "Lento" -srcfolder "$WORK/dmg" -fs APFS -format ULMO "$DMG" && break
    [ "$attempt" -lt 3 ] || fail "hdiutil could not create $DMG"
    sleep 10
done
codesign --force --timestamp --sign "$DEVELOPER_ID_SHA1" "$DMG"
codesign --verify --strict --verbose=2 "$DMG"

step "Notarizing Lento-$VERSION.dmg"
notarize "$DMG"
xcrun stapler staple -q "$DMG"
xcrun stapler validate -q "$DMG"
spctl --assess --type open --context context:primary-signature --verbose=2 "$DMG"

step "Signing the update for Sparkle"
ATTRIBUTES="$(printf '%s' "$SPARKLE_ED_PRIVATE_KEY" | "$SPARKLE_BIN/sign_update" --ed-key-file - "$DMG")"
[[ "$ATTRIBUTES" =~ ^sparkle:edSignature=\"([^\"]+)\"\ length=\"[0-9]+\"$ ]] || fail "unexpected sign_update output"
PUBLIC_KEY="$SPARKLE_PUBLIC_ED_KEY" SIGNATURE="${BASH_REMATCH[1]}" UPDATE_FILE="$DMG" swift - <<'SWIFT' || fail "the Sparkle signature does not verify against SPARKLE_PUBLIC_ED_KEY"
import CryptoKit
import Foundation
let env = ProcessInfo.processInfo.environment
guard let key = Data(base64Encoded: env["PUBLIC_KEY"] ?? ""),
      let signature = Data(base64Encoded: env["SIGNATURE"] ?? ""),
      let data = FileManager.default.contents(atPath: env["UPDATE_FILE"] ?? ""),
      let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: key),
      publicKey.isValidSignature(signature, for: data)
else { exit(1) }
SWIFT

step "Writing appcast.xml"
cat >"$APPCAST" <<XML
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Lento</title>
    <link>https://github.com/$GITHUB_REPOSITORY</link>
    <item>
      <title>Lento $VERSION</title>
      <pubDate>$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S +0000')</pubDate>
      <sparkle:version>$VERSION</sparkle:version>
      <sparkle:shortVersionString>$VERSION</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>$(plutil -extract LSMinimumSystemVersion raw "$INFO_PLIST")</sparkle:minimumSystemVersion>
      <sparkle:hardwareRequirements>arm64</sparkle:hardwareRequirements>
      <description sparkle:format="markdown"><![CDATA[
$NOTES
]]></description>
      <enclosure url="https://github.com/$GITHUB_REPOSITORY/releases/download/$TAG/Lento-$VERSION.dmg" type="application/octet-stream" $ATTRIBUTES />
    </item>
  </channel>
</rss>
XML
xmllint --noout "$APPCAST" || fail "$APPCAST is not well-formed"

printf '\nPackaged %s and %s\n' "$DMG" "$APPCAST"
