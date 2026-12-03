#!/bin/bash

# Runs the mini-SDK tests against the REAL Swift bridge.
#
# run_mini_sdk_native_tests.sh links the Objective-C service with a stub of the
# Swift bridge (tests/ios/native/TestSupport), so its tests can drive the
# mutator decisions directly. This script links the same Objective-C service with
# the real Swift sources instead: ApproovServiceMutatorBridge, PolicyMutator, the
# standard decisions and the default message signer. The tests here check the
# Objective-C service and the Swift bridge together.
#
# Steps:
#   1. Write a module map so that Swift can import Approov from the mini-SDK header.
#   2. Compile the RawStructuredFieldValues stub as its own Swift module, as
#      run_policy_mutator_tests.sh does.
#   3. Compile the real Swift sources as the module approov_service_react_native.
#      This gives an object file and the generated Objective-C header
#      approov_service_react_native-Swift.h.
#   4. Compile the Objective-C service, the mini-SDK and the tests with clang. The
#      generated header comes first on the include path, so clang uses it instead
#      of the stub header in tests/ios/native/TestSupport.
#   5. Link with swiftc, which adds the Swift runtime, and run the tests.

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
TEST_ROOT="$REPO_ROOT/tests/ios/native-mini-sdk"
TEST_SUPPORT="$REPO_ROOT/tests/ios/native/TestSupport"
SWIFT_TEST_SUPPORT="$REPO_ROOT/tests/ios/swift/TestSupport"
MINI_SDK_ROOT=""
for candidate in \
  "$REPO_ROOT/../../core-service-layers-testing/mini-sdk-3.7.0/ios" \
  "$REPO_ROOT/../core-service-layers-testing/mini-sdk-3.7.0/ios"; do
  if [ -d "$candidate" ]; then
    MINI_SDK_ROOT="$(cd "$candidate" && pwd)"
    break
  fi
done
if [ -z "$MINI_SDK_ROOT" ]; then
  echo "core-service-layers-testing mini-sdk not found" >&2
  exit 1
fi
BUILD_DIR="${TMPDIR:-/tmp}/approov-native-mini-sdk-real-bridge-tests"
APPROOV_MODULE_DIR="$BUILD_DIR/ApproovModule"
RAW_SFV_MODULE_DIR="$BUILD_DIR/RawStructuredFieldValues"
SWIFT_MODULE_DIR="$BUILD_DIR/SwiftModule"
GENERATED_DIR="$BUILD_DIR/Generated"
OBJECT_DIR="$BUILD_DIR/Objects"
APP_DIR="$BUILD_DIR/ApproovNativeMiniSDKRealBridgeTests.app"
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
BINARY="$MACOS_DIR/ApproovNativeMiniSDKRealBridgeTests"

# Swift and clang build for the same macOS target. A low deployment version lets
# the binary also run on an older CI runner.
TARGET="$(uname -m)-apple-macos12.0"

rm -rf "$OBJECT_DIR" "$GENERATED_DIR"
mkdir -p "$APPROOV_MODULE_DIR" "$RAW_SFV_MODULE_DIR" "$SWIFT_MODULE_DIR" \
  "$GENERATED_DIR" "$OBJECT_DIR" "$MACOS_DIR" "$BUILD_DIR/TestHeaders/Approov"
ln -sf "$MINI_SDK_ROOT/Sources/Approov/include/Approov.h" \
  "$BUILD_DIR/TestHeaders/Approov/Approov.h"

cat > "$CONTENTS_DIR/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key>
  <string>ApproovNativeMiniSDKRealBridgeTests</string>
  <key>CFBundleIdentifier</key>
  <string>io.approov.reactnative.tests.minisdk</string>
  <key>CFBundleName</key>
  <string>ApproovNativeMiniSDKRealBridgeTests</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>1.0</string>
  <key>CFBundleVersion</key>
  <string>1</string>
</dict>
</plist>
EOF

# 1. The Approov module for Swift, from the mini-SDK header. Only swiftc gets this
#    directory. clang includes the header directly, as the stub suite does.
cat > "$APPROOV_MODULE_DIR/module.modulemap" <<EOF
module Approov {
  header "$MINI_SDK_ROOT/Sources/Approov/include/Approov.h"
  export *
}
EOF

# The Swift sources call the Objective-C class ApproovService. In the pod, Swift
# sees it through the module of the pod. Here a bridging header supplies it.
cat > "$BUILD_DIR/ApproovServiceBridgingHeader.h" <<'EOF'
#import "ios/ApproovService.h"
EOF

