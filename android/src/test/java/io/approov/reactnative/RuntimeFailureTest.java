package io.approov.reactnative;

import static org.junit.Assert.assertSame;
import static org.junit.Assert.assertThrows;
import static org.junit.Assert.assertTrue;
import static org.mockito.ArgumentMatchers.any;
import static org.mockito.ArgumentMatchers.anyString;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.when;

import com.criticalblue.approovsdk.Approov;

import java.io.IOException;
import java.util.Arrays;
import java.util.List;

import okhttp3.Interceptor;
import okhttp3.Request;

import org.junit.After;
import org.junit.Before;
import org.junit.Test;

/**
 * A runtime exception on the request path fails only that request, with an ApproovException (an
 * IOException) that has the original as its cause. It never leaves an interceptor, as OkHttp
 * rethrows an unchecked exception on its dispatcher thread and that ends the app. Runs without the
 * mini-SDK.
 */
public class RuntimeFailureTest {
    private static final String URL = "https://api.example.com/data?key=query-key";

    private static final List<String> REQUEST_HOOKS = Arrays.asList(
            "handleInterceptorShouldProcessRequest",
            "handleInterceptorFetchTokenResult",
            "handleInterceptorHeaderSubstitutionResult",
            "handleInterceptorQueryParamSubstitutionResult",
            "handleInterceptorProcessedRequest");

    private InterceptorFixture fixture;

    @Before
    public void setUp() {
        fixture = new InterceptorFixture();
        fixture.addSubstitutionHeader("Api-Key", "");
        fixture.addSubstitutionQueryParam("key");
        fixture.secureStringStatus(Approov.TokenFetchStatus.SUCCESS);
    }

    @After
    public void tearDown() {
        fixture.close();
    }

    // a mutator with the standard decisions that throws the given exception from the named hook
    private static ApproovServiceMutator throwingIn(String hook, RuntimeException e) {
        return new ApproovServiceMutator() {
            @Override
            public boolean handleInterceptorShouldProcessRequest(ApproovService service, Request request)
                    throws ApproovException {
                if (hook.equals("handleInterceptorShouldProcessRequest"))
                    throw e;
                return ApproovServiceMutator.super.handleInterceptorShouldProcessRequest(service, request);
            }

            @Override
            public boolean handleInterceptorFetchTokenResult(ApproovService service,
                    Approov.TokenFetchResult approovResults, String url) throws ApproovException {
                if (hook.equals("handleInterceptorFetchTokenResult"))
                    throw e;
                return ApproovServiceMutator.super.handleInterceptorFetchTokenResult(service, approovResults, url);
            }

            @Override
            public boolean handleInterceptorHeaderSubstitutionResult(ApproovService service,
                    Approov.TokenFetchResult approovResults, String header) throws ApproovException {
                if (hook.equals("handleInterceptorHeaderSubstitutionResult"))
                    throw e;
                return ApproovServiceMutator.super.handleInterceptorHeaderSubstitutionResult(service,
                        approovResults, header);
            }

            @Override
            public boolean handleInterceptorQueryParamSubstitutionResult(ApproovService service,
                    Approov.TokenFetchResult approovResults, String queryKey) throws ApproovException {
                if (hook.equals("handleInterceptorQueryParamSubstitutionResult"))
                    throw e;
                return ApproovServiceMutator.super.handleInterceptorQueryParamSubstitutionResult(service,
                        approovResults, queryKey);
            }

            @Override
            public Request handleInterceptorProcessedRequest(ApproovService service, Request request,
                    ApproovRequestMutations changes) throws ApproovException {
                if (hook.equals("handleInterceptorProcessedRequest"))
                    throw e;
                return ApproovServiceMutator.super.handleInterceptorProcessedRequest(service, request, changes);
            }

            @Override
            public boolean handlePinningShouldProcessRequest(Request request) {
                if (hook.equals("handlePinningShouldProcessRequest"))
                    throw e;
                return true;
            }
        };
    }

    // determines if the cause is in the chain of the failure
    private static boolean causedBy(Throwable failure, Throwable cause) {
        for (Throwable t = failure; t != null; t = t.getCause()) {
            if (t == cause)
                return true;
        }
        return false;
    }

    // determines if a message in the chain of the failure names the hook
    private static boolean namesHook(Throwable failure, String hook) {
        for (Throwable t = failure; t != null; t = t.getCause()) {
            String message = t.getMessage();
            if ((message != null) && message.contains("ApproovServiceMutator." + hook + " failed"))
                return true;
        }
        return false;
    }

    @Test
    public void aRuntimeExceptionFromARequestHookFailsOnlyTheRequest() {
        for (String hook : REQUEST_HOOKS) {
            RuntimeException thrown = new NullPointerException("app bug in " + hook);
            ApproovService.setServiceMutator(throwingIn(hook, thrown));
            IOException failure = assertThrows(hook, IOException.class,
                    () -> fixture.send(InterceptorFixture.get(URL, "Api-Key", "header-key")));
            assertTrue(hook, causedBy(failure, thrown));
            assertTrue(hook, namesHook(failure, hook));
        }
    }

    @Test
    public void aRuntimeExceptionFromTheFetchHookForAnotherHostFailsOnlyTheRequest() {
        fixture.tokenStatus(Approov.TokenFetchStatus.NO_NETWORK);
        RuntimeException thrown = new IllegalStateException("app bug");
        ApproovService.setServiceMutator(throwingIn("handleInterceptorFetchTokenResult", thrown));
        IOException failure = assertThrows(IOException.class,
                () -> fixture.send(InterceptorFixture.get("https://other.example.com/data", null, null)));
        assertTrue(causedBy(failure, thrown));
    }

    @Test
    public void aRuntimeExceptionFromTheSdkFailsOnlyTheRequest() {
        RuntimeException thrown = new IllegalArgumentException("key too long");
        fixture.sdk.when(() -> Approov.fetchSecureStringAndWait(anyString(), any())).thenThrow(thrown);
        IOException failure = assertThrows(IOException.class,
                () -> fixture.send(InterceptorFixture.get(URL, "Api-Key", "header-key")));
        assertTrue(failure instanceof ApproovException);
        assertSame(thrown, failure.getCause());
    }

    @Test
    public void aRuntimeExceptionFromThePinningHookFailsOnlyTheRequest() {
        RuntimeException thrown = new NullPointerException("app bug");
        ApproovService.setServiceMutator(throwingIn("handlePinningShouldProcessRequest", thrown));
        Interceptor.Chain chain = mock(Interceptor.Chain.class);
        when(chain.request()).thenReturn(InterceptorFixture.get(URL, null, null));
        IOException failure = assertThrows(IOException.class,
                () -> new ApproovPinningInterceptor().intercept(chain));
        assertTrue(causedBy(failure, thrown));
        assertTrue(namesHook(failure, "handlePinningShouldProcessRequest"));
    }
}
