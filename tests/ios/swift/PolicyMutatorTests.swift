import Foundation
import Approov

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

private func assertEqualInt(_ expected: Int32, _ actual: Int32, _ message: String) {
    if expected != actual {
        fail("\(message) (expected \(expected), got \(actual))")
    }
}

// A minimal but valid ASN.1 DER ES256 signature (SEQUENCE { INTEGER 1, INTEGER 2 })
// so the delegated install-signing path produces a Signature header.
private func derSignatureBase64() -> String {
    let der = Data([0x30, 0x06, 0x02, 0x01, 0x01, 0x02, 0x01, 0x02])
    return der.base64EncodedString()
}

private func defaultChanges() -> ApproovRequestMutations {
    let changes = ApproovRequestMutations()
    changes.setTokenHeaderKey("Approov-Token")
    changes.setTraceIDHeaderKey("Approov-TraceID")
    return changes
}

private func signableRequestFixture() -> URLRequest {
    var request = URLRequest(url: URL(string: "https://api.example.com/reply")!)
    request.httpMethod = "POST"
    request.httpBody = Data("{\"hello\":\"world\"}".utf8)
    request.setValue("Bearer jwt-token", forHTTPHeaderField: "Approov-Token")
    request.setValue("trace-123", forHTTPHeaderField: "Approov-TraceID")
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    return request
}

private func result(_ status: ApproovTokenFetchStatus) -> ApproovTokenFetchResult {
    return ApproovTokenFetchResult(status: status)
}

// Returns the PROCEED/FORWARD boolean, or records a failure and returns nil if
// the mutator unexpectedly threw (i.e. it BLOCKED when it should not have).
private func proceedDecision(_ mutator: PolicyMutator,
                             _ status: ApproovTokenFetchStatus,
                             _ context: String) -> Bool? {
    do {
        return try mutator.handleInterceptorFetchTokenResult(result(status),
                                                             url: "https://api.example.com/reply")
    } catch {
        fail("\(context): \(status) unexpectedly threw (\(error))")
        return nil
    }
}

private func headerSubstitutionDecision(_ mutator: PolicyMutator,
                                        _ status: ApproovTokenFetchStatus,
                                        _ context: String) -> Bool? {
    do {
        return try mutator.handleInterceptorHeaderSubstitutionResult(result(status),
                                                                    header: "Api-Key")
    } catch {
        fail("\(context): \(status) unexpectedly threw (\(error))")
        return nil
    }
}

// Asserts that the mutator BLOCKS the given status: it must throw
// ApproovServiceError.permanentError (userInfo type "general"), never return
// false. Returning false would send the request with no Approov headers
// and diverge from Android's hard-fail.
private func assertBlocks(_ mutator: PolicyMutator,
                          _ status: ApproovTokenFetchStatus,
                          _ context: String) {
    do {
        let proceeded = try mutator.handleInterceptorFetchTokenResult(
            result(status),
            url: "https://api.example.com/reply")
        fail("\(context): expected \(status) to BLOCK by throwing, but it returned \(proceeded)")
    } catch let ApproovServiceError.permanentError(message) {
        assertTrue(message.contains("PolicyMutator blocked"),
                   "\(context): \(status) should throw a PolicyMutator permanent error (got: \(message))")
        // The permanent error must expose the general type so Objective-C maps it to Fail.
        let type = (ApproovServiceError.permanentError(message: message) as NSError).userInfo["type"] as? String
        assertTrue(type == "general",
                   "\(context): blocked \(status) must be a general (Fail) error, got \(type ?? "nil")")
    } catch {
        fail("\(context): expected ApproovServiceError.permanentError for \(status), got \(error)")
    }
}

private func testCanonicalBitValuesMatchCrossPlatformContract() {
    // These MUST equal the Android PolicyMutator.BIT_* constants and the JS
    // ApproovService.ReturnDecision bits. Do not change.
    assertEqualInt(1 << 0, PolicyMutator.BIT_NO_APPROOV_SERVICE, "BIT_NO_APPROOV_SERVICE")
    assertEqualInt(1 << 1, PolicyMutator.BIT_BAD_URL, "BIT_BAD_URL")
    assertEqualInt(1 << 2, PolicyMutator.BIT_MITM_DETECTED, "BIT_MITM_DETECTED")
    assertEqualInt(1 << 3, PolicyMutator.BIT_NO_NETWORK, "BIT_NO_NETWORK")
    assertEqualInt(1 << 4, PolicyMutator.BIT_POOR_NETWORK, "BIT_POOR_NETWORK")
    assertEqualInt(1 << 5, PolicyMutator.BIT_REJECTED, "BIT_REJECTED")
    assertEqualInt(1 << 6, PolicyMutator.BIT_UNKNOWN_KEY, "BIT_UNKNOWN_KEY")
    assertEqualInt(1 << 7, PolicyMutator.BIT_INTERNAL_ERROR, "BIT_INTERNAL_ERROR")
    assertEqualInt(1 << 8, PolicyMutator.BIT_NO_NETWORK_PERMISSION, "BIT_NO_NETWORK_PERMISSION")
    assertEqualInt(1 << 9, PolicyMutator.BIT_MISSING_LIB_DEPENDENCY, "BIT_MISSING_LIB_DEPENDENCY")
    assertEqualInt(1 << 10, PolicyMutator.BIT_DISABLED, "BIT_DISABLED")
}

