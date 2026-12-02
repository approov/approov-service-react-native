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

// Mirrors PolicyMutator.bitFor in ios/ApproovURLSession/PolicyMutator.swift.
static int32_t PolicyMutatorBitFor(ApproovTokenFetchStatus status) {
  switch (status) {
  case ApproovTokenFetchStatusNoApproovService: return 1 << 0;
  case ApproovTokenFetchStatusBadURL: return 1 << 1;
  case ApproovTokenFetchStatusMITMDetected: return 1 << 2;
  case ApproovTokenFetchStatusNoNetwork: return 1 << 3;
  case ApproovTokenFetchStatusPoorNetwork: return 1 << 4;
  case ApproovTokenFetchStatusRejected: return 1 << 5;
  case ApproovTokenFetchStatusUnknownKey: return 1 << 6;
  case ApproovTokenFetchStatusInternalError: return 1 << 7;
  case ApproovTokenFetchStatusDisabled: return 1 << 10;
  default: return 0;
  }
}

// The PolicyMutator decisions, mirroring PolicyMutator.decideFor.
typedef NS_ENUM(NSInteger, PolicyMutatorDecision) {
  PolicyMutatorDecisionProceed,
  PolicyMutatorDecisionForward,
  PolicyMutatorDecisionBlock,
};

static PolicyMutatorDecision PolicyMutatorDecide(int32_t mask, ApproovTokenFetchStatus status) {
  switch (status) {
  case ApproovTokenFetchStatusSuccess:
    return PolicyMutatorDecisionProceed;
  case ApproovTokenFetchStatusUnknownURL:
  case ApproovTokenFetchStatusUnprotectedURL:
    return PolicyMutatorDecisionForward;
  default: {
    // the full mask never aborts a request, also for a status with no bit
    if (mask == (1 << 11) - 1)
      return PolicyMutatorDecisionProceed;
    int32_t bit = PolicyMutatorBitFor(status);
    if ((bit != 0) && ((mask & bit) != 0))
      return PolicyMutatorDecisionProceed;
    return PolicyMutatorDecisionBlock;
  }
  }
}

// the error a blocking PolicyMutator decision gives, a permanent error
static NSError *PolicyMutatorBlockError(NSString *context, ApproovTokenFetchStatus status) {
  return [NSError errorWithDomain:@"io.approov.reactnative.tests"
                             code:1
                         userInfo:@{
                           NSLocalizedDescriptionKey : [NSString stringWithFormat:@"PolicyMutator blocked%@: %@",
                               context, [Approov stringFromApproovTokenFetchStatus:status]],
                           @"type" : @"general"
                         }];
}

// The mutator of one request, as the real bridge takes it: here the handlers a test installed and the
// policy, as they were when the request's processing started.
@interface ApproovMutatorSnapshot ()
@property(nonatomic, copy) void (^processRequestHandler)(NSMutableURLRequest *, NSString *, NSString *);
@property(nonatomic, copy) BOOL (^fetchTokenHandler)(id, NSString *, NSError **);
@property(nonatomic, copy) BOOL (^headerSubstitutionHandler)(id, NSString *, NSError **);
@property(nonatomic, copy) BOOL (^queryParamSubstitutionHandler)(id, NSString *, NSError **);
@property(nonatomic) BOOL isDefault;
@property(nonatomic) int32_t mask;
@property(nonatomic, readwrite) NSInteger identifier;
@end

@implementation ApproovMutatorSnapshot
@end

// every snapshot taken, by identifier, as the real bridge keeps the recent ones
static NSMutableDictionary<NSNumber *, ApproovMutatorSnapshot *> *SnapshotsByIdentifier(void) {
  static NSMutableDictionary<NSNumber *, ApproovMutatorSnapshot *> *snapshots = nil;
  static dispatch_once_t onceToken = 0;
  dispatch_once(&onceToken, ^{
    snapshots = [NSMutableDictionary dictionary];
  });
  return snapshots;
}

