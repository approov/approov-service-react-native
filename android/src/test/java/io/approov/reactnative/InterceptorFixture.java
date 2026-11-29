package io.approov.reactnative;

import static org.mockito.ArgumentMatchers.any;
import static org.mockito.ArgumentMatchers.anyString;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.mockStatic;
import static org.mockito.Mockito.when;

import com.criticalblue.approovsdk.Approov;

import java.io.IOException;
import java.util.Collections;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.concurrent.atomic.AtomicReference;
import java.util.regex.Pattern;

import okhttp3.Interceptor;
import okhttp3.Protocol;
import okhttp3.Request;
import okhttp3.Response;
import okhttp3.ResponseBody;

import org.mockito.MockedStatic;

/**
 * Runs the application interceptor against a mocked SDK and a mocked service, so that each token
 * and secure string fetch status can be set directly. The chain answers 200 and records the
 * request it was given. Runs without the mini-SDK.
 */
final class InterceptorFixture implements AutoCloseable {
    static final String PROTECTED_HOST = "api.example.com";

    final MockedStatic<Approov> sdk;
    final ApproovService service;
    final Map<String, String> substitutionHeaders = new HashMap<>();
    final Map<String, Pattern> substitutionQueryParams = new HashMap<>();
    final Map<String, List<String>> pins = new HashMap<>();
    final AtomicReference<Request> sent = new AtomicReference<>();

    InterceptorFixture() {
        ApproovService.setServiceMutator(ApproovServiceMutator.DEFAULT);
        sdk = mockStatic(Approov.class);
        pins.put(PROTECTED_HOST, Collections.singletonList("pin"));
        sdk.when(() -> Approov.getPins("public-key-sha256")).thenReturn(pins);
        service = mock(ApproovService.class);
        when(service.isInitialized()).thenReturn(true);
        when(service.isApproovEnabled()).thenReturn(true);
        when(service.getTokenHeader()).thenReturn("Approov-Token");
        when(service.getTokenPrefix()).thenReturn("");
        when(service.getTraceIDHeader()).thenReturn("Approov-TraceID");
        when(service.getSubstitutionHeaders()).thenReturn(substitutionHeaders);
        when(service.getSubstitutionQueryParams()).thenReturn(substitutionQueryParams);
        tokenStatus(Approov.TokenFetchStatus.SUCCESS);
    }

    @Override
    public void close() {
        sdk.close();
        ApproovService.setServiceMutator(ApproovServiceMutator.DEFAULT);
    }

    // a fetch result with the given members, as the SDK would return it
    static Approov.TokenFetchResult result(Approov.TokenFetchStatus status, String token, String secureString,
            String traceID, String arc) {
        Approov.TokenFetchResult result = mock(Approov.TokenFetchResult.class);
        when(result.getStatus()).thenReturn(status);
        when(result.getToken()).thenReturn(token);
        when(result.getLoggableToken()).thenReturn(token);
        when(result.getSecureString()).thenReturn(secureString);
        when(result.getTraceID()).thenReturn(traceID);
        when(result.getARC()).thenReturn(arc);
        return result;
    }

    // every token fetch returns the given status, with a token only on SUCCESS
    Approov.TokenFetchResult tokenStatus(Approov.TokenFetchStatus status) {
        String token = (status == Approov.TokenFetchStatus.SUCCESS) ? "token" : "";
        return tokenResult(result(status, token, null, "trace", ""));
    }

    // every token fetch returns the given result
    Approov.TokenFetchResult tokenResult(Approov.TokenFetchResult result) {
        when(service.fetchApproovTokenAndWait(anyString())).thenReturn(result);
        return result;
    }

    // sets the option to send the status in the token header when there is no token
    void useStatusIfNoToken(boolean use) {
        when(service.getUseApproovStatusIfNoToken()).thenReturn(use);
    }

    // every secure string fetch returns the given status, with the value only on SUCCESS
    void secureStringStatus(Approov.TokenFetchStatus status) {
        String value = (status == Approov.TokenFetchStatus.SUCCESS) ? "live-secret" : null;
        Approov.TokenFetchResult result = result(status, "", value, null, "");
        sdk.when(() -> Approov.fetchSecureStringAndWait(anyString(), any())).thenReturn(result);
    }

    // adds a substitution header with the given prefix
    void addSubstitutionHeader(String header, String prefix) {
        substitutionHeaders.put(header, prefix);
    }

    // adds a substitution query parameter, with the pattern the service uses
    void addSubstitutionQueryParam(String key) {
        substitutionQueryParams.put(key, Pattern.compile("[\\?&]" + key + "=([^&;]+)"));
    }

    /**
     * Sends a request through a new interceptor for the service.
     *
     * @param request is the request as the app presents it
     * @return the request the interceptor passed on
     * @throws IOException if the interceptor aborts the request
     */
    Request send(Request request) throws IOException {
        sent.set(null);
        Interceptor.Chain chain = mock(Interceptor.Chain.class);
        when(chain.request()).thenReturn(request);
        when(chain.proceed(any())).thenAnswer(invocation -> {
            Request proceeded = invocation.getArgument(0);
            sent.set(proceeded);
            return new Response.Builder()
                    .request(proceeded)
                    .protocol(Protocol.HTTP_1_1)
                    .code(200)
                    .message("OK")
                    .body(ResponseBody.create("ok", null))
                    .build();
        });
        new ApproovInterceptor(service).intercept(chain);
        return sent.get();
    }

    // a GET request carrying the given header
    static Request get(String url, String header, String value) {
        Request.Builder builder = new Request.Builder().url(url);
        if (header != null)
            builder.header(header, value);
        return builder.build();
    }
}
