import Foundation
import Approov
import RawStructuredFieldValues

private var failureCount = 0

private func fail(_ message: String) {
    fputs("FAIL: \(message)\n", stderr)
    failureCount += 1
}

private func assertTrue(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() {
        fail(message)
    }
}

private func assertFalse(_ condition: @autoclosure () -> Bool, _ message: String) {
    if condition() {
        fail(message)
    }
}

private func assertEqual(_ expected: String?, _ actual: String?, _ message: String) {
    if expected != actual {
        fail("\(message) (expected \(expected ?? "nil"), got \(actual ?? "nil"))")
    }
}

private func assertNil(_ actual: String?, _ message: String) {
    if actual != nil {
        fail("\(message) (got \(actual!))")
    }
}

private func countOccurrences(_ needle: String, in haystack: String?) -> Int {
    guard let haystack else {
        return 0
    }

    var count = 0
    var searchStart = haystack.startIndex
    while let range = haystack.range(of: needle, range: searchStart..<haystack.endIndex) {
        count += 1
        searchStart = range.upperBound
    }
    return count
}

private func derSignatureBase64() -> String {
    let der = Data([0x30, 0x06, 0x02, 0x01, 0x01, 0x02, 0x01, 0x02])
    return der.base64EncodedString()
}

private func rawP1363SignatureBase64() -> String {
    var raw = Data(repeating: 0, count: 64)
    raw[31] = 0x01
    raw[63] = 0x02
    return raw.base64EncodedString()
}

private func targetURL() -> URL {
    if let value = ProcessInfo.processInfo.environment["TESTING_REPLY_URL"],
       let url = URL(string: value) {
        return url
    }
    return URL(string: "https://replay.ivol.workers.dev")!
}

private func defaultSigner() -> ApproovDefaultMessageSigning {
    return ApproovDefaultMessageSigning()
        .setDefaultFactory(ApproovDefaultMessageSigning.generateDefaultSignatureParametersFactory())
}

private func defaultChanges() -> ApproovRequestMutations {
    let changes = ApproovRequestMutations()
    changes.setTokenHeaderKey("Approov-Token")
    changes.setTraceIDHeaderKey("Approov-TraceID")
    return changes
}

private func signedRequestFixture() -> URLRequest {
    var request = URLRequest(url: URL(string: "https://api.example.com/reply")!)
    request.httpMethod = "POST"
    request.httpBody = Data("{\"hello\":\"world\"}".utf8)
    request.setValue("Bearer jwt-token", forHTTPHeaderField: "Approov-Token")
    request.setValue("trace-123", forHTTPHeaderField: "Approov-TraceID")
    request.setValue("Bearer auth-token", forHTTPHeaderField: "Authorization")
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue("stale-signature", forHTTPHeaderField: "Signature")
    request.setValue("stale-input", forHTTPHeaderField: "Signature-Input")
    request.setValue("stale-digest", forHTTPHeaderField: "Signature-Base-Digest")
    return request
}

private func streamBytes(from stream: InputStream?) -> String? {
    guard let stream else {
        return nil
    }

    stream.open()
    defer {
        stream.close()
    }

    var bytes = [UInt8]()
    var buffer = [UInt8](repeating: 0, count: 256)
    while stream.hasBytesAvailable {
        let read = stream.read(&buffer, maxLength: buffer.count)
        if read <= 0 {
            break
        }
        bytes.append(contentsOf: buffer.prefix(read))
    }
    return String(data: Data(bytes), encoding: .utf8)
}

private final class RecordingMutator: ApproovServiceMutator {
    let processRequest: (URLRequest, ApproovRequestMutations) throws -> URLRequest
    let handleFetchToken: ((ApproovTokenFetchResult, String) throws -> Bool)?

    init(processRequest: @escaping (URLRequest, ApproovRequestMutations) throws -> URLRequest = { request, _ in request },
         handleFetchToken: ((ApproovTokenFetchResult, String) throws -> Bool)? = nil) {
        self.processRequest = processRequest
        self.handleFetchToken = handleFetchToken
    }

    func handleInterceptorFetchTokenResult(_ approovResults: ApproovTokenFetchResult,
                                           url: String) throws -> Bool {
        if let handleFetchToken {
            return try handleFetchToken(approovResults, url)
        }
        return try ApproovServiceMutatorDefault.shared.handleInterceptorFetchTokenResult(approovResults, url: url)
    }

    func handleInterceptorProcessedRequest(_ request: URLRequest,
                                           changes: ApproovRequestMutations) throws -> URLRequest {
        return try processRequest(request, changes)
    }
}

private final class ProceedOnSelectedStatusesMutator: ApproovServiceMutator {
    private let signer: ApproovDefaultMessageSigning

    init() {
        self.signer = defaultSigner()
    }

    func handleInterceptorFetchTokenResult(_ approovResults: ApproovTokenFetchResult,
                                           url: String) throws -> Bool {
        switch approovResults.status {
        case .success, .mitmDetected, .noApproovService:
            return true
        default:
            return try ApproovServiceMutatorDefault.shared.handleInterceptorFetchTokenResult(approovResults, url: url)
        }
    }

    func handleInterceptorProcessedRequest(_ request: URLRequest,
                                           changes: ApproovRequestMutations) throws -> URLRequest {
        return try signer.handleInterceptorProcessedRequest(request, changes: changes)
    }
}

private final class UnsupportedAlgorithmFactory: SignatureParametersFactory {
    override init() {
        super.init()
        _ = setBaseParameters(SignatureParameters()
            .addComponentIdentifier(ApproovURLSessionComponentProvider.DC_METHOD)
            .addComponentIdentifier(ApproovURLSessionComponentProvider.DC_TARGET_URI))
            .setAddApproovTokenHeader(true)
    }

    override func buildSignatureParameters(provider: ApproovURLSessionComponentProvider,
                                           changes: ApproovRequestMutations) throws -> SignatureParameters {
        let params = try super.buildSignatureParameters(provider: provider, changes: changes)
        params.setAlg("unsupported-alg")
        return params
    }
}

private func bouncedReply(for request: URLRequest) throws -> [String: Any] {
    let semaphore = DispatchSemaphore(value: 0)
    var reply: [String: Any]?
    var responseError: Error?

    URLSession.shared.dataTask(with: request) { data, _, error in
        responseError = error
        defer { semaphore.signal() }

        guard let data else { return }
        reply = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }.resume()

    if semaphore.wait(timeout: .now() + 10) == .timedOut {
        throw NSError(domain: "ApproovMessageSigningTests",
                      code: 2,
                      userInfo: [NSLocalizedDescriptionKey: "Request timed out after 10 seconds"])
    }

    if let responseError {
        throw responseError
    }

    guard let reply else {
        throw NSError(domain: "ApproovMessageSigningTests",
                      code: 1,
                      userInfo: [NSLocalizedDescriptionKey: "Failed to decode worker reply"])
    }
    return reply
}

private func headerValue(_ key: String, in reply: [String: Any]) -> String? {
    guard let headers = reply["headers"] as? [String: Any] else {
        return nil
    }
    if let value = headers[key.lowercased()] as? String {
        return value
    }
    if let value = headers[key] as? String {
        return value
    }
    if let values = headers[key.lowercased()] as? [String], let first = values.first {
        return first
    }
    if let values = headers[key] as? [String], let first = values.first {
        return first
    }
    return nil
}

private func testDefaultSigningAddsRequiredHeadersAndComputesTheSignature() throws {
    ApproovServiceStubState.reset()
    ApproovServiceStubState.installSignatureBase64 = derSignatureBase64()

    let signed = try defaultSigner().handleInterceptorProcessedRequest(
        signedRequestFixture(),
        changes: defaultChanges()
    )

    assertEqual("Bearer jwt-token",
                signed.value(forHTTPHeaderField: "Approov-Token"),
                "Default signing should preserve the Approov token")
    assertEqual("trace-123",
                signed.value(forHTTPHeaderField: "Approov-TraceID"),
                "Default signing should preserve the Approov trace header")
    assertTrue(ApproovServiceStubState.lastInstallMessage?.isEmpty == false,
               "Default signing should compute a signature base")
    assertTrue(ApproovServiceStubState.lastInstallMessage?.contains("\"@signature-params\"") == true,
               "Signature base should include the signature parameters component")
    assertTrue(signed.value(forHTTPHeaderField: "Content-Digest")?.isEmpty == false,
               "Default signing should add a Content-Digest header when the request has a body")
    assertTrue(signed.value(forHTTPHeaderField: "Signature")?.contains("install=:") == true,
               "Default signing should add the Signature header")
    assertTrue(signed.value(forHTTPHeaderField: "Signature")?.contains(":\(rawP1363SignatureBase64()):") == true,
               "Default signing should encode install signatures as raw IEEE-P1363 bytes")
    assertTrue(signed.value(forHTTPHeaderField: "Signature-Input")?.contains("install=(") == true,
               "Default signing should add the Signature-Input header")
    assertTrue(signed.value(forHTTPHeaderField: "Signature") != "stale-signature",
               "Default signing should replace any stale Signature header")
    assertTrue(signed.value(forHTTPHeaderField: "Signature-Input") != "stale-input",
               "Default signing should replace any stale Signature-Input header")
    assertNil(signed.value(forHTTPHeaderField: "Signature-Base-Digest"),
              "Default signing should clear Signature-Base-Digest when debug mode is disabled")
}

