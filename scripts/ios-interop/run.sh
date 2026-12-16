#!/usr/bin/env bash
# Run with a separate, trusted checkout of JosssphZhou/poki.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
poki="${1:?Pass the path to an existing Poki source checkout}"
revision=5d37f720f30e091bc5b706adba455b40791a378f
if [[ "$(git -C "$poki" rev-parse HEAD)" != "$revision" ]]; then
  echo "Notice: reference data used Poki $revision" >&2
fi
core="$poki/native/ios/PokiCore"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
cp -R "$core"/{Package.swift,Sources,Tests} "$tmp/"
cp "$here"/../../iOS/Sources/BlinkDiveMobileCore/PhonePlan.swift "$here"/Interop.swift "$tmp"/Tests/PokiCoreTests/
swift test -j 4 --package-path "$tmp" --filter 'PathTests.testBlinkDive'
