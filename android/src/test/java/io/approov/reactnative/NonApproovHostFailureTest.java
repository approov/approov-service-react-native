package io.approov.reactnative;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertNull;
import static org.junit.Assert.assertSame;
import static org.junit.Assert.assertThrows;
import static org.junit.Assert.assertTrue;

import com.criticalblue.approovsdk.Approov;

import java.io.IOException;
import java.util.Collections;
import java.util.concurrent.atomic.AtomicInteger;

import okhttp3.Request;

import org.junit.After;
import org.junit.Before;
import org.junit.Test;

/**
 * A token fetch failure for a host that is not an Approov API domain (not a key of the SDK pin
 * set) sends the request untouched. The mutator is still called, so that an app's own mutator may
 * abort the request, but the standard decisions never abort it there. Runs without the mini-SDK.
 */
public class NonApproovHostFailureTest {
    private static final String OTHER = "https://other.example.com/data";

    private InterceptorFixture fixture;

    @Before
    public void setUp() {
        fixture = new InterceptorFixture();
    }

    @After
    public void tearDown() {
        fixture.close();
    }

    // the token fetch statuses that are failures
    private static boolean isFailure(Approov.TokenFetchStatus status) {
        return (status != Approov.TokenFetchStatus.SUCCESS) && (status != Approov.TokenFetchStatus.UNPROTECTED_URL)
                && (status != Approov.TokenFetchStatus.UNKNOWN_URL);
    }

    // checks every failure status sends a request to the other host untouched
    private void assertEveryFailureSentUntouched() throws Exception {
        for (Approov.TokenFetchStatus status : Approov.TokenFetchStatus.values()) {
            if (!isFailure(status))
                continue;
            fixture.tokenStatus(status);
            Request request = InterceptorFixture.get(OTHER, "X-App", "value");
            Request sent = fixture.send(request);
            assertEquals(status.name(), request.headers(), sent.headers());
            assertEquals(status.name(), request.url(), sent.url());
        }
    }

    @Test
    public void defaultMutatorSendsAFailureForAnotherHostUntouched() throws Exception {
        assertEveryFailureSentUntouched();
    }

    @Test
    public void policyMutatorSendsAFailureForAnotherHostUntouched() throws Exception {
        ApproovService.setServiceMutator(new PolicyMutator(0, false));
        assertEveryFailureSentUntouched();
    }

    @Test
    public void mutatorCallingTheDefaultDecisionSendsAFailureForAnotherHostUntouched() throws Exception {
        ApproovService.setServiceMutator(new ApproovServiceMutator() {
            @Override
            public boolean handleInterceptorFetchTokenResult(ApproovService service,
                    Approov.TokenFetchResult approovResults, String url) throws ApproovException {
                return ApproovServiceMutator.DEFAULT.handleInterceptorFetchTokenResult(service, approovResults, url);
            }
        });
        assertEveryFailureSentUntouched();
    }

    @Test
    public void appMutatorMayAbortAFailureForAnotherHost() throws Exception {
        ApproovException abort = new ApproovException("app abort");
        ApproovService.setServiceMutator(new ApproovServiceMutator() {
            @Override
            public boolean handleInterceptorFetchTokenResult(ApproovService service,
                    Approov.TokenFetchResult approovResults, String url) throws ApproovException {
                throw abort;
            }
        });
        fixture.tokenStatus(Approov.TokenFetchStatus.NO_NETWORK);

        IOException error = assertThrows(IOException.class,
                () -> fixture.send(InterceptorFixture.get(OTHER, null, null)));

        assertSame(abort, error.getCause());
        assertNull(fixture.sent.get());
    }

    @Test
    public void appMutatorProceedingAddsNothingForAnotherHost() throws Exception {
        ApproovService.setServiceMutator(ApproovServiceMutator.ALWAYS_PROCEED);
        fixture.addSubstitutionHeader("Api-Key", "");
        fixture.tokenStatus(Approov.TokenFetchStatus.NO_NETWORK);

        Request sent = fixture.send(InterceptorFixture.get(OTHER, "Api-Key", "placeholder"));

        assertEquals("placeholder", sent.header("Api-Key"));
        assertNull(sent.header("Approov-Token"));
        assertNull(sent.header("Approov-TraceID"));
    }

