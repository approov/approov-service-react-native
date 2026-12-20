// MIT License
//
// Copyright (c) 2016-present, Approov Ltd.
//
// Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated documentation files
// (the "Software"), to deal in the Software without restriction, including without limitation the rights to use, copy, modify, merge,
// publish, distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is furnished to do so,
// subject to the following conditions:
//
// The above copyright notice and this permission notice shall be included in all copies or substantial portions of the Software.
//
// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF
// MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR
// ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH
// THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.

import Approov
#if SWIFT_PACKAGE
internal import ApproovServiceInterface
#endif
import Foundation

/**
 * ApproovServiceMutator provides an interface for modifying the behavior of
 * the ApproovService class by overriding the default implementations of the
 * defined callbacks. Opportunities to modify behavior are offered at key
 * points in the service and attestation flows.
 *
 * The protocol provides default implementations for all methods, so
 * implementing classes can choose to override only the methods they are
 * interested in. The default implementations provide standard behavior
 * that is suitable for most use cases and provides backwards compatibility
 * with previous versions of this Approov service layer.
 */
public protocol ApproovServiceMutator {
    /**
     * Decides how to handle the token fetch result from an
     * ApproovService.precheck() operation.
     */
    func handlePrecheckResult(_ approovResults: ApproovTokenFetchResult) throws

    /**
     * Decides how to handle the token fetch result from an
     * ApproovService.fetchToken() operation.
     */
    func handleFetchTokenResult(_ approovResults: ApproovTokenFetchResult) throws

    /**
     * Decides how to handle the token fetch result from an
     * ApproovService.fetchSecureString() operation.
     */
    func handleFetchSecureStringResult(_ approovResults: ApproovTokenFetchResult,
                                       operation: String,
                                       key: String) throws

    /**
     * Decides how to handle the token fetch result from an
     * ApproovService.fetchCustomJWT() operation.
     */
    func handleFetchCustomJWTResult(_ approovResults: ApproovTokenFetchResult) throws

    /**
     * Decides whether a request should be processed in the interceptor or not.
     * Called at the start of the ApproovService interceptor processing.
     */
    func handleInterceptorShouldProcessRequest(_ request: URLRequest) throws -> Bool

    /**
     * Decides how to handle the token fetch result from a call to
     * Approov.fetchTokenAndWait() from within the interceptor. Return true to
     * proceed with the Approov headers the status allows: on SUCCESS the token and
     * trace headers, on a failure status the token header with an empty token (or
     * the status name if setUseApproovStatusIfNoToken is on) and any trace header,
     * and none on UNKNOWN_URL or UNPROTECTED_URL. Return false to send the request
     * with no Approov headers, or throw to abort it. For a failure on a host that is
     * not an Approov API domain the request is sent untouched whatever this
     * returns, unless the implementation throws its own error.
     */
    func handleInterceptorFetchTokenResult(_ approovResults: ApproovTokenFetchResult,
                                           url: String) throws -> Bool

    /**
     * Decides how to handle the token fetch result while substituting headers
     * from within the interceptor. Called only for an https request to a
     * token-protected or secrets-only API. The default substitutes on SUCCESS
     * and never aborts. When the header is not substituted, the interceptor
     * writes the status name after any required prefix in place of the
     * placeholder, except for UNKNOWN_KEY, which leaves the value as written.
     * Throw to abort the request.
     */
    func handleInterceptorHeaderSubstitutionResult(_ approovResults: ApproovTokenFetchResult,
                                                   header: String) throws -> Bool

    /**
     * Decides how to handle the token fetch result while substituting query params
     * from within the interceptor. Called only for an https request to a
     * token-protected or secrets-only API. The default substitutes on SUCCESS
     * and never aborts. When the parameter is not substituted, the interceptor
     * writes the status name in place of the placeholder, except for
     * UNKNOWN_KEY, which leaves the value as written. Throw to abort the request.
     */
    func handleInterceptorQueryParamSubstitutionResult(_ approovResults: ApproovTokenFetchResult,
                                                       queryKey: String) throws -> Bool

    /**
     * Called after Approov has processed a network request, allowing further
     * modifications.
     */
    func handleInterceptorProcessedRequest(_ request: URLRequest,
                                           changes: ApproovRequestMutations) throws -> URLRequest

    /**
     * Decides whether Approov certificate pinning should be applied or not. Called by the
     * pinning delegate when a server-trust challenge arrives, which happens once per TLS
     * connection. No single request is usually in scope then, so the request passed is the
     * connection's origin (https, host and port, no path, headers or body): decide by host.
     * Returning false skips the Approov pin check for that connection; the normal TLS trust
     * evaluation still applies. Android asks per request, with the full request.
     */
    func handlePinningShouldProcessRequest(_ request: URLRequest) -> Bool
}

