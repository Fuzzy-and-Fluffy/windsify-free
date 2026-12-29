#!/bin/zsh
# Run from a clean public export. Keep the product and test host names intact.
set -euo pipefail
cd "${0:A:h:h}"
tag=${1:?Usage: build-free-release.sh free-vX.Y.Z}
[[ "$tag" =~ '^free-v[0-9]+\.[0-9]+\.[0-9]+$' ]] || exit 64
archive="$PWD/Windsify-Free-${tag#free-v}-unsigned.zip"
[[ ! -e "$archive" ]] || exit 65
source scripts/build-output.sh
trap cleanup_output EXIT
start_output "$PWD/build"
work="$WINDSIFY_BUILD_ROOT"

xcodegen generate
derived=$(scripts/xcode.sh free-release --derived-data)
scripts/xcode.sh free-release -project WindsifyFree.xcodeproj -scheme WindsifyFree \
  -configuration Release -destination 'generic/platform=macOS' \
  ARCHS='arm64 x86_64' ONLY_ACTIVE_ARCH=NO \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO \
  GCC_GENERATE_DEBUGGING_SYMBOLS=NO DEBUG_INFORMATION_FORMAT= \
  'OTHER_SWIFT_FLAGS=$(inherited) -file-prefix-map "$(SRCROOT)=."' \
  'OTHER_LDFLAGS=$(inherited) -Wl,-oso_prefix,$(SRCROOT)/ -Wl,-no_uuid -Wl,-no_adhoc_codesign' \
  build

app='Windsify Mac.app'
/usr/bin/ditto "$derived/Build/Products/Release/WindsifyMac.app" "$work/$app"
cd "$work"
[[ "$(/usr/bin/plutil -extract CFBundleShortVersionString raw -o - "$app/Contents/Info.plist")" == "${tag#free-v}" ]] || {
  print -u2 "Free tag does not match the built app version"
  exit 66
}
architectures=$(/usr/bin/lipo -archs "$app/Contents/MacOS/WindsifyMac")
if [[ "$architectures" != "arm64 x86_64" && "$architectures" != "x86_64 arm64" ]]; then
  print -u2 "Expected arm64 and x86_64, got $architectures"
  exit 66
fi
mach_load_commands=$(/usr/bin/otool -arch all -l "$app/Contents/MacOS/WindsifyMac")
if [[ "$mach_load_commands" == *LC_CODE_SIGNATURE* || -e "$app/Contents/_CodeSignature" ]]; then
  print -u2 "Expected unsigned Free app"
  exit 66
fi
/usr/bin/zip -qryX "$archive" "$app"