private func testDefaultSigningIsIdempotentAndDoesNotDoubleSign() throws {
    ApproovServiceStubState.reset()
    ApproovServiceStubState.installSignatureBase64 = derSignatureBase64()

    let signer = defaultSigner()
    let signedOnce = try signer.handleInterceptorProcessedRequest(
        signedRequestFixture(),
        changes: defaultChanges()
    )
    let signedTwice = try signer.handleInterceptorProcessedRequest(
        signedOnce,
        changes: defaultChanges()
    )

    assertTrue(countOccurrences("install=:", in: signedTwice.value(forHTTPHeaderField: "Signature")) == 1,
               "Signing the same request twice should not duplicate Signature entries")
    assertTrue(countOccurrences("install=", in: signedTwice.value(forHTTPHeaderField: "Signature-Input")) == 1,
               "Signing the same request twice should not duplicate Signature-Input entries")
    assertTrue(signedTwice.value(forHTTPHeaderField: "Signature") != "stale-signature",
               "Idempotent signing should keep replacing stale Signature values")
    assertTrue(signedTwice.value(forHTTPHeaderField: "Signature-Input") != "stale-input",
               "Idempotent signing should keep replacing stale Signature-Input values")
    assertNil(signedTwice.value(forHTTPHeaderField: "Signature-Base-Digest"),
              "Idempotent signing should not restore Signature-Base-Digest in default mode")
}

private func testDefaultSigningCanonicalizesRootTargetUri() throws {
    ApproovServiceStubState.reset()
    ApproovServiceStubState.installSignatureBase64 = derSignatureBase64()

    var request = URLRequest(url: URL(string: "https://api.example.com?hello=world")!)
    request.httpMethod = "GET"
    request.setValue("Bearer jwt-token", forHTTPHeaderField: "Approov-Token")
    request.setValue("trace-123", forHTTPHeaderField: "Approov-TraceID")

    _ = try defaultSigner().handleInterceptorProcessedRequest(
        request,
        changes: defaultChanges()
    )

    assertTrue(ApproovServiceStubState.lastInstallMessage?.contains("https://api.example.com/?hello=world") == true,
               "Root-path target URIs should be canonicalized with an explicit slash")
}

private func testMutatorBridgeSignsWithCustomTokenHeaderAndOptionalTrace() throws {
    ApproovServiceStubState.reset()
    ApproovServiceStubState.installSignatureBase64 = derSignatureBase64()

    let bridge = ApproovServiceMutatorBridge.shared
    bridge.serviceMutator = defaultSigner()

    let request = NSMutableURLRequest(url: URL(string: "https://api.example.com/reply")!)
    request.httpMethod = "POST"
    request.httpBody = Data("{\"ok\":true}".utf8)
    request.setValue("Bearer custom-token", forHTTPHeaderField: "X-Approov-Token")
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")

    bridge.processRequest(request, tokenHeader: "X-Approov-Token", traceIDHeader: "Approov-TraceID")

    assertTrue(request.value(forHTTPHeaderField: "Signature")?.contains("install=:") == true,
               "The mutator bridge should still sign requests when the token header is customized")
    assertTrue(ApproovServiceStubState.lastInstallMessage?.contains("\"x-approov-token\"") == true,
               "The signature base should use the dynamic Approov token header name")
    assertFalse(ApproovServiceStubState.lastInstallMessage?.contains("\"approov-traceid\"") == true,
                "The mutator bridge should not require a trace header when none is present")
}

private func testMutatorBridgeIntegratesMessageSigningEndToEnd() throws {
    ApproovServiceStubState.reset()
    ApproovServiceStubState.installSignatureBase64 = derSignatureBase64()

    let bridge = ApproovServiceMutatorBridge.shared
    bridge.serviceMutator = defaultSigner()

    let request = NSMutableURLRequest(url: URL(string: "https://api.example.com/reply")!)
    request.httpMethod = "POST"
    request.httpBody = Data("{\"hello\":\"world\"}".utf8)
    request.setValue("Bearer jwt-token", forHTTPHeaderField: "Approov-Token")
    request.setValue("trace-123", forHTTPHeaderField: "Approov-TraceID")
    request.setValue("Bearer auth-token", forHTTPHeaderField: "Authorization")
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")

    bridge.processRequest(request, tokenHeader: "Approov-Token", traceIDHeader: "Approov-TraceID")

    assertEqual("Bearer jwt-token",
                request.value(forHTTPHeaderField: "Approov-Token"),
                "The mutator bridge should preserve the injected Approov token")
    assertEqual("trace-123",
                request.value(forHTTPHeaderField: "Approov-TraceID"),
                "The mutator bridge should preserve the injected Approov trace header")
    assertTrue(request.value(forHTTPHeaderField: "Content-Digest")?.isEmpty == false,
               "The mutator bridge should add Content-Digest when message signing runs")
    assertTrue(request.value(forHTTPHeaderField: "Signature")?.contains("install=:") == true,
               "The mutator bridge should add the Signature header")
    assertTrue(request.value(forHTTPHeaderField: "Signature-Input")?.contains("install=(") == true,
               "The mutator bridge should add the Signature-Input header")
    assertTrue(ApproovServiceStubState.lastInstallMessage?.contains("\"approov-token\"") == true,
               "The signature base should include the dynamic Approov token header")
    assertTrue(ApproovServiceStubState.lastInstallMessage?.contains("\"approov-traceid\"") == true,
               "The signature base should include the Approov trace header when present")
}

// A request the interceptor did not protect, such as one started on the main thread
// (ApproovService.m forwards it without a token), still reaches the mutator bridge. The
// default signer must leave it unsigned and must not ask the SDK for a signature.
private func testMutatorBridgeLeavesRequestWithoutTokenUnsigned() {
    ApproovServiceStubState.reset()
    ApproovServiceStubState.installSignatureBase64 = derSignatureBase64()

    let bridge = ApproovServiceMutatorBridge.shared
    bridge.serviceMutator = defaultSigner()

    let request = NSMutableURLRequest(url: URL(string: "https://api.example.com/reply")!)
    request.httpMethod = "POST"
    request.httpBody = Data("{\"hello\":\"world\"}".utf8)
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")

    var error: NSError?
    let succeeded = bridge.processRequest(request, tokenHeader: "Approov-Token",
                                          traceIDHeader: "Approov-TraceID", errorPointer: &error)

    assertTrue(succeeded, "A request without a token should proceed through the bridge")
    assertTrue(request.value(forHTTPHeaderField: "Signature") == nil,
               "A request without a token must not be signed")
    assertTrue(request.value(forHTTPHeaderField: "Signature-Input") == nil,
               "A request without a token must not get Signature-Input")
    assertTrue(request.value(forHTTPHeaderField: "Content-Digest") == nil,
               "A request without a token must not get Content-Digest")
    assertTrue(ApproovServiceStubState.lastInstallMessage == nil,
               "The SDK must not be asked for a signature for a request without a token")
}