public extension ApproovServiceMutator {
    func handlePrecheckResult(_ approovResults: ApproovTokenFetchResult) throws {
        let status = approovResults.status
        switch status {
        case .rejected:
            var reasons: [String] = []
            // rejectionReasons is a String (comma separated), not Optional
            reasons = approovResults.rejectionReasons.components(separatedBy: ",")
            throw ApproovServiceError.rejectionError(message: "precheck: rejected",
                                              ARC: approovResults.arc,
                                              rejectionReasons: reasons)
        case .noNetwork,
             .poorNetwork,
             .mitmDetected:
            throw ApproovServiceError.networkingError(message: "precheck network error: " + Approov.string(from: status))
        case .success,
             .unknownKey:
            return
        default:
            throw ApproovServiceError.permanentError(message: "precheck: " + Approov.string(from: status))
        }
    }

    func handleFetchTokenResult(_ approovResults: ApproovTokenFetchResult) throws {
        let status = approovResults.status
        switch status {
        case .success:
            return
        case .noNetwork,
             .poorNetwork,
             .mitmDetected:
            throw ApproovServiceError.networkingError(message: "fetchToken network error: " + Approov.string(from: status))
        default:
            throw ApproovServiceError.permanentError(message: "fetchToken: " + Approov.string(from: status))
        }
    }

    func handleFetchSecureStringResult(_ approovResults: ApproovTokenFetchResult,
                                       operation: String,
                                       key: String) throws {
        let status = approovResults.status
        switch status {
        case .rejected:
            var reasons: [String] = []
            reasons = approovResults.rejectionReasons.components(separatedBy: ",")
            throw ApproovServiceError.rejectionError(message: "fetchSecureString \(operation) for \(key): rejected",
                                              ARC: approovResults.arc,
                                              rejectionReasons: reasons)
        case .noNetwork,
             .poorNetwork,
             .mitmDetected:
            throw ApproovServiceError.networkingError(message: "fetchSecureString \(operation) for \(key): " +
                                               Approov.string(from: status))
        case .success,
             .unknownKey:
            return
        default:
            throw ApproovServiceError.permanentError(message: "fetchSecureString \(operation) for \(key): " +
                                              Approov.string(from: status))
        }
    }

    func handleFetchCustomJWTResult(_ approovResults: ApproovTokenFetchResult) throws {
        let status = approovResults.status
        switch status {
        case .rejected:
            var reasons: [String] = []
           reasons = approovResults.rejectionReasons.components(separatedBy: ",")
            throw ApproovServiceError.rejectionError(message: "fetchCustomJWT: rejected",
                                              ARC: approovResults.arc,
                                              rejectionReasons: reasons)
        case .noNetwork,
             .poorNetwork,
             .mitmDetected:
            throw ApproovServiceError.networkingError(message: "fetchCustomJWT network error: " + Approov.string(from: status))
        case .success:
            return
        default:
            throw ApproovServiceError.permanentError(message: "fetchCustomJWT: " + Approov.string(from: status))
        }
    }

    func handleInterceptorShouldProcessRequest(_ request: URLRequest) throws -> Bool {
        guard let url = request.url else {
            throw ApproovServiceError.permanentError(message: "handleInterceptorShouldProcessRequest received a request with no URL")
        }
        let urlString = url.absoluteString
        let urlStringRange = NSRange(urlString.startIndex..<urlString.endIndex, in: urlString)
        if let exclusionRegexs = ApproovService.sharedExclusionURLRegexs() as? Set<String> {
            for regexString in exclusionRegexs {
                do {
                    let regex = try NSRegularExpression(pattern: regexString, options: [])
                    if regex.firstMatch(in: urlString, options: [], range: urlStringRange) != nil {
                        return false
                    }
                } catch {
                    // ignore invalid regex
                }
            }
        }
        return true
    }

