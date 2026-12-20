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

#import "ApproovPinningDelegate.h"
#import "ApproovMockURLProtocol.h"
#import "ApproovUtils.h"
#import <CommonCrypto/CommonCrypto.h>
#if SWIFT_PACKAGE
@import approov_service_react_native;
#elif __has_include(                                                             \
    <approov_service_react_native/approov_service_react_native-Swift.h>)
#import <approov_service_react_native/approov_service_react_native-Swift.h>
#elif __has_include("approov_service_react_native-Swift.h")
#import "approov_service_react_native-Swift.h"
#else
// Fallback if the module name is different
#import <approov_service_react_native_Swift.h>
#endif

@interface PinningURLSessionDelegate ()

// the ApproovService that is able to interpret the trust decisions against the
// dynamic pins
@property(nonatomic, strong, nullable) ApproovService *approovService;

// the original delegate to which non-authentication calls are passed
@property(nullable) id<NSURLSessionDataDelegate> originalDelegate;

@end

// NSURLProtocol property keys holding a request's state before Approov
// processed it
static NSString *const kApproovPreRequestHeadersKey =
    @"io.approov.reactnative.preApproovHeaders";
static NSString *const kApproovPreRequestURLKey =
    @"io.approov.reactnative.preApproovURL";
// NSURLProtocol property key holding the URL the app built. It is kept the same
// on every redirect, so only a redirect back to that URL has its query
// parameters substituted, never a redirect target that the server chose.
static NSString *const kApproovAppURLKey =
    @"io.approov.reactnative.appURL";
// NSURLProtocol property keys holding what Approov applied to it
static NSString *const kApproovAppliedHeadersKey =
    @"io.approov.reactnative.approovAppliedHeaders";
static NSString *const kApproovAppliedURLKey =
    @"io.approov.reactnative.approovAppliedURL";
// NSURLProtocol property key holding the identifier of the service mutator that
// processed it, so a redirect is decided by the same mutator
static NSString *const kApproovMutatorKey =
    @"io.approov.reactnative.approovMutator";