private func testBaselineIsNonMaskable() {
    // Even with an empty proceed mask, the baseline always applies.
    let mutator = PolicyMutator(proceedMask: 0)
    assertTrue(proceedDecision(mutator, .success, "baseline") == true,
               "SUCCESS must always PROCEED (return true)")
    assertTrue(proceedDecision(mutator, .unknownURL, "baseline") == false,
               "UNKNOWN_URL must FORWARD (return false)")
    assertTrue(proceedDecision(mutator, .unprotectedURL, "baseline") == false,
               "UNPROTECTED_URL must FORWARD (return false)")
}

private func testEmptyMaskBlocksEveryFailureStatus() {
    let mutator = PolicyMutator(proceedMask: 0)
    // With no bits set, every maskable failure status must BLOCK (throw).
    assertBlocks(mutator, .noApproovService, "empty mask")
    assertBlocks(mutator, .badURL, "empty mask")
    assertBlocks(mutator, .mitmDetected, "empty mask")
    assertBlocks(mutator, .poorNetwork, "empty mask")
    assertBlocks(mutator, .rejected, "empty mask")
    assertBlocks(mutator, .unknownKey, "empty mask")
    assertBlocks(mutator, .internalError, "empty mask")
    assertBlocks(mutator, .disabled, "empty mask")
    // Network statuses BLOCK too (hard fail) rather than following the default
    // signer's Retry path — this is the key Android-parity divergence.
    assertBlocks(mutator, .noNetwork, "empty mask")
}

private func queryParamSubstitutionDecision(_ mutator: PolicyMutator,
                                            _ status: ApproovTokenFetchStatus,
                                            _ context: String) -> Bool? {
    do {
        return try mutator.handleInterceptorQueryParamSubstitutionResult(result(status),
                                                                        queryKey: "api_key")
    } catch {
        fail("\(context): \(status) unexpectedly threw (\(error))")
        return nil
    }
}

private func testFullMaskNeverBlocksAnyStatus() {
    // A full mask (ALL_BITS, the JS ALWAYS_PROCEED preset) never aborts a request, also for
    // the iOS statuses that have no bit (notInitialized, badKey, badPayload).
    let mutator = PolicyMutator(proceedMask: PolicyMutator.ALL_BITS)
    for status in ApproovTokenFetchStatus.allCases {
        let forwarded = (status == .unknownURL) || (status == .unprotectedURL)
        assertTrue(proceedDecision(mutator, status, "full mask") == !forwarded,
                   "\(status) must \(forwarded ? "FORWARD" : "PROCEED") under ALL_BITS")
        assertTrue(headerSubstitutionDecision(mutator, status, "full mask header") == (status == .success),
                   "\(status) header substitution must only substitute on SUCCESS under ALL_BITS")
        assertTrue(queryParamSubstitutionDecision(mutator, status, "full mask query") == (status == .success),
                   "\(status) query substitution must only substitute on SUCCESS under ALL_BITS")
    }
}

private func testPartialMaskBlocksStatusesWithoutABit() {
    // Any mask short of ALL_BITS fails closed on the statuses that have no bit.
    let mutator = PolicyMutator(proceedMask: PolicyMutator.ALL_BITS & ~PolicyMutator.BIT_DISABLED)
    for status in [ApproovTokenFetchStatus.notInitialized, .badKey, .badPayload, .disabled] {
        assertBlocks(mutator, status, "partial mask")
    }
    assertTrue(proceedDecision(mutator, .mitmDetected, "partial mask") == true,
               "A failure status whose bit is set must PROCEED under a partial mask")
}

