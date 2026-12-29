#!/bin/bash
# Both workflows use this exact Xcode build and XcodeGen archive.
set -euo pipefail

export DEVELOPER_DIR=/Applications/Xcode_26.6.app/Contents/Developer
[[ -d "$DEVELOPER_DIR" ]] || { echo "Missing Xcode 26.6" >&2; exit 1; }
version=$(xcodebuild -version)
echo "$version"
[[ "$version" == $'Xcode 26.6\nBuild version 17F113' ]] || exit 1

tools=$(mktemp -d "$RUNNER_TEMP/free-tools.XXXXXX")
cd "$tools"
curl --fail --silent --show-error --location --proto '=https' --proto-redir '=https' \
  https://github.com/yonaskolb/XcodeGen/releases/download/2.45.4/xcodegen.zip -o xcodegen.zip
echo '090ec29491aad50aec10631bf6e62253fed733c50f3aab0f5ffc86bc170bdbef  xcodegen.zip' | shasum -a 256 -c -
unzip -q xcodegen.zip
generator="$tools/xcodegen/bin/xcodegen"
[[ -x "$generator" ]] || exit 1
version=$("$generator" --version)
echo "$version"
[[ "$version" == 'Version: 2.45.4' ]] || exit 1

echo "DEVELOPER_DIR=$DEVELOPER_DIR" >> "$GITHUB_ENV"
echo "$tools/xcodegen/bin" >> "$GITHUB_PATH"
