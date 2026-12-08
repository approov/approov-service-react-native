// Mini-SDK tests that link the Objective-C service with the REAL Swift bridge
// (ios/ApproovServiceMutatorBridge.swift), PolicyMutator, the standard decisions and
// the default message signer. ApproovNativeMiniSDKTests.m uses a stub of the bridge
// and cannot show that these parts work together.
//
// ApproovNativeMiniSDKRealBridgeTestsCombined.m includes this file after the helpers
// of ApproovNativeMiniSDKTests.m (Fail, AssertTrue, TargetURL, FreshService,
// LoadProtectedDomainScenario, InitializeService, AwaitResolved, ...).

#import <Foundation/Foundation.h>
#import <stdatomic.h>

#import "Approov.h"
#import "MiniSDKTestSupport.h"
#import "approov_service_react_native-Swift.h"
#import "ios/ApproovService.h"

// A service initialized for the protected domain. Initialization also installs the
// default mutator in the real bridge.
static ApproovService *InitializedService(void) {
  ApproovService *service = FreshService();
  LoadProtectedDomainScenario(nil);
  InitializeService(service, nil);
  return service;
}

// Installs a mutator through the JavaScript entry point, which calls the real bridge.
static void InstallMutator(ApproovService *service, double mask, BOOL sign, NSString *signatureMode) {
  AwaitResolved(^(RCTPromiseResolveBlock resolve, RCTPromiseRejectBlock reject) {
    [service setServiceMutatorType:mask sign:sign signatureMode:signatureMode resolver:resolve rejecter:reject];
  });
}

// Makes the next token fetch of the mini-SDK give the status.
static void SetNextTokenFetchStatus(NSString *status) {
  [MiniSDKAttesterProxyController setNextAttestationDirectiveJSON:
      [NSString stringWithFormat:@"{\"operation\":\"fetchApproovToken\",\"response\":{\"status\":\"%@\"}}", status]];
}

// Calls the processed request callback of a mutator, as fetchWithApproov and the
// session interceptor do after interceptRequest:. Returns the request to send.
static NSURLRequest *ProcessLikeCaller(ApproovInterceptorResult *result, ApproovMutatorSnapshot *mutator,
                                       NSString *context) {
  NSMutableURLRequest *finalRequest = [result.request mutableCopy];
  NSError *error = nil;
  BOOL succeeded = [[ApproovServiceMutatorBridge shared] processRequest:finalRequest
                                                            tokenHeader:[ApproovService sharedTokenHeader]
                                                          traceIDHeader:[ApproovService sharedTraceIDHeader]
                                                                mutator:mutator
                                                           errorPointer:&error];
  AssertTrue(succeeded, [NSString stringWithFormat:@"%@: processRequest should succeed (error %@)", context,
                                                   error.localizedDescription]);
  return finalRequest;
}

// Whether the mini-SDK gives an install signature that the signer can decode: base64
// of an ASN.1 DER sequence.
static BOOL MiniSDKGivesInstallSignature(void) {
  NSString *signature = [ApproovService getInstallMessageSignature:@"probe"];
  NSData *der = (signature != nil) ? [[NSData alloc] initWithBase64EncodedString:signature options:0] : nil;
  return (der.length > 2) && (((const uint8_t *)der.bytes)[0] == 0x30);
}

// Whether the mini-SDK gives an account signature in base64.
static BOOL MiniSDKGivesAccountSignature(void) {
  NSString *signature = [ApproovService getAccountMessageSignature:@"probe"];
  NSData *data = (signature != nil) ? [[NSData alloc] initWithBase64EncodedString:signature options:0] : nil;
  return data.length > 0;
}