private func testStandardMutators() throws {
    ApproovServiceStubState.reset()
    ApproovServiceStubState.installSignatureBase64 = derSignatureBase64()

    // CLOSE_FAILURE and DEFAULT are the default mutator
    let closeFailure: ApproovServiceMutator = .CLOSE_FAILURE
    let defaultMutator: ApproovServiceMutator = .DEFAULT
    assertTrue(closeFailure is ApproovServiceMutatorDefault, ".CLOSE_FAILURE must be the default mutator")
    assertTrue(defaultMutator is ApproovServiceMutatorDefault, ".DEFAULT must be the default mutator")
    do {
        _ = try closeFailure.handleInterceptorFetchTokenResult(result(.rejected), url: "https://api.example.com/reply")
        fail(".CLOSE_FAILURE must abort a REJECTED token fetch")
    } catch {
    }
    do {
        _ = try closeFailure.handleInterceptorFetchTokenResult(result(.noNetwork), url: "https://api.example.com/reply")
        fail(".CLOSE_FAILURE must abort a NO_NETWORK token fetch as a network error")
    } catch ApproovServiceError.networkingError {
    } catch {
        fail(".CLOSE_FAILURE must abort NO_NETWORK with a networking error, got \(error)")
    }

    // ALWAYS_PROCEED makes the full mask decisions and does not sign
    let alwaysProceed: ApproovServiceMutator = .ALWAYS_PROCEED
    guard let policy = alwaysProceed as? PolicyMutator else {
        fail(".ALWAYS_PROCEED must be a PolicyMutator")
        return
    }
    assertEqualInt(PolicyMutator.ALL_BITS, policy.proceedMask, ".ALWAYS_PROCEED must use the full mask")
    assertFalse(policy.sign, ".ALWAYS_PROCEED must not sign")
    for status in ApproovTokenFetchStatus.allCases {
        _ = proceedDecision(policy, status, ".ALWAYS_PROCEED")
    }
    let request = signableRequestFixture()
    let forwarded = try alwaysProceed.handleInterceptorProcessedRequest(request, changes: defaultChanges())
    assertTrue(forwarded.value(forHTTPHeaderField: "Signature") == nil, ".ALWAYS_PROCEED must not add a Signature header")
    assertTrue(ApproovServiceStubState.lastInstallMessage == nil, ".ALWAYS_PROCEED must not invoke the message signer")

    // the bridge default stays the default mutator
    ApproovServiceMutatorBridge.shared.resetToDefault()
    assertTrue(ApproovServiceMutatorBridge.shared.isDefaultMutator, "The bridge default must stay the default mutator")
}

private func testInMaskFailureProceedsOthersBlock() {
    let mutator = PolicyMutator(proceedMask: PolicyMutator.BIT_MITM_DETECTED)
    assertTrue(proceedDecision(mutator, .mitmDetected, "single-bit mask") == true,
               "A failure status whose bit is set must PROCEED")
    // Any other failure status is not in the mask and must BLOCK.
    assertBlocks(mutator, .badURL, "single-bit mask")
    assertBlocks(mutator, .noApproovService, "single-bit mask")
    assertBlocks(mutator, .noNetwork, "single-bit mask")
    // Baseline still applies regardless of the mask.
    assertTrue(proceedDecision(mutator, .success, "single-bit mask") == true,
               "SUCCESS still PROCEEDs under a failure-only mask")
}

private func testMultipleMaskBitsProceedIndependently() {
    let mask = PolicyMutator.BIT_NO_APPROOV_SERVICE | PolicyMutator.BIT_BAD_URL
    let mutator = PolicyMutator(proceedMask: mask)
    assertTrue(proceedDecision(mutator, .noApproovService, "multi-bit mask") == true,
               "NO_APPROOV_SERVICE bit set must PROCEED")
    assertTrue(proceedDecision(mutator, .badURL, "multi-bit mask") == true,
               "BAD_URL bit set must PROCEED")
    assertBlocks(mutator, .mitmDetected, "multi-bit mask")
    assertBlocks(mutator, .rejected, "multi-bit mask")
}

// The standard mutators never abort a request because of a secure string: they substitute on SUCCESS
// only, under any mask, and the interceptor writes any other status in place of the placeholder.
private func testStandardSubstitutionNeverAborts() {
    let mutators: [(String, ApproovServiceMutator)] = [
        ("default", ApproovServiceMutatorDefault.shared),
        ("empty mask", PolicyMutator(proceedMask: 0)),
        ("single bit", PolicyMutator(proceedMask: PolicyMutator.BIT_NO_APPROOV_SERVICE)),
        ("full mask", PolicyMutator(proceedMask: PolicyMutator.ALL_BITS)),
    ]
    for (name, mutator) in mutators {
        for status in ApproovTokenFetchStatus.allCases {
            do {
                let header = try mutator.handleInterceptorHeaderSubstitutionResult(result(status), header: "Api-Key")
                assertTrue(header == (status == .success),
                           "\(name): \(status) header substitution must only substitute on SUCCESS")
                let query = try mutator.handleInterceptorQueryParamSubstitutionResult(result(status),
                                                                                     queryKey: "api_key")
                assertTrue(query == (status == .success),
                           "\(name): \(status) query substitution must only substitute on SUCCESS")
            } catch {
                fail("\(name): \(status) secure string decision must never abort, got \(error)")
            }
        }
    }
}

