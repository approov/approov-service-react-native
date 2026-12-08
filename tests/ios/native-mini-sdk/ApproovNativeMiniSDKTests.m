#import <Foundation/Foundation.h>
#import <stdatomic.h>
#import <CommonCrypto/CommonDigest.h>
#import <objc/runtime.h>

#import "Approov.h"
#import "MiniSDKTestSupport.h"
#import "approov_service_react_native-Swift.h"
#import "ios/ApproovMockURLProtocol.h"
#import "ios/ApproovPinningDelegate.h"
#import "ios/ApproovRCTInterceptor.h"
#import "ios/ApproovService.h"

// the test-only log sink of ApproovUtils.m, which no public header declares
extern void (^ApproovLogSinkForTesting)(int level, NSString *line);

extern BOOL isInitialized;
extern BOOL useApproovStatusIfNoToken;
extern BOOL suppressLoggingUnknownURL;
extern NSString *approovTokenHeader;
extern NSString *approovTraceIDHeader;
extern NSString *approovTokenPrefix;
extern NSString *initialConfigString;
extern NSString *bindingHeader;
extern NSMutableDictionary<NSString *, NSString *> *substitutionHeaders;
extern NSMutableSet<NSString *> *substitutionQueryParams;
extern NSMutableSet<NSString *> *exclusionURLRegexs;

@interface ApproovService (MiniSDKNativeTests)
- (void)initialize:(NSString *)config
           comment:(NSString *_Nullable)comment
          resolver:(RCTPromiseResolveBlock)resolve
          rejecter:(RCTPromiseRejectBlock)reject;
- (void)isApproovEnabled:(RCTPromiseResolveBlock)resolve
                rejecter:(RCTPromiseRejectBlock)reject;
- (void)isInitialized:(RCTPromiseResolveBlock)resolve
             rejecter:(RCTPromiseRejectBlock)reject;
- (void)precheck:(RCTPromiseResolveBlock)resolve
        rejecter:(RCTPromiseRejectBlock)reject;
- (void)getDeviceID:(RCTPromiseResolveBlock)resolve
           rejecter:(RCTPromiseRejectBlock)reject;
- (void)getLastARC:(RCTPromiseResolveBlock)resolve
          rejecter:(RCTPromiseRejectBlock)reject;
- (void)getServerAdjustedCurrentTimeMS:(RCTPromiseResolveBlock)resolve
                              rejecter:(RCTPromiseRejectBlock)reject;
- (void)fetchToken:(NSString *)url
          resolver:(RCTPromiseResolveBlock)resolve
          rejecter:(RCTPromiseRejectBlock)reject;
- (void)fetchSecureString:(NSString *)key
                   newDef:(NSString *)newDef
                 resolver:(RCTPromiseResolveBlock)resolve
                 rejecter:(RCTPromiseRejectBlock)reject;
- (void)fetchCustomJWT:(NSString *)payload
              resolver:(RCTPromiseResolveBlock)resolve
              rejecter:(RCTPromiseRejectBlock)reject;
- (void)fetchWithApproov:(NSString *)url
                  options:(NSDictionary *)options
                 resolver:(RCTPromiseResolveBlock)resolve
                 rejecter:(RCTPromiseRejectBlock)reject;
- (void)setDataHashInToken:(NSString *)data
                  resolver:(RCTPromiseResolveBlock)resolve
                  rejecter:(RCTPromiseRejectBlock)reject;
- (void)getPinningDiagnostics:(RCTPromiseResolveBlock)resolve
                     rejecter:(RCTPromiseRejectBlock)reject;
- (ApproovTrustDecision)verifyPins:(SecTrustRef)serverTrust
                           forHost:(NSString *)host;
- (void)setTokenHeader:(NSString *)header prefix:(NSString *)prefix;
- (void)setTraceIDHeader:(NSString *)header;
- (void)setBindingHeader:(NSString *)header;
- (void)removeSubstitutionHeader:(NSString *)header;
- (void)removeSubstitutionQueryParam:(NSString *)key;
- (void)removeExclusionURLRegex:(NSString *)urlRegex;
- (void)addSubstitutionHeader:(NSString *)header requiredPrefix:(NSString *)requiredPrefix;
- (void)addSubstitutionQueryParam:(NSString *)key;
- (void)addExclusionURLRegex:(NSString *)urlRegex;
- (void)logMessage:(NSString *)message level:(NSInteger)level;
+ (NSString *)loggableURL:(NSURL *)url;
- (void)setServiceMutatorType:(double)mask
                         sign:(BOOL)sign
                signatureMode:(NSString *)signatureMode
                     resolver:(RCTPromiseResolveBlock)resolve
                     rejecter:(RCTPromiseRejectBlock)reject;
@end

static NSUInteger gFailureCount = 0;
static NSString *const kValidInitialConfig = @"#cb-ivol#mAxOF0ekJUOC36J5XWmVmVipOcUoEdMjhPSp2FVtyTo=";

static void Fail(NSString *message) {
  NSLog(@"FAIL: %@", message);
  gFailureCount += 1;
}

static void AssertTrue(BOOL condition, NSString *message) {
  if (!condition) {
    Fail(message);
  }
}

static void AssertEqualObjects(id expected, id actual, NSString *message) {
  if ((expected == nil && actual == nil) || [expected isEqual:actual]) {
    return;
  }
  Fail([NSString stringWithFormat:@"%@ (expected %@, got %@)", message, expected, actual]);
}

static void AssertEqualIntegers(NSInteger expected, NSInteger actual, NSString *message) {
  if (expected == actual) {
    return;
  }
  Fail([NSString stringWithFormat:@"%@ (expected %ld, got %ld)", message, (long)expected, (long)actual]);
}

static void AssertNotNil(id value, NSString *message) {
  if (value == nil) {
    Fail(message);
  }
}

static void AssertNil(id value, NSString *message) {
  if (value != nil) {
    Fail([NSString stringWithFormat:@"%@ (got %@)", message, value]);
  }
}

static NSString *TargetURL(void) {
  NSString *url = NSProcessInfo.processInfo.environment[@"TESTING_REPLY_URL"];
  return url ?: @"https://replay.ivol.workers.dev";
}

static NSString *UnprotectedURL(void) {
  NSString *url = NSProcessInfo.processInfo.environment[@"TESTING_REPLY_URL_UNPROTECTED"];
  return url ?: @"https://replay-unprotected.ivol.workers.dev";
}

static NSString *TargetHost(void) {
  return [NSURL URLWithString:TargetURL()].host;
}

static void ResetSharedState(void) {
  isInitialized = NO;
  useApproovStatusIfNoToken = NO;
  suppressLoggingUnknownURL = NO;
  initialConfigString = @"test-config";
  approovTokenHeader = @"Approov-Token";
  approovTraceIDHeader = @"Approov-TraceID";
  approovTokenPrefix = @"";
  bindingHeader = @"";
  substitutionHeaders = [[NSMutableDictionary alloc] init];
  substitutionQueryParams = [[NSMutableSet alloc] init];
  exclusionURLRegexs = [[NSMutableSet alloc] init];
  [MiniSDKAttesterProxyController reset];
  [MiniSDKAttesterProxyController loadTokenSigningConfigFile:@"../core-service-layers-testing/mini-sdk/attester-proxy/token-signing-config.json"];
}

static NSString *ScenarioJSON(NSString *caseName, NSString *body) {
  return [NSString stringWithFormat:
      @"{\"activeCase\":\"%@\",\"cases\":{\"%@\":{%@}}}",
      caseName, caseName, body];
}

static NSString *UniqueCaseName(NSString *prefix) {
  return [NSString stringWithFormat:@"%@-%@", prefix, [[NSUUID UUID] UUIDString].lowercaseString];
}

static void LoadProtectedDomainScenario(NSString *extraBody) {
  NSString *body = [NSString stringWithFormat:@"\"protectedDomains\":[\"%@\"]", TargetHost()];
  if (extraBody != nil && extraBody.length > 0) {
    body = [body stringByAppendingFormat:@",%@", extraBody];
  }
  // the SDK reads the scenario on the first initialize of a process, so start as a new process
  [MiniSDKAttesterProxyController resetSdkForTesting];
  [MiniSDKAttesterProxyController loadScenarioJSON:ScenarioJSON(UniqueCaseName(@"rn-ios"), body)];
}

static NSDictionary *DecodeJWTBody(NSString *jwt) {
  NSArray<NSString *> *parts = [jwt componentsSeparatedByString:@"."];
  if (parts.count != 3) return nil;
  NSString *payload = parts[1];
  NSUInteger pad = (4 - payload.length % 4) % 4;
  payload = [[payload stringByReplacingOccurrencesOfString:@"-" withString:@"+"]
      stringByReplacingOccurrencesOfString:@"_" withString:@"/"];
  if (pad > 0) {
    payload = [payload stringByAppendingString:[@"" stringByPaddingToLength:pad withString:@"=" startingAtIndex:0]];
  }
  NSData *data = [[NSData alloc] initWithBase64EncodedString:payload options:0];
  if (data == nil) return nil;
  return [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
}

static NSString *SHA256Base64(NSString *value) {
  NSData *data = [value dataUsingEncoding:NSUTF8StringEncoding];
  uint8_t digest[CC_SHA256_DIGEST_LENGTH];
  CC_SHA256(data.bytes, (CC_LONG)data.length, digest);
  return [[NSData dataWithBytes:digest length:sizeof(digest)] base64EncodedStringWithOptions:0];
}

static NSString *RepeatString(NSString *value, NSUInteger count) {
  NSMutableString *result = [NSMutableString stringWithCapacity:value.length * count];
  for (NSUInteger index = 0; index < count; index += 1) {
    [result appendString:value];
  }
  return result;
}

static NSDictionary *AwaitPromise(void (^work)(RCTPromiseResolveBlock, RCTPromiseRejectBlock)) {
  dispatch_semaphore_t semaphore = dispatch_semaphore_create(0);
  __block id resolvedValue = nil;
  __block NSString *rejectedCode = nil;
  __block NSString *rejectedMessage = nil;

  work(^(id value) {
    resolvedValue = value;
    dispatch_semaphore_signal(semaphore);
  }, ^(NSString *code, NSString *message, NSError *error) {
    (void)error;
    rejectedCode = code;
    rejectedMessage = message;
    dispatch_semaphore_signal(semaphore);
  });

  dispatch_time_t timeout = dispatch_time(DISPATCH_TIME_NOW, (int64_t)(5 * NSEC_PER_SEC));
  if (dispatch_semaphore_wait(semaphore, timeout) != 0) {
    Fail(@"Timed out waiting for promise");
  }

  return @{
    @"value": resolvedValue ?: [NSNull null],
    @"code": rejectedCode ?: [NSNull null],
    @"message": rejectedMessage ?: [NSNull null],
  };
}

static NSDictionary *AwaitResolved(void (^work)(RCTPromiseResolveBlock, RCTPromiseRejectBlock)) {
  NSDictionary *result = AwaitPromise(work);
  if (result[@"code"] != [NSNull null]) {
    Fail([NSString stringWithFormat:@"Expected resolve, got %@ %@", result[@"code"], result[@"message"]]);
  }
  return result;
}

static NSDictionary *AwaitRejected(void (^work)(RCTPromiseResolveBlock, RCTPromiseRejectBlock)) {
  NSDictionary *result = AwaitPromise(work);
  if (result[@"code"] == [NSNull null]) {
    Fail(@"Expected rejection, but promise resolved");
  }
  return result;
}

static ApproovService *FreshService(void) {
  ResetSharedState();
  return [[ApproovService alloc] init];
}

static void InitializeService(ApproovService *service, NSString *comment) {
  NSDictionary *result = AwaitResolved(^(RCTPromiseResolveBlock resolve, RCTPromiseRejectBlock reject) {
    [service initialize:kValidInitialConfig
                comment:comment
               resolver:resolve
               rejecter:reject];
  });
  (void)result;
}

static NSDictionary *FetchNetworkReply(ApproovService *service, NSString *url, NSDictionary *options) {
  NSDictionary *result = AwaitResolved(^(RCTPromiseResolveBlock resolve, RCTPromiseRejectBlock reject) {
    [service fetchWithApproov:url options:options ?: @{} resolver:resolve rejecter:reject];
  });
  NSDictionary *response = result[@"value"];
  if (response == nil || (id)response == [NSNull null]) {
    Fail([NSString stringWithFormat:@"Expected resolve with value, got code=%@ msg=%@", result[@"code"], result[@"message"]]);
    return nil;
  }
  NSString *body = response[@"body"];
  if (body == nil || (id)body == [NSNull null] || body.length == 0) {
    Fail(@"Expected fetchWithApproov to return a non-empty body");
    return nil;
  }
  NSData *data = [body dataUsingEncoding:NSUTF8StringEncoding];
  NSError *error = nil;
  NSDictionary *reply = [NSJSONSerialization JSONObjectWithData:data options:0 error:&error];
  if (error) {
    Fail([NSString stringWithFormat:@"Failed to parse worker JSON: %@. Body was: %@", error.localizedDescription, body]);
    return nil;
  }
  return reply;
}

static id HeaderValue(NSDictionary *reply, NSString *key) {
  NSDictionary *headers = reply[@"headers"];
  if (![headers isKindOfClass:[NSDictionary class]]) return nil;
  id value = headers[key.lowercaseString];
  if (value == nil) value = headers[key];
  if ([value isKindOfClass:[NSArray class]]) {
    return [value count] > 0 ? value[0] : nil;
  }
  return value;
}

static NSDictionary *PerformPinnedRequest(ApproovService *service,
                                          NSString *url,
                                          ApproovTrustDecision *decisionOut,
                                          NSError **errorOut) {
  dispatch_semaphore_t semaphore = dispatch_semaphore_create(0);
  __block NSDictionary *reply = nil;
  __block NSError *taskError = nil;
  __block ApproovTrustDecision decision = ApproovTrustDecisionNotPinned;

  PinningURLSessionDelegate *pinningDelegate =
      [[PinningURLSessionDelegate alloc] initWithDelegate:nil approovService:service];
  pinningDelegate.authChallengeCallback = ^(NSString *host, ApproovTrustDecision callbackDecision) {
    (void)host;
    decision = callbackDecision;
  };

  NSURLSession *session = [NSURLSession sessionWithConfiguration:[NSURLSessionConfiguration defaultSessionConfiguration]
                                                        delegate:pinningDelegate
                                                   delegateQueue:nil];
  NSURLRequest *request = [NSURLRequest requestWithURL:[NSURL URLWithString:url]];
  NSURLSessionDataTask *task =
      [session dataTaskWithRequest:request
                 completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
                   (void)response;
                   taskError = error;
                   if (data != nil && error == nil) {
                     reply = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
                   }
                   [session finishTasksAndInvalidate];
                   dispatch_semaphore_signal(semaphore);
                 }];
  [task resume];

  dispatch_time_t timeout = dispatch_time(DISPATCH_TIME_NOW, (int64_t)(10 * NSEC_PER_SEC));
  if (dispatch_semaphore_wait(semaphore, timeout) != 0) {
    Fail(@"Timed out waiting for pinned request");
  }

  if (decisionOut != NULL) {
    *decisionOut = decision;
  }
  if (errorOut != NULL) {
    *errorOut = taskError;
  }
  return reply;
}

// The real bridge suite (ApproovNativeMiniSDKRealBridgeTestsCombined.m) uses the helpers
// above, but not the tests below, which need the bridge stub.
#ifndef APPROOV_MINI_SDK_HELPERS_ONLY

static void TestInitializeWithEmptyConfigForwardsWithoutApproov(void) {
  ApproovService *service = FreshService();
  LoadProtectedDomainScenario(nil);
  AwaitResolved(^(RCTPromiseResolveBlock resolve, RCTPromiseRejectBlock reject) {
    [service initialize:@"" comment:nil resolver:resolve rejecter:reject];
  });

  AssertTrue(isInitialized, @"Empty config should still initialize the layer");
  NSDictionary *pins = [Approov getPins:@"public-key-sha256"];
  AssertTrue(pins == nil || [pins count] == 0,
             @"Empty config should leave pinning disabled");
  NSDictionary *reply = FetchNetworkReply(service, TargetURL(), @{});
  AssertNil(HeaderValue(reply, @"Approov-Token"), @"Empty config should not add tokens");
  AssertNil(HeaderValue(reply, @"Approov-TraceID"), @"Empty config should not add trace IDs");
}

static void TestInitializeWithEmptyConfigCanLaterEnableApproov(void) {
  ApproovService *service = FreshService();
  LoadProtectedDomainScenario(nil);

  AwaitResolved(^(RCTPromiseResolveBlock resolve, RCTPromiseRejectBlock reject) {
    [service initialize:@"" comment:nil resolver:resolve rejecter:reject];
  });

  NSDictionary *unprotectedReply = FetchNetworkReply(service, TargetURL(), @{});
  AssertNil(HeaderValue(unprotectedReply, @"Approov-Token"),
            @"Empty config should forward without an Approov token");
  AssertNil(HeaderValue(unprotectedReply, @"Approov-TraceID"),
            @"Empty config should forward without an Approov trace ID");
  AssertTrue(isInitialized, @"Layer should stay initialized after empty config");
  NSDictionary *emptyEnabled = AwaitResolved(^(RCTPromiseResolveBlock resolve, RCTPromiseRejectBlock reject) {
    [service isApproovEnabled:resolve rejecter:reject];
  });
  AssertEqualObjects(@(NO), emptyEnabled[@"value"], @"Empty config should not enable Approov");

  AwaitResolved(^(RCTPromiseResolveBlock resolve, RCTPromiseRejectBlock reject) {
    [service initialize:kValidInitialConfig comment:nil resolver:resolve rejecter:reject];
  });

  AssertTrue(isInitialized, @"Layer should remain initialized after enabling Approov");
  NSDictionary *enabled = AwaitResolved(^(RCTPromiseResolveBlock resolve, RCTPromiseRejectBlock reject) {
    [service isApproovEnabled:resolve rejecter:reject];
  });
  AssertEqualObjects(@(YES), enabled[@"value"], @"Valid config after empty init should enable Approov");
  NSDictionary *protectedReply = FetchNetworkReply(service, TargetURL(), @{});
  AssertNotNil(HeaderValue(protectedReply, @"Approov-Token"),
               @"Valid config after empty init should add an Approov token");
}

static void TestInitializeIgnoresSameConfig(void) {
  ApproovService *service = FreshService();
  LoadProtectedDomainScenario(nil);

  AwaitResolved(^(RCTPromiseResolveBlock resolve, RCTPromiseRejectBlock reject) {
    [service initialize:kValidInitialConfig comment:nil resolver:resolve rejecter:reject];
  });
  NSDictionary *second = AwaitResolved(^(RCTPromiseResolveBlock resolve, RCTPromiseRejectBlock reject) {
    [service initialize:kValidInitialConfig comment:nil resolver:resolve rejecter:reject];
  });

  AssertTrue(isInitialized, @"Same-config reinitialization should keep the layer initialized");
  AssertEqualObjects([NSNull null], second[@"value"], @"Same-config reinitialization should resolve");
}

static void TestInitializeRejectsDifferentConfig(void) {
  ApproovService *service = FreshService();
  LoadProtectedDomainScenario(nil);

  AwaitResolved(^(RCTPromiseResolveBlock resolve, RCTPromiseRejectBlock reject) {
    [service initialize:kValidInitialConfig comment:nil resolver:resolve rejecter:reject];
  });
  NSDictionary *rejected = AwaitRejected(^(RCTPromiseResolveBlock resolve, RCTPromiseRejectBlock reject) {
    [service initialize:@"#different-config" comment:nil resolver:resolve rejecter:reject];
  });

  AssertEqualObjects(@"initialize", rejected[@"code"], @"Different-config reinitialization should reject");
  // Per TESTING_REQUIREMENTS §17-18: failure preserves the prior operating state.
  AssertTrue(isInitialized, @"Different-config reinitialization should leave the layer initialized");
}

static void TestInitializeWithValidThenEmptyConfigIgnoresEmptyConfig(void) {
  ApproovService *service = FreshService();
  LoadProtectedDomainScenario(nil);

  AwaitResolved(^(RCTPromiseResolveBlock resolve, RCTPromiseRejectBlock reject) {
    [service initialize:kValidInitialConfig comment:nil resolver:resolve rejecter:reject];
  });

  AssertTrue(isInitialized, @"Layer should be initialized");
  NSDictionary *enabledBefore = AwaitResolved(^(RCTPromiseResolveBlock resolve, RCTPromiseRejectBlock reject) {
    [service isApproovEnabled:resolve rejecter:reject];
  });
  AssertEqualObjects(@(YES), enabledBefore[@"value"], @"Approov should be enabled");

  // Reinitialize with empty config (should be ignored)
  AwaitResolved(^(RCTPromiseResolveBlock resolve, RCTPromiseRejectBlock reject) {
    [service initialize:@"" comment:nil resolver:resolve rejecter:reject];
  });

  AssertTrue(isInitialized, @"Layer should remain initialized");
  NSDictionary *enabledAfter = AwaitResolved(^(RCTPromiseResolveBlock resolve, RCTPromiseRejectBlock reject) {
    [service isApproovEnabled:resolve rejecter:reject];
  });
  AssertEqualObjects(@(YES), enabledAfter[@"value"], @"Approov should remain enabled");

  NSDictionary *reply = FetchNetworkReply(service, TargetURL(), @{});
  AssertNotNil(HeaderValue(reply, @"Approov-Token"),
               @"Approov token should still be added");
}

static void TestStatusMethodsDifferentiateInitializedAndEnabled(void) {
  ApproovService *service = FreshService();

  NSDictionary *initializedBefore = AwaitResolved(^(RCTPromiseResolveBlock resolve, RCTPromiseRejectBlock reject) {
    [service isInitialized:resolve rejecter:reject];
  });
  NSDictionary *enabledBefore = AwaitResolved(^(RCTPromiseResolveBlock resolve, RCTPromiseRejectBlock reject) {
    [service isApproovEnabled:resolve rejecter:reject];
  });

  AwaitResolved(^(RCTPromiseResolveBlock resolve, RCTPromiseRejectBlock reject) {
    [service initialize:@"" comment:nil resolver:resolve rejecter:reject];
  });

  NSDictionary *initializedAfter = AwaitResolved(^(RCTPromiseResolveBlock resolve, RCTPromiseRejectBlock reject) {
    [service isInitialized:resolve rejecter:reject];
  });
  NSDictionary *enabledAfter = AwaitResolved(^(RCTPromiseResolveBlock resolve, RCTPromiseRejectBlock reject) {
    [service isApproovEnabled:resolve rejecter:reject];
  });

  AssertEqualObjects(@(NO), initializedBefore[@"value"],
                     @"Service should report uninitialized before initialize");
  AssertEqualObjects(@(NO), enabledBefore[@"value"],
                     @"Approov should report disabled before initialize");
  AssertEqualObjects(@(YES), initializedAfter[@"value"],
                     @"Empty-config initialize should still mark the layer initialized");
  AssertEqualObjects(@(NO), enabledAfter[@"value"],
                     @"Empty-config initialize should keep Approov disabled");
}

/*
 * CHANGELOG 3.5.13: Ensure ApproovService calls to the native SDK are rejected if the service layer is not yet initialized.
 */
static void TestUninitializedServiceCallsRejectProperly(void) {
  ApproovService *service = FreshService();

  // precheck is obsolete and does nothing, so it resolves also before initialization
  AwaitResolved(^(RCTPromiseResolveBlock resolve, RCTPromiseRejectBlock reject) {
    [service precheck:resolve rejecter:reject];
  });

  NSDictionary *fetchTokenRejected = AwaitRejected(^(RCTPromiseResolveBlock resolve, RCTPromiseRejectBlock reject) {
    [service fetchToken:@"example.com" resolver:resolve rejecter:reject];
  });
  AssertEqualObjects(@"approov_error", fetchTokenRejected[@"code"], @"Uninitialized fetchToken should reject");

  NSDictionary *fetchSecureStringRejected = AwaitRejected(^(RCTPromiseResolveBlock resolve, RCTPromiseRejectBlock reject) {
    [service fetchSecureString:@"key" newDef:nil resolver:resolve rejecter:reject];
  });
  AssertEqualObjects(@"approov_error", fetchSecureStringRejected[@"code"], @"Uninitialized fetchSecureString should reject");

  NSDictionary *fetchCustomJWTRejected = AwaitRejected(^(RCTPromiseResolveBlock resolve, RCTPromiseRejectBlock reject) {
    [service fetchCustomJWT:@"{}" resolver:resolve rejecter:reject];
  });
  AssertEqualObjects(@"approov_error", fetchCustomJWTRejected[@"code"], @"Uninitialized fetchCustomJWT should reject");

  NSDictionary *setDataHashRejected = AwaitRejected(^(RCTPromiseResolveBlock resolve, RCTPromiseRejectBlock reject) {
    [service setDataHashInToken:@"hash" resolver:resolve rejecter:reject];
  });
  AssertEqualObjects(@"approov_error", setDataHashRejected[@"code"], @"Uninitialized setDataHashInToken should reject");
}

static void TestGetDeviceIDReturnsMiniSDKDeviceID(void) {
  ApproovService *service = FreshService();
  LoadProtectedDomainScenario(nil);
  InitializeService(service, nil);
  NSDictionary *result = AwaitResolved(^(RCTPromiseResolveBlock resolve, RCTPromiseRejectBlock reject) {
    [service getDeviceID:resolve rejecter:reject];
  });
  AssertEqualObjects(@"daIvmEWBA2gvZny7a/RC/w==", result[@"value"], @"Mini SDK device ID should match");
}

static void TestGetPinningDiagnosticsReturnsExpectedShape(void) {
  ApproovService *service = FreshService();
  LoadProtectedDomainScenario(nil);
  InitializeService(service, nil);

  [ApproovRCTInterceptor startWithApproovService:service];
  NSDictionary *result = AwaitResolved(^(RCTPromiseResolveBlock resolve, RCTPromiseRejectBlock reject) {
    [service getPinningDiagnostics:resolve rejecter:reject];
  });

  NSDictionary *diagnostics = result[@"value"];
  AssertTrue([diagnostics isKindOfClass:[NSDictionary class]], @"Pinning diagnostics should resolve to a dictionary");
  AssertNotNil(diagnostics[@"sessionsWithPinning"], @"Pinning diagnostics should include sessionsWithPinning");
  AssertNotNil(diagnostics[@"sessionsWithoutPinning"], @"Pinning diagnostics should include sessionsWithoutPinning");
  AssertNotNil(diagnostics[@"unpinnedSessions"], @"Pinning diagnostics should include unpinnedSessions");
}

