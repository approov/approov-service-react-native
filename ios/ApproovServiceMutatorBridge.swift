import Foundation
import Approov
import os.log

/**
 * The service mutator taken when the processing of a request starts. Every decision for that request
 * (the token fetch, the secure string substitutions and the processed request) is made by this one
 * mutator, even if another mutator is installed while the request is processed.
 */
@objc public final class ApproovMutatorSnapshot: NSObject {
    // the mutator that makes the decisions of the request
    let mutator: ApproovServiceMutator

    // identifies the snapshot in the record a request carries, which holds only property list values,
    // so that a redirect of the request is decided by the same mutator
    @objc public let identifier: Int

    init(_ mutator: ApproovServiceMutator, identifier: Int) {
        self.mutator = mutator
        self.identifier = identifier
        super.init()
    }

    public override var description: String {
        return String(describing: mutator)
    }
}

@objc public class ApproovServiceMutatorBridge: NSObject {
    @objc public static let shared = ApproovServiceMutatorBridge()

    /// Mirrors the level set through ApproovService.setLogLevel, pushed from ApproovService.m,
    /// so bridge messages follow the same gate, prefix and os_log types as ApproovUtils.m.
    /// Values match ApproovService.Log in JS: EXTREME 0, DEBUG 1, INFO 2, WARN 3, ERROR 4, NONE 5.
    @objc public static var logLevel: Int = 2

    // receives each log line that passes the level gate, with its level, for tests only
    static var logSinkForTesting: ((Int, String) -> Void)?

    /// Error-level logging for the Swift sources of this layer, gated by logLevel.
    static func logError(_ message: String, component: String = "MutatorBridge") {
        log(4, .error, "ApproovService ERROR: ", message, component)
    }

    /// Warning-level logging for the Swift sources of this layer, gated by logLevel.
    static func logWarning(_ message: String, component: String = "MutatorBridge") {
        log(3, .error, "ApproovService WARN: ", message, component)
    }

    /// Debug-level logging for the Swift sources of this layer, gated by logLevel.
    static func logDebug(_ message: String, component: String = "MutatorBridge") {
        log(1, .debug, "ApproovService DEBUG: ", message, component)
    }

    // writes one log line when the level passes the logLevel gate
    private static func log(_ level: Int, _ type: OSLogType, _ prefix: String, _ message: String, _ component: String) {
        guard logLevel <= level else { return }
        logSinkForTesting?(level, message)
        os_log("%{public}@", log: .default, type: type, prefix + "[\(component)] " + message)
    }

    /**
     * Calls a hook of a request's mutator. An error that the app's own code throws to abort the request is
     * logged at error level, naming the hook and the error type, and is thrown on. The error itself is never
     * logged, as it can quote a header value. An error of a standard decision is thrown on without this log.
     *
     * - Parameters:
     *   - hook: the name of the hook, for the log.
     *   - call: the call into the mutator.
     * - Returns: the result of the hook.
     * - Throws: the error the hook throws.
     */
    private static func callHook<T>(_ hook: String, _ call: () throws -> T) throws -> T {
        let decisions = ApproovStandardDecisions()
        do {
            return try ApproovStandardDecisions.withCurrent(decisions, call)
        } catch {
            if !decisions.contains(error) {
                logAbort(hook, error)
            }
            throw error
        }
    }

    // logs an abort by the app's own code in a mutator hook, with the error type only
    private static func logAbort(_ hook: String, _ error: Error) {
        logError("ApproovServiceMutator.\(hook) aborted the request: \(type(of: error))")
    }
    
    private let mutatorLock = NSLock()
    private var _serviceMutator: ApproovServiceMutator

    // the snapshot of the installed mutator, taken when it is installed, and those of the mutators installed
    // before it, by identifier, so that a redirect is decided by the mutator its request started with; the
    // most recent ones are kept, as a mutator is installed rarely. Guarded by mutatorLock.
    private var _snapshot: ApproovMutatorSnapshot
    private var recentSnapshots: [Int: ApproovMutatorSnapshot] = [:]
    private static let recentSnapshotLimit = 16