private func testSignFalseForwardsRequestUnchanged() throws {
    ApproovServiceStubState.reset()
    ApproovServiceStubState.installSignatureBase64 = derSignatureBase64()

    let mutator = PolicyMutator(proceedMask: PolicyMutator.BIT_MITM_DETECTED, sign: false)
    let request = signableRequestFixture()
    let forwarded = try mutator.handleInterceptorProcessedRequest(request, changes: defaultChanges())

    // Unsigned: no signing headers must be added, and the request is unchanged.
    assertTrue(forwarded.value(forHTTPHeaderField: "Signature") == nil,
               "sign:false must not add a Signature header")
    assertTrue(forwarded.value(forHTTPHeaderField: "Signature-Input") == nil,
               "sign:false must not add a Signature-Input header")
    assertTrue(forwarded.value(forHTTPHeaderField: "Content-Digest") == nil,
               "sign:false must not add a Content-Digest header")
    assertTrue(forwarded.value(forHTTPHeaderField: "Approov-Token") == "Bearer jwt-token",
               "sign:false must preserve the Approov token header")
    assertTrue(forwarded.url == request.url,
               "sign:false must forward the original request URL unchanged")
    // The signer must not have been invoked at all when signing is disabled.
    assertTrue(ApproovServiceStubState.lastInstallMessage == nil,
               "sign:false must not invoke the message signer")
}

private func testSignTrueDelegatesToTheSigner() throws {
    ApproovServiceStubState.reset()
    ApproovServiceStubState.installSignatureBase64 = derSignatureBase64()

    // Default init: sign defaults to true.
    let mutator = PolicyMutator(proceedMask: PolicyMutator.BIT_MITM_DETECTED)
    let request = signableRequestFixture()
    let signed = try mutator.handleInterceptorProcessedRequest(request, changes: defaultChanges())

    assertTrue(signed.value(forHTTPHeaderField: "Signature")?.contains("install=:") == true,
               "sign:true must delegate to the signer and add a Signature header")
    assertTrue(signed.value(forHTTPHeaderField: "Signature-Input")?.contains("install=(") == true,
               "sign:true must delegate to the signer and add a Signature-Input header")
    assertTrue(signed.value(forHTTPHeaderField: "Approov-Token") == "Bearer jwt-token",
               "sign:true must preserve the Approov token header")
    assertTrue(ApproovServiceStubState.lastInstallMessage?.isEmpty == false,
               "sign:true must invoke the message signer (build a signature base)")
}

private func signatureMembers(_ request: URLRequest) -> Set<String> {
    let header = request.value(forHTTPHeaderField: "Signature") ?? ""
    var names = Set<String>()
    for name in ["install", "account"] where header.contains("\(name)=:") {
        names.insert(name)
    }
    return names
}

private func testSignatureModesSelectTheSignatures() throws {
    ApproovServiceStubState.reset()
    ApproovServiceStubState.installSignatureBase64 = derSignatureBase64()
    ApproovServiceStubState.accountSignatureBase64 = Data("account-signature".utf8).base64EncodedString()

    let expected: [(String, Set<String>)] = [("install", ["install"]), ("account", ["account"]),
                                             ("both", ["install", "account"]), ("unknown", ["install"])]
    for (mode, names) in expected {
        let mutator = PolicyMutator(proceedMask: PolicyMutator.BIT_MITM_DETECTED, sign: true, signatureMode: mode)
        let signed = try mutator.handleInterceptorProcessedRequest(signableRequestFixture(), changes: defaultChanges())
        assertTrue(signatureMembers(signed) == names, "signature mode \(mode) should add \(names), got \(signatureMembers(signed))")
    }

    // the bridge accepts the mode, and the older entry point keeps working
    let bridge = ApproovServiceMutatorBridge.shared
    let request = signableRequestFixture()
    bridge.setPolicyMutator(PolicyMutator.BIT_MITM_DETECTED, sign: true, signatureMode: "both")
    let bothSigned = try bridge.serviceMutator.handleInterceptorProcessedRequest(request, changes: defaultChanges())
    assertTrue(signatureMembers(bothSigned) == ["install", "account"], "The bridge should install a mutator that signs both")
    bridge.setPolicyMutator(PolicyMutator.BIT_MITM_DETECTED, sign: true, useAccountSigning: true)
    let accountSigned = try bridge.serviceMutator.handleInterceptorProcessedRequest(request, changes: defaultChanges())
    assertTrue(signatureMembers(accountSigned) == ["account"], "The older bridge entry point should still select account")
    bridge.setPolicyMutator(PolicyMutator.BIT_MITM_DETECTED, sign: false, signatureMode: "both")
    let unsigned = try bridge.serviceMutator.handleInterceptorProcessedRequest(request, changes: defaultChanges())
    assertTrue(signatureMembers(unsigned).isEmpty, "sign:false should not sign in any mode")
    bridge.resetToDefault()
}

