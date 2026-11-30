#!/bin/sh
# Legacy date plan import (PR #1 review r4712198743). Compiles the real DatePlanStore
# and DatePlan with stubs; all files live in a temporary folder.
set -e
HERE="$(cd "$(dirname "$0")" && pwd)"
APP="$HERE/../../BabyTown"
OUT="${TMPDIR:-/tmp}/covela-dateplan-tests"
swiftc -swift-version 5 -default-isolation MainActor -o "$OUT" \
  "$APP/Services/DatePlanStore.swift" "$APP/Models/DatePlan.swift" \
  "$HERE/Stubs.swift" "$HERE/main.swift"
"$OUT"
