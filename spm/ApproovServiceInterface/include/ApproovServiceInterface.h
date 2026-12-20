#import <Foundation/Foundation.h>

// The part of ApproovService that the Swift sources call, for the SwiftPM build only.
//
// SwiftPM does not allow Swift and Objective-C in one target, and the Objective-C target depends
// on the Swift one, so the Swift target cannot import ios/ApproovService.h. This target only
// declares the class, and the linker finds it in the Objective-C target. The linker does not check
// methods: one that ios/ApproovService.h does not have fails when it is called. A Jest test checks
// that the declarations match that header.
//
// The declaration has a name of its own, because a Swift file that also imports the Objective-C
// target would otherwise see two different ApproovService interfaces, which does not compile.
__attribute__((objc_runtime_name("ApproovService"))) NS_SWIFT_NAME(ApproovService)
@interface ApproovServiceInterface : NSObject

+ (BOOL)sharedUseApproovStatusIfNoToken;
+ (NSMutableSet<NSString *> * _Nullable)sharedExclusionURLRegexs;
+ (BOOL)sharedApproovEnabled;
+ (NSString * _Nullable)getInstallMessageSignature:(NSString * _Nonnull)message;
+ (NSString * _Nullable)getAccountMessageSignature:(NSString * _Nonnull)message;

@end
