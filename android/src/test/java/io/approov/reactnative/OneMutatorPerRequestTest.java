package io.approov.reactnative;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertSame;
import static org.junit.Assert.assertThrows;
import static org.mockito.ArgumentMatchers.any;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.verify;
import static org.mockito.Mockito.when;

import java.util.ArrayList;
import java.util.List;

import okhttp3.Interceptor;
import okhttp3.Protocol;
import okhttp3.Request;
import okhttp3.Response;
import okhttp3.ResponseBody;

import org.junit.After;
import org.junit.Before;
import org.junit.Test;

/**
 * Every attempt of a request uses the mutator in force when the app interceptor first processed
 * it, even if the app installs another mutator before the network interceptor runs. A request that
 * did not pass through the app interceptor uses the current mutator. Runs without the mini-SDK.
 */
public class OneMutatorPerRequestTest {
    private InterceptorFixture fixture;

    // a mutator that records each pinning decision it is asked for and skips pinning
    private static final class RecordingMutator implements ApproovServiceMutator {
        final String name;
        final List<String> pinningCalls;

        RecordingMutator(String name, List<String> pinningCalls) {
            this.name = name;
            this.pinningCalls = pinningCalls;
        }

        @Override
        public boolean handlePinningShouldProcessRequest(Request request) {
            pinningCalls.add(name);
            return false;
        }
    }

    @Before
    public void setUp() {
        fixture = new InterceptorFixture();
    }

    @After
    public void tearDown() {
        fixture.close();
    }

    // runs the pinning interceptor on the request with a chain that has no connection
    private static Interceptor.Chain pinningChain(Request request) throws Exception {
        Interceptor.Chain chain = mock(Interceptor.Chain.class);
        when(chain.request()).thenReturn(request);
        when(chain.proceed(any())).thenAnswer(invocation -> new Response.Builder()
                .request(invocation.getArgument(0))
                .protocol(Protocol.HTTP_1_1)
                .code(200)
                .message("OK")
                .body(ResponseBody.create("ok", null))
                .build());
        return chain;
    }

    @Test
    public void pinningDecisionComesFromTheMutatorTheRequestStartedWith() throws Exception {
        List<String> calls = new ArrayList<>();
        RecordingMutator first = new RecordingMutator("first", calls);
        ApproovService.setServiceMutator(first);
        Request sent = fixture.send(InterceptorFixture.get("https://api.example.com/data", null, null));

        // the app installs another mutator before the network interceptor runs
        ApproovService.setServiceMutator(new RecordingMutator("second", calls));
        Interceptor.Chain chain = pinningChain(sent);
        new ApproovPinningInterceptor().intercept(chain);

        assertEquals(1, calls.size());
        assertEquals("first", calls.get(0));
        assertSame(first, sent.tag(ApproovServiceMutator.class));
        verify(chain).proceed(any());
    }

    @Test
    public void requestWithoutTheAppInterceptorUsesTheCurrentMutator() throws Exception {
        List<String> calls = new ArrayList<>();
        ApproovService.setServiceMutator(new RecordingMutator("current", calls));
        Request request = InterceptorFixture.get("https://api.example.com/data", null, null);

        new ApproovPinningInterceptor().intercept(pinningChain(request));

        assertEquals(1, calls.size());
        assertEquals("current", calls.get(0));
    }

    @Test
    public void pinningIsCheckedWhenTheStartingMutatorAsksForIt() throws Exception {
        List<String> calls = new ArrayList<>();
        Request sent = fixture.send(InterceptorFixture.get("https://api.example.com/data", null, null));

        // the request started under the default mutator, which pins, so a later mutator that skips
        // pinning is not consulted and the missing handshake fails the exchange
        ApproovService.setServiceMutator(new RecordingMutator("later", calls));
        assertThrows(ApproovNetworkException.class,
                () -> new ApproovPinningInterceptor().intercept(pinningChain(sent)));
        assertEquals(0, calls.size());
    }
}