    // Thread-safe accessor: the mutator is read on URLSession/network threads and
    // written from the RN bridge thread (setPolicyMutator/resetToDefault) and the
    // init reset. Mirrors the `volatile` guard the Android side uses for its
    // serviceMutator field. Callers grab the current reference under the lock and
    // then invoke it outside the lock (the mutator instance is immutable).
    public var serviceMutator: ApproovServiceMutator {
        get { mutatorLock.lock(); defer { mutatorLock.unlock() }; return _serviceMutator }
        set {
            mutatorLock.lock(); defer { mutatorLock.unlock() }
            _serviceMutator = newValue
            _snapshot = ApproovMutatorSnapshot(newValue, identifier: _snapshot.identifier + 1)
            recentSnapshots[_snapshot.identifier] = _snapshot
            recentSnapshots.removeValue(forKey: _snapshot.identifier - Self.recentSnapshotLimit)
        }
    }

    private override init() {
        _serviceMutator = ApproovServiceMutatorDefault.shared
        _snapshot = ApproovMutatorSnapshot(ApproovServiceMutatorDefault.shared, identifier: 1)
        super.init()
        recentSnapshots[_snapshot.identifier] = _snapshot
    }

    /**
     * Takes the active service mutator for one request. Pass it to every decision of that request so
     * that one mutator makes them all.
     *
     * - Returns: the active service mutator.
     */
    @objc public func mutatorSnapshot() -> ApproovMutatorSnapshot {
        mutatorLock.lock(); defer { mutatorLock.unlock() }
        return _snapshot
    }

    /**
     * Gets the snapshot a request was processed with from its identifier, for a later attempt of the request.
     *
     * - Parameter identifier: the identifier of the snapshot.
     * - Returns: the snapshot, or nil if its mutator was replaced too long ago.
     */
    @objc public func mutatorSnapshot(withIdentifier identifier: Int) -> ApproovMutatorSnapshot? {
        mutatorLock.lock(); defer { mutatorLock.unlock() }
        return recentSnapshots[identifier]
    }

    // the mutator of a request, or the active one if there is none
    private func mutator(_ snapshot: ApproovMutatorSnapshot?) -> ApproovServiceMutator {
        return snapshot?.mutator ?? serviceMutator
    }

    /**
     * Installs a `PolicyMutator` as the active service mutator. Exposed to
     * Objective-C because the Swift-typed `serviceMutator` property cannot be
     * assigned directly from Objective-C.
     *
     * - Parameters:
     *   - mask: the proceed bitmask (see `PolicyMutator.BIT_*`).
     *   - sign: whether the processed request should be HTTP Message Signed.
     *   - useAccountSigning: true for the account signature, false for install.
     */
    @objc public func setPolicyMutator(_ mask: Int32, sign: Bool, useAccountSigning: Bool) {
        setPolicyMutator(mask, sign: sign, signatureMode: useAccountSigning ? "account" : "install")
    }

    /**
     * Installs a `PolicyMutator` as the active service mutator, with the
     * signatures selected by a signature mode.
     *
     * - Parameters:
     *   - mask: the proceed bitmask (see `PolicyMutator.BIT_*`).
     *   - sign: whether the processed request should be HTTP Message Signed.
     *   - signatureMode: "install", "account" or "both" (the install and the
     *     account signature); any other value selects install.
     */
    @objc public func setPolicyMutator(_ mask: Int32, sign: Bool, signatureMode: String) {
        self.serviceMutator = PolicyMutator(proceedMask: mask,
                                            sign: sign,
                                            signatureMode: signatureMode)
    }

    /**
     * Indicates whether the currently installed service mutator is the built-in
     * default. Used by the initialization path to warn when a custom mutator
     * (policy or native) is about to be discarded by a reset.
     */
    @objc public var isDefaultMutator: Bool {
        return serviceMutator is ApproovServiceMutatorDefault
    }

