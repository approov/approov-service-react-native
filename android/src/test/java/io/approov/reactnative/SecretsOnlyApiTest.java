package io.approov.reactnative;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertNull;

import com.criticalblue.approovsdk.Approov;

import okhttp3.Request;

import org.junit.After;
import org.junit.Before;
import org.junit.Test;

/**
 * A secrets-only API (a domain added with -noApproovToken, for which the token fetch returns
 * UNPROTECTED_URL) receives its secure strings over https, but no Approov token or trace header,
 * under every mutator. Runs without the mini-SDK.
 */
public class SecretsOnlyApiTest {
    private static final String URL = "https://api.example.com/data?key=query-key";

    private InterceptorFixture fixture;

    @Before
    public void setUp() {
        fixture = new InterceptorFixture();
        fixture.addSubstitutionHeader("Api-Key", "Bearer ");
        fixture.addSubstitutionQueryParam("key");
        fixture.secureStringStatus(Approov.TokenFetchStatus.SUCCESS);
        fixture.tokenStatus(Approov.TokenFetchStatus.UNPROTECTED_URL);
    }

    @After
    public void tearDown() {
        fixture.close();
    }

    // sends a request with placeholders to the secrets-only API and checks the secure strings and
    // that no Approov header is added
    private void assertSecretsOnly(ApproovServiceMutator mutator) throws Exception {
        ApproovService.setServiceMutator(mutator);
        Request sent = fixture.send(InterceptorFixture.get(URL, "Api-Key", "Bearer header-key"));
        assertEquals(mutator.toString(), "Bearer live-secret", sent.header("Api-Key"));
        assertEquals(mutator.toString(), "live-secret", sent.url().queryParameter("key"));
        assertNull(mutator.toString(), sent.header("Approov-Token"));
        assertNull(mutator.toString(), sent.header("Approov-TraceID"));
    }

    @Test
    public void defaultMutatorSubstitutesSecureStringsWithNoApproovHeaders() throws Exception {
        assertSecretsOnly(ApproovServiceMutator.DEFAULT);
    }

    @Test
    public void alwaysProceedSubstitutesSecureStringsWithNoApproovHeaders() throws Exception {
        assertSecretsOnly(ApproovServiceMutator.ALWAYS_PROCEED);
    }

    @Test
    public void policyMutatorSubstitutesSecureStringsWithNoApproovHeaders() throws Exception {
        assertSecretsOnly(new PolicyMutator(0, false));
    }

    @Test
    public void statusOptionAddsNoApproovHeaders() throws Exception {
        org.mockito.Mockito.when(fixture.service.getUseApproovStatusIfNoToken()).thenReturn(true);
        assertSecretsOnly(ApproovServiceMutator.DEFAULT);
    }

    @Test
    public void cleartextSecretsOnlyRequestLeavesThePlaceholders() throws Exception {
        Request sent = fixture.send(InterceptorFixture.get("http://api.example.com/data?key=query-key",
                "Api-Key", "Bearer header-key"));
        assertEquals("Bearer header-key", sent.header("Api-Key"));
        assertEquals("query-key", sent.url().queryParameter("key"));
        assertNull(sent.header("Approov-Token"));
    }
}
