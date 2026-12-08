package io.approov.reactnative;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertFalse;
import static org.junit.Assert.assertNotNull;
import static org.junit.Assert.assertNotSame;
import static org.junit.Assert.assertNull;
import static org.junit.Assert.assertSame;
import static org.junit.Assert.assertThrows;
import static org.junit.Assert.assertTrue;
import static org.junit.Assert.fail;
import static org.mockito.Mockito.CALLS_REAL_METHODS;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.verify;
import static org.mockito.Mockito.when;

import com.criticalblue.approovsdk.Approov;
import com.facebook.react.bridge.Promise;

import io.approov.internal.reactnative.util.sig.ComponentProvider;
import io.approov.internal.reactnative.util.sig.SignatureParameters;

import java.lang.reflect.InvocationTargetException;
import java.lang.reflect.Method;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Base64;
import java.util.Collections;
import java.util.List;
import java.util.Set;
import java.util.TreeSet;

import okhttp3.Request;

import org.junit.After;
import org.junit.Before;
import org.junit.Test;

/**
 * The signer makes the decisions of another mutator, and the combined signer adds the install and the account
 * signature as two members of the same Signature and Signature-Input headers. Runs without the mini-SDK.
 */
public class CombinedSigningTest {
    private static final String TOKEN_HEADER = "Approov-Token";

    @Before
    public void setUp() {
        ApproovDefaultMessageSigning.resetMissingSignatureLogsForTesting();
    }

    @After
    public void tearDown() {
        ApproovService.setServiceMutator(ApproovServiceMutator.DEFAULT);
        ApproovDefaultMessageSigning.resetMissingSignatureLogsForTesting();
    }

    private static Approov.TokenFetchResult result(Approov.TokenFetchStatus status) {
        Approov.TokenFetchResult result = mock(Approov.TokenFetchResult.class);
        when(result.getStatus()).thenReturn(status);
        return result;
    }

    // an app mutator that records every hook call with its arguments and decides the opposite of the interface
    // default for a SUCCESS result, so that a decision the signer made itself is told apart from its own
    static final class RecordingDecisions implements ApproovServiceMutator {
        final List<String> hooks = new ArrayList<>();
        final List<Object[]> arguments = new ArrayList<>();
        final Request processed = new Request.Builder().url("https://api.example.com/processed").build();
        Request processedResult = processed;

        private void record(String hook, Object... args) {
            hooks.add(hook);
            arguments.add(args);
        }

        @Override
        public void handlePrecheckResult(Approov.TokenFetchResult approovResults) throws ApproovException {
            record("handlePrecheckResult", approovResults);
            throw new ApproovException("decided by handlePrecheckResult");
        }

        @Override
        public void handleFetchTokenResult(Approov.TokenFetchResult approovResults) throws ApproovException {
            record("handleFetchTokenResult", approovResults);
            throw new ApproovException("decided by handleFetchTokenResult");
        }

        @Override
        public void handleFetchSecureStringResult(Approov.TokenFetchResult approovResults, String operation,
                String key) throws ApproovException {
            record("handleFetchSecureStringResult", approovResults, operation, key);
            throw new ApproovException("decided by handleFetchSecureStringResult");
        }

        @Override
        public void handleFetchCustomJWTResult(Approov.TokenFetchResult approovResults) throws ApproovException {
            record("handleFetchCustomJWTResult", approovResults);
            throw new ApproovException("decided by handleFetchCustomJWTResult");
        }

        @Override
        public boolean handleInterceptorShouldProcessRequest(ApproovService service, Request request) {
            record("handleInterceptorShouldProcessRequest", service, request);
            return false;
        }

        @Override
        public boolean handleInterceptorFetchTokenResult(ApproovService service,
                Approov.TokenFetchResult approovResults, String url) {
            record("handleInterceptorFetchTokenResult", service, approovResults, url);
            return false;
        }

        @Override
        public boolean handleInterceptorHeaderSubstitutionResult(ApproovService service,
                Approov.TokenFetchResult approovResults, String header) {
            record("handleInterceptorHeaderSubstitutionResult", service, approovResults, header);
            return false;
        }

        @Override
        public boolean handleInterceptorQueryParamSubstitutionResult(ApproovService service,
                Approov.TokenFetchResult approovResults, String queryKey) {
            record("handleInterceptorQueryParamSubstitutionResult", service, approovResults, queryKey);
            return false;
        }

