#!/bin/sh
# BAB-147 couple profile sync regression tests.
# Compiles the real sync engine, couple profile and moments resources with test stubs
# and runs them as a Mac Catalyst binary (needs the Xcode SDK; no simulator).
# Usage: Scripts/CoupleSyncTests/run.sh
set -e
HERE="$(cd "$(dirname "$0")" && pwd)"
APP="$HERE/../../BabyTown"
OUT="${TMPDIR:-/tmp}/covela-couple-sync-tests"
# Guard: the HomeViewModel stub mirrors the real founding prompts and predicate.
grep -q '"When we first met",' "$APP/ViewModels/HomeViewModel.swift"
grep -q '"When we became official"' "$APP/ViewModels/HomeViewModel.swift"
grep -q 'return foundingPrompts.contains(prompt)' "$APP/ViewModels/HomeViewModel.swift"
# Mac Catalyst, so the real Moment / MomentsSyncResource (UIKit) compile too.
SDK=$(xcrun --sdk macosx --show-sdk-path)
xcrun swiftc -swift-version 5 -default-isolation MainActor -target arm64-apple-ios17.0-macabi -sdk "$SDK" \
  -Fsystem "$SDK/System/iOSSupport/System/Library/Frameworks" -I "$SDK/System/iOSSupport/usr/include" \
  -L "$SDK/System/iOSSupport/usr/lib" -o "$OUT" \
  "$APP/Services/Sync/CoupleSyncEngine.swift" \
  "$APP/Services/Sync/CoupleSyncResource.swift" \
  "$APP/Services/Sync/CoupleSyncState.swift" \
  "$APP/Services/Sync/SyncMedia.swift" \
  "$APP/Services/Sync/Resources/CoupleProfileSyncResource.swift" \
  "$APP/Services/Sync/Resources/MomentsSyncResource.swift" \
  "$APP/Services/Sync/SyncIDCodec.swift" \
  "$APP/Models/Moment.swift" \
  "$APP/Services/CovelaMediaPath.swift" \
  "$HERE/Stubs.swift" "$HERE/FakeServer.swift" "$HERE/main.swift"
"$OUT"