    func handleInterceptorFetchTokenResult(_ approovResults: ApproovTokenFetchResult,
                                           url: String) throws -> Bool {
        let status = approovResults.status
        switch status {
        case .success,
             .noApproovService:
            // NO_APPROOV_SERVICE proceeds with an empty token header (or the status) and any trace ID, as
            // evidence that Approov processing occurred
            return true
        case .unknownURL,
             .unprotectedURL:
            // no Approov headers, as an UNKNOWN_URL host is not added to Approov and an UNPROTECTED_URL
            // host is a secrets-only API that needs no token
            return false
        case .noNetwork,
             .poorNetwork,
             .mitmDetected:
            // a network failure proceeds if the status is to be sent in the token header instead
            if ApproovService.sharedUseApproovStatusIfNoToken() {
                return true
            }
            throw ApproovStandardDecisions.made(.networkingError(message: "Approov token fetch for \(url): " +
                                                                 Approov.string(from: status)))
        default:
            throw ApproovStandardDecisions.made(.permanentError(message: "Approov token fetch for \(url): " +
                                                                Approov.string(from: status)))
        }
    }

    func handleInterceptorHeaderSubstitutionResult(_ approovResults: ApproovTokenFetchResult,
                                                   header: String) throws -> Bool {
        return standardSubstitution(approovResults)
    }

    func handleInterceptorQueryParamSubstitutionResult(_ approovResults: ApproovTokenFetchResult,
                                                       queryKey: String) throws -> Bool {
        return standardSubstitution(approovResults)
    }

    func handleInterceptorProcessedRequest(_ request: URLRequest,
                                           changes: ApproovRequestMutations) throws -> URLRequest {
        return request
    }

    func handlePinningShouldProcessRequest(_ request: URLRequest) -> Bool {
        return true
    }
}

/**
 * Decides a secure string substitution for the standard mutators: substitute on SUCCESS only. It never
 * aborts a request because of a secure string. For any other status the interceptor writes the status
 * name in place of the placeholder, except for UNKNOWN_KEY, which leaves the value as written.
 *
 * - Parameter approovResults: the secure string fetch result.
 * - Returns: true to substitute, false to skip the substitution.
 */
func standardSubstitution(_ approovResults: ApproovTokenFetchResult) -> Bool {
    return approovResults.status == .success
}

// the standard mutators are static members constrained to their concrete type, since Swift cannot hold a
// static on the protocol type, so they can be written as .CLOSE_FAILURE wherever a mutator is expected
public extension ApproovServiceMutator where Self == ApproovServiceMutatorDefault {
    // the decisions of the default mutator, which never change
    static var CLOSE_FAILURE: ApproovServiceMutatorDefault {
        return ApproovServiceMutatorDefault.shared
    }

    // the default decisions of the release, declared as the protocol so stored values keep compiling
    // when it points elsewhere; the Self constraint only lets it be written as .DEFAULT
    static var DEFAULT: ApproovServiceMutator {
        return ApproovServiceMutatorDefault.shared
    }
}

// ApproovStandardDecisions records the errors the standard decisions throw during one hook call, so that
// they can be told apart from an error the app's own code threw, also when a custom mutator inherits or
// calls them. A hook is called synchronously, so the record is kept per thread.
final class ApproovStandardDecisions {
    // the thread dictionary key of the record of the current hook call
    private static let key = "io.approov.reactnative.ApproovStandardDecisions"

    // the decisions made in the hook call
    private var made: [String] = []

    /**
     * Runs a hook call with this record as the current one on this thread.
     *
     * - Parameters:
     *   - decisions: the record for the call.
     *   - call: the hook call.
     * - Returns: the result of the call.
     * - Throws: any error the call throws.
     */
    static func withCurrent<T>(_ decisions: ApproovStandardDecisions, _ call: () throws -> T) rethrows -> T {
        let dictionary = Thread.current.threadDictionary
        let previous = dictionary[key]
        dictionary[key] = decisions
        defer { dictionary[key] = previous }
        return try call()
    }

    /**
     * Records an error as a standard decision made in the current hook call. Outside a hook call it is
     * only returned.
     *
     * - Parameter error: the standard decision.
     * - Returns: the error to be thrown.
     */
    static func made(_ error: ApproovServiceError) -> ApproovServiceError {
        (Thread.current.threadDictionary[key] as? ApproovStandardDecisions)?.made.append(String(reflecting: error))
        return error
    }

    /**
     * Determines whether an error is one of the standard decisions made in this call, with the same case
     * and values.
     *
     * - Parameter error: the error to be checked.
     * - Returns: true if the error is a standard decision, false otherwise.
     */
    func contains(_ error: Error) -> Bool {
        guard let approovError = error as? ApproovServiceError else {
            return false
        }
        return made.contains(String(reflecting: approovError))
    }
}

public struct ApproovServiceMutatorDefault: ApproovServiceMutator, CustomStringConvertible {
    public static let shared = ApproovServiceMutatorDefault()

    public var description: String {
        return "ApproovServiceMutator.DEFAULT"
    }

    private init() {}
}
