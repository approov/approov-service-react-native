/*
 * MIT License
 *
 * Copyright (c) 2016-present, CriticalBlue Ltd.
 *
 * Permission is hereby granted, free of charge, to any person obtaining a copy
 * of this software and associated documentation files (the "Software"), to deal
 * in the Software without restriction, including without limitation the rights
 * to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
 * copies of the Software, and to permit persons to whom the Software is
 * furnished to do so, subject to the following conditions:
 *
 * The above copyright notice and this permission notice shall be included in
 * all copies or substantial portions of the Software.
 *
 * THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
 * IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
 * FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
 * AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
 * LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
 * OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
 * SOFTWARE.
 */

#import "ApproovService.h"
#import "Approov/Approov.h"
#import "ApproovPinningDelegate.h"
#import "ApproovProps.h"
#import "ApproovRCTInterceptor.h"
#import "ApproovUtils.h"
#if SWIFT_PACKAGE
@import approov_service_react_native;
#elif __has_include(                                                             \
    <approov_service_react_native/approov_service_react_native-Swift.h>)
#import <approov_service_react_native/approov_service_react_native-Swift.h>
#else
#import "approov_service_react_native-Swift.h"
#endif
#import <CommonCrypto/CommonCrypto.h>

// Results generated as a result of a networking interception
@implementation ApproovInterceptorResult

/**
 * Initiatizes an interceptor result.
 *
 * @param request the updated request
 * @param action the recommended action
 * @param message the result message
 */
- (instancetype)initWithRequest:(NSURLRequest *)request
                     withAction:(ApproovInterceptorAction)action
                    withMessage:(NSString *)message {
  self = [super init];
  if (self) {
    _request = request;
    _action = action;
    _message = message;
  }
  return self;
}

/**
 * Creates an interceptor result.
 *
 * @param request the updated request
 * @param action the recommended action
 * @param message the result message
 */
+ (instancetype)createWithRequest:(NSURLRequest *)request
                       withAction:(ApproovInterceptorAction)action
                      withMessage:(NSString *)message {
  return [[self alloc] initWithRequest:request
                            withAction:action
                           withMessage:message];
}

@end

// ApproovService wraps the underlying Approov SDK, provides network
// interceptors and bridges calls from Javascript
@implementation ApproovService

// provide the name of the module that will be visible to Javascript
RCT_EXPORT_MODULE(ApproovService);

// name of resource and extension holding the optional Approov SDK configuration
static NSString *const ConfigResource = @"approov";
static NSString *const ConfigExtension = @"config";

// lock object used during initialization
static id initializerLock = nil;

// lock guarding the mutable runtime-configuration fields (token/trace/prefix headers,
// binding header, substitution + exclusion collections). A dedicated stable object is
// used instead of @synchronized on the field values themselves, which would change the
// monitor whenever a field is reassigned and break mutual exclusion.
static id configLock = nil;

// keeps track of whether Approov is initialized
static BOOL isInitialized = NO;

// lock guarding lastARC
static id lastARCLock = nil;

// the ARC of the most recent token, secure string or custom JWT fetch made by this
// layer, for a request or by a direct method, or an empty string if there is none
static NSString *lastARC = @"";

/**
 * Records the ARC of a fetch result as the most recent one. An empty or missing ARC
 * clears the previous value, as the ARC belongs to the last fetch.
 *
 * @param result is the fetch result
 */
static void ApproovRecordLastARC(ApproovTokenFetchResult *result) {
  NSString *arc = result.ARC ?: @"";
  @synchronized(lastARCLock) {
    lastARC = [arc copy];
  }
}

// the current shared ApproovService instance
static ApproovService *sharedApproovService = nil;

// original config string used during initialization
static NSString *initialConfigString = nil;

static BOOL ApproovIsEnabled(void) {
  // Read under initializerLock so the request path never observes a torn/partial
  // state while a re-initialization is committing the config under the same lock.
  @synchronized(initializerLock) {
    return isInitialized && initialConfigString != nil &&
           [initialConfigString length] != 0;
  }
}

// YES if the status should be used as the token header value if the token is
// empty
static BOOL useApproovStatusIfNoToken = NO;

// YES if no logging should be output on unknown (or excluded) URLs
static BOOL suppressLoggingUnknownURL = NO;

// header that will be added to Approov enabled requests
static NSString *approovTokenHeader = @"Approov-Token";

// default header that will carry any optional Approov TraceID debug value from
// the SDK
static NSString *approovTraceIDHeader = @"Approov-TraceID";

// any prefix to be added before the Approov token, such as "Bearer "
static NSString *approovTokenPrefix = @"";

// any header to be used for binding in Approov tokens or empty string if not
// set
static NSString *bindingHeader = @"";

// token header, prefix and binding header applied from approov.plist at launch, or nil.
// initialize() resets the runtime configuration to these instead of the built-in defaults, so
// configuration from the bundled properties is not lost on the first JavaScript initialize().
static NSString *launchTokenHeader = nil;
static NSString *launchTokenPrefix = nil;
static NSString *launchBindingHeader = nil;

// map of headers that should have their values substituted for secure strings,
// mapped to their required prefixes
static NSMutableDictionary<NSString *, NSString *> *substitutionHeaders = nil;

// set of query parameter keys whose values may be substituted for secure
// strings
static NSMutableSet<NSString *> *substitutionQueryParams = nil;

// set of URL regular expressions that should be excluded from Approov
// protection
static NSMutableSet<NSString *> *exclusionURLRegexs = nil;

/**
 * Indicates that this module must initialize before any Javascript is run.
 *
 * @return YES for initialization before Javascript
 */
+ (BOOL)requiresMainQueueSetup {
  return YES;
}

/**
 * Loads the Approov SDK configuration if it is available.
 *
 * @return configuration if available or nil otherwise
 */
- (NSString *)loadApproovConfig {
  NSURL *configURL = [[NSBundle mainBundle] URLForResource:ConfigResource
                                             withExtension:ConfigExtension];
  if (configURL) {
    // the configuration is present
    NSError *error = nil;
    NSString *config = [NSString stringWithContentsOfURL:configURL
                                                encoding:NSASCIIStringEncoding
                                                   error:&error];
    if (error)
      ApproovLogE(@"configuration file read from %@ failed: %@",
                  [configURL absoluteString], [error localizedDescription]);
    else {
      ApproovLogI(@"read configuration file from %@",
                  [configURL absoluteString]);
      return config;
    }
  }
  return nil;
}

/**
 * Class initialization called once.
 */
+ (void)initialize {
  if (self == [ApproovService class]) {
    initializerLock = [NSObject new];
    configLock = [NSObject new];
    lastARCLock = [NSObject new];
  }
}

/**
 * Initializes this native module. This may load the optional configuration
 * files and initializes the SDK.
 */
- (instancetype)init {
  self = [super init];
  if (self == nil) {
    ApproovLogE(@"native module failed to initialize");
    [NSException raise:@"ApproovServiceInitFailure"
                format:@"Approov native module failed to initialize"];
  }

  @synchronized([ApproovService class]) {
    sharedApproovService = self;
  }

  // setup the state for the ApproovService
  substitutionHeaders = [[NSMutableDictionary alloc] init];
  substitutionQueryParams = [[NSMutableSet alloc] init];
  exclusionURLRegexs = [[NSMutableSet alloc] init];
  [self initializePublicKeyHeaders];

  // initialize the SDK if a configuration is available
  NSString *config = [self loadApproovConfig];
  if (config != nil) {
    // initialize the SDK
    NSError *initializationError = nil;
    BOOL initializationResult = YES;
    if ([config length] != 0) {
      initializationResult = [Approov initialize:config
                                    updateConfig:@"auto"
                                         comment:nil
                                           error:&initializationError];
    }
    BOOL alreadyInitialized = (!initializationResult && initializationError == nil);
    if (alreadyInitialized) {
      ApproovLogI(@"native SDK reported already initialized during launch "
                  @"initialization");
    } else if (initializationError) {
      ApproovLogE(@"initialization failed: %@",
                  [initializationError localizedDescription]);
    }
    
    if (initializationResult || alreadyInitialized) {
      // complete the initialization
      initialConfigString = config;
      isInitialized = YES;
      if (ApproovIsEnabled()) {
        [Approov setUserProperty:@"approov-react-native"];
        ApproovLogI(@"initialized on launch on deviceID %@",
                    [Approov getDeviceID]);
      } else {
        ApproovLogI(@"initialized on launch without Approov SDK");
      }

      // get the Approov properties
      ApproovProps *props = [ApproovProps sharedProps];

      // set any token header and prefix
      NSString *tokenHeader = [props valueForKey:@"token.name"];
      if ((tokenHeader != nil) && ([tokenHeader length] != 0)) {
        NSString *tokenPrefix = [props valueForKey:@"token.prefix"];
        if (tokenPrefix == nil)
          tokenPrefix = @"";
        [self setTokenHeader:tokenHeader prefix:tokenPrefix];
        launchTokenHeader = tokenHeader;
        launchTokenPrefix = tokenPrefix;
      }

      // set any token binding header
      NSString *bindingHeader = [props valueForKey:@"binding.name"];
      if ((bindingHeader != nil) && ([bindingHeader length] != 0)) {
        [self setBindingHeader:bindingHeader];
        launchBindingHeader = bindingHeader;
      }
    }
  } else
    ApproovLogI(@"started");

  // start the React Native interceptor using this ApproovService
  [ApproovRCTInterceptor startWithApproovService:self];
  return self;
}

/**
 * Creates a UserInfo dictionary for a basic Approov error.
 *
 * @param isNetworkError is YES for a network error, NO otherwise
 * @return NSDictionary* to provide in an NSError
 */
- (NSDictionary<NSErrorUserInfoKey, id> *)errorUserInfo:(BOOL)isNetworkError {
  NSMutableDictionary<NSErrorUserInfoKey, id> *error =
      [[NSMutableDictionary alloc] init];
  error[@"type"] = @"general";
  if (isNetworkError)
    error[@"type"] = @"network";
  return error;
}

/**
 * Creates a UserInfo dictionary for an Approov attestation rejection error.
 *
 * @param rejectionARC is an encoded Attestation Response Code (ARC), or an
 * empty string if not enabled
 * @param rejectionReasons if a list of comma separated rejection reasons, or
 * empty string if not enabled
 * @return NSDictionary* to provide in an NSError
 */
- (NSDictionary<NSErrorUserInfoKey, id> *)
    rejectionUserInfo:(NSString *)rejectionARC
     rejectionReasons:(NSString *)rejectionReasons {
  NSMutableDictionary<NSErrorUserInfoKey, id> *error =
      [[NSMutableDictionary alloc] init];
  error[@"type"] = @"rejection";
  error[@"rejectionARC"] = rejectionARC;
  error[@"rejectionReasons"] = rejectionReasons;
  return error;
}

/*
 * Initializes the ApproovService with an account configuration and comment.
 * Service-layer state is only modified after the platform SDK confirms success,
 * preserving the current operating mode (protected or bypass) on any failure.
 * The platform SDK returns YES on first initialization, or NO with a nil error
 * if already initialized with the same configuration (treated as success).
 * NO with a non-nil error indicates a genuine failure such as a different-config
 * conflict, which is surfaced as a rejected promise. Protected request paths must
 * await successful initialization; request interception has no startup grace period.
 *
 * @param config   the configuration string, or empty string for bypass mode
 * @param comment  optional comment forwarded to the native SDK, or nil
 * @param resolve  called on success
 * @param reject   called on failure
 */
