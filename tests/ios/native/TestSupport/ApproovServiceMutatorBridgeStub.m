#import "approov_service_react_native-Swift.h"
#import "Approov/Approov.h"
#import "ios/ApproovService.h"

static void (^gProcessRequestHandler)(NSMutableURLRequest *, NSString *, NSString *);
static BOOL (^gFetchTokenHandler)(id, NSString *, NSError **);
static BOOL (^gHeaderSubstitutionHandler)(id, NSString *, NSError **);
static BOOL (^gQueryParamSubstitutionHandler)(id, NSString *, NSError **);
static BOOL (^gPinningHandler)(NSURLRequest *);

// Call records for the mutator-selection helpers, so tests can assert that
// ApproovService.m actually reaches them.
static NSUInteger gResetToDefaultCount = 0;
static NSUInteger gSetPolicyMutatorCount = 0;
static int32_t gLastPolicyMutatorMask = 0;
static BOOL gLastPolicyMutatorSign = NO;
static NSString *gLastPolicyMutatorSignatureMode = nil;
static BOOL gIsDefaultMutator = YES;

@implementation ApproovServiceMutatorBridge

static NSInteger sStubLogLevel = 2;
+ (NSInteger)logLevel { return sStubLogLevel; }
+ (void)setLogLevel:(NSInteger)logLevel { sStubLogLevel = logLevel; }

+ (instancetype)shared {
  static ApproovServiceMutatorBridge *sharedBridge = nil;
  static dispatch_once_t onceToken = 0;
  dispatch_once(&onceToken, ^{
    sharedBridge = [[ApproovServiceMutatorBridge alloc] init];
  });
  return sharedBridge;
}

- (BOOL)handlePinningShouldProcessRequest:(NSURLRequest *)request {
  return (gPinningHandler != nil) ? gPinningHandler(request) : YES;
}

- (void)processRequest:(NSMutableURLRequest *)request
           tokenHeader:(NSString *)tokenHeader
         traceIDHeader:(NSString *)traceIDHeader {
  [self processRequest:request
           tokenHeader:tokenHeader
         traceIDHeader:traceIDHeader
          errorPointer:nil];
}

- (BOOL)processRequest:(NSMutableURLRequest *)request
           tokenHeader:(NSString *)tokenHeader
         traceIDHeader:(NSString *)traceIDHeader
          errorPointer:(NSError **)errorPointer {
  if (gProcessRequestHandler != nil) {
    gProcessRequestHandler(request, tokenHeader, traceIDHeader);
  }
  return YES;
}

- (BOOL)handleInterceptorFetchTokenResult:(id)result
                                      url:(NSString *)url
                             errorPointer:(NSError **)errorPointer {
  if (gFetchTokenHandler != nil) {
    return gFetchTokenHandler(result, url, errorPointer);
  }

  ApproovTokenFetchResult *fetchResult = (ApproovTokenFetchResult *)result;
  switch (fetchResult.status) {
  case ApproovTokenFetchStatusSuccess:
    return YES;
  case ApproovTokenFetchStatusNoNetwork:
  case ApproovTokenFetchStatusPoorNetwork:
  case ApproovTokenFetchStatusMITMDetected:
    return NO;
  case ApproovTokenFetchStatusNoApproovService:
    return [ApproovService sharedUseApproovStatusIfNoToken];
  case ApproovTokenFetchStatusUnknownURL:
  case ApproovTokenFetchStatusUnprotectedURL:
    return NO;
  default:
    if (errorPointer != NULL) {
      *errorPointer = [NSError errorWithDomain:@"io.approov.reactnative.tests"
                                          code:1
                                      userInfo:@{
                                        NSLocalizedDescriptionKey :
                                            [NSString stringWithFormat:
                                                          @"Approov token fetch "
                                                          @"for %@: %@",
                                                          url,
                                                          [Approov stringFromApproovTokenFetchStatus:
                                                                       fetchResult.status]]
                                      }];
    }
    return NO;
  }
}

- (BOOL)handleInterceptorHeaderSubstitutionResult:(id)result
                                           header:(NSString *)header
                                     errorPointer:(NSError **)errorPointer {
  if (gHeaderSubstitutionHandler != nil) {
    return gHeaderSubstitutionHandler(result, header, errorPointer);
  }

  ApproovTokenFetchResult *fetchResult = (ApproovTokenFetchResult *)result;
  switch (fetchResult.status) {
  case ApproovTokenFetchStatusSuccess:
    return YES;
  case ApproovTokenFetchStatusNoNetwork:
  case ApproovTokenFetchStatusPoorNetwork:
  case ApproovTokenFetchStatusMITMDetected:
  case ApproovTokenFetchStatusUnknownKey:
    return NO;
  case ApproovTokenFetchStatusRejected:
  default:
    if (errorPointer != NULL) {
      *errorPointer = [NSError errorWithDomain:@"io.approov.reactnative.tests"
                                          code:1
                                      userInfo:@{
                                        NSLocalizedDescriptionKey :
                                            [NSString stringWithFormat:
                                                          @"Header substitution for "
                                                          @"%@: %@",
                                                          header,
                                                          [Approov stringFromApproovTokenFetchStatus:
                                                                       fetchResult.status]],
                                        @"type" : @"general"
                                      }];
    }
    return NO;
  }
}