private func testBridgeInstallsPolicyMutatorAndSurfacesBlockAsFail() {
    let bridge = ApproovServiceMutatorBridge.shared

    bridge.setPolicyMutator(PolicyMutator.BIT_MITM_DETECTED, sign: true, useAccountSigning: false)
    assertTrue(bridge.serviceMutator is PolicyMutator,
               "setPolicyMutator should install a PolicyMutator as the active mutator")

    // In-mask failure PROCEEDs via the Objective-C bridge with no error.
    var proceedError: NSError?
    let proceeds = bridge.handleInterceptorFetchTokenResult(result(.mitmDetected),
                                                            url: "https://api.example.com/reply",
                                                            errorPointer: &proceedError)
    assertTrue(proceeds, "MITM_DETECTED in the mask should PROCEED through the bridge")
    assertTrue(proceedError == nil, "A proceeding status should not surface an error")

    // Not-in-mask failure must surface a general (Fail) error, not just false.
    var blockError: NSError?
    let blockedProceeds = bridge.handleInterceptorFetchTokenResult(result(.badURL),
                                                                   url: "https://api.example.com/reply",
                                                                   errorPointer: &blockError)
    assertFalse(blockedProceeds, "BAD_URL not in the mask must not PROCEED through the bridge")
    assertTrue(blockError != nil, "A blocked status must surface an explicit error to Objective-C")
    assertTrue(blockError?.userInfo["type"] as? String == "general",
               "A blocked status must be a general error so Objective-C maps it to Fail")

    // A substitution status never aborts through the bridge: it substitutes on SUCCESS only.
    bridge.setPolicyMutator(PolicyMutator.BIT_NO_APPROOV_SERVICE, sign: true, useAccountSigning: false)
    var substitutionSkipError: NSError?
    let shouldSubstitute = bridge.handleInterceptorHeaderSubstitutionResult(
        result(.noApproovService),
        header: "Api-Key",
        errorPointer: &substitutionSkipError)
    assertFalse(shouldSubstitute,
                "NO_APPROOV_SERVICE should skip header substitution through the bridge")
    assertTrue(substitutionSkipError == nil,
               "A substitution skip should not surface an error")

    var substitutionNotInMaskError: NSError?
    let notInMaskSubstitution = bridge.handleInterceptorQueryParamSubstitutionResult(
        result(.badURL),
        queryKey: "api_key",
        errorPointer: &substitutionNotInMaskError)
    assertFalse(notInMaskSubstitution,
                "BAD_URL must not substitute through the bridge")
    assertTrue(substitutionNotInMaskError == nil,
               "A substitution status outside the mask must not abort the request")

    // resetToDefault restores the built-in default mutator (unsigned).
    bridge.resetToDefault()
    assertTrue(bridge.serviceMutator is ApproovServiceMutatorDefault,
               "resetToDefault should restore the ApproovServiceMutatorDefault mutator")
    assertFalse(bridge.serviceMutator is PolicyMutator,
                "resetToDefault should remove the installed PolicyMutator")
}

// A customer mutator that skips Approov pinning for one host.
private struct SkipPinningMutator: ApproovServiceMutator {
    func handlePinningShouldProcessRequest(_ request: URLRequest) -> Bool {
        return request.url?.host != "metrics.example.com"
    }
}

private func testBridgeRoutesPinningHookToActiveMutator() {
    let bridge = ApproovServiceMutatorBridge.shared
    let skipped = URLRequest(url: URL(string: "https://metrics.example.com/")!)
    let pinned = URLRequest(url: URL(string: "https://api.example.com/")!)

    bridge.serviceMutator = SkipPinningMutator()
    assertFalse(bridge.handlePinningShouldProcessRequest(skipped),
                "The bridge must return the active mutator's decision to skip pinning")
    assertTrue(bridge.handlePinningShouldProcessRequest(pinned),
               "The bridge must keep pinning for hosts the mutator does not skip")

    bridge.setPolicyMutator(PolicyMutator.BIT_MITM_DETECTED, sign: false, useAccountSigning: false)
    assertTrue(bridge.handlePinningShouldProcessRequest(skipped),
               "PolicyMutator must keep pinning for every request")

    bridge.resetToDefault()
    assertTrue(bridge.handlePinningShouldProcessRequest(skipped),
               "The default mutator must keep pinning for every request")
}

// A custom mutator that aborts every token fetch failure with its own error.
private struct AbortingMutator: ApproovServiceMutator {
    func handleInterceptorFetchTokenResult(_ approovResults: ApproovTokenFetchResult,
                                           url: String) throws -> Bool {
        if approovResults.status == .success {
            return true
        }
        throw ApproovServiceError.permanentError(message: "app abort")
    }
}

// A custom mutator that keeps the standard token decisions, inherited from the protocol.
private struct InheritingMutator: ApproovServiceMutator {
}