RCT_EXPORT_METHOD(initialize : (NSString *)config
                  comment : (NSString *_Nullable)comment
                  resolver : (RCTPromiseResolveBlock)resolve
                  rejecter : (RCTPromiseRejectBlock)reject) {
  if (config == nil) {
    NSError *error = [[NSError alloc] initWithDomain:@"io.approov.reactnative"
                                               code:0
                                           userInfo:[self errorUserInfo:NO]];
    reject(@"initialize", @"config must not be nil; pass @\"\" for bypass mode",
           error);
    return;
  }

  @synchronized(initializerLock) {
    // If we are already initialized with a valid config, ignore any subsequent
    // empty config initialization
    if (ApproovIsEnabled() && [config length] == 0) {
      ApproovLogI(@"ApproovService already initialized with a valid config; ignoring empty configuration");
      resolve(nil);
      return;
    }

    // Initialize the platform SDK if not in bypass mode (empty config).
    // State is only modified after the SDK confirms success, preserving the
    // current operating mode (protected or bypass) on any failure.
    // YES = first initialization succeeded.
    // NO + nil error = already initialized with the same config (not an error).
    // NO + non-nil error = genuine failure (e.g. different config conflict).
    NSError *initializationError = nil;
    BOOL initializationResult = YES;
    if ([config length] != 0) {
      initializationResult = [Approov initialize:config
                                    updateConfig:@"auto"
                                         comment:comment
                                           error:&initializationError];
    }

    if (initializationError != nil) {
      // Preserve the previous operating mode if SDK initialization fails.
      ApproovLogE(@"initialization failed: %@",
                  [initializationError localizedDescription]);
      NSError *error =
          [[NSError alloc] initWithDomain:@"io.approov.reactnative"
                                     code:0
                                 userInfo:[self errorUserInfo:NO]];
      NSString *details =
          [NSString stringWithFormat:@"initialization failed: %@",
                                     [initializationError localizedDescription]];
      reject(@"initialize", details, error);
      return;
    }

    // SDK succeeded (or bypass) — now commit a fresh service-layer state.
    // Same-config re-initialization is an initialization boundary too: it is
    // forwarded to the SDK first, then runtime configuration and custom mutators
    // are reset only after native success.
    if (!initializationResult) {
      ApproovLogD(@"native SDK already initialized");
    }
    // Warn about runtime configuration that is about to be discarded. Token binding
    // ceasing to apply is the security-relevant one, so it is called out separately
    // from the rest.
    if ((bindingHeader != nil) && (bindingHeader.length != 0) &&
        ![bindingHeader isEqualToString:(launchBindingHeader ?: @"")])
      ApproovLogW(@"initialization is discarding the binding header - re-apply "
                   "setBindingHeader after initialize or tokens will no longer be bound "
                   "to that header value");
    if ((substitutionHeaders.count != 0) || (substitutionQueryParams.count != 0) ||
        (exclusionURLRegexs.count != 0))
      ApproovLogW(@"initialization is discarding runtime configuration (substitution "
                   "headers/query params and exclusion regexes) - re-apply it after "
                   "initialize if it is still required");
    // Do NOT clear isInitialized/initialConfigString here. This reset runs only
    // after the SDK confirmed (re)initialization above, so the service stays
    // initialized throughout. Clearing them would open a transient window where a
    // concurrent request observes the service as disabled and forwards WITHOUT an
    // Approov token (fail-open). The new config + isInitialized=YES are committed at
    // the end of this critical section under the same initializerLock.
    useApproovStatusIfNoToken = NO;
    @synchronized(configLock) {
      // the defaults, or what approov.plist set at launch
      approovTokenHeader = launchTokenHeader ?: @"Approov-Token";
      approovTraceIDHeader = @"Approov-TraceID";
      approovTokenPrefix = launchTokenPrefix ?: @"";
      bindingHeader = launchBindingHeader ?: @"";
      substitutionHeaders = [[NSMutableDictionary alloc] init];
      substitutionQueryParams = [[NSMutableSet alloc] init];
      exclusionURLRegexs = [[NSMutableSet alloc] init];
    }
    suppressLoggingUnknownURL = NO;
    if (![[ApproovServiceMutatorBridge shared] isDefaultMutator])
      ApproovLogW(@"initialization is discarding a custom service mutator - re-apply "
                   "setServiceMutatorType (or reinstall a native mutator via "
                   "ApproovServiceMutatorBridge) after initialize if a custom policy is "
                   "still required");
    [[ApproovServiceMutatorBridge shared] resetToDefault];
    @synchronized(lastARCLock) {
      lastARC = @"";
    }
    initialConfigString = config;
    isInitialized = YES;
    if (ApproovIsEnabled()) {
      [Approov setUserProperty:@"approov-react-native"];
      ApproovLogI(@"initialized on deviceID %@", [Approov getDeviceID]);
    } else {
      ApproovLogI(@"initialized without Approov SDK");
    }
    resolve(nil);
  }
}

RCT_EXPORT_METHOD(isInitialized : (RCTPromiseResolveBlock)resolve
                  rejecter : (RCTPromiseRejectBlock)reject) {
  resolve(@(isInitialized));
}

RCT_EXPORT_METHOD(isApproovEnabled : (RCTPromiseResolveBlock)resolve
                  rejecter : (RCTPromiseRejectBlock)reject) {
  resolve(@(ApproovIsEnabled()));
}

/**
 * Selects the active service mutator natively, replacing any previously
 * installed mutator. Mirrors the Android setServiceMutatorType(mask, sign) so
 * the cross-platform JavaScript layer drives identical native behaviour.
 *
 * A mask of -1 (ApproovService.MutatorPreset.DEFAULT) restores the built-in
 * default mutator, which forwards requests unsigned. Any other mask installs a
 * PolicyMutator whose
 * per-status proceed/forward/block policy is driven by the bitmask; the sign
 * flag controls whether the processed request is HTTP Message Signed.
 *
 * @param mask     the proceed bitmask, or -1 to restore the default mutator
 * @param sign     whether the processed request should be message signed
 * @param signatureMode  @"account" for the account signature, @"both" for the
 *                       install and the account signature, otherwise install
 * @param resolve  called on success
 * @param reject   called on failure
 */
RCT_EXPORT_METHOD(setServiceMutatorType : (double)mask
                  sign : (BOOL)sign
                  signatureMode : (NSString *)signatureMode
                  resolver : (RCTPromiseResolveBlock)resolve
                  rejecter : (RCTPromiseRejectBlock)reject) {
  @try {
    // The mask is bridged from JavaScript as a double. Reject any value that is
    // not a finite, integral, 32-bit quantity before narrowing: a fractional
    // value (e.g. 1.5), NaN/Infinity, or an out-of-range magnitude would
    // otherwise be silently truncated or coerced and could install a policy
    // other than the one the caller intended. This is security-relevant: the
    // mask decides which failure statuses may proceed. The in-range check is
    // evaluated first so the round-trip cast that verifies integrality is only
    // reached for values already known to be within int32_t range.
    if (!(mask >= INT32_MIN && mask <= INT32_MAX) || mask != (double)(int32_t)mask) {
      reject(@"setServiceMutatorType",
             [NSString stringWithFormat:
                          @"invalid mutator mask: expected a finite 32-bit integer bitmask, got %g",
                          mask],
             nil);
      return;
    }
    int32_t maskValue = (int32_t)mask;
    // Reject undefined bits. Only bits 0-10 name a token-fetch status (mirrors
    // PolicyMutator.ALL_BITS in ios/ApproovURLSession/PolicyMutator.swift and
    // PolicyMutator.ALL_BITS on Android); a mask carrying any other bit (e.g.
    // 1 << 11) grants PROCEED to nothing and would install a policy that silently
    // BLOCKs every failure status. Fail loudly instead, so a caller's typo cannot
    // masquerade as a deliberate block-all policy. Duplicated here rather than read
    // from the Swift type so the ObjC native test suites, which link a stub bridge,
    // still compile.
    const int32_t kApproovPolicyMutatorAllBits = (1 << 11) - 1;  // bits 0-10
    if (maskValue != -1 && (maskValue & ~kApproovPolicyMutatorAllBits) != 0) {
      reject(@"setServiceMutatorType",
             [NSString stringWithFormat:
                          @"invalid mutator mask: undefined bits set (allowed bits 0-10, mask 0x%x), got 0x%x",
                          kApproovPolicyMutatorAllBits, maskValue],
             nil);
      return;
    }
    if (maskValue == -1) {
      // MutatorPreset.DEFAULT: restore the built-in default mutator.
      [[ApproovServiceMutatorBridge shared] resetToDefault];
      ApproovLogI(@"setServiceMutatorType: restored default mutator");
    } else {
      NSString *mode = @"install";
      if ([@"account" isEqualToString:signatureMode] || [@"both" isEqualToString:signatureMode]) {
        mode = signatureMode;
      }
      [[ApproovServiceMutatorBridge shared] setPolicyMutator:(int32_t)maskValue
                                                        sign:sign
                                               signatureMode:mode];
      ApproovLogI(@"setServiceMutatorType: mask=%ld sign=%@ mode=%@", (long)maskValue,
                  sign ? @"YES" : @"NO", mode);
    }
    resolve(nil);
  } @catch (NSException *exception) {
    reject(@"setServiceMutatorType", exception.reason, nil);
  }
}

/**
 * Gets the current time adjusted to the Approov servers' clock, in milliseconds
 * since the epoch. Message signatures take their created and expires times from
 * it. If the Approov SDK gives no time, the result is the device clock.
 *
 * @param resolve is used if the operation resolved without error (returns
 * NSNumber)
 * @param reject is used if Approov is not initialized or is disabled
 */
RCT_EXPORT_METHOD(getServerAdjustedCurrentTimeMS : (RCTPromiseResolveBlock)
                      resolve rejecter : (RCTPromiseRejectBlock)reject) {
  if (!isInitialized) {
    NSError *error =
        [[NSError alloc] initWithDomain:@"io.approov.reactnative"
                                   code:0
                               userInfo:[self errorUserInfo:NO]];
    reject(@"getServerAdjustedCurrentTimeMS", @"Approov is not initialized",
           error);
    return;
  }
  if (!ApproovIsEnabled()) {
    NSError *error =
        [[NSError alloc] initWithDomain:@"io.approov.reactnative"
                                   code:0
                               userInfo:[self errorUserInfo:NO]];
    reject(@"getServerAdjustedCurrentTimeMS", @"Approov is disabled", error);
    return;
  }
  int64_t time = [Approov getServerAdjustedCurrentTimeMS];
  if (time <= 0) {
    // use the device clock if the SDK gives no time
    time = (int64_t)([[NSDate date] timeIntervalSince1970] * 1000);
  }
  resolve(@(time));
}

/**
 * Gets the Attestation Response Code (ARC) of the most recent token, secure
 * string or custom JWT fetch made by this layer, for a request or by a direct
 * method. It makes no fetch of its own, so it can be read after a rejected
 * request. An empty string is returned if no fetch has been made since
 * initialization, if the last fetch carried no ARC, or if ARC is not enabled for
 * the account.
 *
 * @param resolve is used if the operation resolved without error (returns
 * NSString)
 * @param reject is used if the operation failed with an error (not used here)
 */
RCT_EXPORT_METHOD(getLastARC : (RCTPromiseResolveBlock)
                      resolve rejecter : (RCTPromiseRejectBlock)reject) {
  NSString *arc;
  @synchronized(lastARCLock) {
    arc = lastARC;
  }
  resolve(arc ?: @"");
}

/**
 * Sets an install attributes token to be sent to the server and associated with
 * this particular app installation for future Approov token fetches. The token
 * must be signed, within its expiry time and bound to the correct device ID for
 * it to be accepted by the server. Calling this method ensures that the next
 * call to fetch an Approov token will not use a cached version, so that this
 * information can be transmitted to the server.
 *
 * @param attrs is the signed JWT holding the new install attributes
 */
RCT_EXPORT_METHOD(setInstallAttrsInToken : (NSString *)attrs resolver : (
    RCTPromiseResolveBlock)resolve rejecter : (RCTPromiseRejectBlock)reject) {
  if (!ApproovIsEnabled()) {
    NSError *error =
        [[NSError alloc] initWithDomain:@"io.approov.reactnative"
                                   code:0
                               userInfo:[self errorUserInfo:NO]];
    reject(@"setInstallAttrsInToken", @"Approov is not enabled", error);
    return;
  }
  @try {
    ApproovLogI(@"setInstallAttrsInToken");
    [Approov setInstallAttrsInToken:attrs];
    resolve(nil);
  } @catch (NSException *exception) {
    reject(@"setInstallAttrsInToken", exception.reason, nil);
  }
}

/**
 * Sets a flag indicating if the Approov fetch status should be used as the
 * token header value if the actual token fetch fails or returns an empty token.
 *
 * @param shouldUse is YES if the status should be used as the token value
 */
RCT_EXPORT_METHOD(setUseApproovStatusIfNoToken : (BOOL)shouldUse) {
  ApproovLogD(@"setUseApproovStatusIfNoToken %@", shouldUse ? @"YES" : @"NO");
  useApproovStatusIfNoToken = shouldUse;
}

/**
 * Sets the maximum number of times Approov should attempt to automatically
 * re-swizzle its network interception hooks if it detects they have been
 * hijacked or overwritten by another SDK (e.g. Datadog, New Relic) at runtime.
 *
 * @param attempts the maximum number of recovery attempts (default is 3).
 */
RCT_EXPORT_METHOD(setMaxReswizzleAttempts : (NSInteger)attempts) {
  if (attempts < 0) {
    ApproovLogE(@"setMaxReswizzleAttempts: ignoring invalid negative value %ld",
                (long)attempts);
    return;
  }
  ApproovLogD(@"setMaxReswizzleAttempts %ld", (long)attempts);
  [ApproovRCTInterceptor setMaxReswizzleAttempts:attempts];
}

/**
 * Gets the current maximum number of times Approov should attempt to
 * automatically re-swizzle its network interception hooks.
 *
 * @param resolve promise to be fulfilled with the current attempts integer
 * @param reject promise to be fulfilled if an error occurs
 */
RCT_EXPORT_METHOD(getMaxReswizzleAttempts : (RCTPromiseResolveBlock)
                      resolve rejecter : (RCTPromiseRejectBlock)reject) {
  resolve(@([ApproovRCTInterceptor maxReswizzleAttempts]));
}

RCT_EXPORT_METHOD(setSessionMetadataCollectionEnabled : (BOOL)enabled) {
  ApproovLogD(@"setSessionMetadataCollectionEnabled %@",
              enabled ? @"YES" : @"NO");
  [ApproovRCTInterceptor setSessionMetadataCollectionEnabled:enabled];
}

RCT_EXPORT_METHOD(getSessionMetadataCollectionEnabled
                  : (RCTPromiseResolveBlock)resolve rejecter
                  : (RCTPromiseRejectBlock)reject) {
  resolve(@([ApproovRCTInterceptor sessionMetadataCollectionEnabled]));
}

/**
 * Sets a development key indicating that the app is a development version and
 * it should pass attestation even if the app is not registered or it is running
 * on an emulator. The development key value can be rotated at any point in the
 * account if a version of the app containing the development key is
 * accidentally released. This is primarily used for situations where the app
 * package must be modified or resigned in some way as part of the testing
 * process.
 *
 * @param devKey is the development key to be used
 * @param resolve is used if the operation resolved without error
 * @param reject is used if the operation failed with an error
 */
