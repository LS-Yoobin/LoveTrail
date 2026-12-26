#!/bin/zsh
# Timeline time zone display (QA 2026-11-27). Compiles the real Models/DaySection.swift
# (or the file given as $1), Models/SpecialDate.swift (or $2), HomeTimelineOrdering and
# GardenCore's NotificationPlanner with minimal stubs, runs on macOS.
HERE=${0:A:h}; APP=${HERE:h:h}/BabyTown
SRC=${1:-$APP/Models/DaySection.swift}
SPECIAL=${2:-$APP/Models/SpecialDate.swift}
CORE=${HERE:h:h}/GardenCore/Sources/GardenCore
export DEVELOPER_DIR=${DEVELOPER_DIR:-$HOME/Downloads/Xcode.app/Contents/Developer}
OUT="${TMPDIR:-/tmp}/covela-timeline-tz-tests"
xcrun swiftc -swift-version 5 -o "$OUT" "$SRC" "$SPECIAL" \
  "$APP/Models/HomeTimelineOrdering.swift" "$CORE/NotificationPlanner.swift" "$CORE/NotificationQuietHours.swift" \
  "$HERE/Stubs.swift" "$HERE/main.swift" 2>&1 | grep -E "error" && exit 1
fail=0
for tz in Asia/Seoul America/Los_Angeles America/New_York Europe/Berlin Pacific/Honolulu; do
  TZ=$tz LANG=en_US.UTF-8 "$OUT" -AppleLocale en_US || fail=1
done
exit $fail
