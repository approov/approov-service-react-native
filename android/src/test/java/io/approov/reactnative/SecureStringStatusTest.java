package io.approov.reactnative;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertNull;
import static org.junit.Assert.assertSame;
import static org.junit.Assert.assertThrows;

import com.criticalblue.approovsdk.Approov;

import java.io.IOException;

import okhttp3.Request;

import org.junit.After;
import org.junit.Before;
import org.junit.Test;

/**
 * On a protected channel, a secure string fetch that does not return SUCCESS puts the status
 * name in place of the placeholder, after any required header prefix, and UNKNOWN_KEY leaves the
 * value as the app wrote it. The standard substitution decisions never abort a request. Runs
 * without the mini-SDK.
 */
public class SecureStringStatusTest {
    private static final String URL = "https://api.example.com/data?key=query-key";

    private InterceptorFixture fixture;

    @Before
    public void setUp() {
        fixture = new InterceptorFixture();
        fixture.addSubstitutionHeader("Api-Key", "Bearer ");
        fixture.addSubstitutionQueryParam("key");
    }

    @After
    public void tearDown() {
        fixture.close();
    }

    private Request sendWithPlaceholders() throws IOException {
        return fixture.send(InterceptorFixture.get(URL, "Api-Key", "Bearer header-key"));
    }

    // checks every secure string status gives the expected value under the mutator
    private void assertStatusesWritten(ApproovServiceMutator mutator) throws Exception {
        ApproovService.setServiceMutator(mutator);
        for (Approov.TokenFetchStatus status : Approov.TokenFetchStatus.values()) {
            fixture.secureStringStatus(status);
            Request sent = sendWithPlaceholders();
            String what = mutator + " " + status;
            if (status == Approov.TokenFetchStatus.SUCCESS) {
                assertEquals(what, "Bearer live-secret", sent.header("Api-Key"));
                assertEquals(what, "live-secret", sent.url().queryParameter("key"));
            } else if (status == Approov.TokenFetchStatus.UNKNOWN_KEY) {
                assertEquals(what, "Bearer header-key", sent.header("Api-Key"));
                assertEquals(what, "query-key", sent.url().queryParameter("key"));
            } else {
                assertEquals(what, "Bearer " + status.name(), sent.header("Api-Key"));
                assertEquals(what, status.name(), sent.url().queryParameter("key"));
            }
        }
    }

    @Test
    public void defaultMutatorWritesTheStatusAndNeverAborts() throws Exception {
        assertStatusesWritten(ApproovServiceMutator.DEFAULT);
    }

    @Test
    public void alwaysProceedWritesTheStatus() throws Exception {
        assertStatusesWritten(ApproovServiceMutator.ALWAYS_PROCEED);
    }

    @Test
    public void policyMutatorWritesTheStatusAndNeverAborts() throws Exception {
        assertStatusesWritten(new PolicyMutator(0, false));
        assertStatusesWritten(new PolicyMutator(PolicyMutator.BIT_REJECTED, false));
    }

    @Test
    public void standardSubstitutionDecisionsAreTrueOnlyOnSuccess() throws Exception {
        ApproovServiceMutator[] mutators = { ApproovServiceMutator.DEFAULT, ApproovServiceMutator.ALWAYS_PROCEED,
                new PolicyMutator(0, false), new PolicyMutator(PolicyMutator.ALL_BITS, false) };
        for (ApproovServiceMutator mutator : mutators) {
            for (Approov.TokenFetchStatus status : Approov.TokenFetchStatus.values()) {
                Approov.TokenFetchResult result = InterceptorFixture.result(status, "", null, null, "arc");
                boolean success = (status == Approov.TokenFetchStatus.SUCCESS);
                assertEquals(mutator + " " + status, success,
                        mutator.handleInterceptorHeaderSubstitutionResult(fixture.service, result, "Api-Key"));
                assertEquals(mutator + " " + status, success,
                        mutator.handleInterceptorQueryParamSubstitutionResult(fixture.service, result, "key"));
            }
        }
    }

    @Test
    public void customMutatorThatThrowsAbortsTheRequest() throws Exception {
        ApproovException abort = new ApproovException("app abort");
        ApproovService.setServiceMutator(new ApproovServiceMutator() {
            @Override
            public boolean handleInterceptorHeaderSubstitutionResult(ApproovService service,
                    Approov.TokenFetchResult approovResults, String header) throws ApproovException {
                throw abort;
            }
        });
        fixture.secureStringStatus(Approov.TokenFetchStatus.REJECTED);

        IOException error = assertThrows(IOException.class, this::sendWithPlaceholders);

        assertSame(abort, error.getCause());
        assertNull(fixture.sent.get());
    }

    @Test
    public void substituteDecisionWithNoSecureStringLeavesThePlaceholder() throws Exception {
        Approov.TokenFetchResult noValue = InterceptorFixture.result(Approov.TokenFetchStatus.SUCCESS, "", null,
                null, "");
        fixture.sdk.when(() -> Approov.fetchSecureStringAndWait(org.mockito.ArgumentMatchers.anyString(),
                org.mockito.ArgumentMatchers.any())).thenReturn(noValue);

        Request sent = sendWithPlaceholders();

        assertEquals("Bearer header-key", sent.header("Api-Key"));
        assertEquals("query-key", sent.url().queryParameter("key"));
    }

    @Test
    public void placeholdersLeftOffAProtectedChannelGetNoStatus() throws Exception {
        ApproovService.setServiceMutator(ApproovServiceMutator.ALWAYS_PROCEED);
        fixture.tokenStatus(Approov.TokenFetchStatus.NO_NETWORK);
        fixture.secureStringStatus(Approov.TokenFetchStatus.NO_NETWORK);

        Request sent = sendWithPlaceholders();

        assertEquals("Bearer header-key", sent.header("Api-Key"));
        assertEquals("query-key", sent.url().queryParameter("key"));
    }
}
