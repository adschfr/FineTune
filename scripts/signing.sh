#!/bin/bash
# Sourced by install-neo.sh and package-neo.sh.
#
# FineTune Neo's releases are signed with a self-signed certificate named
# "FineTune Neo Release". macOS ties the audio-capture and Accessibility permissions to
# a requirement that names this certificate instead of one build's hash, so they survive
# updates as long as every release carries the same certificate. The certificate names
# nobody: an "Apple Development" certificate would publish its owner with every download.
#
# The certificate is not in the system's trust settings and need not be. xcodebuild only
# accepts trusted identities, so the app is built ad hoc and signed afterwards.

RELEASE_IDENTITY="FineTune Neo Release"

has_release_identity() {
    security find-identity -p codesigning 2>/dev/null | grep -q "\"$RELEASE_IDENTITY\""
}

# Signs a built app inside out and keeps the entitlements it was built with.
sign_with_release_identity() {
    local app="$1" entitlements sparkle nested
    entitlements="$(mktemp)"
    codesign -d --entitlements "$entitlements" --xml "$app" 2>/dev/null
    sparkle="$app/Contents/Frameworks/Sparkle.framework/Versions/B"
    for nested in \
        "$sparkle/XPCServices/Installer.xpc" \
        "$sparkle/XPCServices/Downloader.xpc" \
        "$sparkle/Autoupdate" \
        "$sparkle/Updater.app" \
        "$app/Contents/Frameworks/Sparkle.framework"; do
        if [ -e "$nested" ]; then
            codesign --force --sign "$RELEASE_IDENTITY" --preserve-metadata=entitlements "$nested" 2>/dev/null
        fi
    done
    codesign --force --sign "$RELEASE_IDENTITY" --entitlements "$entitlements" "$app" 2>/dev/null
    rm -f "$entitlements"
    codesign --verify --deep --strict "$app"
}

# Fails unless the app is signed by the release certificate and by nothing else.
require_release_signature() {
    local app="$1" authorities
    authorities="$(codesign -dvv "$app" 2>&1 | sed -n 's/^Authority=//p')"
    if [ "$authorities" != "$RELEASE_IDENTITY" ]; then
        echo "Expected a signature by \"$RELEASE_IDENTITY\" only, found: ${authorities:-ad hoc}" >&2
        return 1
    fi
}
