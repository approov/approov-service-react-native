// The tests inspect file-private service state. Compile the service and test
// in one translation unit so those symbols remain private to the test binary.
// This unit links with the real Swift bridge, not with the bridge stub. It uses
// only the helpers of ApproovNativeMiniSDKTests.m, not its tests, which need the
// bridge stub. Some of these helpers are not used here.
#import "ios/ApproovService.m"
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wunused-function"
#define APPROOV_MINI_SDK_HELPERS_ONLY 1
#import "ApproovNativeMiniSDKTests.m"
#undef APPROOV_MINI_SDK_HELPERS_ONLY
#pragma clang diagnostic pop
#import "ApproovNativeMiniSDKRealBridgeTests.m"