private func testProceedingFailureStatusCanBeSignedAndBounced() throws {
    ApproovServiceStubState.reset()
    ApproovServiceStubState.installSignatureBase64 = derSignatureBase64()

    let bridge = ApproovServiceMutatorBridge.shared
    let mutator = ProceedOnSelectedStatusesMutator()
    bridge.serviceMutator = mutator

    let allowsSuccess = try mutator.handleInterceptorFetchTokenResult(
        ApproovTokenFetchResult(status: .success),
        url: targetURL().absoluteString
    )
    let allowsMitm = try mutator.handleInterceptorFetchTokenResult(
        ApproovTokenFetchResult(status: .mitmDetected),
        url: targetURL().absoluteString
    )
    let allowsNoService = try mutator.handleInterceptorFetchTokenResult(
        ApproovTokenFetchResult(status: .noApproovService),
        url: targetURL().absoluteString
    )
    assertTrue(allowsSuccess, "Custom mutator should allow SUCCESS")
    assertTrue(allowsMitm, "Custom mutator should allow MITM_DETECTED")
    assertTrue(allowsNoService, "Custom mutator should allow NO_APPROOV_SERVICE")

    let request = NSMutableURLRequest(url: targetURL())
    request.httpMethod = "POST"
    request.httpBody = Data("{\"hello\":\"world\"}".utf8)
    request.setValue("MITM_DETECTED", forHTTPHeaderField: "Approov-Token")
    request.setValue("trace-123", forHTTPHeaderField: "Approov-TraceID")
    request.setValue("Bearer auth-token", forHTTPHeaderField: "Authorization")
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")

    bridge.processRequest(request, tokenHeader: "Approov-Token", traceIDHeader: "Approov-TraceID")

    let reply = try bouncedReply(for: request as URLRequest)

    assertEqual("MITM_DETECTED",
                headerValue("Approov-Token", in: reply),
                "Worker should receive the failure reason in the Approov token header")
    assertEqual("trace-123",
                headerValue("Approov-TraceID", in: reply),
                "Worker should receive the preserved trace header")
    assertTrue(headerValue("Content-Digest", in: reply)?.isEmpty == false,
               "Worker should receive Content-Digest when the bounced request is signed")
    assertTrue(headerValue("Signature", in: reply)?.contains("install=:") == true,
               "Worker should receive the Signature header for a signed proceeding failure status")
    assertTrue(headerValue("Signature-Input", in: reply)?.contains("install=(") == true,
               "Worker should receive the Signature-Input header for a signed proceeding failure status")
    assertTrue(ApproovServiceStubState.lastInstallMessage?.contains("\"approov-token\"") == true,
               "The signature base should include the status-valued Approov token header")
    assertTrue(ApproovServiceStubState.lastInstallMessage?.contains("\"approov-traceid\"") == true,
               "The signature base should include the trace header when it is present")
}

private func testInstallSigningCanBeBouncedEndToEnd() throws {
    ApproovServiceStubState.reset()
    ApproovServiceStubState.installSignatureBase64 = derSignatureBase64()

    let bridge = ApproovServiceMutatorBridge.shared
    bridge.serviceMutator = defaultSigner()

    let request = NSMutableURLRequest(url: targetURL())
    request.httpMethod = "POST"
    request.httpBody = Data("{\"hello\":\"world\"}".utf8)
    request.setValue("Bearer jwt-token", forHTTPHeaderField: "Approov-Token")
    request.setValue("trace-123", forHTTPHeaderField: "Approov-TraceID")
    request.setValue("Bearer auth-token", forHTTPHeaderField: "Authorization")
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")

    bridge.processRequest(request, tokenHeader: "Approov-Token", traceIDHeader: "Approov-TraceID")

    let reply = try bouncedReply(for: request as URLRequest)

    assertTrue(headerValue("Signature", in: reply)?.contains("install=:") == true,
               "Worker should receive install Signature headers")
    assertTrue(headerValue("Signature-Input", in: reply)?.contains("install=(") == true,
               "Worker should receive install Signature-Input headers")
    assertFalse(headerValue("Signature", in: reply)?.contains("account=") == true,
                "Install signing should not emit account signatures")
    assertTrue(ApproovServiceStubState.lastInstallMessage?.contains("\"approov-token\"") == true,
               "Install signing should include the Approov token header in the signature base")
    assertNil(ApproovServiceStubState.lastAccountMessage,
              "Install signing should not call account signing")
}

private func testAccountSigningCanBeBouncedEndToEnd() throws {
    ApproovServiceStubState.reset()
    ApproovServiceStubState.accountSignatureBase64 = Data("account-signature".utf8).base64EncodedString()

    let factory = ApproovDefaultMessageSigning.generateDefaultSignatureParametersFactory()
    _ = factory.setUseAccountMessageSigning()
    let signer = ApproovDefaultMessageSigning().setDefaultFactory(factory)

    let bridge = ApproovServiceMutatorBridge.shared
    bridge.serviceMutator = signer

    let request = NSMutableURLRequest(url: targetURL())
    request.httpMethod = "POST"
    request.httpBody = Data("{\"hello\":\"world\"}".utf8)
    request.setValue("Bearer jwt-token", forHTTPHeaderField: "Approov-Token")
    request.setValue("trace-123", forHTTPHeaderField: "Approov-TraceID")
    request.setValue("Bearer auth-token", forHTTPHeaderField: "Authorization")
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")

    bridge.processRequest(request, tokenHeader: "Approov-Token", traceIDHeader: "Approov-TraceID")

    let reply = try bouncedReply(for: request as URLRequest)

    assertTrue(headerValue("Signature", in: reply)?.contains("account=:") == true,
               "Worker should receive account Signature headers")
    assertTrue(headerValue("Signature-Input", in: reply)?.contains("account=(") == true,
               "Worker should receive account Signature-Input headers")
    assertFalse(headerValue("Signature", in: reply)?.contains("install=") == true,
                "Account signing should not emit install signatures")
    assertTrue(ApproovServiceStubState.lastAccountMessage?.contains("\"approov-token\"") == true,
               "Account signing should include the Approov token header in the signature base")
    assertNil(ApproovServiceStubState.lastInstallMessage,
              "Account signing should not call install signing")
}

private func testSigningFailureFallbackCanBeBouncedEndToEnd() throws {
    ApproovServiceStubState.reset()

    let bridge = ApproovServiceMutatorBridge.shared
    bridge.serviceMutator = defaultSigner()

    let request = NSMutableURLRequest(url: targetURL())
    request.httpMethod = "POST"
    request.httpBody = Data("{\"hello\":\"world\"}".utf8)
    request.setValue("Bearer jwt-token", forHTTPHeaderField: "Approov-Token")
    request.setValue("trace-123", forHTTPHeaderField: "Approov-TraceID")
    request.setValue("Bearer auth-token", forHTTPHeaderField: "Authorization")
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")

    bridge.processRequest(request, tokenHeader: "Approov-Token", traceIDHeader: "Approov-TraceID")

    let reply = try bouncedReply(for: request as URLRequest)

    assertEqual("Bearer jwt-token",
                headerValue("Approov-Token", in: reply),
                "Signing fallback should preserve the Approov token header")
    assertEqual("trace-123",
                headerValue("Approov-TraceID", in: reply),
                "Signing fallback should preserve the Approov trace header")
    assertNil(headerValue("Content-Digest", in: reply),
              "Signing fallback should not leave a Content-Digest header behind")
    assertNil(headerValue("Signature", in: reply),
              "Signing fallback should not add a Signature header")
    assertNil(headerValue("Signature-Input", in: reply),
              "Signing fallback should not add a Signature-Input header")
    assertTrue(ApproovServiceStubState.lastInstallMessage?.contains("\"approov-token\"") == true,
               "Signing fallback should still attempt to sign the request")
}

private func testAccountSigningUnavailableFallsOpenThroughBridge() {
    ApproovServiceStubState.reset()

    let factory = ApproovDefaultMessageSigning.generateDefaultSignatureParametersFactory()
    _ = factory.setUseAccountMessageSigning()
    let signer = ApproovDefaultMessageSigning().setDefaultFactory(factory)

    let bridge = ApproovServiceMutatorBridge.shared
    bridge.serviceMutator = signer

    let request = NSMutableURLRequest(url: targetURL())
    request.setValue("Bearer jwt-token", forHTTPHeaderField: "Approov-Token")
    request.setValue("trace-123", forHTTPHeaderField: "Approov-TraceID")

    var error: NSError?
    let succeeded = bridge.processRequest(request,
                                          tokenHeader: "Approov-Token",
                                          traceIDHeader: "Approov-TraceID",
                                          errorPointer: &error)

    assertTrue(succeeded, "Unavailable account signing should proceed unsigned")
    assertNil(error?.localizedDescription, "Unavailable account signing should not report a strict error")
    assertNil(request.value(forHTTPHeaderField: "Signature"),
              "Unavailable account signing should not add a Signature header")
    assertNil(request.value(forHTTPHeaderField: "Signature-Input"),
              "Unavailable account signing should not add a Signature-Input header")
    assertTrue(ApproovServiceStubState.lastAccountMessage?.contains("\"approov-token\"") == true,
               "Account signing should still attempt to sign the request")
}

