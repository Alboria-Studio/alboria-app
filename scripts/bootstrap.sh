#!/bin/sh
# Generates AlboriaApp.xcodeproj from project.yml. Run it after cloning and whenever project.yml or
# the folder layout changes. Needs XcodeGen (brew install xcodegen).
set -eu

cd "$(dirname "$0")/.."

# The XcodeGen version this repository is checked with. Others usually work; a different one only
# warns, so a newer Homebrew release does not block anyone.
EXPECTED_XCODEGEN="2.49.0"

if ! command -v xcodegen >/dev/null 2>&1; then
  echo "XcodeGen is not installed. Install it with: brew install xcodegen" >&2
  exit 1
fi

installed="$(xcodegen --version | sed 's/^Version: //')"
if [ "$installed" != "$EXPECTED_XCODEGEN" ]; then
  echo "warning: XcodeGen $installed installed, the project is checked with $EXPECTED_XCODEGEN" >&2
fi

xcodegen generate --quiet
echo "Generated AlboriaApp.xcodeproj"