        @Override
        public Request handleInterceptorProcessedRequest(ApproovService service, Request request,
                ApproovRequestMutations changes) {
            record("handleInterceptorProcessedRequest", service, request, changes);
            return processedResult;
        }

        @Override
        public boolean handlePinningShouldProcessRequest(Request request) {
            record("handlePinningShouldProcessRequest", request);
            return false;
        }
    }

    interface ThrowingCall {
        void run() throws ApproovException;
    }

    private static void assertDecidedBy(String hook, ThrowingCall call) {
        try {
            call.run();
            fail(hook + ": the signer decided itself");
        } catch (ApproovException e) {
            assertEquals(hook, "decided by " + hook, e.getMessage());
        }
    }

    @Test
    public void everyHookOfTheMutatorInterfaceIsForwarded() throws Exception {
        Approov.TokenFetchResult success = result(Approov.TokenFetchStatus.SUCCESS);
        Request request = new Request.Builder().url("https://api.example.com/data").build();
        ApproovService service = mock(ApproovService.class);
        RecordingDecisions decisions = new RecordingDecisions();
        ApproovDefaultMessageSigning signer = new ApproovDefaultMessageSigning(decisions);
        Set<String> hooks = new TreeSet<>();
        for (Method hook : ApproovServiceMutator.class.getDeclaredMethods()) {
            if (!hook.isDefault())
                continue;
            hooks.add(hook.getName());
            Class<?>[] types = hook.getParameterTypes();
            Object[] args = new Object[types.length];
            for (int i = 0; i < types.length; i++) {
                if (types[i] == Request.class)
                    args[i] = request;
                else if (types[i] == Approov.TokenFetchResult.class)
                    args[i] = success;
                else if (types[i] == String.class)
                    args[i] = "argument-" + i;
                else if (types[i] == ApproovRequestMutations.class)
                    args[i] = new ApproovRequestMutations();
                else if (types[i] == ApproovService.class)
                    args[i] = service;
                else
                    fail(hook.getName() + ": a parameter type the test does not know: " + types[i]);
            }
            decisions.hooks.clear();
            decisions.arguments.clear();
            try {
                signer.getClass().getMethod(hook.getName(), types).invoke(signer, args);
            } catch (InvocationTargetException e) {
                assertTrue(hook.getName() + ": " + e.getCause(), e.getCause() instanceof ApproovException);
            }
            assertEquals(hook.getName() + " is forwarded", Collections.singletonList(hook.getName()),
                    decisions.hooks);
            assertTrue(hook.getName() + " passes its arguments", Arrays.equals(args, decisions.arguments.get(0)));
        }
        assertTrue("the hooks found: " + hooks, hooks.size() >= 10);
    }

    @Test
    public void eachDecisionHookIsTheDecisionsOwn() throws Exception {
        Approov.TokenFetchResult success = result(Approov.TokenFetchStatus.SUCCESS);
        Request request = new Request.Builder().url("https://api.example.com/data").build();
        ApproovService service = mock(ApproovService.class);
        ApproovDefaultMessageSigning signer = new ApproovDefaultMessageSigning(new RecordingDecisions());

        // the interface default on SUCCESS is true for each of these, or no exception
        assertFalse(signer.handleInterceptorShouldProcessRequest(service, request));
        assertFalse(signer.handleInterceptorFetchTokenResult(service, success, "https://api.example.com/data"));
        assertFalse(signer.handleInterceptorHeaderSubstitutionResult(service, success, "X-Api-Key"));
        assertFalse(signer.handleInterceptorQueryParamSubstitutionResult(service, success, "key"));
        assertFalse(signer.handlePinningShouldProcessRequest(request));
        assertDecidedBy("handlePrecheckResult", () -> signer.handlePrecheckResult(success));
        assertDecidedBy("handleFetchTokenResult", () -> signer.handleFetchTokenResult(success));
        assertDecidedBy("handleFetchSecureStringResult",
                () -> signer.handleFetchSecureStringResult(success, "lookup", "the-key"));
        assertDecidedBy("handleFetchCustomJWTResult", () -> signer.handleFetchCustomJWTResult(success));
    }