// SHA-256 of a value with surrounding whitespace removed, as lowercase hex. The
// record keeps digests of what Approov applied, not the values: NSURLProtocol
// properties travel with the request into every URL protocol (including
// network inspectors) and are archived with it, and the applied values include
// the token, signatures and substituted secrets.
static NSString *ApproovValueDigest(NSString *value) {
  NSString *trimmed = [value stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
  NSData *data = [trimmed dataUsingEncoding:NSUTF8StringEncoding];
  unsigned char digest[CC_SHA256_DIGEST_LENGTH];
  CC_SHA256(data.bytes, (CC_LONG)data.length, digest);
  NSMutableString *hex = [NSMutableString stringWithCapacity:CC_SHA256_DIGEST_LENGTH * 2];
  for (int i = 0; i < CC_SHA256_DIGEST_LENGTH; i++)
    [hex appendFormat:@"%02x", digest[i]];
  return hex;
}

// Takes the value Approov applied back out of a header value that still carries
// it, whole or as a run of its comma-separated parts (a value appended later is
// joined with a comma, and an applied value may itself contain commas), putting
// the app's value in its place or dropping it if the app had none. The applied
// value is known only by its digest. Returns NO if the value does not carry it.
static BOOL ApproovUndoAppliedValue(NSString *carried, NSString *appliedDigest,
                                    NSString *_Nullable appValue,
                                    NSString *_Nullable *_Nonnull result) {
  NSCharacterSet *ws = [NSCharacterSet whitespaceCharacterSet];
  NSArray<NSString *> *parts = [carried componentsSeparatedByString:@","];
  for (NSUInteger first = 0; first < parts.count; first++) {
    for (NSUInteger last = first; last < parts.count; last++) {
      NSString *run = [[parts subarrayWithRange:NSMakeRange(first, last - first + 1)]
          componentsJoinedByString:@","];
      if (![ApproovValueDigest(run) isEqualToString:appliedDigest])
        continue;
      NSMutableArray<NSString *> *kept = [NSMutableArray array];
      for (NSUInteger i = 0; i < first; i++)
        [kept addObject:[parts[i] stringByTrimmingCharactersInSet:ws]];
      if (appValue != nil)
        [kept addObject:appValue];
      for (NSUInteger i = last + 1; i < parts.count; i++)
        [kept addObject:[parts[i] stringByTrimmingCharactersInSet:ws]];
      *result = kept.count > 0 ? [kept componentsJoinedByString:@","] : nil;
      return YES;
    }
  }
  return NO;
}

// Case-insensitive header lookup in a header dictionary
static NSString *_Nullable ApproovHeaderLookup(NSDictionary<NSString *, NSString *> *headers,
                                               NSString *name) {
  NSString *value = headers[name];
  if (value != nil)
    return value;
  for (NSString *key in headers) {
    if ([key caseInsensitiveCompare:name] == NSOrderedSame)
      return headers[key];
  }
  return nil;
}

@implementation PinningURLSessionDelegate

+ (void)recordPreApproovRequest:(NSURLRequest *)original
             onProcessedRequest:(NSMutableURLRequest *)processed
                        mutator:(ApproovMutatorSnapshot *)mutator {
  // Callers pass the request with any earlier record already undone and
  // removed, so it holds the app's own values.
  [NSURLProtocol setProperty:(original.allHTTPHeaderFields ?: @{})
                      forKey:kApproovPreRequestHeadersKey
                   inRequest:processed];
  NSString *url = original.URL.absoluteString;
  if (url != nil) {
    [NSURLProtocol setProperty:url
                        forKey:kApproovPreRequestURLKey
                     inRequest:processed];
    [NSURLProtocol setProperty:url forKey:kApproovAppURLKey inRequest:processed];
  } else {
    [NSURLProtocol removePropertyForKey:kApproovPreRequestURLKey
                              inRequest:processed];
    [NSURLProtocol removePropertyForKey:kApproovAppURLKey inRequest:processed];
  }
  // Digests of the headers and URL the processed request carries, so a
  // request built from it later can be told apart from changes made
  // afterwards by the app.
  NSMutableDictionary<NSString *, NSString *> *applied = [NSMutableDictionary dictionary];
  [processed.allHTTPHeaderFields enumerateKeysAndObjectsUsingBlock:^(NSString *name, NSString *value, BOOL *stop) {
    applied[name] = ApproovValueDigest(value);
  }];
  [NSURLProtocol setProperty:applied forKey:kApproovAppliedHeadersKey inRequest:processed];
  NSString *processedURL = processed.URL.absoluteString;
  if (processedURL != nil)
    [NSURLProtocol setProperty:ApproovValueDigest(processedURL)
                        forKey:kApproovAppliedURLKey
                     inRequest:processed];
  else
    [NSURLProtocol removePropertyForKey:kApproovAppliedURLKey inRequest:processed];
  if (mutator != nil)
    [NSURLProtocol setProperty:@(mutator.identifier) forKey:kApproovMutatorKey inRequest:processed];
  else
    [NSURLProtocol removePropertyForKey:kApproovMutatorKey inRequest:processed];
}

+ (NSURLRequest *)requestByUndoingRecordedApproovChangesIn:(NSURLRequest *)request {
  if ([NSURLProtocol propertyForKey:kApproovPreRequestHeadersKey inRequest:request] == nil)
    return request;
  return [self requestByUndoingApproovChangesIn:request previousAttempt:nil];
}

// A redirect of a request Approov processed without recording it (for example
// one sent before this record existed) would otherwise keep the Approov token
// and trace ID for the new host. Those headers belong to Approov alone, so they
// are removed; the follow-up is then processed for its own URL. Values the app
// set itself are left alone, since without a record they cannot be told apart
// from Approov's.
+ (NSMutableURLRequest *)requestByRemovingApproovHeadersFrom:(NSMutableURLRequest *)request {
  NSString *tokenHeader = [ApproovService sharedTokenHeader];
  NSString *traceIDHeader = [ApproovService sharedTraceIDHeader];
  if (tokenHeader.length != 0)
    [request setValue:nil forHTTPHeaderField:tokenHeader];
  if (traceIDHeader.length != 0)
    [request setValue:nil forHTTPHeaderField:traceIDHeader];
  return request;
}

/**
 * Builds the follow-up request for a redirect with everything Approov added
 * for the previous attempt taken back out. URLSession builds the redirect
 * request from the previous attempt's headers, so without this the token,
 * trace ID, signatures and substituted secrets issued for the original host
 * would be sent to the redirect target, whatever host that is.
 *
 * Every header whose value Approov changed is restored to the app's value, or
 * removed if the app had not set it, but only while the redirect request still
 * carries the value Approov applied: a header the stack dropped (Content-Type
 * and Content-Digest on a 303 to GET) stays dropped. If the redirect targets
 * the same URL, the app's URL is restored so no substituted query parameter
 * survives. A request without a record only has the Approov token and trace ID
 * headers removed (see requestByRemovingApproovHeadersFrom:).
 */
+ (NSMutableURLRequest *)requestByUndoingApproovChangesIn:(NSURLRequest *)redirect
                                          previousAttempt:(NSURLRequest *_Nullable)previous {
  NSMutableURLRequest *followUp = [redirect mutableCopy];
  id (^recorded)(NSString *) = ^id(NSString *key) {
    id value = [NSURLProtocol propertyForKey:key inRequest:redirect];
    if (value == nil && previous != nil)
      value = [NSURLProtocol propertyForKey:key inRequest:previous];
    return value;
  };
  NSDictionary<NSString *, NSString *> *before = recorded(kApproovPreRequestHeadersKey);
  NSDictionary<NSString *, NSString *> *applied = recorded(kApproovAppliedHeadersKey);
  if (before == nil || applied == nil)
    return [self requestByRemovingApproovHeadersFrom:followUp];

  for (NSString *name in applied) {
    NSString *appliedDigest = applied[name];
    NSString *appValue = ApproovHeaderLookup(before, name);
    if (appValue != nil && [ApproovValueDigest(appValue) isEqualToString:appliedDigest])
      continue;
    NSString *carried = [followUp valueForHTTPHeaderField:name];
    NSString *restored = nil;
    if (carried == nil || !ApproovUndoAppliedValue(carried, appliedDigest, appValue, &restored))
      continue;
    [followUp setValue:restored forHTTPHeaderField:name];
  }

  // The URL Approov applied may carry substituted query parameters; restore the
  // app's URL only while the request still targets it.
  NSString *appURL = recorded(kApproovPreRequestURLKey);
  NSString *appliedURLDigest = recorded(kApproovAppliedURLKey);
  NSString *followUpURL = followUp.URL.absoluteString;
  if (appURL != nil && appliedURLDigest != nil && followUpURL != nil &&
      [ApproovValueDigest(followUpURL) isEqualToString:appliedURLDigest]) {
    NSURL *restored = [NSURL URLWithString:appURL];
    if (restored != nil)
      followUp.URL = restored;
  }

  for (NSString *key in @[ kApproovPreRequestHeadersKey, kApproovPreRequestURLKey,
                           kApproovAppliedHeadersKey, kApproovAppliedURLKey, kApproovMutatorKey,
                           kApproovAppURLKey ])
    [NSURLProtocol removePropertyForKey:key inRequest:followUp];
  return followUp;
}

/** Creates a pinning URL session delegate.
 *
 * @param delegate is the original delgate
 * @param approovService is the ApproovService that will provide the pinning
 * information
 */
+ (instancetype)createWithDelegate:(id<NSURLSessionDataDelegate> _Nullable)delegate
                    approovService:(ApproovService *_Nullable)approovService {
  return [[self alloc] initWithDelegate:delegate approovService:approovService];
}

/**
 * Initializes a pinning URL session delegate.
 *
 * @param delegate is the original delgate
 * @param approovService is the ApproovService that will provide the pinning
 * information
 */
- (instancetype)initWithDelegate:(id<NSURLSessionDataDelegate> _Nullable)delegate
                  approovService:(ApproovService *_Nullable)approovService {
  self = [super init];
  if (self) {
    _approovService = approovService;
    _originalDelegate = delegate;
  }
  ApproovLogI(@"ApproovService pinning NSURLSessionDelegate: %@",
              delegate ? NSStringFromClass([delegate class]) : @"<nil>");
  return self;
}

/**
 * Asks the service mutator whether Approov pinning applies (handlePinningShouldProcessRequest).
 * Server trust is a connection-level challenge on iOS, so pins are checked once per TLS
 * connection and no single request is in scope. The mutator is asked with a request for the
 * connection's origin only (https, lowercase host and port, no path, headers or body), never a
 * task's request, which would carry the Approov token and substituted secrets. If no origin can
 * be built, pinning is kept.
 */
- (BOOL)shouldPinForChallenge:(NSURLAuthenticationChallenge *)challenge {
  NSString *host = challenge.protectionSpace.host.lowercaseString;
  if (host.length == 0)
    return YES;
  // an IPv6 literal needs brackets in a URL
  if (([host rangeOfString:@":"].location != NSNotFound) && ![host hasPrefix:@"["])
    host = [NSString stringWithFormat:@"[%@]", host];
  NSInteger port = challenge.protectionSpace.port;
  NSString *origin = ((port > 0) && (port != 443))
      ? [NSString stringWithFormat:@"https://%@:%ld/", host, (long)port]
      : [NSString stringWithFormat:@"https://%@/", host];
  NSURL *url = [NSURL URLWithString:origin];
  if (url == nil)
    return YES;
  return [[ApproovServiceMutatorBridge shared]
      handlePinningShouldProcessRequest:[NSURLRequest requestWithURL:url]];
}

/**
 * Resolves the current ApproovService. Delegates created during early
 * swizzling may be initialized before the native module exists, so pinning
 * must recover the live service at challenge time.
 */
- (ApproovService *_Nullable)currentApproovService {
  ApproovService *service = _approovService ?: [ApproovService sharedService];
  if (_approovService == nil && service != nil) {
    _approovService = service;
  }
  return service;
}

/**
 * Forwards authentication challenges to the wrapped delegate when available.
 * Task-level callback is preferred when a task is available, then
 * session-level.
 */
- (void)forwardChallengeToOriginalDelegateForSession:(NSURLSession *)session
                                                task:(NSURLSessionTask
                                                          *_Nullable)task
                                           challenge:
                                               (NSURLAuthenticationChallenge *)
                                                   challenge
                                   completionHandler:
                                       (void (^)(
                                           NSURLSessionAuthChallengeDisposition
                                               disposition,
                                           NSURLCredential *credential))
                                           completionHandler
                                       challengeType:(NSString *)challengeType {
  NSString *host = challenge.protectionSpace.host ?: @"<unknown>";
  NSString *delegateClassName =
      _originalDelegate ? NSStringFromClass([_originalDelegate class])
                        : @"<nil>";

  if ((task != nil) &&
      [_originalDelegate respondsToSelector:@selector
                         (URLSession:
                                task:didReceiveChallenge:completionHandler:)]) {
    ApproovLogD(@"ApproovService forwarding %@ challenge for %@ to task "
                @"delegate %@",
                challengeType, host, delegateClassName);
    id<NSURLSessionTaskDelegate> taskDelegate =
        (id<NSURLSessionTaskDelegate>)_originalDelegate;
    [taskDelegate URLSession:session
                        task:task
         didReceiveChallenge:challenge
           completionHandler:completionHandler];
    return;
  }

  // A task-level challenge (such as HTTP Basic) is not the session delegate's
  // to answer, so only server trust falls back to the session-level handler.
  BOOL serverTrust = [challenge.protectionSpace.authenticationMethod
      isEqualToString:NSURLAuthenticationMethodServerTrust];
  if (((task == nil) || serverTrust) &&
      [_originalDelegate respondsToSelector:@selector
                         (URLSession:didReceiveChallenge:completionHandler:)]) {
    ApproovLogD(@"ApproovService forwarding %@ challenge for %@ to session "
                @"delegate %@",
                challengeType, host, delegateClassName);
    [_originalDelegate URLSession:session
              didReceiveChallenge:challenge
                completionHandler:completionHandler];
    return;
  }

  ApproovLogD(@"ApproovService no original delegate challenge handler for %@ "
              @"on %@, using default handling",
              challengeType, host);
  completionHandler(NSURLSessionAuthChallengePerformDefaultHandling, NULL);
}

/**
 * Handles an authentication challenge for the session (task nil) or a task. A
 * server-trust challenge is checked against the Approov pins, unless the service
 * mutator skips pinning for the host, and then chained to the original
 * delegate, which still makes its own decision. Any other challenge (HTTP Basic,
 * client certificates) is passed to the original delegate unchanged.
 */
- (void)handleChallenge:(NSURLAuthenticationChallenge *)challenge
              forSession:(NSURLSession *)session
                    task:(NSURLSessionTask *_Nullable)task
       completionHandler:(void (^)(NSURLSessionAuthChallengeDisposition disposition,
                                   NSURLCredential *credential))completionHandler {
  NSString *level = (task != nil) ? @"task" : @"session";
  NSString *host = challenge.protectionSpace.host ?: @"<unknown>";
  NSString *authMethod =
      challenge.protectionSpace.authenticationMethod ?: @"<unknown>";
  ApproovLogD(@"ApproovService received %@ challenge %@ for %@", level,
              authMethod, host);
  if (![challenge.protectionSpace.authenticationMethod
          isEqualToString:NSURLAuthenticationMethodServerTrust]) {
    [self forwardChallengeToOriginalDelegateForSession:session
                                                  task:task
                                             challenge:challenge
                                     completionHandler:completionHandler
                                         challengeType:@"non-server-trust"];
    return;
  }

  ApproovService *service = [self currentApproovService];
  if (service == nil) {
    ApproovLogW(@"ApproovService unavailable for %@ server-trust challenge on "
                @"%@, forwarding without pin verification",
                level, host);
    [self forwardChallengeToOriginalDelegateForSession:session
                                                  task:task
                                             challenge:challenge
                                     completionHandler:completionHandler
                                         challengeType:@"server-trust (service unavailable)"];
    return;
  }

  if (![self shouldPinForChallenge:challenge]) {
    ApproovLogD(@"pinning skipped by the service mutator for %@ (%@-level)",
                host, level);
    [self forwardChallengeToOriginalDelegateForSession:session
                                                  task:task
                                             challenge:challenge
                                     completionHandler:completionHandler
                                         challengeType:@"server-trust (pinning skipped)"];
    return;
  }

  ApproovTrustDecision trustDecision =
      [service verifyPins:challenge.protectionSpace.serverTrust forHost:host];

  // Notify interceptor that pinning was invoked
  if (self.authChallengeCallback) {
    self.authChallengeCallback(host, trustDecision);
  }

  if (trustDecision == ApproovTrustDecisionBlock) {
    ApproovLogW(@"ApproovService PINNING BLOCKED connection to %@ (%@-level)",
                host, level);
    completionHandler(NSURLSessionAuthChallengeCancelAuthenticationChallenge,
                      NULL);
    return;
  }
  ApproovLogD(@"ApproovService pinning allowed connection to %@ (%@-level), "
              @"chaining server-trust challenge to original delegate",
              host, level);
  [self forwardChallengeToOriginalDelegateForSession:session
                                                task:task
                                           challenge:challenge
                                   completionHandler:completionHandler
                                       challengeType:@"server-trust"];
}

/**
 * Handles session-level authentication challenges, which include server trust.
 *
 * https://developer.apple.com/documentation/foundation/nsurlsessiondelegate/1409308-urlsession?language=objc
 */
- (void)URLSession:(NSURLSession *)session
    didReceiveChallenge:(NSURLAuthenticationChallenge *)challenge
      completionHandler:
          (void (^)(NSURLSessionAuthChallengeDisposition disposition,
                    NSURLCredential *credential))completionHandler {
  [self handleChallenge:challenge
             forSession:session
                   task:nil
      completionHandler:completionHandler];
}

/**
 * Handles task-level authentication challenges, such as HTTP Basic, which are
 * passed to the original delegate. URLSession sends server trust to the
 * session-level method above because this delegate implements it; it is still
 * pinned here if it ever arrives.
 *
 * https://developer.apple.com/documentation/foundation/nsurlsessiontaskdelegate/1411595-urlsession?language=objc
 */
- (void)URLSession:(NSURLSession *)session
                   task:(NSURLSessionTask *)task
    didReceiveChallenge:(NSURLAuthenticationChallenge *)challenge
      completionHandler:
          (void (^)(NSURLSessionAuthChallengeDisposition disposition,
                    NSURLCredential *credential))completionHandler {
  [self handleChallenge:challenge
             forSession:session
                   task:task
      completionHandler:completionHandler];
}

/**
 * Periodically informs the delegate of the progress of sending body content to
 * the server. This is simply passed to the original delegate.
 *
 * https://developer.apple.com/documentation/foundation/urlsessiontaskdelegate/1408299-urlsession?language=objc
 */
- (void)URLSession:(NSURLSession *)session
                        task:(NSURLSessionTask *)task
             didSendBodyData:(int64_t)bytesSent
              totalBytesSent:(int64_t)totalBytesSent
    totalBytesExpectedToSend:(int64_t)totalBytesExpectedToSend {
  if ([_originalDelegate
          respondsToSelector:@selector(URLSession:
                                             task:didSendBodyData:totalBytesSent
                                                 :totalBytesExpectedToSend:)])
    [_originalDelegate URLSession:session
                             task:task
                  didSendBodyData:bytesSent
                   totalBytesSent:totalBytesSent
         totalBytesExpectedToSend:totalBytesExpectedToSend];
}

/**
 * Tells the delegate that the remote server requested an HTTP redirect.
 *
 * A redirect is a new request to a new URL, and Approov protection is decided
 * per API domain, so the follow-up is classified afresh: everything Approov
 * added for the previous attempt is taken out, then the follow-up goes through
 * the same processing as a new request. A redirect to a domain Approov does not
 * protect therefore carries no Approov token, trace ID, signature or
 * substituted secret, and one to a protected domain gets a token and signature
 * issued for that URL. Processing may fetch a token, so it runs off the
 * delegate queue, and the result is delivered back on it.
 *
 * The original delegate, if it implements this callback, decides where the
 * redirect goes, so it is offered the follow-up with Approov's changes taken
 * out, and the request it completes with is the one processed: a delegate that
 * sends the redirect elsewhere gets protection decided for that destination,
 * and one that refuses the redirect (nil) is honoured. Without such a delegate
 * the follow-up is processed directly. Either way the completion handler is
 * called here: this delegate implements the method, so URLSession waits for
 * the handler, and leaving it uncalled would stall the task indefinitely.
 *
 * https://developer.apple.com/documentation/foundation/nsurlsessiontaskdelegate/1411626-urlsession?language=objc
 */
- (void)URLSession:(NSURLSession *)session
                          task:(NSURLSessionTask *)task
    willPerformHTTPRedirection:(NSHTTPURLResponse *)response
                    newRequest:(NSURLRequest *)request
             completionHandler:(void (^)(NSURLRequest *))completionHandler {
  NSURLRequest *previous = task.currentRequest ?: task.originalRequest;
  NSMutableURLRequest *followUp =
      [PinningURLSessionDelegate requestByUndoingApproovChangesIn:request
                                                  previousAttempt:previous];
  ApproovService *service = [self currentApproovService];
  id<NSURLSessionDataDelegate> originalDelegate = _originalDelegate;
  // the follow-up is decided by the mutator the request started with, while the
  // bridge still holds it
  NSNumber *mutatorID = [NSURLProtocol propertyForKey:kApproovMutatorKey inRequest:request];
  if (mutatorID == nil && previous != nil)
    mutatorID = [NSURLProtocol propertyForKey:kApproovMutatorKey inRequest:previous];
  ApproovMutatorSnapshot *mutator = nil;
  if ([mutatorID isKindOfClass:[NSNumber class]])
    mutator = [[ApproovServiceMutatorBridge shared] mutatorSnapshotWithIdentifier:mutatorID.integerValue];
  if (mutator == nil)
    mutator = [[ApproovServiceMutatorBridge shared] mutatorSnapshot];
  // only the URL the app built, restored for a redirect to the URL Approov
  // applied, has its query parameters substituted; any other target's query is
  // the server's and none of its values is looked up, also on a later hop
  NSString *appURL = [NSURLProtocol propertyForKey:kApproovAppURLKey inRequest:request];
  if (appURL == nil && previous != nil)
    appURL = [NSURLProtocol propertyForKey:kApproovAppURLKey inRequest:previous];

  void (^protectAndComplete)(NSURLRequest *) = ^(NSURLRequest *chosen) {
    if (chosen == nil) {
      completionHandler(nil);
      return;
    }
    // A delegate may build its request from the task's current request, which
    // still carries what Approov applied, so take that out again.
    NSMutableURLRequest *clean =
        [PinningURLSessionDelegate requestByUndoingApproovChangesIn:chosen
                                                    previousAttempt:previous];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
      NSURLRequest *prepared = clean;
      NSString *failure = nil;
      // the error code the first request would have failed with: 503 for a
      // retry (network) status, 499 for a permanent one
      NSInteger failureCode = 499;
      if (service != nil) {
        BOOL appQuery = [appURL isKindOfClass:[NSString class]] &&
                        [clean.URL.absoluteString isEqualToString:appURL];
        ApproovInterceptorResult *result = [service interceptRequest:clean
                                                             mutator:mutator
                                                     substituteQuery:appQuery];
        result.mutator = mutator;
        if (result.action == ApproovInterceptorActionProceed) {
          NSMutableURLRequest *processed = [result.request mutableCopy];
          NSError *mutatorError = nil;
          if ([[ApproovServiceMutatorBridge shared]
                  processRequest:processed
                     tokenHeader:[ApproovService sharedTokenHeader]
                   traceIDHeader:[ApproovService sharedTraceIDHeader]
                         mutator:result.mutator
                    errorPointer:&mutatorError]) {
            [PinningURLSessionDelegate recordPreApproovRequest:clean
                                            onProcessedRequest:processed
                                                       mutator:result.mutator];
            // the next hop compares with the URL the app built, not this target
            if ([appURL isKindOfClass:[NSString class]])
              [NSURLProtocol setProperty:appURL forKey:kApproovAppURLKey inRequest:processed];
            else
              [NSURLProtocol removePropertyForKey:kApproovAppURLKey inRequest:processed];
            prepared = processed;
          } else {
            failure = mutatorError.localizedDescription ?:
                @"mutator processing failed";
          }
        } else {
          failure = result.message ?: @"request rejected";
          if (result.action == ApproovInterceptorActionRetry)
            failureCode = 503;
        }
      }

      void (^deliver)(void) = ^{
        if (failure != nil) {
          // Fail the task rather than hand the app the redirect response as
          // if it were the final one. Where the session has the mock protocol
          // (sessions the interceptor wraps), follow the redirect to a request
          // it fails with the same error code and message as a first request,
          // so the app can tell an Approov failure from a cancellation.
          // the failure text is not logged, as a custom mutator's error can quote a header value
          ApproovLogE(@"redirect to %@ not followed", [ApproovService loggableURL:clean.URL]);
          if ([session.configuration.protocolClasses containsObject:[ApproovMockURLProtocol class]]) {
            completionHandler([ApproovMockURLProtocol mockRequestWithErrorCode:failureCode
                                                                       message:failure]);
          } else {
            [task cancel];
            completionHandler(nil);
          }
          return;
        }
        // previous.URL may carry substituted secure strings, so log only its host; clean.URL
        // holds the app's placeholders
        ApproovLogD(@"redirect from %@ -> %@ reprocessed", previous.URL.host, [ApproovService loggableURL:clean.URL]);
        completionHandler(prepared);
      };
      NSOperationQueue *queue = session.delegateQueue;
      if (queue != nil)
        [queue addOperationWithBlock:deliver];
      else
        deliver();
    });
  };

  if ([originalDelegate respondsToSelector:@selector
                        (URLSession:
                               task:willPerformHTTPRedirection:newRequest
                                   :completionHandler:)])
    [originalDelegate URLSession:session
                            task:task
      willPerformHTTPRedirection:response
                      newRequest:followUp
               completionHandler:protectAndComplete];
  else
    protectAndComplete(followUp);
}

