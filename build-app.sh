#!/bin/sh
# Builds dist/Relay.app: the Go helper and the Swift app, sandboxed, hardened,
# and signed with a stable local identity so the Keychain item keeps trusting
# each new build.
#
#   ./build-app.sh            build dist/Relay.app
#   ./build-app.sh --install  also replace /Applications/Relay.app
set -eu

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
DIST="$ROOT/dist"
IDENTITY_FILE="$ROOT/.signing-identity"
if [ -n "${RELAY_SIGNING_IDENTITY:-}" ]; then
    IDENTITY=$RELAY_SIGNING_IDENTITY
elif [ -f "$IDENTITY_FILE" ]; then
    IDENTITY=$(cat "$IDENTITY_FILE")
else
    IDENTITY=-
    echo "No signing identity: ad-hoc build. The Keychain will ask again after every rebuild." >&2
fi

mkdir -p "$DIST"
STAGE=$(mktemp -d "$DIST/.build.XXXXXX")
trap 'rm -rf "$STAGE"' EXIT INT TERM

echo "==> relay-core (Go)"
(cd "$ROOT/helper" && GOTOOLCHAIN=auto CGO_ENABLED=0 GOOS=darwin GOARCH=arm64 \
    go build -trimpath -buildvcs=false -ldflags='-s -w' -o "$STAGE/relay-core" .)

echo "==> Relay (Swift)"
swift build --package-path "$ROOT/App" --configuration release --triple arm64-apple-macosx26.0 >/dev/null
BIN=$(swift build --package-path "$ROOT/App" --configuration release --triple arm64-apple-macosx26.0 --show-bin-path)

APP="$STAGE/Relay.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Helpers" "$APP/Contents/Resources"
cp "$BIN/Relay" "$APP/Contents/MacOS/Relay"
cp "$STAGE/relay-core" "$APP/Contents/Helpers/relay-core"
cp "$ROOT/App/Resources/Info.plist" "$APP/Contents/Info.plist"
# The Relay Sign-in extension for Chrome, for the user to add from Finder.
ditto "$ROOT/browser/chrome" "$APP/Contents/Resources/Relay Sign-in for Chrome"
if [ -f "$ROOT/App/Resources/Relay.icns" ]; then
    cp "$ROOT/App/Resources/Relay.icns" "$APP/Contents/Resources/Relay.icns"
fi
chmod 755 "$APP/Contents/MacOS/Relay" "$APP/Contents/Helpers/relay-core"
plutil -lint "$APP/Contents/Info.plist" >/dev/null

if [ "$IDENTITY" = "-" ]; then TS=--timestamp=none; else TS=--timestamp=none; fi
# Nested code first, then the bundle. Never --deep.
codesign --force --options runtime $TS --sign "$IDENTITY" \
    --identifier io.github.diamondplated.Relay.core \
    --entitlements "$ROOT/App/Resources/Helper.entitlements" "$APP/Contents/Helpers/relay-core"
codesign --force --options runtime $TS --sign "$IDENTITY" \
    --entitlements "$ROOT/App/Resources/Relay.entitlements" "$APP"
codesign --verify --strict --deep --verbose=1 "$APP"
codesign -d --entitlements - "$APP" 2>/dev/null | grep -q 'app-sandbox'
codesign -d --entitlements - "$APP/Contents/Helpers/relay-core" 2>/dev/null | grep -q 'inherit'

rm -rf "$DIST/Relay.app"
mv "$APP" "$DIST/Relay.app"
echo "$DIST/Relay.app"

if [ "${1:-}" = "--install" ]; then
    osascript -e 'tell application id "io.github.diamondplated.Relay" to quit' >/dev/null 2>&1 || true
    sleep 1
    rm -rf /Applications/Relay.app
    ditto "$DIST/Relay.app" /Applications/Relay.app
    echo "/Applications/Relay.app"
fi