static void TestFetchWithApproovAddsTokenTraceAndSubstitutions(void) {
  ApproovService *service = FreshService();
  LoadProtectedDomainScenario(@"\"initialSecureStrings\":{\"header-key\":\"header-secret\",\"query-key\":\"query-secret\"}");
  InitializeService(service, nil);

  [service setBindingHeader:@"Authorization"];
  [service addSubstitutionHeader:@"Api-Key" requiredPrefix:@""];
  [service addSubstitutionQueryParam:@"api_key"];

  NSDictionary *reply = FetchNetworkReply(service,
                                          [NSString stringWithFormat:@"%@?api_key=query-key", TargetURL()],
                                          @{
                                            @"headers": @{
                                                @"Authorization": @"Bearer oauth-token",
                                                @"Api-Key": @"header-key",
                                            }
                                          });
  NSString *token = HeaderValue(reply, @"Approov-Token");
  NSDictionary *payload = DecodeJWTBody([token stringByReplacingOccurrencesOfString:@"Bearer " withString:@""]);

  AssertNotNil(token, @"Protected request should receive a token");
  AssertNotNil(HeaderValue(reply, @"Approov-TraceID"), @"Protected request should receive a trace ID");
  AssertEqualObjects(@"header-secret", HeaderValue(reply, @"Api-Key"), @"Header substitution should occur");
  AssertTrue([reply[@"url"] containsString:@"api_key=query-secret"], @"Query substitution should occur");
  AssertEqualObjects(SHA256Base64(@"Bearer oauth-token"), payload[@"pay"], @"Binding hash should be added to the token");
}

static void TestExcludedProtectedURLLeavesRequestUnmodified(void) {
  ApproovService *service = FreshService();
  LoadProtectedDomainScenario(nil);
  InitializeService(service, nil);

  [exclusionURLRegexs addObject:@"^.*excluded.*$"];
  NSDictionary *reply = FetchNetworkReply(service,
                                          [NSString stringWithFormat:@"%@/excluded", TargetURL()],
                                          @{});

  AssertNotNil(reply, @"Excluded protected URL should still succeed");
  AssertNil(HeaderValue(reply, @"Approov-Token"), @"Excluded protected URL should not receive a token");
  AssertNil(HeaderValue(reply, @"Approov-TraceID"), @"Excluded protected URL should not receive a trace ID");
  AssertTrue([reply[@"url"] containsString:@"/excluded"], @"Excluded URL path should be forwarded unchanged");
}

static void TestFetchWithApproovLeavesHeaderPlaceholderWhenSecureStringResolvesEmpty(void) {
  ApproovService *service = FreshService();
  LoadProtectedDomainScenario(@",\"fetchSecureString\":[{\"key\":\"header-key\",\"status\":\"SUCCESS\",\"secureString\":\"\"}]");
  InitializeService(service, nil);

  [service addSubstitutionHeader:@"Api-Key" requiredPrefix:@"Bearer "];

  NSDictionary *reply = FetchNetworkReply(service,
                                          TargetURL(),
                                          @{@"headers": @{@"Api-Key": @"Bearer header-key"}});

  AssertEqualObjects(@"Bearer header-key", HeaderValue(reply, @"Api-Key"),
                     @"Empty secure strings should leave the original header placeholder in place");
}

static void TestFetchWithApproovLeavesQueryPlaceholderWhenSecureStringResolvesEmpty(void) {
  ApproovService *service = FreshService();
  LoadProtectedDomainScenario(@",\"fetchSecureString\":[{\"key\":\"query-key\",\"status\":\"SUCCESS\",\"secureString\":\"\"}]");
  InitializeService(service, nil);

  [service addSubstitutionQueryParam:@"api_key"];

  NSDictionary *reply = FetchNetworkReply(service,
                                          [NSString stringWithFormat:@"%@?api_key=query-key", TargetURL()],
                                          @{});

  AssertTrue([reply[@"url"] containsString:@"api_key=query-key"],
             @"Empty secure strings should leave the original query placeholder in place");
}

static void TestDirectPinningAllowsValidPins(void) {
  ApproovService *service = FreshService();
  LoadProtectedDomainScenario(nil);
  InitializeService(service, nil);

  ApproovTrustDecision decision = ApproovTrustDecisionNotPinned;
  NSError *error = nil;
  NSDictionary *reply = PerformPinnedRequest(service, TargetURL(), &decision, &error);

  AssertNil(error, @"Valid pins should allow the protected worker request");
  AssertNotNil(reply, @"Valid pins should return a worker reply");
  AssertEqualObjects(@(ApproovTrustDecisionAllow), @(decision), @"Pinning delegate should allow valid pins");
}

static void TestDirectPinningBlocksInvalidPins(void) {
  ApproovService *service = FreshService();
  LoadProtectedDomainScenario(nil);
  InitializeService(service, nil);

  [MiniSDKAttesterProxyController setNextPinningDirectiveJSON:@"{\"operation\": \"getPins\", \"shouldFail\": true}"];

  ApproovTrustDecision decision = ApproovTrustDecisionNotPinned;
  NSError *error = nil;
  NSDictionary *reply = PerformPinnedRequest(service, TargetURL(), &decision, &error);

  AssertNil(reply, @"Invalid pins should not return a worker reply");
  AssertNotNil(error, @"Invalid pins should fail the protected worker request");
  AssertEqualObjects(@(ApproovTrustDecisionBlock), @(decision), @"Pinning delegate should block invalid pins");
}

// handlePinningShouldProcessRequest: iOS checks pins per TLS connection, so the delegate asks the
// mutator with a request for the connection's origin. A mutator that skips pinning for the host
// must let the connection through even when the pins would block it, and the hook must see the host.
static void TestPinningMutatorSkipBypassesPinCheck(void) {
  ApproovService *service = FreshService();
  LoadProtectedDomainScenario(nil);
  InitializeService(service, nil);

  __block NSURL *askedURL = nil;
  ApproovMutatorBridgeSetPinningHandler(^BOOL(NSURLRequest *request) {
    askedURL = request.URL;
    return NO;
  });
  [MiniSDKAttesterProxyController setNextPinningDirectiveJSON:@"{\"operation\": \"getPins\", \"shouldFail\": true}"];

  ApproovTrustDecision decision = ApproovTrustDecisionNotPinned;
  NSError *error = nil;
  NSDictionary *reply = PerformPinnedRequest(service, TargetURL(), &decision, &error);
  ApproovMutatorBridgeReset();

  AssertNil(error, @"A mutator that skips pinning must let the connection through despite failing pins");
  AssertNotNil(reply, @"A mutator that skips pinning must return the worker reply");
  AssertTrue(decision != ApproovTrustDecisionBlock, @"Skipped pinning must not report a block");
  AssertEqualObjects(TargetHost(), askedURL.host, @"The pinning hook must be asked about the connection's host");
  AssertEqualObjects(@"https", askedURL.scheme, @"The pinning hook must be asked with an https origin");
}

// The pinning hook is asked with the connection's origin only: lowercase host,
// the port when it is not 443, IPv6 literals in brackets, and no path or headers.
static NSURL *PinningOriginAskedFor(NSString *host, NSInteger port) {
  ApproovService *service = FreshService();
  LoadProtectedDomainScenario(nil);
  InitializeService(service, nil);
  __block NSURLRequest *asked = nil;
  ApproovMutatorBridgeSetPinningHandler(^BOOL(NSURLRequest *request) {
    asked = request;
    return NO;
  });
  PinningURLSessionDelegate *pinning = [[PinningURLSessionDelegate alloc] initWithDelegate:nil
                                                                           approovService:service];
  NSURLProtectionSpace *space =
      [[NSURLProtectionSpace alloc] initWithHost:host
                                            port:port
                                        protocol:NSURLProtectionSpaceHTTPS
                                           realm:nil
                            authenticationMethod:NSURLAuthenticationMethodServerTrust];
  NSURLAuthenticationChallenge *challenge =
      [[NSURLAuthenticationChallenge alloc] initWithProtectionSpace:space
                                                 proposedCredential:nil
                                               previousFailureCount:0
                                                    failureResponse:nil
                                                              error:nil
                                                             sender:(id<NSURLAuthenticationChallengeSender>)pinning];
  __block BOOL completed = NO;
  [pinning URLSession:[NSURLSession sharedSession]
      didReceiveChallenge:challenge
        completionHandler:^(NSURLSessionAuthChallengeDisposition disposition, NSURLCredential *credential) {
          completed = YES;
        }];
  ApproovMutatorBridgeReset();
  AssertTrue(completed, @"The challenge must be completed");
  AssertNotNil(asked, @"The pinning hook must be asked");
  AssertEqualObjects(@"/", asked.URL.path, @"The origin has no path");
  AssertEqualObjects(@{}, asked.allHTTPHeaderFields ?: @{}, @"The origin request has no headers");
  return asked.URL;
}

static void TestPinningHookOriginIsNormalised(void) {
  NSURL *named = PinningOriginAskedFor(@"API.Example.COM", 443);
  AssertEqualObjects(@"https://api.example.com/", named.absoluteString, @"The host is lowercase and port 443 omitted");
  NSURL *ported = PinningOriginAskedFor(@"api.example.com", 8443);
  AssertEqualObjects(@"https://api.example.com:8443/", ported.absoluteString, @"Another port is kept");
  NSURL *ipv6 = PinningOriginAskedFor(@"::1", 443);
  AssertEqualObjects(@"https://[::1]/", ipv6.absoluteString, @"An IPv6 literal is bracketed");
}

static void TestPinningMutatorConsultedWhenItKeepsPinning(void) {
  ApproovService *service = FreshService();
  LoadProtectedDomainScenario(nil);
  InitializeService(service, nil);

  __block NSUInteger calls = 0;
  ApproovMutatorBridgeSetPinningHandler(^BOOL(NSURLRequest *request) {
    (void)request;
    calls++;
    return YES;
  });
  [MiniSDKAttesterProxyController setNextPinningDirectiveJSON:@"{\"operation\": \"getPins\", \"shouldFail\": true}"];

  ApproovTrustDecision decision = ApproovTrustDecisionNotPinned;
  NSError *error = nil;
  NSDictionary *reply = PerformPinnedRequest(service, TargetURL(), &decision, &error);
  ApproovMutatorBridgeReset();

  AssertTrue(calls > 0, @"The pinning hook must be consulted for a server-trust challenge");
  AssertNil(reply, @"Keeping pinning with failing pins must still block the request");
  AssertEqualObjects(@(ApproovTrustDecisionBlock), @(decision), @"Keeping pinning must report a block");
}

static void TestFetchWithApproovAllowsValidPins(void) {
  ApproovService *service = FreshService();
  LoadProtectedDomainScenario(nil);
  InitializeService(service, nil);

  NSDictionary *reply = FetchNetworkReply(service, TargetURL(), @{});

  AssertNotNil(reply, @"Valid pins should allow fetchWithApproov to return a worker reply");
  AssertNotNil(HeaderValue(reply, @"Approov-Token"),
               @"Valid pinned fetchWithApproov requests should still include an Approov token");
}

static void TestFetchWithApproovRejectsInvalidPins(void) {
  ApproovService *service = FreshService();
  LoadProtectedDomainScenario(nil);
  InitializeService(service, nil);

  [MiniSDKAttesterProxyController setNextPinningDirectiveJSON:@"{\"operation\": \"getPins\", \"shouldFail\": true}"];

  NSDictionary *result = AwaitRejected(^(RCTPromiseResolveBlock resolve, RCTPromiseRejectBlock reject) {
    [service fetchWithApproov:TargetURL() options:@{} resolver:resolve rejecter:reject];
  });

  AssertEqualObjects(@"network_error", result[@"code"],
                     @"Invalid pins should reject fetchWithApproov as a network error");
  AssertTrue(result[@"message"] != [NSNull null],
             @"Invalid pins should provide a rejection message");
}

static void TestExcludedProtectedURLUsesPinningOnlyWithoutTokenTraceOrSigning(void) {
  ApproovService *service = FreshService();
  LoadProtectedDomainScenario(nil);
  InitializeService(service, nil);

  [service addExclusionURLRegex:@"^.*excluded.*$"];

  NSDictionary *reply = FetchNetworkReply(service,
                                          [NSString stringWithFormat:@"%@/excluded", TargetURL()],
                                          @{@"method": @"POST", @"body": @"{\"hello\":\"world\"}"});

  AssertNil(HeaderValue(reply, @"Approov-Token"),
            @"Excluded protected URLs should not receive an Approov token");
  AssertNil(HeaderValue(reply, @"Approov-TraceID"),
            @"Excluded protected URLs should not receive an Approov trace header");
  AssertNil(HeaderValue(reply, @"Content-Digest"),
            @"Excluded protected URLs should not receive message-signing digest headers");
  AssertNil(HeaderValue(reply, @"Signature"),
            @"Excluded protected URLs should not receive Signature headers");
  AssertNil(HeaderValue(reply, @"Signature-Input"),
            @"Excluded protected URLs should not receive Signature-Input headers");
}

static void TestExcludedProtectedURLStillExercisesPinning(void) {
  ApproovService *service = FreshService();
  LoadProtectedDomainScenario(nil);
  InitializeService(service, nil);

  [service addExclusionURLRegex:@"^.*excluded.*$"];
  [MiniSDKAttesterProxyController setNextPinningDirectiveJSON:@"{\"operation\": \"getPins\", \"shouldFail\": true}"];

  NSDictionary *result = AwaitRejected(^(RCTPromiseResolveBlock resolve, RCTPromiseRejectBlock reject) {
    [service fetchWithApproov:[NSString stringWithFormat:@"%@/excluded", TargetURL()]
                      options:@{}
                     resolver:resolve
                     rejecter:reject];
  });

  AssertEqualObjects(@"network_error", result[@"code"],
                     @"Excluded protected URLs should still fail if pinning fails");
  AssertTrue(result[@"message"] != [NSNull null],
             @"Excluded protected URLs should surface a network error when pinning fails");
}

static void TestUnprotectedDomainsAreUnaffectedByPinningFailures(void) {
  ApproovService *service = FreshService();
  LoadProtectedDomainScenario(nil);
  InitializeService(service, nil);

  [MiniSDKAttesterProxyController setNextPinningDirectiveJSON:@"{\"operation\": \"getPins\", \"shouldFail\": true}"];

  NSDictionary *reply = FetchNetworkReply(service, UnprotectedURL(), @{});

  AssertNil(HeaderValue(reply, @"Approov-Token"),
            @"Unprotected domains should not receive an Approov token even when pinning fails for protected domains");
  AssertNil(HeaderValue(reply, @"Approov-TraceID"),
            @"Unprotected domains should not receive an Approov trace header even when pinning fails for protected domains");
  AssertTrue([reply[@"url"] hasPrefix:UnprotectedURL()],
             @"Unprotected domains should be forwarded unchanged");
}

// Captures the server trust of a TLS connection, then lets the system evaluate it.
@interface ApproovTrustCaptureDelegate : NSObject <NSURLSessionDataDelegate>
@property(nonatomic) SecTrustRef serverTrust;
@end

@implementation ApproovTrustCaptureDelegate
- (void)URLSession:(NSURLSession *)session
    didReceiveChallenge:(NSURLAuthenticationChallenge *)challenge
      completionHandler:(void (^)(NSURLSessionAuthChallengeDisposition, NSURLCredential *))completionHandler {
  (void)session;
  SecTrustRef trust = challenge.protectionSpace.serverTrust;
  @synchronized(self) {
    if ((trust != NULL) && (_serverTrust == NULL))
      _serverTrust = (SecTrustRef)CFRetain(trust);
  }
  completionHandler(NSURLSessionAuthChallengePerformDefaultHandling, nil);
}
- (void)dealloc {
  if (_serverTrust != NULL)
    CFRelease(_serverTrust);
}
@end

// Gets the server trust the protected test host presents.
static SecTrustRef CaptureTargetServerTrust(ApproovTrustCaptureDelegate *delegate) {
  dispatch_semaphore_t semaphore = dispatch_semaphore_create(0);
  NSURLSession *session = [NSURLSession sessionWithConfiguration:[NSURLSessionConfiguration ephemeralSessionConfiguration]
                                                        delegate:delegate
                                                   delegateQueue:nil];
  [[session dataTaskWithURL:[NSURL URLWithString:TargetURL()]
          completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
            (void)data;
            (void)response;
            (void)error;
            dispatch_semaphore_signal(semaphore);
          }] resume];
  dispatch_semaphore_wait(semaphore, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(10 * NSEC_PER_SEC)));
  [session finishTasksAndInvalidate];
  @synchronized(delegate) {
    return delegate.serverTrust;
  }
}

// The pins of a host are looked up without regard to case or a trailing dot, so a host written as
// "API.example.com." is pinned like "api.example.com".
static void TestPinsAreLookedUpByNormalisedHost(void) {
  ApproovService *service = FreshService();
  LoadProtectedDomainScenario(nil);
  InitializeService(service, nil);

  ApproovTrustCaptureDelegate *delegate = [[ApproovTrustCaptureDelegate alloc] init];
  SecTrustRef trust = CaptureTargetServerTrust(delegate);
  AssertTrue(trust != NULL, @"The protected test host should present a server trust");
  if (trust == NULL)
    return;

  NSString *variant = [TargetHost().uppercaseString stringByAppendingString:@"."];
  AssertEqualObjects(@(ApproovTrustDecisionAllow), @([service verifyPins:trust forHost:TargetHost()]),
                     @"The protected test host should match its pins");
  AssertEqualObjects(@(ApproovTrustDecisionAllow), @([service verifyPins:trust forHost:variant]),
                     @"An upper case host with a trailing dot should match the same pins");

  [MiniSDKAttesterProxyController setNextPinningDirectiveJSON:@"{\"operation\": \"getPins\", \"shouldFail\": true}"];
  AssertEqualObjects(@(ApproovTrustDecisionBlock), @([service verifyPins:trust forHost:variant]),
                     @"An upper case host with a trailing dot must be blocked by pins that do not match");
}

static void TestDynamicPinningUpdateChangesTrustDecisionEndToEnd(void) {
  ApproovService *service = FreshService();
  LoadProtectedDomainScenario(nil);
  InitializeService(service, nil);

  ApproovTrustDecision firstDecision = ApproovTrustDecisionNotPinned;
  NSError *firstError = nil;
  NSDictionary *firstReply = PerformPinnedRequest(service, TargetURL(), &firstDecision, &firstError);

  AssertNil(firstError, @"Initial protected request should succeed before a pin update");
  AssertNotNil(firstReply, @"Initial protected request should return a worker reply");
  AssertEqualObjects(@(ApproovTrustDecisionAllow), @(firstDecision),
                     @"Initial protected request should use the configured pins");

  [MiniSDKAttesterProxyController setNextPinningDirectiveJSON:@"{\"operation\": \"getPins\", \"acceptAny\": true}"];

  ApproovTrustDecision secondDecision = ApproovTrustDecisionNotPinned;
  NSError *secondError = nil;
  NSDictionary *secondReply = PerformPinnedRequest(service, TargetURL(), &secondDecision, &secondError);

  AssertNil(secondError, @"Protected request should still succeed after the dynamic pin update");
  AssertNotNil(secondReply, @"Protected request should still return a worker reply after the pin update");
  AssertTrue(secondDecision != ApproovTrustDecisionBlock,
             @"After the dynamic pin update the protected request should continue rather than being blocked");
}

static void TestFetchTokenReturnsSignedTokenWithExpectedClaims(void) {
  ApproovService *service = FreshService();
  LoadProtectedDomainScenario(nil);
  InitializeService(service, nil);

  NSDictionary *result = AwaitResolved(^(RCTPromiseResolveBlock resolve, RCTPromiseRejectBlock reject) {
    [service fetchToken:TargetURL() resolver:resolve rejecter:reject];
  });
  NSDictionary *payload = DecodeJWTBody(result[@"value"]);

  AssertEqualObjects(@"81.149.55.236", payload[@"ip"], @"Token should contain the mini-sdk IP");
  AssertEqualObjects(@"daIvmEWBA2gvZny7a/RC/w==", payload[@"did"], @"Token should contain the mini-sdk device ID");
  AssertEqualObjects(@"j3AWy6", payload[@"mskid"], @"Token should contain the signing key ID");
  AssertEqualObjects(@"IXPSB7TRK26LXE3M", payload[@"arc"], @"Token should contain the ARC");
}

static void TestFetchSecureStringReturnsConfiguredValue(void) {
  ApproovService *service = FreshService();
  LoadProtectedDomainScenario(nil);
  InitializeService(service, nil);

  [MiniSDKAttesterProxyController setNextAttestationDirectiveJSON:@"{\"operation\":\"fetchSecureString\",\"response\":{\"status\":\"SUCCESS\",\"secureString\":\"mini-secret\"}}"];
  NSDictionary *secure = AwaitResolved(^(RCTPromiseResolveBlock resolve, RCTPromiseRejectBlock reject) {
    [service fetchSecureString:@"api-key" newDef:nil resolver:resolve rejecter:reject];
  });
  AssertEqualObjects(@"mini-secret", secure[@"value"], @"Secure string should resolve via mini-sdk");
}

static void TestFetchSecureStringWithUnknownKeyResolvesNil(void) {
  ApproovService *service = FreshService();
  LoadProtectedDomainScenario(nil);
  InitializeService(service, nil);

  [MiniSDKAttesterProxyController setNextAttestationDirectiveJSON:@"{\"operation\":\"fetchSecureString\",\"response\":{\"status\":\"UNKNOWN_KEY\"}}"];
  NSDictionary *secure = AwaitResolved(^(RCTPromiseResolveBlock resolve, RCTPromiseRejectBlock reject) {
    [service fetchSecureString:@"missing-key" newDef:nil resolver:resolve rejecter:reject];
  });
  AssertTrue((secure[@"value"] == nil) || [secure[@"value"] isKindOfClass:[NSNull class]],
             @"Unknown secure string keys should resolve nil");
}

static void TestFetchSecureStringWithInvalidKeyRejects(void) {
  ApproovService *service = FreshService();
  LoadProtectedDomainScenario(nil);
  InitializeService(service, nil);

  NSDictionary *rejected = AwaitRejected(^(RCTPromiseResolveBlock resolve, RCTPromiseRejectBlock reject) {
    [service fetchSecureString:@"" newDef:nil resolver:resolve rejecter:reject];
  });
  AssertEqualObjects(@"fetchSecureString", rejected[@"code"], @"Invalid secure string keys should reject");
  AssertTrue([[rejected[@"message"] lowercaseString] containsString:@"bad key"],
             @"Invalid secure string keys should surface a bad key error distinctly from UNKNOWN_KEY");
}

static void TestFetchSecureStringWithOverlongKeyRejects(void) {
  ApproovService *service = FreshService();
  LoadProtectedDomainScenario(nil);
  InitializeService(service, nil);

  NSString *overlongKey = RepeatString(@"k", 65);
  NSDictionary *rejected = AwaitRejected(^(RCTPromiseResolveBlock resolve, RCTPromiseRejectBlock reject) {
    [service fetchSecureString:overlongKey newDef:nil resolver:resolve rejecter:reject];
  });
  AssertEqualObjects(@"fetchSecureString", rejected[@"code"], @"Overlong secure string keys should reject");
  AssertTrue([[rejected[@"message"] lowercaseString] containsString:@"bad key"],
             @"Overlong secure string keys should surface a bad key error");
}

static void TestFetchSecureStringWithNilKeyRejects(void) {
  ApproovService *service = FreshService();
  LoadProtectedDomainScenario(nil);
  InitializeService(service, nil);

  NSDictionary *rejected = AwaitRejected(^(RCTPromiseResolveBlock resolve, RCTPromiseRejectBlock reject) {
    [service fetchSecureString:nil newDef:nil resolver:resolve rejecter:reject];
  });
  AssertEqualObjects(@"fetchSecureString", rejected[@"code"], @"Nil secure string keys should reject");
  AssertNotNil(rejected[@"message"], @"Nil secure string keys should include an error message");
}

static void TestFetchWithApproovSubstitutesShortAndLongSecureStringValues(void) {
  NSString *longValue = RepeatString(@"v", 2048);
  ApproovService *headerService = FreshService();
  LoadProtectedDomainScenario(@"\"initialSecureStrings\":{\"header-key\":\"x\"}");
  InitializeService(headerService, nil);
  [headerService addSubstitutionHeader:@"Api-Key" requiredPrefix:@""];

  NSDictionary *headerReply = FetchNetworkReply(headerService,
                                                TargetURL(),
                                                @{@"headers": @{@"Api-Key": @"header-key"}});
  AssertEqualObjects(@"x", HeaderValue(headerReply, @"Api-Key"),
                     @"Single-character secure strings should substitute into headers");

  ApproovService *queryService = FreshService();
  NSString *queryBody = [NSString stringWithFormat:
      @"\"initialSecureStrings\":{\"query-key\":\"%@\"}",
      longValue];
  LoadProtectedDomainScenario(queryBody);
  InitializeService(queryService, nil);
  [queryService addSubstitutionQueryParam:@"api_key"];

  NSDictionary *queryReply = FetchNetworkReply(queryService,
                                               [NSString stringWithFormat:@"%@?api_key=query-key", TargetURL()],
                                               @{});
  AssertTrue([queryReply[@"url"] containsString:[NSString stringWithFormat:@"api_key=%@", longValue]],
             @"Long secure strings should substitute into query parameters unchanged");
}

static void TestFetchCustomJWTUseMiniSDK(void) {
  ApproovService *service = FreshService();
  LoadProtectedDomainScenario(nil);
  InitializeService(service, nil);

  NSDictionary *jwt = AwaitResolved(^(RCTPromiseResolveBlock resolve, RCTPromiseRejectBlock reject) {
    [service fetchCustomJWT:@"{\"role\":\"tester\"}" resolver:resolve rejecter:reject];
  });
  NSDictionary *payload = DecodeJWTBody(jwt[@"value"]);
  AssertEqualObjects(@"tester", payload[@"role"], @"Custom JWT payload should be preserved");
}

static void TestFetchCustomJWTSupportsEighteenKilobytePayload(void) {
  ApproovService *service = FreshService();
  LoadProtectedDomainScenario(nil);
  InitializeService(service, nil);

  NSString *largeValue = RepeatString(@"a", 18 * 1024);
  NSData *jsonData = [NSJSONSerialization dataWithJSONObject:@{@"blob": largeValue} options:0 error:nil];
  NSString *payloadJSON = [[NSString alloc] initWithData:jsonData encoding:NSUTF8StringEncoding];
  NSDictionary *jwt = AwaitResolved(^(RCTPromiseResolveBlock resolve, RCTPromiseRejectBlock reject) {
    [service fetchCustomJWT:payloadJSON resolver:resolve rejecter:reject];
  });
  NSDictionary *payload = DecodeJWTBody(jwt[@"value"]);
  AssertEqualObjects(@(18 * 1024), @([payload[@"blob"] length]), @"18KB payload should round-trip through custom JWT");
  AssertEqualObjects(largeValue, payload[@"blob"], @"Large custom JWT payload should be preserved");
}

static void TestFetchCustomJWTWithMalformedPayloadRejects(void) {
  ApproovService *service = FreshService();
  LoadProtectedDomainScenario(nil);
  InitializeService(service, nil);

  NSDictionary *rejected = AwaitRejected(^(RCTPromiseResolveBlock resolve, RCTPromiseRejectBlock reject) {
    [service fetchCustomJWT:@"{\"role\":" resolver:resolve rejecter:reject];
  });
  AssertEqualObjects(@"fetchCustomJWT", rejected[@"code"], @"Malformed custom JWT payloads should reject");
  AssertNotNil(rejected[@"message"], @"Malformed custom JWT payloads should report an error");
}