/**
 * Tells the delegate that the data task received the initial reply (headers)
 * from the server. This is passed to the original delegate if it implements
 * it; otherwise the response is allowed here, which is URLSession's own
 * default, since an uncalled handler would stall the task.
 *
 * https://developer.apple.com/documentation/foundation/urlsessiondatadelegate/1410027-urlsession?language=objc
 */
- (void)URLSession:(NSURLSession *)session
              dataTask:(NSURLSessionDataTask *)dataTask
    didReceiveResponse:(NSURLResponse *)response
     completionHandler:(void (^)(NSURLSessionResponseDisposition disposition))
                           completionHandler {
  if ([_originalDelegate respondsToSelector:@selector
                         (URLSession:
                             dataTask:didReceiveResponse:completionHandler:)])
    [_originalDelegate URLSession:session
                         dataTask:dataTask
               didReceiveResponse:response
                completionHandler:completionHandler];
  else
    completionHandler(NSURLSessionResponseAllow);
}

/**
 * Tells the delegate that the data task has received some of the expected data.
 * This is simply passed to the original delegate.
 *
 * https://developer.apple.com/documentation/foundation/urlsessiondatadelegate/1411528-urlsession?language=objc
 */
- (void)URLSession:(NSURLSession *)session
          dataTask:(NSURLSessionDataTask *)dataTask
    didReceiveData:(NSData *)data {
  if ([_originalDelegate
          respondsToSelector:@selector(URLSession:dataTask:didReceiveData:)])
    [_originalDelegate URLSession:session
                         dataTask:dataTask
                   didReceiveData:data];
}

