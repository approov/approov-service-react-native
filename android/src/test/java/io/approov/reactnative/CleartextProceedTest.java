package io.approov.reactnative;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertNotNull;
import static org.junit.Assert.assertNull;
import static org.junit.Assert.assertThrows;
import static org.mockito.ArgumentMatchers.any;
import static org.mockito.ArgumentMatchers.anyString;
import static org.mockito.Mockito.never;

import com.criticalblue.approovsdk.Approov;

import java.io.IOException;
import java.util.Base64;

import okhttp3.Request;

import org.junit.After;
import org.junit.Before;
import org.junit.Test;

/**
 * A cleartext request that proceeds, or a request whose token fetch status is BAD_URL, goes out
 * exactly as the app wrote it: no token header, no trace header, no secure string and no
 * signature. Runs without the mini-SDK.
 */
public class CleartextProceedTest {
    private static final String HTTP_URL = "http://api.example.com/data?key=query-key";
    private static final String HTTPS_URL = "https://api.example.com/data?key=query-key";

    private InterceptorFixture fixture;

    // a signer that proceeds on every failure and signs with test signatures
    private static final class ProceedingSigner extends ApproovDefaultMessageSigning {
        ProceedingSigner() {
            super(ApproovServiceMutator.ALWAYS_PROCEED);
            setDefaultFactory(ApproovDefaultMessageSigning.generateDefaultSignatureParametersFactory());
        }

        @Override
        protected String getInstallMessageSignature(String message) {
            return CombinedSigningTest.derSignature();
        }

        @Override
        protected byte[] decodeBase64(String base64) {
            return Base64.getDecoder().decode(base64);
        }
    }

    @Before
    public void setUp() {
        fixture = new InterceptorFixture();
        fixture.addSubstitutionHeader("Api-Key", "Bearer ");
        fixture.addSubstitutionQueryParam("key");
        fixture.secureStringStatus(Approov.TokenFetchStatus.SUCCESS);
        fixture.tokenStatus(Approov.TokenFetchStatus.BAD_URL);
    }

    @After
    public void tearDown() {
        fixture.close();
    }

    private static Request appRequest(String url) {
        return InterceptorFixture.get(url, "Api-Key", "Bearer header-key");
    }

    // sends the app's request and checks that the chain received it unchanged
    private void assertUntouched(String url) throws Exception {
        Request request = appRequest(url);
        Request sent = fixture.send(request);
        assertNotNull(sent);
        assertEquals(request.url().toString(), sent.url().toString());
        assertEquals(request.headers(), sent.headers());
        assertNull(sent.header("Approov-Token"));
        assertNull(sent.header("Approov-TraceID"));
        assertNull(sent.header("Signature"));
        assertNull(sent.header("Signature-Input"));
        fixture.sdk.verify(() -> Approov.fetchSecureStringAndWait(anyString(), any()), never());
    }

    @Test
    public void cleartextProceedsUntouchedWithTheStatusOptionOff() throws Exception {
        ApproovService.setServiceMutator(ApproovServiceMutator.ALWAYS_PROCEED);
        fixture.useStatusIfNoToken(false);
        assertUntouched(HTTP_URL);
    }

    @Test
    public void cleartextProceedsUntouchedWithTheStatusOptionOn() throws Exception {
        ApproovService.setServiceMutator(ApproovServiceMutator.ALWAYS_PROCEED);
        fixture.useStatusIfNoToken(true);
        assertUntouched(HTTP_URL);
    }

    @Test
    public void cleartextProceedsUntouchedUnderAPolicyMutator() throws Exception {
        ApproovService.setServiceMutator(new PolicyMutator(PolicyMutator.BIT_BAD_URL, true));
        fixture.useStatusIfNoToken(true);
        assertUntouched(HTTP_URL);
    }

    @Test
    public void cleartextProceedsUnsignedWithSigningInstalled() throws Exception {
        ApproovService.setServiceMutator(new ProceedingSigner());
        fixture.useStatusIfNoToken(true);
        assertUntouched(HTTP_URL);
    }

    @Test
    public void signingInstalledSignsAnHttpsFailureThatProceeds() throws Exception {
        // guards the test above: this signer does add a signature when a token header is sent
        ApproovService.setServiceMutator(new ProceedingSigner());
        fixture.tokenStatus(Approov.TokenFetchStatus.NO_NETWORK);
        fixture.useStatusIfNoToken(true);
        Request sent = fixture.send(appRequest(HTTPS_URL));
        assertNotNull(sent.header("Signature"));
        assertNotNull(sent.header("Signature-Input"));
    }

    @Test
    public void cleartextOnSuccessIsUntouched() throws Exception {
        ApproovService.setServiceMutator(ApproovServiceMutator.ALWAYS_PROCEED);
        fixture.tokenStatus(Approov.TokenFetchStatus.SUCCESS);
        assertUntouched(HTTP_URL);
    }

    @Test
    public void badUrlOnHttpsProceedsUntouched() throws Exception {
        ApproovService.setServiceMutator(ApproovServiceMutator.ALWAYS_PROCEED);
        fixture.useStatusIfNoToken(true);
        assertUntouched(HTTPS_URL);
    }

    @Test
    public void defaultAndCloseFailureDecisionsStillFailABadUrlRequest() throws Exception {
        for (ApproovServiceMutator mutator : new ApproovServiceMutator[] { ApproovServiceMutator.DEFAULT,
                ApproovServiceMutator.CLOSE_FAILURE }) {
            ApproovService.setServiceMutator(mutator);
            for (String url : new String[] { HTTP_URL, HTTPS_URL }) {
                IOException error = assertThrows(IOException.class, () -> fixture.send(appRequest(url)));
                assertEquals(ApproovFetchStatusException.class, error.getCause().getClass());
                assertNull(fixture.sent.get());
            }
        }
    }
}