static void TestFetchCustomJWTRejectsWhenApproovServiceIsDisabled(void) {
  ApproovService *service = FreshService();
  LoadProtectedDomainScenario(nil);
  InitializeService(service, nil);

  [MiniSDKAttesterProxyController setNextAttestationDirectiveJSON:@"{\"operation\":\"fetchCustomJWT\",\"response\":{\"status\":\"NO_APPROOV_SERVICE\"}}"];
  NSDictionary *rejected = AwaitRejected(^(RCTPromiseResolveBlock resolve, RCTPromiseRejectBlock reject) {
    [service fetchCustomJWT:@"{\"role\":\"tester\"}" resolver:resolve rejecter:reject];
  });
  AssertEqualObjects(@"fetchCustomJWT", rejected[@"code"], @"NO_APPROOV_SERVICE custom JWT fetches should reject");
  AssertTrue([rejected[@"message"] hasPrefix:@"Error:"],
             @"Disabled custom JWT fetches should surface a permanent bridge error");
}

static void TestFetchCustomJWTRejectsOnAttestationRejection(void) {
  ApproovService *service = FreshService();
  LoadProtectedDomainScenario(nil);
  InitializeService(service, nil);

  [MiniSDKAttesterProxyController setNextAttestationDirectiveJSON:@"{\"operation\":\"fetchCustomJWT\",\"response\":{\"status\":\"REJECTED\",\"arc\":\"IXPSB7TRK26LXE3M\",\"rejectionReasons\":\"policy\"}}"];
  NSDictionary *rejected = AwaitRejected(^(RCTPromiseResolveBlock resolve, RCTPromiseRejectBlock reject) {
    [service fetchCustomJWT:@"{\"role\":\"tester\"}" resolver:resolve rejecter:reject];
  });
  AssertEqualObjects(@"fetchCustomJWT", rejected[@"code"], @"Rejected custom JWT fetches should reject");
  AssertTrue([rejected[@"message"] containsString:@"Rejected"],
             @"Rejected custom JWT fetches should surface rejection details");
}

static void TestFetchCustomJWTRejectsOnNetworkFailure(void) {
  ApproovService *service = FreshService();
  LoadProtectedDomainScenario(nil);
  InitializeService(service, nil);

  [MiniSDKAttesterProxyController setNextAttestationDirectiveJSON:@"{\"operation\":\"fetchCustomJWT\",\"response\":{\"status\":\"NO_NETWORK\"}}"];
  NSDictionary *rejected = AwaitRejected(^(RCTPromiseResolveBlock resolve, RCTPromiseRejectBlock reject) {
    [service fetchCustomJWT:@"{\"role\":\"tester\"}" resolver:resolve rejecter:reject];
  });
  AssertEqualObjects(@"fetchCustomJWT", rejected[@"code"], @"Network-failed custom JWT fetches should reject");
  AssertTrue([rejected[@"message"] hasPrefix:@"Network error:"],
             @"Network-failed custom JWT fetches should surface a network bridge error");
}

static void TestFetchWithApproovRejectsInvalidMethods(void) {
  ApproovService *service = FreshService();
  NSDictionary *result = AwaitRejected(^(RCTPromiseResolveBlock resolve, RCTPromiseRejectBlock reject) {
    [service fetchWithApproov:TargetURL() options:@{@"method": @(YES)} resolver:resolve rejecter:reject];
  });
  AssertEqualObjects(@"bad_request", result[@"code"], @"Should reject bad_request");
  AssertEqualObjects(@"fetchWithApproov method must be a string when provided", result[@"message"], @"Message mismatch");
}

static void TestFetchWithApproovRejectsInvalidHeaders(void) {
  ApproovService *service = FreshService();
  NSDictionary *result = AwaitRejected(^(RCTPromiseResolveBlock resolve, RCTPromiseRejectBlock reject) {
    [service fetchWithApproov:TargetURL() options:@{@"headers": @(YES)} resolver:resolve rejecter:reject];
  });
  AssertEqualObjects(@"bad_request", result[@"code"], @"Should reject bad_request");
  AssertEqualObjects(@"fetchWithApproov headers must be an object when provided", result[@"message"], @"Message mismatch");
}

static void TestFetchWithApproovRejectsInvalidHeaderNames(void) {
  ApproovService *service = FreshService();
  NSDictionary *result = AwaitRejected(^(RCTPromiseResolveBlock resolve, RCTPromiseRejectBlock reject) {
    [service fetchWithApproov:TargetURL() options:@{@"headers": @{@(YES): @"value"}} resolver:resolve rejecter:reject];
  });
  AssertEqualObjects(@"bad_request", result[@"code"], @"Should reject bad_request");
  AssertEqualObjects(@"fetchWithApproov header names must be strings", result[@"message"], @"Message mismatch");
}

static void TestFetchWithApproovRejectsInvalidHeaderValues(void) {
  ApproovService *service = FreshService();
  NSDictionary *result = AwaitRejected(^(RCTPromiseResolveBlock resolve, RCTPromiseRejectBlock reject) {
    [service fetchWithApproov:TargetURL() options:@{@"headers": @{@"X-Header": @(YES)}} resolver:resolve rejecter:reject];
  });
  AssertEqualObjects(@"bad_request", result[@"code"], @"Should reject bad_request");
  AssertEqualObjects(@"fetchWithApproov header values must be strings", result[@"message"], @"Message mismatch");
}

static void TestFetchWithApproovRejectsInvalidBodies(void) {
  ApproovService *service = FreshService();
  NSDictionary *result = AwaitRejected(^(RCTPromiseResolveBlock resolve, RCTPromiseRejectBlock reject) {
    [service fetchWithApproov:TargetURL() options:@{@"body": @(YES)} resolver:resolve rejecter:reject];
  });
  AssertEqualObjects(@"bad_request", result[@"code"], @"Should reject bad_request");
  AssertEqualObjects(@"fetchWithApproov body must be a string when provided", result[@"message"], @"Message mismatch");
}

static void TestFetchWithApproovAcceptsValidRequests(void) {
  ApproovService *service = FreshService();
  LoadProtectedDomainScenario(nil);
  InitializeService(service, nil);

  NSDictionary *reply = FetchNetworkReply(service, TargetURL(), @{
    @"method": @"POST",
    @"headers": @{
      @"X-Custom-Header": @"custom-value",
      @"Accept": @"application/json"
    },
    @"body": @"{\"test\":\"payload\"}"
  });

  AssertEqualObjects(@"POST", reply[@"method"], @"Backend should receive POST method");
  AssertEqualObjects(@"custom-value", HeaderValue(reply, @"X-Custom-Header"), @"Backend should receive custom header");
  AssertEqualObjects(@"{\"test\":\"payload\"}", reply[@"body"], @"Backend should receive string body");
}

static void TestFetchWithApproovUsesDefaultHeaders(void) {
  ApproovService *service = FreshService();
  LoadProtectedDomainScenario(nil);
  InitializeService(service, nil);

  NSDictionary *reply = FetchNetworkReply(service, TargetURL(), @{});
  AssertNotNil(HeaderValue(reply, @"Approov-Token"), @"Should use default token header");
  AssertNotNil(HeaderValue(reply, @"Approov-TraceID"), @"Should use default trace ID header");
}

static void TestFetchWithApproovUsesCustomHeaders(void) {
  ApproovService *service = FreshService();
  LoadProtectedDomainScenario(nil);
  InitializeService(service, nil);

  [service setTokenHeader:@"Custom-Token" prefix:@"Prefix "];
  [service setTraceIDHeader:@"Custom-TraceID"];

  NSDictionary *reply = FetchNetworkReply(service, TargetURL(), @{});
  NSString *token = HeaderValue(reply, @"Custom-Token");
  NSString *traceID = HeaderValue(reply, @"Custom-TraceID");

  AssertNotNil(token, @"Should use custom token header");
  AssertTrue([token hasPrefix:@"Prefix "], @"Should use custom token prefix");
  AssertNotNil(traceID, @"Should use custom trace ID header");
  AssertNil(HeaderValue(reply, @"Approov-Token"), @"Should NOT use default token header");
  AssertNil(HeaderValue(reply, @"Approov-TraceID"), @"Should NOT use default trace ID header");
}

static void TestFetchWithApproovCanDisableTraceID(void) {
  ApproovService *service = FreshService();
  LoadProtectedDomainScenario(nil);
  InitializeService(service, nil);

  [service setTraceIDHeader:nil];

  NSDictionary *reply = FetchNetworkReply(service, TargetURL(), @{});
  AssertNotNil(HeaderValue(reply, @"Approov-Token"), @"Should still have token");
  AssertNil(HeaderValue(reply, @"Approov-TraceID"), @"Should NOT have trace ID header");
}

static void TestRemoveSubstitutionHeaderRevertsBehavior(void) {
  ApproovService *service = FreshService();
  LoadProtectedDomainScenario(@"\"initialSecureStrings\":{\"header-key\":\"header-secret\"}");
  InitializeService(service, nil);

  [service addSubstitutionHeader:@"Api-Key" requiredPrefix:@""];

  // 1. Verify substitution happens
  NSDictionary *reply1 = FetchNetworkReply(service, TargetURL(), @{@"headers": @{@"Api-Key": @"header-key"}});
  AssertEqualObjects(@"header-secret", HeaderValue(reply1, @"Api-Key"), @"Should substitute header");

  // 2. Remove substitution and verify it reverts
  [service removeSubstitutionHeader:@"Api-Key"];
  NSDictionary *reply2 = FetchNetworkReply(service, TargetURL(), @{@"headers": @{@"Api-Key": @"header-key"}});
  AssertEqualObjects(@"header-key", HeaderValue(reply2, @"Api-Key"), @"Should revert header substitution");
}

static void TestRemoveSubstitutionQueryParamRevertsBehavior(void) {
  ApproovService *service = FreshService();
  LoadProtectedDomainScenario(@"\"initialSecureStrings\":{\"query-key\":\"query-secret\"}");
  InitializeService(service, nil);

  [service addSubstitutionQueryParam:@"api_key"];

  // 1. Verify substitution happens
  NSDictionary *reply1 = FetchNetworkReply(service, [TargetURL() stringByAppendingString:@"?api_key=query-key"], @{});
  AssertTrue([reply1[@"url"] containsString:@"api_key=query-secret"], @"Should substitute query param");

  // 2. Remove substitution and verify it reverts
  [service removeSubstitutionQueryParam:@"api_key"];
  NSDictionary *reply2 = FetchNetworkReply(service, [TargetURL() stringByAppendingString:@"?api_key=query-key"], @{});
  AssertTrue([reply2[@"url"] containsString:@"api_key=query-key"], @"Should revert query substitution");
}

static void TestRemoveExclusionURLRegexRevertsBehavior(void) {
  ApproovService *service = FreshService();
  LoadProtectedDomainScenario(nil);
  InitializeService(service, nil);

  NSString *regex = @"^.*excluded.*$";
  [service addExclusionURLRegex:regex];

  // 1. Verify exclusion happens (no token)
  NSDictionary *reply1 = FetchNetworkReply(service, [TargetURL() stringByAppendingString:@"/excluded"], @{});
  AssertNil(HeaderValue(reply1, @"Approov-Token"), @"Should be excluded (no token)");

  // 2. Remove exclusion and verify it is protected again
  [service removeExclusionURLRegex:regex];
  NSDictionary *reply2 = FetchNetworkReply(service, [TargetURL() stringByAppendingString:@"/excluded"], @{});
  AssertNotNil(HeaderValue(reply2, @"Approov-Token"), @"Should be protected again (has token)");
}

static void TestFetchWithApproovInjectsStatusWhenNoToken(void) {
  ApproovService *service = FreshService();
  LoadProtectedDomainScenario(nil);
  InitializeService(service, nil);

  useApproovStatusIfNoToken = YES;
  [MiniSDKAttesterProxyController setNextAttestationDirectiveJSON:@"{\"operation\":\"fetchApproovToken\",\"response\":{\"status\":\"NO_APPROOV_SERVICE\"}}"];

  NSDictionary *reply = FetchNetworkReply(service, TargetURL(), @{});
  NSString *token = HeaderValue(reply, @"Approov-Token");
  
  AssertEqualObjects(@"NO_APPROOV_SERVICE", token, @"Should inject the status name when token is missing");
}

// NO_APPROOV_SERVICE proceeds with an empty token header and the trace header, even an empty one, as
// evidence for the backend that Approov processing occurred.
static void TestNoApproovServiceSendsEmptyTokenAndTraceHeaders(void) {
  ApproovService *service = FreshService();
  LoadProtectedDomainScenario(nil);
  InitializeService(service, nil);

  [MiniSDKAttesterProxyController setNextAttestationDirectiveJSON:@"{\"operation\":\"fetchApproovToken\",\"response\":{\"status\":\"NO_APPROOV_SERVICE\",\"token\":\"\",\"traceID\":\"\"}}"];

  NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:TargetURL()]];
  ApproovInterceptorResult *result = [service interceptRequest:request];
  AssertEqualIntegers(ApproovInterceptorActionProceed, result.action, @"NO_APPROOV_SERVICE should proceed");
  AssertEqualObjects(@"", [result.request valueForHTTPHeaderField:@"Approov-Token"],
                     @"NO_APPROOV_SERVICE should send an empty token header");
  AssertEqualObjects(@"", [result.request valueForHTTPHeaderField:@"Approov-TraceID"],
                     @"NO_APPROOV_SERVICE should send the trace header, even an empty one");
}

static void TestFetchWithApproovInjectsStatusWithCustomMutator(void) {
  ApproovService *service = FreshService();
  LoadProtectedDomainScenario(nil);
  InitializeService(service, nil);

  useApproovStatusIfNoToken = YES;
  
  // Set custom mutator handler to allow POOR_NETWORK
  ApproovMutatorBridgeSetFetchTokenHandler(^BOOL(id result, NSString *url, NSError **error) {
    ApproovTokenFetchResult *fetchResult = (ApproovTokenFetchResult *)result;
    if (fetchResult.status == ApproovTokenFetchStatusPoorNetwork) {
      return YES;
    }
    return NO;
  });

  [MiniSDKAttesterProxyController setNextAttestationDirectiveJSON:@"{\"operation\":\"fetchApproovToken\",\"response\":{\"status\":\"POOR_NETWORK\"}}"];

  NSDictionary *reply = FetchNetworkReply(service, TargetURL(), @{});
  NSString *token = HeaderValue(reply, @"Approov-Token");
  
  AssertEqualObjects(@"POOR_NETWORK", token, @"Should inject the POOR_NETWORK status name when allowed by mutator");
  
  ApproovMutatorBridgeReset();
}

static void TestSetDataHashInTokenDirect(void) {
  ApproovService *service = FreshService();
  LoadProtectedDomainScenario(nil);
  InitializeService(service, nil);

  AwaitResolved(^(RCTPromiseResolveBlock resolve, RCTPromiseRejectBlock reject) {
    [service setDataHashInToken:@"manual-data-hash" resolver:resolve rejecter:reject];
  });

  NSDictionary *reply = FetchNetworkReply(service, TargetURL(), @{});
  NSString *token = HeaderValue(reply, @"Approov-Token");
  AssertNotNil(token, @"Token should not be nil");

  NSDictionary *payload = DecodeJWTBody(token);
  AssertEqualObjects(SHA256Base64(@"manual-data-hash"), payload[@"pay"], @"Data hash should match manual value");
}

static void TestSetDataHashInTokenEmptyClearsPayClaim(void) {
  ApproovService *service = FreshService();
  LoadProtectedDomainScenario(nil);
  InitializeService(service, nil);

  AwaitResolved(^(RCTPromiseResolveBlock resolve, RCTPromiseRejectBlock reject) {
    [service setDataHashInToken:@"" resolver:resolve rejecter:reject];
  });

  NSDictionary *reply = FetchNetworkReply(service, TargetURL(), @{});
  NSString *token = HeaderValue(reply, @"Approov-Token");
  AssertNotNil(token, @"Token should not be nil");

  NSDictionary *payload = DecodeJWTBody(token);
  AssertNil(payload[@"pay"], @"Pay claim should be missing for an empty manual data hash");
}

static void TestSetDataHashInTokenNilClearsPayClaim(void) {
  ApproovService *service = FreshService();
  LoadProtectedDomainScenario(nil);
  InitializeService(service, nil);

  AwaitResolved(^(RCTPromiseResolveBlock resolve, RCTPromiseRejectBlock reject) {
    [service setDataHashInToken:nil resolver:resolve rejecter:reject];
  });

  NSDictionary *reply = FetchNetworkReply(service, TargetURL(), @{});
  NSString *token = HeaderValue(reply, @"Approov-Token");
  AssertNotNil(token, @"Token should not be nil");

  NSDictionary *payload = DecodeJWTBody(token);
  AssertNil(payload[@"pay"], @"Pay claim should be missing after clearing the manual data hash");
}

static void TestSetBindingHeaderMissing(void) {
  ApproovService *service = FreshService();
  LoadProtectedDomainScenario(nil);
  InitializeService(service, nil);

  [service setBindingHeader:@"X-Custom-Binding"];

  // Request WITHOUT X-Custom-Binding
  NSDictionary *reply = FetchNetworkReply(service, TargetURL(), @{});
  NSString *token = HeaderValue(reply, @"Approov-Token");
  AssertNotNil(token, @"Token should not be nil");

  NSDictionary *payload = DecodeJWTBody(token);
  AssertNil(payload[@"pay"], @"Pay claim should be missing when binding header is absent");
}

static void TestSetBindingHeaderEmpty(void) {
  ApproovService *service = FreshService();
  LoadProtectedDomainScenario(nil);
  InitializeService(service, nil);

  [service setBindingHeader:@"X-Custom-Binding"];

  NSDictionary *reply = FetchNetworkReply(service, TargetURL(), @{@"headers": @{@"X-Custom-Binding": @""}});
  NSString *token = HeaderValue(reply, @"Approov-Token");
  AssertNotNil(token, @"Token should not be nil");

  NSDictionary *payload = DecodeJWTBody(token);
  AssertNil(payload[@"pay"], @"Pay claim should be missing when binding header value is empty");
}

static void TestInterceptRequestFailsOnBadURL(void) {
  ApproovService *service = FreshService();
  NSURL *url = [NSURL URLWithString:@"file:///tmp/no-host"];
  NSURLRequest *request = [NSURLRequest requestWithURL:url];

  ApproovInterceptorResult *result = [service interceptRequest:request];

  AssertEqualIntegers(ApproovInterceptorActionFail, result.action,
                      @"Bad URLs should fail");
  AssertEqualObjects(@"bad URL", result.message,
                     @"Bad URL message should use the Approov status string");
}

static void TestInterceptRequestForwardsLocalhost(void) {
  ApproovService *service = FreshService();
  NSURLRequest *request =
      [NSURLRequest requestWithURL:[NSURL URLWithString:@"https://localhost/health"]];

  ApproovInterceptorResult *result = [service interceptRequest:request];

  AssertEqualIntegers(ApproovInterceptorActionProceed, result.action,
                      @"localhost should proceed");
  AssertEqualObjects(@"localhost forwarded", result.message,
                     @"localhost should be forwarded unchanged");
}

static void TestInterceptRequestForwardsDevelopmentHostsInDebug(void) {
  // The suite compiles with -DDEBUG=1, so this exercises the debug-only path.
  ApproovService *service = FreshService();
  for (NSString *url in @[ @"http://127.0.0.1:8081/status", @"http://[::1]:8081/status" ]) {
    NSURLRequest *request = [NSURLRequest requestWithURL:[NSURL URLWithString:url]];

    ApproovInterceptorResult *result = [service interceptRequest:request];

    AssertEqualIntegers(ApproovInterceptorActionProceed, result.action,
                        @"development host should proceed in a debug build");
    AssertEqualObjects(@"development host forwarded", result.message,
                       @"development host should be forwarded before any Approov processing");
  }

  NSURLRequest *lan =
      [NSURLRequest requestWithURL:[NSURL URLWithString:@"http://192.168.1.10:8081/status"]];
  ApproovInterceptorResult *lanResult = [service interceptRequest:lan];
  AssertTrue(![@"development host forwarded" isEqualToString:lanResult.message],
             @"a LAN address is not a development host and must not be skipped");
}

static void TestInterceptRequestForwardsWhenUninitialized(void) {
  ApproovService *service = FreshService();
  NSURLRequest *request =
      [NSURLRequest requestWithURL:[NSURL URLWithString:@"https://example.com/data"]];

  NSTimeInterval started = [[NSProcessInfo processInfo] systemUptime];
  ApproovInterceptorResult *result = [service interceptRequest:request];
  AssertTrue([[NSProcessInfo processInfo] systemUptime] - started < 1.0,
             @"Uninitialized requests must not wait for the former 2.5 second grace period");

  AssertEqualIntegers(ApproovInterceptorActionProceed, result.action,
                      @"Uninitialized requests should forward without a startup wait");
  AssertEqualObjects(@"uninitalized forwarded", result.message,
                     @"Uninitialized path should forward without mutation");
}

static void TestInterceptRequestAddsTokenTrace(void) {
  ApproovService *service = FreshService();
  LoadProtectedDomainScenario(nil);
  InitializeService(service, nil);

  [service setTokenHeader:@"Approov-Token" prefix:@"Bearer "];

  NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:TargetURL()]];
  ApproovInterceptorResult *result = [service interceptRequest:request];

  AssertEqualIntegers(ApproovInterceptorActionProceed, result.action,
                      @"Successful intercept should proceed");
  NSString *token = [result.request valueForHTTPHeaderField:@"Approov-Token"];
  AssertTrue([token hasPrefix:@"Bearer "], @"Success path should add the Approov token with prefix");
  AssertNotNil([result.request valueForHTTPHeaderField:@"Approov-TraceID"],
               @"Success path should add the trace header");
}

static void TestInterceptRequestOnMainThreadSkipsApproovProcessing(void) {
  ApproovService *service = FreshService();
  LoadProtectedDomainScenario(nil);
  InitializeService(service, nil);

  [service setTokenHeader:@"Approov-Token" prefix:@"Bearer "];

  // A third-party SDK can start a request on the main queue. A token fetch there would
  // block the main thread, so the request must be forwarded as it came, without a wait.
  __block ApproovInterceptorResult *mainResult = nil;
  __block BOOL ranOnMainThread = NO;
  NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:TargetURL()]];
  dispatch_sync(dispatch_get_main_queue(), ^{
    ranOnMainThread = [NSThread isMainThread];
    mainResult = [service interceptRequest:request];
  });

  AssertTrue(ranOnMainThread, @"The request must have been intercepted on the main thread");
  AssertEqualIntegers(ApproovInterceptorActionProceed, mainResult.action,
                      @"A main thread request should be forwarded, not failed");
  AssertEqualObjects(@"main thread forwarded", mainResult.message,
                     @"The main thread skip should be reported");
  AssertNil([mainResult.request valueForHTTPHeaderField:@"Approov-Token"],
            @"A main thread request must not wait for or carry an Approov token");
  AssertNil([mainResult.request valueForHTTPHeaderField:@"Approov-TraceID"],
            @"A main thread request must not carry a trace header");

  // The same request from a background thread is still protected.
  AssertTrue(![NSThread isMainThread], @"The test body should run off the main thread");
  ApproovInterceptorResult *backgroundResult = [service interceptRequest:request];
  AssertTrue([[backgroundResult.request valueForHTTPHeaderField:@"Approov-Token"] hasPrefix:@"Bearer "],
             @"A background thread request should still get the Approov token");
}

static void TestInterceptRequestSuccessWithEmptyTokenOmitsEmptyHeaders(void) {
  ApproovService *service = FreshService();
  LoadProtectedDomainScenario(nil);
  InitializeService(service, nil);

  [MiniSDKAttesterProxyController setNextAttestationDirectiveJSON:@"{\"operation\":\"fetchApproovToken\",\"response\":{\"status\":\"UNPROTECTED_URL\",\"token\":\"\",\"traceID\":\"\"}}"];

  NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:TargetURL()]];
  ApproovInterceptorResult *result = [service interceptRequest:request];

  AssertEqualIntegers(ApproovInterceptorActionProceed, result.action,
                      @"Empty-token success (or unprotected) should still proceed");
  AssertNil([result.request valueForHTTPHeaderField:@"Approov-Token"],
            @"Empty-token success should omit the token header");
  AssertNil([result.request valueForHTTPHeaderField:@"Approov-TraceID"],
            @"Empty-token success should omit the trace header");
}

static void TestInterceptRequestDefaultMutatorFailsClosedOnMitm(void) {
  ApproovService *service = FreshService();
  LoadProtectedDomainScenario(nil);
  InitializeService(service, nil);

  [MiniSDKAttesterProxyController setNextAttestationDirectiveJSON:@"{\"operation\":\"fetchApproovToken\",\"response\":{\"status\":\"MITM_DETECTED\"}}"];

  NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:TargetURL()]];
  ApproovInterceptorResult *result = [service interceptRequest:request];

  AssertEqualIntegers(ApproovInterceptorActionRetry, result.action,
                      @"Default mutator should fail closed on MITM by blocking the request");
  AssertTrue([result.message containsString:@"MITM detected"],
             @"Fail-closed MITM behavior should surface the status");
}

static void TestInterceptRequestCanProceedOnMitmWithStatusHeader(void) {
  ApproovService *service = FreshService();
  LoadProtectedDomainScenario(nil);
  InitializeService(service, nil);

  [service setTokenHeader:@"Approov-Token" prefix:@"Bearer "];
  useApproovStatusIfNoToken = YES;

  [MiniSDKAttesterProxyController setNextAttestationDirectiveJSON:@"{\"operation\":\"fetchApproovToken\",\"response\":{\"status\":\"MITM_DETECTED\"}}"];
  ApproovMutatorBridgeSetFetchTokenHandler(^BOOL(id result, NSString *url, NSError **errorPointer) {
    (void)result;
    (void)url;
    (void)errorPointer;
    return YES;
  });

  NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:TargetURL()]];
  ApproovInterceptorResult *result = [service interceptRequest:request];

  AssertEqualIntegers(ApproovInterceptorActionProceed, result.action,
                      @"Custom mutator should be able to proceed on MITM");
  AssertEqualObjects(@"Bearer MITM_DETECTED",
                     [result.request valueForHTTPHeaderField:@"Approov-Token"],
                     @"Proceeding failure states should expose the status name in the token header");
  
  ApproovMutatorBridgeReset();
}

static void TestInterceptRequestRetriesOnNetworkFailure(void) {
  ApproovService *service = FreshService();
  LoadProtectedDomainScenario(nil);
  InitializeService(service, nil);

  [MiniSDKAttesterProxyController setNextAttestationDirectiveJSON:@"{\"operation\":\"fetchApproovToken\",\"response\":{\"status\":\"NO_NETWORK\"}}"];

  NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:TargetURL()]];
  ApproovInterceptorResult *result = [service interceptRequest:request];

  AssertEqualIntegers(ApproovInterceptorActionRetry, result.action,
                      @"No-network fetches should recommend retry");
  AssertTrue([result.message containsString:@"no network"],
             @"Retry path should expose the network status");
}