// Checks that the request has the signature headers of the real signer for one signature
// identifier. If the mini-SDK gives no such signature, the signer sends the request unsigned,
// so the request must have no signature headers.
static void AssertSignedIfAvailable(NSURLRequest *request, NSString *sigId, BOOL available, NSString *context) {
  NSString *signature = [request valueForHTTPHeaderField:@"Signature"];
  NSString *input = [request valueForHTTPHeaderField:@"Signature-Input"];
  if (!available) {
    NSLog(@"NOTE: %@: the mini-SDK gives no %@ signature, so the test checks the unsigned request", context, sigId);
    AssertNil(signature, [context stringByAppendingString:@": with no signature from the SDK the request must be unsigned"]);
    AssertNil(input, [context stringByAppendingString:@": with no signature from the SDK the request must have no Signature-Input"]);
    return;
  }
  NSString *signaturePrefix = [sigId stringByAppendingString:@"=:"];
  NSString *inputPrefix = [sigId stringByAppendingString:@"=("];
  AssertTrue([signature hasPrefix:signaturePrefix],
             [NSString stringWithFormat:@"%@: the Signature header should start with %@ (got %@)", context,
                                        signaturePrefix, signature]);
  AssertTrue([input hasPrefix:inputPrefix],
             [NSString stringWithFormat:@"%@: the Signature-Input header should start with %@ (got %@)", context,
                                        inputPrefix, input]);
  AssertTrue([input containsString:@"\"@method\""],
             [NSString stringWithFormat:@"%@: the signature should cover the method (got %@)", context, input]);
  AssertTrue([input containsString:@"\"approov-token\""],
             [NSString stringWithFormat:@"%@: the signature should cover the token header (got %@)", context, input]);
}

static void AssertUnsigned(NSURLRequest *request, NSString *context) {
  AssertNil([request valueForHTTPHeaderField:@"Signature"],
            [context stringByAppendingString:@": the request must have no Signature header"]);
  AssertNil([request valueForHTTPHeaderField:@"Signature-Input"],
            [context stringByAppendingString:@": the request must have no Signature-Input header"]);
}

// setServiceMutatorType with every bit (ALWAYS_PROCEED) and signing installs the real
// PolicyMutator. A REJECTED token fetch to the protected domain proceeds with the status in
// the token header. The real default signer then signs the processed request.
static void TestRealBridgeAlwaysProceedSignsRejectedRequest(void) {
  ApproovService *service = InitializedService();
  ApproovServiceMutatorBridge *bridge = [ApproovServiceMutatorBridge shared];
  AssertTrue(bridge.isDefaultMutator, @"initialize should install the default mutator");

  InstallMutator(service, 2047.0, YES, @"install");
  AssertTrue(!bridge.isDefaultMutator, @"setServiceMutatorType should install a PolicyMutator in the bridge");
  AssertEqualObjects(@"PolicyMutator{proceedMask=2047, sign=true}", [bridge mutatorSnapshot].description,
                     @"the bridge should hold a PolicyMutator with the mask and the sign flag of the call");

  useApproovStatusIfNoToken = YES;
  SetNextTokenFetchStatus(@"REJECTED");
  NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:TargetURL()]];
  ApproovInterceptorResult *result = [service interceptRequest:request];

  AssertEqualIntegers(ApproovInterceptorActionProceed, result.action, @"ALWAYS_PROCEED should let REJECTED proceed");
  AssertEqualObjects(@"REJECTED", [result.request valueForHTTPHeaderField:@"Approov-Token"],
                     @"the token header should hold the status name");
  NSURLRequest *processed = ProcessLikeCaller(result, result.mutator, @"REJECTED under ALWAYS_PROCEED");
  AssertSignedIfAvailable(processed, @"install", MiniSDKGivesInstallSignature(), @"REJECTED under ALWAYS_PROCEED");
}