// takes the handlers and the policy installed now
static ApproovMutatorSnapshot *CurrentMutatorSnapshot(void) {
  ApproovMutatorSnapshot *snapshot = [[ApproovMutatorSnapshot alloc] init];
  @synchronized(SnapshotsByIdentifier()) {
    snapshot.identifier = (NSInteger)SnapshotsByIdentifier().count + 1;
    SnapshotsByIdentifier()[@(snapshot.identifier)] = snapshot;
  }
  snapshot.processRequestHandler = gProcessRequestHandler;
  snapshot.fetchTokenHandler = gFetchTokenHandler;
  snapshot.headerSubstitutionHandler = gHeaderSubstitutionHandler;
  snapshot.queryParamSubstitutionHandler = gQueryParamSubstitutionHandler;
  snapshot.isDefault = gIsDefaultMutator;
  snapshot.mask = gLastPolicyMutatorMask;
  return snapshot;
}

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

- (ApproovMutatorSnapshot *)mutatorSnapshot {
  return CurrentMutatorSnapshot();
}

- (ApproovMutatorSnapshot *)mutatorSnapshotWithIdentifier:(NSInteger)identifier {
  @synchronized(SnapshotsByIdentifier()) {
    return SnapshotsByIdentifier()[@(identifier)];
  }
}

- (BOOL)handlePinningShouldProcessRequest:(NSURLRequest *)request {
  return (gPinningHandler != nil) ? gPinningHandler(request) : YES;
}

- (void)processRequest:(NSMutableURLRequest *)request
           tokenHeader:(NSString *)tokenHeader
         traceIDHeader:(NSString *)traceIDHeader {
  [self processRequest:request tokenHeader:tokenHeader traceIDHeader:traceIDHeader mutator:nil errorPointer:nil];
}

- (BOOL)processRequest:(NSMutableURLRequest *)request
           tokenHeader:(NSString *)tokenHeader
         traceIDHeader:(NSString *)traceIDHeader
          errorPointer:(NSError **)errorPointer {
  return [self processRequest:request
                  tokenHeader:tokenHeader
                traceIDHeader:traceIDHeader
                      mutator:nil
                 errorPointer:errorPointer];
}

- (BOOL)processRequest:(NSMutableURLRequest *)request
           tokenHeader:(NSString *)tokenHeader
         traceIDHeader:(NSString *)traceIDHeader
               mutator:(ApproovMutatorSnapshot *)mutator
          errorPointer:(NSError **)errorPointer {
  ApproovMutatorSnapshot *snapshot = mutator ?: CurrentMutatorSnapshot();
  if (snapshot.processRequestHandler != nil) {
    snapshot.processRequestHandler(request, tokenHeader, traceIDHeader);
  }
  return YES;
}

- (BOOL)handleInterceptorFetchTokenResult:(id)result
                                      url:(NSString *)url
                             errorPointer:(NSError **)errorPointer {
  return [self handleInterceptorFetchTokenResult:result url:url mutator:nil errorPointer:errorPointer];
}

- (BOOL)handleInterceptorFetchTokenResult:(id)result
                                      url:(NSString *)url
                                  mutator:(ApproovMutatorSnapshot *)mutator
                             errorPointer:(NSError **)errorPointer {
  ApproovMutatorSnapshot *snapshot = mutator ?: CurrentMutatorSnapshot();
  if (snapshot.fetchTokenHandler != nil) {
    return snapshot.fetchTokenHandler(result, url, errorPointer);
  }

  ApproovTokenFetchResult *fetchResult = (ApproovTokenFetchResult *)result;
  if (!snapshot.isDefault) {
    switch (PolicyMutatorDecide(snapshot.mask, fetchResult.status)) {
    case PolicyMutatorDecisionProceed:
      return YES;
    case PolicyMutatorDecisionForward:
      return NO;
    case PolicyMutatorDecisionBlock:
      if (errorPointer != NULL)
        *errorPointer = PolicyMutatorBlockError(@"", fetchResult.status);
      return NO;
    }
  }
  // the default decisions, mirroring ApproovServiceMutatorDefault
  switch (fetchResult.status) {
  case ApproovTokenFetchStatusSuccess:
  case ApproovTokenFetchStatusNoApproovService:
    return YES;
  case ApproovTokenFetchStatusUnknownURL:
  case ApproovTokenFetchStatusUnprotectedURL:
    return NO;
  case ApproovTokenFetchStatusNoNetwork:
  case ApproovTokenFetchStatusPoorNetwork:
  case ApproovTokenFetchStatusMITMDetected:
    // a network failure proceeds if the status is to be sent in the token header instead
    if ([ApproovService sharedUseApproovStatusIfNoToken])
      return YES;
    if (errorPointer != NULL) {
      *errorPointer = [NSError errorWithDomain:@"io.approov.reactnative.tests"
                                          code:1
                                      userInfo:@{
                                        NSLocalizedDescriptionKey :
                                            [NSString stringWithFormat:@"Approov networking error: Approov token fetch for %@: %@",
                                                url, [Approov stringFromApproovTokenFetchStatus:fetchResult.status]],
                                        @"type" : @"network"
                                      }];
    }
    return NO;
  default:
    if (errorPointer != NULL) {
      *errorPointer = [NSError errorWithDomain:@"io.approov.reactnative.tests"
                                          code:1
                                      userInfo:@{
                                        NSLocalizedDescriptionKey :
                                            [NSString stringWithFormat:@"Approov permanent error: Approov token fetch for %@: %@",
                                                url, [Approov stringFromApproovTokenFetchStatus:fetchResult.status]],
                                        @"type" : @"general"
                                      }];
    }
    return NO;
  }
}