    @Test
    public void theProcessedRequestHookOfTheDecisionsRunsFirstAndItsNullResultPropagates() throws Exception {
        Request request = new Request.Builder().url("https://api.example.com/data").build();
        ApproovRequestMutations changes = new ApproovRequestMutations();
        RecordingDecisions decisions = new RecordingDecisions();
        ApproovDefaultMessageSigning signer = new ApproovDefaultMessageSigning(decisions);
        ApproovService service = mock(ApproovService.class);

        // a request without a token header is not signed, so the processed request is the decisions' own
        assertSame(decisions.processed, signer.handleInterceptorProcessedRequest(service, request, changes));
        assertSame(request, decisions.arguments.get(0)[1]);
        decisions.processedResult = null;
        assertNull(signer.handleInterceptorProcessedRequest(service, request, changes));
        assertEquals(Arrays.asList("handleInterceptorProcessedRequest", "handleInterceptorProcessedRequest"),
                decisions.hooks);
    }

    @Test
    public void theNoArgumentSignerStillMakesTheDefaultDecisions() throws Exception {
        ApproovDefaultMessageSigning plain = new ApproovDefaultMessageSigning();
        ApproovService service = mock(ApproovService.class);
        Request request = new Request.Builder().url("https://api.example.com/data").build();

        assertTrue(plain.handleInterceptorShouldProcessRequest(service, request));
        assertTrue(plain.handlePinningShouldProcessRequest(request));
        assertTrue(plain.handleInterceptorFetchTokenResult(service, result(Approov.TokenFetchStatus.SUCCESS),
                "https://api.example.com/data"));
        assertThrows(ApproovNetworkException.class, () -> plain.handleInterceptorFetchTokenResult(service,
                result(Approov.TokenFetchStatus.NO_NETWORK), "https://api.example.com/data"));
        assertEquals("ApproovDefaultMessageSigning", plain.toString());
    }

    // the token decision of the signer for a failed fetch, true if the request proceeds
    private static boolean proceedsOnNoNetwork(ApproovDefaultMessageSigning signer) {
        try {
            return signer.handleInterceptorFetchTokenResult(mock(ApproovService.class),
                    result(Approov.TokenFetchStatus.NO_NETWORK), "https://api.example.com/data");
        } catch (ApproovException e) {
            return false;
        }
    }

    @Test
    public void combinedMakesTheDecisionsGiven() {
        assertTrue(proceedsOnNoNetwork(ApproovDefaultMessageSigning.combined(ApproovServiceMutator.ALWAYS_PROCEED)));
        assertFalse(proceedsOnNoNetwork(ApproovDefaultMessageSigning.combined(ApproovServiceMutator.CLOSE_FAILURE)));
        assertFalse("the DEFAULT decisions", proceedsOnNoNetwork(ApproovDefaultMessageSigning.combined()));
    }

    @Test
    public void combinedRejectsNullDecisions() {
        IllegalArgumentException e = assertThrows(IllegalArgumentException.class,
                () -> ApproovDefaultMessageSigning.combined(null));
        assertTrue(e.getMessage(), e.getMessage().contains("decisions"));
    }

    @Test
    public void combinedReturnsANewSignerEachTime() {
        assertNotSame(ApproovDefaultMessageSigning.combined(), ApproovDefaultMessageSigning.combined());
    }

    @Test
    public void combinedSelectsBothAlgorithms() {
        assertEquals(Arrays.asList(ApproovDefaultMessageSigning.ALG_ES256, ApproovDefaultMessageSigning.ALG_HS256),
                ApproovDefaultMessageSigning.combined().defaultFactory.getAlgs());
        assertEquals(Collections.singletonList(ApproovDefaultMessageSigning.ALG_ES256),
                ApproovDefaultMessageSigning.generateDefaultSignatureParametersFactory().getAlgs());
    }

    // a signer with test signatures, which records the signature base given for each signature
    static class TestSigner extends ApproovDefaultMessageSigning {
        final List<String> installMessages = new ArrayList<>();
        final List<String> accountMessages = new ArrayList<>();
        String installSignature = derSignature();
        String accountSignature = Base64.getEncoder().encodeToString(new byte[] { 1, 2, 3, 4 });

        TestSigner(SignatureParametersFactory factory) {
            super(ApproovServiceMutator.DEFAULT);
            setDefaultFactory(factory);
        }

        @Override
        protected String getInstallMessageSignature(String message) {
            installMessages.add(message);
            return installSignature;
        }

        @Override
        protected String getAccountMessageSignature(String message) {
            accountMessages.add(message);
            return accountSignature;
        }

        @Override
        protected byte[] decodeBase64(String base64) {
            return Base64.getDecoder().decode(base64);
        }
    }

