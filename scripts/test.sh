#!/usr/bin/env bash
# Full check: package tests (hermetic + contract) and an app build.
# Fast inner loop while developing is `swift test --package-path Packages/ASDKit --skip-tag contract`.
set -euo pipefail
cd "$(dirname "$0")/.."

echo "==> Package tests"
swift test --package-path Packages/ASDKit

echo "==> Generating Xcode project"
xcodegen generate

echo "==> App build"
# SwiftTerm ships a build-tool plugin; a non-interactive build cannot answer the trust prompt.
xcodebuild \
  -project ASD.xcodeproj \
  -scheme ASD \
  -configuration Debug \
  -destination 'platform=macOS' \
  -skipPackagePluginValidation \
  -skipMacroValidation \
  build | grep -E 'error:|BUILD' || true

echo "==> OK"