// Mirrors the real bridge: for a host that is not an Approov API domain only an app's own mutator, here a
// fetch token handler a test installs, may abort; the standard decisions never do.
- (BOOL)handleInterceptorFetchTokenResultIgnoringStandardDecisions:(id)result
                                                               url:(NSString *)url
                                                           mutator:(ApproovMutatorSnapshot *)mutator
                                                      errorPointer:(NSError **)errorPointer {
  ApproovMutatorSnapshot *snapshot = mutator ?: CurrentMutatorSnapshot();
  if (snapshot.fetchTokenHandler == nil)
    return YES;
  NSError *error = nil;
  if (snapshot.fetchTokenHandler(result, url, &error) || (error == nil))
    return YES;
  if (errorPointer != NULL)
    *errorPointer = error;
  return NO;
}

- (BOOL)handleInterceptorHeaderSubstitutionResult:(id)result
                                           header:(NSString *)header
                                     errorPointer:(NSError **)errorPointer {
  return [self handleInterceptorHeaderSubstitutionResult:result header:header mutator:nil errorPointer:errorPointer];
}

- (BOOL)handleInterceptorHeaderSubstitutionResult:(id)result
                                           header:(NSString *)header
                                          mutator:(ApproovMutatorSnapshot *)mutator
                                     errorPointer:(NSError **)errorPointer {
  ApproovMutatorSnapshot *snapshot = mutator ?: CurrentMutatorSnapshot();
  if (snapshot.headerSubstitutionHandler != nil) {
    return snapshot.headerSubstitutionHandler(result, header, errorPointer);
  }

  // the standard decisions, of the default mutator and of PolicyMutator under any mask, mirroring
  // standardSubstitution: substitute on SUCCESS only and never abort the request
  ApproovTokenFetchResult *fetchResult = (ApproovTokenFetchResult *)result;
  return fetchResult.status == ApproovTokenFetchStatusSuccess;
}

- (BOOL)handleInterceptorQueryParamSubstitutionResult:(id)result
                                             queryKey:(NSString *)queryKey
                                         errorPointer:(NSError **)errorPointer {
  return [self handleInterceptorQueryParamSubstitutionResult:result
                                                    queryKey:queryKey
                                                     mutator:nil
                                                errorPointer:errorPointer];
}

- (BOOL)handleInterceptorQueryParamSubstitutionResult:(id)result
                                             queryKey:(NSString *)queryKey
                                              mutator:(ApproovMutatorSnapshot *)mutator
                                         errorPointer:(NSError **)errorPointer {
  ApproovMutatorSnapshot *snapshot = mutator ?: CurrentMutatorSnapshot();
  if (snapshot.queryParamSubstitutionHandler != nil) {
    return snapshot.queryParamSubstitutionHandler(result, queryKey, errorPointer);
  }

  // the standard decisions, of the default mutator and of PolicyMutator under any mask, mirroring
  // standardSubstitution: substitute on SUCCESS only and never abort the request
  ApproovTokenFetchResult *fetchResult = (ApproovTokenFetchResult *)result;
  return fetchResult.status == ApproovTokenFetchStatusSuccess;
}

// Recording stubs matching the Swift bridge helpers added for setServiceMutatorType.
// An installed policy also makes the PolicyMutator decisions above, so the ObjC suites
// exercise the same decision table as the Swift suite. The ObjC suites also need
// to observe whether ApproovService.m *calls* these helpers, in particular that a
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