    // a minimal ASN.1 DER ES256 signature with r = 1 and s = 2
    static String derSignature() {
        return Base64.getEncoder().encodeToString(new byte[] { 0x30, 0x06, 0x02, 0x01, 0x01, 0x02, 0x01, 0x02 });
    }

    static Request tokenRequest() {
        return new Request.Builder().url("https://api.example.com/data").header(TOKEN_HEADER, "token").build();
    }

    static ApproovRequestMutations tokenChanges() {
        ApproovRequestMutations changes = new ApproovRequestMutations();
        changes.setTokenHeaderKey(TOKEN_HEADER);
        return changes;
    }

    private static ApproovDefaultMessageSigning.SignatureParametersFactory both() {
        return ApproovDefaultMessageSigning.generateDefaultSignatureParametersFactory()
                .setUseInstallAndAccountMessageSigning();
    }

    // the part of a signature base before the signature parameters line, which holds the covered components
    private static String coveredLines(String base) {
        return base.substring(0, base.indexOf("\"@signature-params\""));
    }

    @Test
    public void bothSignaturesAreMembersOfTheSameHeadersEachWithItsOwnAlgorithm() throws Exception {
        TestSigner signer = new TestSigner(both());

        Request signed = signer.handleInterceptorProcessedRequest(mock(ApproovService.class), tokenRequest(),
                tokenChanges());

        String signature = signed.header("Signature");
        String input = signed.header("Signature-Input");
        assertNotNull(signature);
        assertNotNull(input);
        assertTrue(signature, signature.startsWith("install=:") && signature.contains(", account=:"));
        assertTrue(input, input.startsWith("install=(") && input.contains(", account=("));
        String installInput = input.substring(0, input.indexOf(", account="));
        String accountInput = input.substring(input.indexOf(", account="));
        assertTrue(installInput, installInput.contains(";alg=\"ecdsa-p256-sha256\""));
        assertTrue(accountInput, accountInput.contains(";alg=\"hmac-sha256\""));

        // each signature base carries its own algorithm over the same covered components
        assertEquals(1, signer.installMessages.size());
        assertEquals(1, signer.accountMessages.size());
        String installBase = signer.installMessages.get(0);
        String accountBase = signer.accountMessages.get(0);
        assertTrue(installBase, installBase.contains(";alg=\"ecdsa-p256-sha256\""));
        assertTrue(accountBase, accountBase.contains(";alg=\"hmac-sha256\""));
        assertEquals(coveredLines(installBase), coveredLines(accountBase));
        assertTrue(installBase, coveredLines(installBase).contains("\"approov-token\": token"));
    }

    @Test
    public void aSingleSignatureIsUnchanged() throws Exception {
        TestSigner signer = new TestSigner(ApproovDefaultMessageSigning.generateDefaultSignatureParametersFactory());

        Request signed = signer.handleInterceptorProcessedRequest(mock(ApproovService.class), tokenRequest(),
                tokenChanges());

        assertTrue(signed.header("Signature"), signed.header("Signature").startsWith("install=:"));
        assertFalse(signed.header("Signature"), signed.header("Signature").contains("account="));
        assertTrue(signed.header("Signature-Input").contains(";alg=\"ecdsa-p256-sha256\""));
        assertTrue(signer.accountMessages.isEmpty());
    }

    @Test
    public void aMissingSignatureLeavesTheOtherOne() throws Exception {
        TestSigner installOnly = new TestSigner(both());
        installOnly.accountSignature = "";
        Request signed = installOnly.handleInterceptorProcessedRequest(mock(ApproovService.class), tokenRequest(),
                tokenChanges());
        assertTrue(signed.header("Signature"), signed.header("Signature").startsWith("install=:"));
        assertFalse(signed.header("Signature-Input"), signed.header("Signature-Input").contains("account="));

        TestSigner accountOnly = new TestSigner(both());
        accountOnly.installSignature = "";
        signed = accountOnly.handleInterceptorProcessedRequest(mock(ApproovService.class), tokenRequest(),
                tokenChanges());
        assertTrue(signed.header("Signature"), signed.header("Signature").startsWith("account=:"));
        assertFalse(signed.header("Signature-Input"), signed.header("Signature-Input").contains("install="));

        TestSigner neither = new TestSigner(both());
        neither.installSignature = "";
        neither.accountSignature = "";
        Request request = tokenRequest();
        assertSame(request, neither.handleInterceptorProcessedRequest(mock(ApproovService.class), request,
                tokenChanges()));
    }