private func testUnsupportedSigningAlgorithmPropagatesThroughBridge() {
    ApproovServiceStubState.reset()

    let signer = ApproovDefaultMessageSigning().setDefaultFactory(UnsupportedAlgorithmFactory())
    let bridge = ApproovServiceMutatorBridge.shared
    bridge.serviceMutator = signer

    let request = NSMutableURLRequest(url: targetURL())
    request.setValue("Bearer jwt-token", forHTTPHeaderField: "Approov-Token")

    var error: NSError?
    let succeeded = bridge.processRequest(request,
                                          tokenHeader: "Approov-Token",
                                          traceIDHeader: "Approov-TraceID",
                                          errorPointer: &error)

    assertFalse(succeeded, "Unsupported signing algorithms should fail closed")
    assertTrue(error?.localizedDescription.contains("Unsupported algorithm identifier") == true,
               "Strict signing error should be reported to Objective-C")
}

private func testRequiredBodyDigestFailurePropagatesThroughBridge() throws {
    ApproovServiceStubState.reset()

    let factory = ApproovDefaultMessageSigning.generateDefaultSignatureParametersFactory()
    _ = try factory.setBodyDigestConfig(ApproovDefaultMessageSigning.DIGEST_SHA256, required: true)
    let signer = ApproovDefaultMessageSigning().setDefaultFactory(factory)
    let bridge = ApproovServiceMutatorBridge.shared
    bridge.serviceMutator = signer

    let request = NSMutableURLRequest(url: targetURL())
    request.httpMethod = "POST"
    request.setValue("Bearer jwt-token", forHTTPHeaderField: "Approov-Token")

    var error: NSError?
    let succeeded = bridge.processRequest(request,
                                          tokenHeader: "Approov-Token",
                                          traceIDHeader: "Approov-TraceID",
                                          errorPointer: &error)

    assertFalse(succeeded, "Required body digest failures should fail closed")
    assertTrue(error?.localizedDescription.contains("Failed to create required body digest") == true,
               "Required digest failure should be reported to Objective-C")
}

private func testDigestBodyBehaviorCanBeBouncedEndToEnd() throws {
    ApproovServiceStubState.reset()
    ApproovServiceStubState.installSignatureBase64 = derSignatureBase64()

    let bridge = ApproovServiceMutatorBridge.shared
    bridge.serviceMutator = defaultSigner()

    let postRequest = NSMutableURLRequest(url: targetURL())
    postRequest.httpMethod = "POST"
    postRequest.httpBody = Data("{\"hello\":\"world\"}".utf8)
    postRequest.setValue("Bearer jwt-token", forHTTPHeaderField: "Approov-Token")
    postRequest.setValue("trace-123", forHTTPHeaderField: "Approov-TraceID")
    postRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
    bridge.processRequest(postRequest, tokenHeader: "Approov-Token", traceIDHeader: "Approov-TraceID")
    let postReply = try bouncedReply(for: postRequest as URLRequest)
    assertTrue(headerValue("Content-Digest", in: postReply)?.isEmpty == false,
               "Signed POST requests should include Content-Digest")
    assertTrue(headerValue("Signature", in: postReply)?.contains("install=:") == true,
               "Signed POST requests should include Signature")

    let getRequest = NSMutableURLRequest(url: targetURL())
    getRequest.httpMethod = "GET"
    getRequest.setValue("Bearer jwt-token", forHTTPHeaderField: "Approov-Token")
    getRequest.setValue("trace-123", forHTTPHeaderField: "Approov-TraceID")
    bridge.processRequest(getRequest, tokenHeader: "Approov-Token", traceIDHeader: "Approov-TraceID")
    let getReply = try bouncedReply(for: getRequest as URLRequest)
    assertNil(headerValue("Content-Digest", in: getReply),
              "Signed GET requests without a body should not include Content-Digest")
    assertTrue(headerValue("Signature", in: getReply)?.contains("install=:") == true,
               "Signed GET requests should still include Signature")
    assertTrue(headerValue("Signature-Input", in: getReply)?.contains("install=(") == true,
               "Signed GET requests should still include Signature-Input")
}

private func testSingleSignatureApplicationCanBeBouncedEndToEnd() throws {
    ApproovServiceStubState.reset()
    ApproovServiceStubState.installSignatureBase64 = derSignatureBase64()

    let bridge = ApproovServiceMutatorBridge.shared
    bridge.serviceMutator = defaultSigner()

    let request = NSMutableURLRequest(url: targetURL())
    request.httpMethod = "POST"
    request.httpBody = Data("{\"hello\":\"world\"}".utf8)
    request.setValue("Bearer jwt-token", forHTTPHeaderField: "Approov-Token")
    request.setValue("trace-123", forHTTPHeaderField: "Approov-TraceID")
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue("stale-signature", forHTTPHeaderField: "Signature")
    request.setValue("stale-input", forHTTPHeaderField: "Signature-Input")
    request.setValue("stale-digest", forHTTPHeaderField: "Signature-Base-Digest")

    bridge.processRequest(request, tokenHeader: "Approov-Token", traceIDHeader: "Approov-TraceID")
    bridge.processRequest(request, tokenHeader: "Approov-Token", traceIDHeader: "Approov-TraceID")

    let reply = try bouncedReply(for: request as URLRequest)
    let signature = headerValue("Signature", in: reply)
    let signatureInput = headerValue("Signature-Input", in: reply)

    assertTrue(signature?.contains("install=:") == true,
               "Signed requests should include the install signature")
    assertTrue(signatureInput?.contains("install=(") == true,
               "Signed requests should include the install Signature-Input")
    assertFalse(signature?.contains("stale-signature") == true,
                "Signed requests should replace stale Signature values")
    assertFalse(signatureInput?.contains("stale-input") == true,
                "Signed requests should replace stale Signature-Input values")
    assertTrue(countOccurrences("install=:", in: signature) == 1,
               "Bounced requests should only contain one Signature entry")
    assertTrue(countOccurrences("install=", in: signatureInput) == 1,
               "Bounced requests should only contain one Signature-Input entry")
}

private func testMutatorBridgeCopiesBackFullRequestState() {
    let bridge = ApproovServiceMutatorBridge.shared
    bridge.serviceMutator = RecordingMutator { request, _ in
        var updated = request
        updated.url = URL(string: "https://api.example.com/rewritten?ok=yes")!
        updated.httpMethod = "PATCH"
        updated.httpBody = Data("rewritten-body".utf8)
        updated.timeoutInterval = 42
        updated.setValue("yes", forHTTPHeaderField: "X-Mutated")
        return updated
    }

    let request = NSMutableURLRequest(url: URL(string: "https://api.example.com/original")!)
    request.httpMethod = "POST"
    request.httpBody = Data("original-body".utf8)
    request.timeoutInterval = 5
    request.setValue("Bearer token", forHTTPHeaderField: "Approov-Token")

    bridge.processRequest(request, tokenHeader: "Approov-Token", traceIDHeader: "Approov-TraceID")

    assertEqual("https://api.example.com/rewritten?ok=yes",
                request.url?.absoluteString,
                "The mutator bridge should copy back URL changes")
    assertEqual("PATCH",
                request.httpMethod,
                "The mutator bridge should copy back the HTTP method")
    assertEqual("rewritten-body",
                request.httpBody.flatMap { String(data: $0, encoding: .utf8) },
                "The mutator bridge should copy back body data")
    assertTrue(request.timeoutInterval == 42,
               "The mutator bridge should copy back timeoutInterval changes")
    assertEqual("yes",
                request.value(forHTTPHeaderField: "X-Mutated"),
                "The mutator bridge should copy back header mutations")
}

private func testMutatorBridgePreservesHttpBodyStreams() {
    let bridge = ApproovServiceMutatorBridge.shared
    bridge.serviceMutator = RecordingMutator { request, _ in
        var updated = request
        updated.httpMethod = "PUT"
        updated.httpBody = nil
        updated.httpBodyStream = InputStream(data: Data("stream-body".utf8))
        updated.setValue("stream", forHTTPHeaderField: "X-Body-Type")
        return updated
    }

    let request = NSMutableURLRequest(url: URL(string: "https://api.example.com/upload")!)
    request.httpMethod = "POST"
    request.httpBody = Data("original-body".utf8)
    request.setValue("Bearer token", forHTTPHeaderField: "Approov-Token")

    bridge.processRequest(request, tokenHeader: "Approov-Token", traceIDHeader: "Approov-TraceID")

    assertEqual("PUT",
                request.httpMethod,
                "The mutator bridge should preserve method changes alongside stream bodies")
    assertEqual("stream-body",
                streamBytes(from: request.httpBodyStream),
                "The mutator bridge should preserve stream-backed bodies")
    assertEqual("stream",
                request.value(forHTTPHeaderField: "X-Body-Type"),
                "The mutator bridge should preserve header changes for stream-backed requests")
}