// The default mutator (mask -1) fails a REJECTED request with a permanent error and asks for a
// retry on NO_NETWORK. The Swift errors reach the service through the real bridge as NSErrors,
// and their type selects the action.
static void TestRealBridgeDefaultMutatorErrorsSelectTheAction(void) {
  ApproovService *service = InitializedService();
  ApproovServiceMutatorBridge *bridge = [ApproovServiceMutatorBridge shared];
  InstallMutator(service, 2047.0, YES, @"install");
  InstallMutator(service, -1.0, YES, @"install");
  AssertTrue(bridge.isDefaultMutator, @"mask -1 should restore the default mutator");
  AssertEqualObjects(@"ApproovServiceMutator.DEFAULT", [bridge mutatorSnapshot].description,
                     @"the bridge should hold the default mutator");

  NSURL *url = [NSURL URLWithString:TargetURL()];
  SetNextTokenFetchStatus(@"REJECTED");
  ApproovInterceptorResult *rejected = [service interceptRequest:[NSMutableURLRequest requestWithURL:url]];
  AssertEqualIntegers(ApproovInterceptorActionFail, rejected.action, @"the default mutator should fail REJECTED");
  AssertTrue([rejected.message hasPrefix:@"Approov permanent error: Approov token fetch for "],
             [NSString stringWithFormat:@"REJECTED should fail with the permanent error of the default mutator (got %@)",
                                        rejected.message]);
  NSString *rejectedName = [Approov stringFromApproovTokenFetchStatus:ApproovTokenFetchStatusRejected];
  AssertTrue([rejected.message hasSuffix:rejectedName],
             [NSString stringWithFormat:@"the error should name the status %@ (got %@)", rejectedName, rejected.message]);

  SetNextTokenFetchStatus(@"NO_NETWORK");
  ApproovInterceptorResult *noNetwork = [service interceptRequest:[NSMutableURLRequest requestWithURL:url]];
  AssertEqualIntegers(ApproovInterceptorActionRetry, noNetwork.action,
                      @"the default mutator should ask for a retry on NO_NETWORK");
  AssertTrue([noNetwork.message hasPrefix:@"Approov networking error: "],
             [NSString stringWithFormat:@"NO_NETWORK should give the networking error of the default mutator (got %@)",
                                        noNetwork.message]);
}

// The default mutator lets NO_APPROOV_SERVICE proceed with an empty token header, and it
// never signs the processed request.
static void TestRealBridgeDefaultMutatorProceedsOnNoApproovServiceUnsigned(void) {
  ApproovService *service = InitializedService();
  [MiniSDKAttesterProxyController setNextAttestationDirectiveJSON:@"{\"operation\":\"fetchApproovToken\",\"response\":{\"status\":\"NO_APPROOV_SERVICE\",\"token\":\"\",\"traceID\":\"\"}}"];

  NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:TargetURL()]];
  ApproovInterceptorResult *result = [service interceptRequest:request];

  AssertEqualIntegers(ApproovInterceptorActionProceed, result.action,
                      @"the default mutator should let NO_APPROOV_SERVICE proceed");
  AssertEqualObjects(@"", [result.request valueForHTTPHeaderField:@"Approov-Token"],
                     @"NO_APPROOV_SERVICE should send an empty token header");
  NSURLRequest *processed = ProcessLikeCaller(result, result.mutator, @"NO_APPROOV_SERVICE");
  AssertEqualObjects(result.request.allHTTPHeaderFields, processed.allHTTPHeaderFields,
                     @"the default mutator should not change the processed request");
  AssertUnsigned(processed, @"NO_APPROOV_SERVICE under the default mutator");
}

// A PolicyMutator lets a failure status proceed only if its bit is in the mask. A status
// with no bit fails with a permanent error, also a network status that the default mutator
// would retry.
static void TestRealBridgePolicyMaskProceedsOnlyOnItsBits(void) {
  ApproovService *service = InitializedService();
  InstallMutator(service, 32.0, NO, @"install");  // BIT_REJECTED (1 << 5)
  useApproovStatusIfNoToken = YES;
  NSURL *url = [NSURL URLWithString:TargetURL()];

  SetNextTokenFetchStatus(@"REJECTED");
  ApproovInterceptorResult *rejected = [service interceptRequest:[NSMutableURLRequest requestWithURL:url]];
  AssertEqualIntegers(ApproovInterceptorActionProceed, rejected.action, @"the REJECTED bit should let REJECTED proceed");
  AssertEqualObjects(@"REJECTED", [rejected.request valueForHTTPHeaderField:@"Approov-Token"],
                     @"the token header should hold the status name");
  AssertUnsigned(ProcessLikeCaller(rejected, rejected.mutator, @"REJECTED under mask 32"),
                 @"a PolicyMutator with no signing");

  SetNextTokenFetchStatus(@"NO_NETWORK");
  ApproovInterceptorResult *noNetwork = [service interceptRequest:[NSMutableURLRequest requestWithURL:url]];
  AssertEqualIntegers(ApproovInterceptorActionFail, noNetwork.action,
                      @"a status with no bit in the mask should fail, not retry");
  AssertTrue([noNetwork.message hasPrefix:@"Approov permanent error: PolicyMutator blocked: "],
             [NSString stringWithFormat:@"the failure should carry the PolicyMutator error (got %@)", noNetwork.message]);
}