RCT_EXPORT_METHOD(setDevKey : (NSString *)devKey resolver : (
    RCTPromiseResolveBlock)resolve rejecter : (RCTPromiseRejectBlock)reject) {
  if (!ApproovIsEnabled()) {
    NSError *error =
        [[NSError alloc] initWithDomain:@"io.approov.reactnative"
                                   code:0
                               userInfo:[self errorUserInfo:NO]];
    reject(@"setDevKey", @"Approov is not enabled", error);
    return;
  }
  ApproovLogI(@"setDevKey");
  [Approov setDevKey:devKey];
  resolve(nil);
}

/**
 * Indicates that logging should be suppressed for the requests to unknown (or
 * excluded) URLs in order to reduce the level of logging for requests not
 * protected with Approov.
 */
RCT_EXPORT_METHOD(setSuppressLoggingUnknownURL) {
  // no need to synchronize on this
  suppressLoggingUnknownURL = YES;
  ApproovLogI(@"setSuppressLoggingUnknownURL");
}

/**
 * Adds a delegate class name pattern to the allowed list for session
 * interception. This ensures that sessions using this delegate are intercepted
 * by Approov.
 *
 * @param delegatePattern the class name or pattern (e.g. "MyDelegate*") to
 * allow
 */
RCT_EXPORT_METHOD(addAllowedDelegate : (NSString *)delegatePattern) {
  [ApproovRCTInterceptor addAllowedDelegate:delegatePattern];
  ApproovLogI(@"addAllowedDelegate: %@", delegatePattern);
}

/**
 * Sets the log level for Approov logging.
 *
 * @param level is the log level to set
 */
RCT_EXPORT_METHOD(setLogLevel : (NSInteger)level) {
  setApproovLogLevel((int)level);
  // the Swift mutator bridge cannot call the C loggers, so it mirrors the level
  ApproovServiceMutatorBridge.logLevel = level;
  ApproovLogI(@"setLogLevel %d", (int)level);
}

/**
 * Sets the header that the Approov token is added on, as well as an optional
 * prefix String (such as "Bearer "). By default the token is provided on
 * "Approov-Token" with no prefix.
 *
 * @param header is the header to place the Approov token on
 * @param prefix is any prefix String for the Approov token header
 */
RCT_EXPORT_METHOD(setTokenHeader : (NSString *)header prefix : (NSString *)
                      prefix) {
  // a request must never go out without its token, so a header name that is nil
  // or empty is refused and the current one is kept
  if (header.length == 0) {
    ApproovLogW(@"setTokenHeader ignored: the header name is empty, the token header stays %@",
                [ApproovService sharedTokenHeader]);
    return;
  }
  @synchronized(configLock) {
    approovTokenHeader = header;
  }
  @synchronized(configLock) {
    approovTokenPrefix = prefix ?: @"";
  }
  ApproovLogI(@"setTokenHeader %@, %@", header, prefix);
}

RCT_EXPORT_METHOD(setTraceIDHeader : (NSString *)header) {
  @synchronized(configLock) {
    approovTraceIDHeader = header;
  }
  ApproovLogI(@"setTraceIDHeader %@", header);
}

RCT_EXPORT_METHOD(getTraceIDHeader : (RCTPromiseResolveBlock)
                      resolve rejecter : (RCTPromiseRejectBlock)reject) {
  @synchronized(configLock) {
    resolve(approovTraceIDHeader);
  }
}

/**
 * Sets a binding header that may be present on requests being made. A header
 * should be chosen whose value is unchanging for most requests (such as an
 * Authorization header). If the header is present, then a hash of the header
 * value is included in the issued Approov tokens to bind them to the value.
 * This may then be verified by the backend API integration.
 *
 * @param header is the header to use for Approov token binding
 */
RCT_EXPORT_METHOD(setBindingHeader : (NSString *)header) {
  @synchronized(configLock) {
    bindingHeader = header;
  }
  ApproovLogI(@"setBindingHeader %@", header);
}

/*
 * Adds the name of a header which should be subject to secure strings
 * substitution. This means that if the header is present then the value will be
 * used as a key to look up a secure string value which will be substituted into
 * the header value instead. This allows easy migration to the use of secure
 * strings. A required prefix may be specified to deal with cases such as the
 * use of "Bearer " prefixed before values in an authorization header.
 *
 * @param header is the header to be marked for substitution
 * @param requiredPrefix is any required prefix to the value being substituted
 */
RCT_EXPORT_METHOD(addSubstitutionHeader : (NSString *)
                      header requiredPrefix : (NSString *)requiredPrefix) {
  @synchronized(configLock) {
    [substitutionHeaders setValue:requiredPrefix forKey:header];
  }
  ApproovLogI(@"addSubstitutionHeader %@, %@", header, requiredPrefix);
}

/*
 * Removes a header previously added using addSubstitutionHeader.
 *
 * @param header is the header to be removed for substitution
 */
RCT_EXPORT_METHOD(removeSubstitutionHeader : (NSString *)header) {
  @synchronized(configLock) {
    [substitutionHeaders removeObjectForKey:header];
  }
  ApproovLogI(@"removeSubstitutionHeader %@", header);
}

/**
 * Adds a key name for a query parameter that should be subject to secure
 * strings substitution. This means that if the query parameter is present in a
 * URL then the value will be used as a key to look up a secure string value
 * which will be substituted as the query parameter value instead. This allows
 * easy migration to the use of secure strings.
 *
 * @param key is the query parameter key name to be added for substitution
 */
RCT_EXPORT_METHOD(addSubstitutionQueryParam : (NSString *)key) {
  @synchronized(configLock) {
    [substitutionQueryParams addObject:key];
  }
  ApproovLogI(@"addSubstitutionQueryParam %@", key);
}

/**
 * Removes a query parameter key name previously added using
 * addSubstitutionQueryParam.
 *
 * @param key is the query parameter key name to be removed for substitution
 */
RCT_EXPORT_METHOD(removeSubstitutionQueryParam : (NSString *)key) {
  @synchronized(configLock) {
    [substitutionQueryParams removeObject:key];
  }
  ApproovLogI(@"removeSubstitutionQueryParam %@", key);
}

/**
 * Adds an exclusion URL regular expression. If a URL for a request matches this
 * regular expression then it will bypass Approov request mutation, such as token
 * injection, trace headers, message signing and secure string substitution. If
 * the URL belongs to a host that is protected by Approov then the connection is
 * still subject to Approov pinning. Note that this facility must be used with
 * EXTREME CAUTION due to the impact of dynamic pinning. Pinning may be applied
 * to all domains added using Approov, and updates to the pins are received when
 * an Approov fetch is performed. If you exclude some URLs on domains that are
 * protected with Approov, then these will be protected with Approov pins but
 * without a path to update the pins until a URL is used that is not excluded.
 * Thus you are responsible for ensuring that there is always a possibility of
 * calling a non-excluded URL, or you should make an explicit call to fetchToken
 * if there are persistent pinning failures. Conversely, use of this option may
 * allow a connection to be established before any dynamic pins have been
 * received via Approov. Thus potentially opening the channel to a MitM.
 *
 * @param urlRegex is the regular expression that will be compared against URLs
 * to exclude them
 */
RCT_EXPORT_METHOD(addExclusionURLRegex : (NSString *)urlRegex) {
  @synchronized(configLock) {
    [exclusionURLRegexs addObject:urlRegex];
  }
  ApproovLogI(@"addExclusionURLRegex %@", urlRegex);
}

/**
 * Removes an exclusion URL regular expression previously added using
 * addExclusionURLRegex.
 *
 * @param urlRegex is the regular expression that will be compared against URLs
 * to exclude them
 */
RCT_EXPORT_METHOD(removeExclusionURLRegex : (NSString *)urlRegex) {
  @synchronized(configLock) {
    [exclusionURLRegexs removeObject:urlRegex];
  }
  ApproovLogI(@"removeExclusionURLRegex %@", urlRegex);
}

/*
 * Does nothing. precheck is obsolete and will be removed in a future major version. It makes no
 * Approov fetch, logs a warning, and resolves the promise.
 *
 * @param resolve is called at once
 * @param reject is never called
 */
RCT_EXPORT_METHOD(precheck : (RCTPromiseResolveBlock)
                      resolve rejecter : (RCTPromiseRejectBlock)reject) {
  ApproovLogW(@"precheck is obsolete. It does nothing and will be removed in a future major version");
  resolve(nil);
}

/**
 * Gets the device ID used by Approov to identify the particular device that the
 * SDK is running on. Note that different Approov apps on the same device will
 * return a different ID. Moreover, the ID may be changed by an uninstall and
 * reinstall of the app.
 *
 * @param resolve is used if the operation resolved without error
 * @param reject is used if the operation failed with an error
 */
RCT_EXPORT_METHOD(getDeviceID : (RCTPromiseResolveBlock)
                      resolve rejecter : (RCTPromiseRejectBlock)reject) {
  if (!ApproovIsEnabled()) {
    NSError *error = [[NSError alloc] initWithDomain:@"io.approov.reactnative"
                                                code:0
                                            userInfo:[self errorUserInfo:NO]];
    reject(@"getDeviceID", @"Approov is not enabled", error);
    return;
  }
  NSString *deviceID = [Approov getDeviceID];
  ApproovLogD(@"getDeviceID: %@", deviceID);
  if (deviceID == nil) {
    NSError *error = [[NSError alloc] initWithDomain:@"io.approov.reactnative"
                                                code:0
                                            userInfo:[self errorUserInfo:NO]];
    reject(@"getDeviceID", @"ApproovService not initialized", error);
  } else
    resolve(deviceID);
}

/**
 * Directly sets the data hash to be included in subsequently fetched Approov
 * tokens. If the hash is different from any previously set value then this will
 * cause the next token fetch operation to fetch a new token with the correct
 * payload data hash. The hash appears in the 'pay' claim of the Approov token
 * as a base64 encoded string of the SHA256 hash of the data. Note that the data
 * is hashed locally and never sent to the Approov cloud service.
 *
 * @param data is the data to be hashed and set in the token
 * @param resolve is used if the operation resolved without error
 * @param reject is used if the operation failed with an error
 */
RCT_EXPORT_METHOD(setDataHashInToken : (NSString *)data resolver : (
    RCTPromiseResolveBlock)resolve rejecter : (RCTPromiseRejectBlock)reject) {
  if (!isInitialized) {
    NSError *error =
        [[NSError alloc] initWithDomain:@"io.approov.reactnative"
                                   code:0
                               userInfo:[self errorUserInfo:NO]];
    reject(@"approov_error", @"Approov is not initialized", error);
    return;
  }
  if (!ApproovIsEnabled()) {
    NSError *error =
        [[NSError alloc] initWithDomain:@"io.approov.reactnative"
                                   code:0
                               userInfo:[self errorUserInfo:NO]];
    reject(@"approov_error", @"Approov is disabled", error);
    return;
  }
  ApproovLogI(@"setDataHashInToken");
  [Approov setDataHashInToken:data];
  resolve(nil);
}

/**
 * Performs an Approov token fetch for the given URL. This should be used in
 * situations where it is not possible to use the networking interception to add
 * the token. If there is a problem then the promise is rejected with a message
 * field providing a description. The field userInfo.type will be "network" for
 * networking issues where a user initiated retry of the operation should be
 * allowed.
 *
 * @param url is the URL giving the domain for the token fetch
 * @param resolve is used if the operation resolved without error
 * @param reject is used if the operation failed with an error
 */
RCT_EXPORT_METHOD(fetchToken : (NSString *)url resolver : (
    RCTPromiseResolveBlock)resolve rejecter : (RCTPromiseRejectBlock)reject) {
  if (!isInitialized) {
    NSError *error =
        [[NSError alloc] initWithDomain:@"io.approov.reactnative"
                                   code:0
                               userInfo:[self errorUserInfo:NO]];
    reject(@"approov_error", @"Approov is not initialized", error);
    return;
  }
  if (!ApproovIsEnabled()) {
    NSError *error =
        [[NSError alloc] initWithDomain:@"io.approov.reactnative"
                                   code:0
                               userInfo:[self errorUserInfo:NO]];
    reject(@"approov_error", @"Approov is disabled", error);
    return;
  }
  [Approov
      fetchApproovToken:^(ApproovTokenFetchResult *result) {
        ApproovRecordLastARC(result);
        ApproovLogI(@"fetchToken %@: %@", url,
                    [Approov stringFromApproovTokenFetchStatus:result.status]);
        if ((result.status == ApproovTokenFetchStatusNoNetwork) ||
            (result.status == ApproovTokenFetchStatusPoorNetwork) ||
            (result.status == ApproovTokenFetchStatusMITMDetected)) {
          // fetch failed with a network related error
          NSError *error =
              [[NSError alloc] initWithDomain:@"io.approov.reactnative"
                                         code:0
                                     userInfo:[self errorUserInfo:YES]];
          NSString *details = [NSString
              stringWithFormat:
                  @"Network error: %@",
                  [Approov stringFromApproovTokenFetchStatus:result.status]];
          reject(@"fetchToken", details, error);
        } else if (result.status != ApproovTokenFetchStatusSuccess) {
          // fetch failed with a more permanent error
          NSError *error =
              [[NSError alloc] initWithDomain:@"io.approov.reactnative"
                                         code:0
                                     userInfo:[self errorUserInfo:NO]];
          NSString *details = [NSString
              stringWithFormat:
                  @"Error: %@",
                  [Approov stringFromApproovTokenFetchStatus:result.status]];
          reject(@"fetchToken", details, error);
        } else
          // we successfully fetched a token
          resolve(result.token);
      }:url];
}

/**
 * Gets the signature for the given message. This uses an account specific
 * message signing key that is transmitted to the SDK after a successful fetch
 * if the facility is enabled for the account. Note that if the attestation
 * failed then the signing key provided is actually random so that the signature
 * will be incorrect. An Approov token should always be included in the message
 * being signed and sent alongside this signature to prevent replay attacks.
 *
 * @param message is the message whose content is to be signed
 * @param resolve is used if the operation resolved without error
 * @param reject is used if the operation failed with an error
 */