private func testMutatorBridgePropagatesCustomFetchTokenErrors() {
    let bridge = ApproovServiceMutatorBridge.shared
    bridge.serviceMutator = RecordingMutator(handleFetchToken: { _, _ in
        throw ApproovServiceError.permanentError(message: "custom no service block")
    })

    var error: NSError?
    let shouldProceed = bridge.handleInterceptorFetchTokenResult(
        ApproovTokenFetchResult(status: .noApproovService),
        url: "example.com",
        errorPointer: &error
    )

    assertFalse(shouldProceed,
                "Custom fetch-token mutators should be able to block NO_APPROOV_SERVICE results")
    assertTrue(error?.localizedDescription.contains("custom no service block") == true,
               "The bridge should surface custom fetch-token errors back to Objective-C")
    assertEqual("general",
                error?.userInfo["type"] as? String,
                "Permanent mutator errors should expose the general error type")
}

// records the bridge log lines written while the given block runs
private func capturedLogLines(_ block: () throws -> Void) rethrows -> [(Int, String)] {
    var lines: [(Int, String)] = []
    let previousLevel = ApproovServiceMutatorBridge.logLevel
    ApproovServiceMutatorBridge.logLevel = 0
    ApproovServiceMutatorBridge.logSinkForTesting = { level, message in
        lines.append((level, message))
    }
    defer {
        ApproovServiceMutatorBridge.logSinkForTesting = nil
        ApproovServiceMutatorBridge.logLevel = previousLevel
    }
    try block()
    return lines
}

private func levels(containing text: String, in lines: [(Int, String)]) -> [Int] {
    return lines.filter { $0.1.contains(text) }.map { $0.0 }
}

private func signedGet(_ url: String) throws -> URLRequest {
    var request = URLRequest(url: URL(string: url)!)
    request.httpMethod = "GET"
    request.setValue("Bearer jwt-token", forHTTPHeaderField: "Approov-Token")
    request.setValue("trace-123", forHTTPHeaderField: "Approov-TraceID")
    return try defaultSigner().handleInterceptorProcessedRequest(request, changes: defaultChanges())
}

private func testSignatureTimesUseTheServerAdjustedTime() throws {
    ApproovServiceStubState.reset()
    ApproovServiceStubState.installSignatureBase64 = derSignatureBase64()
    ApproovServiceStubState.approovEnabled = true
    Approov.serverAdjustedCurrentTimeMS = 1_000_000_000_123
    defer { Approov.serverAdjustedCurrentTimeMS = 0 }

    let signed = try signedGet("https://api.example.com/time")

    let signatureInput = signed.value(forHTTPHeaderField: "Signature-Input")
    assertTrue((signatureInput?.contains(";created=1000000000") == true) && (signatureInput?.contains(";expires=1000000015") == true),
               "created and expires should follow the Approov server time (got \(signatureInput ?? "nil"))")
    let message = ApproovServiceStubState.lastInstallMessage
    assertTrue((message?.contains(";created=1000000000") == true) && (message?.contains(";expires=1000000015") == true),
               "The signature base should carry the server adjusted times")
}

private func testSignatureTimesFallBackToTheDeviceClockWithOneWarning() throws {
    ApproovServiceStubState.reset()
    ApproovServiceStubState.installSignatureBase64 = derSignatureBase64()
    ApproovDefaultMessageSigning.resetDeviceClockWarningForTesting()
    Approov.serverAdjustedCurrentTimeMS = 1_000_000_000_123
    defer { Approov.serverAdjustedCurrentTimeMS = 0 }

    let lines = try capturedLogLines {
        // Approov not enabled: the SDK time is not used
        let before = Int64(Date().timeIntervalSince1970)
        let signed = try signedGet("https://api.example.com/time")
        assertFalse(signed.value(forHTTPHeaderField: "Signature-Input")?.contains("created=1000000000") == true,
                    "The SDK time should not be used when Approov is not enabled")
        assertTrue(signed.value(forHTTPHeaderField: "Signature-Input")?.contains("created=\(before)") == true
                   || signed.value(forHTTPHeaderField: "Signature-Input")?.contains("created=\(before + 1)") == true,
                   "created should follow the device clock when Approov is not enabled")

        // Approov enabled but no time from the SDK
        ApproovServiceStubState.approovEnabled = true
        Approov.serverAdjustedCurrentTimeMS = 0
        _ = try signedGet("https://api.example.com/time")
    }
    assertTrue(levels(containing: "device clock", in: lines) == [3],
               "The device clock fallback should log one warning per process (got \(lines))")
}

// the target URI keeps an explicit default port, as URLSession sends it (Host: api.example.com:443)
private func testTargetUriKeepsAnExplicitDefaultPort() throws {
    ApproovServiceStubState.reset()
    ApproovServiceStubState.installSignatureBase64 = derSignatureBase64()

    _ = try signedGet("https://api.example.com:443/a?b=c")
    assertTrue(ApproovServiceStubState.lastInstallMessage?.contains("\"@target-uri\": https://api.example.com:443/a?b=c\n") == true,
               "The default https port should stay in @target-uri (got \(ApproovServiceStubState.lastInstallMessage ?? "nil"))")

    _ = try signedGet("http://api.example.com:80/a")
    assertTrue(ApproovServiceStubState.lastInstallMessage?.contains("\"@target-uri\": http://api.example.com:80/a\n") == true,
               "The default http port should stay in @target-uri")

    _ = try signedGet("https://api.example.com:8443/a")
    assertTrue(ApproovServiceStubState.lastInstallMessage?.contains("\"@target-uri\": https://api.example.com:8443/a\n") == true,
               "A port that is not the default should stay in @target-uri")

    _ = try signedGet("http://api.example.com:443/a")
    assertTrue(ApproovServiceStubState.lastInstallMessage?.contains("\"@target-uri\": http://api.example.com:443/a\n") == true,
               "Port 443 should stay in @target-uri for http")
}

// the target URI leaves out the user info, which URLSession never sends
private func testTargetUriLeavesOutTheUserInfo() throws {
    ApproovServiceStubState.reset()
    ApproovServiceStubState.installSignatureBase64 = derSignatureBase64()

    _ = try signedGet("https://user:secret@api.example.com/a?b=c")
    let message = ApproovServiceStubState.lastInstallMessage ?? "nil"
    assertTrue(message.contains("\"@target-uri\": https://api.example.com/a?b=c\n"),
               "The user info should be left out of @target-uri (got \(message))")
    assertTrue(!message.contains("secret"), "The password should not be in the signature base")
}

