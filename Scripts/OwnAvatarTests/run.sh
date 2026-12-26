#!/bin/sh
# Invited partner's own photo (PR #1 review r4851359098). Compiles the real
# DataPersistenceManager, sync engine and couple profile resource with stubs
# (Stubs.swift) and the CoupleSyncTests in-memory server, as a Mac Catalyst binary
# (needs the Xcode SDK; no simulator). All files go to a temporary home folder.
# Usage: Scripts/OwnAvatarTests/run.sh
set -e
HERE="$(cd "$(dirname "$0")" && pwd)"
APP="$HERE/../../BabyTown"
CORE="$HERE/../../GardenCore/Sources/GardenCore"
# Guard: the onboarding photo step still saves the way the tests do.
grep -q 'DataPersistenceManager.shared.savePartnerProfilePhoto(image)' "$APP/Views/Prelude/PartnerOnboardingFlow.swift"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/covela-own-avatar-tests.XXXXXX")"
# UserDefaults suites ignore the temporary home. The tests empty theirs, but macOS writes
# the empty files several seconds after they exit, so they are removed again later.
PREFS="$HOME/Library/Preferences"
RUN="$$-$(date +%s)"
SIGNED_OUT="$PREFS/com.covela.userdata.anonymous.plist"
[ -e "$SIGNED_OUT" ] && SIGNED_OUT=""
clean_prefs() { rm -f "$PREFS"/com.covela.userdata.own-avatar-test-"$RUN"-*.plist ${SIGNED_OUT:+"$SIGNED_OUT"}; }
trap 'rm -rf "$WORK"; clean_prefs; (sleep 30; clean_prefs) >/dev/null 2>&1 &' EXIT
SDK=$(xcrun --sdk macosx --show-sdk-path)
xcrun swiftc -swift-version 5 -target arm64-apple-ios17.0-macabi -sdk "$SDK" \
  -emit-library -static -emit-module -module-name GardenCore \
  -emit-module-path "$WORK/GardenCore.swiftmodule" -o "$WORK/libGardenCore.a" "$CORE"/*.swift
set --   # the models DataPersistenceManager stores
for model in ArchiveBundle BreakupReconnectInvite CouplePlaylistTrack CoupleProfile DaySection LetterBlock MemoryCanvas Moment Pet PetEconomy \
  PetRoomLayoutState PetShopCatalog PetTrickTraining PolaroidEntry PreludeCapture PreludeChapter PreludeGiftSong ProfileNoteMood ProfileSticker PromptModels RelationshipStage SpecialDate UserLetter; do
  set -- "$@" "$APP/Models/$model.swift"
done
xcrun swiftc -swift-version 5 -suppress-warnings -default-isolation MainActor -target arm64-apple-ios17.0-macabi -sdk "$SDK" \
  -Fsystem "$SDK/System/iOSSupport/System/Library/Frameworks" -I "$SDK/System/iOSSupport/usr/include" \
  -L "$SDK/System/iOSSupport/usr/lib" -I "$WORK" -L "$WORK" -lGardenCore -o "$WORK/tests" \
  "$APP/Services/DataPersistenceManager.swift" \
  "$APP/Services/CovelaUserScope.swift" \
  "$APP/Services/CovelaMediaPath.swift" \
  "$APP/Services/PartnerInvite.swift" \
  "$APP/Services/Sync/CoupleSyncEngine.swift" \
  "$APP/Services/Sync/CoupleSyncResource.swift" \
  "$APP/Services/Sync/CoupleSyncState.swift" \
  "$APP/Services/Sync/SyncMedia.swift" \
  "$APP/Services/Sync/SyncIDCodec.swift" \
  "$APP/Services/Sync/Resources/CoupleProfileSyncResource.swift" \
  "$APP/Services/Sync/Resources/MomentsSyncResource.swift" \
  "$APP/Theme/ColorTheme.swift" \
  "$@" \
  "$HERE/Stubs.swift" "$HERE/../CoupleSyncTests/FakeServer.swift" "$HERE/main.swift"
mkdir -p "$WORK/home"
CFFIXED_USER_HOME="$WORK/home" HOME="$WORK/home" OWN_AVATAR_TEST_HOME="$WORK/home" OWN_AVATAR_TEST_RUN="$RUN" "$WORK/tests"