/**
 * Tells the delegate that the task finished transferring data. This is simply
 * passed to the original delegate.
 *
 * https://developer.apple.com/documentation/foundation/nsurlsessiontaskdelegate/1411610-urlsession?language=objc
 */
- (void)URLSession:(NSURLSession *)session
                    task:(NSURLSessionTask *)task
    didCompleteWithError:(NSError *)error {
  if ([_originalDelegate
          respondsToSelector:@selector(URLSession:task:didCompleteWithError:)])
    [_originalDelegate URLSession:session task:task didCompleteWithError:error];
  // the error domain and code only: the error description holds the failing
  // URL, with any secure string substituted in its query
  if (error) {
    ApproovLogE(@"session task completed with error: %@ %ld", error.domain,
                (long)error.code);
  }
}

/**
 * Tells the URL session that the session has been invalidated. This is simply
 * passed to the original delegate.
 *
 * https://developer.apple.com/documentation/foundation/nsurlsessiondelegate/1407776-urlsession
 */
- (void)URLSession:(NSURLSession *)session
    didBecomeInvalidWithError:(NSError *)error {
  if ([_originalDelegate respondsToSelector:@selector(URLSession:
                                                didBecomeInvalidWithError:)])
    [_originalDelegate URLSession:session didBecomeInvalidWithError:error];
  // the error domain and code only, as the error description can hold a URL
  if (error) {
    ApproovLogE(@"session did become invalid with error: %@ %ld", error.domain,
                (long)error.code);
  }
}

@end