// A token fetch failure for a host that is not an Approov API domain sends the request untouched. The hook
// is still consulted, so an app's own mutator may abort, but a standard decision never aborts there.
private func testBridgeIgnoresStandardDecisionsForHostsNotAdded() {
    let bridge = ApproovServiceMutatorBridge.shared
    let url = "https://other.example.com/reply"
    let failures: [ApproovTokenFetchStatus] = [.noNetwork, .poorNetwork, .mitmDetected, .noApproovService,
                                               .badURL, .rejected, .internalError, .notInitialized]
    let standard: [(String, ApproovServiceMutator)] = [
        ("default", ApproovServiceMutatorDefault.shared),
        ("empty mask", PolicyMutator(proceedMask: 0)),
        ("full mask", PolicyMutator(proceedMask: PolicyMutator.ALL_BITS)),
        ("inherited", InheritingMutator()),
    ]
    for (name, mutator) in standard {
        bridge.serviceMutator = mutator
        for status in failures {
            var error: NSError?
            let proceeds = bridge.handleInterceptorFetchTokenResultIgnoringStandardDecisions(result(status),
                                                                                             url: url,
                                                                                             mutator: nil,
                                                                                             errorPointer: &error)
            assertTrue(proceeds, "\(name): \(status) on a host not added must not abort")
            assertTrue(error == nil, "\(name): \(status) on a host not added must not surface an error")
        }
    }

    bridge.serviceMutator = AbortingMutator()
    var abortError: NSError?
    let proceeds = bridge.handleInterceptorFetchTokenResultIgnoringStandardDecisions(result(.noNetwork),
                                                                                     url: url,
                                                                                     mutator: nil,
                                                                                     errorPointer: &abortError)
    assertFalse(proceeds, "An app's own mutator must be able to abort a request to a host not added")
    assertTrue(abortError?.localizedDescription.contains("app abort") == true,
               "The abort must surface the app's own error")

    // the standard decisions still abort on an Approov API domain
    bridge.resetToDefault()
    var apiError: NSError?
    let apiProceeds = bridge.handleInterceptorFetchTokenResult(result(.rejected),
                                                               url: "https://api.example.com/reply",
                                                               errorPointer: &apiError)
    assertFalse(apiProceeds, "The default mutator must still abort REJECTED on an Approov API domain")
    assertTrue(apiError != nil, "The abort on an Approov API domain must surface an error")
}

// The default token decisions, with the status-if-no-token option off and on: SUCCESS and
// NO_APPROOV_SERVICE proceed, UNKNOWN_URL and UNPROTECTED_URL get no Approov headers, a network status
// aborts as a network error unless the option is on, and every other status aborts as a permanent error.
private func testDefaultTokenDecisions() {
    let mutator = ApproovServiceMutatorDefault.shared
    let url = "https://api.example.com/reply"
    for useStatus in [false, true] {
        ApproovServiceStubState.reset()
        ApproovServiceStubState.useApproovStatusIfNoToken = useStatus
        for status in ApproovTokenFetchStatus.allCases {
            let context = "option \(useStatus ? "on" : "off"), \(status)"
            let network = [ApproovTokenFetchStatus.noNetwork, .poorNetwork, .mitmDetected].contains(status)
            do {
                let proceeds = try mutator.handleInterceptorFetchTokenResult(result(status), url: url)
                switch status {
                case .success, .noApproovService:
                    assertTrue(proceeds, "\(context): must proceed with the Approov headers")
                case .unknownURL, .unprotectedURL:
                    assertFalse(proceeds, "\(context): must proceed with no Approov headers")
                default:
                    assertTrue(network && useStatus && proceeds, "\(context): must abort, returned \(proceeds)")
                }
            } catch ApproovServiceError.networkingError {
                assertTrue(network && !useStatus, "\(context): must not abort as a network error")
            } catch ApproovServiceError.permanentError {
                assertTrue(!network && ![.success, .noApproovService, .unknownURL, .unprotectedURL].contains(status),
                           "\(context): must not abort as a permanent error")
            } catch {
                fail("\(context): unexpected error \(error)")
            }
        }
    }
    ApproovServiceStubState.reset()

    // the bridge gives a network abort the network type, which the interceptor maps to a retry
    let bridge = ApproovServiceMutatorBridge.shared
    bridge.resetToDefault()
    var networkError: NSError?
    let proceeds = bridge.handleInterceptorFetchTokenResult(result(.mitmDetected), url: url, errorPointer: &networkError)
    assertFalse(proceeds, "MITM_DETECTED must not proceed through the bridge with the option off")
    assertTrue(networkError?.userInfo["type"] as? String == "network",
               "MITM_DETECTED must abort with a network error through the bridge")
}

// A custom mutator that marks the processed request and aborts every secure string substitution.
private struct MarkingMutator: ApproovServiceMutator {
    func handleInterceptorHeaderSubstitutionResult(_ approovResults: ApproovTokenFetchResult,
                                                   header: String) throws -> Bool {
        throw ApproovServiceError.permanentError(message: "marking header abort")
    }

    func handleInterceptorQueryParamSubstitutionResult(_ approovResults: ApproovTokenFetchResult,
                                                       queryKey: String) throws -> Bool {
        throw ApproovServiceError.permanentError(message: "marking query abort")
    }

    func handleInterceptorProcessedRequest(_ request: URLRequest,
                                           changes: ApproovRequestMutations) throws -> URLRequest {
        var marked = request
        marked.setValue("marked", forHTTPHeaderField: "X-Mutator")
        return marked
    }
}

