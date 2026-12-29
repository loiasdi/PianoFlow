#!/bin/bash
# SDK-only compilation; does not install an app or require a signing team.
set -eo pipefail
cd "$(dirname "$0")"/../..
sdk=${1:-iphoneos}
case "$sdk" in
  iphoneos|iphonesimulator) ;;
  *) echo "usage: $0 [iphoneos|iphonesimulator]"; exit 2;;
esac
xcodebuild -project mobile/PianoFlowMobile.xcodeproj -target PianoFlowMobile \
  -configuration Release -sdk "$sdk" SYMROOT="$PWD/build/ios/products" \
  OBJROOT="$PWD/build/ios/objects-$sdk" CODE_SIGNING_ALLOWED=NO build