// ALWAYS_PROCEED lets a BAD_URL https request or an http request proceed. The request goes
// out exactly as the app wrote it, also after processRequest with signing installed. It has
// no token header, so the real signer adds no signature.
static void TestRealBridgeBadURLUnderAlwaysProceedGoesOutAsWritten(void) {
  NSArray<NSString *> *urls = @[
    [NSString stringWithFormat:@"http://%@/", TargetHost()],
    TargetURL()
  ];
  for (NSString *url in urls) {
    ApproovService *service = InitializedService();
    InstallMutator(service, 2047.0, YES, @"install");
    useApproovStatusIfNoToken = YES;
    [MiniSDKAttesterProxyController setNextAttestationDirectiveJSON:@"{\"operation\":\"fetchApproovToken\",\"response\":{\"status\":\"BAD_URL\",\"token\":\"\",\"traceID\":\"trace-1\"}}"];

    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:url]];
    [request setValue:@"mine" forHTTPHeaderField:@"X-App"];
    NSDictionary<NSString *, NSString *> *appHeaders = [request.allHTTPHeaderFields copy];
    ApproovInterceptorResult *result = [service interceptRequest:request];

    NSString *context = [NSString stringWithFormat:@"BAD_URL under ALWAYS_PROCEED, %@", url];
    AssertEqualIntegers(ApproovInterceptorActionProceed, result.action,
                        [context stringByAppendingString:@": the request should proceed"]);
    NSURLRequest *processed = ProcessLikeCaller(result, result.mutator, context);
    AssertEqualObjects(url, processed.URL.absoluteString,
                       [context stringByAppendingString:@": the URL must be as the app wrote it"]);
    AssertEqualObjects(appHeaders, processed.allHTTPHeaderFields,
                       [context stringByAppendingString:@": the headers must be as the app wrote them"]);
    AssertUnsigned(processed, context);
  }
}

// A token fetch failure for a host that is not an Approov API domain sends the request
// untouched under the standard decisions. The real bridge tells its standard decisions apart
// from an error of the app's own mutator and ignores them.
static void TestRealBridgeFailureOnHostNotAddedSendsRequestUntouched(void) {
  NSArray<NSString *> *statuses = @[ @"NO_NETWORK", @"REJECTED" ];
  const double masks[] = {-1.0, 0.0};
  for (size_t i = 0; i < sizeof(masks) / sizeof(masks[0]); i++) {
    for (NSString *status in statuses) {
      ApproovService *service = InitializedService();
      InstallMutator(service, masks[i], YES, @"install");
      useApproovStatusIfNoToken = YES;
      SetNextTokenFetchStatus(status);

      NSString *url = [UnprotectedURL() stringByAppendingString:@"/other"];
      NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:url]];
      ApproovInterceptorResult *result = [service interceptRequest:request];

      NSString *context = [NSString stringWithFormat:@"host not added, mask %g, %@", masks[i], status];
      AssertEqualIntegers(ApproovInterceptorActionProceed, result.action,
                          [context stringByAppendingString:@": the request must not be aborted"]);
      NSURLRequest *processed = ProcessLikeCaller(result, result.mutator, context);
      AssertNil([processed valueForHTTPHeaderField:@"Approov-Token"],
                [context stringByAppendingString:@": the request must not get a token header"]);
      AssertNil([processed valueForHTTPHeaderField:@"Approov-TraceID"],
                [context stringByAppendingString:@": the request must not get a trace header"]);
      AssertEqualObjects(url, processed.URL.absoluteString,
                         [context stringByAppendingString:@": the request must keep its URL"]);
      AssertUnsigned(processed, context);
    }
  }
}