RCT_EXPORT_METHOD(getAccountMessageSignature : (NSString *)message resolver : (
    RCTPromiseResolveBlock)resolve rejecter : (RCTPromiseRejectBlock)reject) {
  [self resolveAccountSignature:@"getAccountMessageSignature" message:message resolver:resolve rejecter:reject];
}

// Resolves the account signature of a message, naming the method that was
// called in a rejection and in the log.
- (void)resolveAccountSignature:(NSString *)method
                        message:(NSString *)message
                       resolver:(RCTPromiseResolveBlock)resolve
                       rejecter:(RCTPromiseRejectBlock)reject {
  if (!ApproovIsEnabled()) {
    NSError *error = [[NSError alloc] initWithDomain:@"io.approov.reactnative"
                                                code:0
                                            userInfo:[self errorUserInfo:NO]];
    reject(method, @"Approov is not enabled", error);
    return;
  }
  ApproovLogI(@"%@", method);
  NSString *signature = [Approov getMessageSignature:message];
  if (signature == nil) {
    NSError *error = [[NSError alloc] initWithDomain:@"io.approov.reactnative"
                                                code:0
                                            userInfo:[self errorUserInfo:NO]];
    reject(method, @"No signature available", error);
  } else
    resolve(signature);
}

/*
 * Gets the account signature for the given message, as
 * getAccountMessageSignature does. Deprecated: the first call in the process
 * logs a deprecation warning.
 *
 * @param message is the message whose content is to be signed
 * @param resolve is used if the operation resolved without error
 * @param reject is used if the operation failed with an error
 */
RCT_EXPORT_METHOD(getMessageSignature : (NSString *)message resolver : (
    RCTPromiseResolveBlock)resolve rejecter : (RCTPromiseRejectBlock)reject) {
  static dispatch_once_t deprecationLogged;
  dispatch_once(&deprecationLogged, ^{
    ApproovLogW(@"getMessageSignature is deprecated: use getAccountMessageSignature");
  });
  [self resolveAccountSignature:@"getMessageSignature" message:message resolver:resolve rejecter:reject];
}

/*
 * Fetches a secure string with the given key. If newDef is not nil then a
 * secure string for the particular app instance may be defined. In this case
 * the new value is returned as the secure string. Use of an empty string for
 * newDef removes the string entry. If the attestation fails for any reason then
 * the provided promise is rejected with a description in the message field. If
 * the userInfo.type field is "network" then that indicates the failure was due
 * to networking issues and a user initiated retry should be allowed. If the
 * userInfo.type field is "rejection" then this indicates the attestation was
 * rejected and the userInfo.rejectionARC and userInfo.rejectionReasons fields
 * may provide additional detail.
 *
 * @param key is the secure string key to be looked up
 * @param newDef is any new definition for the secure string, or nil for lookup
 * only
 * @param resolve is used if the operation resolved without error
 * @param reject is used if the operation failed with an error
 */
RCT_EXPORT_METHOD(fetchSecureString : (NSString *)key newDef : (NSString *)
                      newDef resolver : (RCTPromiseResolveBlock)
                          resolve rejecter : (RCTPromiseRejectBlock)reject) {
  if (!isInitialized) {
    NSError *error =
        [[NSError alloc] initWithDomain:@"io.approov.reactnative"
                                   code:0
                               userInfo:[self errorUserInfo:NO]];
    reject(@"approov_error", @"Approov is not initialized", error);
    return;
  }
  if (!ApproovIsEnabled()) {
    NSError *error =
        [[NSError alloc] initWithDomain:@"io.approov.reactnative"
                                   code:0
                               userInfo:[self errorUserInfo:NO]];
    reject(@"approov_error", @"Approov is disabled", error);
    return;
  }

  // determine the type of operation as the values themselves cannot be logged
  NSString *type = @"lookup";
  if (newDef != nil)
    type = @"definition";

  // fetch any secure string keyed by the value
  [Approov
      fetchSecureString:^(ApproovTokenFetchResult *result) {
        ApproovRecordLastARC(result);
        ApproovLogI(@"fetchSecureString %@ for %@: %@", type, key,
                    [Approov stringFromApproovTokenFetchStatus:result.status]);
        if (result.status == ApproovTokenFetchStatusRejected) {
          // fetch failed because the attestation failed
          NSError *error = [[NSError alloc]
              initWithDomain:@"io.approov.reactnative"
                        code:0
                    userInfo:[self rejectionUserInfo:result.ARC
                                    rejectionReasons:result.rejectionReasons]];
          NSString *details =
              [NSString stringWithFormat:@"Rejected %@ %@", result.ARC,
                                         result.rejectionReasons];
          reject(@"fetchSecureString", details, error);
        } else if ((result.status == ApproovTokenFetchStatusNoNetwork) ||
                   (result.status == ApproovTokenFetchStatusPoorNetwork) ||
                   (result.status == ApproovTokenFetchStatusMITMDetected)) {
          // fetch failed with a network related error
          NSError *error =
              [[NSError alloc] initWithDomain:@"io.approov.reactnative"
                                         code:0
                                     userInfo:[self errorUserInfo:YES]];
          NSString *details = [NSString
              stringWithFormat:
                  @"Network error: %@",
                  [Approov stringFromApproovTokenFetchStatus:result.status]];
          reject(@"fetchSecureString", details, error);
        } else if ((result.status != ApproovTokenFetchStatusSuccess) &&
                   (result.status != ApproovTokenFetchStatusUnknownKey)) {
          // fetch failed with a more permanent error
          NSError *error =
              [[NSError alloc] initWithDomain:@"io.approov.reactnative"
                                         code:0
                                     userInfo:[self errorUserInfo:NO]];
          NSString *details = [NSString
              stringWithFormat:
                  @"Error: %@",
                  [Approov stringFromApproovTokenFetchStatus:result.status]];
          reject(@"fetchSecureString", details, error);
        } else
          // we successfully fetched a secure string (which may be nil)
          resolve(result.secureString);
      }:key:newDef];
}

/*
 * Fetches a custom JWT with the given payload. If the attestation fails for any
 * reason then the provided promise is rejected with a description in the
 * message field. If the userInfo.type field is "network" then that indicates
 * the failure was due to networking issues and a user initiated retry should be
 * allowed. If the userInfo.type field is "rejection" then this indicates the
 * attestation was rejected and the userInfo.rejectionARC and
 * userInfo.rejectionReasons fields may provide additional detail.
 *
 * @param payload is the marshaled JSON object for the claims to be included
 * @param resolve is used if the operation resolved without error
 * @param reject is used if the operation failed with an error
 */
RCT_EXPORT_METHOD(fetchCustomJWT : (NSString *)payload resolver : (
    RCTPromiseResolveBlock)resolve rejecter : (RCTPromiseRejectBlock)reject) {
  if (!isInitialized) {
    NSError *error =
        [[NSError alloc] initWithDomain:@"io.approov.reactnative"
                                   code:0
                               userInfo:[self errorUserInfo:NO]];
    reject(@"approov_error", @"Approov is not initialized", error);
    return;
  }
  if (!ApproovIsEnabled()) {
    NSError *error =
        [[NSError alloc] initWithDomain:@"io.approov.reactnative"
                                   code:0
                               userInfo:[self errorUserInfo:NO]];
    reject(@"approov_error", @"Approov is disabled", error);
    return;
  }

  // Defensive JSON pre-validation for a cleaner, immediate error path.
  // Unlike Android (which throws IllegalArgumentException synchronously),
  // the iOS SDK handles malformed payloads safely by returning
  // ApproovTokenFetchStatusBadPayload via the async callback. This
  // pre-check is therefore optional but provides a more descriptive
  // rejection message without waiting for the SDK round-trip. No size
  // restriction is imposed here — the SDK docs specify none.
  NSData *data = [payload dataUsingEncoding:NSUTF8StringEncoding];
  NSError *jsonError = nil;
  id jsonObject = [NSJSONSerialization JSONObjectWithData:data options:0 error:&jsonError];
  if (!jsonObject || ![jsonObject isKindOfClass:[NSDictionary class]]) {
    NSError *error =
        [[NSError alloc] initWithDomain:@"io.approov.reactnative"
                                   code:0
                               userInfo:[self errorUserInfo:NO]];
    reject(@"fetchCustomJWT", @"IllegalArgument: Malformed JSON payload", error);
    return;
  }

  [Approov
      fetchCustomJWT:^(ApproovTokenFetchResult *result) {
        ApproovRecordLastARC(result);
        ApproovLogI(@"fetchCustomJWT: %@",
                    [Approov stringFromApproovTokenFetchStatus:result.status]);
        if (result.status == ApproovTokenFetchStatusRejected) {
          // fetch failed because the attestation failed
          NSError *error = [[NSError alloc]
              initWithDomain:@"io.approov.reactnative"
                        code:0
                    userInfo:[self rejectionUserInfo:result.ARC
                                    rejectionReasons:result.rejectionReasons]];
          NSString *details =
              [NSString stringWithFormat:@"Rejected %@ %@", result.ARC,
                                         result.rejectionReasons];
          reject(@"fetchCustomJWT", details, error);
        } else if ((result.status == ApproovTokenFetchStatusNoNetwork) ||
                   (result.status == ApproovTokenFetchStatusPoorNetwork) ||
                   (result.status == ApproovTokenFetchStatusMITMDetected)) {
          // fetch failed with a network related error
          NSError *error =
              [[NSError alloc] initWithDomain:@"io.approov.reactnative"
                                         code:0
                                     userInfo:[self errorUserInfo:YES]];
          NSString *details = [NSString
              stringWithFormat:
                  @"Network error: %@",
                  [Approov stringFromApproovTokenFetchStatus:result.status]];
          reject(@"fetchCustomJWT", details, error);
        } else if (result.status != ApproovTokenFetchStatusSuccess) {
          // fetch failed with a more permanent error
          NSError *error =
              [[NSError alloc] initWithDomain:@"io.approov.reactnative"
                                         code:0
                                     userInfo:[self errorUserInfo:NO]];
          NSString *details = [NSString
              stringWithFormat:
                  @"Error: %@",
                  [Approov stringFromApproovTokenFetchStatus:result.status]];
          reject(@"fetchCustomJWT", details, error);
        } else
          // we successfully fetched a custom JWT
          resolve(result.token);
      }:payload];
}

/**
 * Gets pinning diagnostics showing session statistics and pinning verification
 * status. Returns a dictionary with sessionsWithPinning,
 * sessionsWithoutPinning, and unpinnedSessions array.
 *
 * @param resolve is used to return the diagnostics dictionary
 * @param reject is used if the operation failed with an error
 */
RCT_EXPORT_METHOD(getPinningDiagnostics : (RCTPromiseResolveBlock)
                      resolve rejecter : (RCTPromiseRejectBlock)reject) {
  NSDictionary *diagnostics = [ApproovRCTInterceptor getPinningDiagnostics];
  ApproovLogI(@"getPinningDiagnostics: %@", diagnostics);
  resolve(diagnostics);
}

/**
 * Checks if the interceptor is active: its NSURLSession hooks are installed and no
 * other library has replaced one of them since.
 *
 * @param resolve is used to return YES if the interceptor is active, NO otherwise
 * @param reject is not used, as the check cannot fail
 */
RCT_EXPORT_METHOD(isInterceptorActive : (RCTPromiseResolveBlock)
                      resolve rejecter : (RCTPromiseRejectBlock)reject) {
  BOOL active = [ApproovRCTInterceptor isInterceptorActive];
  ApproovLogI(@"isInterceptorActive: %@", active ? @"YES" : @"NO");
  resolve(@(active));
}

RCT_EXPORT_METHOD(getSessionDiagnostics : (RCTPromiseResolveBlock)
                      resolve rejecter : (RCTPromiseRejectBlock)reject) {
  NSDictionary *diagnostics = [ApproovRCTInterceptor getSessionDiagnostics];
  ApproovLogI(@"getSessionDiagnostics: %@", diagnostics);
  resolve(diagnostics);
}

/**
 * Gets the name of a fetch status, as the SDK enum names it in upper snake case,
 * such as "NO_NETWORK". It is the value written in a header or a query parameter
 * in place of a token or a secure string, never the descriptive text.
 *
 * @param status is the fetch status
 * @return the status name
 */
static NSString *ApproovStatusName(ApproovTokenFetchStatus status) {
  switch (status) {
  case ApproovTokenFetchStatusSuccess: return @"SUCCESS";
  case ApproovTokenFetchStatusNoNetwork: return @"NO_NETWORK";
  case ApproovTokenFetchStatusMITMDetected: return @"MITM_DETECTED";
  case ApproovTokenFetchStatusPoorNetwork: return @"POOR_NETWORK";
  case ApproovTokenFetchStatusNoApproovService: return @"NO_APPROOV_SERVICE";
  case ApproovTokenFetchStatusBadURL: return @"BAD_URL";
  case ApproovTokenFetchStatusUnknownURL: return @"UNKNOWN_URL";
  case ApproovTokenFetchStatusUnprotectedURL: return @"UNPROTECTED_URL";
  case ApproovTokenFetchStatusNotInitialized: return @"NOT_INITIALIZED";
  case ApproovTokenFetchStatusRejected: return @"REJECTED";
  case ApproovTokenFetchStatusDisabled: return @"DISABLED";
  case ApproovTokenFetchStatusUnknownKey: return @"UNKNOWN_KEY";
  case ApproovTokenFetchStatusBadKey: return @"BAD_KEY";
  case ApproovTokenFetchStatusBadPayload: return @"BAD_PAYLOAD";
  case ApproovTokenFetchStatusInternalError: return @"INTERNAL_ERROR";
  }
  // a status added by a later SDK
  return @"UNKNOWN_STATUS";
}