- (BOOL)handleInterceptorQueryParamSubstitutionResult:(id)result
                                             queryKey:(NSString *)queryKey
                                         errorPointer:(NSError **)errorPointer {
  if (gQueryParamSubstitutionHandler != nil) {
    return gQueryParamSubstitutionHandler(result, queryKey, errorPointer);
  }

  ApproovTokenFetchResult *fetchResult = (ApproovTokenFetchResult *)result;
  switch (fetchResult.status) {
  case ApproovTokenFetchStatusSuccess:
    return YES;
  case ApproovTokenFetchStatusNoNetwork:
  case ApproovTokenFetchStatusPoorNetwork:
  case ApproovTokenFetchStatusMITMDetected:
  case ApproovTokenFetchStatusUnknownKey:
    return NO;
  case ApproovTokenFetchStatusRejected:
  default:
    if (errorPointer != NULL) {
      *errorPointer = [NSError errorWithDomain:@"io.approov.reactnative.tests"
                                          code:1
                                      userInfo:@{
                                        NSLocalizedDescriptionKey :
                                            [NSString stringWithFormat:
                                                          @"Query parameter substitution "
                                                          @"for %@: %@",
                                                          queryKey,
                                                          [Approov stringFromApproovTokenFetchStatus:
                                                                       fetchResult.status]],
                                        @"type" : @"general"
                                      }];
    }
    return NO;
  }
}

// Recording stubs matching the Swift bridge helpers added for setServiceMutatorType.
// The real mutator behaviour is covered by the Swift suite; what the ObjC suites need
// to observe is whether ApproovService.m *calls* these helpers — in particular that a
// config-change re-initialization triggers the mutator reset. Swallowing the calls
// silently would leave that integration point untested.
- (void)setPolicyMutator:(int32_t)mask sign:(BOOL)sign useAccountSigning:(BOOL)useAccountSigning {
  [self setPolicyMutator:mask sign:sign signatureMode:(useAccountSigning ? @"account" : @"install")];
}

- (void)setPolicyMutator:(int32_t)mask sign:(BOOL)sign signatureMode:(NSString *)signatureMode {
  gSetPolicyMutatorCount += 1;
  gLastPolicyMutatorMask = mask;
  gLastPolicyMutatorSign = sign;
  gLastPolicyMutatorSignatureMode = [signatureMode copy];
  gIsDefaultMutator = NO;
}

- (void)resetToDefault {
  gResetToDefaultCount += 1;
  gIsDefaultMutator = YES;
}

// mirrors the real bridge: default until a policy mutator is installed,
// default again after any reset
- (BOOL)isDefaultMutator {
  return gIsDefaultMutator;
}

@end

void ApproovMutatorBridgeReset(void) {
  gProcessRequestHandler = nil;
  gFetchTokenHandler = nil;
  gHeaderSubstitutionHandler = nil;
  gQueryParamSubstitutionHandler = nil;
  gPinningHandler = nil;
  gResetToDefaultCount = 0;
  gSetPolicyMutatorCount = 0;
  gLastPolicyMutatorMask = 0;
  gLastPolicyMutatorSign = NO;
  gLastPolicyMutatorSignatureMode = nil;
  gIsDefaultMutator = YES;
}

NSUInteger ApproovMutatorBridgeResetToDefaultCount(void) {
  return gResetToDefaultCount;
}

NSUInteger ApproovMutatorBridgeSetPolicyMutatorCount(void) {
  return gSetPolicyMutatorCount;
}

int32_t ApproovMutatorBridgeLastPolicyMutatorMask(void) {
  return gLastPolicyMutatorMask;
}

BOOL ApproovMutatorBridgeLastPolicyMutatorSign(void) {
  return gLastPolicyMutatorSign;
}

NSString *ApproovMutatorBridgeLastPolicyMutatorSignatureMode(void) {
  return gLastPolicyMutatorSignatureMode;
}

void ApproovMutatorBridgeSetProcessRequestHandler(
    void (^handler)(NSMutableURLRequest *, NSString *, NSString *)) {
  gProcessRequestHandler = [handler copy];
}

void ApproovMutatorBridgeSetFetchTokenHandler(
    BOOL (^handler)(id, NSString *, NSError **)) {
  gFetchTokenHandler = [handler copy];
}

void ApproovMutatorBridgeSetHeaderSubstitutionHandler(
    BOOL (^handler)(id, NSString *, NSError **)) {
  gHeaderSubstitutionHandler = [handler copy];
}

void ApproovMutatorBridgeSetQueryParamSubstitutionHandler(
    BOOL (^handler)(id, NSString *, NSError **)) {
  gQueryParamSubstitutionHandler = [handler copy];
}

void ApproovMutatorBridgeSetPinningHandler(BOOL (^handler)(NSURLRequest *)) {
  gPinningHandler = [handler copy];
}
