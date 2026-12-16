#!/usr/bin/env bash

set -euo pipefail

: "${IOS_SDK_PATH:?IOS_SDK_PATH must point to the iPhone simulator SDK}"

driver="clang"
if [ "$(basename "$0")" = "clang++" ]; then
  driver="clang++"
fi

exec xcrun --sdk iphonesimulator "$driver" \
  -target arm64-apple-ios13.0-simulator \
  -isysroot "$IOS_SDK_PATH" \
  -mios-simulator-version-min=13.0 \
  "$@"