/**
 * Gets the ARC and the rejection reasons of a fetch result for a log line, each one
 * only if the SDK gives it. Neither one is a secure string value.
 *
 * @param result is the fetch result
 * @return the text to add to the log line, or an empty string
 */
static NSString *ApproovFetchDiagnostics(ApproovTokenFetchResult *result) {
  NSMutableString *diagnostics = [NSMutableString string];
  if (result.ARC.length > 0)
    [diagnostics appendFormat:@", ARC %@", result.ARC];
  if (result.rejectionReasons.length > 0)
    [diagnostics appendFormat:@", rejection reasons %@", result.rejectionReasons];
  return diagnostics;
}

/**
 * Builds the regular expression that finds a substitution query parameter and
 * its value in a URL. The key is matched as a literal string, so that a key
 * such as "a.b" never matches another parameter.
 *
 * @param key is the query parameter key name
 * @return the regular expression, whose capture group 1 is the value, or nil
 */
static NSRegularExpression *ApproovQueryParamRegex(NSString *key) {
  NSString *pattern = [NSString
      stringWithFormat:@"[\\?&]%@=([^&;]+)", [NSRegularExpression escapedPatternForString:key]];
  return [NSRegularExpression regularExpressionWithPattern:pattern options:0 error:nil];
}

/**
 * Determines if a secure string fetch status leaves the value as the app wrote it:
 * UNKNOWN_KEY (no secure string has the key) and BAD_KEY (the SDK refuses the
 * value as a key). The package never checks a key itself, so a value such as a
 * token that the SDK refuses goes out unchanged.
 *
 * @param status is the secure string fetch status
 * @return the reason for the log, or nil if the status is not one of these
 */
static NSString *ApproovKeyLeftReason(ApproovTokenFetchStatus status) {
  if (status == ApproovTokenFetchStatusUnknownKey)
    return @"value is not a secure string key";
  if (status == ApproovTokenFetchStatusBadKey)
    return @"key refused by the SDK (BAD_KEY)";
  return nil;
}

/**
 * Determines if a header carries a value unchanged: only tab and printable
 * ASCII, and no space or tab at either end.
 *
 * @param value is the whole header value, after any required prefix
 * @return YES if a header carries the value unchanged
 */
static BOOL ApproovIsSafeHeaderValue(NSString *value) {
  for (NSUInteger i = 0; i < value.length; i++) {
    unichar c = [value characterAtIndex:i];
    if ((c != '\t') && ((c < 0x20) || (c > 0x7e)))
      return NO;
  }
  // a space or tab at either end is stripped by the receiver (RFC 9110
  // section 5.5), so the value would not arrive unchanged
  if (value.length > 0) {
    unichar first = [value characterAtIndex:0];
    unichar last = [value characterAtIndex:value.length - 1];
    if ((first == ' ') || (first == '\t') || (last == ' ') || (last == '\t'))
      return NO;
  }
  return YES;
}

/**
 * Determines if a URL carries a secure string unchanged in the given occurrence
 * of a query parameter, reading it back from the query of the URL as NSURL
 * parses it. A value that changes the structure of the URL, such as
 * one holding "&" or "#", is not carried unchanged.
 *
 * @param url is the URL with the secure string substituted
 * @param regex is the regular expression of the query parameter
 * @param occurrence is the index of the occurrence that was substituted
 * @param secureString is the secure string
 * @return YES if the URL carries the secure string as it is or percent-encoded
 */
static BOOL ApproovIsCarriedInQuery(NSString *url, NSRegularExpression *regex,
                                    NSUInteger occurrence, NSString *secureString) {
  NSURL *parsed = [NSURL URLWithString:url];
  if (parsed == nil)
    return NO;
  NSString *query = [NSURLComponents componentsWithURL:parsed resolvingAgainstBaseURL:NO]
                        .percentEncodedQuery;
  if (query == nil)
    return NO;
  NSString *stored = [@"?" stringByAppendingString:query];
  NSArray<NSTextCheckingResult *> *matches =
      [regex matchesInString:stored options:0 range:NSMakeRange(0, stored.length)];
  if (matches.count <= occurrence)
    return NO;
  NSString *value = [stored substringWithRange:[matches[occurrence] rangeAtIndex:1]];
  for (NSUInteger i = 0; i < value.length; i++) {
    unichar c = [value characterAtIndex:i];
    if ((c < 0x20) || (c > 0x7e))
      return NO;
  }
  return [value isEqualToString:secureString] ||
         [secureString isEqualToString:[value stringByRemovingPercentEncoding]];
}

/**
 * Gets a host as pins are looked up: lower case, with no trailing dot.
 *
 * @param host is the host
 * @return the normalised host
 */
static NSString *ApproovNormalisedHost(NSString *host) {
  NSString *normalised = [host lowercaseString];
  if ([normalised hasSuffix:@"."])
    normalised = [normalised substringToIndex:normalised.length - 1];
  return normalised;
}

/**
 * Determines whether a host is an Approov API domain: a key of the SDK pin set
 * other than the managed trust roots key "*", compared without regard to case or
 * a trailing dot. While the pins cannot be read no host is an Approov API domain.
 *
 * @param host is the request host
 * @return YES if the host is an Approov API domain, NO otherwise
 */
static BOOL ApproovIsApiHost(NSString *host) {
  NSDictionary<NSString *, NSArray<NSString *> *> *pins = [Approov getPins:@"public-key-sha256"];
  if (pins == nil)
    return NO;
  NSString *wanted = ApproovNormalisedHost(host);
  for (NSString *domain in pins) {
    if (![domain isEqualToString:@"*"] && [ApproovNormalisedHost(domain) isEqualToString:wanted])
      return YES;
  }
  return NO;
}

/**
 * Determines whether the pin set lists any Approov API domain. It lists none until
 * the SDK has received its first configuration, so until then no host can be told
 * apart from an Approov API domain.
 *
 * @return YES if the pin set lists an API domain, NO otherwise
 */
static BOOL ApproovHasApiHosts(void) {
  NSDictionary<NSString *, NSArray<NSString *> *> *pins = [Approov getPins:@"public-key-sha256"];
  for (NSString *domain in pins) {
    if (![domain isEqualToString:@"*"])
      return YES;
  }
  return NO;
}

/**
 * Gets the result for a request that a mutator aborted with an error: a retry for
 * an error of type "network", otherwise a failure, with the error description as
 * the message.
 *
 * @param request is the request
 * @param error is the error from the mutator
 * @param status is the fetch status, which gives the message if the error has none
 * @return the result of the interception
 */
static ApproovInterceptorResult *ApproovMutatorErrorResult(NSURLRequest *request, NSError *error,
                                                           ApproovTokenFetchStatus status) {
  NSString *errorType = [error.userInfo objectForKey:@"type"];
  ApproovInterceptorAction action = [errorType isEqualToString:@"network"]
                                        ? ApproovInterceptorActionRetry
                                        : ApproovInterceptorActionFail;
  NSString *message = [error localizedDescription];
  if ((message == nil) || ([message length] == 0))
    message = [Approov stringFromApproovTokenFetchStatus:status];
  return [ApproovInterceptorResult createWithRequest:request withAction:action withMessage:message];
}

/**
 * Logs by name each substitution header and query parameter that a request
 * carries and that keeps the value the app wrote, because the request may not
 * receive secure strings. A value is never logged.
 *
 * @param request is the request as the app made it
 * @param reason is why the request receives no secure strings
 * @param warn is YES to log a warning, for a configuration problem, NO to log at
 * debug level
 */
- (void)logPlaceholdersLeftIn:(NSURLRequest *)request
                       reason:(NSString *)reason
                         warn:(BOOL)warn {
  NSArray<NSString *> *headers;
  NSArray<NSString *> *queryKeys;
  @synchronized(configLock) {
    headers = [substitutionHeaders allKeys];
    queryKeys = [substitutionQueryParams allObjects];
  }
  for (NSString *header in headers) {
    if ([request valueForHTTPHeaderField:header] == nil)
      continue;
    if (warn)
      ApproovLogW(@"secure string not substituted in header %@: %@, placeholder left", header, reason);
    else
      ApproovLogD(@"secure string not substituted in header %@: %@, placeholder left", header, reason);
  }
  NSString *url = request.URL.absoluteString ?: @"";
  for (NSString *key in queryKeys) {
    NSRegularExpression *regex = ApproovQueryParamRegex(key);
    if ((regex == nil) ||
        ([regex firstMatchInString:url options:0 range:NSMakeRange(0, url.length)] == nil))
      continue;
    if (warn)
      ApproovLogW(@"secure string not substituted in query parameter %@: %@, placeholder left", key, reason);
    else
      ApproovLogD(@"secure string not substituted in query parameter %@: %@, placeholder left", key, reason);
  }
}

/**
 * Adds Approov to the given request. This involves fetching an Approov token
 * for the domain being accessed and adding an Approov token to the outgoing
 * header. This may also update the token if token binding is being used. Header
 * or query parameter values may also be substituted if this feature is enabled.
 * A return result shows if processing should continue or not and provides the
 * updated request.
 *
 * @param request is the request being updated
 * @return ApproovInterceptorResult providing the result of the update
 */
- (ApproovInterceptorResult *)interceptRequest:(NSURLRequest *)request {
  // one service mutator makes every decision for this request, even if another is
  // installed while it is processed; the result carries it for the later decisions
  ApproovMutatorSnapshot *mutator = [[ApproovServiceMutatorBridge shared] mutatorSnapshot];
  ApproovInterceptorResult *result = [self interceptRequest:request mutator:mutator];
  result.mutator = mutator;
  return result;
}

/**
 * Adds Approov to the given request, as interceptRequest: does, with every
 * decision made by the given service mutator.
 *
 * @param request is the request being updated
 * @param mutator is the service mutator of the request
 * @return ApproovInterceptorResult providing the result of the update
 */
- (ApproovInterceptorResult *)interceptRequest:(NSURLRequest *)request
                                       mutator:(ApproovMutatorSnapshot *)mutator {
  return [self interceptRequest:request mutator:mutator substituteQuery:YES];
}

/**
 * Adds Approov to the given request, as interceptRequest:mutator: does, but
 * substitutes no query parameter if substituteQuery is NO. A redirect target's
 * query is the server's, so none of its values is looked up or replaced.
 *
 * @param request is the request being updated
 * @param mutator is the service mutator of the request
 * @param substituteQuery is NO if the query is not the app's own
 * @return ApproovInterceptorResult providing the result of the update
 */