private func testSignedComponentsComeFromTheSentUrl() throws {
    ApproovServiceStubState.reset()
    ApproovServiceStubState.installSignatureBase64 = derSignatureBase64()
    ApproovServiceStubState.accountSignatureBase64 = Data([1, 2, 3, 4]).base64EncodedString()

    _ = try signedGet("https://host/p%2Fx?q=a%20b#f")
    assertTrue(ApproovServiceStubState.lastInstallMessage?.contains("\"@target-uri\": https://host/p%2Fx?q=a%20b\n") == true,
               "The fragment should be left out of @target-uri (got \(ApproovServiceStubState.lastInstallMessage ?? "nil"))")

    func provider(_ url: String) -> ApproovURLSessionComponentProvider {
        return ApproovURLSessionComponentProvider(request: URLRequest(url: URL(string: url)!))
    }
    let authorities = [
        ("https://API.Example.com:8443/p", "api.example.com:8443"),
        ("https://api.example.com:443/p", "api.example.com"),
        ("http://api.example.com:443/p", "api.example.com:443"),
        ("http://[::1]:8080/p", "[::1]:8080"),
    ]
    for (url, authority) in authorities {
        assertTrue(provider(url).getAuthority() == authority,
                   "@authority of \(url) should be \(authority) (got \(provider(url).getAuthority()))")
    }
    assertTrue(provider("https://host/p?q=a%20b#f").getQuery() == "?q=a%20b",
               "@query should start with ? (got \(provider("https://host/p?q=a%20b#f").getQuery()))")
    assertTrue(provider("https://host/p").getQuery() == "?", "@query without a query should be ?")

    // a host factory applies whatever the port of the request
    let signer = defaultSigner().putHostFactory(hostName: "api.example.com",
        factory: ApproovDefaultMessageSigning.generateDefaultSignatureParametersFactory().setUseAccountMessageSigning())
    for url in ["https://api.example.com/p", "https://api.example.com:8443/p"] {
        var request = URLRequest(url: URL(string: url)!)
        request.setValue("Bearer jwt-token", forHTTPHeaderField: "Approov-Token")
        request.setValue("trace-123", forHTTPHeaderField: "Approov-TraceID")
        let signed = try signer.handleInterceptorProcessedRequest(request, changes: defaultChanges())
        assertTrue(memberNames(signed) == ["account"],
                   "The host factory should sign \(url) (got \(memberNames(signed)))")
    }
}

// the members of a Signature or Signature-Input dictionary with their values as sent
private func members(_ header: String?) -> [String: String] {
    guard let header else { return [:] }
    var result: [String: String] = [:]
    var depth = 0
    var start = header.startIndex
    func add(_ member: Substring) {
        let trimmed = member.trimmingCharacters(in: .whitespaces)
        if let equals = trimmed.firstIndex(of: "=") {
            result[String(trimmed[..<equals])] = String(trimmed[trimmed.index(after: equals)...])
        }
    }
    for index in header.indices {
        let c = header[index]
        if c == "(" { depth += 1 } else if c == ")" { depth -= 1 }
        if (c == ",") && (depth == 0) {
            add(header[start..<index])
            start = header.index(after: index)
        }
    }
    add(header[start...])
    return result
}

private func memberNames(_ request: URLRequest) -> Set<String> {
    return Set(members(request.value(forHTTPHeaderField: "Signature")).keys)
}

private func combinedRequest(_ url: String = "https://api.example.com/combined") -> URLRequest {
    var request = URLRequest(url: URL(string: url)!)
    request.httpMethod = "POST"
    request.httpBody = Data("{\"hello\":\"world\"}".utf8)
    request.setValue("Bearer jwt-token", forHTTPHeaderField: "Approov-Token")
    request.setValue("trace-123", forHTTPHeaderField: "Approov-TraceID")
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    return request
}

private func accountSignatureBase64() -> String {
    return Data("account-signature".utf8).base64EncodedString()
}

// a mutator that marks the request it processed and adds a query parameter to it
private final class MarkingMutator: ApproovServiceMutator {
    var calls = 0

    func handleInterceptorProcessedRequest(_ request: URLRequest, changes: ApproovRequestMutations) throws -> URLRequest {
        calls += 1
        var marked = request
        marked.setValue("marked", forHTTPHeaderField: "X-Mutator")
        if let url = request.url?.absoluteString {
            marked.url = URL(string: url + (url.contains("?") ? "&" : "?") + "by=delegate")
        }
        return marked
    }
}

// a mutator that records each decision it is asked for; each decision differs from the default one, so
// its result shows that the decision was made here
private final class DecisionRecordingMutator: ApproovServiceMutator, CustomStringConvertible {
    var calls: [String] = []
    var description: String { return "Recording" }

    func handlePrecheckResult(_ approovResults: ApproovTokenFetchResult) throws {
        calls.append("handlePrecheckResult:" + Approov.string(from: approovResults.status))
    }

    func handleFetchTokenResult(_ approovResults: ApproovTokenFetchResult) throws {
        calls.append("handleFetchTokenResult:" + Approov.string(from: approovResults.status))
    }

    func handleFetchSecureStringResult(_ approovResults: ApproovTokenFetchResult, operation: String, key: String) throws {
        calls.append("handleFetchSecureStringResult:\(operation):\(key):" + Approov.string(from: approovResults.status))
    }

    func handleFetchCustomJWTResult(_ approovResults: ApproovTokenFetchResult) throws {
        calls.append("handleFetchCustomJWTResult:" + Approov.string(from: approovResults.status))
    }

    func handleInterceptorShouldProcessRequest(_ request: URLRequest) throws -> Bool {
        calls.append("handleInterceptorShouldProcessRequest:" + (request.url?.path ?? ""))
        return request.url?.path != "/skip"
    }

    func handleInterceptorFetchTokenResult(_ approovResults: ApproovTokenFetchResult, url: String) throws -> Bool {
        calls.append("handleInterceptorFetchTokenResult:" + Approov.string(from: approovResults.status))
        return true
    }

    func handleInterceptorHeaderSubstitutionResult(_ approovResults: ApproovTokenFetchResult, header: String) throws -> Bool {
        calls.append("handleInterceptorHeaderSubstitutionResult:" + header)
        return true
    }

    func handleInterceptorQueryParamSubstitutionResult(_ approovResults: ApproovTokenFetchResult, queryKey: String) throws -> Bool {
        calls.append("handleInterceptorQueryParamSubstitutionResult:" + queryKey)
        return true
    }

    func handleInterceptorProcessedRequest(_ request: URLRequest, changes: ApproovRequestMutations) throws -> URLRequest {
        calls.append("handleInterceptorProcessedRequest")
        var recorded = request
        recorded.setValue("recorded", forHTTPHeaderField: "X-Mutator")
        return recorded
    }

    func handlePinningShouldProcessRequest(_ request: URLRequest) -> Bool {
        calls.append("handlePinningShouldProcessRequest")
        return false
    }
}

private func testEachDecisionHookIsDelegated() throws {
    ApproovServiceStubState.reset()
    ApproovServiceStubState.installSignatureBase64 = derSignatureBase64()

    let recording = DecisionRecordingMutator()
    let factory = ApproovDefaultMessageSigning.generateDefaultSignatureParametersFactory().addOptionalHeaders(["X-Mutator"])
    let signer = ApproovDefaultMessageSigning(decisions: recording).setDefaultFactory(factory)
    let rejected = ApproovTokenFetchResult(status: .rejected)

    // each REJECTED result is decided by the recording mutator, which does not throw
    try signer.handlePrecheckResult(rejected)
    try signer.handleFetchTokenResult(rejected)
    try signer.handleFetchSecureStringResult(rejected, operation: "lookup", key: "some-key")
    try signer.handleFetchCustomJWTResult(rejected)
    let skipped = try signer.handleInterceptorShouldProcessRequest(URLRequest(url: URL(string: "https://api.example.com/skip")!))
    let proceeded = try signer.handleInterceptorFetchTokenResult(rejected, url: "https://api.example.com/a")
    let header = try signer.handleInterceptorHeaderSubstitutionResult(rejected, header: "Api-Key")
    let query = try signer.handleInterceptorQueryParamSubstitutionResult(rejected, queryKey: "k")
    let pinned = signer.handlePinningShouldProcessRequest(URLRequest(url: URL(string: "https://api.example.com/")!))
    let processed = try signer.handleInterceptorProcessedRequest(combinedRequest(), changes: defaultChanges())

    assertFalse(skipped, "handleInterceptorShouldProcessRequest should be decided by the given mutator")
    assertTrue(proceeded, "handleInterceptorFetchTokenResult should be decided by the given mutator")
    assertTrue(header, "handleInterceptorHeaderSubstitutionResult should be decided by the given mutator")
    assertTrue(query, "handleInterceptorQueryParamSubstitutionResult should be decided by the given mutator")
    assertFalse(pinned, "handlePinningShouldProcessRequest should be decided by the given mutator")
    assertEqual("recorded", processed.value(forHTTPHeaderField: "X-Mutator"),
                "The given mutator should process the request before signing")
    assertTrue(processed.value(forHTTPHeaderField: "Signature-Input")?.contains("\"x-mutator\"") == true,
               "The signature should cover the change made by the given mutator")
    for expected in ["handlePrecheckResult:REJECTED",
                     "handleFetchTokenResult:REJECTED",
                     "handleFetchSecureStringResult:lookup:some-key:REJECTED",
                     "handleFetchCustomJWTResult:REJECTED",
                     "handleInterceptorShouldProcessRequest:/skip",
                     "handleInterceptorFetchTokenResult:REJECTED",
                     "handleInterceptorHeaderSubstitutionResult:Api-Key",
                     "handleInterceptorQueryParamSubstitutionResult:k",
                     "handlePinningShouldProcessRequest",
                     "handleInterceptorProcessedRequest"] {
        assertTrue(recording.calls.contains(expected), "\(expected) was not delegated: \(recording.calls)")
    }
    assertEqual("ApproovDefaultMessageSigning(Recording)", String(describing: signer),
                "The description should name the given mutator")
}

private func testTheDelegatesProcessedRequestRunsFirstAndIsSigned() throws {
    ApproovServiceStubState.reset()
    ApproovServiceStubState.installSignatureBase64 = derSignatureBase64()

    let marking = MarkingMutator()
    let factory = ApproovDefaultMessageSigning.generateDefaultSignatureParametersFactory().addOptionalHeaders(["X-Mutator"])
    let signed = try ApproovDefaultMessageSigning(decisions: marking).setDefaultFactory(factory)
        .handleInterceptorProcessedRequest(combinedRequest("https://api.example.com/a?k=v"), changes: defaultChanges())

    assertTrue(marking.calls == 1, "The given mutator should process the request once")
    assertEqual("marked", signed.value(forHTTPHeaderField: "X-Mutator"), "The given mutator's header should be kept")
    assertEqual("https://api.example.com/a?k=v&by=delegate", signed.url?.absoluteString,
                "The given mutator's URL change should be kept")
    assertTrue(signed.value(forHTTPHeaderField: "Signature-Input")?.contains("\"x-mutator\"") == true,
               "The given mutator's header should be covered by the signature")
    assertTrue(ApproovServiceStubState.lastInstallMessage?.contains("by=delegate") == true,
               "The signature base should use the URL the given mutator set")
    assertTrue(memberNames(signed) == ["install"], "The default factory should add only the install signature")
}

// describes the token decision of a mutator for a status, including an abort and its kind, so that two
// mutators can be compared
private func tokenDecision(_ mutator: ApproovServiceMutator, _ status: ApproovTokenFetchStatus) -> String {
    do {
        return String(try mutator.handleInterceptorFetchTokenResult(ApproovTokenFetchResult(status: status),
                                                                    url: "https://api.example.com/a"))
    } catch ApproovServiceError.networkingError {
        return "network abort"
    } catch ApproovServiceError.permanentError {
        return "permanent abort"
    } catch {
        return "abort \(error)"
    }
}

private func testInitStillMakesTheDefaultDecisions() throws {
    let signer = ApproovDefaultMessageSigning()
    assertEqual("ApproovDefaultMessageSigning", String(describing: signer), "The init() description should not change")
    for status in [ApproovTokenFetchStatus.noApproovService, .noNetwork, .unknownURL, .success] {
        let expected = tokenDecision(ApproovServiceMutatorDefault.shared, status)
        let actual = tokenDecision(signer, status)
        assertTrue(actual == expected, "init() should make the default decision for \(status)")
    }
    do {
        _ = try signer.handleInterceptorFetchTokenResult(ApproovTokenFetchResult(status: .rejected),
                                                         url: "https://api.example.com/a")
        fail("init() should abort a REJECTED token fetch")
    } catch {
    }
    do {
        try signer.handleFetchTokenResult(ApproovTokenFetchResult(status: .rejected))
        fail("init() should keep the default fetchToken decision")
    } catch {
    }
}

private func testCombinedMakesTheGivenDecisionsAndSignsBoth() throws {
    ApproovServiceStubState.reset()
    ApproovServiceStubState.installSignatureBase64 = derSignatureBase64()
    ApproovServiceStubState.accountSignatureBase64 = accountSignatureBase64()

    let alwaysProceed = ApproovDefaultMessageSigning.combined(decisions: .ALWAYS_PROCEED)
    let proceeds = try alwaysProceed.handleInterceptorFetchTokenResult(ApproovTokenFetchResult(status: .noNetwork),
                                                                       url: "https://api.example.com/a")
    assertTrue(proceeds, "combined(decisions: .ALWAYS_PROCEED) should proceed on NO_NETWORK")
    let signed = try alwaysProceed.handleInterceptorProcessedRequest(combinedRequest(), changes: defaultChanges())
    assertTrue(memberNames(signed) == ["install", "account"],
               "combined() should add the install and the account signature (got \(memberNames(signed)))")

    let closeFailure = ApproovDefaultMessageSigning.combined(decisions: .CLOSE_FAILURE)
    assertEqual("network abort", tokenDecision(closeFailure, .noNetwork),
                "combined(decisions: .CLOSE_FAILURE) should keep the default NO_NETWORK decision")

    let recording = DecisionRecordingMutator()
    let recorded = try ApproovDefaultMessageSigning.combined(decisions: recording)
        .handleInterceptorFetchTokenResult(ApproovTokenFetchResult(status: .rejected), url: "https://api.example.com/b")
    assertTrue(recorded, "combined(decisions:) should make the decisions of the given mutator")
    assertTrue(recording.calls.contains("handleInterceptorFetchTokenResult:REJECTED"), "\(recording.calls)")
}

private func testCombinedWithoutDecisionsMakesTheDefaultDecisions() throws {
    ApproovServiceStubState.reset()
    ApproovServiceStubState.installSignatureBase64 = derSignatureBase64()
    ApproovServiceStubState.accountSignatureBase64 = accountSignatureBase64()

    let signer = ApproovDefaultMessageSigning.combined()
    for status in [ApproovTokenFetchStatus.noNetwork, .unknownURL, .noApproovService] {
        let expected = tokenDecision(ApproovServiceMutatorDefault.shared, status)
        let actual = tokenDecision(signer, status)
        assertTrue(actual == expected, "combined() should make the default decision for \(status)")
    }
    do {
        _ = try signer.handleInterceptorFetchTokenResult(ApproovTokenFetchResult(status: .rejected),
                                                         url: "https://api.example.com/a")
        fail("combined() should abort a REJECTED token fetch")
    } catch {
    }
    let signed = try signer.handleInterceptorProcessedRequest(combinedRequest(), changes: defaultChanges())
    assertTrue(memberNames(signed) == ["install", "account"], "combined() should add both signatures")
    assertFalse(ApproovDefaultMessageSigning.combined() === ApproovDefaultMessageSigning.combined(),
                "combined() should return a new instance each time")
}

private func testCombinedMembersEachHaveTheirOwnAlgorithm() throws {
    ApproovServiceStubState.reset()
    ApproovServiceStubState.installSignatureBase64 = derSignatureBase64()
    ApproovServiceStubState.accountSignatureBase64 = accountSignatureBase64()

    let signed = try ApproovDefaultMessageSigning.combined()
        .handleInterceptorProcessedRequest(combinedRequest(), changes: defaultChanges())
    let signatures = members(signed.value(forHTTPHeaderField: "Signature"))
    let inputs = members(signed.value(forHTTPHeaderField: "Signature-Input"))

    assertEqual(":\(rawP1363SignatureBase64()):", signatures["install"], "The install member should carry the install signature")
    assertEqual(":\(accountSignatureBase64()):", signatures["account"], "The account member should carry the account signature")
    assertTrue(inputs["install"]?.contains("alg=\"ecdsa-p256-sha256\"") == true, "The install input should name ES256")
    assertTrue(inputs["account"]?.contains("alg=\"hmac-sha256\"") == true, "The account input should name HS256")
    assertTrue(ApproovServiceStubState.lastInstallMessage?.contains("alg=\"ecdsa-p256-sha256\"") == true,
               "The install signature base should name ES256")
    assertTrue(ApproovServiceStubState.lastAccountMessage?.contains("alg=\"hmac-sha256\"") == true,
               "The account signature base should name HS256")
    assertTrue(inputs["install"]?.contains("\"content-digest\"") == true, "Both members should cover the body digest")
    assertTrue(inputs["account"]?.contains("\"content-digest\"") == true, "Both members should cover the body digest")

    // the factory form gives the same members
    let factory = ApproovDefaultMessageSigning.generateDefaultSignatureParametersFactory().setUseInstallAndAccountMessageSigning()
    let factorySigned = try ApproovDefaultMessageSigning().setDefaultFactory(factory)
        .handleInterceptorProcessedRequest(combinedRequest(), changes: defaultChanges())
    assertTrue(memberNames(factorySigned) == ["install", "account"],
               "setUseInstallAndAccountMessageSigning should add both signatures")
}

private func testSerializeDictionaryEntries() throws {
    let signatures = try SFV.serializeDictionary(entries: [("install", Data([1, 2])), ("account", Data([3]))])
    assertTrue(signatures?.contains("install=:AQI=:") == true, "serializeDictionary(entries:) should write each byte sequence")
    assertTrue(signatures?.contains("account=:Aw==:") == true, "serializeDictionary(entries:) should write each byte sequence")
    let inputs = try SFV.serializeDictionary(entries: [("install", InnerList()), ("account", InnerList())])
    assertTrue(Set(members(inputs).keys) == ["install", "account"],
               "serializeDictionary(entries:) should write each inner list")
}

// signs one request with both signatures, the given ones being unavailable
@discardableResult
private func signCombined(installMissing: Bool, accountMissing: Bool) throws -> URLRequest {
    ApproovServiceStubState.installSignatureBase64 = installMissing ? nil : derSignatureBase64()
    ApproovServiceStubState.accountSignatureBase64 = accountMissing ? nil : accountSignatureBase64()
    var error: NSError?
    let request = NSMutableURLRequest(url: URL(string: "https://api.example.com/missing")!)
    request.setValue("Bearer jwt-token", forHTTPHeaderField: "Approov-Token")
    let bridge = ApproovServiceMutatorBridge.shared
    bridge.serviceMutator = ApproovDefaultMessageSigning.combined()
    let succeeded = bridge.processRequest(request, tokenHeader: "Approov-Token", traceIDHeader: nil, errorPointer: &error)
    assertTrue(succeeded, "A missing signature should not stop the request (\(String(describing: error)))")
    return request as URLRequest
}

private func testAMissingInstallSignatureWarnsOnceThenLogsAtDebug() throws {
    ApproovServiceStubState.reset()
    ApproovDefaultMessageSigning.resetMissingSignatureLogsForTesting()
    var request: URLRequest?
    let lines = try capturedLogLines {
        request = try signCombined(installMissing: true, accountMissing: false)
        try signCombined(installMissing: true, accountMissing: false)
    }
    assertTrue(request.map { memberNames($0) } == ["account"], "The request should be signed with the account signature only")
    assertTrue(levels(containing: "install message signature", in: lines) == [3, 1],
               "A missing install signature should warn once then log at debug (got \(lines))")
    assertTrue(levels(containing: "account message signature", in: lines).isEmpty,
               "The account signature should not be reported")
}

private func testAMissingAccountSignatureWarnsOnceThenLogsAtDebug() throws {
    ApproovServiceStubState.reset()
    ApproovDefaultMessageSigning.resetMissingSignatureLogsForTesting()
    var request: URLRequest?
    let lines = try capturedLogLines {
        request = try signCombined(installMissing: false, accountMissing: true)
        try signCombined(installMissing: false, accountMissing: true)
    }
    assertTrue(request.map { memberNames($0) } == ["install"], "The request should be signed with the install signature only")
    assertTrue(levels(containing: "account message signature", in: lines) == [3, 1],
               "A missing account signature should warn once then log at debug (got \(lines))")
    assertTrue(levels(containing: "install message signature", in: lines).isEmpty,
               "The install signature should not be reported")
}

private func testBothMissingLogsAnErrorOnceThenDebugAndSendsUnsigned() throws {
    ApproovServiceStubState.reset()
    ApproovDefaultMessageSigning.resetMissingSignatureLogsForTesting()
    var request: URLRequest?
    let lines = try capturedLogLines {
        request = try signCombined(installMissing: true, accountMissing: true)
        try signCombined(installMissing: true, accountMissing: true)
    }
    assertNil(request?.value(forHTTPHeaderField: "Signature"), "The request should be sent unsigned")
    assertNil(request?.value(forHTTPHeaderField: "Signature-Input"), "The request should be sent unsigned")
    assertTrue(levels(containing: "No message signature", in: lines) == [4, 1],
               "An unsigned request should log an error once then debug (got \(lines))")
    assertTrue(levels(containing: "signed without it", in: lines).isEmpty,
               "An unsigned request should not report each missing signature")
}

private func testResetRestoresTheFirstTimeBehaviour() throws {
    ApproovServiceStubState.reset()
    ApproovDefaultMessageSigning.resetMissingSignatureLogsForTesting()
    let lines = try capturedLogLines {
        try signCombined(installMissing: true, accountMissing: false)
        try signCombined(installMissing: true, accountMissing: false)
        ApproovDefaultMessageSigning.resetMissingSignatureLogsForTesting()
        try signCombined(installMissing: true, accountMissing: false)
    }
    assertTrue(levels(containing: "install message signature", in: lines) == [3, 1, 3],
               "The reset should restore the first time behaviour (got \(lines))")
}

private func testMalformedInstallSignatureIsLeftOut() throws {
    let malformed: [[UInt8]] = [
        [],
        [0x30],
        [0x30, 0x01, 0x02],
        [0x30, 0x03, 0x02, 0x05, 0x01],
        [0x30, 0x04, 0x02, 0x01, 0x01, 0x02],
        [0x30, 0x05, 0x02, 0x01, 0x01, 0x02, 0x04],
        [0x30, 0x06, 0x02, 0x00, 0x02, 0x01, 0x02, 0x00],
        [0x31, 0x06, 0x02, 0x01, 0x01, 0x02, 0x01, 0x02],
    ]
    for bytes in malformed {
        ApproovServiceStubState.reset()
        ApproovServiceStubState.installSignatureBase64 = Data(bytes).base64EncodedString()
        ApproovServiceStubState.accountSignatureBase64 = accountSignatureBase64()

        let unsigned = try defaultSigner().handleInterceptorProcessedRequest(combinedRequest(), changes: defaultChanges())
        assertNil(unsigned.value(forHTTPHeaderField: "Signature"),
                  "A malformed install signature \(bytes) should leave the request unsigned")

        let combined = try ApproovDefaultMessageSigning.combined()
            .handleInterceptorProcessedRequest(combinedRequest(), changes: defaultChanges())
        assertTrue(memberNames(combined) == ["account"],
                   "A malformed install signature \(bytes) should be left out of a combined signature")
    }
}
private func testATokenHeaderThatIsAlsoAnOptionalHeaderIsCoveredOnce() throws {
    ApproovServiceStubState.reset()
    ApproovServiceStubState.installSignatureBase64 = derSignatureBase64()
    let changes = ApproovRequestMutations()
    changes.setTokenHeaderKey("Authorization")
    changes.setTraceIDHeaderKey("Approov-TraceID")
    var request = URLRequest(url: URL(string: "https://api.example.com/reply")!)
    request.setValue("Bearer jwt-token", forHTTPHeaderField: "Authorization")
    request.setValue("trace-123", forHTTPHeaderField: "Approov-TraceID")

    let signed = try defaultSigner().handleInterceptorProcessedRequest(request, changes: changes)

    let base = ApproovServiceStubState.lastInstallMessage ?? ""
    assertEqual("1", String(base.components(separatedBy: "\n\"authorization\": ").count - 1),
                "The signature base must cover authorization once: \(base)")
    let input = signed.value(forHTTPHeaderField: "Signature-Input") ?? ""
    assertEqual("1", String(input.components(separatedBy: "\"authorization\"").count - 1),
                "Signature-Input must list authorization once: \(input)")
}


@main
struct ApproovMessageSigningTestsRunner {
    static func main() {
        do {
            try testDefaultSigningAddsRequiredHeadersAndComputesTheSignature()
            try testDefaultSigningIsIdempotentAndDoesNotDoubleSign()
            try testDefaultSigningCanonicalizesRootTargetUri()
            try testMutatorBridgeSignsWithCustomTokenHeaderAndOptionalTrace()
            try testMutatorBridgeIntegratesMessageSigningEndToEnd()
            testMutatorBridgeLeavesRequestWithoutTokenUnsigned()
            try testProceedingFailureStatusCanBeSignedAndBounced()
            try testInstallSigningCanBeBouncedEndToEnd()
            try testAccountSigningCanBeBouncedEndToEnd()
            try testSigningFailureFallbackCanBeBouncedEndToEnd()
            testAccountSigningUnavailableFallsOpenThroughBridge()
            testUnsupportedSigningAlgorithmPropagatesThroughBridge()
            try testRequiredBodyDigestFailurePropagatesThroughBridge()
            try testDigestBodyBehaviorCanBeBouncedEndToEnd()
            try testSingleSignatureApplicationCanBeBouncedEndToEnd()
            testMutatorBridgeCopiesBackFullRequestState()
            testMutatorBridgePreservesHttpBodyStreams()
            testMutatorBridgePropagatesCustomFetchTokenErrors()
            try testSignatureTimesUseTheServerAdjustedTime()
            try testSignatureTimesFallBackToTheDeviceClockWithOneWarning()
            try testTargetUriKeepsAnExplicitDefaultPort()
            try testTargetUriLeavesOutTheUserInfo()
            try testSignedComponentsComeFromTheSentUrl()
            try testEachDecisionHookIsDelegated()
            try testTheDelegatesProcessedRequestRunsFirstAndIsSigned()
            try testInitStillMakesTheDefaultDecisions()
            try testCombinedMakesTheGivenDecisionsAndSignsBoth()
            try testCombinedWithoutDecisionsMakesTheDefaultDecisions()
            try testCombinedMembersEachHaveTheirOwnAlgorithm()
            try testSerializeDictionaryEntries()
            try testAMissingInstallSignatureWarnsOnceThenLogsAtDebug()
            try testAMissingAccountSignatureWarnsOnceThenLogsAtDebug()
            try testBothMissingLogsAnErrorOnceThenDebugAndSendsUnsigned()
            try testResetRestoresTheFirstTimeBehaviour()
            try testMalformedInstallSignatureIsLeftOut()
            try testATokenHeaderThatIsAlsoAnOptionalHeaderIsCoveredOnce()
        } catch {
            fail("Unexpected Swift message-signing test error: \(error)")
        }

        if failureCount > 0 {
            fputs("\(failureCount) Swift message-signing test(s) failed\n", stderr)
            exit(1)
        }

        print("All iOS Swift message-signing tests passed")
    }
}