static void TestInterceptRequestDefaultsNoApproovServiceToProceed(void) {
  ApproovService *service = FreshService();
  LoadProtectedDomainScenario(nil);
  InitializeService(service, nil);

  [MiniSDKAttesterProxyController setNextAttestationDirectiveJSON:@"{\"operation\":\"fetchApproovToken\",\"response\":{\"status\":\"NO_APPROOV_SERVICE\"}}"];

  NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:TargetURL()]];
  ApproovInterceptorResult *result = [service interceptRequest:request];

  AssertEqualIntegers(ApproovInterceptorActionProceed, result.action,
                      @"NO_APPROOV_SERVICE should proceed by default");
  AssertEqualObjects(@"no Approov service", result.message,
                     @"Proceed path should surface the service status");
}

static void TestInterceptRequestHonorsCustomNoApproovServiceBlocks(void) {
  ApproovService *service = FreshService();
  LoadProtectedDomainScenario(nil);
  InitializeService(service, nil);

  [MiniSDKAttesterProxyController setNextAttestationDirectiveJSON:@"{\"operation\":\"fetchApproovToken\",\"response\":{\"status\":\"NO_APPROOV_SERVICE\"}}"];
  ApproovMutatorBridgeSetFetchTokenHandler(^BOOL(id result, NSString *url, NSError **errorPointer) {
    (void)result;
    (void)url;
    if (errorPointer != NULL) {
      *errorPointer = [NSError errorWithDomain:@"io.approov.reactnative.tests"
                                          code:1
                                      userInfo:@{
                                        NSLocalizedDescriptionKey :
                                            @"custom no service block"
                                      }];
    }
    return NO;
  });

  NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:TargetURL()]];
  ApproovInterceptorResult *result = [service interceptRequest:request];

  AssertEqualIntegers(ApproovInterceptorActionFail, result.action,
                      @"Custom mutators should be able to block NO_APPROOV_SERVICE");
  AssertEqualObjects(@"custom no service block", result.message,
                     @"Custom mutator failures should be surfaced");
  
  ApproovMutatorBridgeReset();
}

static void TestInitializeAcceptsOptionsComment(void) {
  ApproovService *service = FreshService();
  LoadProtectedDomainScenario(nil);

  AwaitResolved(^(RCTPromiseResolveBlock resolve, RCTPromiseRejectBlock reject) {
    [service initialize:kValidInitialConfig
                comment:@"options:prefetch"
               resolver:resolve
               rejecter:reject];
  });

  AssertTrue(isInitialized, @"options: comment should allow initialization");
  NSDictionary *enabled = AwaitResolved(^(RCTPromiseResolveBlock resolve, RCTPromiseRejectBlock reject) {
    [service isApproovEnabled:resolve rejecter:reject];
  });
  AssertEqualObjects(@(YES), enabled[@"value"], @"options: comment should enable Approov");
}

static void TestInitializeIgnoresSameConfigWithOptionsComment(void) {
  ApproovService *service = FreshService();
  LoadProtectedDomainScenario(nil);

  AwaitResolved(^(RCTPromiseResolveBlock resolve, RCTPromiseRejectBlock reject) {
    [service initialize:kValidInitialConfig
                comment:@"options:prefetch"
               resolver:resolve
               rejecter:reject];
  });
  NSDictionary *second = AwaitResolved(^(RCTPromiseResolveBlock resolve, RCTPromiseRejectBlock reject) {
    [service initialize:kValidInitialConfig
                comment:@"options:prefetch"
               resolver:resolve
               rejecter:reject];
  });

  AssertTrue(isInitialized, @"Same-config with options: should keep the layer initialized");
  AssertEqualObjects([NSNull null], second[@"value"],
                     @"Same-config with options: should resolve without error");
}

static void TestInitializeWithDifferentConfigPreservesExistingState(void) {
  ApproovService *service = FreshService();
  LoadProtectedDomainScenario(nil);

  AwaitResolved(^(RCTPromiseResolveBlock resolve, RCTPromiseRejectBlock reject) {
    [service initialize:kValidInitialConfig comment:nil resolver:resolve rejecter:reject];
  });

  AssertTrue(isInitialized, @"Initial config should mark the layer initialized");
  NSDictionary *enabledBefore = AwaitResolved(^(RCTPromiseResolveBlock resolve, RCTPromiseRejectBlock reject) {
    [service isApproovEnabled:resolve rejecter:reject];
  });
  AssertEqualObjects(@(YES), enabledBefore[@"value"], @"Approov should be enabled after valid init");

  NSDictionary *rejected = AwaitRejected(^(RCTPromiseResolveBlock resolve, RCTPromiseRejectBlock reject) {
    [service initialize:@"#different-config" comment:nil resolver:resolve rejecter:reject];
  });

  AssertEqualObjects(@"initialize", rejected[@"code"],
                     @"Different-config reinitialization should reject");
  // Per TESTING_REQUIREMENTS §17-18: failure preserves the prior operating state.
  AssertTrue(isInitialized,
             @"Different-config rejection should preserve the initialized state");
  NSDictionary *enabledAfter = AwaitResolved(^(RCTPromiseResolveBlock resolve, RCTPromiseRejectBlock reject) {
    [service isApproovEnabled:resolve rejecter:reject];
  });
  AssertEqualObjects(@(YES), enabledAfter[@"value"],
                     @"Different-config rejection should preserve the enabled state");

  // Verify the original configuration still works.
  NSDictionary *reply = FetchNetworkReply(service, TargetURL(), @{});
  AssertNotNil(HeaderValue(reply, @"Approov-Token"),
               @"Original config should remain functional after a different-config rejection");
}

// A caller delegate implementing only two optional callbacks, as an app's (or a
// networking library's) delegate may. It implements neither
// didReceiveResponse:completionHandler: nor willPerformHTTPRedirection:, so the
// pinning delegate must complete those handlers itself.
@interface ApproovPartialRedirectProbeDelegate : NSObject <NSURLSessionDataDelegate>
@property(nonatomic, strong) NSMutableData *data;
@property(nonatomic, strong) dispatch_semaphore_t done;
@property(nonatomic, strong) NSError *error;
@end

@implementation ApproovPartialRedirectProbeDelegate
- (instancetype)init {
  self = [super init];
  if (self != nil) {
    _data = [NSMutableData data];
    _done = dispatch_semaphore_create(0);
  }
  return self;
}
- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)dataTask didReceiveData:(NSData *)data {
  [_data appendData:data];
}
- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error {
  _error = error;
  dispatch_semaphore_signal(_done);
}
@end

// A caller delegate that does implement the redirect callback and records the
// request it is offered.
@interface ApproovFullRedirectProbeDelegate : ApproovPartialRedirectProbeDelegate
@property(nonatomic, strong) NSURLRequest *offeredRedirect;
@end

@implementation ApproovFullRedirectProbeDelegate
- (void)URLSession:(NSURLSession *)session
                          task:(NSURLSessionTask *)task
    willPerformHTTPRedirection:(NSHTTPURLResponse *)response
                    newRequest:(NSURLRequest *)request
             completionHandler:(void (^)(NSURLRequest *))completionHandler {
  _offeredRedirect = request;
  completionHandler(request);
}
@end

// A caller delegate that redirects somewhere else: it completes with the
// request it is offered, sent to retargetURL instead, or refuses the redirect
// when refuse is set. Built from the offered request, as a delegate would.
@interface ApproovRetargetingRedirectProbeDelegate : ApproovPartialRedirectProbeDelegate
@property(nonatomic, copy) NSString *retargetURL;
@property(nonatomic) BOOL refuse;
@property(nonatomic, strong) NSURLRequest *offeredRedirect;
@end

@implementation ApproovRetargetingRedirectProbeDelegate
- (void)URLSession:(NSURLSession *)session
                          task:(NSURLSessionTask *)task
    willPerformHTTPRedirection:(NSHTTPURLResponse *)response
                    newRequest:(NSURLRequest *)request
             completionHandler:(void (^)(NSURLRequest *))completionHandler {
  _offeredRedirect = request;
  if (_refuse) {
    completionHandler(nil);
    return;
  }
  NSMutableURLRequest *chosen = [request mutableCopy];
  chosen.URL = [NSURL URLWithString:_retargetURL];
  completionHandler(chosen);
}
@end

// A caller delegate that ignores the redirect it is offered and builds its own from the task's
// current request, which still carries what Approov applied, appends a value to Api-Key and
// sends it to retargetURL.
@interface ApproovAppendingRedirectProbeDelegate : ApproovPartialRedirectProbeDelegate
@property(nonatomic, copy) NSString *retargetURL;
@end

@implementation ApproovAppendingRedirectProbeDelegate
- (void)URLSession:(NSURLSession *)session
                          task:(NSURLSessionTask *)task
    willPerformHTTPRedirection:(NSHTTPURLResponse *)response
                    newRequest:(NSURLRequest *)request
             completionHandler:(void (^)(NSURLRequest *))completionHandler {
  NSMutableURLRequest *chosen = [task.currentRequest mutableCopy];
  chosen.URL = [NSURL URLWithString:_retargetURL];
  [chosen addValue:@"extra" forHTTPHeaderField:@"Api-Key"];
  completionHandler(chosen);
}
@end

// Initializes a protected service with header and query substitution and an
// interceptor that wraps sessions of the probe delegates.
static ApproovService *RedirectTestServiceWithSecrets(NSString *secrets) {
  ApproovService *service = FreshService();
  LoadProtectedDomainScenario([NSString stringWithFormat:@"\"initialSecureStrings\":%@", secrets]);
  InitializeService(service, nil);
  [service addSubstitutionHeader:@"Api-Key" requiredPrefix:@""];
  [service addSubstitutionQueryParam:@"api_key"];
  [ApproovRCTInterceptor startWithApproovService:service];
  [ApproovRCTInterceptor addAllowedDelegate:@"ApproovPartialRedirectProbeDelegate"];
  [ApproovRCTInterceptor addAllowedDelegate:@"ApproovFullRedirectProbeDelegate"];
  [ApproovRCTInterceptor addAllowedDelegate:@"ApproovRetargetingRedirectProbeDelegate"];
  [ApproovRCTInterceptor addAllowedDelegate:@"ApproovAppendingRedirectProbeDelegate"];
  return service;
}

static ApproovService *RedirectTestService(void) {
  return RedirectTestServiceWithSecrets(
      @"{\"header-key\":\"header-secret\",\"query-key\":\"query-secret\"}");
}

static NSMutableURLRequest *AppRedirectRequest(NSString *url, NSString *method) {
  NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:url]];
  request.HTTPMethod = method;
  if ([method isEqualToString:@"POST"]) {
    request.HTTPBody = [@"{\"a\":1}" dataUsingEncoding:NSUTF8StringEncoding];
    [request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
  }
  [request setValue:@"header-key" forHTTPHeaderField:@"Api-Key"];
  [request setValue:@"mine" forHTTPHeaderField:@"X-App"];
  return request;
}

// Offers the session's (pinning) delegate a redirect of the task's current
// request, built the way URLSession builds one: the previous attempt's headers
// and NSURLProtocol properties carried over, with the new URL and method, and
// the body dropped when the method becomes GET. Returns the request the
// delegate completes with, failing if it never completes.
static NSURLRequest *OfferRedirectFrom(NSURLSession *session, NSURLSessionTask *task, NSURLRequest *from,
                                       NSInteger status, NSString *location, NSString *method);

static NSURLRequest *OfferRedirect(NSURLSession *session, NSURLSessionTask *task, NSInteger status,
                                   NSString *location, NSString *method) {
  return OfferRedirectFrom(session, task, task.currentRequest, status, location, method);
}

// Offers a redirect built from the given request, as URLSession builds the
// next hop from the request it sent last.
static NSURLRequest *OfferRedirectFrom(NSURLSession *session, NSURLSessionTask *task, NSURLRequest *from,
                                       NSInteger status, NSString *location, NSString *method) {
  NSMutableURLRequest *redirect = [from mutableCopy];
  redirect.URL = [NSURL URLWithString:location];
  if (method != nil && ![method isEqualToString:redirect.HTTPMethod]) {
    redirect.HTTPMethod = method;
    redirect.HTTPBody = nil;
    [redirect setValue:nil forHTTPHeaderField:@"Content-Type"];
  }
  NSHTTPURLResponse *response =
      [[NSHTTPURLResponse alloc] initWithURL:from.URL
                                  statusCode:status
                                 HTTPVersion:@"HTTP/1.1"
                                headerFields:@{@"Location": location}];
  dispatch_semaphore_t done = dispatch_semaphore_create(0);
  __block NSURLRequest *followUp = nil;
  id<NSURLSessionTaskDelegate> delegate = (id<NSURLSessionTaskDelegate>)session.delegate;
  [delegate URLSession:session
                        task:task
  willPerformHTTPRedirection:response
                  newRequest:redirect
           completionHandler:^(NSURLRequest *request) {
             followUp = request;
             dispatch_semaphore_signal(done);
           }];
  if (dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(10 * NSEC_PER_SEC))) != 0) {
    Fail(@"Redirect completion handler was never called (task would stall)");
  }
  return followUp;
}

// TESTING_REQUIREMENTS 4b: a caller delegate without
// didReceiveResponse:completionHandler: must not stall a delegate-routed task.
// Before the fix the pinning delegate forwarded that callback unconditionally,
// so the handler was never called and every such task timed out.
static void TestPartialCallerDelegateDoesNotStallTask(void) {
  RedirectTestService();
  ApproovPartialRedirectProbeDelegate *caller = [ApproovPartialRedirectProbeDelegate new];
  NSURLSession *session = [NSURLSession sessionWithConfiguration:NSURLSessionConfiguration.ephemeralSessionConfiguration
                                                        delegate:caller
                                                   delegateQueue:nil];
  AssertTrue([session.delegate isKindOfClass:[PinningURLSessionDelegate class]],
             @"Allowlisted delegate should be wrapped by the pinning delegate");
  [[session dataTaskWithRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:TargetURL()]]] resume];
  BOOL completed = dispatch_semaphore_wait(caller.done, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(10 * NSEC_PER_SEC))) == 0;
  [session invalidateAndCancel];
  AssertTrue(completed, @"Task stalled: didReceiveResponse completion handler was not called");
  AssertNil(caller.error, @"Task should complete without error");
  NSDictionary *reply = [NSJSONSerialization JSONObjectWithData:caller.data options:0 error:nil];
  AssertNotNil(HeaderValue(reply, @"Approov-Token"), @"Protected request should carry a token");
}

// A failed task with a substituted query does not put the query in any log line. The first task fails
// its pin check, so the pinning delegate logs the task error, whose failing URL holds the substituted
// query. The second task is made from the processed request of the first, as an app that sends a request
// again can do, and is cancelled, so the interceptor logs a request that holds the secure string and the
// pinning delegate logs a second task error. Every log line is captured at the most verbose level.
static void TestFailedTaskWithSubstitutedQueryLogsNoQuery(void) {
  NSString *secret = @"query-secret-for-log-check";
  RedirectTestServiceWithSecrets([NSString stringWithFormat:@"{\"query-key\":\"%@\"}", secret]);
  NSMutableArray<NSString *> *lines = [NSMutableArray array];
  int previousLevel = getApproovLogLevel();
  setApproovLogLevel(APPROOV_EXTREME);
  ApproovLogSinkForTesting = ^(int level, NSString *line) {
    (void)level;
    @synchronized(lines) {
      [lines addObject:line];
    }
  };

  ApproovPartialRedirectProbeDelegate *caller = [ApproovPartialRedirectProbeDelegate new];
  NSURLSession *session = [NSURLSession sessionWithConfiguration:NSURLSessionConfiguration.ephemeralSessionConfiguration
                                                        delegate:caller
                                                   delegateQueue:nil];
  [MiniSDKAttesterProxyController setNextPinningDirectiveJSON:@"{\"operation\": \"getPins\", \"shouldFail\": true}"];
  NSURL *url = [NSURL URLWithString:[NSString stringWithFormat:@"%@/fail?api_key=query-key", TargetURL()]];
  NSURLSessionDataTask *task = [session dataTaskWithRequest:[NSURLRequest requestWithURL:url]];
  AssertTrue([task.currentRequest.URL.absoluteString containsString:secret],
             @"The task should carry the substituted query");
  [task resume];
  BOOL completed = dispatch_semaphore_wait(caller.done, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(10 * NSEC_PER_SEC))) == 0;
  AssertTrue(completed, @"The task with the wrong pins should complete");
  AssertNotNil(caller.error, @"The task with the wrong pins should fail");

  NSURLSessionDataTask *again = [session dataTaskWithRequest:task.currentRequest];
  [again resume];
  [again cancel];
  completed = dispatch_semaphore_wait(caller.done, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(10 * NSEC_PER_SEC))) == 0;
  AssertTrue(completed, @"The cancelled task should complete");
  [session invalidateAndCancel];

  ApproovLogSinkForTesting = nil;
  setApproovLogLevel(previousLevel);
  NSArray<NSString *> *captured;
  @synchronized(lines) {
    captured = [lines copy];
  }
  BOOL sawTaskError = NO;
  for (NSString *line in captured) {
    if ([line containsString:@"session task completed with error"])
      sawTaskError = YES;
    AssertTrue(![line containsString:secret], [NSString stringWithFormat:@"A log line holds the secure string: %@",
                                                   [line stringByReplacingOccurrencesOfString:secret withString:@"<secret>"]]);
    AssertTrue(![line containsString:@"api_key="], [NSString stringWithFormat:@"A log line holds the query: %@",
                                                        [line stringByReplacingOccurrencesOfString:secret withString:@"<secret>"]]);
  }
  AssertTrue(sawTaskError, @"The task error log line should be captured");
}

// TESTING_REQUIREMENTS 2 (Redirect Followups Are Reclassified) case 1 and 4b:
// a redirect from a protected API to a host Approov does not protect carries
// nothing Approov added, the secure string goes back to its placeholder, and the
// handler completes although the caller delegate does not implement redirects.
static void TestRedirectToUnprotectedHostStripsApproovState(void) {
  RedirectTestService();
  ApproovPartialRedirectProbeDelegate *caller = [ApproovPartialRedirectProbeDelegate new];
  NSURLSession *session = [NSURLSession sessionWithConfiguration:NSURLSessionConfiguration.ephemeralSessionConfiguration
                                                        delegate:caller
                                                   delegateQueue:nil];
  NSURLSessionDataTask *task = [session dataTaskWithRequest:
      AppRedirectRequest([NSString stringWithFormat:@"%@/start?api_key=query-key", TargetURL()], @"POST")];
  AssertNotNil([task.currentRequest valueForHTTPHeaderField:@"Approov-Token"], @"First attempt should carry a token");
  AssertEqualObjects(@"header-secret", [task.currentRequest valueForHTTPHeaderField:@"Api-Key"],
                     @"First attempt should carry the substituted header");

  NSURLRequest *followUp = OfferRedirect(session, task, 307, [NSString stringWithFormat:@"%@/final", UnprotectedURL()], nil);
  AssertNotNil(followUp, @"Redirect to an unprotected host should be followed");
  AssertNil([followUp valueForHTTPHeaderField:@"Approov-Token"], @"No token may reach an unprotected redirect target");
  AssertNil([followUp valueForHTTPHeaderField:@"Approov-TraceID"], @"No trace ID may reach an unprotected redirect target");
  AssertNil([followUp valueForHTTPHeaderField:@"Signature"], @"No signature may reach an unprotected redirect target");
  AssertNil([followUp valueForHTTPHeaderField:@"Signature-Input"], @"No signature input may reach an unprotected redirect target");
  AssertEqualObjects(@"header-key", [followUp valueForHTTPHeaderField:@"Api-Key"],
                     @"Substituted secret should be restored to its placeholder");
  AssertEqualObjects(@"mine", [followUp valueForHTTPHeaderField:@"X-App"], @"App headers should be kept");
  AssertEqualObjects(@"POST", followUp.HTTPMethod, @"307 should keep the method");
  [task cancel];
  [session invalidateAndCancel];
}

// Redirect Followups Are Reclassified cases 3 and 6: a 303 to the same URL
// after a POST is a GET with a fresh token, and the substituted query parameter
// and header are taken back to their placeholders and substituted again rather
// than carried. The secure strings are rotated between the two attempts, so a
// follow-up that carried the first attempt's values would show the old ones.
static void TestRedirect303ToSameURLIsReprocessedAsGet(void) {
  RedirectTestService();
  ApproovPartialRedirectProbeDelegate *caller = [ApproovPartialRedirectProbeDelegate new];
  NSURLSession *session = [NSURLSession sessionWithConfiguration:NSURLSessionConfiguration.ephemeralSessionConfiguration
                                                        delegate:caller
                                                   delegateQueue:nil];
  NSURLSessionDataTask *task = [session dataTaskWithRequest:
      AppRedirectRequest([NSString stringWithFormat:@"%@/start?api_key=query-key", TargetURL()], @"POST")];
  NSString *processedURL = task.currentRequest.URL.absoluteString;
  AssertTrue([processedURL containsString:@"api_key=query-secret"], @"First attempt should carry the substituted query");

  [Approov fetchSecureStringAndWait:@"query-key" :@"query-rotated"];
  [Approov fetchSecureStringAndWait:@"header-key" :@"header-rotated"];

  NSURLRequest *followUp = OfferRedirect(session, task, 303, processedURL, @"GET");
  AssertNotNil(followUp, @"303 to a protected URL should be followed");
  AssertEqualObjects(@"GET", followUp.HTTPMethod, @"303 follow-up should be a GET");
  AssertNil([followUp valueForHTTPHeaderField:@"Content-Digest"], @"GET follow-up should carry no Content-Digest");
  AssertNotNil([followUp valueForHTTPHeaderField:@"Approov-Token"], @"Protected follow-up should carry a token");
  AssertEqualObjects(@"header-rotated", [followUp valueForHTTPHeaderField:@"Api-Key"],
                     @"Header should be substituted afresh from the restored placeholder");
  AssertEqualObjects([processedURL stringByReplacingOccurrencesOfString:@"query-secret" withString:@"query-rotated"],
                     followUp.URL.absoluteString,
                     @"Query should be substituted afresh from the restored placeholder");
  [task cancel];
  [session invalidateAndCancel];
}

// A redirect from a host Approov does not protect to a protected API gets a
// token for the protected target.
static void TestRedirectFromUnprotectedToProtectedAddsToken(void) {
  RedirectTestService();
  ApproovPartialRedirectProbeDelegate *caller = [ApproovPartialRedirectProbeDelegate new];
  NSURLSession *session = [NSURLSession sessionWithConfiguration:NSURLSessionConfiguration.ephemeralSessionConfiguration
                                                        delegate:caller
                                                   delegateQueue:nil];
  NSURLSessionDataTask *task = [session dataTaskWithRequest:
      AppRedirectRequest([NSString stringWithFormat:@"%@/start", UnprotectedURL()], @"GET")];
  AssertNil([task.currentRequest valueForHTTPHeaderField:@"Approov-Token"], @"Unprotected first attempt has no token");

  NSURLRequest *followUp = OfferRedirect(session, task, 302, [NSString stringWithFormat:@"%@/final", TargetURL()], nil);
  AssertNotNil([followUp valueForHTTPHeaderField:@"Approov-Token"], @"Protected redirect target should get a token");
  AssertEqualObjects(@"header-secret", [followUp valueForHTTPHeaderField:@"Api-Key"],
                     @"Protected redirect target should get the substituted header");
  [task cancel];
  [session invalidateAndCancel];
}

// A caller delegate that implements the redirect callback is offered the
// reprocessed follow-up, not the one carrying the previous attempt's token.
static void TestRedirectOffersReprocessedRequestToCallerDelegate(void) {
  RedirectTestService();
  ApproovFullRedirectProbeDelegate *caller = [ApproovFullRedirectProbeDelegate new];
  NSURLSession *session = [NSURLSession sessionWithConfiguration:NSURLSessionConfiguration.ephemeralSessionConfiguration
                                                        delegate:caller
                                                   delegateQueue:nil];
  NSURLSessionDataTask *task = [session dataTaskWithRequest:
      AppRedirectRequest([NSString stringWithFormat:@"%@/start", TargetURL()], @"GET")];
  NSURLRequest *followUp = OfferRedirect(session, task, 302, [NSString stringWithFormat:@"%@/final", UnprotectedURL()], nil);
  AssertNotNil(caller.offeredRedirect, @"Caller delegate should be offered the redirect");
  AssertNil([caller.offeredRedirect valueForHTTPHeaderField:@"Approov-Token"],
            @"Caller delegate should be offered the follow-up without the previous token");
  AssertNil([followUp valueForHTTPHeaderField:@"Approov-Token"], @"Follow-up should carry no token");
  [task cancel];
  [session invalidateAndCancel];
}

// The caller delegate decides where a redirect goes, so Approov processes the
// request it chooses, not the one it is offered. Here the redirect targets a
// protected API but the delegate sends it to a host Approov does not protect:
// the token, trace ID, signature and substituted secret must not go with it.
static void TestRedirectRetargetedByCallerDelegateIsProcessedForItsChoice(void) {
  RedirectTestService();
  ApproovRetargetingRedirectProbeDelegate *caller = [ApproovRetargetingRedirectProbeDelegate new];
  caller.retargetURL = [NSString stringWithFormat:@"%@/elsewhere", UnprotectedURL()];
  NSURLSession *session = [NSURLSession sessionWithConfiguration:NSURLSessionConfiguration.ephemeralSessionConfiguration
                                                        delegate:caller
                                                   delegateQueue:nil];
  NSURLSessionDataTask *task = [session dataTaskWithRequest:
      AppRedirectRequest([NSString stringWithFormat:@"%@/start", TargetURL()], @"GET")];
  NSURLRequest *followUp = OfferRedirect(session, task, 302, [NSString stringWithFormat:@"%@/final", TargetURL()], nil);
  AssertNotNil(followUp, @"The redirect the caller delegate chose should be followed");
  AssertEqualObjects(caller.retargetURL, followUp.URL.absoluteString, @"The caller delegate's destination should be kept");
  AssertNil([followUp valueForHTTPHeaderField:@"Approov-Token"], @"No token may reach the host the delegate chose");
  AssertNil([followUp valueForHTTPHeaderField:@"Approov-TraceID"], @"No trace ID may reach the host the delegate chose");
  AssertNil([followUp valueForHTTPHeaderField:@"Signature"], @"No signature may reach the host the delegate chose");
  AssertEqualObjects(@"header-key", [followUp valueForHTTPHeaderField:@"Api-Key"],
                     @"Substituted secret should be restored to its placeholder");
  AssertEqualObjects(@"mine", [followUp valueForHTTPHeaderField:@"X-App"], @"App headers should be kept");
  [task cancel];
  [session invalidateAndCancel];

  // and the other way round: retargeted to a protected API, it is protected for that URL
  RedirectTestService();
  caller = [ApproovRetargetingRedirectProbeDelegate new];
  caller.retargetURL = [NSString stringWithFormat:@"%@/chosen", TargetURL()];
  session = [NSURLSession sessionWithConfiguration:NSURLSessionConfiguration.ephemeralSessionConfiguration
                                          delegate:caller
                                     delegateQueue:nil];
  task = [session dataTaskWithRequest:AppRedirectRequest([NSString stringWithFormat:@"%@/start", UnprotectedURL()], @"GET")];
  followUp = OfferRedirect(session, task, 302, [NSString stringWithFormat:@"%@/final", UnprotectedURL()], nil);
  AssertNotNil([followUp valueForHTTPHeaderField:@"Approov-Token"], @"The protected API the delegate chose should get a token");
  AssertEqualObjects(@"header-secret", [followUp valueForHTTPHeaderField:@"Api-Key"],
                     @"The protected API the delegate chose should get the substituted header");
  [task cancel];
  [session invalidateAndCancel];
}