// The mutator snapshot of a request makes its decisions, also after the app installs another
// mutator. The real bridge keeps an earlier snapshot by its identifier, for a redirect.
static void TestRealBridgeRequestSnapshotDecidesAfterMutatorChange(void) {
  ApproovService *service = InitializedService();
  ApproovServiceMutatorBridge *bridge = [ApproovServiceMutatorBridge shared];
  InstallMutator(service, 2047.0, NO, @"install");
  ApproovMutatorSnapshot *proceeding = [bridge mutatorSnapshot];
  AssertTrue([bridge mutatorSnapshotWithIdentifier:proceeding.identifier] == proceeding,
             @"the bridge should find the snapshot by its identifier");

  InstallMutator(service, -1.0, NO, @"install");
  ApproovMutatorSnapshot *standard = [bridge mutatorSnapshot];
  AssertTrue(standard.identifier > proceeding.identifier, @"a new mutator should get a new snapshot identifier");
  AssertTrue([bridge mutatorSnapshotWithIdentifier:proceeding.identifier] == proceeding,
             @"the bridge should still find the earlier snapshot by its identifier");

  useApproovStatusIfNoToken = YES;
  NSURL *url = [NSURL URLWithString:TargetURL()];
  SetNextTokenFetchStatus(@"REJECTED");
  ApproovInterceptorResult *withSnapshot =
      [service interceptRequest:[NSMutableURLRequest requestWithURL:url] mutator:proceeding];
  AssertEqualIntegers(ApproovInterceptorActionProceed, withSnapshot.action,
                      @"the snapshot of the request should decide, not the mutator installed later");
  AssertEqualObjects(@"REJECTED", [withSnapshot.request valueForHTTPHeaderField:@"Approov-Token"],
                     @"the token header should hold the status name");

  SetNextTokenFetchStatus(@"REJECTED");
  ApproovInterceptorResult *withActive = [service interceptRequest:[NSMutableURLRequest requestWithURL:url]];
  AssertEqualIntegers(ApproovInterceptorActionFail, withActive.action,
                      @"a new request should be decided by the installed default mutator");
  AssertTrue(withActive.mutator == standard, @"a new request should carry the snapshot of the installed mutator");
}

// The processed request callback uses the mutator of the request. A signing PolicyMutator
// signs a request that it intercepted, also if the default mutator replaces it before the
// callback. The installed default mutator does not sign the same request.
static void TestRealBridgeProcessedRequestIsSignedByTheRequestsMutator(void) {
  ApproovService *service = InitializedService();
  InstallMutator(service, 2047.0, YES, @"install");

  NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:TargetURL()]];
  ApproovInterceptorResult *result = [service interceptRequest:request];
  AssertEqualIntegers(ApproovInterceptorActionProceed, result.action, @"a token fetch success should proceed");
  NSString *token = [result.request valueForHTTPHeaderField:@"Approov-Token"];
  AssertTrue(token.length > 0, @"a token fetch success should add the token header");

  InstallMutator(service, -1.0, YES, @"install");
  NSURLRequest *withSnapshot = ProcessLikeCaller(result, result.mutator, @"the request's mutator");
  AssertSignedIfAvailable(withSnapshot, @"install", MiniSDKGivesInstallSignature(), @"the request's mutator");
  AssertUnsigned(ProcessLikeCaller(result, nil, @"the installed default mutator"),
                 @"the installed default mutator");
}

