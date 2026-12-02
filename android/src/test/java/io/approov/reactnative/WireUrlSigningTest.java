package io.approov.reactnative;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertTrue;
import static org.mockito.Mockito.mock;

import io.approov.internal.reactnative.util.sig.SignatureBaseBuilder;
import io.approov.internal.reactnative.util.sig.SignatureParameters;

import okhttp3.Request;

import org.junit.Test;

/**
 * The signed URL components come from the URL as OkHttp sends it, never from a parsed and
 * re-serialised form, so that the backend rebuilds the same signature base. Runs without the
 * mini-SDK.
 */
public class WireUrlSigningTest {
    private static ApproovDefaultMessageSigning.OkHttpComponentProvider provider(String url) {
        Request request = new Request.Builder().url(url).header("Approov-Token", "token").build();
        return new ApproovDefaultMessageSigning.OkHttpComponentProvider(request);
    }

    @Test
    public void theTargetUriIsTheUrlOkHttpSendsWithoutTheFragment() throws Exception {
        String[][] cases = {
            { "https://api.example.com/a/b?q=x|y&r={z}&s=a%20b&t=%25&u=é#frag",
                "https://api.example.com/a/b?q=x|y&r={z}&s=a%20b&t=%25&u=%C3%A9" },
            { "https://host:443/p?a=1", "https://host/p?a=1" },
            { "http://host:80/p", "http://host/p" },
            { "https://host:8443/p", "https://host:8443/p" },
            { "http://host:443/p", "http://host:443/p" },
            { "https://host/p%2Fx?q=a%20b#f", "https://host/p%2Fx?q=a%20b" },
            { "https://host", "https://host/" },
            { "https://user:secret@host/p?a=1#f", "https://host/p?a=1" },
            { "https://user@host:8443/p", "https://host:8443/p" },
            { "https://us%40er:pa%3Ass@host/p", "https://host/p" },
        };
        ApproovRequestMutations changes = new ApproovRequestMutations();
        changes.setTokenHeaderKey("Approov-Token");
        for (String[] item : cases) {
            ApproovDefaultMessageSigning.OkHttpComponentProvider provider = provider(item[0]);
            assertEquals(item[0], item[1], provider.getTargetUri());
            SignatureParameters params = ApproovDefaultMessageSigning.generateDefaultSignatureParametersFactory()
                    .buildSignatureParameters(provider, changes);
            String base = new SignatureBaseBuilder(params, provider).createSignatureBase();
            assertTrue(base, base.contains("\"@target-uri\": " + item[1] + "\n"));
        }
    }

    @Test
    public void theAuthorityHasAPortThatIsNotTheDefault() {
        assertEquals("api.example.com:8443", provider("https://API.Example.com:8443/p").getAuthority());
        assertEquals("api.example.com", provider("https://api.example.com:443/p").getAuthority());
        assertEquals("api.example.com:443", provider("http://api.example.com:443/p").getAuthority());
        assertEquals("[::1]:8080", provider("http://[::1]:8080/p").getAuthority());
    }

    @Test
    public void aHostFactoryAppliesWhateverThePort() throws Exception {
        CombinedSigningTest.TestSigner signer = new CombinedSigningTest.TestSigner(
                ApproovDefaultMessageSigning.generateDefaultSignatureParametersFactory());
        signer.putHostFactory("api.example.com",
                ApproovDefaultMessageSigning.generateDefaultSignatureParametersFactory().setUseAccountMessageSigning());
        for (String url : new String[] { "https://api.example.com/p", "https://api.example.com:8443/p" }) {
            Request request = new Request.Builder().url(url).header("Approov-Token", "token").build();
            Request signed = signer.handleInterceptorProcessedRequest(mock(ApproovService.class), request,
                    CombinedSigningTest.tokenChanges());
            assertTrue(url, signed.header("Signature-Input").startsWith("account=("));
        }
    }

    @Test
    public void theQueryHasItsLeadingQuestionMark() {
        assertEquals("?q=x|y&s=a%20b", provider("https://host/p?q=x|y&s=a%20b#f").getQuery());
        assertEquals("?", provider("https://host/p").getQuery());
        assertEquals("/p?q=x|y", provider("https://host/p?q=x|y#f").getRequestTarget());
    }
}
