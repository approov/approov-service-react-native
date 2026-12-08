package io.approov.reactnative;

import static org.junit.Assert.assertEquals;
import static org.mockito.ArgumentMatchers.any;
import static org.mockito.ArgumentMatchers.anyString;
import static org.mockito.Mockito.never;

import com.criticalblue.approovsdk.Approov;

import okhttp3.Request;

import org.junit.After;
import org.junit.Before;
import org.junit.Test;

/**
 * Secure strings are substituted only on a protected channel: a token fetch status of SUCCESS or
 * UNPROTECTED_URL and an https URL. Every other status, and any http URL, leaves the placeholders
 * exactly as the app wrote them, under every mutator. Runs without the mini-SDK.
 */
public class SecureStringChannelTest {
    private InterceptorFixture fixture;

    @Before
    public void setUp() {
        fixture = new InterceptorFixture();
        fixture.addSubstitutionHeader("Api-Key", "Bearer ");
        fixture.addSubstitutionQueryParam("key");
        fixture.secureStringStatus(Approov.TokenFetchStatus.SUCCESS);
    }

    @After
    public void tearDown() {
        fixture.close();
    }

    // sends a request carrying a header and a query placeholder and checks both are left unchanged
    // with no secure string fetched
    private void assertPlaceholdersLeft(String url) throws Exception {
        Request sent = fixture.send(InterceptorFixture.get(url, "Api-Key", "Bearer header-key"));
        assertEquals("Bearer header-key", sent.header("Api-Key"));
        assertEquals("query-key", sent.url().queryParameter("key"));
        fixture.sdk.verify(() -> Approov.fetchSecureStringAndWait(anyString(), any()), never());
    }

    @Test
    public void alwaysProceedLeavesPlaceholdersOnBadUrl() throws Exception {
        ApproovService.setServiceMutator(ApproovServiceMutator.ALWAYS_PROCEED);
        fixture.tokenStatus(Approov.TokenFetchStatus.BAD_URL);
        assertPlaceholdersLeft("http://api.example.com/data?key=query-key");
    }

    @Test
    public void devCleartextMaskLeavesPlaceholdersOnBadUrl() throws Exception {
        ApproovService.setServiceMutator(new PolicyMutator(PolicyMutator.BIT_BAD_URL, false));
        fixture.tokenStatus(Approov.TokenFetchStatus.BAD_URL);
        assertPlaceholdersLeft("http://api.example.com/data?key=query-key");
    }

    @Test
    public void alwaysProceedLeavesPlaceholdersOnEveryFailureStatus() throws Exception {
        ApproovService.setServiceMutator(ApproovServiceMutator.ALWAYS_PROCEED);
        for (Approov.TokenFetchStatus status : Approov.TokenFetchStatus.values()) {
            if ((status == Approov.TokenFetchStatus.SUCCESS) || (status == Approov.TokenFetchStatus.UNPROTECTED_URL))
                continue;
            fixture.tokenStatus(status);
            assertPlaceholdersLeft("https://api.example.com/data?key=query-key");
        }
    }

    @Test
    public void cleartextLeavesPlaceholdersEvenOnSuccess() throws Exception {
        ApproovService.setServiceMutator(ApproovServiceMutator.ALWAYS_PROCEED);
        fixture.tokenStatus(Approov.TokenFetchStatus.SUCCESS);
        assertPlaceholdersLeft("http://api.example.com/data?key=query-key");
    }

    @Test
    public void httpsSuccessSubstitutesTheSecureStrings() throws Exception {
        Request sent = fixture.send(InterceptorFixture.get("https://api.example.com/data?key=query-key",
                "Api-Key", "Bearer header-key"));
        assertEquals("Bearer live-secret", sent.header("Api-Key"));
        assertEquals("live-secret", sent.url().queryParameter("key"));
    }
}