// The signer signs only a request that carries a token. processRequest adds no signature to a
// request with no token header or an empty one, also with signing installed.
static void TestRealBridgeProcessRequestWithoutTokenAddsNoSignature(void) {
  ApproovService *service = InitializedService();
  InstallMutator(service, 2047.0, YES, @"install");
  ApproovServiceMutatorBridge *bridge = [ApproovServiceMutatorBridge shared];
  ApproovMutatorSnapshot *snapshot = [bridge mutatorSnapshot];

  for (id tokenValue in @[ [NSNull null], @"" ]) {
    BOOL hasTokenHeader = [tokenValue isKindOfClass:[NSString class]];
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:TargetURL()]];
    [request setValue:@"mine" forHTTPHeaderField:@"X-App"];
    if (hasTokenHeader)
      [request setValue:tokenValue forHTTPHeaderField:@"Approov-Token"];
    NSDictionary<NSString *, NSString *> *appHeaders = [request.allHTTPHeaderFields copy];

    NSString *context = hasTokenHeader ? @"empty token header" : @"no token header";
    NSError *error = nil;
    BOOL succeeded = [bridge processRequest:request
                                tokenHeader:@"Approov-Token"
                              traceIDHeader:@"Approov-TraceID"
                                    mutator:snapshot
                               errorPointer:&error];
    AssertTrue(succeeded, [NSString stringWithFormat:@"%@: processRequest should succeed (error %@)", context,
                                                     error.localizedDescription]);
    AssertEqualObjects(appHeaders, request.allHTTPHeaderFields,
                       [context stringByAppendingString:@": the headers must be as the app wrote them"]);
    AssertUnsigned(request, context);
  }
}

// The account signature mode reaches the real signer: the signer uses only the account
// signature.
static void TestRealBridgeAccountSignatureModeSignsWithAccountSignature(void) {
  ApproovService *service = InitializedService();
  InstallMutator(service, 2047.0, YES, @"account");

  NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:TargetURL()]];
  ApproovInterceptorResult *result = [service interceptRequest:request];
  AssertEqualIntegers(ApproovInterceptorActionProceed, result.action, @"a token fetch success should proceed");
  NSURLRequest *processed = ProcessLikeCaller(result, result.mutator, @"account signature mode");
  AssertSignedIfAvailable(processed, @"account", MiniSDKGivesAccountSignature(), @"account signature mode");
  AssertTrue(![[processed valueForHTTPHeaderField:@"Signature"] containsString:@"install="],
             @"the account signature mode must not add the install signature");
}

int main(void) {
  @autoreleasepool {
    NSArray<void (^)(void)> *tests = @[
      ^{ TestRealBridgeAlwaysProceedSignsRejectedRequest(); },
      ^{ TestRealBridgeDefaultMutatorErrorsSelectTheAction(); },
      ^{ TestRealBridgeDefaultMutatorProceedsOnNoApproovServiceUnsigned(); },
      ^{ TestRealBridgePolicyMaskProceedsOnlyOnItsBits(); },
      ^{ TestRealBridgeBadURLUnderAlwaysProceedGoesOutAsWritten(); },
      ^{ TestRealBridgeFailureOnHostNotAddedSendsRequestUntouched(); },
      ^{ TestRealBridgeRequestSnapshotDecidesAfterMutatorChange(); },
      ^{ TestRealBridgeProcessedRequestIsSignedByTheRequestsMutator(); },
      ^{ TestRealBridgeProcessRequestWithoutTokenAddsNoSignature(); },
      ^{ TestRealBridgeAccountSignatureModeSignsWithAccountSignature(); },
    ];

    // Approov skips token fetches on the main thread, so the tests run on a worker
    // thread, as real protected requests do. The main thread keeps servicing its run
    // loop. The flag is atomic: the release store and acquire load also make the test
    // thread's gFailureCount visible to the main thread.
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
      NSLog(@"%lu iOS native mini-sdk real bridge test(s) failed", (unsigned long)gFailureCount);
      return 1;
    }

    NSLog(@"All iOS native mini-sdk real bridge tests passed");
    return 0;
  }
}
