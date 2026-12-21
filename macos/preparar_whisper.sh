#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
SOURCE="${1:?Informe a pasta do código oficial whisper.cpp v1.9.6}"
SOURCE="$(cd "$SOURCE" && pwd)"
OUTPUT="$PWD/ios/Vendor"
WORK="$PWD/.build/whisper"
mkdir -p "$OUTPUT" "$WORK/headers"
cp "$SOURCE/include/whisper.h" "$SOURCE/ggml/include/"*.h "$WORK/headers/"
printf 'module whisper { header "whisper.h" export * link framework "Accelerate" link framework "Metal" link framework "MetalKit" link framework "Foundation" link "c++" }\n' > "$WORK/headers/module.modulemap"
for PLATFORM in iphoneos iphonesimulator; do
  ARCHITECTURES=arm64
  if [[ "$PLATFORM" == iphonesimulator ]]; then ARCHITECTURES='arm64;x86_64'; fi
  cmake -S "$SOURCE" -B "$WORK/$PLATFORM" -G Xcode \
    -DCMAKE_SYSTEM_NAME=iOS -DCMAKE_OSX_SYSROOT="$PLATFORM" \
    -DCMAKE_OSX_ARCHITECTURES="$ARCHITECTURES" -DCMAKE_OSX_DEPLOYMENT_TARGET=26.0 \
    -DCMAKE_XCODE_ATTRIBUTE_CODE_SIGNING_ALLOWED=NO -DBUILD_SHARED_LIBS=OFF \
    -DWHISPER_BUILD_TESTS=OFF -DWHISPER_BUILD_EXAMPLES=OFF -DWHISPER_BUILD_SERVER=OFF \
    -DGGML_NATIVE=OFF -DGGML_OPENMP=OFF -DGGML_METAL=ON \
    -DGGML_METAL_EMBED_LIBRARY=ON
  cmake --build "$WORK/$PLATFORM" --config Release -j 4
  LIBRARIES=()
  while IFS= read -r LIBRARY; do LIBRARIES+=("$LIBRARY"); done < <(find "$WORK/$PLATFORM" -path '*/Release-*/*.a' -type f)
  xcrun libtool -static -o "$WORK/$PLATFORM/libwhisper.a" "${LIBRARIES[@]}"
done
STAGING="$(mktemp -d "$OUTPUT/.whisper.XXXXXX")"
xcodebuild -create-xcframework \
  -library "$WORK/iphoneos/libwhisper.a" -headers "$WORK/headers" \
  -library "$WORK/iphonesimulator/libwhisper.a" -headers "$WORK/headers" \
  -output "$STAGING/whisper.xcframework"
if [[ -e "$OUTPUT/whisper.xcframework" ]]; then
  mv "$OUTPUT/whisper.xcframework" "$STAGING/previous.xcframework"
fi
mv "$STAGING/whisper.xcframework" "$OUTPUT/whisper.xcframework"
cp "$SOURCE/LICENSE" "$OUTPUT/whisper-LICENSE"