    /**
     * Restores the built-in default service mutator: the standard pass-through
     * mutator installed at construction time, which forwards requests unsigned.
     * HTTP Message Signing is opt-in via `setPolicyMutator(_:sign:)` or by
     * installing `ApproovDefaultMessageSigning` directly. Exposed to
     * Objective-C because the Swift-typed `serviceMutator` property cannot be
     * assigned directly from Objective-C.
     */
    @objc public func resetToDefault() {
        self.serviceMutator = ApproovServiceMutatorDefault.shared
    }

    private func headerValue(forHTTPHeaderField header: String,
                             in request: URLRequest) -> String? {
        if let value = request.value(forHTTPHeaderField: header) {
            return value
        }
        guard let headers = request.allHTTPHeaderFields else {
            return nil
        }
        for (key, value) in headers where key.caseInsensitiveCompare(header) == .orderedSame {
            return value
        }
        return nil
    }
    
    @objc public func processRequest(_ request: NSMutableURLRequest, tokenHeader: String?, traceIDHeader: String?) {
        _ = processRequest(request, tokenHeader: tokenHeader, traceIDHeader: traceIDHeader, mutator: nil,
                           errorPointer: nil)
    }

    @objc public func processRequest(_ request: NSMutableURLRequest,
                                     tokenHeader: String?,
                                     traceIDHeader: String?,
                                     errorPointer: NSErrorPointer) -> Bool {
        return processRequest(request, tokenHeader: tokenHeader, traceIDHeader: traceIDHeader, mutator: nil,
                              errorPointer: errorPointer)
    }