    @Test
    public void defaultMutatorStillAbortsAFailureForAnApproovApiDomain() throws Exception {
        fixture.tokenStatus(Approov.TokenFetchStatus.NO_NETWORK);
        IOException error = assertThrows(IOException.class,
                () -> fixture.send(InterceptorFixture.get("https://API.example.com./data", null, null)));
        assertTrue(error.getCause() instanceof ApproovNetworkException);
    }

    @Test
    public void managedTrustRootsKeyIsNotAnApproovApiDomain() throws Exception {
        fixture.pins.clear();
        fixture.pins.put("*", Collections.singletonList("root"));
        assertEveryFailureSentUntouched();
    }

    @Test
    public void unreadablePinsListNoApproovApiDomain() throws Exception {
        fixture.tokenStatus(Approov.TokenFetchStatus.NO_NETWORK);
        Request request = InterceptorFixture.get("https://api.example.com/data", null, null);
        fixture.sdk.when(() -> Approov.getPins("public-key-sha256")).thenThrow(new IllegalStateException("no pins"));
        assertEquals(request.headers(), fixture.send(request).headers());
        fixture.sdk.when(() -> Approov.getPins("public-key-sha256")).thenReturn(null);
        assertEquals(request.headers(), fixture.send(request).headers());
    }

    // checks the request to the protected host carries each status the default mutator lets proceed
    private void assertProceedingFailuresCarryTheStatus() throws Exception {
        for (Approov.TokenFetchStatus status : new Approov.TokenFetchStatus[] {
                Approov.TokenFetchStatus.NO_NETWORK, Approov.TokenFetchStatus.POOR_NETWORK,
                Approov.TokenFetchStatus.MITM_DETECTED, Approov.TokenFetchStatus.NO_APPROOV_SERVICE}) {
            fixture.tokenStatus(status);
            Request sent = fixture.send(InterceptorFixture.get("https://api.example.com/data", "X-App", "value"));
            assertEquals(status.name(), sent.header("Approov-Token"));
            assertEquals(status.name(), "value", sent.header("X-App"));
        }
    }

    @Test
    public void statusIsSentBeforeTheFirstConfiguration() throws Exception {
        fixture.useStatusIfNoToken(true);
        fixture.pins.clear();
        assertProceedingFailuresCarryTheStatus();
        fixture.pins.put("*", Collections.singletonList("root"));
        assertProceedingFailuresCarryTheStatus();
        fixture.sdk.when(() -> Approov.getPins("public-key-sha256")).thenReturn(null);
        assertProceedingFailuresCarryTheStatus();
    }

    @Test
    public void statusTheMutatorBlocksIsSentUntouchedBeforeTheFirstConfiguration() throws Exception {
        fixture.useStatusIfNoToken(true);
        fixture.pins.clear();
        ApproovService.setServiceMutator(new PolicyMutator(0, false));
        assertEveryFailureSentUntouched();
    }

    @Test
    public void statusIsNotSentToAnotherHostAfterTheFirstConfiguration() throws Exception {
        fixture.useStatusIfNoToken(true);
        assertEveryFailureSentUntouched();
    }

    @Test
    public void mutatorIsCalledOnceBeforeTheFirstConfiguration() throws Exception {
        AtomicInteger calls = new AtomicInteger();
        ApproovService.setServiceMutator(new ApproovServiceMutator() {
            @Override
            public boolean handleInterceptorFetchTokenResult(ApproovService service,
                    Approov.TokenFetchResult approovResults, String url) {
                calls.incrementAndGet();
                return true;
            }
        });
        fixture.useStatusIfNoToken(true);
        fixture.pins.clear();
        fixture.tokenStatus(Approov.TokenFetchStatus.NO_NETWORK);

        fixture.send(InterceptorFixture.get("https://api.example.com/data", null, null));

        assertEquals(1, calls.get());
    }
}