// A caller delegate that refuses a redirect still refuses it.
static void TestRedirectRefusedByCallerDelegateIsNotFollowed(void) {
  RedirectTestService();
  ApproovRetargetingRedirectProbeDelegate *caller = [ApproovRetargetingRedirectProbeDelegate new];
  caller.refuse = YES;
  NSURLSession *session = [NSURLSession sessionWithConfiguration:NSURLSessionConfiguration.ephemeralSessionConfiguration
                                                        delegate:caller
                                                   delegateQueue:nil];
  NSURLSessionDataTask *task = [session dataTaskWithRequest:
      AppRedirectRequest([NSString stringWithFormat:@"%@/start", TargetURL()], @"GET")];
  NSURLRequest *followUp = OfferRedirect(session, task, 302, [NSString stringWithFormat:@"%@/final", UnprotectedURL()], nil);
  AssertNotNil(caller.offeredRedirect, @"Caller delegate should be offered the redirect");
  AssertNil(followUp, @"A redirect the caller delegate refused must not be followed");
  [task cancel];
  [session invalidateAndCancel];
}

// A value appended to a header Approov substituted does not keep the secret on the header: the
// part Approov installed goes back to the placeholder and the appended part is kept, so nothing
// issued for the protected host reaches the host the caller delegate chose.
static void TestRedirectWithAppendedValueDoesNotCarryTheSecret(void) {
  RedirectTestService();
  ApproovAppendingRedirectProbeDelegate *caller = [ApproovAppendingRedirectProbeDelegate new];
  caller.retargetURL = [NSString stringWithFormat:@"%@/appended", UnprotectedURL()];
  NSURLSession *session = [NSURLSession sessionWithConfiguration:NSURLSessionConfiguration.ephemeralSessionConfiguration
                                                        delegate:caller
                                                   delegateQueue:nil];
  NSURLSessionDataTask *task = [session dataTaskWithRequest:
      AppRedirectRequest([NSString stringWithFormat:@"%@/start", TargetURL()], @"GET")];
  AssertEqualObjects(@"header-secret", [task.currentRequest valueForHTTPHeaderField:@"Api-Key"],
                     @"First attempt should carry the substituted header");
  NSURLRequest *followUp = OfferRedirect(session, task, 302, [NSString stringWithFormat:@"%@/final", TargetURL()], nil);
  NSString *key = [followUp valueForHTTPHeaderField:@"Api-Key"];
  AssertTrue(key != nil && [key rangeOfString:@"header-secret"].location == NSNotFound,
             [NSString stringWithFormat:@"The secret must not reach the chosen host (got %@)", key]);
  AssertTrue([key rangeOfString:@"extra"].location != NSNotFound, @"The appended value should be kept");
  AssertNil([followUp valueForHTTPHeaderField:@"Approov-Token"], @"No token may reach an unprotected host");
  [task cancel];
  [session invalidateAndCancel];
}

// A new task built from a completed task's currentRequest still carries what Approov applied. It is
// taken back out before the new task is processed, so a copy sent to another host carries no
// token and only the secure string placeholder.
static void TestReusedCurrentRequestDoesNotCarryCredentialsToAnotherHost(void) {
  RedirectTestService();
  ApproovPartialRedirectProbeDelegate *first = [ApproovPartialRedirectProbeDelegate new];
  NSURLSession *session = [NSURLSession sessionWithConfiguration:NSURLSessionConfiguration.ephemeralSessionConfiguration
                                                        delegate:first
                                                   delegateQueue:nil];
  NSURLSessionDataTask *task = [session dataTaskWithRequest:
      AppRedirectRequest([NSString stringWithFormat:@"%@/reuse-source", TargetURL()], @"GET")];
  [task resume];
  if (dispatch_semaphore_wait(first.done, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(10 * NSEC_PER_SEC))) != 0)
    Fail(@"First task did not complete");
  AssertEqualObjects(@"header-secret", [task.currentRequest valueForHTTPHeaderField:@"Api-Key"],
                     @"The completed task's request should carry the substituted header");

  NSMutableURLRequest *reused = [task.currentRequest mutableCopy];
  reused.URL = [NSURL URLWithString:[NSString stringWithFormat:@"%@/reused", UnprotectedURL()]];
  [reused setValue:@"refreshed" forHTTPHeaderField:@"X-App"];
  ApproovPartialRedirectProbeDelegate *second = [ApproovPartialRedirectProbeDelegate new];
  NSURLSession *other = [NSURLSession sessionWithConfiguration:NSURLSessionConfiguration.ephemeralSessionConfiguration
                                                      delegate:second
                                                 delegateQueue:nil];
  [[other dataTaskWithRequest:reused] resume];
  if (dispatch_semaphore_wait(second.done, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(10 * NSEC_PER_SEC))) != 0)
    Fail(@"Reused task did not complete");
  NSDictionary *reply = [NSJSONSerialization JSONObjectWithData:second.data options:0 error:nil];
  AssertEqualObjects(@"header-key", HeaderValue(reply, @"Api-Key"),
                     @"The reused request should reach the other host with the placeholder only");
  AssertNil(HeaderValue(reply, @"Approov-Token"), @"No token may reach the other host");
  AssertNil(HeaderValue(reply, @"Approov-TraceID"), @"No trace ID may reach the other host");
  AssertEqualObjects(@"refreshed", HeaderValue(reply, @"X-App"),
                     @"A header the app changed after copying the request should be kept");
  [session invalidateAndCancel];
  [other invalidateAndCancel];
}

// The redirect record travels with the request as NSURLProtocol properties, which
// other URL protocols (network inspectors) can read and which are archived with
// the request. It must hold digests of what Approov applied, never the token or
// a substituted secret.
static void TestRedirectRecordHoldsNoSecrets(void) {
  RedirectTestService();
  ApproovPartialRedirectProbeDelegate *caller = [ApproovPartialRedirectProbeDelegate new];
  NSURLSession *session = [NSURLSession sessionWithConfiguration:NSURLSessionConfiguration.ephemeralSessionConfiguration
                                                        delegate:caller
                                                   delegateQueue:nil];
  NSURLSessionDataTask *task = [session dataTaskWithRequest:
      AppRedirectRequest([NSString stringWithFormat:@"%@/start?api_key=query-key", TargetURL()], @"GET")];
  NSURLRequest *sent = task.currentRequest;
  NSString *token = [sent valueForHTTPHeaderField:@"Approov-Token"];
  AssertNotNil(token, @"The request should carry a token");
  NSMutableString *record = [NSMutableString string];
  for (NSString *key in @[ @"io.approov.reactnative.approovAppliedHeaders",
                           @"io.approov.reactnative.approovAppliedURL",
                           @"io.approov.reactnative.preApproovHeaders",
                           @"io.approov.reactnative.preApproovURL" ]) {
    id value = [NSURLProtocol propertyForKey:key inRequest:sent];
    if (value != nil)
      [record appendString:[value description]];
  }
  AssertTrue(record.length > 0, @"The request should carry a redirect record");
  AssertTrue([record rangeOfString:token].location == NSNotFound, @"The record must not hold the token");
  AssertTrue([record rangeOfString:@"header-secret"].location == NSNotFound,
             @"The record must not hold the substituted header secret");
  AssertTrue([record rangeOfString:@"query-secret"].location == NSNotFound,
             @"The record must not hold the substituted query secret");
  [task cancel];
  [session invalidateAndCancel];
}

// A substituted secret may itself contain commas. With a value appended after it
// the redirect still takes the whole secret back out.
static void TestRedirectUndoesASecretContainingCommas(void) {
  RedirectTestServiceWithSecrets(@"{\"header-key\":\"sec,ret\"}");
  ApproovAppendingRedirectProbeDelegate *caller = [ApproovAppendingRedirectProbeDelegate new];
  caller.retargetURL = [NSString stringWithFormat:@"%@/appended", UnprotectedURL()];
  NSURLSession *session = [NSURLSession sessionWithConfiguration:NSURLSessionConfiguration.ephemeralSessionConfiguration
                                                        delegate:caller
                                                   delegateQueue:nil];
  NSURLSessionDataTask *task = [session dataTaskWithRequest:
      AppRedirectRequest([NSString stringWithFormat:@"%@/start", TargetURL()], @"GET")];
  AssertEqualObjects(@"sec,ret", [task.currentRequest valueForHTTPHeaderField:@"Api-Key"],
                     @"First attempt should carry the substituted header");
  NSURLRequest *followUp = OfferRedirect(session, task, 302, [NSString stringWithFormat:@"%@/final", TargetURL()], nil);
  NSString *key = [followUp valueForHTTPHeaderField:@"Api-Key"];
  AssertTrue(key != nil && [key rangeOfString:@"sec"].location == NSNotFound &&
                 [key rangeOfString:@"ret"].location == NSNotFound,
             [NSString stringWithFormat:@"No part of the secret may reach the chosen host (got %@)", key]);
  AssertTrue([key rangeOfString:@"header-key"].location != NSNotFound, @"The placeholder should be restored");
  AssertTrue([key rangeOfString:@"extra"].location != NSNotFound, @"The appended value should be kept");
  [task cancel];
  [session invalidateAndCancel];
}

// A pinning delegate session that is not intercepted (fetchWithApproov uses one)
// can carry an Approov token on a request without a redirect record. A redirect
// to another host must still drop the token and trace ID.
static void TestRedirectWithoutRecordDropsApproovTokenAndTrace(void) {
  ApproovService *service = RedirectTestService();
  PinningURLSessionDelegate *pinning = [[PinningURLSessionDelegate alloc] initWithDelegate:nil
                                                                           approovService:service];
  NSURLSession *session = [NSURLSession sessionWithConfiguration:NSURLSessionConfiguration.ephemeralSessionConfiguration
                                                        delegate:pinning
                                                   delegateQueue:nil];
  NSMutableURLRequest *request = AppRedirectRequest([NSString stringWithFormat:@"%@/start", TargetURL()], @"GET");
  [request setValue:@"unrecorded-token" forHTTPHeaderField:@"Approov-Token"];
  [request setValue:@"unrecorded-trace" forHTTPHeaderField:@"Approov-TraceID"];
  NSURLSessionDataTask *task = [session dataTaskWithRequest:request];
  AssertEqualObjects(@"unrecorded-token", [task.currentRequest valueForHTTPHeaderField:@"Approov-Token"],
                     @"The session must not be intercepted for this test to reach the unrecorded path");
  NSURLRequest *followUp = OfferRedirect(session, task, 302, [NSString stringWithFormat:@"%@/final", UnprotectedURL()], nil);
  AssertNotNil(followUp, @"Redirect should be followed");
  AssertNil([followUp valueForHTTPHeaderField:@"Approov-Token"], @"No token may reach another host");
  AssertNil([followUp valueForHTTPHeaderField:@"Approov-TraceID"], @"No trace ID may reach another host");
  AssertEqualObjects(@"mine", [followUp valueForHTTPHeaderField:@"X-App"], @"App headers should be kept");
  [task cancel];
  [session invalidateAndCancel];
}

// A redirect target's query is the server's: none of its values is looked up as a secure string key or
// replaced, while the app's own headers are substituted for the protected target.
static void TestRedirectTargetQueryIsNotLookedUp(void) {
  RedirectTestService();
  ApproovPartialRedirectProbeDelegate *caller = [ApproovPartialRedirectProbeDelegate new];
  NSURLSession *session = [NSURLSession sessionWithConfiguration:NSURLSessionConfiguration.ephemeralSessionConfiguration
                                                        delegate:caller
                                                   delegateQueue:nil];
  NSURLSessionDataTask *task = [session dataTaskWithRequest:
      AppRedirectRequest([NSString stringWithFormat:@"%@/start", TargetURL()], @"GET")];
  NSString *location =
      [NSString stringWithFormat:@"%@/final?api_key=query-key&x=1&api_key=query-key", TargetURL()];
  NSURLRequest *followUp = OfferRedirect(session, task, 302, location, nil);
  AssertNotNil(followUp, @"The redirect should be followed");
  AssertEqualObjects(@"api_key=query-key&x=1&api_key=query-key", followUp.URL.query,
                     @"The query the server sent must not be looked up or replaced");
  AssertEqualObjects(@"header-secret", [followUp valueForHTTPHeaderField:@"Api-Key"],
                     @"The app's own header should be substituted for the protected target");

  // a second hop to the same server URL is still not the app's URL
  NSURLRequest *secondHop = OfferRedirectFrom(session, task, followUp, 302, location, nil);
  AssertNotNil(secondHop, @"The second redirect should be followed");
  AssertEqualObjects(@"api_key=query-key&x=1&api_key=query-key", secondHop.URL.query,
                     @"The query the server sent must not be looked up or replaced on a later hop");
  [task cancel];
  [session invalidateAndCancel];
}

// Undoing what Approov applied also drops the record of the mutator that processed the request, so a
// copy of the request sent again is never decided by that mutator.
static void TestUndoDropsTheMutatorRecord(void) {
  NSString *key = @"io.approov.reactnative.approovMutator";
  NSURLRequest *original = [NSURLRequest requestWithURL:[NSURL URLWithString:TargetURL()]];
  NSMutableURLRequest *processed = [original mutableCopy];
  [processed setValue:@"token" forHTTPHeaderField:@"Approov-Token"];
  [PinningURLSessionDelegate recordPreApproovRequest:original
                                  onProcessedRequest:processed
                                             mutator:[[ApproovServiceMutatorBridge shared] mutatorSnapshot]];
  AssertNotNil([NSURLProtocol propertyForKey:key inRequest:processed], @"The record should name the mutator");
  NSURLRequest *undone = [PinningURLSessionDelegate requestByUndoingRecordedApproovChangesIn:processed];
  AssertNil([NSURLProtocol propertyForKey:key inRequest:undone], @"Undoing should drop the mutator record");
  AssertNil([undone valueForHTTPHeaderField:@"Approov-Token"], @"Undoing should take the token back out");
}

// A redirect is decided by the service mutator its request started with, even if the app installs another
// mutator before the redirect arrives.
static void TestRedirectIsDecidedByTheRequestsMutator(void) {
  RedirectTestService();
  ApproovPartialRedirectProbeDelegate *caller = [ApproovPartialRedirectProbeDelegate new];
  NSURLSession *session = [NSURLSession sessionWithConfiguration:NSURLSessionConfiguration.ephemeralSessionConfiguration
                                                        delegate:caller
                                                   delegateQueue:nil];
  NSURLSessionDataTask *task = [session dataTaskWithRequest:
      AppRedirectRequest([NSString stringWithFormat:@"%@/start", TargetURL()], @"GET")];
  AssertEqualObjects(@"header-secret", [task.currentRequest valueForHTTPHeaderField:@"Api-Key"],
                     @"First attempt should carry the substituted header");

  // the app installs a mutator that aborts every header substitution
  ApproovMutatorBridgeSetHeaderSubstitutionHandler(^BOOL(id result, NSString *header, NSError **error) {
    (void)result;
    (void)header;
    if (error != NULL) {
      *error = [NSError errorWithDomain:@"io.approov.reactnative.tests"
                                   code:1
                               userInfo:@{NSLocalizedDescriptionKey : @"later mutator", @"type" : @"general"}];
    }
    return NO;
  });

  NSURLRequest *followUp = OfferRedirect(session, task, 307, [NSString stringWithFormat:@"%@/final", TargetURL()], nil);
  AssertNotNil(followUp, @"The redirect should be followed");
  AssertEqualObjects(TargetHost(), followUp.URL.host,
                     [NSString stringWithFormat:@"The mutator installed meanwhile must not decide the redirect (got %@)",
                                                followUp.URL]);
  AssertEqualObjects(@"header-secret", [followUp valueForHTTPHeaderField:@"Api-Key"],
                     @"The request's own mutator should substitute the follow-up");
  [task cancel];
  [session invalidateAndCancel];
  ApproovMutatorBridgeReset();
}

// A redirect follow-up Approov will not let through (a cleartext URL is BAD_URL,
// which the default policy blocks) fails with the same error as a first request
// would, not as a cancellation the app cannot tell from a user abort.
static void TestRedirectThatFailsProcessingFailsWithTheApproovError(void) {
  RedirectTestService();
  ApproovPartialRedirectProbeDelegate *caller = [ApproovPartialRedirectProbeDelegate new];
  NSURLSession *session = [NSURLSession sessionWithConfiguration:NSURLSessionConfiguration.ephemeralSessionConfiguration
                                                        delegate:caller
                                                   delegateQueue:nil];
  NSURLSessionDataTask *task = [session dataTaskWithRequest:
      AppRedirectRequest([NSString stringWithFormat:@"%@/start", TargetURL()], @"GET")];
  NSURLRequest *followUp = OfferRedirect(session, task, 302, @"http://example.com/final", nil);
  AssertNotNil(followUp, @"A failed redirect should complete with the mock error request, not nil");
  AssertEqualObjects(@"mockhttps", followUp.URL.scheme, @"The follow-up should be answered by the mock protocol");
  AssertTrue([followUp.URL.absoluteString rangeOfString:@"/error?code=499"].location != NSNotFound,
             [NSString stringWithFormat:@"A blocked follow-up should fail with code 499 (got %@)", followUp.URL]);
  AssertNil([followUp valueForHTTPHeaderField:@"Approov-Token"], @"The error request carries no token");
  [task cancel];
  [session invalidateAndCancel];
}

// Sends a GET to the protected echo through a session whose delegate the interceptor wraps, so the
// request goes through the swizzled task path, and returns the echoed JSON (nil if the task failed).
static NSDictionary *InterceptedSessionReply(NSString *url) {
  ApproovPartialRedirectProbeDelegate *caller = [ApproovPartialRedirectProbeDelegate new];
  NSURLSession *session = [NSURLSession sessionWithConfiguration:NSURLSessionConfiguration.ephemeralSessionConfiguration
                                                        delegate:caller
                                                   delegateQueue:nil];
  [[session dataTaskWithRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:url]]] resume];
  BOOL completed = dispatch_semaphore_wait(caller.done, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(10 * NSEC_PER_SEC))) == 0;
  [session invalidateAndCancel];
  if (!completed || caller.error != nil)
    return nil;
  return [NSJSONSerialization JSONObjectWithData:caller.data options:0 error:nil];
}

// A trace header name that is nil or empty means no trace header: a request through an intercepted session
// is sent with its token and no trace header, and the app does not crash. A token header name that is nil
// or empty is refused, and the current one is kept, so a request never goes out without its token.
static void TestEmptyOrNilHeaderNamesKeepRequestsWorking(void) {
  for (NSString *name in @[ @"<nil>", @"" ]) {
    ApproovService *service = RedirectTestService();
    [service setTraceIDHeader:([name isEqualToString:@"<nil>"] ? nil : name)];
    NSDictionary *reply = InterceptedSessionReply(TargetURL());
    NSString *context = [NSString stringWithFormat:@"trace header name %@", name];
    AssertNotNil(reply, [context stringByAppendingString:@": the request should complete"]);
    AssertNotNil(HeaderValue(reply, @"Approov-Token"), [context stringByAppendingString:@": the token should be sent"]);
    AssertNil(HeaderValue(reply, @"Approov-TraceID"), [context stringByAppendingString:@": no trace header should be sent"]);
  }
  for (NSString *name in @[ @"<nil>", @"" ]) {
    ApproovService *service = RedirectTestService();
    [service setTokenHeader:([name isEqualToString:@"<nil>"] ? nil : name) prefix:nil];
    NSDictionary *reply = InterceptedSessionReply(TargetURL());
    NSString *context = [NSString stringWithFormat:@"token header name %@", name];
    AssertNotNil(reply, [context stringByAppendingString:@": the request should complete"]);
    AssertNotNil(HeaderValue(reply, @"Approov-Token"),
                 [context stringByAppendingString:@": the name should be refused and Approov-Token kept"]);
  }
}

// A redirect follow-up that a custom mutator aborts fails with the mutator's error for the app, but the
// redirect log line never carries the mutator's error text, which can quote a header value.
static void TestRedirectAbortLogsNoMutatorErrorText(void) {
  NSString *marker = @"mutator-error-text-for-log-check";
  RedirectTestService();
  ApproovMutatorBridgeSetFetchTokenHandler(^BOOL(id result, NSString *url, NSError **errorPointer) {
    (void)result;
    (void)url;
    if (errorPointer != NULL)
      *errorPointer = [NSError errorWithDomain:@"io.approov.reactnative.tests"
                                          code:1
                                      userInfo:@{NSLocalizedDescriptionKey : marker}];
    return NO;
  });
  NSMutableArray<NSString *> *lines = [NSMutableArray array];
  int previousLevel = getApproovLogLevel();
  setApproovLogLevel(APPROOV_EXTREME);
  ApproovLogSinkForTesting = ^(int level, NSString *line) {
    (void)level;
    @synchronized(lines) {
      [lines addObject:line];
    }
  };

  ApproovPartialRedirectProbeDelegate *caller = [ApproovPartialRedirectProbeDelegate new];
  NSURLSession *session = [NSURLSession sessionWithConfiguration:NSURLSessionConfiguration.ephemeralSessionConfiguration
                                                        delegate:caller
                                                   delegateQueue:nil];
  NSURLSessionDataTask *task = [session dataTaskWithRequest:
      AppRedirectRequest([NSString stringWithFormat:@"%@/start", TargetURL()], @"GET")];
  NSURLRequest *followUp = OfferRedirect(session, task, 302, [NSString stringWithFormat:@"%@/final", TargetURL()], nil);
  [task cancel];
  [session invalidateAndCancel];
  ApproovLogSinkForTesting = nil;
  setApproovLogLevel(previousLevel);
  ApproovMutatorBridgeReset();

  AssertNotNil(followUp, @"An aborted redirect should complete with the mock error request");
  NSArray<NSString *> *captured;
  @synchronized(lines) {
    captured = [lines copy];
  }
  BOOL loggedRedirect = NO;
  for (NSString *line in captured) {
    if ([line containsString:@"not followed"])
      loggedRedirect = YES;
    AssertTrue(![line containsString:marker],
               [NSString stringWithFormat:@"A log line must not carry the mutator's error text: %@", line]);
  }
  AssertTrue(loggedRedirect, @"The redirect that is not followed should be logged");
}

// Returns a subclass of the probe delegate registered under the given runtime name, so a test can
// present a delegate whose class name is exactly what a Swift module reports.
static Class ProbeDelegateClassNamed(const char *name) {
  Class existing = objc_getClass(name);
  if (existing != Nil)
    return existing;
  Class cls = objc_allocateClassPair([ApproovPartialRedirectProbeDelegate class], name, 0);
  objc_registerClassPair(cls);
  return cls;
}

// expo-fetch (expo/fetch, the default global fetch from Expo SDK 56) opens its own URLSession with an
// ExpoModulesCore.URLSessionSessionDelegateProxy delegate. It is intercepted by default, so its
// requests carry a token and are pinned without the app calling addAllowedDelegate; other classes in
// the same module are not.
static void TestExpoFetchSessionDelegateIsInterceptedByDefault(void) {
  RedirectTestService();
  Class expoProxy = ProbeDelegateClassNamed("ExpoModulesCore.URLSessionSessionDelegateProxy");
  ApproovPartialRedirectProbeDelegate *caller = [expoProxy new];
  NSURLSession *session = [NSURLSession sessionWithConfiguration:NSURLSessionConfiguration.ephemeralSessionConfiguration
                                                        delegate:caller
                                                   delegateQueue:nil];
  AssertTrue([session.delegate isKindOfClass:[PinningURLSessionDelegate class]],
             @"The expo-fetch session delegate should be wrapped by the pinning delegate by default");
  [[session dataTaskWithRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:TargetURL()]]] resume];
  BOOL completed = dispatch_semaphore_wait(caller.done, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(10 * NSEC_PER_SEC))) == 0;
  [session invalidateAndCancel];
  AssertTrue(completed, @"expo-fetch task should complete");
  NSDictionary *reply = [NSJSONSerialization JSONObjectWithData:caller.data options:0 error:nil];
  AssertNotNil(HeaderValue(reply, @"Approov-Token"), @"An expo-fetch request should carry a token");

  Class other = ProbeDelegateClassNamed("ExpoModulesCore.SomeOtherDelegate");
  NSURLSession *otherSession = [NSURLSession sessionWithConfiguration:NSURLSessionConfiguration.ephemeralSessionConfiguration
                                                             delegate:[other new]
                                                        delegateQueue:nil];
  AssertTrue(![otherSession.delegate isKindOfClass:[PinningURLSessionDelegate class]],
              @"Only the expo-fetch delegate is allowed by default, not the whole module");
  [otherSession invalidateAndCancel];
}

static void TestLogMessageDoesNotCrashAtAnyLevel(void) {
  ApproovService *service = FreshService();
  LoadProtectedDomainScenario(nil);
  InitializeService(service, nil);

  // All defined levels: EXTREME(0), DEBUG(1), INFO(2), WARN(3), ERROR(4)
  [service logMessage:@"test extreme" level:0];
  [service logMessage:@"test debug" level:1];
  [service logMessage:@"test info" level:2];
  [service logMessage:@"test warn" level:3];
  [service logMessage:@"test error" level:4];

  // Edge cases: nil message, unknown level
  [service logMessage:nil level:2];
  [service logMessage:@"test unknown-level" level:99];

  // If we get here without crashing, the test passes
  AssertTrue(YES, @"logMessage should handle all levels without crashing");
}


// ---------------------------------------------------------------------------
// Initialization edge cases. The mini-SDK keeps its initialized state for the
// whole run, as the SDK does across a React Native bridge reload, so a fresh
// service layer meets an SDK that is already initialized with kValidInitialConfig.
// ---------------------------------------------------------------------------

static void EnsureSDKInitialized(void) {
  // YES on the first initialization, NO when the SDK is already initialized with this config
  NSDictionary *result = [MiniSDKAttesterProxyController initializeApproovResult:kValidInitialConfig
                                                                    updateConfig:@"auto"
                                                                         comment:nil];
  AssertNotNil(result[@"result"], @"The mini-SDK should accept the test config");
}

// A native SDK initialization failure (here a malformed config) rejects the
// promise and leaves the layer uninitialized, so requests do not silently
// proceed without attestation.
static void TestInitializeFailureRejectsAndKeepsLayerUninitialized(void) {
  ApproovService *service = FreshService();

  NSDictionary *rejected = AwaitRejected(^(RCTPromiseResolveBlock resolve, RCTPromiseRejectBlock reject) {
    [service initialize:@"bad-config" comment:nil resolver:resolve rejecter:reject];
  });

  AssertEqualObjects(@"initialize", rejected[@"code"],
                     @"Failed initialization should reject with initialize");
  AssertEqualObjects(@"initialization failed: Approov initial configuration is malformed",
                     rejected[@"message"],
                     @"Failed initialization should surface the SDK error");
  AssertTrue(!isInitialized, @"Failed initialization should leave the layer uninitialized");
}