- (ApproovInterceptorResult *)interceptRequest:(NSURLRequest *)request
                                       mutator:(ApproovMutatorSnapshot *)mutator
                               substituteQuery:(BOOL)substituteQuery {
  // copy request into a form were it can be updated
  NSMutableURLRequest *updatedRequest = [request mutableCopy];

  // get the URL host domain
  NSString *host = updatedRequest.URL.host;
  if (host == nil) {
    ApproovLogE(@"request domain was missing or invalid");
    return [ApproovInterceptorResult
        createWithRequest:updatedRequest
               withAction:ApproovInterceptorActionFail
              withMessage:[Approov stringFromApproovTokenFetchStatus:
                                       ApproovTokenFetchStatusBadURL]];
  }

  // we always allow requests to "localhost" without Approov protection as can
  // be used for obtaining resources during development
  NSString *url = updatedRequest.URL.absoluteString;
  if ([host isEqualToString:@"localhost"]) {
    if (!suppressLoggingUnknownURL)
      ApproovLogD(@"localhost forwarded: %@", [ApproovService loggableURL:updatedRequest.URL]);
    return [ApproovInterceptorResult
        createWithRequest:updatedRequest
               withAction:ApproovInterceptorActionProceed
              withMessage:@"localhost forwarded"];
  }

#if DEBUG
  // In a debug build, also forward the loopback addresses used to reach the development
  // machine, such as Metro on 127.0.0.1. They are never Approov-protected and, being
  // cleartext, would otherwise cost a token fetch that returns BAD_URL. Release builds
  // do not skip them.
  static NSSet<NSString *> *debugDevelopmentHosts;
  static dispatch_once_t debugDevelopmentHostsOnce;
  dispatch_once(&debugDevelopmentHostsOnce, ^{
    debugDevelopmentHosts = [NSSet setWithObjects:@"127.0.0.1", @"::1", nil];
  });
  if ([debugDevelopmentHosts containsObject:host]) {
    if (!suppressLoggingUnknownURL)
      ApproovLogD(@"development host forwarded: %@", [ApproovService loggableURL:updatedRequest.URL]);
    return [ApproovInterceptorResult
        createWithRequest:updatedRequest
               withAction:ApproovInterceptorActionProceed
              withMessage:@"development host forwarded"];
  }
#endif

  // Protected request paths MUST await initialize(). There is no startup grace period.
  if (!isInitialized) {
    // Warn once with the guidance; later early requests (Metro's own traffic included) log
    // at debug so the warning is not repeated for every request.
    static dispatch_once_t uninitializedForwardReported;
    __block BOOL firstUninitializedForward = NO;
    dispatch_once(&uninitializedForwardReported, ^{ firstUninitializedForward = YES; });
    if (firstUninitializedForward)
      ApproovLogW(@"uninitialized forwarded (await ApproovService.initialize() before protected requests): %@", [ApproovService loggableURL:updatedRequest.URL]);
    else
      ApproovLogD(@"uninitialized forwarded: %@", [ApproovService loggableURL:updatedRequest.URL]);
    return [ApproovInterceptorResult
        createWithRequest:updatedRequest
               withAction:ApproovInterceptorActionProceed
              withMessage:@"uninitalized forwarded"];
  }

  if (!ApproovIsEnabled()) {
    // Bypass mode is worth seeing in production logs, but once, not for every request.
    static dispatch_once_t bypassForwardReported;
    __block BOOL firstBypassForward = NO;
    dispatch_once(&bypassForwardReported, ^{ firstBypassForward = YES; });
    if (firstBypassForward)
      ApproovLogI(@"Approov disabled (bypass mode) - forwarding request unprotected: %@", [ApproovService loggableURL:updatedRequest.URL]);
    else
      ApproovLogD(@"Approov disabled (bypass mode) - forwarding request unprotected: %@", [ApproovService loggableURL:updatedRequest.URL]);
    return [ApproovInterceptorResult
        createWithRequest:updatedRequest
               withAction:ApproovInterceptorActionProceed
              withMessage:@"approov disabled forwarded"];
  }

  // obtain a copy of the exclusion URL regular expressions in a thread safe way
  NSSet<NSString *> *exclusionURLs;
  @synchronized(configLock) {
    exclusionURLs = [[NSSet alloc] initWithSet:exclusionURLRegexs copyItems:NO];
  }

  // we just return with the existing URL if it matches any of the exclusion URL
  // regular expressions provided
  for (NSString *exclusionURL in exclusionURLs) {
    NSError *error = nil;
    NSRegularExpression *regex =
        [NSRegularExpression regularExpressionWithPattern:exclusionURL
                                                  options:0
                                                    error:&error];
    if (!error) {
      NSTextCheckingResult *match =
          [regex firstMatchInString:url
                            options:0
                              range:NSMakeRange(0, [url length])];
      if (match) {
        if (!suppressLoggingUnknownURL)
          ApproovLogD(@"excluded url: %@", [ApproovService loggableURL:updatedRequest.URL]);
        return [ApproovInterceptorResult
            createWithRequest:updatedRequest
                   withAction:ApproovInterceptorActionProceed
                  withMessage:@"URL excluded"];
      }
    }
  }

  // Fetching a token blocks the calling thread until the SDK answers, which can take
  // seconds on a poor network. On the main thread that freezes the UI and lets the iOS
  // watchdog kill the app (0x8badf00d), so Approov processing is skipped there and the
  // request is forwarded unmodified. Third-party SDKs such as Firebase can start
  // requests on the main queue, and their sessions are intercepted too.
  if ([NSThread isMainThread]) {
    // Warn once with the guidance; later main thread requests log at debug so the warning
    // is not repeated for every request.
    static dispatch_once_t mainThreadForwardReported;
    __block BOOL firstMainThreadForward = NO;
    dispatch_once(&mainThreadForwardReported, ^{ firstMainThreadForward = YES; });
    if (firstMainThreadForward)
      ApproovLogW(@"main thread request forwarded WITHOUT Approov protection (no token, "
                  @"no signing); a token fetch would block the main thread. Start "
                  @"protected requests from a background thread: %@", [ApproovService loggableURL:updatedRequest.URL]);
    else
      ApproovLogD(@"main thread request forwarded: %@", [ApproovService loggableURL:updatedRequest.URL]);
    return [ApproovInterceptorResult
        createWithRequest:updatedRequest
               withAction:ApproovInterceptorActionProceed
              withMessage:@"main thread forwarded"];
  }

  // update the data hash based on any token binding header
  @synchronized(configLock) {
    if (![bindingHeader isEqualToString:@""]) {
      NSString *headerValue = [request valueForHTTPHeaderField:bindingHeader];
      if (headerValue != nil) {
        [Approov setDataHashInToken:headerValue];
        ApproovLogD(@"setting data hash for binding header %@", bindingHeader);
      }
    }
  }

  // fetch the Approov token and log the result
  ApproovTokenFetchResult *result = [Approov fetchApproovTokenAndWait:url];
  ApproovRecordLastARC(result);
  if (!suppressLoggingUnknownURL ||
      ([result status] != ApproovTokenFetchStatusUnknownURL))
    ApproovLogD(@"token for %@: %@", [ApproovService loggableURL:updatedRequest.URL],
                [result loggableToken]);

  // log if a configuration update is received and call fetchConfig to clear the
  // update state
  if (result.isConfigChanged) {
    [Approov fetchConfig];
    ApproovLogD(@"dynamic configuration update received");
  }

  // process the token fetch result
  ApproovTokenFetchStatus status = [result status];

  // a failure status says nothing about the host, so a host that is not an
  // Approov API domain is treated like UNKNOWN_URL and the request is sent
  // untouched; the mutator is still consulted so that an app's own mutator may
  // abort it, while the standard decisions never do
  BOOL isFailure = (status != ApproovTokenFetchStatusSuccess) &&
                   (status != ApproovTokenFetchStatusUnknownURL) &&
                   (status != ApproovTokenFetchStatusUnprotectedURL);
  // the SDK lists no API domain until it has its first configuration, so until then
  // the host may well be one: if the app asked for the status in the token header, a
  // request the mutator lets proceed carries it. Read before the host is looked up,
  // so that a configuration that arrives in between counts
  BOOL statusBeforeConfiguration = isFailure && useApproovStatusIfNoToken && !ApproovHasApiHosts();
  BOOL proceedWithHeaders = NO;
  if (isFailure && !ApproovIsApiHost(host)) {
    @try {
      NSError *mutatorError = nil;
      if (![[ApproovServiceMutatorBridge shared]
              handleInterceptorFetchTokenResultIgnoringStandardDecisions:result
                                                                     url:url
                                                                 mutator:mutator
                                                            errorPointer:&mutatorError])
        return ApproovMutatorErrorResult(updatedRequest, mutatorError, status);
      // the call above does not give the decision, only whether the app's own mutator aborts
      if (statusBeforeConfiguration)
        proceedWithHeaders = [[ApproovServiceMutatorBridge shared]
            handleInterceptorFetchTokenResult:result
                                          url:url
                                      mutator:mutator
                                 errorPointer:nil];
    } @catch (NSException *exception) {
      return [ApproovInterceptorResult
          createWithRequest:updatedRequest
                 withAction:ApproovInterceptorActionFail
                withMessage:exception.reason];
    }
    if (!proceedWithHeaders) {
      ApproovLogD(@"token fetch for %@: %@, not an Approov API domain, proceeding untouched", host,
                  ApproovStatusName(status));
      BOOL isHostHTTPS = [[updatedRequest.URL.scheme lowercaseString] isEqualToString:@"https"];
      [self logPlaceholdersLeftIn:request
                           reason:(isHostHTTPS ? @"not an Approov API domain" : @"request is not https")
                             warn:(!isHostHTTPS || (status == ApproovTokenFetchStatusBadURL))];
      return [ApproovInterceptorResult
          createWithRequest:updatedRequest
                 withAction:ApproovInterceptorActionProceed
                withMessage:[Approov stringFromApproovTokenFetchStatus:status]];
    }
  }

  // the mutator decides whether the request proceeds with the Approov headers its
  // status allows, proceeds with none, or is aborted
  if (!proceedWithHeaders) {
    @try {
      NSError *mutatorError = nil;
      proceedWithHeaders = [[ApproovServiceMutatorBridge shared]
          handleInterceptorFetchTokenResult:result
                                        url:url
                                    mutator:mutator
                               errorPointer:&mutatorError];
      if (!proceedWithHeaders && (mutatorError != nil))
        return ApproovMutatorErrorResult(updatedRequest, mutatorError, status);
    } @catch (NSException *exception) {
      return [ApproovInterceptorResult
          createWithRequest:updatedRequest
                 withAction:ApproovInterceptorActionFail
                withMessage:exception.reason];
    }
  }

  // a host not added to Approov has nothing added or substituted, whatever the
  // mutator decided, and the mutator may send a request with a failure status
  // untouched, so it also carries no secure strings
  BOOL isHTTPS = [[updatedRequest.URL.scheme lowercaseString] isEqualToString:@"https"];
  if ((status == ApproovTokenFetchStatusUnknownURL) || (isFailure && !proceedWithHeaders)) {
    if (isFailure)
      ApproovLogD(@"token fetch for %@: %@, proceeding with no Approov header", host,
                  ApproovStatusName(status));
    [self logPlaceholdersLeftIn:request
                         reason:(isHTTPS ? [NSString stringWithFormat:@"token fetch status %@",
                                                                      ApproovStatusName(status)]
                                         : @"request is not https")
                           warn:(!isHTTPS || (status == ApproovTokenFetchStatusBadURL))];
    return [ApproovInterceptorResult
        createWithRequest:updatedRequest
               withAction:ApproovInterceptorActionProceed
              withMessage:[Approov stringFromApproovTokenFetchStatus:status]];
  }

  // a BAD_URL request or a request that is not https is not a protected channel, so
  // the mutator may let it proceed, but it is sent exactly as the app wrote it: no
  // token header, no trace header and no secure strings. With no token header there
  // is also nothing for the signer to sign
  if ((status == ApproovTokenFetchStatusBadURL) || !isHTTPS) {
    ApproovLogD(@"token fetch for %@: %@, %@, proceeding with no Approov header", host,
                ApproovStatusName(status), isHTTPS ? @"bad URL" : @"request is not https");
    [self logPlaceholdersLeftIn:request
                         reason:(isHTTPS ? [NSString stringWithFormat:@"token fetch status %@",
                                                                      ApproovStatusName(status)]
                                         : @"request is not https")
                           warn:(!isHTTPS || (status == ApproovTokenFetchStatusBadURL))];
    return [ApproovInterceptorResult
        createWithRequest:updatedRequest
               withAction:ApproovInterceptorActionProceed
              withMessage:[Approov stringFromApproovTokenFetchStatus:status]];
  }

  // the token and trace headers are added on any https request the mutator lets
  // proceed with them, except a secrets-only one (UNPROTECTED_URL). After a failure
  // status the token header holds an empty token, or the status name if
  // useApproovStatusIfNoToken is set, and the trace header is sent whenever the SDK
  // provides a trace ID, even an empty one, as evidence that Approov processing
  // occurred
  if (proceedWithHeaders && (status != ApproovTokenFetchStatusUnprotectedURL)) {
    NSString *tokenHeader;
    NSString *tokenPrefix;
    NSString *traceIDHeader;
    BOOL useStatus = useApproovStatusIfNoToken;
    @synchronized(configLock) {
      tokenHeader = approovTokenHeader;
      tokenPrefix = approovTokenPrefix ?: @"";
      traceIDHeader = approovTraceIDHeader;
    }
    NSString *token = result.token ?: @"";
    if ((token.length == 0) && useStatus)
      token = ApproovStatusName(status);
    if (isFailure)
      ApproovLogD(@"token fetch for %@: %@, %@", host, ApproovStatusName(status),
                  useStatus ? @"proceeding with the status in the token header"
                            : @"proceeding with an empty token header");
    if (tokenHeader.length != 0)
      [updatedRequest setValue:[tokenPrefix stringByAppendingString:token]
            forHTTPHeaderField:tokenHeader];
    NSString *traceID = result.traceID;
    if ((traceIDHeader.length != 0) && (traceID != nil))
      [updatedRequest setValue:traceID forHTTPHeaderField:traceIDHeader];
  }

  // secure strings are substituted only on a protected channel: an https request to
  // a token-protected API (SUCCESS) or a secrets-only API (UNPROTECTED_URL, a domain
  // added with no Approov token). Any other request keeps every placeholder as the
  // app wrote it, and no further fetch is made for it; a request that is not https
  // has already been sent on above, so the https check here is only a safeguard.
  if (((status != ApproovTokenFetchStatusSuccess) &&
       (status != ApproovTokenFetchStatusUnprotectedURL)) || !isHTTPS) {
    NSString *reason = isHTTPS
        ? [NSString stringWithFormat:@"token fetch status %@", ApproovStatusName(status)]
        : @"request is not https";
    [self logPlaceholdersLeftIn:request
                         reason:reason
                           warn:(!isHTTPS || (status == ApproovTokenFetchStatusBadURL))];
    return [ApproovInterceptorResult
        createWithRequest:updatedRequest
               withAction:ApproovInterceptorActionProceed
              withMessage:[Approov stringFromApproovTokenFetchStatus:status]];
  }

  // obtain a copy of the substitution headers in a thread safe way
  NSDictionary<NSString *, NSString *> *subsHeaders;
  @synchronized(configLock) {
    subsHeaders = [[NSDictionary alloc] initWithDictionary:substitutionHeaders
                                                 copyItems:NO];
  }

  // we now deal with any header substitutions, which may require further
  // fetches but these should be using cached results. A secure string that cannot
  // be fetched has its status name written in place of the placeholder, after any
  // required prefix, as evidence for the backend; UNKNOWN_KEY leaves the value as
  // the app wrote it, since it is not a secure string key, and so does BAD_KEY, a
  // value the SDK refuses as a key. A value is never logged.
  ApproovTokenFetchStatus tokenStatus = status;
  for (NSString *header in subsHeaders) {
    NSString *prefix = subsHeaders[header];
    NSString *value = [request valueForHTTPHeaderField:header];
    if ((value != nil) && (prefix != nil) && (value.length > prefix.length) &&
        (([prefix length] == 0) || [value hasPrefix:prefix])) {
      // the request contains the header we want to replace
      NSString *key = [value substringFromIndex:prefix.length];
      result = [Approov fetchSecureStringAndWait:key:nil];
      ApproovRecordLastARC(result);
      status = [result status];
      ApproovLogD(@"substituting header %@: %@", header, ApproovStatusName(status));
      NSError *mutatorError = nil;
      BOOL shouldSubstitute = [[ApproovServiceMutatorBridge shared]
          handleInterceptorHeaderSubstitutionResult:result
                                            header:header
                                           mutator:mutator
                                      errorPointer:&mutatorError];
      if (!shouldSubstitute && (mutatorError != nil))
        return ApproovMutatorErrorResult(updatedRequest, mutatorError, status);
      NSString *secureString = result.secureString;
      if (shouldSubstitute && (secureString.length > 0)) {
        if (!ApproovIsSafeHeaderValue([prefix stringByAppendingString:secureString])) {
          // a value a header cannot carry leaves the placeholder and is never logged
          ApproovLogW(@"secure string not substituted in header %@: invalid character in value, "
                      @"placeholder left", header);
        } else {
          // update the header value with the actual secret
          [updatedRequest setValue:[NSString stringWithFormat:@"%@%@", prefix, secureString]
                forHTTPHeaderField:header];
        }
      } else if ((status != ApproovTokenFetchStatusSuccess) && (ApproovKeyLeftReason(status) == nil)) {
        ApproovLogD(@"secure string not substituted in header %@: secure string fetch status %@%@, "
                    @"status sent in its place", header, ApproovStatusName(status),
                    ApproovFetchDiagnostics(result));
        [updatedRequest setValue:[NSString stringWithFormat:@"%@%@", prefix, ApproovStatusName(status)]
              forHTTPHeaderField:header];
      } else {
        ApproovLogD(@"secure string not substituted in header %@: %@, placeholder left", header,
                    ApproovKeyLeftReason(status) ?: @"no secure string");
      }
    }
  }

  // obtain a copy of the substitution query parameter in a thread safe way
  NSSet<NSString *> *subsQueryParams;
  @synchronized(configLock) {
    subsQueryParams = [[NSSet alloc] initWithSet:substitutionQueryParams
                                       copyItems:NO];
  }

  // we now deal with any query parameter substitutions, which may require
  // further fetches but these should be using cached results. Every occurrence of
  // a parameter in the query is substituted, each value looked up as its own key,
  // and the search is confined to the query after the first '?' and before any '#'
  NSString *originalURL = url;
  if (!substituteQuery)
    subsQueryParams = [NSSet set];
  for (NSString *key in subsQueryParams) {
    NSRegularExpression *regex = ApproovQueryParamRegex(key);
    if (regex == nil) {
      return [ApproovInterceptorResult
          createWithRequest:updatedRequest
                 withAction:ApproovInterceptorActionFail
                withMessage:@"Approov query parameter substitution regex error"];
    }
    NSUInteger occurrence = 0;
    // a '?' after the first '#' is in the fragment, so the URL has no query
    NSUInteger queryAt = [url rangeOfString:@"?"].location;
    NSUInteger fragmentAt = [url rangeOfString:@"#"].location;
    NSUInteger from = ((fragmentAt != NSNotFound) && (queryAt != NSNotFound) && (queryAt > fragmentAt))
                          ? NSNotFound
                          : queryAt;
    while (from != NSNotFound) {
      NSRange hash = [url rangeOfString:@"#" options:0 range:NSMakeRange(from, url.length - from)];
      NSUInteger end = (hash.location == NSNotFound) ? url.length : hash.location;
      NSTextCheckingResult *match = [regex firstMatchInString:url
                                                      options:0
                                                        range:NSMakeRange(from, end - from)];
      if (match == nil)
        break;
      // the request contains the query parameter we want to replace
      NSRange valueRange = [match rangeAtIndex:1];
      from = NSMaxRange(valueRange);
      NSString *matchText = [url substringWithRange:valueRange];
      result = [Approov fetchSecureStringAndWait:matchText:nil];
      ApproovRecordLastARC(result);
      status = [result status];
      ApproovLogD(@"substituting query parameter %@: %@", key, ApproovStatusName(status));
      NSError *mutatorError = nil;
      BOOL shouldSubstitute = [[ApproovServiceMutatorBridge shared]
          handleInterceptorQueryParamSubstitutionResult:result
                                               queryKey:key
                                                mutator:mutator
                                           errorPointer:&mutatorError];
      if (!shouldSubstitute && (mutatorError != nil))
        return ApproovMutatorErrorResult(updatedRequest, mutatorError, status);
      NSString *secureString = result.secureString;
      if (shouldSubstitute && (secureString.length > 0)) {
        // substitute this occurrence and read it back from the URL, leaving the
        // placeholder if the URL would not carry the value unchanged
        NSString *candidate = [url stringByReplacingCharactersInRange:valueRange
                                                           withString:secureString];
        if (ApproovIsCarriedInQuery(candidate, regex, occurrence, secureString)) {
          url = candidate;
          from = valueRange.location + secureString.length;
        } else {
          ApproovLogW(@"secure string not substituted in query parameter %@: value cannot be carried "
                      @"in the URL, placeholder left", key);
        }
      } else if ((status != ApproovTokenFetchStatusSuccess) && (ApproovKeyLeftReason(status) == nil)) {
        ApproovLogD(@"secure string not substituted in query parameter %@: secure string fetch "
                    @"status %@%@, status sent in its place", key, ApproovStatusName(status),
                    ApproovFetchDiagnostics(result));
        NSString *statusName = ApproovStatusName(status);
        url = [url stringByReplacingCharactersInRange:valueRange withString:statusName];
        from = valueRange.location + statusName.length;
      } else {
        ApproovLogD(@"secure string not substituted in query parameter %@: %@, placeholder left", key,
                    ApproovKeyLeftReason(status) ?: @"no secure string");
      }
      occurrence++;
    }
  }
  if (![url isEqualToString:originalURL]) {
    // every value written was read back from a URL that parses, so this one does
    NSURL *substitutedURL = [NSURL URLWithString:url];
    if (substitutedURL != nil)
      [updatedRequest setURL:substitutedURL];
  }

  // return the updated request
  return [ApproovInterceptorResult
      createWithRequest:updatedRequest
             withAction:ApproovInterceptorActionProceed
            withMessage:[Approov stringFromApproovTokenFetchStatus:tokenStatus]];
}

