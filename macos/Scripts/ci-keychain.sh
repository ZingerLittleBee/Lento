#!/bin/bash
set -euo pipefail

fail() {
    printf 'ci-keychain: %s\n' "$*" >&2
    exit 1
}

[ "${GITHUB_ACTIONS:-}" = true ] && [ "${RUNNER_ENVIRONMENT:-}" = github-hosted ] \
    || fail "only runs on GitHub-hosted runners, because it rewrites the keychain search list"
[ -n "${RUNNER_TEMP:-}" ] && [ -d "$RUNNER_TEMP" ] || fail "RUNNER_TEMP is not a directory"

KEYCHAIN="$RUNNER_TEMP/lento-signing.keychain-db"
umask 077

create() {
    : "${DEVELOPER_ID_P12_BASE64:?DEVELOPER_ID_P12_BASE64 is required}"
    : "${DEVELOPER_ID_P12_PASSWORD:?DEVELOPER_ID_P12_PASSWORD is required}"
    : "${DEVELOPER_ID_SHA1:?DEVELOPER_ID_SHA1 is required}"
    local expected password p12
    expected="$(printf '%s' "$DEVELOPER_ID_SHA1" | tr '[:lower:]' '[:upper:]')"
    [[ "$expected" =~ ^[0-9A-F]{40}$ ]] || fail "DEVELOPER_ID_SHA1 is not a SHA-1 fingerprint"
    [ ! -e "$KEYCHAIN" ] || fail "$KEYCHAIN already exists"

    password="$(openssl rand -base64 32)"
    security create-keychain -p "$password" "$KEYCHAIN"
    security set-keychain-settings -lut 21600 "$KEYCHAIN"
    security unlock-keychain -p "$password" "$KEYCHAIN"

    p12="$(mktemp "$RUNNER_TEMP/lento-developer-id.XXXXXX")"
    trap 'rm -f "$p12"' EXIT
    printf '%s' "$DEVELOPER_ID_P12_BASE64" | base64 --decode >"$p12" || fail "DEVELOPER_ID_P12_BASE64 is not valid base64"
    security import "$p12" -k "$KEYCHAIN" -f pkcs12 -P "$DEVELOPER_ID_P12_PASSWORD" -x -T /usr/bin/codesign
    rm -f "$p12"
    trap - EXIT
    security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$password" "$KEYCHAIN" >/dev/null

    local previous
    previous="$(security list-keychains -d user | sed -e 's/^[[:space:]]*"//' -e 's/"[[:space:]]*$//')"
    printf '%s\n' "$previous" >"$KEYCHAIN.search-list"
    security list-keychains -d user -s "$KEYCHAIN" $previous

    security find-identity -v -p codesigning "$KEYCHAIN" | tr '[:lower:]' '[:upper:]' | grep -Eq "^[[:space:]]*[0-9]+\) $expected " \
        || fail "the keychain has no valid codesigning identity $expected"
    printf 'Identity %s is ready in %s\n' "$expected" "$KEYCHAIN"
}

delete() {
    if [ -f "$KEYCHAIN.search-list" ]; then
        security list-keychains -d user -s $(cat "$KEYCHAIN.search-list")
        rm -f "$KEYCHAIN.search-list"
    fi
    [ ! -e "$KEYCHAIN" ] || security delete-keychain "$KEYCHAIN"
}

case "${1:-}" in
    create) create ;;
    delete) delete ;;
    *) fail "usage: ci-keychain.sh create|delete" ;;
esac
