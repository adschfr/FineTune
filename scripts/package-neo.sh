#!/bin/bash
set -euo pipefail

# Builds a universal Release of FineTune Neo, packs it into build/release/FineTune-Neo.dmg
# and writes build/release/appcast.xml for a GitHub release. Both files are uploaded as
# assets of the release tagged v<version>; installed copies read the appcast of the latest
# release to learn about updates. Usage: ./scripts/package-neo.sh [version]; the version
# defaults to the VERSION file (YEAR.MONTH.N, e.g. 2026.11.0, see CHANGELOG.md).
#
# Signing: with the "FineTune Neo Release" certificate (see signing.sh), never with a
# personal "Apple Development" certificate, which names its owner, often by email address,
# and would publish that name with every download. The app is not notarized, so macOS asks
# the user to allow it once (see README.md). The update itself is signed with Sparkle's
# EdDSA key from the keychain (account "finetune-neo"). Both keys exist only on the
# maintainer's Mac; without them this script stops.
# Hardened runtime stays off for the same reason as in install-neo.sh.
#
# Privacy: the scheme's test settings turn on code coverage for every build, which writes
# the absolute source paths (and with them the local user name) into the binary, and an
# unstripped binary carries its object file paths as well. Coverage is off and symbols are
# stripped here, and the build fails if the app still contains the home path or user name.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(dirname "$SCRIPT_DIR")"
source "$SCRIPT_DIR/signing.sh"
VERSION="${1:-$(tr -d '[:space:]' < "$PROJECT_DIR/VERSION")}"
DERIVED_DIR="$PROJECT_DIR/build/release-derived"
OUT_DIR="$PROJECT_DIR/build/release"
APP_NAME="FineTune Neo"
DMG="$OUT_DIR/FineTune-Neo.dmg"
REPO_URL="https://github.com/adschfr/FineTune-Neo"
SPARKLE_ACCOUNT="finetune-neo"
SPARKLE_BIN="$DERIVED_DIR/SourcePackages/artifacts/sparkle/Sparkle/bin"

if ! has_release_identity; then
    echo "The \"$RELEASE_IDENTITY\" certificate is not in the keychain; a release cannot be signed." >&2
    exit 1
fi

# xcode-select may point at the Command Line Tools
if [ -z "${DEVELOPER_DIR:-}" ] && [ -d /Applications/Xcode.app ]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

if [ -n "$(git -C "$PROJECT_DIR" status --porcelain --untracked-files=no)" ]; then
    echo "Uncommitted changes in tracked files; a release must match a commit." >&2
    exit 1
fi

BUILD_NUMBER="$(git -C "$PROJECT_DIR" rev-list --count HEAD)"
COMMIT="$(git -C "$PROJECT_DIR" rev-parse --short HEAD)"

echo "==> Building $APP_NAME $VERSION (build $BUILD_NUMBER, $COMMIT), universal..."
# The log is opened before xcodebuild creates the folder: a fresh clone has no build/ yet.
mkdir -p "$(dirname "$OUT_DIR")"
xcodebuild -project "$PROJECT_DIR/FineTune.xcodeproj" \
    -scheme FineTune \
    -configuration Release \
    -derivedDataPath "$DERIVED_DIR" \
    -destination 'generic/platform=macOS' \
    CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= \
    ENABLE_HARDENED_RUNTIME=NO \
    CLANG_COVERAGE_MAPPING=NO ENABLE_CODE_COVERAGE=NO \
    DEPLOYMENT_POSTPROCESSING=YES STRIP_INSTALLED_PRODUCT=YES \
    MARKETING_VERSION="$VERSION" \
    CURRENT_PROJECT_VERSION="$BUILD_NUMBER" \
    build > "$OUT_DIR.log" 2>&1 || {
        grep -E "error:" "$OUT_DIR.log" | head -20
        echo "Build failed, full log: $OUT_DIR.log"
        exit 1
    }

STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
ditto "$DERIVED_DIR/Build/Products/Release/FineTune.app" "$STAGE/$APP_NAME.app"
ln -s /Applications "$STAGE/Applications"

echo "==> Signing with the $RELEASE_IDENTITY certificate..."
sign_with_release_identity "$STAGE/$APP_NAME.app"
require_release_signature "$STAGE/$APP_NAME.app"

echo "==> Checking for local paths and names..."
LEAKS="$(LC_ALL=C grep -r -a -l -i -F -e "$HOME" -e "$(id -un)" -e "$(id -F)" "$STAGE/$APP_NAME.app" || true)"
if [ -n "$LEAKS" ]; then
    echo "These files contain the home path or the user name:" >&2
    echo "${LEAKS//$STAGE\//}" >&2
    exit 1
fi

echo "==> Creating $DMG..."
# Only this release goes into the folder: the appcast lists what it finds there.
rm -rf "$OUT_DIR"
mkdir -p "$OUT_DIR"
hdiutil create -volname "$APP_NAME" -srcfolder "$STAGE" -format UDZO -ov "$DMG" >/dev/null

echo "==> Writing the appcast..."
# The release notes are this version's section of the changelog, without its pictures:
# they sit on lines of their own, and the update window is for reading, not for loading
# images from the network.
awk -v version="$VERSION" '
    /^## / { printing = (index($0, "## " version) == 1); next }
    /<picture>|<img / { next }
    printing { print }
' "$PROJECT_DIR/CHANGELOG.md" > "$OUT_DIR/FineTune-Neo.md"
if [ ! -s "$OUT_DIR/FineTune-Neo.md" ]; then
    echo "CHANGELOG.md has no section for $VERSION." >&2
    exit 1
fi
"$SPARKLE_BIN/generate_appcast" \
    --account "$SPARKLE_ACCOUNT" \
    --download-url-prefix "$REPO_URL/releases/download/v$VERSION/" \
    --link "$REPO_URL" \
    --embed-release-notes \
    -o "$OUT_DIR/appcast.xml" \
    "$OUT_DIR"
grep -q 'sparkle:edSignature=' "$OUT_DIR/appcast.xml" || {
    echo "The appcast carries no signature; is the Sparkle key in the keychain?" >&2
    exit 1
}
rm -f "$OUT_DIR/FineTune-Neo.md"

echo "Done: $DMG and $OUT_DIR/appcast.xml"
echo "Architectures: $(lipo -archs "$STAGE/$APP_NAME.app/Contents/MacOS/FineTune")"
shasum -a 256 "$DMG"