// Subject Public Key Info (SPKI) headers for public keys' type and size. Only
// RSA-2048, RSA-4096, EC-256 and EC-384 are supported
static NSDictionary<NSString *, NSDictionary<NSNumber *, NSData *> *> *sSPKIHeaders;

/**
 * Initialize the SPKI header constants.
 */
- (void)initializePublicKeyHeaders {
  const unsigned char rsa2048SPKIHeader[] = {
      0x30, 0x82, 0x01, 0x22, 0x30, 0x0d, 0x06, 0x09, 0x2a, 0x86, 0x48, 0x86,
      0xf7, 0x0d, 0x01, 0x01, 0x01, 0x05, 0x00, 0x03, 0x82, 0x01, 0x0f, 0x00};
  const unsigned char rsa3072SPKIHeader[] = {
      0x30, 0x82, 0x01, 0xA2, 0x30, 0x0D, 0x06, 0x09, 0x2A, 0x86, 0x48, 0x86,
      0xF7, 0x0D, 0x01, 0x01, 0x01, 0x05, 0x00, 0x03, 0x82, 0x01, 0x8F, 0x00};
  const unsigned char rsa4096SPKIHeader[] = {
      0x30, 0x82, 0x02, 0x22, 0x30, 0x0d, 0x06, 0x09, 0x2a, 0x86, 0x48, 0x86,
      0xf7, 0x0d, 0x01, 0x01, 0x01, 0x05, 0x00, 0x03, 0x82, 0x02, 0x0f, 0x00};
  const unsigned char ecdsaSecp256r1SPKIHeader[] = {
      0x30, 0x59, 0x30, 0x13, 0x06, 0x07, 0x2a, 0x86, 0x48,
      0xce, 0x3d, 0x02, 0x01, 0x06, 0x08, 0x2a, 0x86, 0x48,
      0xce, 0x3d, 0x03, 0x01, 0x07, 0x03, 0x42, 0x00};
  const unsigned char ecdsaSecp384r1SPKIHeader[] = {
      0x30, 0x76, 0x30, 0x10, 0x06, 0x07, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x02,
      0x01, 0x06, 0x05, 0x2b, 0x81, 0x04, 0x00, 0x22, 0x03, 0x62, 0x00};
  sSPKIHeaders = @{
    (NSString *)kSecAttrKeyTypeRSA : @{
      @2048 : [NSData dataWithBytes:rsa2048SPKIHeader
                             length:sizeof(rsa2048SPKIHeader)],
      @3072 : [NSData dataWithBytes:rsa3072SPKIHeader
                             length:sizeof(rsa3072SPKIHeader)],
      @4096 : [NSData dataWithBytes:rsa4096SPKIHeader
                             length:sizeof(rsa4096SPKIHeader)]
    },
    (NSString *)kSecAttrKeyTypeECSECPrimeRandom : @{
      @256 : [NSData dataWithBytes:ecdsaSecp256r1SPKIHeader
                            length:sizeof(ecdsaSecp256r1SPKIHeader)],
      @384 : [NSData dataWithBytes:ecdsaSecp384r1SPKIHeader
                            length:sizeof(ecdsaSecp384r1SPKIHeader)]
    }
  };
}

/**
 * Gets the subject public key info (SPKI) header depending on a public key's
 * type and size.
 *
 * @param publicKey is the public key being analyzed
 * @return NSData* of the coresponding SPKI header that will be used or nil if
 * not supported
 */
- (NSData *)publicKeyInfoHeaderForKey:(SecKeyRef)publicKey {
  CFDictionaryRef publicKeyAttributes = SecKeyCopyAttributes(publicKey);
  NSString *keyType =
      CFDictionaryGetValue(publicKeyAttributes, kSecAttrKeyType);
  NSNumber *keyLength =
      CFDictionaryGetValue(publicKeyAttributes, kSecAttrKeySizeInBits);
  NSData *aSPKIHeader = sSPKIHeaders[keyType][keyLength];
  CFRelease(publicKeyAttributes);
  return aSPKIHeader;
}

/**
 * Gets a certificate's Subject Public Key Info (SPKI).
 *
 * @param certificate is the certificate being analyzed
 * @return NSData* of the SPKI certificate information or nil if an error
 */
- (NSData *)publicKeyInfoOfCertificate:(SecCertificateRef)certificate {
  // get the public key from the certificate
  SecKeyRef publicKey = nil;
  if (@available(iOS 12.0, *)) {
    publicKey = SecCertificateCopyKey(certificate);
  } else {
    // from TrustKit
    // https://github.com/datatheorem/TrustKit/blob/master/TrustKit/Pinning/TSKSPKIHashCache.m
    // lines 221-234: Create an X509 trust using the using the certificate
    SecTrustRef trust;
    SecPolicyRef policy = SecPolicyCreateBasicX509();
    OSStatus status =
        SecTrustCreateWithCertificates(certificate, policy, &trust);
    if (status != errSecSuccess) {
      ApproovLogE(@"SecTrustCreateWithCertificates failed");
      CFRelease(policy);
      CFRelease(trust);
      return nil;
    }

    // get a public key reference for the certificate from the trust
    SecTrustResultType result;
    status = SecTrustEvaluate(trust, &result);
    if (status != errSecSuccess) {
      ApproovLogE(@"SecTrustEvaluate failed");
      CFRelease(policy);
      CFRelease(trust);
      return nil;
    }
    publicKey = SecTrustCopyPublicKey(trust);
    CFRelease(policy);
    CFRelease(trust);
  }

  // exit early if no public key was obtained
  if (publicKey == nil) {
    ApproovLogE(@"public key of certificate not obtained");
    return nil;
  }

  // get the SPKI header depending on the public key's type and size
  NSData *spkiHeader = [self publicKeyInfoHeaderForKey:publicKey];
  if (spkiHeader == nil) {
    ApproovLogE(@"cannot create SPKI header");
    CFRelease(publicKey);
    return nil;
  }

  // combine the public key header and the public key data to form the public
  // key info
  CFDataRef publicKeyData = SecKeyCopyExternalRepresentation(publicKey, nil);
  if (publicKeyData == nil)
    return nil;
  NSMutableData *publicKeyInfo = [NSMutableData dataWithData:spkiHeader];
  [publicKeyInfo appendData:(__bridge NSData *_Nonnull)(publicKeyData)];
  CFRelease(publicKeyData);
  return [NSData dataWithData:publicKeyInfo];
}

/**
 * Verifies pins usings the dynamic certificate public key pins provided by
 * Approov.
 *
 * @param serverTrust provides the trust information extracted from the TLS
 * negotiation
 * @param host is the domain name being connected to
 * @return the trust decision made
 */