// After a bridge reload the SDK is already initialized with the same config and
// returns NO with no error. That resolves and marks the new layer initialized.
static void TestInitializeTreatsFalseNilErrorAsAlreadyInitialized(void) {
  ApproovService *service = FreshService();
  LoadProtectedDomainScenario(nil);
  EnsureSDKInitialized();

  AwaitResolved(^(RCTPromiseResolveBlock resolve, RCTPromiseRejectBlock reject) {
    [service initialize:kValidInitialConfig comment:nil resolver:resolve rejecter:reject];
  });

  AssertTrue(isInitialized, @"An already initialized SDK should still mark the layer initialized");
  NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:TargetURL()]];
  ApproovInterceptorResult *result = [service interceptRequest:request];
  AssertNotNil([result.request valueForHTTPHeaderField:@"Approov-Token"],
               @"The layer should protect requests with the already initialized SDK");
}

// The SDK rejects a well-formed but different config once initialized. A layer
// that was not yet initialized surfaces that and stays uninitialized.
static void TestInitializeRejectsNativeDifferentConfigurationError(void) {
  EnsureSDKInitialized();
  ApproovService *service = FreshService();

  NSDictionary *rejected = AwaitRejected(^(RCTPromiseResolveBlock resolve, RCTPromiseRejectBlock reject) {
    [service initialize:@"#other-account#AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
                comment:nil
               resolver:resolve
               rejecter:reject];
  });

  AssertEqualObjects(@"initialize", rejected[@"code"],
                     @"Different-configuration native SDK error should reject with initialize");
  AssertEqualObjects(@"initialization failed: Approov SDK already initialized with a different configuration",
                     rejected[@"message"],
                     @"Different-configuration native SDK error should preserve the platform message");
  AssertTrue(!isInitialized,
             @"Different-configuration native SDK error should leave the layer uninitialized");
}

// Per TESTING_REQUIREMENTS.md §20: an SDK failure after an empty-config bootstrap
// rejects and leaves the layer in bypass mode (initialized, Approov disabled).
static void TestInitializeWithEmptyConfigThenSdkFailurePreservesBootstrapState(void) {
  ApproovService *service = FreshService();
  AwaitResolved(^(RCTPromiseResolveBlock resolve, RCTPromiseRejectBlock reject) {
    [service initialize:@"" comment:nil resolver:resolve rejecter:reject];
  });
  AssertTrue(isInitialized, @"Empty-config bootstrap should mark the layer initialized");

  NSDictionary *rejected = AwaitRejected(^(RCTPromiseResolveBlock resolve, RCTPromiseRejectBlock reject) {
    [service initialize:@"bad-config" comment:nil resolver:resolve rejecter:reject];
  });

  AssertEqualObjects(@"initialize", rejected[@"code"],
                     @"SDK failure after empty bootstrap should reject with initialize");
  AssertTrue(isInitialized,
             @"SDK failure after empty bootstrap should preserve the bypass initialized state");
  NSDictionary *enabled = AwaitResolved(^(RCTPromiseResolveBlock resolve, RCTPromiseRejectBlock reject) {
    [service isApproovEnabled:resolve rejecter:reject];
  });
  AssertEqualObjects(@(NO), enabled[@"value"], @"Approov should stay disabled after the failure");
}

// Re-initializing with the same config is forwarded to the SDK and, after the SDK
// accepts it, resets the layer's runtime configuration.
static void TestInitializeWithSameConfigResetsRuntimeConfiguration(void) {
  ApproovService *service = FreshService();
  LoadProtectedDomainScenario(nil);
  InitializeService(service, nil);

  [service addSubstitutionHeader:@"Authorization" requiredPrefix:@"Bearer "];
  [service addExclusionURLRegex:@"https://example.com/excluded/.*"];
  [service setTokenHeader:@"X-Custom-Token" prefix:@"Bearer "];

  InitializeService(service, nil);

  AssertTrue([substitutionHeaders objectForKey:@"Authorization"] == nil,
             @"Substitution header should be cleared across same-config re-init");
  AssertTrue(![exclusionURLRegexs containsObject:@"https://example.com/excluded/.*"],
             @"Exclusion URL regex should be cleared across same-config re-init");
  AssertEqualObjects(@"Approov-Token", approovTokenHeader,
                     @"Token header should reset across same-config re-init");
  AssertEqualObjects(@"", approovTokenPrefix,
                     @"Token prefix should reset across same-config re-init");
}

// Any successful re-initialization resets the service mutator; a rejected one
// keeps it, with the rest of the operating state.
static void TestInitializeResetsServiceMutatorOnReinitialization(void) {
  ApproovService *service = FreshService();
  ApproovMutatorBridgeReset();
  LoadProtectedDomainScenario(nil);
  InitializeService(service, nil);

  AwaitResolved(^(RCTPromiseResolveBlock resolve, RCTPromiseRejectBlock reject) {
    [service setServiceMutatorType:8.0  // BIT_NO_NETWORK (1 << 3)
                              sign:NO
                     signatureMode:@"install"
                          resolver:resolve
                          rejecter:reject];
  });
  AssertTrue(ApproovMutatorBridgeSetPolicyMutatorCount() == 1,
             @"setServiceMutatorType should install a PolicyMutator via the bridge");
  AssertTrue(ApproovMutatorBridgeLastPolicyMutatorMask() == 8,
             @"the bridge should receive the mask supplied by the caller");
  AssertTrue(!ApproovMutatorBridgeLastPolicyMutatorSign(),
             @"the bridge should receive the sign flag supplied by the caller");

  NSUInteger resetsAfterFirstInit = ApproovMutatorBridgeResetToDefaultCount();
  InitializeService(service, nil);
  AssertTrue(ApproovMutatorBridgeResetToDefaultCount() == resetsAfterFirstInit + 1,
             @"Same-config re-initialization must reset the service mutator");

  AwaitRejected(^(RCTPromiseResolveBlock resolve, RCTPromiseRejectBlock reject) {
    [service initialize:@"#other-account#AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
                comment:nil
               resolver:resolve
               rejecter:reject];
  });
  AssertTrue(ApproovMutatorBridgeResetToDefaultCount() == resetsAfterFirstInit + 1,
             @"A rejected different-config initialization must not reset the service mutator");
  AssertTrue(isInitialized, @"A rejected initialization should keep the layer initialized");
  ApproovMutatorBridgeReset();
}

static void TestSetTokenHeaderTreatsNilPrefixAsEmptyString(void) {
  ApproovService *service = FreshService();

  [service setTokenHeader:@"X-Approov-Token" prefix:nil];

  AssertEqualObjects(@"X-Approov-Token", approovTokenHeader, @"Token header should update");
  AssertEqualObjects(@"", approovTokenPrefix,
                     @"Nil token prefix should be stored as an empty string");
}

// Regression for the setServiceMutatorType mask validation (Copilot review, PR #32).
// The proceed bitmask is bridged from JavaScript as a double; a non-finite, fractional,
// or out-of-32-bit-range value must be rejected before it is narrowed, so it can never be
// silently coerced into an unintended (security-relevant) proceed policy. A well-formed
// mask (including the DEFAULT sentinel -1) must still be accepted. This mirrors the Android
// ApproovServicePublicApiTest coverage so both platforms enforce identical behaviour.
static void TestSetServiceMutatorTypeValidatesMask(void) {
  const double invalidMasks[] = {
      1.5,           // fractional
      NAN,           // not a number
      INFINITY,      // +infinity
      -INFINITY,     // -infinity
      2147483648.0,  // 2^31, above the signed 32-bit range
      -2147483649.0, // -(2^31) - 1, below the signed 32-bit range
      // Undefined bits: only bits 0-10 name a token-fetch status, so a mask carrying any
      // other bit grants PROCEED to nothing and would install a silent block-everything
      // policy. Mirrors setServiceMutatorTypeRejectsMasksWithUndefinedBits on Android.
      2048.0,        // 1 << 11, first bit above BIT_DISABLED
      1073741824.0,  // 1 << 30, far above the defined range
      2056.0,        // BIT_NO_NETWORK (1 << 3) plus an undefined bit (1 << 11)
      2147483647.0,  // INT32_MAX — in range, but mostly undefined bits
      -2.0           // negative, but not the DEFAULT sentinel
  };
  for (size_t i = 0; i < sizeof(invalidMasks) / sizeof(invalidMasks[0]); i++) {
    ApproovService *service = FreshService();
    ApproovMutatorBridgeReset();
    double mask = invalidMasks[i];
    NSDictionary *result = AwaitPromise(^(RCTPromiseResolveBlock resolve, RCTPromiseRejectBlock reject) {
      [service setServiceMutatorType:mask
                                sign:YES
                       signatureMode:@"install"
                            resolver:resolve
                            rejecter:reject];
    });
    AssertEqualObjects(@"setServiceMutatorType", result[@"code"],
               [NSString stringWithFormat:@"invalid mask %g should reject with setServiceMutatorType",
                                          invalidMasks[i]]);
  }

  const double validMasks[] = {
      -1.0,   // MutatorPreset.DEFAULT — restore the built-in signing default
      0.0,    // block every maskable failure status
      20.0,   // BIT_NO_NETWORK (1 << 3) | BIT_POOR_NETWORK (1 << 4)
      2047.0  // every defined bit (0-10) — the permissive extreme
  };
  for (size_t i = 0; i < sizeof(validMasks) / sizeof(validMasks[0]); i++) {
    ApproovService *service = FreshService();
    ApproovMutatorBridgeReset();
    double mask = validMasks[i];
    NSDictionary *result = AwaitPromise(^(RCTPromiseResolveBlock resolve, RCTPromiseRejectBlock reject) {
      [service setServiceMutatorType:mask
                                sign:YES
                       signatureMode:@"install"
                            resolver:resolve
                            rejecter:reject];
    });
    AssertEqualObjects([NSNull null], result[@"code"],
               [NSString stringWithFormat:@"valid mask %g should resolve", validMasks[i]]);
  }
  ApproovMutatorBridgeReset();
}

// The signature mode reaches the bridge: account and both as given, anything else as install.
static void TestSetServiceMutatorTypeMapsSignatureMode(void) {
  NSArray<NSArray<NSString *> *> *cases = @[
    @[ @"install", @"install" ], @[ @"account", @"account" ], @[ @"both", @"both" ],
    @[ @"other", @"install" ]
  ];
  for (NSArray<NSString *> *modeCase in cases) {
    ApproovService *service = FreshService();
    ApproovMutatorBridgeReset();
    AwaitResolved(^(RCTPromiseResolveBlock resolve, RCTPromiseRejectBlock reject) {
      [service setServiceMutatorType:8.0  // BIT_NO_NETWORK (1 << 3)
                                sign:YES
                       signatureMode:modeCase[0]
                            resolver:resolve
                            rejecter:reject];
    });
    AssertEqualObjects(modeCase[1], ApproovMutatorBridgeLastPolicyMutatorSignatureMode(),
                       [NSString stringWithFormat:@"signature mode %@ should reach the bridge as %@",
                                                  modeCase[0], modeCase[1]]);
  }
  ApproovMutatorBridgeReset();
}

// getServerAdjustedCurrentTimeMS rejects before initialization and in bypass mode, and
// resolves a time in milliseconds when Approov is enabled.
static void TestGetServerAdjustedCurrentTimeMS(void) {
  ApproovService *service = FreshService();
  NSDictionary *notInitialized = AwaitRejected(^(RCTPromiseResolveBlock resolve, RCTPromiseRejectBlock reject) {
    [service getServerAdjustedCurrentTimeMS:resolve rejecter:reject];
  });
  AssertEqualObjects(@"getServerAdjustedCurrentTimeMS", notInitialized[@"code"],
                     @"getServerAdjustedCurrentTimeMS should reject before initialization");

  AwaitResolved(^(RCTPromiseResolveBlock resolve, RCTPromiseRejectBlock reject) {
    [service initialize:@"" comment:nil resolver:resolve rejecter:reject];
  });
  NSDictionary *bypass = AwaitRejected(^(RCTPromiseResolveBlock resolve, RCTPromiseRejectBlock reject) {
    [service getServerAdjustedCurrentTimeMS:resolve rejecter:reject];
  });
  AssertEqualObjects(@"getServerAdjustedCurrentTimeMS", bypass[@"code"],
                     @"getServerAdjustedCurrentTimeMS should reject in bypass mode");

  service = FreshService();
  InitializeService(service, nil);
  NSDictionary *enabled = AwaitResolved(^(RCTPromiseResolveBlock resolve, RCTPromiseRejectBlock reject) {
    [service getServerAdjustedCurrentTimeMS:resolve rejecter:reject];
  });
  id value = enabled[@"value"];
  AssertTrue([value isKindOfClass:[NSNumber class]] && ([value longLongValue] > 1000000000000LL),
             @"getServerAdjustedCurrentTimeMS should resolve a time in milliseconds");
}

// fetchWithApproov rejects non-HTTP URLs (e.g. file://) with a clear error code
// rather than crashing or proceeding with a nil host.
static void TestFetchWithApproovRejectsNonHTTPURLs(void) {
  ApproovService *service = FreshService();

  NSDictionary *rejected = AwaitRejected(^(RCTPromiseResolveBlock resolve, RCTPromiseRejectBlock reject) {
    [service fetchWithApproov:@"file:///tmp/no-host" options:@{} resolver:resolve rejecter:reject];
  });

  AssertEqualObjects(@"bad_url", rejected[@"code"],
                     @"fetchWithApproov should reject invalid URLs with bad_url");
  AssertTrue([rejected[@"message"] containsString:@"invalid URL supplied to fetchWithApproov"],
             @"fetchWithApproov should provide a descriptive invalid URL error");
}

// ---------------------------------------------------------------------------
// ApproovMockURLProtocol and the swizzled React Native task creation paths
// (CHANGELOG 3.5.12 "iOS Mock Completion Handlers" and "iOS Mock Response
// Recursion Fix").
// ---------------------------------------------------------------------------

// The name matches the default RCT* allow list, so sessions with it are intercepted.
@interface RCTTestNetworkDelegate : NSObject <NSURLSessionDataDelegate>
@property(nonatomic, strong) NSMutableData *receivedData;
@property(nonatomic, strong, nullable) NSError *error;
@property(nonatomic, strong) dispatch_semaphore_t semaphore;
@end

@implementation RCTTestNetworkDelegate
- (instancetype)init {
  self = [super init];
  if (self != nil) {
    _receivedData = [[NSMutableData alloc] init];
    _semaphore = dispatch_semaphore_create(0);
  }
  return self;
}
- (void)URLSession:(NSURLSession *)session
          dataTask:(NSURLSessionDataTask *)dataTask
didReceiveResponse:(NSURLResponse *)response
 completionHandler:(void (^)(NSURLSessionResponseDisposition))completionHandler {
  (void)session;
  (void)dataTask;
  (void)response;
  completionHandler(NSURLSessionResponseAllow);
}
- (void)URLSession:(NSURLSession *)session
          dataTask:(NSURLSessionDataTask *)dataTask
    didReceiveData:(NSData *)data {
  (void)session;
  (void)dataTask;
  [self.receivedData appendData:data];
}
- (void)URLSession:(NSURLSession *)session
              task:(NSURLSessionTask *)task
didCompleteWithError:(NSError *)error {
  (void)session;
  (void)task;
  self.error = error;
  dispatch_semaphore_signal(self.semaphore);
}
@end

static NSURLSession *MockSession(void) {
  NSURLSessionConfiguration *configuration = [NSURLSessionConfiguration ephemeralSessionConfiguration];
  configuration.protocolClasses = @[ [ApproovMockURLProtocol class] ];
  return [NSURLSession sessionWithConfiguration:configuration];
}

// Status-code mock tasks invoke the completion handler; before the fix it was
// dropped and callers hung.
static void TestMockStatusCompletionHandlersFire(void) {
  NSURLSession *session = MockSession();
  dispatch_semaphore_t semaphore = dispatch_semaphore_create(0);
  __block NSInteger statusCode = 0;
  __block NSError *capturedError = nil;

  NSURLSessionDataTask *task = [ApproovMockURLProtocol
      createMockTaskForSession:session
                withStatusCode:503
                   withMessage:@"retry please"
             completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
               (void)data;
               statusCode = ((NSHTTPURLResponse *)response).statusCode;
               capturedError = error;
               dispatch_semaphore_signal(semaphore);
             }];
  [task resume];

  long waitResult = dispatch_semaphore_wait(semaphore, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC));
  AssertEqualIntegers(0, waitResult, @"Mock status task should finish in time");
  AssertEqualIntegers(503, statusCode, @"Mock status task should surface the status code");
  AssertTrue(capturedError == nil, @"Mock status tasks should complete without an NSError");
  [session finishTasksAndInvalidate];
}

// Error mock tasks invoke the completion handler with the encoded NSError.
static void TestMockErrorCompletionHandlersFire(void) {
  NSURLSession *session = MockSession();
  dispatch_semaphore_t semaphore = dispatch_semaphore_create(0);
  __block NSError *capturedError = nil;

  NSURLSessionDataTask *task = [ApproovMockURLProtocol
      createMockTaskForSession:session
                 withErrorCode:499
                   withMessage:@"mock failure"
             completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
               (void)data;
               (void)response;
               capturedError = error;
               dispatch_semaphore_signal(semaphore);
             }];
  [task resume];

  long waitResult = dispatch_semaphore_wait(semaphore, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC));
  AssertEqualIntegers(0, waitResult, @"Mock error task should finish in time");
  AssertTrue(capturedError != nil, @"Mock error tasks should surface an NSError");
  AssertTrue([capturedError.localizedDescription containsString:@"mock failure"],
             @"Mock error tasks should preserve the encoded message");
  [session finishTasksAndInvalidate];
}

// Upload mock tasks are real upload tasks and invoke the completion handler.
static void TestMockUploadCompletionHandlersFire(void) {
  NSURLSession *session = MockSession();
  dispatch_semaphore_t semaphore = dispatch_semaphore_create(0);
  __block NSInteger statusCode = 0;

  NSURLSessionUploadTask *task = [ApproovMockURLProtocol
      createMockUploadTaskForSession:session
                      withStatusCode:503
                         withMessage:@"retry upload"
                   completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
                     (void)data;
                     (void)error;
                     statusCode = ((NSHTTPURLResponse *)response).statusCode;
                     dispatch_semaphore_signal(semaphore);
                   }];
  [task resume];

  long waitResult = dispatch_semaphore_wait(semaphore, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC));
  AssertEqualIntegers(0, waitResult, @"Mock upload task should finish in time");
  AssertTrue([task isKindOfClass:[NSURLSessionUploadTask class]], @"Mock upload task should be an upload task");
  AssertEqualIntegers(503, statusCode, @"Mock upload tasks should preserve the status code");
  [session finishTasksAndInvalidate];
}

// A POOR_NETWORK token fetch on a swizzled React Native task becomes a synthetic
// 503 without recursing through the interceptor: the mutator is consulted once.
// The scenario answers POOR_NETWORK for this one path, so a token fetch still in
// flight from an earlier test cannot take the result.
static void RunSyntheticPoorNetworkResponse(BOOL useURLSelector) {
  ApproovService *service = FreshService();
  LoadProtectedDomainScenario(@"\"fetchApproovToken\":[{\"urlRegex\":\"/poor-network$\",\"status\":\"POOR_NETWORK\"}]");
  InitializeService(service, nil);

  // the mutator aborts the request as a network error, which is a retry
  __block NSInteger fetchTokenHandlerCalls = 0;
  ApproovMutatorBridgeSetFetchTokenHandler(^BOOL(id result, NSString *url, NSError **errorPointer) {
    (void)result;
    (void)url;
    fetchTokenHandlerCalls += 1;
    if (errorPointer != NULL) {
      *errorPointer = [NSError errorWithDomain:@"io.approov.reactnative.tests"
                                          code:1
                                      userInfo:@{NSLocalizedDescriptionKey : @"poor network", @"type" : @"network"}];
    }
    return NO;
  });

  RCTTestNetworkDelegate *delegate = [[RCTTestNetworkDelegate alloc] init];
  NSURLSession *session = [NSURLSession sessionWithConfiguration:[NSURLSessionConfiguration ephemeralSessionConfiguration]
                                                        delegate:delegate
                                                   delegateQueue:nil];
  NSURL *url = [NSURL URLWithString:[TargetURL() stringByAppendingString:@"/poor-network"]];
  NSURLSessionDataTask *task = useURLSelector
      ? [session dataTaskWithURL:url]
      : [session dataTaskWithRequest:[NSURLRequest requestWithURL:url]];
  [task resume];

  NSString *path = useURLSelector ? @"dataTaskWithURL" : @"dataTaskWithRequest";
  long waitResult = dispatch_semaphore_wait(delegate.semaphore, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC));
  AssertEqualIntegers(0, waitResult, [path stringByAppendingString:@": synthetic retry response should complete in time"]);
  AssertTrue(delegate.error != nil, [path stringByAppendingString:@": synthetic retry response should fail with an NSError"]);
  AssertEqualIntegers(503, delegate.error.code, [path stringByAppendingString:@": synthetic retry response should surface 503"]);
  AssertEqualIntegers(0, (NSInteger)delegate.receivedData.length,
                      [path stringByAppendingString:@": synthetic retry response should not include a body"]);
  AssertEqualIntegers(1, fetchTokenHandlerCalls, [path stringByAppendingString:@": the mutator should be consulted once"]);

  [session finishTasksAndInvalidate];
  ApproovMutatorBridgeReset();
}

static void TestReactFetchStyleDataTaskWithURLReturnsSyntheticResponse(void) {
  RunSyntheticPoorNetworkResponse(YES);
}

static void TestReactFetchStylePoorNetworkReturnsSyntheticResponseWithoutRecursion(void) {
  RunSyntheticPoorNetworkResponse(NO);
}

// Answers requests to the protected test host locally and records the last one.
static NSURLRequest *gCapturedRequest = nil;

@interface ApproovCaptureProtocol : NSURLProtocol
@end

@implementation ApproovCaptureProtocol
+ (BOOL)canInitWithRequest:(NSURLRequest *)request {
  return [request.URL.host isEqualToString:TargetHost()];
}
+ (NSURLRequest *)canonicalRequestForRequest:(NSURLRequest *)request {
  return request;
}
- (void)startLoading {
  @synchronized([ApproovCaptureProtocol class]) {
    gCapturedRequest = self.request;
  }
  NSHTTPURLResponse *response = [[NSHTTPURLResponse alloc] initWithURL:self.request.URL
                                                            statusCode:200
                                                           HTTPVersion:@"HTTP/1.1"
                                                          headerFields:@{}];
  [self.client URLProtocol:self didReceiveResponse:response cacheStoragePolicy:NSURLCacheStorageNotAllowed];
  [self.client URLProtocolDidFinishLoading:self];
}
- (void)stopLoading {
}
@end

// useApproovStatusIfNoToken also works on the swizzled NSURLSession path: when a
// MITM is detected and the mutator proceeds, the request carries the status.
static void TestNSURLSessionExposesStatusHeaderWhenTokenMissingAndAllowed(void) {
  ApproovService *service = FreshService();
  LoadProtectedDomainScenario(@"\"fetchApproovToken\":[{\"urlRegex\":\"/mitm-status$\",\"status\":\"MITM_DETECTED\"}]");
  InitializeService(service, nil);
  [service setTokenHeader:@"Approov-Token" prefix:@"Bearer "];
  useApproovStatusIfNoToken = YES;
  @synchronized([ApproovCaptureProtocol class]) {
    gCapturedRequest = nil;
  }
  ApproovMutatorBridgeSetFetchTokenHandler(^BOOL(id result, NSString *url, NSError **errorPointer) {
    (void)result;
    (void)url;
    (void)errorPointer;
    return YES;
  });

  RCTTestNetworkDelegate *delegate = [[RCTTestNetworkDelegate alloc] init];
  NSURLSessionConfiguration *config = [NSURLSessionConfiguration ephemeralSessionConfiguration];
  config.protocolClasses = @[ [ApproovCaptureProtocol class] ];
  NSURLSession *session = [NSURLSession sessionWithConfiguration:config delegate:delegate delegateQueue:nil];
  NSURL *url = [NSURL URLWithString:[TargetURL() stringByAppendingString:@"/mitm-status"]];
  [[session dataTaskWithRequest:[NSURLRequest requestWithURL:url]] resume];

  long waitResult = dispatch_semaphore_wait(delegate.semaphore, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC));
  AssertEqualIntegers(0, waitResult, @"Request should complete in time");
  NSURLRequest *lastRequest = nil;
  @synchronized([ApproovCaptureProtocol class]) {
    lastRequest = gCapturedRequest;
  }
  AssertNotNil(lastRequest, @"The capture protocol should have seen the request");
  AssertEqualObjects(@"Bearer MITM_DETECTED", [lastRequest valueForHTTPHeaderField:@"Approov-Token"],
                     @"The status name header should be on the outgoing request");
  [session finishTasksAndInvalidate];
  ApproovMutatorBridgeReset();
}

// End to end on the swizzled session path: a task created on the main thread still
// reaches the service mutator, but with no token header, so the signer has nothing to
// sign (ApproovMessageSigningTests covers the signer's side). Nothing on the wire
// carries a token, trace ID or signature.
static void TestMainThreadTaskReachesMutatorWithoutToken(void) {
  ApproovService *service = FreshService();
  LoadProtectedDomainScenario(nil);
  InitializeService(service, nil);
  @synchronized([ApproovCaptureProtocol class]) {
    gCapturedRequest = nil;
  }
  __block NSInteger processRequestCalls = 0;
  __block NSInteger callsWithToken = 0;
  ApproovMutatorBridgeSetProcessRequestHandler(^(NSMutableURLRequest *request, NSString *tokenHeader,
                                                 NSString *traceIDHeader) {
    (void)traceIDHeader;
    processRequestCalls += 1;
    if ((tokenHeader != nil) && ([request valueForHTTPHeaderField:tokenHeader].length > 0))
      callsWithToken += 1;
  });

  RCTTestNetworkDelegate *delegate = [[RCTTestNetworkDelegate alloc] init];
  NSURLSessionConfiguration *config = [NSURLSessionConfiguration ephemeralSessionConfiguration];
  config.protocolClasses = @[ [ApproovCaptureProtocol class] ];
  __block NSURLSession *session = nil;
  dispatch_sync(dispatch_get_main_queue(), ^{
    session = [NSURLSession sessionWithConfiguration:config delegate:delegate delegateQueue:nil];
    [[session dataTaskWithRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:TargetURL()]]] resume];
  });

  long waitResult = dispatch_semaphore_wait(delegate.semaphore, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC));
  AssertEqualIntegers(0, waitResult, @"The main thread request should complete in time");
  NSURLRequest *sent = nil;
  @synchronized([ApproovCaptureProtocol class]) {
    sent = gCapturedRequest;
  }
  AssertNotNil(sent, @"The capture protocol should have seen the request");
  AssertTrue(processRequestCalls > 0, @"The main thread request should still reach the mutator");
  AssertEqualIntegers(0, callsWithToken, @"The mutator must never see a token header on a main thread request");
  AssertNil([sent valueForHTTPHeaderField:@"Approov-Token"], @"The request should carry no token");
  AssertNil([sent valueForHTTPHeaderField:@"Approov-TraceID"], @"The request should carry no trace ID");
  AssertNil([sent valueForHTTPHeaderField:@"Signature"], @"The request should not be signed");
  AssertNil([sent valueForHTTPHeaderField:@"Signature-Input"], @"The request should carry no Signature-Input");
  [session finishTasksAndInvalidate];
  ApproovMutatorBridgeReset();
}

