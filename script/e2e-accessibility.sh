#!/bin/sh
# Builds Slate (ad-hoc) and runs the Accessibility-flow E2E suite against the real app.
# Prereqs: the runner (your terminal) has Accessibility + Screen Recording.
# For the trusted-path test, grant Slate Accessibility once after each rebuild.
set -e
cd "$(dirname "$0")/.."
xcodebuild -project Slate.xcodeproj -scheme Slate -configuration Debug build CODE_SIGNING_ALLOWED=NO | tail -1
cd E2E
SLATE_APP="$(cd ..; pwd)/tmp/Slate.dst/Applications/Slate.app" swift test "$@"
