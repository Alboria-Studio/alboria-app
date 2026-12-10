#!/bin/sh
# The check every pull request passes before it is opened: generates the project, builds the three
# configurations (DEV, published, optimised DEV) and runs the unit tests in the DEV build. It is what
# the CI workflow runs too. Exit code 0 means everything passed.
set -eu

cd "$(dirname "$0")/.."

DERIVED="build/DerivedData"
LOG_DIR="build/check-logs"
mkdir -p "$LOG_DIR"

./scripts/bootstrap.sh

# How the DEV builds are signed (Config/DevSigning.xcconfig): ALBORIA_DEV_SIGNING=adhoc in the
# environment overrides the project's choice, for a Mac without the team's account in Xcode and for CI.
SIGNING=""
if [ -n "${ALBORIA_DEV_SIGNING:-}" ]; then SIGNING="ALBORIA_DEV_SIGNING=$ALBORIA_DEV_SIGNING"; fi

# xcodebuild is noisy: each step's full log goes to build/check-logs, and on failure its tail is shown.
# -allowProvisioningUpdates lets automatic signing register the DEV app with the team's account.
run() {
  name="$1"; shift
  log="$LOG_DIR/$name.log"
  printf '%-34s' "$name"
  if xcodebuild -project AlboriaApp.xcodeproj -derivedDataPath "$DERIVED" -allowProvisioningUpdates $SIGNING "$@" >"$log" 2>&1; then
    echo "ok"
  else
    echo "FAILED (full log: $log)"
    grep -E "error:|failed|FAILED" "$log" | tail -20
    exit 1
  fi
}

run "build Debug (DEV)"         -scheme "Alboria App (DEV)" -configuration Debug build
run "build Release-DEV"         -scheme "Alboria App (DEV)" -configuration Release-DEV build
run "build Release (published)" -scheme "Alboria App" -configuration Release build
run "unit tests (DEV)"          -scheme "Alboria App (DEV)" -configuration Debug test

# The two identities must never meet: different identifiers, and the DEV flag only on DEV builds.
plist() { /usr/libexec/PlistBuddy -c "Print $2" "$1/Contents/Info.plist"; }
DEV_APP="$DERIVED/Build/Products/Debug/Alboria App (DEV).app"
PUB_APP="$DERIVED/Build/Products/Release/Alboria App.app"
printf '%-34s' "identities"
if [ "$(plist "$DEV_APP" CFBundleIdentifier)" = "org.alboria.app.dev" ] \
  && [ "$(plist "$PUB_APP" CFBundleIdentifier)" = "org.alboria.app" ] \
  && [ "$(plist "$DEV_APP" AlboriaDevBuild)" = "YES" ] \
  && [ "$(plist "$PUB_APP" AlboriaDevBuild)" = "NO" ] \
  && [ "$(plist "$DEV_APP" AlboriaUpdaterEnabled)" = "NO" ]; then
  echo "ok"
else
  echo "FAILED: the DEV and published bundles do not carry their own identities"
  exit 1
fi

printf '%-34s' "Apple Silicon only"
for app in "$DEV_APP" "$PUB_APP"; do
  exe="$app/Contents/MacOS/$(plist "$app" CFBundleExecutable)"
  if [ "$(lipo -archs "$exe")" != "arm64" ]; then
    echo "FAILED: $exe is $(lipo -archs "$exe")"
    exit 1
  fi
done
echo "ok"

echo "All checks passed."