// A NO_APPROOV_SERVICE secure string result that the mutator does not substitute
// writes the status name in place of the header placeholder and does not fail the request.
static void TestInterceptRequestSkipsMaskedNoApproovServiceHeaderSubstitution(void) {
  ApproovService *service = FreshService();
  LoadProtectedDomainScenario(nil);
  InitializeService(service, nil);
  [service addSubstitutionHeader:@"Api-Key" requiredPrefix:@""];

  __block BOOL sawNoApproovService = NO;
  ApproovMutatorBridgeSetHeaderSubstitutionHandler(^BOOL(id result, NSString *header, NSError **errorPointer) {
    (void)errorPointer;
    ApproovTokenFetchResult *fetchResult = (ApproovTokenFetchResult *)result;
    sawNoApproovService = [header isEqualToString:@"Api-Key"]
        && fetchResult.status == ApproovTokenFetchStatusNoApproovService;
    return NO;
  });
  [MiniSDKAttesterProxyController setNextAttestationDirectiveJSON:@"{\"operation\":\"fetchSecureString\",\"response\":{\"status\":\"NO_APPROOV_SERVICE\"}}"];

  NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:TargetURL()]];
  [request setValue:@"header-key" forHTTPHeaderField:@"Api-Key"];
  ApproovInterceptorResult *result = [service interceptRequest:request];

  AssertTrue(sawNoApproovService,
             @"Header substitution should consult the mutator for NO_APPROOV_SERVICE");
  AssertEqualIntegers(ApproovInterceptorActionProceed, result.action,
                      @"A NO_APPROOV_SERVICE substitution should not fail the request");
  AssertEqualObjects(@"NO_APPROOV_SERVICE", [result.request valueForHTTPHeaderField:@"Api-Key"],
                     @"A NO_APPROOV_SERVICE substitution should send the status name in place of the placeholder");
  AssertNotNil([result.request valueForHTTPHeaderField:@"Approov-Token"],
               @"The token fetch should still have succeeded");
  ApproovMutatorBridgeReset();
}

// Sets up a service with a substitution header and query parameter whose placeholders name defined
// secure strings, so a test can see whether they are substituted.
static ApproovService *SecureStringPlaceholderService(void) {
  ApproovService *service = FreshService();
  LoadProtectedDomainScenario(@"\"initialSecureStrings\":{\"header-key\":\"header-secret\",\"query-key\":\"query-secret\"}");
  InitializeService(service, nil);
  [service addSubstitutionHeader:@"Api-Key" requiredPrefix:@""];
  [service addSubstitutionQueryParam:@"api_key"];
  return service;
}

// Intercepts a request carrying the header and query parameter placeholders.
static ApproovInterceptorResult *InterceptPlaceholderRequest(ApproovService *service, NSString *url) {
  NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:url]];
  [request setValue:@"header-key" forHTTPHeaderField:@"Api-Key"];
  return [service interceptRequest:request];
}

// Secure strings are substituted only on a protected channel, which needs https. An http request keeps
// every placeholder as the app wrote it. The mini-SDK answers BAD_URL for a cleartext URL, so
// ALWAYS_PROCEED is installed to let the request proceed.
static void TestSecureStringsNotSubstitutedOnHTTP(void) {
  ApproovService *service = SecureStringPlaceholderService();
  AwaitResolved(^(RCTPromiseResolveBlock resolve, RCTPromiseRejectBlock reject) {
    [service setServiceMutatorType:2047.0 sign:NO signatureMode:@"install" resolver:resolve rejecter:reject];
  });

  NSString *url = [NSString stringWithFormat:@"http://%@/?api_key=query-key", TargetHost()];
  ApproovInterceptorResult *result = InterceptPlaceholderRequest(service, url);

  AssertEqualIntegers(ApproovInterceptorActionProceed, result.action, @"An http request should proceed");
  AssertEqualObjects(@"header-key", [result.request valueForHTTPHeaderField:@"Api-Key"],
                     @"An http request must keep the header placeholder");
  AssertEqualObjects(url, result.request.URL.absoluteString,
                     @"An http request must keep the query parameter placeholder");
}

// A BAD_URL token fetch is not a protected channel, so the placeholders stay also under the mutators that
// let it proceed: ALWAYS_PROCEED (every bit) and the BAD_URL bit alone.
static void TestSecureStringsNotSubstitutedOnBadURLUnderProceedingMutators(void) {
  const double masks[] = {2047.0, 2.0};
  for (size_t i = 0; i < sizeof(masks) / sizeof(masks[0]); i++) {
    ApproovService *service = SecureStringPlaceholderService();
    double mask = masks[i];
    AwaitResolved(^(RCTPromiseResolveBlock resolve, RCTPromiseRejectBlock reject) {
      [service setServiceMutatorType:mask sign:NO signatureMode:@"install" resolver:resolve rejecter:reject];
    });
    [MiniSDKAttesterProxyController setNextAttestationDirectiveJSON:@"{\"operation\":\"fetchApproovToken\",\"response\":{\"status\":\"BAD_URL\"}}"];

    NSString *url = [NSString stringWithFormat:@"%@?api_key=query-key", TargetURL()];
    ApproovInterceptorResult *result = InterceptPlaceholderRequest(service, url);

    NSString *context = [NSString stringWithFormat:@"mask %g", mask];
    AssertEqualIntegers(ApproovInterceptorActionProceed, result.action,
                        [context stringByAppendingString:@": BAD_URL should proceed"]);
    AssertEqualObjects(@"header-key", [result.request valueForHTTPHeaderField:@"Api-Key"],
                       [context stringByAppendingString:@": BAD_URL must keep the header placeholder"]);
    AssertEqualObjects(url, result.request.URL.absoluteString,
                       [context stringByAppendingString:@": BAD_URL must keep the query parameter placeholder"]);
    ApproovMutatorBridgeReset();
  }
}

// A BAD_URL token fetch or a request that is not https is not a protected channel, so a request the mutator
// lets proceed (ALWAYS_PROCEED or the BAD_URL bit alone) goes out exactly as the app wrote it: no token
// header, also with setUseApproovStatusIfNoToken on, no trace header, also when the SDK gives a trace ID,
// and no secure string. With no token header the signer has nothing to sign, also with signing installed.
static void TestBadURLOrHTTPRequestThatProceedsGoesOutAsWritten(void) {
  NSArray<NSString *> *urls = @[
    [NSString stringWithFormat:@"http://%@/?api_key=query-key", TargetHost()],
    [NSString stringWithFormat:@"%@?api_key=query-key", TargetURL()]
  ];
  const double masks[] = {2047.0, 2.0};
  for (size_t i = 0; i < sizeof(masks) / sizeof(masks[0]); i++) {
    for (NSNumber *useStatus in @[ @NO, @YES ]) {
      for (NSString *url in urls) {
        ApproovService *service = SecureStringPlaceholderService();
        double mask = masks[i];
        AwaitResolved(^(RCTPromiseResolveBlock resolve, RCTPromiseRejectBlock reject) {
          [service setServiceMutatorType:mask sign:YES signatureMode:@"install" resolver:resolve rejecter:reject];
        });
        useApproovStatusIfNoToken = useStatus.boolValue;
        [MiniSDKAttesterProxyController setNextAttestationDirectiveJSON:@"{\"operation\":\"fetchApproovToken\",\"response\":{\"status\":\"BAD_URL\",\"token\":\"\",\"traceID\":\"trace-1\"}}"];

        NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:url]];
        [request setValue:@"header-key" forHTTPHeaderField:@"Api-Key"];
        [request setValue:@"mine" forHTTPHeaderField:@"X-App"];
        NSDictionary<NSString *, NSString *> *appHeaders = [request.allHTTPHeaderFields copy];
        ApproovInterceptorResult *result = [service interceptRequest:request];

        NSString *context = [NSString stringWithFormat:@"mask %g, option %@, %@", mask,
                                                       useStatus.boolValue ? @"on" : @"off", url];
        AssertEqualIntegers(ApproovInterceptorActionProceed, result.action,
                            [context stringByAppendingString:@": the request should proceed"]);
        AssertEqualObjects(url, result.request.URL.absoluteString,
                           [context stringByAppendingString:@": the URL must be as the app wrote it"]);
        AssertEqualObjects(appHeaders, result.request.allHTTPHeaderFields,
                           [context stringByAppendingString:@": the headers must be as the app wrote them"]);
        AssertNil([result.request valueForHTTPHeaderField:@"Approov-Token"],
                  [context stringByAppendingString:@": the request must not get a token header"]);
        AssertNil([result.request valueForHTTPHeaderField:@"Approov-TraceID"],
                  [context stringByAppendingString:@": the request must not get a trace header"]);
        ApproovMutatorBridgeReset();
      }
    }
  }
}

// A token fetch failure for a host that is not an Approov API domain sends the request untouched, as for
// UNKNOWN_URL, whatever the standard decisions would do for an Approov API domain: an offline first launch
// must not break the requests of an app to its other hosts.
static void TestFailureOnHostNotAddedSendsRequestUntouched(void) {
  NSArray<NSString *> *statuses = @[ @"NO_NETWORK", @"MITM_DETECTED", @"NO_APPROOV_SERVICE", @"REJECTED" ];
  const double masks[] = {-1.0, 0.0};
  for (size_t i = 0; i < sizeof(masks) / sizeof(masks[0]); i++) {
    for (NSString *status in statuses) {
      ApproovService *service = FreshService();
      LoadProtectedDomainScenario(nil);
      InitializeService(service, nil);
      double mask = masks[i];
      AwaitResolved(^(RCTPromiseResolveBlock resolve, RCTPromiseRejectBlock reject) {
        [service setServiceMutatorType:mask sign:NO signatureMode:@"install" resolver:resolve rejecter:reject];
      });
      useApproovStatusIfNoToken = YES;
      [MiniSDKAttesterProxyController setNextAttestationDirectiveJSON:
          [NSString stringWithFormat:@"{\"operation\":\"fetchApproovToken\",\"response\":{\"status\":\"%@\"}}", status]];

      NSString *url = [UnprotectedURL() stringByAppendingString:@"/other"];
      NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:url]];
      ApproovInterceptorResult *result = [service interceptRequest:request];

      NSString *context = [NSString stringWithFormat:@"mask %g, %@", mask, status];
      AssertEqualIntegers(ApproovInterceptorActionProceed, result.action,
                          [context stringByAppendingString:@": a host not added must not be aborted"]);
      AssertNil([result.request valueForHTTPHeaderField:@"Approov-Token"],
                [context stringByAppendingString:@": a host not added must not get a token header"]);
      AssertNil([result.request valueForHTTPHeaderField:@"Approov-TraceID"],
                [context stringByAppendingString:@": a host not added must not get a trace header"]);
      AssertEqualObjects(url, result.request.URL.absoluteString,
                         [context stringByAppendingString:@": a host not added must keep its URL"]);
      ApproovMutatorBridgeReset();
    }
  }
}

// The mutator is still consulted for a host that is not an Approov API domain, so an app's own mutator may
// abort the request.
static void TestAppMutatorMayAbortHostNotAdded(void) {
  ApproovService *service = FreshService();
  LoadProtectedDomainScenario(nil);
  InitializeService(service, nil);
  __block NSString *askedURL = nil;
  ApproovMutatorBridgeSetFetchTokenHandler(^BOOL(id result, NSString *url, NSError **errorPointer) {
    (void)result;
    askedURL = url;
    if (errorPointer != NULL) {
      *errorPointer = [NSError errorWithDomain:@"io.approov.reactnative.tests"
                                          code:1
                                      userInfo:@{NSLocalizedDescriptionKey : @"app abort"}];
    }
    return NO;
  });
  [MiniSDKAttesterProxyController setNextAttestationDirectiveJSON:@"{\"operation\":\"fetchApproovToken\",\"response\":{\"status\":\"NO_NETWORK\"}}"];

  NSString *url = [UnprotectedURL() stringByAppendingString:@"/other"];
  ApproovInterceptorResult *result =
      [service interceptRequest:[NSMutableURLRequest requestWithURL:[NSURL URLWithString:url]]];

  AssertEqualObjects(url, askedURL, @"The mutator must be consulted for a host not added");
  AssertEqualIntegers(ApproovInterceptorActionFail, result.action, @"An app's own mutator may abort a host not added");
  AssertEqualObjects(@"app abort", result.message, @"The abort must carry the app's own error");
  ApproovMutatorBridgeReset();
}

// A secrets-only API (UNPROTECTED_URL, a domain added with no Approov token) gets its secure strings over
// https, but no token header and no trace header.
static void TestSecretsOnlyAPIGetsSecureStringsWithoutTokenOrTrace(void) {
  ApproovService *service = SecureStringPlaceholderService();
  useApproovStatusIfNoToken = YES;
  [MiniSDKAttesterProxyController setNextAttestationDirectiveJSON:@"{\"operation\":\"fetchApproovToken\",\"response\":{\"status\":\"UNPROTECTED_URL\",\"token\":\"\",\"traceID\":\"trace-1\"}}"];

  NSString *url = [NSString stringWithFormat:@"%@?api_key=query-key", TargetURL()];
  ApproovInterceptorResult *result = InterceptPlaceholderRequest(service, url);

  AssertEqualIntegers(ApproovInterceptorActionProceed, result.action, @"A secrets-only API request should proceed");
  AssertEqualObjects(@"header-secret", [result.request valueForHTTPHeaderField:@"Api-Key"],
                     @"A secrets-only API must get the header secure string");
  AssertTrue([result.request.URL.absoluteString containsString:@"api_key=query-secret"],
             @"A secrets-only API must get the query parameter secure string");
  AssertNil([result.request valueForHTTPHeaderField:@"Approov-Token"],
            @"A secrets-only API must not get a token header");
  AssertNil([result.request valueForHTTPHeaderField:@"Approov-TraceID"],
            @"A secrets-only API must not get a trace header");
}

// A secrets-only API over http keeps its placeholders.
static void TestSecretsOnlyAPIOverHTTPKeepsPlaceholders(void) {
  ApproovService *service = SecureStringPlaceholderService();
  [MiniSDKAttesterProxyController setNextAttestationDirectiveJSON:@"{\"operation\":\"fetchApproovToken\",\"response\":{\"status\":\"UNPROTECTED_URL\"}}"];

  NSString *url = [NSString stringWithFormat:@"http://%@/?api_key=query-key", TargetHost()];
  ApproovInterceptorResult *result = InterceptPlaceholderRequest(service, url);

  AssertEqualObjects(@"header-key", [result.request valueForHTTPHeaderField:@"Api-Key"],
                     @"A secrets-only API over http must keep the header placeholder");
  AssertEqualObjects(url, result.request.URL.absoluteString,
                     @"A secrets-only API over http must keep the query parameter placeholder");
}

// A secure string fetch that does not succeed writes its status name in place of the placeholder, after
// any required prefix, and the request proceeds under the standard decisions of every mutator. UNKNOWN_KEY
// leaves the value as the app wrote it.
static void TestSecureStringFailureSendsStatusName(void) {
  const double masks[] = {-1.0, 0.0, 2047.0};
  for (size_t i = 0; i < sizeof(masks) / sizeof(masks[0]); i++) {
    ApproovService *service = FreshService();
    LoadProtectedDomainScenario(@"\"fetchSecureString\":[{\"key\":\"header-key\",\"status\":\"NO_NETWORK\"},"
                                @"{\"key\":\"query-key\",\"status\":\"REJECTED\"},"
                                @"{\"key\":\"not-a-key\",\"status\":\"UNKNOWN_KEY\"}]");
    InitializeService(service, nil);
    double mask = masks[i];
    AwaitResolved(^(RCTPromiseResolveBlock resolve, RCTPromiseRejectBlock reject) {
      [service setServiceMutatorType:mask sign:NO signatureMode:@"install" resolver:resolve rejecter:reject];
    });
    [service addSubstitutionHeader:@"Authorization" requiredPrefix:@"Bearer "];
    [service addSubstitutionHeader:@"Other-Key" requiredPrefix:@""];
    [service addSubstitutionQueryParam:@"api_key"];

    NSString *url = [NSString stringWithFormat:@"%@?api_key=query-key", TargetURL()];
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:url]];
    [request setValue:@"Bearer header-key" forHTTPHeaderField:@"Authorization"];
    [request setValue:@"not-a-key" forHTTPHeaderField:@"Other-Key"];
    ApproovInterceptorResult *result = [service interceptRequest:request];

    NSString *context = [NSString stringWithFormat:@"mask %g", mask];
    AssertEqualIntegers(ApproovInterceptorActionProceed, result.action,
                        [context stringByAppendingString:@": a secure string failure must not abort the request"]);
    AssertEqualObjects(@"Bearer NO_NETWORK", [result.request valueForHTTPHeaderField:@"Authorization"],
                       [context stringByAppendingString:@": the status name must follow the required prefix"]);
    AssertEqualObjects(@"not-a-key", [result.request valueForHTTPHeaderField:@"Other-Key"],
                       [context stringByAppendingString:@": UNKNOWN_KEY must leave the value as written"]);
    AssertTrue([result.request.URL.absoluteString containsString:@"api_key=REJECTED"],
               [context stringByAppendingString:@": the status name must replace the query parameter placeholder"]);
    ApproovMutatorBridgeReset();
  }
}

// The package never checks a key itself: every substitution header value after its required prefix and
// every substitution query parameter value goes to the SDK and to the substitution hook. A value that the
// SDK refuses as a key (BAD_KEY) stays as the app wrote it, with no status written in its place, as for
// UNKNOWN_KEY. A key with characters such as ':' and a key of exactly 64 characters are substituted. This is
// done under the default mutator (-1) and ALWAYS_PROCEED (2047), with the standard substitution decisions
// and with recording hooks.
static void TestValueTheSdkRefusesIsLeftAsWritten(void) {
  NSString *longValue = RepeatString(@"k", 65);
  NSString *edgeKey = RepeatString(@"e", 64);
  NSString *jwtLike = @"eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0=";
  NSString *encoded = @"a%2Bb";
  NSString *scenario = [NSString stringWithFormat:
      @"\"initialSecureStrings\":{\"header-key\":\"header-secret\",\"query-key\":\"query-secret\",\"%@\":\"edge-secret\","
      @"\"api:prod\":\"colon-secret\"},"
      @"\"fetchSecureString\":[{\"key\":\"%@\",\"status\":\"BAD_KEY\"},{\"key\":\"%@\",\"status\":\"BAD_KEY\"},"
      @"{\"key\":\"%@\",\"status\":\"BAD_KEY\"}]",
      edgeKey, longValue, jwtLike, encoded];
  const double masks[] = {-1.0, 2047.0};
  for (size_t i = 0; i < sizeof(masks) / sizeof(masks[0]); i++) {
    for (NSNumber *record in @[ @NO, @YES ]) {
      ApproovService *service = FreshService();
      LoadProtectedDomainScenario(scenario);
      InitializeService(service, nil);
      double mask = masks[i];
      AwaitResolved(^(RCTPromiseResolveBlock resolve, RCTPromiseRejectBlock reject) {
        [service setServiceMutatorType:mask sign:NO signatureMode:@"install" resolver:resolve rejecter:reject];
      });
      NSMutableArray<NSString *> *headerCalls = [NSMutableArray array];
      NSMutableArray<NSString *> *queryCalls = [NSMutableArray array];
      if (record.boolValue) {
        ApproovMutatorBridgeSetHeaderSubstitutionHandler(^BOOL(id result, NSString *header, NSError **errorPointer) {
          (void)errorPointer;
          [headerCalls addObject:header];
          return ((ApproovTokenFetchResult *)result).status == ApproovTokenFetchStatusSuccess;
        });
        ApproovMutatorBridgeSetQueryParamSubstitutionHandler(^BOOL(id result, NSString *queryKey, NSError **errorPointer) {
          (void)errorPointer;
          [queryCalls addObject:queryKey];
          return ((ApproovTokenFetchResult *)result).status == ApproovTokenFetchStatusSuccess;
        });
      }
      [service addSubstitutionHeader:@"Long-Key" requiredPrefix:@""];
      [service addSubstitutionHeader:@"Jwt-Key" requiredPrefix:@"Token "];
      [service addSubstitutionHeader:@"Edge-Key" requiredPrefix:@""];
      [service addSubstitutionHeader:@"Colon-Key" requiredPrefix:@""];
      [service addSubstitutionHeader:@"Api-Key" requiredPrefix:@""];
      [service addSubstitutionQueryParam:@"api_key"];

      NSString *query = [NSString stringWithFormat:@"api_key=%@&api_key=%@&api_key=%@&api_key=query-key",
                                                   longValue, encoded, jwtLike];
      NSString *url = [NSString stringWithFormat:@"%@?%@", TargetURL(), query];
      NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:url]];
      [request setValue:longValue forHTTPHeaderField:@"Long-Key"];
      [request setValue:[@"Token " stringByAppendingString:jwtLike] forHTTPHeaderField:@"Jwt-Key"];
      [request setValue:edgeKey forHTTPHeaderField:@"Edge-Key"];
      [request setValue:@"api:prod" forHTTPHeaderField:@"Colon-Key"];
      [request setValue:@"header-key" forHTTPHeaderField:@"Api-Key"];
      ApproovInterceptorResult *result = [service interceptRequest:request];

      NSString *context = [NSString stringWithFormat:@"mask %g, %@", mask,
                                                     record.boolValue ? @"recording hooks" : @"standard hooks"];
      AssertEqualIntegers(ApproovInterceptorActionProceed, result.action,
                          [context stringByAppendingString:@": the request must proceed"]);
      AssertEqualObjects(longValue, [result.request valueForHTTPHeaderField:@"Long-Key"],
                         [context stringByAppendingString:@": a header value the SDK refuses must stay as written"]);
      AssertEqualObjects([@"Token " stringByAppendingString:jwtLike], [result.request valueForHTTPHeaderField:@"Jwt-Key"],
                         [context stringByAppendingString:@": a token the SDK refuses must stay as written"]);
      AssertEqualObjects(@"edge-secret", [result.request valueForHTTPHeaderField:@"Edge-Key"],
                         [context stringByAppendingString:@": a key of 64 characters must be substituted"]);
      AssertEqualObjects(@"colon-secret", [result.request valueForHTTPHeaderField:@"Colon-Key"],
                         [context stringByAppendingString:@": a key with ':' must be substituted"]);
      AssertEqualObjects(@"header-secret", [result.request valueForHTTPHeaderField:@"Api-Key"],
                         [context stringByAppendingString:@": a valid header key must be substituted"]);
      NSString *expectedQuery = [NSString stringWithFormat:@"api_key=%@&api_key=%@&api_key=%@&api_key=query-secret",
                                                           longValue, encoded, jwtLike];
      AssertEqualObjects(expectedQuery, result.request.URL.query,
                         [context stringByAppendingString:@": query values the SDK refuses must stay as written"]);
      if (record.boolValue) {
        NSArray<NSString *> *sortedHeaderCalls = [headerCalls sortedArrayUsingSelector:@selector(compare:)];
        AssertEqualObjects((@[ @"Api-Key", @"Colon-Key", @"Edge-Key", @"Jwt-Key", @"Long-Key" ]), sortedHeaderCalls,
                           [context stringByAppendingString:@": every header value must reach the hook"]);
        AssertEqualObjects((@[ @"api_key", @"api_key", @"api_key", @"api_key" ]), queryCalls,
                           [context stringByAppendingString:@": every query value must reach the hook"]);
      }
      ApproovMutatorBridgeReset();
    }
  }
}

// A secure string is substituted only if the request carries it unchanged, every occurrence of a
// substitution query parameter is substituted on its own, the key is matched as a literal string and the
// fragment is not searched.
static void TestSecureStringsSubstitutedOnlyWhenCarriedUnchanged(void) {
  ApproovService *service = FreshService();
  LoadProtectedDomainScenario(@"\"initialSecureStrings\":{\"k1\":\"s1\",\"k2\":\"s2\",\"amp\":\"a&admin=1\","
                              @"\"hash\":\"a#b\",\"accented\":\"caf\\u00e9\",\"del\":\"a\\u007fb\","
                              @"\"lead\":\" lead\",\"trail\":\"trail \"},"
                              @"\"fetchSecureString\":[{\"key\":\"rejected-key\",\"status\":\"REJECTED\"}]");
  InitializeService(service, nil);
  [service addSubstitutionHeader:@"Api-Key" requiredPrefix:@""];
  [service addSubstitutionQueryParam:@"key"];
  [service addSubstitutionQueryParam:@"api.key"];

  NSArray<NSArray<NSString *> *> *queries = @[
    @[ @"key=k1&x=1&key=k2", @"key=s1&x=1&key=s2", @"every occurrence must be substituted" ],
    @[ @"apiXkey=k1&api.key=k2", @"apiXkey=k1&api.key=s2", @"the key must be matched as a literal string" ],
    @[ @"key=amp&x=1", @"key=amp&x=1", @"a value holding & must leave the placeholder" ],
    @[ @"key=hash&x=1", @"key=hash&x=1", @"a value holding # must leave the placeholder" ],
  ];
  for (NSArray<NSString *> *item in queries) {
    NSString *url = [NSString stringWithFormat:@"%@?%@", TargetURL(), item[0]];
    ApproovInterceptorResult *result = [service interceptRequest:
        [NSMutableURLRequest requestWithURL:[NSURL URLWithString:url]]];
    AssertEqualIntegers(ApproovInterceptorActionProceed, result.action, item[2]);
    AssertEqualObjects(item[1], result.request.URL.query, item[2]);
  }

  NSString *url = [NSString stringWithFormat:@"%@?key=k1#key=k2", TargetURL()];
  ApproovInterceptorResult *result = [service interceptRequest:
      [NSMutableURLRequest requestWithURL:[NSURL URLWithString:url]]];
  AssertEqualObjects(@"key=s1", result.request.URL.query, @"the query before the fragment must be substituted");
  AssertEqualObjects(@"key=k2", result.request.URL.fragment, @"the fragment must not be searched");

  // a failed fetch would write its status, so this shows whether the fragment was searched
  url = [NSString stringWithFormat:@"%@#frag?key=rejected-key", TargetURL()];
  result = [service interceptRequest:[NSMutableURLRequest requestWithURL:[NSURL URLWithString:url]]];
  AssertEqualObjects(@"frag?key=rejected-key", result.request.URL.fragment,
                     @"a ? inside the fragment must not start a query");

  NSArray<NSArray<NSString *> *> *headers = @[
    @[ @"k1", @"s1" ],
    @[ @"accented", @"accented" ],
    @[ @"del", @"del" ],
    @[ @"lead", @"lead" ],
    @[ @"trail", @"trail" ],
  ];
  for (NSArray<NSString *> *item in headers) {
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:TargetURL()]];
    [request setValue:item[0] forHTTPHeaderField:@"Api-Key"];
    result = [service interceptRequest:request];
    AssertEqualObjects(item[1], [result.request valueForHTTPHeaderField:@"Api-Key"],
                       [NSString stringWithFormat:@"header placeholder %@", item[0]]);
  }
}