    @Test
    public void algorithmsComeFromTheInstalledFactoryUnlessTheParametersSetOne() throws Exception {
        // a delegate factory configured for both leaves the algorithm unset, so the installed factory decides
        ApproovDefaultMessageSigning.SignatureParametersFactory methodOnlyBoth =
                ApproovDefaultMessageSigning.generateDefaultSignatureParametersFactory(
                        new SignatureParameters().addComponentIdentifier(ComponentProvider.DC_METHOD))
                        .setUseInstallAndAccountMessageSigning();
        TestSigner delegating = new TestSigner(ApproovDefaultMessageSigning.generateDefaultSignatureParametersFactory()) {
            @Override
            protected SignatureParameters buildSignatureParameters(OkHttpComponentProvider provider,
                    ApproovRequestMutations changes) {
                return methodOnlyBoth.buildSignatureParameters(provider, changes);
            }
        };
        Request signed = delegating.handleInterceptorProcessedRequest(mock(ApproovService.class), tokenRequest(),
                tokenChanges());
        assertFalse(signed.header("Signature-Input"), signed.header("Signature-Input").contains("account="));
        assertFalse(signed.header("Signature-Input"), signed.header("Signature-Input").contains("@target-uri"));

        // installed for both, the signer signs twice with the parameters of the delegate
        TestSigner installedBoth = new TestSigner(both()) {
            @Override
            protected SignatureParameters buildSignatureParameters(OkHttpComponentProvider provider,
                    ApproovRequestMutations changes) {
                return methodOnlyBoth.buildSignatureParameters(provider, changes);
            }
        };
        signed = installedBoth.handleInterceptorProcessedRequest(mock(ApproovService.class), tokenRequest(),
                tokenChanges());
        assertTrue(signed.header("Signature-Input"), signed.header("Signature-Input").contains("account=("));
        assertFalse(signed.header("Signature-Input"), signed.header("Signature-Input").contains("@target-uri"));
    }

    @Test
    public void aNullParametersReturnLeavesTheRequestUnsigned() throws Exception {
        TestSigner signer = new TestSigner(both()) {
            @Override
            protected SignatureParameters buildSignatureParameters(OkHttpComponentProvider provider,
                    ApproovRequestMutations changes) {
                return null;
            }
        };
        Request request = tokenRequest();
        assertSame(request, signer.handleInterceptorProcessedRequest(mock(ApproovService.class), request,
                tokenChanges()));
    }

    private static ApproovService bridge() {
        return mock(ApproovService.class, CALLS_REAL_METHODS);
    }

    // the algorithms of the PolicyMutator that setServiceMutatorType installs for a signature mode
    private static List<String> algsForMode(String signatureMode) {
        Promise promise = mock(Promise.class);
        bridge().setServiceMutatorType(PolicyMutator.ALL_BITS, true, signatureMode, promise);
        verify(promise).resolve(null);
        ApproovServiceMutator mutator = ApproovService.getServiceMutator();
        assertTrue(mutator.toString(), mutator instanceof PolicyMutator);
        return ((PolicyMutator) mutator).defaultFactory.getAlgs();
    }

    @Test
    public void setServiceMutatorTypeSelectsTheSignatureMode() {
        assertEquals(Arrays.asList(ApproovDefaultMessageSigning.ALG_ES256, ApproovDefaultMessageSigning.ALG_HS256),
                algsForMode("both"));
        assertEquals(Collections.singletonList(ApproovDefaultMessageSigning.ALG_HS256), algsForMode("account"));
        assertEquals(Collections.singletonList(ApproovDefaultMessageSigning.ALG_ES256), algsForMode("install"));
    }

    @Test
    public void policyMutatorSignsWithBothSignaturesInTheBothMode() throws Exception {
        PolicyMutator mutator = new PolicyMutator(PolicyMutator.ALL_BITS, true, "both") {
            @Override
            protected String getInstallMessageSignature(String message) {
                return derSignature();
            }

            @Override
            protected String getAccountMessageSignature(String message) {
                return Base64.getEncoder().encodeToString(new byte[] { 1, 2, 3, 4 });
            }

            @Override
            protected byte[] decodeBase64(String base64) {
                return Base64.getDecoder().decode(base64);
            }
        };
        Request signed = mutator.handleInterceptorProcessedRequest(mock(ApproovService.class), tokenRequest(),
                tokenChanges());
        assertTrue(signed.header("Signature-Input"),
                signed.header("Signature-Input").startsWith("install=(")
                        && signed.header("Signature-Input").contains(", account=("));
    }
}