# 2. The RawStructuredFieldValues stub module.
xcrun swiftc \
  -parse-as-library \
  -emit-module \
  -emit-object \
  -module-name RawStructuredFieldValues \
  -target "$TARGET" \
  "$SWIFT_TEST_SUPPORT/RawStructuredFieldValuesStub.swift" \
  -emit-module-path "$RAW_SFV_MODULE_DIR/RawStructuredFieldValues.swiftmodule" \
  -o "$RAW_SFV_MODULE_DIR/RawStructuredFieldValuesStub.o"

# 3. The real Swift bridge and the Swift sources it uses. ApproovServiceStub.swift
#    is not compiled: Swift calls the real Objective-C ApproovService.
xcrun swiftc \
  -parse-as-library \
  -whole-module-optimization \
  -emit-object \
  -emit-module \
  -module-name approov_service_react_native \
  -target "$TARGET" \
  -I "$APPROOV_MODULE_DIR" \
  -I "$RAW_SFV_MODULE_DIR" \
  -import-objc-header "$BUILD_DIR/ApproovServiceBridgingHeader.h" \
  -Xcc -I"$REPO_ROOT" \
  -Xcc -I"$TEST_SUPPORT" \
  -emit-module-path "$SWIFT_MODULE_DIR/approov_service_react_native.swiftmodule" \
  -emit-objc-header-path "$GENERATED_DIR/approov_service_react_native-Swift.h" \
  "$REPO_ROOT/ios/ApproovURLSession/ApproovRequestMutations.swift" \
  "$REPO_ROOT/ios/ApproovURLSession/ApproovServiceError.swift" \
  "$REPO_ROOT/ios/ApproovURLSession/ApproovServiceMutator.swift" \
  "$REPO_ROOT/ios/ApproovServiceMutatorBridge.swift" \
  "$REPO_ROOT/ios/ApproovURLSession/ApproovDefaultMessageSigning.swift" \
  "$REPO_ROOT/ios/ApproovURLSession/PolicyMutator.swift" \
  "$REPO_ROOT/ios/ApproovURLSession/util/http-sfv/SFV.swift" \
  "$REPO_ROOT/ios/ApproovURLSession/util/http-sfv/StringItem.swift" \
  "$REPO_ROOT/ios/ApproovURLSession/util/sig/ComponentProvider.swift" \
  "$REPO_ROOT/ios/ApproovURLSession/util/sig/SignatureBaseBuilder.swift" \
  "$REPO_ROOT/ios/ApproovURLSession/util/sig/SignatureParameters.swift" \
  -o "$OBJECT_DIR/approov_service_react_native.o"

# 4. The Objective-C sources. The generated header directory comes first, so
#    "approov_service_react_native-Swift.h" is the real one, not the stub. The
#    TestSupport directory still supplies the React header stub and ApproovPropsStub.m.
#    This step does not compile ApproovServiceMutatorBridgeStub.m.
CLANG_FLAGS=(
  -target "$TARGET"
  -fobjc-arc
  -fblocks
  -fmodules
  -DDEBUG=1
  -I"$GENERATED_DIR"
  -I"$REPO_ROOT"
  -I"$REPO_ROOT/ios"
  -I"$BUILD_DIR/TestHeaders"
  -I"$TEST_ROOT"
  -I"$MINI_SDK_ROOT/Sources/Approov/include"
  -I"$TEST_SUPPORT"
  -I"$MINI_SDK_ROOT/Sources/MiniSDKTestSupport/include"
)
OBJC_SOURCES=(
  "$TEST_ROOT/ApproovNativeMiniSDKRealBridgeTestsCombined.m"
  "$MINI_SDK_ROOT/Sources/Approov/Approov.m"
  "$MINI_SDK_ROOT/Sources/MiniSDKTestSupport/MiniSDKTestSupport.m"
  "$REPO_ROOT/ios/ApproovPinningDelegate.m"
  "$TEST_SUPPORT/ApproovPropsStub.m"
  "$REPO_ROOT/ios/ApproovUtils.m"
  "$REPO_ROOT/ios/ApproovMockURLProtocol.m"
  "$REPO_ROOT/ios/RSSwizzle.m"
  "$REPO_ROOT/ios/ApproovRCTInterceptor.m"
)
for source in "${OBJC_SOURCES[@]}"; do
  xcrun clang "${CLANG_FLAGS[@]}" -c "$source" \
    -o "$OBJECT_DIR/$(basename "$source" .m).o"
done

# 5. Link with swiftc, which adds the Swift runtime libraries.
xcrun swiftc \
  -target "$TARGET" \
  "$OBJECT_DIR"/*.o \
  "$RAW_SFV_MODULE_DIR/RawStructuredFieldValuesStub.o" \
  -framework Foundation \
  -framework Security \
  -o "$BINARY"

"$BINARY"