// The debug line with the loggable token gives the request URL without its user info, query or fragment,
// which can hold secrets.
static void TestTokenLogURLHasNoUserInfoQueryOrFragment(void) {
  AssertEqualObjects(@"https://api.example.com/data",
                     [ApproovService loggableURL:[NSURL URLWithString:@"https://user:pw@api.example.com/data?key=query-key#frag"]],
                     @"The logged URL must leave out user info, query and fragment");
  AssertEqualObjects(@"https://api.example.com:8443/a/b",
                     [ApproovService loggableURL:[NSURL URLWithString:@"https://api.example.com:8443/a/b"]],
                     @"The logged URL keeps the host, port and path");
}

// A custom mutator that aborts a secure string substitution with its own error aborts the request.
static void TestCustomMutatorMayAbortSecureStringSubstitution(void) {
  ApproovService *service = SecureStringPlaceholderService();
  ApproovMutatorBridgeSetHeaderSubstitutionHandler(^BOOL(id result, NSString *header, NSError **errorPointer) {
    (void)result;
    (void)header;
    if (errorPointer != NULL) {
      *errorPointer = [NSError errorWithDomain:@"io.approov.reactnative.tests"
                                          code:1
                                      userInfo:@{NSLocalizedDescriptionKey : @"app abort", @"type" : @"general"}];
    }
    return NO;
  });

  ApproovInterceptorResult *result = InterceptPlaceholderRequest(service, TargetURL());

  AssertEqualIntegers(ApproovInterceptorActionFail, result.action,
                      @"A custom mutator that aborts a substitution must abort the request");
  AssertEqualObjects(@"app abort", result.message, @"The abort must carry the app's own error");
  ApproovMutatorBridgeReset();
}

// On a token fetch failure that proceeds, the token header holds the prefix and an empty token with
// setUseApproovStatusIfNoToken off, or the prefix and the status name with it on, and the trace header is
// sent whenever the SDK gives a trace ID, even an empty one. BAD_URL is not here: a request with that status
// proceeds with no Approov header (TestBadURLOrHTTPRequestThatProceedsGoesOutAsWritten).
static void TestFailureTokenHeaderHoldsEmptyTokenOrStatusName(void) {
  NSArray<NSString *> *statuses = @[ @"NO_NETWORK", @"POOR_NETWORK", @"MITM_DETECTED", @"NO_APPROOV_SERVICE",
                                     @"NOT_INITIALIZED", @"INTERNAL_ERROR" ];
  for (NSNumber *useStatus in @[ @NO, @YES ]) {
    for (NSString *status in statuses) {
      ApproovService *service = FreshService();
      LoadProtectedDomainScenario(nil);
      InitializeService(service, nil);
      AwaitResolved(^(RCTPromiseResolveBlock resolve, RCTPromiseRejectBlock reject) {
        [service setServiceMutatorType:2047.0 sign:NO signatureMode:@"install" resolver:resolve rejecter:reject];
      });
      [service setTokenHeader:@"Approov-Token" prefix:@"Bearer "];
      useApproovStatusIfNoToken = useStatus.boolValue;
      NSString *traceID = [status isEqualToString:@"NOT_INITIALIZED"] ? @"" : @"trace-1";
      [MiniSDKAttesterProxyController setNextAttestationDirectiveJSON:
          [NSString stringWithFormat:@"{\"operation\":\"fetchApproovToken\",\"response\":{\"status\":\"%@\",\"token\":\"\",\"traceID\":\"%@\"}}",
                                     status, traceID]];

      ApproovInterceptorResult *result =
          [service interceptRequest:[NSMutableURLRequest requestWithURL:[NSURL URLWithString:TargetURL()]]];

      NSString *context = [NSString stringWithFormat:@"%@, option %@", status, useStatus.boolValue ? @"on" : @"off"];
      NSString *expected = useStatus.boolValue ? [@"Bearer " stringByAppendingString:status] : @"Bearer ";
      AssertEqualIntegers(ApproovInterceptorActionProceed, result.action,
                          [context stringByAppendingString:@": ALWAYS_PROCEED must proceed"]);
      AssertEqualObjects(expected, [result.request valueForHTTPHeaderField:@"Approov-Token"],
                         [context stringByAppendingString:@": unexpected token header"]);
      AssertEqualObjects(traceID, [result.request valueForHTTPHeaderField:@"Approov-TraceID"],
                         [context stringByAppendingString:@": the trace header must carry the SDK trace ID"]);
      ApproovMutatorBridgeReset();
    }
  }
}

// The default decisions: NO_APPROOV_SERVICE proceeds, a network status aborts as a retry unless
// setUseApproovStatusIfNoToken is on, then it proceeds with the status name, and any other failure fails.
static void TestDefaultTokenDecisionsOnFailure(void) {
  ApproovService *service = FreshService();
  LoadProtectedDomainScenario(nil);
  InitializeService(service, nil);

  [MiniSDKAttesterProxyController setNextAttestationDirectiveJSON:@"{\"operation\":\"fetchApproovToken\",\"response\":{\"status\":\"NO_APPROOV_SERVICE\"}}"];
  ApproovInterceptorResult *result =
      [service interceptRequest:[NSMutableURLRequest requestWithURL:[NSURL URLWithString:TargetURL()]]];
  AssertEqualIntegers(ApproovInterceptorActionProceed, result.action, @"NO_APPROOV_SERVICE must proceed");
  AssertEqualObjects(@"", [result.request valueForHTTPHeaderField:@"Approov-Token"],
                     @"NO_APPROOV_SERVICE must send an empty token with the option off");

  [MiniSDKAttesterProxyController setNextAttestationDirectiveJSON:@"{\"operation\":\"fetchApproovToken\",\"response\":{\"status\":\"BAD_URL\"}}"];
  result = [service interceptRequest:[NSMutableURLRequest requestWithURL:[NSURL URLWithString:TargetURL()]]];
  AssertEqualIntegers(ApproovInterceptorActionFail, result.action, @"BAD_URL must fail under the default decisions");

  useApproovStatusIfNoToken = YES;
  [MiniSDKAttesterProxyController setNextAttestationDirectiveJSON:@"{\"operation\":\"fetchApproovToken\",\"response\":{\"status\":\"NO_NETWORK\"}}"];
  result = [service interceptRequest:[NSMutableURLRequest requestWithURL:[NSURL URLWithString:TargetURL()]]];
  AssertEqualIntegers(ApproovInterceptorActionProceed, result.action,
                      @"NO_NETWORK must proceed with the option on");
  AssertEqualObjects(@"NO_NETWORK", [result.request valueForHTTPHeaderField:@"Approov-Token"],
                     @"NO_NETWORK must send the status name with the option on");
}

// A mutator that returns NO on a failure status sends the request untouched: no token header and no
// trace header.
static void TestMutatorDeclineOnFailureSendsRequestUntouched(void) {
  ApproovService *service = FreshService();
  LoadProtectedDomainScenario(nil);
  InitializeService(service, nil);
  useApproovStatusIfNoToken = YES;
  ApproovMutatorBridgeSetFetchTokenHandler(^BOOL(id result, NSString *url, NSError **errorPointer) {
    (void)result;
    (void)url;
    (void)errorPointer;
    return NO;
  });
  [MiniSDKAttesterProxyController setNextAttestationDirectiveJSON:@"{\"operation\":\"fetchApproovToken\",\"response\":{\"status\":\"NO_NETWORK\",\"traceID\":\"trace-1\"}}"];

  ApproovInterceptorResult *result =
      [service interceptRequest:[NSMutableURLRequest requestWithURL:[NSURL URLWithString:TargetURL()]]];

  AssertEqualIntegers(ApproovInterceptorActionProceed, result.action, @"A declined failure must proceed");
  AssertNil([result.request valueForHTTPHeaderField:@"Approov-Token"], @"A declined failure must not get a token header");
  AssertNil([result.request valueForHTTPHeaderField:@"Approov-TraceID"], @"A declined failure must not get a trace header");
  ApproovMutatorBridgeReset();
}

// One mutator makes every decision for a request: a mutator installed while the request is processed (here
// by the token decision itself) applies only to later requests.
static void TestOneMutatorDecidesTheWholeRequest(void) {
  ApproovService *service = SecureStringPlaceholderService();
  __block NSInteger tokenDecisions = 0;
  ApproovMutatorBridgeSetFetchTokenHandler(^BOOL(id result, NSString *url, NSError **errorPointer) {
    (void)result;
    (void)url;
    (void)errorPointer;
    tokenDecisions += 1;
    // a mutator installed now that aborts every substitution
    ApproovMutatorBridgeSetHeaderSubstitutionHandler(^BOOL(id substitutionResult, NSString *header, NSError **error) {
      (void)substitutionResult;
      (void)header;
      if (error != NULL) {
        *error = [NSError errorWithDomain:@"io.approov.reactnative.tests"
                                     code:1
                                 userInfo:@{NSLocalizedDescriptionKey : @"later mutator", @"type" : @"general"}];
      }
      return NO;
    });
    return YES;
  });

  ApproovInterceptorResult *result = InterceptPlaceholderRequest(service, TargetURL());

  AssertEqualIntegers(1, tokenDecisions, @"The token decision should be made once");
  AssertEqualIntegers(ApproovInterceptorActionProceed, result.action,
                      @"A mutator installed during the request must not decide its substitutions");
  AssertEqualObjects(@"header-secret", [result.request valueForHTTPHeaderField:@"Api-Key"],
                     @"The request's own mutator should substitute the secure string");
  AssertNotNil(result.mutator, @"The result should carry the mutator of the request");

  ApproovInterceptorResult *later = InterceptPlaceholderRequest(service, TargetURL());
  AssertEqualIntegers(ApproovInterceptorActionFail, later.action,
                      @"The mutator installed meanwhile should decide the next request");
  ApproovMutatorBridgeReset();
}

// isInterceptorActive resolves YES while the NSURLSession hooks of the interceptor are in place, and NO
// when another library has replaced one of them. It only reads the hooks: it does not install them again.
static void TestIsInterceptorActiveReportsTheSessionHooks(void) {
  ApproovService *service = FreshService();
  NSDictionary *active = AwaitResolved(^(RCTPromiseResolveBlock resolve, RCTPromiseRejectBlock reject) {
    [service isInterceptorActive:resolve rejecter:reject];
  });
  AssertEqualObjects(@YES, active[@"value"], @"isInterceptorActive should resolve YES with the hooks in place");

  // replace the session creation hook, as another library would, then put it back
  Method method = class_getClassMethod(NSClassFromString(@"NSURLSession"),
                                       @selector(sessionWithConfiguration:delegate:delegateQueue:));
  IMP hook = method_getImplementation(method);
  IMP other = imp_implementationWithBlock(^NSURLSession *(id cls, NSURLSessionConfiguration *configuration,
                                                          id delegate, NSOperationQueue *queue) {
    return nil;
  });
  method_setImplementation(method, other);
  NSDictionary *replaced = AwaitResolved(^(RCTPromiseResolveBlock resolve, RCTPromiseRejectBlock reject) {
    [service isInterceptorActive:resolve rejecter:reject];
  });
  IMP afterCheck = method_getImplementation(method);
  method_setImplementation(method, hook);
  imp_removeBlock(other);
  AssertEqualObjects(@NO, replaced[@"value"], @"isInterceptorActive should resolve NO when a hook was replaced");
  AssertTrue(afterCheck == other, @"isInterceptorActive must not install the hooks again");
}

// getLastARC gives the ARC of the most recent fetch the layer made, by a direct method or for a request,
// without a fetch of its own: empty after initialization, and empty again after a fetch with no ARC.
static void TestGetLastARCReportsTheMostRecentFetch(void) {
  ApproovService *service = FreshService();
  LoadProtectedDomainScenario(nil);
  InitializeService(service, nil);

  NSDictionary *initial = AwaitResolved(^(RCTPromiseResolveBlock resolve, RCTPromiseRejectBlock reject) {
    [service getLastARC:resolve rejecter:reject];
  });
  AssertEqualObjects(@"", initial[@"value"], @"getLastARC should be empty before any fetch");

  [MiniSDKAttesterProxyController setNextAttestationDirectiveJSON:@"{\"operation\":\"fetchCustomJWT\",\"response\":{\"status\":\"REJECTED\",\"arc\":\"ARCJWT\",\"rejectionReasons\":\"policy\"}}"];
  AwaitRejected(^(RCTPromiseResolveBlock resolve, RCTPromiseRejectBlock reject) {
    [service fetchCustomJWT:@"{\"role\":\"tester\"}" resolver:resolve rejecter:reject];
  });
  NSDictionary *afterJWT = AwaitResolved(^(RCTPromiseResolveBlock resolve, RCTPromiseRejectBlock reject) {
    [service getLastARC:resolve rejecter:reject];
  });
  AssertEqualObjects(@"ARCJWT", afterJWT[@"value"], @"getLastARC should give the ARC of the custom JWT fetch");

  [MiniSDKAttesterProxyController setNextAttestationDirectiveJSON:@"{\"operation\":\"fetchApproovToken\",\"response\":{\"status\":\"NO_NETWORK\",\"arc\":\"ARCTOKEN\"}}"];
  [service interceptRequest:[NSMutableURLRequest requestWithURL:[NSURL URLWithString:TargetURL()]]];
  NSDictionary *afterRequest = AwaitResolved(^(RCTPromiseResolveBlock resolve, RCTPromiseRejectBlock reject) {
    [service getLastARC:resolve rejecter:reject];
  });
  AssertEqualObjects(@"ARCTOKEN", afterRequest[@"value"], @"getLastARC should give the ARC of the request's token fetch");

  [MiniSDKAttesterProxyController setNextAttestationDirectiveJSON:@"{\"operation\":\"fetchApproovToken\",\"response\":{\"status\":\"NO_NETWORK\",\"arc\":\"\"}}"];
  [service interceptRequest:[NSMutableURLRequest requestWithURL:[NSURL URLWithString:TargetURL()]]];
  NSDictionary *cleared = AwaitResolved(^(RCTPromiseResolveBlock resolve, RCTPromiseRejectBlock reject) {
    [service getLastARC:resolve rejecter:reject];
  });
  AssertEqualObjects(@"", cleared[@"value"], @"A fetch with no ARC should clear the last ARC");
}

// The layer makes no prefetch of its own and has no native setProceedOnNetworkFail.
static void TestLayerHasNoPrefetchOrProceedOnNetworkFail(void) {
  ApproovService *service = FreshService();
  AssertTrue(![service respondsToSelector:NSSelectorFromString(@"prefetch")],
             @"The layer must not export its own prefetch");
  AssertTrue(![service respondsToSelector:NSSelectorFromString(@"setProceedOnNetworkFail")],
             @"The layer must not export setProceedOnNetworkFail natively");
}


int main(void) {
  @autoreleasepool {
    NSArray<void (^)(void)> *tests = @[
      ^{ TestInitializeWithEmptyConfigForwardsWithoutApproov(); },
      ^{ TestInitializeWithEmptyConfigCanLaterEnableApproov(); },
      ^{ TestInitializeIgnoresSameConfig(); },
      ^{ TestInitializeRejectsDifferentConfig(); },
      ^{ TestInitializeWithValidThenEmptyConfigIgnoresEmptyConfig(); },
      ^{ TestInitializeAcceptsOptionsComment(); },
      ^{ TestInitializeIgnoresSameConfigWithOptionsComment(); },
      ^{ TestInitializeWithDifferentConfigPreservesExistingState(); },
      ^{ TestStatusMethodsDifferentiateInitializedAndEnabled(); },
      ^{ TestUninitializedServiceCallsRejectProperly(); },
      ^{ TestGetDeviceIDReturnsMiniSDKDeviceID(); },
      ^{ TestGetPinningDiagnosticsReturnsExpectedShape(); },
      ^{ TestFetchWithApproovAddsTokenTraceAndSubstitutions(); },
      ^{ TestFetchWithApproovLeavesHeaderPlaceholderWhenSecureStringResolvesEmpty(); },
      ^{ TestFetchWithApproovLeavesQueryPlaceholderWhenSecureStringResolvesEmpty(); },
      ^{ TestExcludedProtectedURLLeavesRequestUnmodified(); },
      ^{ TestDirectPinningAllowsValidPins(); },
      ^{ TestDirectPinningBlocksInvalidPins(); },
      ^{ TestPinningMutatorSkipBypassesPinCheck(); },
      ^{ TestPinningMutatorConsultedWhenItKeepsPinning(); },
      ^{ TestFetchWithApproovAllowsValidPins(); },
      ^{ TestFetchWithApproovRejectsInvalidPins(); },
      ^{ TestExcludedProtectedURLUsesPinningOnlyWithoutTokenTraceOrSigning(); },
      ^{ TestExcludedProtectedURLStillExercisesPinning(); },
      ^{ TestUnprotectedDomainsAreUnaffectedByPinningFailures(); },
      ^{ TestDynamicPinningUpdateChangesTrustDecisionEndToEnd(); },
      ^{ TestPinsAreLookedUpByNormalisedHost(); },
      ^{ TestFetchTokenReturnsSignedTokenWithExpectedClaims(); },
      ^{ TestFetchSecureStringReturnsConfiguredValue(); },
      ^{ TestFetchSecureStringWithUnknownKeyResolvesNil(); },
      ^{ TestFetchSecureStringWithInvalidKeyRejects(); },
      ^{ TestFetchSecureStringWithOverlongKeyRejects(); },
      ^{ TestFetchSecureStringWithNilKeyRejects(); },
      ^{ TestFetchWithApproovSubstitutesShortAndLongSecureStringValues(); },
      ^{ TestFetchCustomJWTUseMiniSDK(); },
      ^{ TestFetchCustomJWTSupportsEighteenKilobytePayload(); },
      ^{ TestFetchCustomJWTWithMalformedPayloadRejects(); },
      ^{ TestFetchCustomJWTRejectsWhenApproovServiceIsDisabled(); },
      ^{ TestFetchCustomJWTRejectsOnAttestationRejection(); },
      ^{ TestFetchCustomJWTRejectsOnNetworkFailure(); },
      ^{ TestFetchWithApproovRejectsInvalidMethods(); },
      ^{ TestFetchWithApproovRejectsInvalidHeaders(); },
      ^{ TestFetchWithApproovRejectsInvalidHeaderNames(); },
      ^{ TestFetchWithApproovRejectsInvalidHeaderValues(); },
      ^{ TestFetchWithApproovRejectsInvalidBodies(); },
      ^{ TestFetchWithApproovAcceptsValidRequests(); },
      ^{ TestFetchWithApproovUsesDefaultHeaders(); },
      ^{ TestFetchWithApproovUsesCustomHeaders(); },
      ^{ TestFetchWithApproovCanDisableTraceID(); },
      ^{ TestRemoveSubstitutionHeaderRevertsBehavior(); },
      ^{ TestRemoveSubstitutionQueryParamRevertsBehavior(); },
      ^{ TestRemoveExclusionURLRegexRevertsBehavior(); },
      ^{ TestFetchWithApproovInjectsStatusWhenNoToken(); },
      ^{ TestNoApproovServiceSendsEmptyTokenAndTraceHeaders(); },
      ^{ TestFetchWithApproovInjectsStatusWithCustomMutator(); },
      ^{ TestSetDataHashInTokenDirect(); },
      ^{ TestSetDataHashInTokenEmptyClearsPayClaim(); },
      ^{ TestSetDataHashInTokenNilClearsPayClaim(); },
      ^{ TestSetBindingHeaderMissing(); },
      ^{ TestSetBindingHeaderEmpty(); },
      ^{ TestInterceptRequestFailsOnBadURL(); },
      ^{ TestInterceptRequestForwardsLocalhost(); },
      ^{ TestInterceptRequestForwardsDevelopmentHostsInDebug(); },
      ^{ TestInterceptRequestForwardsWhenUninitialized(); },
      ^{ TestInterceptRequestAddsTokenTrace(); },
      ^{ TestInterceptRequestOnMainThreadSkipsApproovProcessing(); },
      ^{ TestMainThreadTaskReachesMutatorWithoutToken(); },
      ^{ TestInterceptRequestSuccessWithEmptyTokenOmitsEmptyHeaders(); },
      ^{ TestInterceptRequestDefaultMutatorFailsClosedOnMitm(); },
      ^{ TestInterceptRequestCanProceedOnMitmWithStatusHeader(); },
      ^{ TestInterceptRequestRetriesOnNetworkFailure(); },
      ^{ TestInterceptRequestDefaultsNoApproovServiceToProceed(); },
      ^{ TestInterceptRequestHonorsCustomNoApproovServiceBlocks(); },
      ^{ TestPartialCallerDelegateDoesNotStallTask(); },
      ^{ TestFailedTaskWithSubstitutedQueryLogsNoQuery(); },
      ^{ TestExpoFetchSessionDelegateIsInterceptedByDefault(); },
      ^{ TestRedirectWithAppendedValueDoesNotCarryTheSecret(); },
      ^{ TestReusedCurrentRequestDoesNotCarryCredentialsToAnotherHost(); },
      ^{ TestRedirectRecordHoldsNoSecrets(); },
      ^{ TestRedirectUndoesASecretContainingCommas(); },
      ^{ TestRedirectWithoutRecordDropsApproovTokenAndTrace(); },
      ^{ TestRedirectThatFailsProcessingFailsWithTheApproovError(); },
      ^{ TestRedirectAbortLogsNoMutatorErrorText(); },
      ^{ TestEmptyOrNilHeaderNamesKeepRequestsWorking(); },
      ^{ TestRedirectIsDecidedByTheRequestsMutator(); },
      ^{ TestUndoDropsTheMutatorRecord(); },
      ^{ TestRedirectTargetQueryIsNotLookedUp(); },
      ^{ TestPinningHookOriginIsNormalised(); },
      ^{ TestRedirectToUnprotectedHostStripsApproovState(); },
      ^{ TestRedirect303ToSameURLIsReprocessedAsGet(); },
      ^{ TestRedirectFromUnprotectedToProtectedAddsToken(); },
      ^{ TestRedirectOffersReprocessedRequestToCallerDelegate(); },
      ^{ TestRedirectRetargetedByCallerDelegateIsProcessedForItsChoice(); },
      ^{ TestRedirectRefusedByCallerDelegateIsNotFollowed(); },
      ^{ TestLogMessageDoesNotCrashAtAnyLevel(); },
      ^{ TestInitializeFailureRejectsAndKeepsLayerUninitialized(); },
      ^{ TestInitializeTreatsFalseNilErrorAsAlreadyInitialized(); },
      ^{ TestInitializeRejectsNativeDifferentConfigurationError(); },
      ^{ TestInitializeWithEmptyConfigThenSdkFailurePreservesBootstrapState(); },
      ^{ TestInitializeWithSameConfigResetsRuntimeConfiguration(); },
      ^{ TestInitializeResetsServiceMutatorOnReinitialization(); },
      ^{ TestSetTokenHeaderTreatsNilPrefixAsEmptyString(); },
      ^{ TestSetServiceMutatorTypeValidatesMask(); },
      ^{ TestSetServiceMutatorTypeMapsSignatureMode(); },
      ^{ TestGetServerAdjustedCurrentTimeMS(); },
      ^{ TestFetchWithApproovRejectsNonHTTPURLs(); },
      ^{ TestMockStatusCompletionHandlersFire(); },
      ^{ TestMockErrorCompletionHandlersFire(); },
      ^{ TestMockUploadCompletionHandlersFire(); },
      ^{ TestReactFetchStyleDataTaskWithURLReturnsSyntheticResponse(); },
      ^{ TestReactFetchStylePoorNetworkReturnsSyntheticResponseWithoutRecursion(); },
      ^{ TestNSURLSessionExposesStatusHeaderWhenTokenMissingAndAllowed(); },
      ^{ TestInterceptRequestSkipsMaskedNoApproovServiceHeaderSubstitution(); },
      ^{ TestSecureStringsNotSubstitutedOnHTTP(); },
      ^{ TestSecureStringsNotSubstitutedOnBadURLUnderProceedingMutators(); },
      ^{ TestBadURLOrHTTPRequestThatProceedsGoesOutAsWritten(); },
      ^{ TestFailureOnHostNotAddedSendsRequestUntouched(); },
      ^{ TestAppMutatorMayAbortHostNotAdded(); },
      ^{ TestSecretsOnlyAPIGetsSecureStringsWithoutTokenOrTrace(); },
      ^{ TestSecretsOnlyAPIOverHTTPKeepsPlaceholders(); },
      ^{ TestSecureStringFailureSendsStatusName(); },
      ^{ TestValueTheSdkRefusesIsLeftAsWritten(); },
      ^{ TestCustomMutatorMayAbortSecureStringSubstitution(); },
      ^{ TestSecureStringsSubstitutedOnlyWhenCarriedUnchanged(); },
      ^{ TestTokenLogURLHasNoUserInfoQueryOrFragment(); },
      ^{ TestFailureTokenHeaderHoldsEmptyTokenOrStatusName(); },
      ^{ TestDefaultTokenDecisionsOnFailure(); },
      ^{ TestMutatorDeclineOnFailureSendsRequestUntouched(); },
      ^{ TestOneMutatorDecidesTheWholeRequest(); },
      ^{ TestGetLastARCReportsTheMostRecentFetch(); },
      ^{ TestIsInterceptorActiveReportsTheSessionHooks(); },
      ^{ TestLayerHasNoPrefetchOrProceedOnNetworkFail(); },

    ];

    // Approov skips token fetches on the main thread, so the tests run on a worker
    // thread, as real protected requests do. The main thread keeps servicing its run
    // loop so a test can dispatch a block onto it. The flag is atomic: the release store and
    // acquire load also make the test thread's gFailureCount visible to the main thread.
    static atomic_bool testsDone = false;
    NSThread *testThread = [[NSThread alloc] initWithBlock:^{
      @autoreleasepool {
        for (void (^testBlock)(void) in tests) {
          testBlock();
        }
      }
      atomic_store_explicit(&testsDone, true, memory_order_release);
    }];
    testThread.stackSize = 8 * 1024 * 1024;
    [testThread start];
    while (!atomic_load_explicit(&testsDone, memory_order_acquire)) {
      [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
                               beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    }

    if (gFailureCount > 0) {
      NSLog(@"%lu iOS native mini-sdk test(s) failed", (unsigned long)gFailureCount);
      return 1;
    }

    NSLog(@"All iOS native mini-sdk tests passed");
    return 0;
  }
}

#endif // APPROOV_MINI_SDK_HELPERS_ONLY