// The mutator taken when a request's processing starts makes every decision for that request, even if
// another mutator is installed meanwhile; without one the bridge uses the active mutator.
private func testBridgeUsesTheRequestMutatorForEveryDecision() {
    let bridge = ApproovServiceMutatorBridge.shared
    let url = "https://api.example.com/reply"
    bridge.serviceMutator = MarkingMutator()
    let snapshot = bridge.mutatorSnapshot()
    bridge.resetToDefault()

    var tokenError: NSError?
    assertTrue(bridge.handleInterceptorFetchTokenResult(result(.success), url: url, mutator: snapshot,
                                                        errorPointer: &tokenError),
               "The request mutator should proceed on SUCCESS")
    var headerError: NSError?
    _ = bridge.handleInterceptorHeaderSubstitutionResult(result(.success), header: "Api-Key", mutator: snapshot,
                                                         errorPointer: &headerError)
    assertTrue(headerError?.localizedDescription.contains("marking header abort") == true,
               "The header decision must be made by the request mutator, not the one installed later")
    var queryError: NSError?
    _ = bridge.handleInterceptorQueryParamSubstitutionResult(result(.success), queryKey: "api_key", mutator: snapshot,
                                                             errorPointer: &queryError)
    assertTrue(queryError?.localizedDescription.contains("marking query abort") == true,
               "The query parameter decision must be made by the request mutator, not the one installed later")
    var hostError: NSError?
    assertTrue(bridge.handleInterceptorFetchTokenResultIgnoringStandardDecisions(result(.noNetwork), url: url,
                                                                                 mutator: snapshot,
                                                                                 errorPointer: &hostError),
               "The request mutator inherits the standard decision for a host not added")
    let request = NSMutableURLRequest(url: URL(string: url)!)
    var processError: NSError?
    assertTrue(bridge.processRequest(request, tokenHeader: "Approov-Token", traceIDHeader: "Approov-TraceID",
                                     mutator: snapshot, errorPointer: &processError),
               "The request mutator should process the request")
    assertTrue(request.value(forHTTPHeaderField: "X-Mutator") == "marked",
               "The processed request must come from the request mutator, not the one installed later")

    // without a request mutator, the active one decides
    var activeError: NSError?
    assertTrue(bridge.handleInterceptorHeaderSubstitutionResult(result(.success), header: "Api-Key", mutator: nil,
                                                                errorPointer: &activeError),
               "Without a request mutator the active default mutator should substitute on SUCCESS")
    assertTrue(activeError == nil, "The active default mutator must not abort a substitution")
}

private func testBridgeFindsTheRequestMutatorByIdentifier() {
    let bridge = ApproovServiceMutatorBridge.shared
    bridge.serviceMutator = MarkingMutator()
    let snapshot = bridge.mutatorSnapshot()
    assertTrue(bridge.mutatorSnapshot() === snapshot, "One installed mutator should have one snapshot")
    bridge.resetToDefault()
    assertTrue(bridge.mutatorSnapshot() !== snapshot, "A newly installed mutator should have its own snapshot")

    // a redirect finds the snapshot of its request by the identifier its record holds
    let found = bridge.mutatorSnapshot(withIdentifier: snapshot.identifier)
    assertTrue(found === snapshot, "The request's snapshot should be found by its identifier")
    assertTrue(found?.mutator is MarkingMutator, "The snapshot should hold the request's mutator")

    // only the most recent installations are kept
    for _ in 0..<16 {
        bridge.resetToDefault()
    }
    assertTrue(bridge.mutatorSnapshot(withIdentifier: snapshot.identifier) == nil,
               "A snapshot replaced long ago should no longer be kept")
    assertTrue(bridge.mutatorSnapshot(withIdentifier: bridge.mutatorSnapshot().identifier) === bridge.mutatorSnapshot(),
               "The installed mutator's snapshot should be found by its identifier")
}

// an app's own abort, whose description must never be logged
private struct AppAbort: Error, CustomStringConvertible {
    var description: String { return "secret-value" }
}

// a mutator that aborts every request in each hook it is asked about
private struct AbortingEveryHookMutator: ApproovServiceMutator {
    func handleInterceptorFetchTokenResult(_ approovResults: ApproovTokenFetchResult, url: String) throws -> Bool {
        throw AppAbort()
    }

    func handleInterceptorHeaderSubstitutionResult(_ approovResults: ApproovTokenFetchResult,
                                                   header: String) throws -> Bool {
        throw AppAbort()
    }

    func handleInterceptorQueryParamSubstitutionResult(_ approovResults: ApproovTokenFetchResult,
                                                       queryKey: String) throws -> Bool {
        throw AppAbort()
    }

    func handleInterceptorProcessedRequest(_ request: URLRequest,
                                           changes: ApproovRequestMutations) throws -> URLRequest {
        throw AppAbort()
    }
}