- (ApproovTrustDecision)verifyPins:(SecTrustRef)serverTrust
                           forHost:(NSString *)host {
  // check we have a server trust
  if (!serverTrust) {
    ApproovLogE(@"verifyPins check missing server trust");
    return ApproovTrustDecisionBlock;
  }

  // check we have a host
  if (!host) {
    ApproovLogE(@"verifyPins check missing host");
    return ApproovTrustDecisionBlock;
  }

  // check the validity of the server trust
  SecTrustResultType result;
  OSStatus status = SecTrustEvaluate(serverTrust, &result);
  if (status != errSecSuccess) {
    ApproovLogE(@"verifyPins failed server certificate validation");
    return ApproovTrustDecisionBlock;
  } else if ((result != kSecTrustResultUnspecified) &&
             (result != kSecTrustResultProceed)) {
    ApproovLogE(@"verifyPins failed server trust validation");
    return ApproovTrustDecisionBlock;
  }

  // if the Approov SDK is not initialized then there are no pins so we proceed
  if (!ApproovIsEnabled()) {
    ApproovLogD(@"verifyPins for %@ called while Approov is disabled", host);
    return ApproovTrustDecisionNotPinned;
  }

  // get the Approov pins for the host domain, looked up without regard to case or
  // a trailing dot, as the host of a URL may carry either
  NSDictionary<NSString *, NSArray<NSString *> *> *approovPins =
      [Approov getPins:@"public-key-sha256"];
  NSString *wantedHost = ApproovNormalisedHost(host);
  NSArray<NSString *> *pinsForHost = nil;
  for (NSString *domain in approovPins) {
    if (![domain isEqualToString:@"*"] && [ApproovNormalisedHost(domain) isEqualToString:wantedHost]) {
      pinsForHost = approovPins[domain];
      break;
    }
  }
  BOOL isAddedDomain = (pinsForHost != nil);

  // if there are no pins for the domain (but the host is present) then use any
  // managed trust roots instead
  if ((pinsForHost != nil) && [pinsForHost count] == 0)
    pinsForHost = approovPins[@"*"];

  // if we are not pinning then we consider this level of trust to be acceptable
  if ((pinsForHost == nil) || [pinsForHost count] == 0) {
    if (isAddedDomain) {
      // a domain added to Approov with no pins and no managed trust roots is a
      // configuration problem worth one warning per host
      static NSMutableSet<NSString *> *unpinnedAddedHosts = nil;
      static dispatch_once_t unpinnedAddedHostsOnce;
      dispatch_once(&unpinnedAddedHostsOnce, ^{ unpinnedAddedHosts = [NSMutableSet set]; });
      BOOL firstForHost = NO;
      @synchronized(unpinnedAddedHosts) {
        if (![unpinnedAddedHosts containsObject:wantedHost]) {
          [unpinnedAddedHosts addObject:wantedHost];
          firstForHost = YES;
        }
      }
      if (firstForHost)
        ApproovLogW(@"verifyPins host %@ is added to Approov but has no pins", host);
      else
        ApproovLogD(@"verifyPins host %@ is added to Approov but has no pins", host);
    } else {
      ApproovLogD(@"verifyPins host %@ not pinned", host);
    }
    return ApproovTrustDecisionNotPinned;
  }

  // get the certificate chain count
  int certCountInChain = (int)SecTrustGetCertificateCount(serverTrust);
  int indexCurrentCert = 0;
  while (indexCurrentCert < certCountInChain) {
    // get the certificate
    SecCertificateRef serverCert =
        SecTrustGetCertificateAtIndex(serverTrust, indexCurrentCert);
    if (serverCert == nil) {
      ApproovLogE(@"verifyPins check failed to read certificate from chain");
      return ApproovTrustDecisionBlock;
    }

    // get the subject public key info from the certificate - we just ignore the
    // certificate if we cannot obtain this in case it is a certificate type
    // that is not supported but is not pinned to anyway
    NSData *publicKeyInfo = [self publicKeyInfoOfCertificate:serverCert];
    if (publicKeyInfo == nil) {
      ApproovLogE(
          @"verifyPins check failed creation of public key information");
    } else {
      // compute the SHA-256 hash of the public key info and base64 encode the
      // result
      CC_SHA256_CTX shaCtx;
      CC_SHA256_Init(&shaCtx);
      CC_SHA256_Update(&shaCtx, (void *)[publicKeyInfo bytes],
                       (unsigned)publicKeyInfo.length);
      unsigned char publicKeyHash[CC_SHA256_DIGEST_LENGTH] = {
          '\0',
      };
      CC_SHA256_Final(publicKeyHash, &shaCtx);
      NSString *publicKeyHashB64 =
          [[NSData dataWithBytes:publicKeyHash length:CC_SHA256_DIGEST_LENGTH]
              base64EncodedStringWithOptions:0];

      // match pins on the receivers host
      for (NSString *pinHashB64 in pinsForHost) {
        if ([pinHashB64 isEqualToString:publicKeyHashB64]) {
          ApproovLogD(
              @"verifyPins for %@ matched public key pin %@ from %d pins", host,
              pinHashB64, [pinsForHost count]);
          return ApproovTrustDecisionAllow;
        }
      }
    }

    // move to the next certificate in the chain
    indexCurrentCert++;
  }

  // the presented public key did not match any of the pins
  ApproovLogE(@"verifyPins for %@ failed to match one of %d pins", host,
              [pinsForHost count]);
  return ApproovTrustDecisionBlock;
}

+ (BOOL)sharedUseApproovStatusIfNoToken {
  return useApproovStatusIfNoToken;
}

+ (ApproovService *)sharedService {
  @synchronized([ApproovService class]) {
    return sharedApproovService;
  }
}

+ (NSString *)sharedTokenHeader {
  @synchronized(configLock) {
    return approovTokenHeader;
  }
}

+ (NSString *)sharedTraceIDHeader {
  @synchronized(configLock) {
    return approovTraceIDHeader;
  }
}

+ (NSMutableSet<NSString *> *)sharedExclusionURLRegexs {
  return exclusionURLRegexs;
}

/**
 * Stub for Android client recovery. Not needed on iOS, so it just resolves
 * true.
 */
RCT_EXPORT_METHOD(updateClientFactory : (BOOL)wrapExisting resolve : (
    RCTPromiseResolveBlock)resolve rejecter : (RCTPromiseRejectBlock)reject) {
  ApproovLogI(@"updateClientFactory (iOS stub) called with wrapExisting: %@",
              wrapExisting ? @"YES" : @"NO");
  resolve(@YES);
}

/**
 * Gets a URL for the log, without its user info, query or fragment, which can
 * hold secrets.
 *
 * @param url is the URL
 * @return the URL without user info, query or fragment
 */
+ (NSString *)loggableURL:(NSURL *)url {
  NSURLComponents *components = (url != nil)
      ? [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:NO] : nil;
  if (components == nil)
    return @"";
  components.user = nil;
  components.password = nil;
  components.query = nil;
  components.fragment = nil;
  return components.string ?: @"";
}

+ (BOOL)sharedApproovEnabled {
  return ApproovIsEnabled();
}

+ (NSString *)getInstallMessageSignature:(NSString *)message {
  return [Approov getInstallMessageSignature:message];
}

+ (NSString *)getAccountMessageSignature:(NSString *)message {
  return [Approov getMessageSignature:message];
}

RCT_EXPORT_METHOD(fetchWithApproov : (NSString *)url options : (NSDictionary *)
                      options resolver : (RCTPromiseResolveBlock)
                          resolve rejecter : (RCTPromiseRejectBlock)reject) {
  // 1. Run in background to avoid blocking the JS thread (fetchTokenAndWait is
  // blocking)
  dispatch_async(
      dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        // 2. Build the basic request from JS inputs
        NSURL *parsedURL = [NSURL URLWithString:url];
        if (parsedURL == nil || parsedURL.scheme == nil ||
            parsedURL.host == nil) {
          NSError *error =
              [[NSError alloc] initWithDomain:@"io.approov.reactnative"
                                         code:0
                                     userInfo:[self errorUserInfo:NO]];
          NSString *details =
              [NSString stringWithFormat:@"invalid URL supplied to "
                                         @"fetchWithApproov: %@",
                                         url ?: @"(null)"];
          reject(@"bad_url", details, error);
          return;
        }
        void (^rejectBadRequest)(NSString *) = ^(NSString *details) {
          NSError *error =
              [[NSError alloc] initWithDomain:@"io.approov.reactnative"
                                         code:0
                                     userInfo:[self errorUserInfo:NO]];
          reject(@"bad_request", details, error);
        };
        NSMutableURLRequest *request =
            [NSMutableURLRequest requestWithURL:parsedURL];
        request.HTTPMethod = @"GET";

        id methodValue = options[@"method"];
        if (methodValue != nil && methodValue != [NSNull null]) {
          if (![methodValue isKindOfClass:[NSString class]]) {
            rejectBadRequest(
                @"fetchWithApproov method must be a string when provided");
            return;
          }
          NSString *method = [(NSString *)methodValue
              stringByTrimmingCharactersInSet:
                  [NSCharacterSet whitespaceAndNewlineCharacterSet]];
          if (method.length != 0)
            request.HTTPMethod = method;
        }

        id headersValue = options[@"headers"];
        if (headersValue != nil && headersValue != [NSNull null]) {
          if (![headersValue isKindOfClass:[NSDictionary class]]) {
            rejectBadRequest(
                @"fetchWithApproov headers must be an object when provided");
            return;
          }
          NSMutableDictionary<NSString *, NSString *> *headers =
              [[NSMutableDictionary alloc] init];
          for (id key in [(NSDictionary *)headersValue allKeys]) {
            id value = [(NSDictionary *)headersValue objectForKey:key];
            if (![key isKindOfClass:[NSString class]]) {
              rejectBadRequest(
                  @"fetchWithApproov header names must be strings");
              return;
            }
            if (value == nil || value == [NSNull null])
              continue;
            if (![value isKindOfClass:[NSString class]]) {
              rejectBadRequest(
                  @"fetchWithApproov header values must be strings");
              return;
            }
            headers[(NSString *)key] = (NSString *)value;
          }
          request.allHTTPHeaderFields = headers;
        }

        id bodyValue = options[@"body"];
        if (bodyValue != nil && bodyValue != [NSNull null]) {
          if (![bodyValue isKindOfClass:[NSString class]]) {
            rejectBadRequest(
                @"fetchWithApproov body must be a string when provided");
            return;
          }
          request.HTTPBody =
              [(NSString *)bodyValue dataUsingEncoding:NSUTF8StringEncoding];
        }

        // 3. Add ALL Approov protections (Token, Signature, TraceIDs, Headers)
        ApproovInterceptorResult *result = [self interceptRequest:request];
        switch (result.action) {
        case ApproovInterceptorActionProceed:
          break;
        case ApproovInterceptorActionRetry:
          // Mirror swizzled behavior and avoid sending any outbound request.
          resolve(@{
            @"status" : @503,
            @"headers" : @{},
            @"body" : result.message ?: @"Approov retry"
          });
          return;
        case ApproovInterceptorActionFail:
        default:
          reject(@"approov_error",
                 result.message ?: @"Approov request blocked by interceptor",
                 nil);
          return;
        }

        // Apply mutator post-processing (e.g. message signing) to mirror the
        // swizzled interception pipeline.
        NSMutableURLRequest *finalRequest = [result.request mutableCopy];
        NSError *mutatorError = nil;
        BOOL mutatorSucceeded =
            [[ApproovServiceMutatorBridge shared]
                processRequest:finalRequest
                   tokenHeader:[ApproovService sharedTokenHeader]
                 traceIDHeader:[ApproovService sharedTraceIDHeader]
                       mutator:result.mutator
                  errorPointer:&mutatorError];
        if (!mutatorSucceeded) {
          reject(@"approov_error",
                 mutatorError.localizedDescription ?:
                     @"Approov request failed during mutator processing",
                 mutatorError);
          return;
        }
        // Remember the app's own headers and URL so a redirect can take back out
        // everything Approov added, as for intercepted sessions. Without this a
        // redirect to another host would carry the token, signature and
        // substituted secrets issued for this one.
        [PinningURLSessionDelegate recordPreApproovRequest:request
                                        onProcessedRequest:finalRequest
                                                   mutator:result.mutator];

        // 4. Create an isolated, unswizzled NSURLSession with our Pinning
        // Delegate
        PinningURLSessionDelegate *pinningDelegate =
            [[PinningURLSessionDelegate alloc] initWithDelegate:nil
                                                 approovService:self];
        NSURLSession *session = [NSURLSession
            sessionWithConfiguration:[NSURLSessionConfiguration
                                         defaultSessionConfiguration]
                            delegate:pinningDelegate
                       delegateQueue:nil];

        // 5. Execute the highly protected request natively
        NSURLSessionDataTask *task = [session
            dataTaskWithRequest:finalRequest
              completionHandler:^(NSData *data, NSURLResponse *response,
                                  NSError *error) {
                [session finishTasksAndInvalidate];
                if (error) {
                  reject(@"network_error", error.localizedDescription, error);
                  return;
                }

                NSHTTPURLResponse *httpResponse = (NSHTTPURLResponse *)response;
                NSString *bodyString =
                    [[NSString alloc] initWithData:data
                                          encoding:NSUTF8StringEncoding];

                // 6. Return the response back to JavaScript
                resolve(@{
                  @"status" : @(httpResponse.statusCode),
                  @"headers" : httpResponse.allHeaderFields ?: @{},
                  @"body" : bodyString ?: @""
                });
              }];

        [task resume];
      });
}

/**
 * Exposes the native Approov logging facility to Javascript.
 *
 * @param message the string message to log natively
 * @param level   the integer log level (e.g., ApproovLogLevelInfo)
 */
RCT_EXPORT_METHOD(logMessage : (NSString *)message level : (NSInteger)level) {
  NSString *msg = message ? message : @"null";
  switch (level) {
  case APPROOV_EXTREME:
    ApproovLogX(@"JS: %@", msg);
    break;
  case APPROOV_DEBUG:
    ApproovLogD(@"JS: %@", msg);
    break;
  case APPROOV_INFO:
    ApproovLogI(@"JS: %@", msg);
    break;
  case APPROOV_WARN:
    ApproovLogW(@"JS: %@", msg);
    break;
  case APPROOV_ERROR:
    ApproovLogE(@"JS: %@", msg);
    break;
  default:
    ApproovLogI(@"JS: %@", msg);
    break;
  }
}

@end
