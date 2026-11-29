package io.approov.reactnative;

import static org.mockito.ArgumentMatchers.any;
import static org.mockito.ArgumentMatchers.anyString;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.never;
import static org.mockito.Mockito.verify;
import static org.mockito.Mockito.when;

import android.content.res.AssetManager;

import com.criticalblue.approovsdk.Approov;
import com.facebook.react.bridge.Promise;
import com.facebook.react.bridge.ReactApplicationContext;

import java.io.IOException;
import java.lang.reflect.Field;

import org.junit.After;
import org.junit.Before;
import org.junit.Test;

/**
 * getLastARC returns the ARC of the most recent token, secure string or custom JWT fetch made by
 * the layer, through the interceptor or a direct method, and performs no fetch of its own. A fetch
 * with no ARC clears it, and initialize resets it. Runs without the mini-SDK.
 */
public class LastArcTest {
    private InterceptorFixture fixture;
    private ApproovService service;

    private static void setStatic(String name, Object value) throws Exception {
        Field field = ApproovService.class.getDeclaredField(name);
        field.setAccessible(true);
        field.set(null, value);
    }

    @Before
    public void setUp() throws Exception {
        setStatic("isInitialized", false);
        setStatic("initialConfig", null);
        fixture = new InterceptorFixture();
        ReactApplicationContext context = mock(ReactApplicationContext.class);
        AssetManager assets = mock(AssetManager.class);
        when(context.getAssets()).thenReturn(assets);
        when(assets.open(anyString())).thenThrow(new IOException("no bundled configuration"));
        service = new ApproovService(context);
    }

    @After
    public void tearDown() throws Exception {
        fixture.close();
        setStatic("isInitialized", false);
        setStatic("initialConfig", null);
    }

    // checks getLastARC resolves the given ARC and that no fetch is made
    private void assertLastARC(String expected) {
        fixture.sdk.clearInvocations();
        Promise promise = mock(Promise.class);
        service.getLastARC(promise);
        verify(promise).resolve(expected);
        fixture.sdk.verify(() -> Approov.fetchApproovToken(any(), anyString()), never());
        fixture.sdk.verify(() -> Approov.fetchApproovTokenAndWait(anyString()), never());
    }

    // sends a request whose token fetch carries the given ARC
    private void sendWithTokenArc(Approov.TokenFetchStatus status, String arc) throws Exception {
        ApproovService.setServiceMutator(ApproovServiceMutator.ALWAYS_PROCEED);
        fixture.tokenResult(InterceptorFixture.result(status, "", null, null, arc));
        fixture.send(InterceptorFixture.get("https://api.example.com/data", null, null));
    }

    @Test
    public void reportsTheArcOfTheLastInterceptorTokenFetch() throws Exception {
        sendWithTokenArc(Approov.TokenFetchStatus.REJECTED, "ARC1");
        assertLastARC("ARC1");
        assertLastARC("ARC1");
    }

    @Test
    public void fetchWithNoArcClearsIt() throws Exception {
        sendWithTokenArc(Approov.TokenFetchStatus.REJECTED, "ARC1");
        sendWithTokenArc(Approov.TokenFetchStatus.SUCCESS, null);
        assertLastARC("");
    }

    @Test
    public void reportsTheArcOfTheLastInterceptorSecureStringFetch() throws Exception {
        fixture.addSubstitutionHeader("Api-Key", "");
        fixture.tokenResult(InterceptorFixture.result(Approov.TokenFetchStatus.SUCCESS, "token", null, null, "ARC1"));
        Approov.TokenFetchResult secure = InterceptorFixture.result(Approov.TokenFetchStatus.REJECTED, "", null,
                null, "ARC2");
        fixture.sdk.when(() -> Approov.fetchSecureStringAndWait(anyString(), any())).thenReturn(secure);

        fixture.send(InterceptorFixture.get("https://api.example.com/data", "Api-Key", "key"));

        assertLastARC("ARC2");
    }

    @Test
    public void reportsTheArcOfTheLastDirectMethodFetch() throws Exception {
        Promise promise = mock(Promise.class);
        service.new FetchTokenHandler(promise).approovCallback(
                InterceptorFixture.result(Approov.TokenFetchStatus.SUCCESS, "token", null, null, "TOKENARC"));
        assertLastARC("TOKENARC");
        service.new FetchSecureStringHandler(promise, "lookup", "key").approovCallback(
                InterceptorFixture.result(Approov.TokenFetchStatus.SUCCESS, "", "value", null, "SECUREARC"));
        assertLastARC("SECUREARC");
        service.new FetchCustomJWTHandler(promise).approovCallback(
                InterceptorFixture.result(Approov.TokenFetchStatus.SUCCESS, "jwt", null, null, "JWTARC"));
        assertLastARC("JWTARC");
        service.new PrecheckHandler(promise).approovCallback(
                InterceptorFixture.result(Approov.TokenFetchStatus.UNKNOWN_KEY, "", null, null, "PRECHECKARC"));
        assertLastARC("PRECHECKARC");
    }

    @Test
    public void initializeResetsTheArc() throws Exception {
        sendWithTokenArc(Approov.TokenFetchStatus.REJECTED, "ARC1");
        Promise promise = mock(Promise.class);
        service.initialize("", null, promise);
        verify(promise).resolve(null);
        assertLastARC("");
    }
}