// runs a block with the bridge log captured at every level
private func capturingBridgeLog(_ block: () -> Void) -> [(Int, String)] {
    var lines: [(Int, String)] = []
    let previousLevel = ApproovServiceMutatorBridge.logLevel
    ApproovServiceMutatorBridge.logLevel = 0
    ApproovServiceMutatorBridge.logSinkForTesting = { level, message in lines.append((level, message)) }
    defer {
        ApproovServiceMutatorBridge.logSinkForTesting = nil
        ApproovServiceMutatorBridge.logLevel = previousLevel
    }
    block()
    return lines
}

// An abort by an app's own mutator is logged at error level naming the hook and the error type, never its
// description. An abort by a standard decision is not logged as a mutator abort.
private func testAnAppMutatorAbortIsLoggedWithTheHookName() {
    let bridge = ApproovServiceMutatorBridge.shared
    bridge.serviceMutator = AbortingEveryHookMutator()
    defer { bridge.resetToDefault() }
    let hooks: [(String, () -> Void)] = [
        ("handleInterceptorFetchTokenResult", {
            var error: NSError?
            _ = bridge.handleInterceptorFetchTokenResult(result(.rejected), url: "https://api.example.com",
                                                         mutator: nil, errorPointer: &error)
        }),
        ("handleInterceptorFetchTokenResult", {
            var error: NSError?
            _ = bridge.handleInterceptorFetchTokenResultIgnoringStandardDecisions(
                result(.rejected), url: "https://other.example.com", mutator: nil, errorPointer: &error)
        }),
        ("handleInterceptorHeaderSubstitutionResult", {
            var error: NSError?
            _ = bridge.handleInterceptorHeaderSubstitutionResult(result(.success), header: "Api-Key", mutator: nil,
                                                                 errorPointer: &error)
        }),
        ("handleInterceptorQueryParamSubstitutionResult", {
            var error: NSError?
            _ = bridge.handleInterceptorQueryParamSubstitutionResult(result(.success), queryKey: "key", mutator: nil,
                                                                     errorPointer: &error)
        }),
        ("handleInterceptorProcessedRequest", {
            var error: NSError?
            let request = NSMutableURLRequest(url: URL(string: "https://api.example.com/reply")!)
            _ = bridge.processRequest(request, tokenHeader: "Approov-Token", traceIDHeader: "Approov-TraceID",
                                      mutator: nil, errorPointer: &error)
        }),
    ]
    for (hook, call) in hooks {
        let lines = capturingBridgeLog(call)
        let aborts = lines.filter { $0.1.contains("ApproovServiceMutator.\(hook) aborted the request") }
        assertTrue(aborts.count == 1, "An app's own abort of \(hook) should be logged once naming the hook")
        assertTrue(aborts.allSatisfy { $0.0 == 4 }, "An app's own abort of \(hook) should be logged at error level")
        assertTrue(aborts.allSatisfy { $0.1.contains("AppAbort") }, "The abort log of \(hook) should name the error type")
        assertFalse(lines.contains { $0.1.contains("secret-value") }, "The abort log of \(hook) must not quote the error")
    }

    bridge.resetToDefault()
    let standard = capturingBridgeLog {
        var error: NSError?
        _ = bridge.handleInterceptorFetchTokenResult(result(.rejected), url: "https://api.example.com",
                                                     mutator: nil, errorPointer: &error)
    }
    assertFalse(standard.contains { $0.1.contains("aborted the request") },
                "A standard decision abort must not be logged as a mutator abort")
}

@main
struct PolicyMutatorTestsRunner {
    static func main() {
        testCanonicalBitValuesMatchCrossPlatformContract()
        testBaselineIsNonMaskable()
        testEmptyMaskBlocksEveryFailureStatus()
        testFullMaskNeverBlocksAnyStatus()
        testPartialMaskBlocksStatusesWithoutABit()
        testInMaskFailureProceedsOthersBlock()
        testMultipleMaskBitsProceedIndependently()
        testStandardSubstitutionNeverAborts()
        testBridgeInstallsPolicyMutatorAndSurfacesBlockAsFail()
        testBridgeRoutesPinningHookToActiveMutator()
        testBridgeIgnoresStandardDecisionsForHostsNotAdded()
        testDefaultTokenDecisions()
        testBridgeUsesTheRequestMutatorForEveryDecision()
        testBridgeFindsTheRequestMutatorByIdentifier()
        testAnAppMutatorAbortIsLoggedWithTheHookName()

        do {
            try testSignFalseForwardsRequestUnchanged()
            try testSignTrueDelegatesToTheSigner()
            try testStandardMutators()
            try testSignatureModesSelectTheSignatures()
        } catch {
            fail("Unexpected Swift PolicyMutator test error: \(error)")
        }

        if failureCount > 0 {
            fputs("\(failureCount) Swift PolicyMutator test(s) failed\n", stderr)
        } else {
            print("All iOS Swift PolicyMutator tests passed")
        }
        exit(Int32(failureCount))
    }
}
