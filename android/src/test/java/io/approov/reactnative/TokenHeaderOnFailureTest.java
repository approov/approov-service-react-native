package io.approov.reactnative;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertNull;
import static org.junit.Assert.assertSame;
import static org.junit.Assert.assertThrows;
import static org.mockito.Mockito.when;

import com.criticalblue.approovsdk.Approov;

import java.io.IOException;

import okhttp3.Request;

import org.junit.After;
import org.junit.Before;
import org.junit.Test;

/**
 * The token and trace headers for every token fetch status, with setUseApproovStatusIfNoToken off
 * and on. A failure status that proceeds sends the token header with an empty token, or with the
 * status name if the option is on, and the trace header whenever the SDK gives a trace ID. Runs
 * without the mini-SDK.
 */
public class TokenHeaderOnFailureTest {
    private static final String URL = "https://api.example.com/data";

    private InterceptorFixture fixture;

    @Before
    public void setUp() {
        fixture = new InterceptorFixture();
    }

    @After
    public void tearDown() {
        fixture.close();
    }

    private Request send() throws IOException {
        return fixture.send(InterceptorFixture.get(URL, null, null));
    }

    private static boolean isNetworkStatus(Approov.TokenFetchStatus status) {
        return (status == Approov.TokenFetchStatus.NO_NETWORK) || (status == Approov.TokenFetchStatus.POOR_NETWORK)
                || (status == Approov.TokenFetchStatus.MITM_DETECTED);
    }

    // checks the default decisions and headers for every status with the option off or on
    private void assertDefaultDecisions(boolean useStatus) throws Exception {
        fixture.useStatusIfNoToken(useStatus);
        for (Approov.TokenFetchStatus status : Approov.TokenFetchStatus.values()) {
            fixture.tokenStatus(status);
            String what = status + " option " + useStatus;
            switch (status) {
                case SUCCESS: {
                    Request sent = send();
                    assertEquals(what, "token", sent.header("Approov-Token"));
                    assertEquals(what, "trace", sent.header("Approov-TraceID"));
                    break;
                }
                case NO_APPROOV_SERVICE: {
                    Request sent = send();
                    assertEquals(what, useStatus ? "NO_APPROOV_SERVICE" : "", sent.header("Approov-Token"));
                    assertEquals(what, "trace", sent.header("Approov-TraceID"));
                    break;
                }
                case UNKNOWN_URL:
                case UNPROTECTED_URL: {
                    Request sent = send();
                    assertNull(what, sent.header("Approov-Token"));
                    assertNull(what, sent.header("Approov-TraceID"));
                    break;
                }
                default:
                    if (isNetworkStatus(status) && useStatus) {
                        Request sent = send();
                        assertEquals(what, status.name(), sent.header("Approov-Token"));
                        assertEquals(what, "trace", sent.header("Approov-TraceID"));
                    } else {
                        IOException error = assertThrows(what, IOException.class, this::send);
                        Class<?> expected = isNetworkStatus(status) ? ApproovNetworkException.class
                                : ApproovFetchStatusException.class;
                        assertSame(what, expected, error.getCause().getClass());
                        assertNull(what, fixture.sent.get());
                    }
            }
        }
    }

    @Test
    public void defaultDecisionsWithTheStatusOptionOff() throws Exception {
        assertDefaultDecisions(false);
    }

    @Test
    public void defaultDecisionsWithTheStatusOptionOn() throws Exception {
        assertDefaultDecisions(true);
    }

    @Test
    public void proceedingFailureSendsThePrefixAndAnEmptyTokenOrTheStatus() throws Exception {
        when(fixture.service.getTokenPrefix()).thenReturn("Bearer ");
        ApproovService.setServiceMutator(ApproovServiceMutator.ALWAYS_PROCEED);
        fixture.tokenStatus(Approov.TokenFetchStatus.REJECTED);

        // the prefix with an empty token, which OkHttp trims as it sets the header
        assertEquals("Bearer", send().header("Approov-Token"));

        fixture.useStatusIfNoToken(true);
        assertEquals("Bearer REJECTED", send().header("Approov-Token"));
    }

    @Test
    public void emptyTraceIDIsSent() throws Exception {
        fixture.tokenResult(InterceptorFixture.result(Approov.TokenFetchStatus.NO_APPROOV_SERVICE, "", null, "",
                ""));
        Request sent = send();
        assertEquals("", sent.header("Approov-Token"));
        assertEquals("", sent.header("Approov-TraceID"));
    }

    @Test
    public void nullTraceIDSendsNoTraceHeader() throws Exception {
        fixture.tokenResult(InterceptorFixture.result(Approov.TokenFetchStatus.NO_APPROOV_SERVICE, "", null, null,
                ""));
        Request sent = send();
        assertEquals("", sent.header("Approov-Token"));
        assertNull(sent.header("Approov-TraceID"));
    }

    @Test
    public void mutatorForwardingAFailureSendsTheRequestUntouched() throws Exception {
        ApproovService.setServiceMutator(new ApproovServiceMutator() {
            @Override
            public boolean handleInterceptorFetchTokenResult(ApproovService service,
                    Approov.TokenFetchResult approovResults, String url) {
                return false;
            }
        });
        fixture.addSubstitutionHeader("Api-Key", "");
        fixture.secureStringStatus(Approov.TokenFetchStatus.SUCCESS);
        fixture.tokenStatus(Approov.TokenFetchStatus.REJECTED);

        Request request = InterceptorFixture.get(URL, "Api-Key", "placeholder");
        Request sent = fixture.send(request);

        assertEquals(request.headers(), sent.headers());
    }

    // installs a mutator whose token fetch decision is the given value for every status
    private static void installDecision(boolean decision) {
        ApproovService.setServiceMutator(new ApproovServiceMutator() {
            @Override
            public boolean handleInterceptorFetchTokenResult(ApproovService service,
                    Approov.TokenFetchResult approovResults, String url) {
                return decision;
            }
        });
    }

    @Test
    public void mutatorDecliningSuccessSendsNoApproovHeadersButTheSecureStrings() throws Exception {
        installDecision(false);
        fixture.addSubstitutionHeader("Api-Key", "");
        fixture.secureStringStatus(Approov.TokenFetchStatus.SUCCESS);
        fixture.tokenStatus(Approov.TokenFetchStatus.SUCCESS);

        Request sent = fixture.send(InterceptorFixture.get(URL, "Api-Key", "placeholder"));

        assertEquals("live-secret", sent.header("Api-Key"));
        assertNull(sent.header("Approov-Token"));
        assertNull(sent.header("Approov-TraceID"));
    }

    @Test
    public void unknownUrlIsSentUntouchedWhateverTheMutatorDecides() throws Exception {
        installDecision(true);
        fixture.addSubstitutionHeader("Api-Key", "");
        fixture.secureStringStatus(Approov.TokenFetchStatus.SUCCESS);
        fixture.tokenStatus(Approov.TokenFetchStatus.UNKNOWN_URL);

        Request request = InterceptorFixture.get(URL, "Api-Key", "placeholder");
        Request sent = fixture.send(request);

        assertEquals(request.headers(), sent.headers());
    }

    @Test
    public void policyMutatorProceedingSendsAnEmptyToken() throws Exception {
        ApproovService.setServiceMutator(new PolicyMutator(PolicyMutator.BIT_NO_NETWORK, false));
        fixture.tokenStatus(Approov.TokenFetchStatus.NO_NETWORK);
        assertEquals("", send().header("Approov-Token"));
    }
}