    /**
     * Calls the processed request callback of the mutator of a request, and copies the request it returns
     * back into the request.
     *
     * - Parameters:
     *   - request: the request to process, updated in place.
     *   - tokenHeader: the token header name.
     *   - traceIDHeader: the trace ID header name.
     *   - mutator: the mutator of the request, or nil for the active mutator.
     *   - errorPointer: receives the error of an abort.
     * - Returns: true if the request proceeds, false if the mutator aborts it.
     */
    @objc public func processRequest(_ request: NSMutableURLRequest,
                                     tokenHeader: String?,
                                     traceIDHeader: String?,
                                     mutator snapshot: ApproovMutatorSnapshot?,
                                     errorPointer: NSErrorPointer) -> Bool {
        let urlRequest = request as URLRequest
        let changes = ApproovRequestMutations()
        if let th = tokenHeader,
           let tokenValue = headerValue(forHTTPHeaderField: th, in: urlRequest),
           !tokenValue.isEmpty {
            // Only sign token header when the request actually carries one.
            changes.setTokenHeaderKey(th)
        }
        if let traceTh = traceIDHeader,
           let traceValue = headerValue(forHTTPHeaderField: traceTh, in: urlRequest),
           !traceValue.isEmpty {
            // Avoid requiring a trace component when the trace header is absent.
            changes.setTraceIDHeaderKey(traceTh)
        }
        
        do {
            let requestMutator = mutator(snapshot)
            let processedRequest = try Self.callHook("handleInterceptorProcessedRequest") {
                try requestMutator.handleInterceptorProcessedRequest(urlRequest, changes: changes)
            }
            
            // Copy back the mutable URLRequest state so custom mutators can change
            // request behavior, not just add or update headers.
            if let url = processedRequest.url {
                request.url = url
            }
            request.cachePolicy = processedRequest.cachePolicy
            request.mainDocumentURL = processedRequest.mainDocumentURL
            request.networkServiceType = processedRequest.networkServiceType
            request.allowsCellularAccess = processedRequest.allowsCellularAccess
            request.httpShouldHandleCookies = processedRequest.httpShouldHandleCookies
            request.httpShouldUsePipelining = processedRequest.httpShouldUsePipelining
            if #available(iOS 13.0, *) {
                request.allowsExpensiveNetworkAccess = processedRequest.allowsExpensiveNetworkAccess
                request.allowsConstrainedNetworkAccess = processedRequest.allowsConstrainedNetworkAccess
            }
            if let method = processedRequest.httpMethod {
                request.httpMethod = method
            }
            // Setting httpBodyStream, even to nil, can clear an existing httpBody
            // on NSMutableURLRequest. Only set the active body representation.
            if let bodyData = processedRequest.httpBody {
                request.httpBody = bodyData
            } else if let stream = processedRequest.httpBodyStream {
                request.httpBodyStream = stream
            } else {
                request.httpBody = nil
                request.httpBodyStream = nil
            }
            request.timeoutInterval = processedRequest.timeoutInterval
            request.allHTTPHeaderFields = processedRequest.allHTTPHeaderFields
            return true
        } catch {
            if errorPointer != nil {
                errorPointer?.pointee = error as NSError
            }
            return false
        }
    }
    
    /// Asks the active service mutator whether Approov pinning applies. iOS checks pins per TLS
    /// connection, so the pinning delegate usually passes a request for the connection's origin
    /// (https, host and port) rather than an individual request.
    @objc public func handlePinningShouldProcessRequest(_ request: URLRequest) -> Bool {
        return serviceMutator.handlePinningShouldProcessRequest(request)
    }

    @objc public func handleInterceptorFetchTokenResult(_ result: Any, url: String, errorPointer: NSErrorPointer) -> Bool {
        return handleInterceptorFetchTokenResult(result, url: url, mutator: nil, errorPointer: errorPointer)
    }

    /**
     * Asks the mutator of a request how to handle its token fetch result.
     *
     * - Parameters:
     *   - result: the token fetch result.
     *   - url: the URL for which the token was requested.
     *   - mutator: the mutator of the request, or nil for the active mutator.
     *   - errorPointer: receives the error of an abort.
     * - Returns: true to proceed with the Approov headers the status allows, false to proceed with none or
     *   to abort, as the error tells.
     */
    @objc public func handleInterceptorFetchTokenResult(_ result: Any,
                                                        url: String,
                                                        mutator snapshot: ApproovMutatorSnapshot?,
                                                        errorPointer: NSErrorPointer) -> Bool {
        guard let fetchResult = result as? ApproovTokenFetchResult else {
            ApproovServiceMutatorBridge.logError("Invalid result type passed to handleInterceptorFetchTokenResult")
            return false
        }
        
        do {
            let requestMutator = mutator(snapshot)
            return try Self.callHook("handleInterceptorFetchTokenResult") {
                try requestMutator.handleInterceptorFetchTokenResult(fetchResult, url: url)
            }
        } catch {
            if errorPointer != nil {
                errorPointer?.pointee = error as NSError
            }
            return false
        }
    }

    /**
     * Consults the active mutator about a token fetch failure for a host that is not an Approov API
     * domain. Such a request is sent untouched, so the decision only matters if the app's own mutator
     * aborts it: a standard decision (the default mutator or a PolicyMutator, also when a custom mutator
     * inherits or calls it) never aborts there.
     *
     * - Parameters:
     *   - result: the token fetch result.
     *   - url: the URL for which the token was requested.
     *   - mutator: the mutator of the request, or nil for the active mutator.
     *   - errorPointer: receives the error of an abort.
     * - Returns: true if the request is sent untouched, false if the app's own mutator aborts it.
     */
    @objc public func handleInterceptorFetchTokenResultIgnoringStandardDecisions(_ result: Any,
                                                                               url: String,
                                                                               mutator snapshot: ApproovMutatorSnapshot?,
                                                                               errorPointer: NSErrorPointer) -> Bool {
        guard let fetchResult = result as? ApproovTokenFetchResult else {
            ApproovServiceMutatorBridge.logError("Invalid result type passed to handleInterceptorFetchTokenResultIgnoringStandardDecisions")
            return true
        }
        let requestMutator = mutator(snapshot)
        let decisions = ApproovStandardDecisions()
        do {
            _ = try ApproovStandardDecisions.withCurrent(decisions) {
                try requestMutator.handleInterceptorFetchTokenResult(fetchResult, url: url)
            }
            return true
        } catch {
            if decisions.contains(error) {
                ApproovServiceMutatorBridge.logDebug("handleInterceptorFetchTokenResult: abort ignored, not an Approov API domain")
                return true
            }
            Self.logAbort("handleInterceptorFetchTokenResult", error)
            if errorPointer != nil {
                errorPointer?.pointee = error as NSError
            }
            return false
        }
    }

    @objc public func handleInterceptorHeaderSubstitutionResult(_ result: Any,
                                                                header: String,
                                                                errorPointer: NSErrorPointer) -> Bool {
        return handleInterceptorHeaderSubstitutionResult(result, header: header, mutator: nil,
                                                         errorPointer: errorPointer)
    }

    /**
     * Asks the mutator of a request whether to substitute a header with its secure string.
     *
     * - Parameters:
     *   - result: the secure string fetch result.
     *   - header: the header being substituted.
     *   - mutator: the mutator of the request, or nil for the active mutator.
     *   - errorPointer: receives the error of an abort.
     * - Returns: true to substitute, false to skip it or to abort, as the error tells.
     */
    @objc public func handleInterceptorHeaderSubstitutionResult(_ result: Any,
                                                                header: String,
                                                                mutator snapshot: ApproovMutatorSnapshot?,
                                                                errorPointer: NSErrorPointer) -> Bool {
        guard let fetchResult = result as? ApproovTokenFetchResult else {
            ApproovServiceMutatorBridge.logError("Invalid result type passed to handleInterceptorHeaderSubstitutionResult")
            return false
        }

        do {
            let requestMutator = mutator(snapshot)
            return try Self.callHook("handleInterceptorHeaderSubstitutionResult") {
                try requestMutator.handleInterceptorHeaderSubstitutionResult(fetchResult, header: header)
            }
        } catch {
            if errorPointer != nil {
                errorPointer?.pointee = error as NSError
            }
            return false
        }
    }

    @objc public func handleInterceptorQueryParamSubstitutionResult(_ result: Any,
                                                                    queryKey: String,
                                                                    errorPointer: NSErrorPointer) -> Bool {
        return handleInterceptorQueryParamSubstitutionResult(result, queryKey: queryKey, mutator: nil,
                                                             errorPointer: errorPointer)
    }

    /**
     * Asks the mutator of a request whether to substitute a query parameter with its secure string.
     *
     * - Parameters:
     *   - result: the secure string fetch result.
     *   - queryKey: the query parameter being substituted.
     *   - mutator: the mutator of the request, or nil for the active mutator.
     *   - errorPointer: receives the error of an abort.
     * - Returns: true to substitute, false to skip it or to abort, as the error tells.
     */
    @objc public func handleInterceptorQueryParamSubstitutionResult(_ result: Any,
                                                                    queryKey: String,
                                                                    mutator snapshot: ApproovMutatorSnapshot?,
                                                                    errorPointer: NSErrorPointer) -> Bool {
        guard let fetchResult = result as? ApproovTokenFetchResult else {
            ApproovServiceMutatorBridge.logError("Invalid result type passed to handleInterceptorQueryParamSubstitutionResult")
            return false
        }

        do {
            let requestMutator = mutator(snapshot)
            return try Self.callHook("handleInterceptorQueryParamSubstitutionResult") {
                try requestMutator.handleInterceptorQueryParamSubstitutionResult(fetchResult, queryKey: queryKey)
            }
        } catch {
            if errorPointer != nil {
                errorPointer?.pointee = error as NSError
            }
            return false
        }
    }
}
