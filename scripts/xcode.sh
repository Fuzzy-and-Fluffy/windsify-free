#!/bin/zsh
# One entry point for command-line builds, including staged XCTest runs.
set -euo pipefail

root=${0:A:h:h}
slot=${1:?Expected a build purpose}
shift
outputs=${WINDSIFY_BUILD_ROOT:-"$root/build"}
[[ $outputs == /* ]] || { print -u2 "WINDSIFY_BUILD_ROOT must be absolute"; exit 64; }
derived="$outputs/$slot"
packages="$derived/SourcePackages"
lock=()

case "$slot" in
  pro|support|install)
    # XcodeGen pins versions in the spec. Generated projects may not yet
    # have a Package.resolved. Key only on package declarations.
    cache=${WINDSIFY_PACKAGE_ROOT:-"$HOME/Library/Caches/Windsify"}
    [[ $cache == /* ]] || { print -u2 "WINDSIFY_PACKAGE_ROOT must be absolute"; exit 64; }
    version=$(awk '$1 == "Sparkle:" {sparkle=1; next}
      sparkle && $1 == "exactVersion:" {print $2; sparkle=0}' "$root/project.yml")
    [[ $version =~ '^[0-9]+[.][0-9]+[.][0-9]+$' ]] || {
      print -u2 "Expected one exact Sparkle version in project.yml"; exit 65
    }
    packages="$cache/sparkle-$version/SourcePackages"
    # Two cold resolutions can race. Keep the lock while Xcode can read
    # or mutate the checkout, including artifact extraction and copying.
    lock=(/usr/bin/lockf -k "$packages.lock" python3 -IB
          "$root/scripts/checked-package.py" "$packages" "$version" "$slot")
    ;;
  free|free-release|test-pro|test-free|release) ;; # No packages or private archive
  *) print -u2 "Unknown build purpose: $slot"; exit 64 ;;
esac

if [[ $# == 1 && $1 == --derived-data ]]; then
  print -r -- "$derived"
  exit 0
fi
for arg in "$@"; do
  case "$arg" in
    -derivedDataPath*|-clonedSourcePackagesDirPath*) print -u2 "Use the cache environment variables"; exit 64 ;;
  esac
done
mkdir -p "$derived" "$packages"
exec "${lock[@]}" xcodebuild -derivedDataPath "$derived" -clonedSourcePackagesDirPath "$packages" "$@"
